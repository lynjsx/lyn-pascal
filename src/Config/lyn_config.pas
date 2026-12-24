unit lyn_config;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, StrUtils, lyn_types, lyn_crypto;

const
  LYN_VERSION = '0.2.0';

type
  TLynConfig = record
    RootDir: AnsiString;
    SourceDirs: TStringArray;
    PagesDir: AnsiString;
    ComponentsDir: AnsiString;
    Extension: AnsiString;    // of new files: lynpa or lpas
    AppName: AnsiString;      // lyn.json's name, '' without one
    Port: Integer;
    PublicDir: AnsiString;
    CacheDir: AnsiString;
    StorageDir: AnsiString;
    MigrationsDir: AnsiString;
    DatabasePath: AnsiString;
    NavMode: AnsiString;
    BootstrapFile: AnsiString;
    AppEnv: AnsiString;
    AppDebug: Boolean;
    AppKey: AnsiString;
    AdminPassword: AnsiString;
    AdminPasswordHash: AnsiString;
    StudioEnabled: Boolean;
    AdminEnabled: Boolean;
    MaxBodyBytes: Int64;
    MaxJsonBytes: Int64;
    CorsOrigins: TStringArray;
    TrustedProxies: TStringArray;
    Services: TLynVal;
    RawJson: TLynVal;
    Problems: TStringArray;   // what is wrong in lyn.json: an error for lynpa check
    StopsServer: Boolean;     // one of them is about sources or bootstrap
    Notes: TStringArray;      // old names that still work, a word in APP_ENV that Lyn doesn't know
  end;

var
  GLynConfig: TLynConfig;
  { This program is one that lynpa build made: it is in production unless APP_ENV says otherwise }
  GLynBuilt: Boolean = False;

procedure LynLoadEnvFile(const EnvPath: AnsiString);
function LynEnv(const Key: AnsiString; const Def: AnsiString = ''): AnsiString;
{ What .env set, by name; not what the process had already }
function LynEnvAll: TLynVal;
{ The extensions of source files; both are always read }
function LynIsSourceFile(const Name: AnsiString): Boolean;
{ The name without its folder and extension }
function LynSourceStem(const Path: AnsiString): AnsiString;
{ LynReadConfig leaves GLynConfig as it is }
function LynReadConfig(const RootDir: AnsiString): TLynConfig;
function LynLoadConfig(const RootDir: AnsiString): TLynConfig;
{ lyn.json's name, else APP_NAME, else the folder's }
function LynAppName: AnsiString;
{ In production a missing or weak APP_KEY is an error; while developing a random one is kept in .lyn-cache }
procedure LynEnsureAppKey(var Cfg: TLynConfig);
procedure LynValidateProductionConfig(const Cfg: TLynConfig);
function LynConfigIsProd(const Cfg: TLynConfig): Boolean;
function LynJoinPath(const A, B: AnsiString): AnsiString;
{ The file RelPath names in BaseDir: False for .., for a name that starts with a dot and for a link that leads outside.
  Whether it exists is another question. }
function LynResolveSafePath(const BaseDir, RelPath: AnsiString; out FullPath: AnsiString): Boolean;
{ Writes a file that only this user can read, at once or not at all }
procedure LynWriteSecretFile(const Path: AnsiString; const Content: RawByteString);

implementation

uses
  BaseUnix;

var
  GEnvOverrides: TStringList;
  GEnvRead: AnsiString = '';

function LynJoinPath(const A, B: AnsiString): AnsiString;
begin
  if B = '' then Exit(A);
  if (Length(B) > 0) and (B[1] = '/') then Exit(B);
  if A = '' then Exit(B);
  if A[Length(A)] = '/' then Result := A + B
  else Result := A + '/' + B;
end;

