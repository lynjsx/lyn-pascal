unit lyn_make;

{$mode objfpc}{$H+}

{ What the lynpa command needs besides the app itself: the name by which it is called, the folder of the app that a
  command is for, new pages and components, and an empty cache }

interface

uses
  SysUtils, StrUtils, BaseUnix, lyn_types, lyn_config, lyn_project;

{ For the shell, in quotes where it needs them }
function LynShellQuote(const S: AnsiString): AnsiString;
{ This program as a command that works from any folder: lynpa when the shell finds this very program by that name,
  else its whole path }
function LynToolName: AnsiString;
{ The app that a command is for: Path, if it is a source file or has an app in it, else the nearest folder above it
  with a lyn.json. '' when there is none; Why says so. }
function LynAppAt(const Path: AnsiString; out Why: AnsiString): AnsiString;
{ A new page (about, shop/price-list, teas/[id]) or component (PriceTag); their paths below the app }
function LynMakePage(const Cfg: TLynConfig; const Name: AnsiString): AnsiString;
function LynMakeComponent(const Cfg: TLynConfig; const Name: AnsiString): AnsiString;
{ Deletes the cache of the app; its path. Not one with another name than .lyn-cache: lyn.json may name any folder }
function LynClearCache(const Cfg: TLynConfig): AnsiString;
{ Whether somebody listens there already }
function LynPortTaken(const Host: AnsiString; Port: Word): Boolean;

implementation

uses
  Sockets, lyn_runtime, lyn_server;

function LynShellQuote(const S: AnsiString): AnsiString;
var
  C: AnsiChar;
  Plain: Boolean;
begin
  Plain := S <> '';
  for C in S do Plain := Plain and (C in ['a'..'z', 'A'..'Z', '0'..'9', '_', '-', '.', '/', ':', '@', '%', '+', '=', ',']);
  if Plain then Exit(S);
  Result := '''' + StringReplace(S, '''', '''\''''', [rfReplaceAll]) + '''';
end;

function SameFile(const A, B: AnsiString): Boolean;
var
  X, Y: stat;
begin
  Result := (FpStat(A, X) = 0) and (FpStat(B, Y) = 0) and (X.st_dev = Y.st_dev) and (X.st_ino = Y.st_ino);
end;

function LynToolName: AnsiString;
var
  Own, Dir, F: AnsiString;
begin
  Own := LynJoinPath(LynExeDir, ExtractFileName(ParamStr(0)));
  if not FileExists(Own) then Own := LynJoinPath(LynExeDir, 'lynpa');
  for Dir in SplitString(GetEnvironmentVariable('PATH'), ':') do
  begin
    if (Dir = '') or (Dir[1] <> '/') then Continue; // a relative one is another folder after a cd
    F := LynJoinPath(Dir, 'lynpa');
    if (FpAccess(F, X_OK) <> 0) or DirectoryExists(F) then Continue;
    if SameFile(F, Own) then Exit('lynpa');
    Break;
  end;
  Result := LynShellQuote(Own);
end;

function LynAppAt(const Path: AnsiString; out Why: AnsiString): AnsiString;
var
  Start, Up: AnsiString;
begin
  Why := '';
  if FileExists(Path) and not DirectoryExists(Path) then
  begin
    if LynIsSourceFile(Path) then Exit(Path);
    Why := Path + ' isn''t a folder, and no .lynpa or .lpas file';
    Exit('');
  end;
  if not DirectoryExists(Path) then
  begin
    Why := 'There is no ' + Path;
    Exit('');
  end;
  Start := ExcludeTrailingPathDelimiter(ExpandFileName(Path));
  if FileExists(LynJoinPath(Start, 'lyn.json')) then Exit(Path);
  Up := ExtractFileDir(Start);
  while Up <> '' do
  begin
    if FileExists(LynJoinPath(Up, 'lyn.json')) then Exit(Up);
    if Up = '/' then Break;
    Up := ExtractFileDir(Up);
  end;
  // An app without settings: one that has pages
  if (Start <> '') and (Start <> ExcludeTrailingPathDelimiter(GetUserDir)) and (Length(LynSourceFiles(LynReadConfig(Start))) > 0) then Exit(Path);
  Why := 'There is no lyn.json in ' + Start + ' or above: ' + LynToolName + ' new my-app makes an app';
  Result := '';
end;

function IsName(const S: AnsiString; const Also: TSysCharSet): Boolean;
var
  C: AnsiChar;
begin
  Result := (S <> '') and (Length(S) <= 100) and (S[1] in ['a'..'z', 'A'..'Z']);
  for C in S do Result := Result and (C in (['a'..'z', 'A'..'Z', '0'..'9', '_'] + Also));
end;

{ price-list and price_list are PriceList }
function Studly(const S: AnsiString): AnsiString;
var
  Part: AnsiString;
begin
  Result := '';
  for Part in SplitString(StringReplace(S, '-', '_', [rfReplaceAll]), '_') do
    if Part <> '' then Result := Result + UpCase(Part[1]) + Copy(Part, 2, Length(Part));
end;

function WriteNew(const Cfg: TLynConfig; const Dir, Name, Text: AnsiString): AnsiString;
var
  Ext, Other: AnsiString;
begin
  Result := LynJoinPath(Dir, Name + '.' + Cfg.Extension);
  for Ext in TStringArray.Create('.lynpa', '.lpas') do
  begin
    Other := LynJoinPath(LynJoinPath(Cfg.RootDir, Dir), Name + Ext);
    if FileExists(Other) then raise Exception.Create(LynJoinPath(Dir, Name + Ext) + ' is there already');
  end;
  if not LynEnsureDir(ExtractFileDir(LynJoinPath(Cfg.RootDir, Result))) then raise Exception.Create('The folder of ' + Result + ' can''t be made');
  LynWriteFileText(LynJoinPath(Cfg.RootDir, Result), Text);
end;

function LynMakePage(const Cfg: TLynConfig; const Name: AnsiString): AnsiString;
var
  Part, Value, Address, FileName, Comp, Title, Shown, Last: AnsiString;
begin
  if Cfg.PagesDir = '' then raise Exception.Create('This app has no pages folder (lyn.json: "pages": false)');
  Address := '';
  FileName := '';
  Comp := '';
  Shown := '';
  Last := '';
  for Part in SplitString(Name, '/') do
  begin
    if (Length(Part) > 2) and (Part[1] = '[') and (Part[Length(Part)] = ']') then
    begin
      Value := Copy(Part, 2, Length(Part) - 2);
      if not IsName(Value, []) then Value := '';
      Address := Address + '/:' + Value;
      FileName := FileName + '/By' + Studly(Value);
      Shown := Shown + ' {props[''' + Value + ''']}';
    end
    else
    begin
      Value := Part;
      if not IsName(Value, ['-']) then Value := '';
      Address := Address + '/' + Value;
      FileName := FileName + '/' + Studly(Value);
    end;
    if (Value = '') or (Studly(Value) = '') then raise Exception.Create('"' + Name + '" isn''t a page''s name: letters, digits, - and _, as in about, shop/price-list or teas/[id]');
    Comp := Comp + Studly(Value);
    Last := Value;
  end;
  if Comp = '' then raise Exception.Create('A page needs a name, as in about');
  Title := StringReplace(StringReplace(Last, '-', ' ', [rfReplaceAll]), '_', ' ', [rfReplaceAll]);
  Title := UpCase(Title[1]) + Copy(Title, 2, Length(Title));
  Delete(FileName, 1, 1);
  Result := WriteNew(Cfg, Cfg.PagesDir, FileName,
    '// @Page(''' + Address + ''')' + #10 +
    'function ' + Comp + '(props: TLynVal): TLynNode;' + #10 +
    'begin' + #10 +
    '  LynPageTitle(''' + Title + ''');' + #10 +
    '  Result := (' + #10 +
    '    <main>' + #10 +
    '      <h1>' + Title + Shown + '</h1>' + #10 +
    '    </main>' + #10 +
    '  );' + #10 +
    'end;' + #10);
end;

function LynMakeComponent(const Cfg: TLynConfig; const Name: AnsiString): AnsiString;
begin
  if not IsName(Name, ['-']) or (Studly(Name) = '') then raise Exception.Create('"' + Name + '" isn''t a component''s name: letters, digits, - and _, as in PriceTag');
  Result := WriteNew(Cfg, Cfg.ComponentsDir, Studly(Name),
    'function ' + Studly(Name) + '(props: TLynVal): TLynNode;' + #10 +
    'begin' + #10 +
    '  Result := (<div>{props[''children'']}</div>);' + #10 +
    'end;' + #10);
end;

procedure RemoveTree(const Path: AnsiString);
var
  Info: stat;
  SR: TSearchRec;
begin
  if FpLStat(Path, Info) <> 0 then Exit;
  if not FpS_ISDIR(Info.st_mode) then // a link is only a link: what it names stays
  begin
    if FpUnlink(Path) <> 0 then raise Exception.Create(Path + ' can''t be deleted');
    Exit;
  end;
  if FindFirst(LynJoinPath(Path, '*'), faAnyFile or faHidden, SR) = 0 then
  try
    repeat
      if (SR.Name <> '.') and (SR.Name <> '..') then RemoveTree(LynJoinPath(Path, SR.Name));
    until FindNext(SR) <> 0;
  finally
    FindClose(SR);
  end;
  if FpRmdir(Path) <> 0 then raise Exception.Create(Path + ' can''t be deleted');
end;

function LynClearCache(const Cfg: TLynConfig): AnsiString;
begin
  Result := Cfg.CacheDir;
  if Result[1] <> '/' then Result := LynJoinPath(Cfg.RootDir, Result);
  if ExtractFileName(ExcludeTrailingPathDelimiter(Result)) <> '.lyn-cache' then
    raise Exception.Create('lyn.json names ' + Cfg.CacheDir + ' as the cache: delete it yourself if there is nothing else in it');
  RemoveTree(ExcludeTrailingPathDelimiter(Result));
end;

function LynPortTaken(const Host: AnsiString; Port: Word): Boolean;
begin
  Result := False;
  try
    CloseSocket(LynListenOn(Host, Port));
  except
    on E: Exception do Result := Pos('Can''t listen', E.Message) > 0;
  end;
end;

end.