{ What stands after the = : in quotes up to the closing one, otherwise up to a # after a space }
function EnvValue(const Raw: AnsiString): AnsiString;
var
  I: SizeInt;
  Quote: Char;
begin
  Result := Trim(Raw);
  if Result = '' then Exit;
  Quote := Result[1];
  if Quote in ['"', ''''] then
    for I := 2 to Length(Result) do
      if (Result[I] = Quote) and ((Quote = '''') or (Result[I - 1] <> '\')) then
      begin
        if (Trim(Copy(Result, I + 1, Length(Result))) <> '') and (Trim(Copy(Result, I + 1, Length(Result)))[1] <> '#') then Break;
        Result := Copy(Result, 2, I - 2);
        if Quote = '"' then
          Result := StringReplace(StringReplace(StringReplace(Result, '\n', #10, [rfReplaceAll]), '\"', '"', [rfReplaceAll]), '\\', '\', [rfReplaceAll]);
        Exit;
      end;
  if Result[1] = '#' then Exit('');
  for I := 2 to Length(Result) do
    if (Result[I] = '#') and (Result[I - 1] in [' ', #9]) then Exit(Trim(Copy(Result, 1, I - 1)));
end;

procedure LynLoadEnvFile(const EnvPath: AnsiString);
var
  SL: TStringList;
  I, Eq: Integer;
  Line, K: AnsiString;
begin
  // (once: other threads may be reading it, and in one app it doesn't change)
  if not FileExists(EnvPath) or (GEnvRead = EnvPath) then Exit;
  // Started without what it says, an app would run without its key and its passwords
  if FpAccess(EnvPath, R_OK) <> 0 then raise Exception.Create(EnvPath + ' can''t be read: look at who may read the file');
  SL := TStringList.Create;
  try
    SL.LoadFromFile(EnvPath);
    if (SL.Count > 0) and (Copy(SL[0], 1, 3) = #$EF#$BB#$BF) then SL[0] := Copy(SL[0], 4, Length(SL[0]));
    for I := 0 to SL.Count - 1 do
    begin
      Line := Trim(SL[I]);
      if (Line = '') or (Line[1] = '#') then Continue;
      if Pos('export ', Line) = 1 then
        Line := Trim(Copy(Line, 8, Length(Line)));
      Eq := Pos('=', Line);
      if Eq <= 1 then Continue;
      K := Trim(Copy(Line, 1, Eq - 1));
      if GetEnvironmentVariable(K) = '' then GEnvOverrides.Values[K] := EnvValue(Copy(Line, Eq + 1, Length(Line)));
    end;
    GEnvRead := EnvPath;
  finally
    SL.Free;
  end;
end;

function LynEnv(const Key: AnsiString; const Def: AnsiString): AnsiString;
var
  V: AnsiString;
begin
  V := GetEnvironmentVariable(Key);
  if V <> '' then Exit(V);
  V := GEnvOverrides.Values[Key];
  if V <> '' then Exit(V);
  Result := Def;
end;

function LynEnvAll: TLynVal;
var
  I: Integer;
begin
  Result := LynObj;
  for I := 0 to GEnvOverrides.Count - 1 do
    if GEnvOverrides.Names[I] <> '' then Result[GEnvOverrides.Names[I]] := LynStr(GEnvOverrides.ValueFromIndex[I]);
end;

function LynIsSourceFile(const Name: AnsiString): Boolean;
begin
  Result := EndsStr('.lynpa', Name) or EndsStr('.lpas', Name);
end;

function LynSourceStem(const Path: AnsiString): AnsiString;
begin
  Result := ExtractFileName(Path);
  if LynIsSourceFile(Result) then Result := ChangeFileExt(Result, '');
end;

function LynConfigIsProd(const Cfg: TLynConfig): Boolean;
var
  E: AnsiString;
begin
  // A word Lyn doesn't know, such as "staging" or "prodution", is taken for production: nothing opens by a typing error
  E := LowerCase(Trim(Cfg.AppEnv));
  Result := (E <> 'development') and (E <> 'dev') and (E <> 'local') and (E <> 'test') and (E <> 'testing');
end;

function Listed(const S: AnsiString): TStringArray;
var
  Parts: TStringArray;
  I: SizeInt;
begin
  Result := nil;
  Parts := SplitString(S, ',');
  for I := 0 to High(Parts) do
    if Trim(Parts[I]) <> '' then
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := Trim(Parts[I]);
    end;
end;

{ The name that Dir really has for Path: on a disk that takes ui/pages for ui/Pages, the one that was written }
function NameOnDisk(const Dir, Path: AnsiString): AnsiString;
var
  SR: TSearchRec;
  Parts: TStringArray;
  I: SizeInt;
  At, Found: AnsiString;
begin
  Result := '';
  At := Dir;
  Parts := SplitString(Path, '/');
  for I := 0 to High(Parts) do
  begin
    Found := '';
    if FindFirst(LynJoinPath(At, '*'), faAnyFile, SR) = 0 then
    try
      repeat
        if SR.Name = Parts[I] then Found := SR.Name
        else if (Found = '') and SameText(SR.Name, Parts[I]) then Found := SR.Name;
      until FindNext(SR) <> 0;
    finally
      FindClose(SR);
    end;
    if Found = '' then Exit('');
    At := LynJoinPath(At, Found);
    if I > 0 then Result := Result + '/';
    Result := Result + Found;
  end;
end;

function LynAppName: AnsiString;
begin
  Result := GLynConfig.AppName;
  if Result = '' then Result := Trim(LynEnv('APP_NAME', ''));
  if Result = '' then Result := ExtractFileName(ExcludeTrailingPathDelimiter(GLynConfig.RootDir));
  if Result = '' then Result := 'Lyn';
end;

function LynReadConfig(const RootDir: AnsiString): TLynConfig;
var
  AbsRoot, CfgFile, Raw, Word_: AnsiString;
  J, Arr: TLynVal;
  Ok: Boolean;
  I: SizeInt;
  Result_Problems: TStringArray;
  Result_Stops: Boolean;

  procedure Add(var List: TStringArray; const S: AnsiString);
  begin
    SetLength(List, Length(List) + 1);
    List[High(List)] := S;
  end;

  function KindName(const V: TLynVal): AnsiString;
  begin
    case V.Kind of
      lvStr: Result := 'text';
      lvInt, lvFloat: Result := 'a number';
      lvBool: Result := 'true or false';
      lvArr: Result := 'a list';
      lvObj: Result := 'an object';
    else
      Result := 'null';
    end;
  end;

  { A key that must be text; Def when it is missing or something else }
  function TextOf(const Key, Def: AnsiString; Stops: Boolean = False): AnsiString;
  begin
    Result := Def;
    if not J.Has(Key) then Exit;
    if (J[Key].Kind = lvStr) and (Trim(J[Key].SVal) <> '') then Exit(J[Key].SVal);
    Add(Result_Problems, '"' + Key + '" in lyn.json must be text, not ' + IfThen(J[Key].Kind = lvStr, 'empty', KindName(J[Key])));
    if Stops then Result_Stops := True;
  end;

begin
  AbsRoot := ExpandFileName(RootDir);
  LynLoadEnvFile(LynJoinPath(AbsRoot, '.env'));

  Result := Default(TLynConfig);
  Result_Problems := nil;
  Result_Stops := False;
  Result.RootDir := AbsRoot;
  Result.AppEnv := Trim(LynEnv('APP_ENV', LynEnv('LYN_ENV', IfThen(GLynBuilt, 'production', 'development'))));
  Word_ := LowerCase(Result.AppEnv);
  if LynConfigIsProd(Result) and (Word_ <> 'production') and (Word_ <> 'prod') then
    Add(Result.Notes, IfThen(LynEnv('APP_ENV', '') <> '', 'APP_ENV', 'LYN_ENV') + '=' + Result.AppEnv + ' isn''t a name that Lyn knows, so the app runs as in production (for development write development, dev, local, test or testing)');
  // (in production APP_DEBUG=true is an error when the app starts)
  Result.AppDebug := (LowerCase(LynEnv('APP_DEBUG', '')) = 'true') or
                     ((LynEnv('APP_DEBUG', '') = '') and (not LynConfigIsProd(Result)));
  Result.AppKey := LynEnv('APP_KEY', LynEnv('LYN_SECRET', ''));
  if (Result.AppKey = '') and (not LynConfigIsProd(Result)) then
    Result.AppKey := LynRandomHex(32);
  Result.AdminPassword := LynEnv('LYN_ADMIN_PASSWORD', '');
  Result.AdminPasswordHash := LynEnv('LYN_ADMIN_PASSWORD_HASH', '');
  Result.StudioEnabled := not LynConfigIsProd(Result);
  Result.AdminEnabled := True;
  Result.MaxBodyBytes := StrToInt64Def(LynEnv('LYN_MAX_BODY_BYTES', '10485760'), 10485760);
  Result.MaxJsonBytes := StrToInt64Def(LynEnv('LYN_MAX_JSON_BYTES', '1048576'), 1048576);
  Result.Services := LynObj;
  Result.CorsOrigins := Listed(LynEnv('LYN_CORS_ORIGINS', ''));
  Result.TrustedProxies := Listed(LynEnv('TRUSTED_PROXIES', ''));

  J := LynObj;
  CfgFile := LynJoinPath(AbsRoot, 'lyn.json');
  if FileExists(CfgFile) then
  begin
    Raw := LynReadFileText(CfgFile);
    if Copy(Raw, 1, 3) = #$EF#$BB#$BF then Delete(Raw, 1, 3);
    J := LynJsonDecode(Raw, Ok);
    if not Ok or (J.Kind <> lvObj) then raise Exception.Create(CfgFile + ' isn''t valid JSON');
  end;
  Result.RawJson := J;

  Result.AppName := TextOf('name', '');
  Result.NavMode := LowerCase(TextOf('navigation', 'spa'));
  if Result.NavMode = 'ssr' then Result.NavMode := 'mpa';
  if (Result.NavMode <> 'spa') and (Result.NavMode <> 'mpa') then
  begin
    Add(Result_Problems, '"navigation" in lyn.json must be "spa" or "mpa", not "' + Result.NavMode + '"');
    Result.NavMode := 'spa';
  end;
  Result.PublicDir := TextOf('public', 'public');
  Result.CacheDir := TextOf('cache', '.lyn-cache');
  Result.Extension := TextOf('extension', 'lynpa');
  if (Result.Extension <> 'lynpa') and (Result.Extension <> 'lpas') then
  begin
    Add(Result_Problems, '"extension" in lyn.json must be "lynpa" or "lpas", not "' + Result.Extension + '"');
    Result.Extension := 'lynpa';
  end;
  Result.Port := 8080;
  if J.Has('port') then
    if (J['port'].Kind = lvInt) and (J['port'].IVal > 0) and (J['port'].IVal < 65536) then Result.Port := J['port'].IVal
    else Add(Result_Problems, '"port" in lyn.json must be a number from 1 to 65535');

  // The standard folders; the names from before go on working
  if J.Has('pages') and (J['pages'].Kind = lvBool) and not J['pages'].BVal then Result.PagesDir := ''
  else
  begin
    Result.PagesDir := ExcludeTrailingPathDelimiter(TextOf('pages', 'ui/pages'));
    if not J.Has('pages') and (NameOnDisk(AbsRoot, 'ui/pages') = 'ui/Pages') then
    begin
      Result.PagesDir := 'ui/Pages';
      Add(Result.Notes, 'ui/Pages is called ui/pages now; the old name goes on working');
    end;
  end;
  Result.ComponentsDir := ExcludeTrailingPathDelimiter(TextOf('components', 'ui/components'));
  if not J.Has('components') and (NameOnDisk(AbsRoot, 'ui/components') = 'ui/Components') then Result.ComponentsDir := 'ui/Components';
  Result.StorageDir := TextOf('storage', 'storage');
  if not J.Has('storage') and DirectoryExists(LynJoinPath(AbsRoot, 'data/storage')) and not DirectoryExists(LynJoinPath(AbsRoot, 'storage')) then
  begin
    Result.StorageDir := 'data/storage';
    Add(Result.Notes, 'data/storage is called storage now; the old name goes on working');
  end;
  Result.MigrationsDir := TextOf('migrations', 'database/migrations');
  Result.DatabasePath := 'database/app.sqlite';
  if J.Has('database') and (J['database'].Kind = lvBool) and not J['database'].BVal then Result.DatabasePath := ''
  else if J.Has('database') and (J['database'].Kind = lvObj) then
    Result.DatabasePath := J['database'].GetStr('path', Result.DatabasePath)
  else
    Result.DatabasePath := TextOf('database', Result.DatabasePath);
  if not J.Has('database') and FileExists(LynJoinPath(AbsRoot, 'data/app.sqlite')) and not FileExists(LynJoinPath(AbsRoot, 'database/app.sqlite')) then
  begin
    Result.DatabasePath := 'data/app.sqlite';
    Add(Result.Notes, 'data/app.sqlite is called database/app.sqlite now; the old name goes on working');
  end;
  if J.Has('services') then
    if J['services'].Kind = lvObj then
    begin
      for I := 0 to J['services'].Len - 1 do
        if LynPairAt(J['services'], I).Val.Kind = lvStr then Result.Services[LynPairAt(J['services'], I).Key] := LynPairAt(J['services'], I).Val
        else Add(Result_Problems, '"services": "' + LynPairAt(J['services'], I).Key + '" in lyn.json must be an address, not ' + KindName(LynPairAt(J['services'], I).Val));
    end
    else Add(Result_Problems, '"services" in lyn.json must be an object, not ' + KindName(J['services']));

  // The whole project without the key: a list, or an object as in other ports ({"ui": ""})
  if J.Has('sources') then
  begin
    Arr := J['sources'];
    if Arr.Kind = lvObj then
      for I := 0 to Arr.Len - 1 do Add(Result.SourceDirs, LynPairAt(Arr, I).Key)
    else if Arr.Kind = lvArr then
      for I := 0 to Arr.Len - 1 do
        if Arr.At[I].Kind = lvStr then Add(Result.SourceDirs, Arr.At[I].SVal)
        else Ok := False;
    if (Length(Result.SourceDirs) = 0) or (Length(Result.SourceDirs) <> Arr.Len) then
    begin
      Add(Result_Problems, '"sources" in lyn.json must be a list of folders');
      Result_Stops := True;
      Result.SourceDirs := nil;
    end;
  end;

  if J.Has('bootstrap') then Result.BootstrapFile := TextOf('bootstrap', '', True)
  else if FileExists(LynJoinPath(AbsRoot, 'app/boot.pas')) then Result.BootstrapFile := 'app/boot.pas'
  else if FileExists(LynJoinPath(AbsRoot, 'bootstrap.pas')) then
  begin
    Result.BootstrapFile := 'bootstrap.pas';
    Add(Result.Notes, 'bootstrap.pas is called app/boot.pas now; the old name goes on working');
  end;
  Result.Problems := Result_Problems;
  Result.StopsServer := Result_Stops;

  // Where the app runs may say something else than its lyn.json
  Raw := LynEnv('DB_DSN', '');
  if Raw <> '' then
  begin
    if Copy(Raw, 1, 7) <> 'sqlite:' then raise Exception.Create('DB_DSN: only sqlite:<file> is there in Lyn Pascal');
    Result.DatabasePath := Copy(Raw, 8, Length(Raw));
  end;

end;

function LynLoadConfig(const RootDir: AnsiString): TLynConfig;
begin
  Result := LynReadConfig(RootDir);
  GLynConfig := Result;
end;

{ Too short, one of the values that stand in examples, or hardly any different characters }
function WeakKey(const Key: AnsiString): Boolean;
const
  EXAMPLES: array[0..6] of AnsiString = ('change-me', 'changeme', 'change_me', 'lyn-pascal-dev', 'your-secret', 'your-key', 'at-least-32');
var
  Seen: set of Char;
  I, N: SizeInt;
begin
  if Length(Key) < 32 then Exit(True);
  for I := 0 to High(EXAMPLES) do
    if Pos(EXAMPLES[I], LowerCase(Key)) > 0 then Exit(True);
  Seen := [];
  N := 0;
  for I := 1 to Length(Key) do
    if not (Key[I] in Seen) then
    begin
      Include(Seen, Key[I]);
      Inc(N);
    end;
  Result := N < 6;
end;

procedure LynEnsureAppKey(var Cfg: TLynConfig);
var
  Path, Key: AnsiString;
begin
  if LynConfigIsProd(Cfg) or (LynEnv('APP_KEY', LynEnv('LYN_SECRET', '')) <> '') then Exit;
  Path := LynJoinPath(LynJoinPath(Cfg.RootDir, Cfg.CacheDir), 'app-key');
  Key := Trim(LynReadFileText(Path));
  if Length(Key) = 64 then
  begin
    Cfg.AppKey := Key;
    Exit;
  end;
  try
    LynEnsureDir(ExtractFileDir(Path));
    LynWriteSecretFile(Path, Cfg.AppKey);
  except
    on E: Exception do ; // sessions then end when the app does
  end;
end;

procedure LynValidateProductionConfig(const Cfg: TLynConfig);
begin
  if not LynConfigIsProd(Cfg) then Exit;
  if Cfg.AppKey = '' then
    raise Exception.Create('APP_KEY is missing. In production it signs sessions and links: set it to the answer of `openssl rand -hex 32`');
  if WeakKey(Cfg.AppKey) then
    raise Exception.Create('APP_KEY is too easy to guess. Set it to the answer of `openssl rand -hex 32`');
  if Cfg.AppDebug then
    raise Exception.Create('APP_DEBUG=true shows errors and code to visitors, so it can''t be set in production');
end;

function c_realpath(Path, Resolved: PAnsiChar): PAnsiChar; cdecl; external 'c' name 'realpath';
procedure c_free(P: Pointer); cdecl; external 'c' name 'free';

{ Where a path leads after its links; '' when there is nothing }
function RealPath(const Path: AnsiString): AnsiString;
var
  P: PAnsiChar;
begin
  Result := '';
  P := c_realpath(PAnsiChar(Path), nil);
  if P = nil then Exit;
  Result := P;
  c_free(P);
end;

function LynResolveSafePath(const BaseDir, RelPath: AnsiString; out FullPath: AnsiString): Boolean;
var
  Base, Rel, Seg, Real, Up: AnsiString;
  I, From: SizeInt;
begin
  Result := False;
  FullPath := '';
  for I := 1 to Length(RelPath) do
    if (RelPath[I] < ' ') or (RelPath[I] in [#127, '\']) then Exit;
  Rel := TrimLeftSet(RelPath, ['/']);
  if Rel = '' then Exit;
  From := 1;
  for I := 1 to Length(Rel) + 1 do
    if (I > Length(Rel)) or (Rel[I] = '/') then
    begin
      Seg := Copy(Rel, From, I - From);
      if (Seg = '') or (Seg[1] = '.') then Exit;
      From := I + 1;
    end;
  Base := ExcludeTrailingPathDelimiter(ExpandFileName(BaseDir));
  FullPath := Base + '/' + Rel;
  // Its folder, or the first one above it that is there, has to be inside after all links
  Up := FullPath;
  repeat
    Real := RealPath(Up);
    if Real <> '' then Break;
    if (FpReadLink(Up) <> '') then begin FullPath := ''; Exit; end; // a link to nothing
    Up := ExtractFileDir(Up);
  until Length(Up) < Length(Base);
  Base := RealPath(Base);
  Result := (Base = '') or (Real = Base) or (Copy(Real, 1, Length(Base) + 1) = Base + '/');
  if not Result then FullPath := '';
end;

procedure LynWriteSecretFile(const Path: AnsiString; const Content: RawByteString);
var
  Fd: cint;
  Tmp: AnsiString;
  Done, N: SizeInt;
begin
  Tmp := Path + '.' + LynRandomHex(6);
  Fd := FpOpen(Tmp, O_WRONLY or O_CREAT or O_EXCL, &600);
  if Fd < 0 then raise Exception.Create('Can''t write ' + Path);
  Done := 0;
  while Done < Length(Content) do
  begin
    N := FpWrite(Fd, Content[Done + 1], Length(Content) - Done);
    if N <= 0 then
    begin
      FpClose(Fd);
      FpUnlink(Tmp);
      raise Exception.Create('Can''t write ' + Path);
    end;
    Inc(Done, N);
  end;
  FpClose(Fd);
  if FpRename(Tmp, Path) <> 0 then
  begin
    FpUnlink(Tmp);
    raise Exception.Create('Can''t write ' + Path);
  end;
end;

initialization
  GEnvOverrides := TStringList.Create;
  GEnvOverrides.CaseSensitive := True;

finalization
  GEnvOverrides.Free;

end.
