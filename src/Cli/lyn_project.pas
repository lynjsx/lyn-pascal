unit lyn_project;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, StrUtils, DateUtils, process, BaseUnix, Unix,
  lyn_types, lyn_crypto, lyn_config, lyn_where, lyn_jsx_parser, lyn_client_emitter, lyn_file_compiler, lyn_value_params, lyn_graph, lyn_runtime, lyn_db;

type
  TLynCheckResult = record
    Ok: Boolean;
    FileCount: Integer;
    Errors: TLynVal;
    Compiled: array of TLynCompiledFile;
    BinaryPath: AnsiString;
  end;

{ Ext '' stands for both extensions of source files }
function LynDiscoverFiles(const RootDir: AnsiString; const Ext: AnsiString; OfApp: Boolean = True): TStringArray;
{ The source files of an app: those in its source folders }
function LynSourceFiles(const Cfg: TLynConfig): TStringArray;
function LynFileToRoute(const PagesDir, FilePath: AnsiString): AnsiString;
function LynFindFrameworkRoot: AnsiString;
{ BuildTo: the binary for lynpa build, which finds its files next to itself; otherwise one in .lyn-cache }
function LynCheckProject(const RootDir: AnsiString; CompileNative: Boolean = True; const BuildTo: AnsiString = ''): TLynCheckResult;
{ What is wrong in one file of an app, whose text may not be saved yet. Raises the first error, as LynCompileSource does }
function LynCheckOneFile(const FilePath, Text: AnsiString): TLynCompiledFile;
function LynBuildProject(const RootDir, OutDir: AnsiString): Boolean;
function LynServeProject(const RootDir, Host: AnsiString; Port: Word; DevMode: Boolean): Integer;
{ Runs a command of the app itself, with its functions and tables: migrate, queue:work, schedule:run }
function LynRunInApp(const RootDir: AnsiString; const Args: array of AnsiString): Integer;
procedure LynPrintErrors(const Chk: TLynCheckResult);
{ What compiles and may go wrong when it runs: in the app's own units (.pas), and where Lyn has to leave a header as it is }
procedure LynPrintNotes(const RootDir: AnsiString; const Chk: TLynCheckResult);
procedure LynListProject(const RootDir: AnsiString; AsJson: Boolean = False);
{ Preset: default, minimal, api or saas. Ext: lynpa or lpas. The folder has to be empty or new }
procedure LynScaffoldNewProject(const TargetDir, Preset, Ext: AnsiString);
function LynMakeMigration(const Name, MigrationsDir: AnsiString): AnsiString;
function LynMakeModel(const Name, ModelsDir: AnsiString): AnsiString;

implementation

procedure SortStrings(var Arr: TStringArray);
var
  I, J: SizeInt;
  Tmp: AnsiString;
begin
  for I := 0 to High(Arr) - 1 do
    for J := I + 1 to High(Arr) do
      if Arr[J] < Arr[I] then
      begin
        Tmp := Arr[I]; Arr[I] := Arr[J]; Arr[J] := Tmp;
      end;
end;

{ OfApp: Dir is the app's folder, where storage/ and the like hold no source; ui/data does }
procedure ScanDirRecursive(const Dir, Ext: AnsiString; OfApp: Boolean; var OutList: TStringArray);
var
  SR: TSearchRec;
  Full: AnsiString;
  N: SizeInt;
begin
  if not DirectoryExists(Dir) then Exit;
  if FindFirst(LynJoinPath(Dir, '*'), faAnyFile, SR) = 0 then
  try
    repeat
      if (SR.Name = '.') or (SR.Name = '..') then Continue;
      if (Length(SR.Name) > 0) and (SR.Name[1] = '.') then Continue;
      Full := LynJoinPath(Dir, SR.Name);
      if (SR.Attr and faDirectory) <> 0 then
      begin
        if (SR.Name = 'node_modules') or OfApp and (AnsiIndexStr(SR.Name, ['build', 'dist', 'public', 'data', 'storage', 'tests']) >= 0) then Continue;
        ScanDirRecursive(Full, Ext, False, OutList);
      end
      else if (Ext = '') and LynIsSourceFile(SR.Name) or (Ext <> '') and (LowerCase(ExtractFileExt(SR.Name)) = LowerCase(Ext)) then
      begin
        N := Length(OutList);
        SetLength(OutList, N + 1);
        OutList[N] := Full;
      end;
    until FindNext(SR) <> 0;
  finally
    FindClose(SR);
  end;
end;

function LynDiscoverFiles(const RootDir: AnsiString; const Ext: AnsiString; OfApp: Boolean = True): TStringArray;
begin
  Result := nil;
  ScanDirRecursive(ExpandFileName(RootDir), Ext, OfApp, Result);
  SortStrings(Result);
end;

function LynSourceFiles(const Cfg: TLynConfig): TStringArray;
var
  I: SizeInt;
  L: TStringList;
  F: AnsiString;
begin
  if Length(Cfg.SourceDirs) = 0 then Exit(LynDiscoverFiles(Cfg.RootDir, ''));
  // (a folder may be inside another one)
  L := TStringList.Create;
  try
    L.CaseSensitive := True;
    L.Sorted := True;
    L.Duplicates := dupIgnore;
    for I := 0 to High(Cfg.SourceDirs) do
      for F in LynDiscoverFiles(LynJoinPath(Cfg.RootDir, Cfg.SourceDirs[I]), '', ExpandFileName(LynJoinPath(Cfg.RootDir, Cfg.SourceDirs[I])) = Cfg.RootDir) do L.Add(F);
    Result := L.ToStringArray;
  finally
    L.Free;
  end;
end;

function LynFileToRoute(const PagesDir, FilePath: AnsiString): AnsiString;
var
  AbsPages, AbsFile, Rel, Stem: AnsiString;
  Segs: TStringArray;
  I: SizeInt;
  SB: TStringBuilder;
begin
  AbsPages := ExcludeTrailingPathDelimiter(ExpandFileName(PagesDir));
  AbsFile := ExpandFileName(FilePath);
  if Pos(AbsPages + '/', AbsFile) = 1 then
    Rel := Copy(AbsFile, Length(AbsPages) + 2, Length(AbsFile))
  else
    Rel := ExtractFileName(AbsFile);
  Stem := ChangeFileExt(Rel, '');
  Segs := SplitString(Stem, '/');
  SB := TStringBuilder.Create(32);
  try
    for I := 0 to High(Segs) do
    begin
      if (Segs[I] = '') or (LowerCase(Segs[I]) = 'index') then Continue;
      SB.Append('/');
      if (Segs[I][1] = '[') or (Segs[I][1] = '{') then SB.Append(Segs[I])
      else SB.Append(LowerCase(Segs[I]));
    end;
    if SB.Length = 0 then Result := '/' else Result := SB.ToString;
  finally
    SB.Free;
  end;
end;

function LynFindFrameworkRoot: AnsiString;
var
  EnvRoot, Cand: AnsiString;
begin
  EnvRoot := LynEnv('LYN_PASCAL_ROOT', '');
  if (EnvRoot <> '') and DirectoryExists(LynJoinPath(EnvRoot, 'src')) then Exit(EnvRoot);

  Cand := ExpandFileName(LynJoinPath(LynExeDir, '..'));
  if DirectoryExists(LynJoinPath(Cand, 'src')) then Exit(Cand);

  Cand := ExpandFileName('.');
  if DirectoryExists(LynJoinPath(Cand, 'src')) and FileExists(LynJoinPath(Cand, 'src/Runtime/lyn_types.pas')) then Exit(Cand);

  raise Exception.Create('The framework''s source isn''t next to lynpa: set LYN_PASCAL_ROOT to its folder');
end;

function PasLit(const S: AnsiString): AnsiString;
var
  I: SizeInt;
  SB: TStringBuilder;
  InQ: Boolean;
  B: Byte;
begin
  if S = '' then Exit('''''');
  SB := TStringBuilder.Create(Length(S) + 16);
  try
    InQ := False;
    for I := 1 to Length(S) do
    begin
      B := Ord(S[I]);
      if B < 32 then
      begin
        if InQ then begin SB.Append(''''); InQ := False; end;
        SB.Append('#' + IntToStr(B));
      end
      else
      begin
        if not InQ then begin SB.Append(''''); InQ := True; end;
        if S[I] = '''' then SB.Append('''''') else SB.Append(S[I]);
      end;
    end;
    if InQ then SB.Append('''');
    Result := SB.ToString;
  finally
    SB.Free;
  end;
end;

function PasLongStrExpr(const S: AnsiString): AnsiString;
var
  PosCur, ChunkLen: SizeInt;
  SB: TStringBuilder;
begin
  if Length(S) <= 200 then Exit(PasLit(S));
  SB := TStringBuilder.Create(Length(S) + 64);
  try
    PosCur := 1;
    while PosCur <= Length(S) do
    begin
      ChunkLen := 200;
      if PosCur + ChunkLen - 1 > Length(S) then ChunkLen := Length(S) - PosCur + 1;
      if PosCur > 1 then SB.Append(' +' + #10 + '    ');
      SB.Append(PasLit(Copy(S, PosCur, ChunkLen)));
      Inc(PosCur, ChunkLen);
    end;
    Result := SB.ToString;
  finally
    SB.Free;
  end;
end;

function MakeUniqueUnitName(const RootDir, FilePath: AnsiString): AnsiString;
var
  AbsRoot, AbsFile, Rel, Stem: AnsiString;
  I: SizeInt;
  SB: TStringBuilder;
begin
  AbsRoot := ExcludeTrailingPathDelimiter(ExpandFileName(RootDir));
  AbsFile := ExpandFileName(FilePath);
  if Pos(AbsRoot + '/', AbsFile) = 1 then Rel := Copy(AbsFile, Length(AbsRoot) + 2, Length(AbsFile))
  else Rel := ExtractFileName(AbsFile);
  Stem := ChangeFileExt(Rel, '');
  SB := TStringBuilder.Create(Length(Stem) + 8);
  try
    SB.Append('lp_');
    for I := 1 to Length(Stem) do
      if Stem[I] in ['a'..'z', 'A'..'Z', '0'..'9'] then SB.Append(LowerCase(Stem[I]))
      else SB.Append('_');
    // (card.lynpa and card.lpas may stand side by side)
    if ExtractFileExt(Rel) = '.lpas' then SB.Append('_lpas');
    Result := SB.ToString;
  finally
    SB.Free;
  end;
end;

{ What Studio and the Admin Console show of a declaration, as JSON }
function MetaOf(const Kind, Name, FileName: AnsiString; const C: TLynCompiledComponent; const Compiled: array of TLynCompiledFile): TLynVal;
var
  I, J, K: SizeInt;
  Attrs, Params, Callers, Fields, One, Admin: TLynVal;
  T, Word_: AnsiString;

  function Shown(const Raw: AnsiString): AnsiString;
  const
    NAMES: array[0..17] of AnsiString = ('Page', 'Field', 'Layout', 'NotFound', 'Component', 'Route', 'Rpc', 'Server', 'Public', 'Auth', 'Permission', 'Admin', 'RateLimit', 'Middleware', 'Service', 'Schedule', 'Unit', '');
  var
    N: AnsiString;
  begin
    Result := Raw;
    for N in NAMES do if SameText(N, Raw) then Exit(N);
  end;

begin
  Attrs := LynArr;
  Fields := LynObj;
  for I := 0 to High(C.Directives) do
  begin
    T := Trim(C.Directives[I].RawArgs);
    if C.Directives[I].Name = 'field' then
    begin
      One := LynObj;
      for Word_ in TStringArray.Create('label', 'input', 'placeholder', 'help', 'options', 'min', 'max', 'step', 'rows', 'required', 'default') do
        if LynExtractDirectiveArg(T, Word_, #0) <> #0 then One[Word_] := LynStr(LynExtractDirectiveArg(T, Word_));
      Fields[LynExtractPositionalArg(T, 0)] := One;
      Continue;
    end;
    if T <> '' then T := '(' + T + ')';
    Attrs.Push(LynStr('@' + Shown(C.Directives[I].Name) + T));
  end;
  Params := LynArr;
  for I := 0 to High(C.ParamNames) do
  begin
    One := LynObj([LynStr('name'), LynStr(C.ParamNames[I]), LynStr('type'), LynStr(C.ParamTypes[I]), LynStr('optional'), LynBool(C.ParamDefaults[I] <> '')]);
    if C.ParamDefaults[I] <> '' then One['default'] := LynStr(C.ParamDefaults[I]);
    Params.Push(One);
  end;
  Callers := LynArr;
  if Kind = 'rpc' then
    for I := 0 to High(Compiled) do
      for J := 0 to High(Compiled[I].Components) do
        for K := 0 to High(Compiled[I].Components[J].Needs.Rpcs) do
          if SameText(Compiled[I].Components[J].Needs.Rpcs[K], Name) then
          begin
            Callers.Push(LynStr(Compiled[I].Components[J].Name));
            Break;
          end;
  T := Trim(StringReplace(StringReplace(C.HeaderText, #10, ' ', [rfReplaceAll]), '  ', ' ', [rfReplaceAll]));
  Result := LynObj([LynStr('kind'), LynStr(Kind), LynStr('name'), LynStr(Name), LynStr('file'), LynStr(FileName), LynStr('line'), LynInt(C.Line), LynStr('attributes'), Attrs,
    LynStr('params'), Params, LynStr('callers'), Callers, LynStr('signature'), LynStr(TrimRightSet(T, [';', ' ']))]);
  if not C.HasAdmin then Exit;
  Admin := LynObj([LynStr('fields'), Fields]);
  for Word_ in TStringArray.Create('group', 'type', 'title', 'description', 'icon', 'order', 'ability', 'confirm', 'danger', 'autoload', 'submitlabel', 'columns', 'params', 'groupicon', 'grouporder', 'groupdescription', 'hidden') do
    if LynExtractDirectiveArg(C.AdminArgs, Word_, #0) <> #0 then Admin[Word_] := LynStr(LynExtractDirectiveArg(C.AdminArgs, Word_));
  Result['admin'] := Admin;
end;

function RunTool(const Tool: AnsiString; const Args: array of AnsiString; out OutputText: AnsiString): Boolean;
var
  P: TProcess;
  I: SizeInt;
  Buf: array[0..4095] of Byte;
  Got: LongInt;
  SB: TStringBuilder;
begin
  OutputText := '';
  P := TProcess.Create(nil);
  SB := TStringBuilder.Create(512);
  try
    P.Executable := Tool;
    for I := 0 to High(Args) do P.Parameters.Add(Args[I]);
    P.Options := [poUsePipes, poStderrToOutPut];
    P.Execute;
    while P.Running or (P.Output.NumBytesAvailable > 0) do
    begin
      if P.Output.NumBytesAvailable > 0 then
      begin
        Got := P.Output.Read(Buf[0], SizeOf(Buf));
        if Got > 0 then SB.Append(Copy(PAnsiChar(@Buf[0]), 1, Got));
      end
      else
        Sleep(10);
    end;
    OutputText := SB.ToString;
    Result := P.ExitStatus = 0;
  finally
    SB.Free;
    P.Free;
  end;
end;

var
  GCompiling: cint = -1;

{ The app's own units may take the address of a function of a .lynpa file, and declare records that one is given }
procedure LookAtUnits(Project: TLynProject; const Root: AnsiString);
var
  Files: TStringArray;
  I: SizeInt;
begin
  Files := LynDiscoverFiles(Root, '.pas');
  for I := 0 to High(Files) do
    if Pos('/.lyn-cache/', Files[I]) = 0 then Project.Params.Look(LynReadFileText(Files[I]), True);
end;

function CheckProject(const RootDir: AnsiString; CompileNative: Boolean; const BuildTo: AnsiString): TLynCheckResult;
var
  Cfg: TLynConfig;
  AbsRoot, PagesAbs, CacheDir, GenDir, BinDir, UnitsDir, FwRoot, FwSrc, FwUnits: AnsiString;
  Files, Sources, Units, Pas, More, Args: TStringArray;
  Uses_: array of TStringArray;
  AllDecls: array of TLynDeclArray;
  Project: TLynProject;
  I, J, K: SizeInt;
  BootUnit, BootPath, EntryFile, HashSrc, HashHex, BinFile, FpcOut: AnsiString;
  CF: TLynCompiledFile;
  EntrySB, UsesSB, RegSB: TStringBuilder;
  Comp: TLynCompiledComponent;
  RoutePath, SrcDir, PNamesPas, PTypesPas, AdmDesc, AdmIcon, AdmConf: AnsiString;
  HasBoot, AdmDanger, ForBuild: Boolean;
  CompTotal: Integer;
  Seen, PermsAt: TLynVal;

  procedure AddError(E: Exception; const FileName: AnsiString);
  begin
    if E is ELynCompileError then
      Result.Errors.Push(LynObj([LynStr('code'), LynStr(ELynCompileError(E).Code), LynStr('file'), LynStr(ELynCompileError(E).FileName),
        LynStr('line'), LynInt(ELynCompileError(E).Line), LynStr('message'), LynStr(E.Message)]))
    else
      Result.Errors.Push(LynObj([LynStr('code'), LynStr('COMPILE'), LynStr('file'), LynStr(FileName), LynStr('line'), LynInt(1), LynStr('message'), LynStr(E.Message)]));
  end;

  procedure Forget(const Unit_: AnsiString);
  begin
    DeleteFile(LynJoinPath(UnitsDir, LowerCase(Unit_) + '.ppu'));
    DeleteFile(LynJoinPath(UnitsDir, LowerCase(Unit_) + '.o'));
  end;

  { app_<16 hex digits> }
  function IsProgram(const Name: AnsiString): Boolean;
  var
    N: SizeInt;
  begin
    Result := Length(Name) = 20;
    for N := 5 to Length(Name) do Result := Result and (Name[N] in ['0'..'9', 'a'..'f']);
  end;

  { What earlier compiles left: units of files that are gone, and all but the last few programs. Only what lynpa made: with
    "cache": "." the folders gen/ and bin/ are the app's own }
  procedure CleanUp(const Keep: AnsiString);
  var
    SR: TSearchRec;
    N: SizeInt;
    Known: Boolean;
    Old: TStringList;
  begin
    if FindFirst(LynJoinPath(GenDir, '*.pas'), faAnyFile, SR) = 0 then
    try
      repeat
        Known := False;
        for N := 0 to High(Result.Compiled) do Known := Known or SameText(Result.Compiled[N].UnitName + '.pas', SR.Name);
        // (each unit is written after the list of its lines)
        if Known or not FileExists(LynJoinPath(GenDir, ChangeFileExt(SR.Name, '.lines'))) then Continue;
        DeleteFile(LynJoinPath(GenDir, SR.Name));
        DeleteFile(LynJoinPath(GenDir, ChangeFileExt(SR.Name, '.lines')));
        Forget(ChangeFileExt(SR.Name, ''));
      until FindNext(SR) <> 0;
    finally
      FindClose(SR);
    end;
    Old := TStringList.Create;
    try
      Old.Sorted := True;
      if FindFirst(LynJoinPath(BinDir, 'app_*'), faAnyFile, SR) = 0 then
      try
        repeat
          if (SR.Name <> Keep) and IsProgram(SR.Name) then Old.Add(FormatDateTime('yyyymmddhhnnss', SR.TimeStamp) + SR.Name);
        until FindNext(SR) <> 0;
      finally
        FindClose(SR);
      end;
      for N := 0 to Old.Count - 5 do DeleteFile(LynJoinPath(BinDir, Copy(Old[N], 15, 100)));
    finally
      Old.Free;
    end;
  end;

  { Below the app's folder: the binary holds no path of the computer that made it }
  function RelPath(const Path: AnsiString): AnsiString;
  begin
    if Path = AbsRoot then Result := ''
    else if Copy(Path, 1, Length(AbsRoot) + 1) = AbsRoot + '/' then Result := Copy(Path, Length(AbsRoot) + 2, Length(Path))
    else Result := ExtractFileName(Path);
  end;

  { A name of another .lynpa file that this one doesn't use }
  procedure SayWhere(var Msg: AnsiString);
  const
    SAYS = 'Identifier not found "';
    TWICE = 'Duplicate identifier "';
  var
    Name: AnsiString;
    N, U: SizeInt;
  begin
    if Pos(TWICE, Msg) = 1 then
    begin
      Name := Copy(Msg, Length(TWICE) + 1, Length(Msg));
      Name := Copy(Name, 1, Pos('"', Name) - 1);
      for U := 0 to High(Result.Compiled) do
        for N := 0 to High(Result.Compiled[U].Components) do
          if SameText(Result.Compiled[U].Components[N].Name, Name) then
          begin
            Msg := Msg + '. The function ' + Result.Compiled[U].Components[N].Name + ' has this name: in Pascal small and capital letters are the same';
            Exit;
          end;
    end;
    if Pos(SAYS, Msg) <> 1 then Exit;
    Name := Copy(Msg, Length(SAYS) + 1, Length(Msg));
    Name := Copy(Name, 1, Pos('"', Name) - 1);
    for U := 0 to High(Result.Compiled) do
      for N := 0 to High(Result.Compiled[U].Components) do
        if SameText(Result.Compiled[U].Components[N].Name, Name) then
          if Pos('lp_', Result.Compiled[U].UnitName) = 1 then
            begin Msg := Msg + '. It is in ' + RelPath(Result.Compiled[U].SourceFile) + ': give that file a name with // @Unit(''my_parts'') at its top, and write uses my_parts; at the top of this one'; Exit; end
          else
            begin Msg := Msg + '. It is in ' + RelPath(Result.Compiled[U].SourceFile) + ': write uses ' + Result.Compiled[U].UnitName + '; at the top of this file'; Exit; end;
  end;

  { Markup becomes one statement of Pascal, so the compiler names the line where it starts. When that line doesn't have
    the name the message is about, the first one below it that does is meant, up to the end of the function }
  function NamedBelow(const FileName: AnsiString; Line: Integer; const Msg: AnsiString): Integer;
  var
    SL: TStringList;
    Name: AnsiString;
    I: SizeInt;

    function Holds(const S: AnsiString): Boolean;
    var
      P: SizeInt;
    begin
      Result := False;
      P := Pos(Name, LowerCase(S));
      while P > 0 do
      begin
        if ((P = 1) or not (S[P - 1] in ['a'..'z', 'A'..'Z', '0'..'9', '_'])) and
           ((P + Length(Name) > Length(S)) or not (S[P + Length(Name)] in ['a'..'z', 'A'..'Z', '0'..'9', '_'])) then Exit(True);
        P := PosEx(Name, LowerCase(S), P + 1);
      end;
    end;

  begin
    Result := Line;
    if (Pos('Identifier not found "', Msg) <> 1) or not FileExists(FileName) then Exit;
    Name := LowerCase(Copy(Msg, 23, Length(Msg)));
    Name := Copy(Name, 1, Pos('"', Name) - 1);
    if Name = '' then Exit;
    SL := TStringList.Create;
    try
      SL.LoadFromFile(FileName);
      for I := Line - 1 to SL.Count - 1 do
      begin
        if Holds(SL[I]) then Exit(I + 1);
        if LowerCase(Copy(SL[I], 1, 4)) = 'end;' then Exit;
      end;
    finally
      SL.Free;
    end;
  end;

  { What the Pascal compiler says, at the place in the .lynpa file the line comes from }
  procedure AddFpcErrors(const Text: AnsiString);
  var
    SL: TStringList;
    N, U: SizeInt;
    Line, FileName, Word_, Rest: AnsiString;
    P1, P2, At: Integer;
  begin
    SL := TStringList.Create;
    try
      SL.Text := Text;
      for N := 0 to SL.Count - 1 do
      begin
        Line := SL[N];
        P2 := Pos(') Error: ', Line);
        Word_ := ') Error: ';
        if P2 = 0 then
        begin
          P2 := Pos(') Fatal: ', Line);
          Word_ := ') Fatal: ';
        end;
        P1 := Pos('(', Line);
        if (P1 = 0) or (P2 < P1) then Continue;
        FileName := Copy(Line, 1, P1 - 1);
        Rest := Copy(Line, P2 + Length(Word_), Length(Line));
        if (Pos('There were ', Rest) = 1) and (Result.Errors.Len > 0) then Continue;
        At := StrToIntDef(Copy(Line, P1 + 1, Pos(',', Copy(Line, P1 + 1, 20)) - 1), 1);
        for U := 0 to High(Result.Compiled) do
          if SameText(ExtractFileName(FileName), Result.Compiled[U].UnitName + '.pas') then
          begin
            if (At < Length(Result.Compiled[U].LineMap)) and (Result.Compiled[U].LineMap[At] > 0) then At := Result.Compiled[U].LineMap[At] else At := 1;
            FileName := Result.Compiled[U].SourceFile;
            At := NamedBelow(FileName, At, Rest);
          end;
        for U := 0 to High(Pas) do
          if SameText(ExtractFileName(FileName), ExtractFileName(Pas[U])) then FileName := Pas[U];
        SayWhere(Rest);
        Result.Errors.Push(LynObj([LynStr('code'), LynStr('FPC'), LynStr('file'), LynStr(FileName), LynStr('line'), LynInt(At), LynStr('message'), LynStr(Rest)]));
      end;
    finally
      SL.Free;
    end;
    if Result.Errors.Len = 0 then
      Result.Errors.Push(LynObj([LynStr('code'), LynStr('FPC'), LynStr('file'), LynStr(EntryFile), LynStr('line'), LynInt(1), LynStr('message'), LynStr(Trim(Text))]));
  end;

  { A file in the pages folder without @Page is a page by its name: which of its components? }
  function IsItsPage(const F: TLynCompiledFile; const C: TLynCompiledComponent): Boolean;
  var
    N, Count: SizeInt;
  begin
    Count := 0;
    for N := 0 to High(F.Components) do
      case F.Components[N].Kind of
        dkPage, dkLayout, dkNotFound: Exit(False);
        dkComponent: Inc(Count);
      end;
    Result := (Count = 1) or SameText(C.Name, ChangeFileExt(ExtractFileName(F.SourceFile), ''));
  end;

  function Says(const C: TLynCompiledComponent; const Directive: AnsiString): Boolean;
  var
    N: SizeInt;
  begin
    Result := False;
    for N := 0 to High(C.Directives) do Result := Result or (C.Directives[N].Name = Directive);
  end;

  function NameList(const Names: TStringArray): AnsiString;
  var
    N: SizeInt;
  begin
    Result := '[';
    for N := 0 to High(Names) do
    begin
      if N > 0 then Result := Result + ', ';
      Result := Result + PasLit(Names[N]);
    end;
    Result := Result + ']';
  end;

  procedure RegisterAsset(const Name, JsCode: AnsiString; const Needs: TLynNeeds);
  var
    M: AnsiString;
  begin
    M := '';
    if Needs.Blocks then M := M + ', lmBlocks';
    if Needs.Components then M := M + ', lmComponents';
    if Needs.Context then M := M + ', lmContext';
    if Needs.Live then M := M + ', lmLive';
    if Needs.Call then M := M + ', lmCall';
    if Needs.Server then M := M + ', lmServer';
    if Needs.Nav then M := M + ', lmNav';
    RegSB.Append('  LynRegisterCompAsset(' + PasLit(Name) + ', ' + PasLongStrExpr(JsCode) + ', ' + NameList(Needs.Builtins) + ', ' +
      NameList(Needs.Assets) + ', [' + Copy(M, 3, Length(M)) + ']);' + #10);
  end;

begin
  Result := Default(TLynCheckResult);
  Result.Errors := LynArr;
  AbsRoot := ExpandFileName(RootDir);
  if FileExists(AbsRoot) and (not DirectoryExists(AbsRoot)) then
  begin
    SetLength(Files, 1);
    Files[0] := AbsRoot;
    AbsRoot := ExtractFileDir(AbsRoot);
    Cfg := LynReadConfig(AbsRoot);
    PagesAbs := AbsRoot;
  end
  else
  begin
    Cfg := LynReadConfig(AbsRoot);
    PagesAbs := ExpandFileName(LynJoinPath(AbsRoot, Cfg.PagesDir));
    Files := LynSourceFiles(Cfg);
    for I := 0 to High(Cfg.Problems) do
      Result.Errors.Push(LynObj([LynStr('code'), LynStr('LYN30'), LynStr('file'), LynStr('lyn.json'), LynStr('line'), LynInt(1), LynStr('message'), LynStr(Cfg.Problems[I])]));
    for I := 0 to High(Cfg.SourceDirs) do
      if not DirectoryExists(LynJoinPath(AbsRoot, Cfg.SourceDirs[I])) then
        Result.Errors.Push(LynObj([LynStr('code'), LynStr('LYN30'), LynStr('file'), LynStr('lyn.json'), LynStr('line'), LynInt(1), LynStr('message'), LynStr('"sources": there is no folder ' + Cfg.SourceDirs[I])]));
  end;
  Result.FileCount := Length(Files);

  // Pass 1: what every file declares. Pass 2: each file, knowing all of it
  HashSrc := LynReadFileText(LynJoinPath(AbsRoot, 'lyn.json'));
  SetLength(Result.Compiled, Length(Files));
  AllDecls := nil;
  Sources := nil;
  Uses_ := nil;
  Units := nil;
  SetLength(AllDecls, Length(Files));
  SetLength(Sources, Length(Files));
  SetLength(Uses_, Length(Files));
  SetLength(Units, Length(Files));
  Project := TLynProject.Create;
  try
    for I := 0 to High(Files) do
      try
        Sources[I] := LynNormalSource(LynReadFileText(Files[I]));
        HashSrc := HashSrc + #0 + Files[I] + #0 + Sources[I];
        AllDecls[I] := LynParseDeclarations(Sources[I], Files[I], Units[I], Uses_[I]);
        if Units[I] = '' then Units[I] := MakeUniqueUnitName(AbsRoot, Files[I]);
        Project.AddSource(Sources[I], Files[I], AllDecls[I]);
      except
        on E: Exception do AddError(E, Files[I]);
      end;
    LookAtUnits(Project, AbsRoot);
    if Result.Errors.Len = 0 then
    begin
      for I := 0 to High(Files) do
        try
          Result.Compiled[I] := LynCompileInProject(Project, Sources[I], Files[I], AllDecls[I], Units[I], Uses_[I]);
        except
          on E: Exception do AddError(E, Files[I]);
        end;
      if Result.Errors.Len = 0 then
        for I := 0 to High(Files) do LynAddForms(Project, Result.Compiled[I]);
    end;
  finally
    Project.Free;
  end;

  if Result.Errors.Len > 0 then
  begin
    Result.Ok := False;
    Exit;
  end;

  PermsAt := LynObj;
  for I := 0 to High(Files) do LynAddPermissionSources(PermsAt, Sources[I], RelPath(Files[I]), AllDecls[I]);

  // In Pascal a unit's name is a name like any other: with a function of that name, one hides the other
  for I := 0 to High(Result.Compiled) do
  begin
    FpcOut := '';
    if not IsValidIdent(Result.Compiled[I].UnitName) then FpcOut := 'isn''t a name that a Pascal unit can have';
    for J := 0 to I - 1 do
      if SameText(Units[I], Units[J]) then FpcOut := 'is there already, in ' + RelPath(Files[J]);
    for J := 0 to High(Files) do
      for K := 0 to High(Result.Compiled[J].Components) do
        if SameText(Result.Compiled[J].Components[K].Name, Units[I]) then
          FpcOut := 'is also the name of a function, in ' + RelPath(Files[J]) + '. Call the unit something else: // @Unit(''' + LowerCase(Units[I]) + '_ui'')';
    if FpcOut <> '' then
      Result.Errors.Push(LynObj([LynStr('code'), LynStr('LYN20'), LynStr('file'), LynStr(Files[I]), LynStr('line'), LynInt(1),
        LynStr('message'), LynStr('The unit name ' + Units[I] + ' ' + FpcOut)]));
  end;

  // A guard that nobody asks would be worse than none
  for I := 0 to High(Result.Compiled) do
    for J := 0 to High(Result.Compiled[I].Components) do
    begin
      Comp := Result.Compiled[I].Components[J];
      if not Comp.HasAuth and (Comp.PermKey = '') and (Comp.RateLimitMax = 0) and (Comp.MiddlewareName = '') then Continue;
      if (Comp.Kind in [dkLayout, dkNotFound, dkHelper]) or
        ((Comp.Kind = dkComponent) and not ((Cfg.PagesDir <> '') and (Pos(PagesAbs + '/', ExpandFileName(Result.Compiled[I].SourceFile)) = 1) and IsItsPage(Result.Compiled[I], Comp))) then
        Result.Errors.Push(LynObj([LynStr('code'), LynStr('LYN22'), LynStr('file'), LynStr(Result.Compiled[I].SourceFile), LynStr('line'), LynInt(Comp.Line),
          LynStr('message'), LynStr(Comp.Name + ' is no page, route or function for the browser, so nobody would ask its @Auth, @Permission, @RateLimit or @Middleware. ' +
            'For a part of a page write {if LynAuthCheck then ... else null}, or permission="..." on the element')]));
    end;
  if Result.Errors.Len > 0 then
  begin
    Result.Ok := False;
    Exit;
  end;

  // Two pages with one address: one of them would never be seen
  Seen := LynObj;
  for I := 0 to High(Result.Compiled) do
    for J := 0 to High(Result.Compiled[I].Components) do
    begin
      Comp := Result.Compiled[I].Components[J];
      if Comp.Kind in [dkLayout, dkNotFound] then
      begin
        // One of a kind for each folder
        RoutePath := IfThen(Comp.Kind = dkLayout, 'layout', '404 page') + ' for the folder ' + RelPath(ExtractFileDir(ExpandFileName(Result.Compiled[I].SourceFile)));
        if Seen.Has(RoutePath) then
          Result.Errors.Push(LynObj([LynStr('code'), LynStr('LYN22'), LynStr('file'), LynStr(Result.Compiled[I].SourceFile), LynStr('line'), LynInt(Comp.Line),
            LynStr('message'), LynStr('There is more than one ' + RoutePath + ': in ' + RelPath(Result.Compiled[I].SourceFile) + ' and in ' + Seen.GetStr(RoutePath))]))
        else Seen[RoutePath] := LynStr(RelPath(Result.Compiled[I].SourceFile));
        Continue;
      end;
      if not ((Comp.Kind = dkPage) or (Comp.Kind = dkComponent) and (Cfg.PagesDir <> '') and (Pos(PagesAbs + '/', ExpandFileName(Result.Compiled[I].SourceFile)) = 1) and IsItsPage(Result.Compiled[I], Comp)) then Continue;
      RoutePath := Comp.RoutePath;
      if RoutePath = '' then RoutePath := LynFileToRoute(PagesAbs, Result.Compiled[I].SourceFile);
      if Seen.Has(RoutePath) then
        Result.Errors.Push(LynObj([LynStr('code'), LynStr('LYN22'), LynStr('file'), LynStr(Result.Compiled[I].SourceFile), LynStr('line'), LynInt(Comp.Line),
          LynStr('message'), LynStr('The page ' + RoutePath + ' is there twice: ' + RelPath(Result.Compiled[I].SourceFile) + ' and ' + Seen.GetStr(RoutePath))]))
      else Seen[RoutePath] := LynStr(RelPath(Result.Compiled[I].SourceFile));
    end;
  if Result.Errors.Len > 0 then
  begin
    Result.Ok := False;
    Exit;
  end;

  // On a disk that takes ui/pages for ui/Pages the app would only work there
  if Cfg.PagesDir <> '' then
    for I := 0 to High(Files) do
      if (Copy(Files[I], 1, Length(PagesAbs) + 1) <> PagesAbs + '/') and SameText(Copy(Files[I], 1, Length(PagesAbs) + 1), PagesAbs + '/') then
      begin
        Result.Errors.Push(LynObj([LynStr('code'), LynStr('LYN30'), LynStr('file'), LynStr('lyn.json'), LynStr('line'), LynInt(1),
          LynStr('message'), LynStr('"pages" says ' + Cfg.PagesDir + ', but the folder is called ' + RelPath(Copy(Files[I], 1, Length(PagesAbs))))]));
        Exit;
      end;

  if not CompileNative then
  begin
    Result.Ok := True;
    Exit;
  end;

  // Pass 3: write generated .pas units + app entrypoint and compile native binary with FPC!
  CacheDir := LynJoinPath(AbsRoot, Cfg.CacheDir);
  GenDir := LynJoinPath(CacheDir, 'gen');
  BinDir := LynJoinPath(CacheDir, 'bin');
  UnitsDir := LynJoinPath(CacheDir, 'units');
  LynEnsureDir(GenDir);
  LynEnsureDir(BinDir);
  LynEnsureDir(UnitsDir);

  HasBoot := False;
  BootUnit := '';
  if Cfg.BootstrapFile <> '' then
  begin
    BootPath := LynJoinPath(AbsRoot, Cfg.BootstrapFile);
    if FileExists(BootPath) then
    begin
      HasBoot := True;
      BootUnit := ChangeFileExt(ExtractFileName(BootPath), '');
    end
    else
    begin
      Result.Errors.Push(LynObj([LynStr('code'), LynStr('LYN30'), LynStr('file'), LynStr('lyn.json'), LynStr('line'), LynInt(1),
        LynStr('message'), LynStr('"bootstrap": there is no ' + Cfg.BootstrapFile)]));
      Exit;
    end;
  end;

  // Another lynpa may be compiling this app too (dev, and a check in a second terminal): one after the other
  GCompiling := FpOpen(LynJoinPath(CacheDir, 'compile.lock'), O_RDWR or O_CREAT, &600);
  if GCompiling >= 0 then
  begin
    fpfcntl(GCompiling, F_SETFD, FD_CLOEXEC);
    fpFlock(GCompiling, LOCK_EX);
  end;

  // Everything the binary is made of: the app's own units and the framework's too
  FwRoot := LynFindFrameworkRoot;
  Pas := LynDiscoverFiles(AbsRoot, '.pas');
  for I := 0 to High(Pas) do
    if Pos(CacheDir + '/', Pas[I]) <> 1 then HashSrc := HashSrc + #0 + Pas[I] + #0 + LynReadFileText(Pas[I]);
  // More options for fpc, such as -gh for the heap trace
  More := SplitString(Trim(LynEnv('LYN_FPC_OPTIONS', '')), ' ');
  HashSrc := HashSrc + #0 + LynEnv('LYN_FPC_OPTIONS', '');
  Sources := LynDiscoverFiles(LynJoinPath(FwRoot, 'src'), '.pas');
  for I := 0 to High(Sources) do HashSrc := HashSrc + #0 + LynReadFileText(Sources[I]);
  HashHex := Copy(LynSha256Hex(HashSrc + #0 + AbsRoot), 1, 16);
  ForBuild := BuildTo <> '';
  BinFile := LynJoinPath(BinDir, 'app_' + HashHex);
  if not ForBuild and FileExists(BinFile) then
  begin
    Result.BinaryPath := BinFile;
    Result.Ok := True;
    Exit;
  end;

  CleanUp('app_' + HashHex);
  // (fpc takes a unit as unchanged when it was written within two seconds of the one before)
  for I := 0 to High(Pas) do Forget(ChangeFileExt(ExtractFileName(Pas[I]), ''));
  for I := 0 to High(Result.Compiled) do
  begin
    LynKeepLines(LynJoinPath(GenDir, Result.Compiled[I].UnitName + '.lines'), RelPath(Result.Compiled[I].SourceFile), Result.Compiled[I].LineMap);
    BinFile := LynJoinPath(GenDir, Result.Compiled[I].UnitName + '.pas');
    if LynReadFileText(BinFile) = Result.Compiled[I].PascalCode then Continue;
    Forget(Result.Compiled[I].UnitName);
    LynWriteFileText(BinFile, Result.Compiled[I].PascalCode);
    if Result.Compiled[I].JsCode <> '' then
      LynWriteFileText(LynJoinPath(GenDir, Result.Compiled[I].UnitName + '.js'), Result.Compiled[I].JsCode);
    if Result.Compiled[I].SourceMapJson <> '' then
      LynWriteFileText(LynJoinPath(GenDir, Result.Compiled[I].UnitName + '.js.map'), Result.Compiled[I].SourceMapJson);
  end;

  if ForBuild then BinFile := BuildTo else BinFile := LynJoinPath(BinDir, 'app_' + HashHex);

  UsesSB := TStringBuilder.Create(256);
  RegSB := TStringBuilder.Create(1024);
  EntrySB := TStringBuilder.Create(2048);
  CompTotal := 0;
  try
    UsesSB.Append('  cthreads, SysUtils, Classes, lyn_types, lyn_config, lyn_db, lyn_auth, lyn_http, lyn_batteries, lyn_runtime, lyn_server');
    if HasBoot then UsesSB.Append(', ' + BootUnit);
    for I := 0 to High(Result.Compiled) do
      UsesSB.Append(', ' + Result.Compiled[I].UnitName);

    for I := 0 to PermsAt.Len - 1 do
    begin
      RegSB.Append('  LynPermRegister(' + PasLit(LynPairAt(PermsAt, I).Key) + ', ' + PasLit(LynPairAt(PermsAt, I).Key) + ', ''App'');' + #10);
      RegSB.Append('  LynRegisterMeta(' + PasLongStrExpr(LynObj([LynStr('kind'), LynStr('permission'), LynStr('name'), LynStr(LynPairAt(PermsAt, I).Key), LynStr('sources'), LynPairAt(PermsAt, I).Val]).ToJson) + ');' + #10);
    end;

    for I := 0 to High(Result.Compiled) do
    begin
      CF := Result.Compiled[I];
      for J := 0 to High(CF.Permissions) do
        if not PermsAt.Has(CF.Permissions[J]) then RegSB.Append('  LynPermRegister(' + PasLit(CF.Permissions[J]) + ', ' + PasLit(CF.Permissions[J]) + ', ''App'');' + #10);

      for J := 0 to High(CF.Components) do
      begin
        Comp := CF.Components[J];
        if Comp.Kind in [dkComponent, dkPage, dkLayout, dkNotFound] then Inc(CompTotal);
        case Comp.Kind of
          dkPage, dkComponent: FpcOut := 'page';
          dkLayout: FpcOut := 'layout';
          dkRoute: FpcOut := 'route';
          dkRpc: FpcOut := 'rpc';
        else
          FpcOut := '';
        end;
        if (FpcOut <> '') and ((Comp.Kind <> dkComponent) or (Cfg.PagesDir <> '') and (Pos(PagesAbs + '/', ExpandFileName(CF.SourceFile)) = 1) and IsItsPage(CF, Comp)) then
          RegSB.Append('  LynRegisterMeta(' + PasLongStrExpr(MetaOf(FpcOut, Comp.Name, RelPath(CF.SourceFile), Comp, Result.Compiled).ToJson) + ');' + #10);
        if Comp.PermKey <> '' then
          RegSB.Append('  LynPermRegister(' + PasLit(Comp.PermKey) + ', ' + PasLit(Comp.PermLabel) + ', ' + PasLit(Comp.PermGroup) + ');' + #10);

        if Comp.JsCode <> '' then RegisterAsset(Comp.Name, Comp.JsCode, Comp.Needs);
        if Comp.FormJs <> '' then
          if Comp.Kind = dkHelper then RegisterAsset('fn:' + LowerCase(Comp.Name), Comp.FormJs, Comp.FormNeeds)
          else RegisterAsset('comp:' + Comp.Name, Comp.FormJs, Comp.FormNeeds);

        SrcDir := RelPath(ExtractFileDir(ExpandFileName(CF.SourceFile)));
        if Comp.Kind = dkLayout then
          RegSB.Append('  LynRegisterLayout(' + PasLit(Comp.Name) + ', ' + PasLit(SrcDir) + ', @' + CF.UnitName + '.__lyn_render_' + Comp.Name + ');' + #10)
        else if Comp.Kind = dkNotFound then
          RegSB.Append('  LynRegisterNotFound(' + PasLit(Comp.Name) + ', @' + CF.UnitName + '.__lyn_render_' + Comp.Name + ');' + #10)
        else if (Comp.Kind = dkPage) or ((Comp.Kind = dkComponent) and (Cfg.PagesDir <> '') and (Pos(PagesAbs + '/', ExpandFileName(CF.SourceFile)) = 1) and IsItsPage(CF, Comp)) then
        begin
          RoutePath := Comp.RoutePath;
          if RoutePath = '' then RoutePath := LynFileToRoute(PagesAbs, CF.SourceFile);
          RegSB.Append('  LynRegisterPage(' + PasLit(RoutePath) + ', ' + PasLit(Comp.Name) + ', ' + PasLit(SrcDir) + ', @' + CF.UnitName + '.__lyn_render_' + Comp.Name + ', ' +
            BoolToStr(Comp.HasAuth, True) + ', ' + PasLit(Comp.AuthRole) + ', ' + PasLit(Comp.PermKey) + ', ' + PasLit(Comp.MiddlewareName) + ', ' + IntToStr(Comp.RateLimitMax) + ', ' + IntToStr(Comp.RateLimitPer) + ');' + #10);
        end
        else if Comp.Kind = dkRoute then
          RegSB.Append('  LynRegisterApiRoute(' + PasLit(Comp.RouteMethod) + ', ' + PasLit(Comp.RoutePath) + ', ' + PasLit(Comp.Name) + ', @' + CF.UnitName + '.' + Comp.Name + ', ' +
            BoolToStr(Comp.HasAuth, True) + ', ' + PasLit(Comp.AuthRole) + ', ' + PasLit(Comp.PermKey) + ', ' + IntToStr(Comp.RateLimitMax) + ', ' + IntToStr(Comp.RateLimitPer) + ');' + #10)
        else if Comp.Kind = dkRpc then
        begin
          RegSB.Append('  LynRegisterRpc(' + PasLit(Comp.Name) + ', @' + CF.UnitName + '.__lyn_rpc_' + Comp.Name + ', ' +
            BoolToStr(Comp.IsPublic, True) + ', ' + BoolToStr(Comp.HasAuth, True) + ', ' + PasLit(Comp.AuthRole) + ', ' + PasLit(Comp.PermKey) + ', ' +
            IntToStr(Comp.RateLimitMax) + ', ' + IntToStr(Comp.RateLimitPer) + ', ' + PasLit(Comp.ServiceName) + ', ' +
            BoolToStr(Comp.HasAdmin, True) + ', ' +
            PasLit(LynExtractDirectiveArg(Comp.AdminArgs, 'group', 'Dashboard')) + ', ' +
            PasLit(LynExtractDirectiveArg(Comp.AdminArgs, 'type', 'table')) + ', ' +
            PasLit(LynExtractDirectiveArg(Comp.AdminArgs, 'title', Comp.Name)) + ', ' +
            IntToStr(StrToIntDef(LynExtractDirectiveArg(Comp.AdminArgs, 'order', '10'), 10)) + ');' + #10);

          PNamesPas := '[';
          PTypesPas := '[';
          for K := 0 to High(Comp.ParamNames) do
          begin
            if K > 0 then begin PNamesPas := PNamesPas + ', '; PTypesPas := PTypesPas + ', '; end;
            PNamesPas := PNamesPas + PasLit(Comp.ParamNames[K]);
            PTypesPas := PTypesPas + PasLit(Comp.ParamTypes[K]);
          end;
          PNamesPas := PNamesPas + ']';
          PTypesPas := PTypesPas + ']';
          AdmDesc := LynExtractDirectiveArg(Comp.AdminArgs, 'description', '');
          AdmIcon := LynExtractDirectiveArg(Comp.AdminArgs, 'icon', '');
          AdmConf := LynExtractDirectiveArg(Comp.AdminArgs, 'confirm', '');
          AdmDanger := LowerCase(LynExtractDirectiveArg(Comp.AdminArgs, 'danger', 'false')) = 'true';
          RegSB.Append('  LynRegisterRpcMeta(' + PasLit(Comp.Name) + ', ' + PNamesPas + ', ' + PTypesPas + ', ' +
            PasLit(RelPath(CF.SourceFile)) + ', ' + IntToStr(Comp.Line) + ', ' +
            PasLit(AdmDesc) + ', ' + PasLit(AdmIcon) + ', ' + PasLit(AdmConf) + ', ' + BoolToStr(AdmDanger, True) + ');' + #10);
        end;

        if (Comp.Kind = dkRpc) and Comp.HasAdmin and not Comp.IsPublic and not Says(Comp, 'rpc') and not Says(Comp, 'server') then
          RegSB.Append('  LynRegisterAdminOnly(' + PasLit(Comp.Name) + ');' + #10);
        // (a page's stands in its own line)
        if (Comp.Kind in [dkRpc, dkRoute]) and (Comp.MiddlewareName <> '') then
          RegSB.Append('  LynUseMiddleware(' + PasLit(Comp.Name) + ', ' + PasLit(Comp.MiddlewareName) + ');' + #10);
        if Comp.ScheduleExpr <> '' then
          RegSB.Append('  LynScheduleAdd(' + PasLit(Comp.Name) + ', ' + PasLit(Comp.ScheduleExpr) + ', @' + CF.UnitName + '.' + Comp.Name + ');' + #10);
      end;
    end;

    RegSB.Append('  GLynApp.TotalFilesCount := ' + IntToStr(Length(Result.Compiled)) + ';' + #10);
    RegSB.Append('  GLynApp.TotalComponentsCount := ' + IntToStr(CompTotal) + ';' + #10);

    EntrySB.Append('program lyn_app_entry;' + #10);
    EntrySB.Append('{$mode objfpc}{$H+}' + #10);
    EntrySB.Append('uses' + #10 + UsesSB.ToString + ';' + #10#10);
    EntrySB.Append('procedure Register;' + #10 + 'begin' + #10 + RegSB.ToString + 'end;' + #10#10);
    EntrySB.Append('begin' + #10);
    // A built app looks for its files next to itself, wherever it stands
    if ForBuild then EntrySB.Append('  LynRunApp('''', '''', ')
    else EntrySB.Append('  LynRunApp(' + PasLit(AbsRoot) + ', ' + PasLit(LynFindRuntimeDistDir) + ', ');
    if HasBoot then EntrySB.Append('@BootstrapInit') else EntrySB.Append('nil');
    EntrySB.Append(', @Register);' + #10 + 'end.' + #10);

    EntryFile := LynJoinPath(GenDir, 'lyn_app_entry.lpr');
    LynWriteFileText(EntryFile, EntrySB.ToString);
  finally
    UsesSB.Free;
    RegSB.Free;
    EntrySB.Free;
  end;

  FwSrc := LynJoinPath(FwRoot, 'src');
  FwUnits := LynJoinPath(FwRoot, 'build/units');

  // (range and overflow checks also in what is released: a mistake ends one request, not more)
  Args := [
    '-Mobjfpc', '-Sh', '-O1', '-Cr', '-Co', '-vw-', '-vn-', '-vh-',
    '-Fu' + FwUnits, '-Fu' + FwSrc,
    '-Fu' + LynJoinPath(FwSrc, 'Runtime'), '-Fu' + LynJoinPath(FwSrc, 'Config'),
    '-Fu' + LynJoinPath(FwSrc, 'Db'), '-Fu' + LynJoinPath(FwSrc, 'Http'),
    '-Fu' + LynJoinPath(FwSrc, 'Auth'), '-Fu' + LynJoinPath(FwSrc, 'Compiler'),
    '-Fu' + LynJoinPath(FwSrc, 'Dev'), '-Fu' + LynJoinPath(FwSrc, 'Admin'),
    '-Fu' + LynJoinPath(FwSrc, 'Lsp'), '-Fu' + LynJoinPath(FwSrc, 'Cli'),
    '-Fu' + LynJoinPath(FwSrc, 'Testing'),
    '-Fu' + GenDir, '-Fu' + AbsRoot,
    '-Fu' + LynJoinPath(AbsRoot, 'src'),
    '-Fu' + LynJoinPath(AbsRoot, 'app'),
    '-Fu' + LynJoinPath(AbsRoot, 'app/Models'),
    '-Fu' + LynJoinPath(AbsRoot, 'database/migrations'),
    '-FU' + UnitsDir,
    IfThen(ForBuild, '-Xs', '-gl'), {$IFDEF DARWIN}IfThen(ForBuild, '-Xs', '-gw2'),{$ENDIF}
    '-o' + BinFile,
    EntryFile
  ];
  for I := 0 to High(More) do if Trim(More[I]) <> '' then Insert([Trim(More[I])], Args, 0);
  if not RunTool('fpc', Args, FpcOut) then
  begin
    AddFpcErrors(FpcOut);
    Result.Ok := False;
    Exit;
  end;

  Result.BinaryPath := BinFile;
  Result.Ok := True;
end;

function LynCheckProject(const RootDir: AnsiString; CompileNative: Boolean; const BuildTo: AnsiString): TLynCheckResult;
var
  T0: QWord;
  Cfg: TLynConfig;
  Dir: AnsiString;
begin
  T0 := GetTickCount64;
  try
    Result := CheckProject(RootDir, CompileNative, BuildTo);
  finally
    if GCompiling >= 0 then FpClose(GCompiling);
    GCompiling := -1;
  end;
  if not CompileNative or (BuildTo <> '') or not DirectoryExists(RootDir) then Exit;
  // For Studio: how long it took, and what only the Pascal compiler sees
  try
    Cfg := LynReadConfig(ExpandFileName(RootDir));
    Dir := LynJoinPath(ExpandFileName(RootDir), Cfg.CacheDir);
    if DirectoryExists(Dir) then
      LynWriteFileText(LynJoinPath(Dir, 'last-compile.json'), LynObj([LynStr('durationMs'), LynInt(GetTickCount64 - T0), LynStr('compiledFiles'), LynInt(Result.FileCount), LynStr('totalFiles'), LynInt(Result.FileCount),
        LynStr('time'), LynStr(FormatDateTime('yyyy-mm-dd hh:nn:ss', Now)), LynStr('timestamp'), LynInt(DateTimeToUnix(Now, False)), LynStr('errors'), Result.Errors]).ToJson);
  except
    on E: Exception do ; // (then Studio doesn't show it)
  end;
end;

function LynCheckOneFile(const FilePath, Text: AnsiString): TLynCompiledFile;
var
  Root, Path, Src, Mine, UnitName: AnsiString;
  Files, Uses_, MyUses: TStringArray;
  Decls, MyDecls: TLynDeclArray;
  Project: TLynProject;
  I: SizeInt;
begin
  Path := ExpandFileName(FilePath);
  Root := ExtractFileDir(Path);
  while (Root <> '/') and (Root <> '') and not FileExists(LynJoinPath(Root, 'lyn.json')) do Root := ExtractFileDir(Root);
  if (Root = '/') or (Root = '') then
  begin
    Exit(LynCompileSource(Text, Path, nil));
  end;
  Mine := LynNormalSource(Text);
  Project := TLynProject.Create;
  try
    MyDecls := LynParseDeclarations(Mine, Path, UnitName, MyUses);
    if UnitName = '' then UnitName := MakeUniqueUnitName(Root, Path);
    Project.AddSource(Mine, Path, MyDecls);
    Files := LynSourceFiles(LynReadConfig(Root));
    for I := 0 to High(Files) do
      if Files[I] <> Path then
      begin
        Src := LynNormalSource(LynReadFileText(Files[I]));
        try
          Decls := LynParseDeclarations(Src, Files[I], UnitName, Uses_);
        except
          on E: ELynCompileError do Continue; // that file's own problem
        end;
        Project.AddSource(Src, Files[I], Decls);
      end;
    Result := LynCompileInProject(Project, Mine, Path, MyDecls, MakeUniqueUnitName(Root, Path), MyUses);
    LynAddForms(Project, Result);
  finally
    Project.Free;
  end;
end;

procedure LynPrintErrors(const Chk: TLynCheckResult);
var
  I: SizeInt;
begin
  for I := 0 to Chk.Errors.Len - 1 do
    WriteLn(StdErr, Chk.Errors.At[I].GetStr('file'), ':', Chk.Errors.At[I].GetInt('line'), ': [', Chk.Errors.At[I].GetStr('code'), '] ', Chk.Errors.At[I].GetStr('message'));
end;

procedure LynPrintNotes(const RootDir: AnsiString; const Chk: TLynCheckResult);
var
  Files, Said: TStringArray;
  Found: TLynValueParamArray;
  Text, Line, Name: AnsiString;
  I, J, K, N: SizeInt;
  Known: Boolean;
begin
  for I := 0 to High(Chk.Compiled) do
  begin
    Found := Chk.Compiled[I].ByValue;
    for J := 0 to High(Found) do
      WriteLn(StdErr, Chk.Compiled[I].SourceFile + ':' + IntToStr(Found[J].At) + ': note: write const ' + Found[J].Name + ': ' + Found[J].TypeName + ' in ' + Found[J].Routine +
        '() wherever its header stands, and in the function type it is used for. On ARM64, Free Pascal can free a record that is given by value while it is in use (docs/upgrading.md)');
  end;
  Text := ExcludeTrailingPathDelimiter(ExpandFileName(RootDir));
  if not DirectoryExists(Text) then Text := ExtractFileDir(Text);
  Files := LynDiscoverFiles(Text, '.pas');
  for I := 0 to High(Files) do
  begin
    if Pos('/.lyn-cache/', Files[I]) > 0 then Continue;
    Text := LynReadFileText(Files[I]);
    Found := LynFindValueParams(Text);
    Said := nil;
    for J := 0 to High(Found) do
    begin
      // (once for the interface and the body)
      Name := LowerCase(Found[J].Routine + ' ' + Found[J].Name);
      Known := False;
      for K := 0 to High(Said) do Known := Known or (Said[K] = Name);
      if Known then Continue;
      Insert([Name], Said, 0);
      N := 1;
      for K := 1 to Found[J].At - 1 do if Text[K] = #10 then Inc(N);
      Line := Files[I] + ':' + IntToStr(N) + ': note: write const ' + Found[J].Name + ': ' + Found[J].TypeName + ' in ' + Found[J].Routine +
        '(). On ARM64, Free Pascal can free a record that is given by value while it is in use (docs/upgrading.md)';
      WriteLn(StdErr, Line);
    end;
  end;
end;

{ Files and folders below From, without the ones whose names start with a dot and without links }
function CopyTree(const FromDir, ToDir: AnsiString): Integer;
var
  SR: TSearchRec;
begin
  Result := 0;
  if FindFirst(LynJoinPath(FromDir, '*'), faAnyFile or faSymLink, SR) <> 0 then Exit;
  try
    repeat
      if (SR.Name = '') or (SR.Name[1] = '.') or (fpReadLink(LynJoinPath(FromDir, SR.Name)) <> '') then Continue;
      if (SR.Attr and faDirectory) <> 0 then Result := Result + CopyTree(LynJoinPath(FromDir, SR.Name), LynJoinPath(ToDir, SR.Name))
      else
      begin
        LynEnsureDir(ToDir);
        LynWriteFileText(LynJoinPath(ToDir, SR.Name), LynReadFileText(LynJoinPath(FromDir, SR.Name)));
        Inc(Result);
      end;
    until FindNext(SR) <> 0;
  finally
    FindClose(SR);
  end;
end;

function Inside(const Path, Dir: AnsiString): Boolean;
begin
  Result := (Path = Dir) or (Copy(Path, 1, Length(Dir) + 1) = Dir + '/');
end;

function LynBuildProject(const RootDir, OutDir: AnsiString): Boolean;
var
  Chk: TLynCheckResult;
  Cfg: TLynConfig;
  Root, AbsOut, Server{$ifdef darwin}, Said{$endif}: AnsiString;

  { A folder of the app, at the same place in what is built }
  procedure Take(const Dir: AnsiString);
  begin
    if (Dir = '') or (Dir[1] = '/') or (Pos('..', Dir) > 0) or not DirectoryExists(LynJoinPath(Root, Dir)) then Exit;
    CopyTree(LynJoinPath(Root, Dir), LynJoinPath(AbsOut, Dir));
  end;

begin
  Result := False;
  Root := ExcludeTrailingPathDelimiter(ExpandFileName(RootDir));
  AbsOut := ExcludeTrailingPathDelimiter(ExpandFileName(OutDir));
  if not DirectoryExists(Root) then
  begin
    WriteLn(StdErr, 'lynpa build needs the folder of an app');
    Exit;
  end;
  Cfg := LynLoadConfig(Root);
  if Inside(Root, AbsOut) or Inside(AbsOut, LynJoinPath(Root, Cfg.PublicDir)) or FileExists(LynJoinPath(AbsOut, 'lyn.json')) and not FileExists(LynJoinPath(AbsOut, 'server')) then
  begin
    WriteLn(StdErr, 'Can''t build into ', OutDir, ': the app itself is there');
    Exit;
  end;
  LynEnsureDir(AbsOut);
  Server := LynJoinPath(AbsOut, 'server');
  if FileExists(Server) then DeleteFile(Server); // one that runs now goes on with its own file
  Chk := LynCheckProject(Root, True, Server);
  if not Chk.Ok then
  begin
    LynPrintErrors(Chk);
    Exit;
  end;
  {$ifdef darwin}
  // The linker leaves the folders of this computer in the symbols, for a debugger
  if not RunTool('strip', ['-S', '-x', Server], Said) then WriteLn(StdErr, 'strip: ', Trim(Said));
  {$endif}
  LynWriteFileText(LynJoinPath(AbsOut, 'lyn.json'), IfThen(FileExists(LynJoinPath(Root, 'lyn.json')), LynReadFileText(LynJoinPath(Root, 'lyn.json')), '{}' + #10));
  Take(Cfg.PublicDir);
  Take(Cfg.MigrationsDir);
  CopyTree(LynFindRuntimeDistDir, LynJoinPath(AbsOut, 'assets'));
  Result := True;
end;

{ An argument list for exec: it ends with nil }
function StringsToArgs(const A: array of AnsiString): PPAnsiChar;
var
  I: SizeInt;
begin
  Result := GetMem((Length(A) + 1) * SizeOf(PAnsiChar));
  for I := 0 to High(A) do Result[I] := StrNew(PAnsiChar(A[I]));
  Result[Length(A)] := nil;
end;

{ What the app is made of: a change of any name, size or time is a change of the app }
function Fingerprint(const Dir: AnsiString; Depth: Integer = 0): AnsiString;
var
  SR: TSearchRec;
  Info: stat;
  Ext: AnsiString;
begin
  Result := '';
  if Depth > 12 then Exit;
  if FindFirst(LynJoinPath(Dir, '*'), faAnyFile, SR) = 0 then
  try
    repeat
      if (SR.Name = '.') or (SR.Name = '..') then Continue;
      if (SR.Attr and faDirectory) <> 0 then
      begin
        if (SR.Name[1] = '.') or (SR.Name = 'node_modules') or (SR.Name = 'dist') or (SR.Name = 'data') or (SR.Name = 'storage') then Continue;
        Result := Result + Fingerprint(LynJoinPath(Dir, SR.Name), Depth + 1);
        Continue;
      end;
      Ext := LowerCase(ExtractFileExt(SR.Name));
      if (Ext = '.lynpa') or (Ext = '.lpas') or (Ext = '.pas') or (Ext = '.inc') or (Ext = '.css') or (Ext = '.js') or (Ext = '.sql') or
         (SR.Name = 'lyn.json') or (SR.Name = '.env') then
      begin
        // (SR knows the second only, and a file may be saved twice in one)
        if FpStat(LynJoinPath(Dir, SR.Name), Info) <> 0 then Continue;
        Result := Result + Dir + '/' + SR.Name + ':' + IntToStr(SR.Size) + ':' + IntToStr(Info.st_mtime) + '.' +
          IntToStr(Info.{$ifdef linux}st_mtime_nsec{$else}st_mtimensec{$endif}) + #10;
      end;
    until FindNext(SR) <> 0;
  finally
    FindClose(SR);
  end;
end;

var
  GDevStop: Boolean = False;

procedure DevSignal(Sig: cint); cdecl;
begin
  GDevStop := Sig <> 0;
end;

{ Serves the app and starts it again when a file changes. While a change has an error, the last app that worked goes on. }
function RunDev(const Root, Target, Before: AnsiString; const First: TLynCheckResult; const Host: AnsiString; Port: Word): Integer;
var
  Child: TProcess;
  Seen, Now_, Current: AnsiString;
  Chk: TLynCheckResult;
  Ticks, Quick: Integer;

  procedure Start(const Bin: AnsiString);
  var
    I: Integer;
  begin
    Child := TProcess.Create(nil);
    Child.Executable := Bin;
    Child.Parameters.Add('--host');
    Child.Parameters.Add(Host);
    Child.Parameters.Add('--port');
    Child.Parameters.Add(IntToStr(Port));
    Child.CurrentDirectory := Root;
    for I := 1 to GetEnvironmentVariableCount do Child.Environment.Add(GetEnvironmentString(I));
    Child.Environment.Values['LYN_DEV'] := '1';
    Child.Execute;
  end;

  procedure Stop;
  begin
    if Child = nil then Exit;
    if Child.Running then
    begin
      FpKill(Child.ProcessID, SIGTERM);
      Child.WaitOnExit(3000);
      if Child.Running then Child.Terminate(1);
    end;
    FreeAndNil(Child);
  end;

  { The app that still runs shows it in the browser: see LynDevError }
  procedure ShowInPage(const C: TLynCheckResult);
  var
    F, Text: AnsiString;
    I: SizeInt;
  begin
    F := LynJoinPath(LynJoinPath(Root, LynReadConfig(Root).CacheDir), 'dev-error');
    if C.Ok then
    begin
      if FileExists(F) then DeleteFile(F);
      Exit;
    end;
    Text := '';
    for I := 0 to C.Errors.Len - 1 do
      Text := Text + StringReplace(C.Errors.At[I].GetStr('file'), Root + '/', '', []) + ':' + C.Errors.At[I].GetStr('line') + ': ' + C.Errors.At[I].GetStr('message') + #10;
    LynWriteFileText(F, Text);
  end;

begin
  Result := 0;
  Child := nil;
  ShowInPage(First);
  FpSignal(SIGTERM, @DevSignal);
  FpSignal(SIGINT, @DevSignal);
  FpSignal(SIGHUP, @DevSignal);
  Seen := Before;
  Current := First.BinaryPath;
  Start(Current);
  Ticks := 0;
  Quick := 0;
  try
    while not GDevStop do
    begin
      Sleep(100);
      Inc(Ticks);
      if not Child.Running then
      begin
        // It ended by itself: a port in use, or an error at its start
        Inc(Quick);
        if (Quick > 1) or (Ticks < 20) then
        begin
          WriteLn(StdErr, 'The app ended with ', Child.ExitStatus, '; it starts again when a file changes');
          Result := Child.ExitStatus;
          while not GDevStop and (Fingerprint(Root) = Seen) do Sleep(300);
          if GDevStop then Break;
          Quick := 0;
        end
        else
        begin
          FreeAndNil(Child);
          Start(Current);
          Continue;
        end;
      end;
      if Ticks mod 4 <> 0 then Continue;
      Now_ := Fingerprint(Root);
      if Now_ = Seen then Continue;
      Sleep(80); // an editor may still be writing
      Seen := Fingerprint(Root);
      Chk := LynCheckProject(Target, True);
      ShowInPage(Chk);
      if not Chk.Ok then
      begin
        LynPrintErrors(Chk);
        WriteLn(StdErr, 'The app before this change goes on.');
        Continue;
      end;
      Stop;
      Current := Chk.BinaryPath;
      Start(Current);
      Ticks := 0;
      Quick := 0;
      WriteLn(StdErr, 'Started again after a change.');
    end;
  finally
    Stop;
  end;
end;

{ The app takes this process's place: whoever started or stops lynpa has the app itself }
function Become(const Root: AnsiString; const Args: array of AnsiString): Integer;
begin
  if FpChdir(Root) <> 0 then ;
  FpExecV(Args[0], StringsToArgs(Args));
  WriteLn(StdErr, 'Can''t start ', Args[0]);
  Result := 1;
end;

function LynServeProject(const RootDir, Host: AnsiString; Port: Word; DevMode: Boolean): Integer;
var
  Chk: TLynCheckResult;
  Root, Before: AnsiString;
begin
  Root := ExpandFileName(RootDir);
  if not DirectoryExists(Root) then Root := ExtractFileDir(Root);
  Before := IfThen(DevMode, Fingerprint(Root)); // (a change during the first compile is one)
  Chk := LynCheckProject(RootDir, True);
  if not Chk.Ok then
  begin
    LynPrintErrors(Chk);
    Exit(1);
  end;
  LynPrintNotes(Root, Chk);
  if DevMode then Exit(RunDev(Root, RootDir, Before, Chk, Host, Port));
  Result := Become(Root, [Chk.BinaryPath, '--host', Host, '--port', IntToStr(Port)]);
end;

function LynRunInApp(const RootDir: AnsiString; const Args: array of AnsiString): Integer;
var
  Chk: TLynCheckResult;
  Root: AnsiString;
  All: TStringArray;
  I: SizeInt;
begin
  Chk := LynCheckProject(RootDir, True);
  if not Chk.Ok then
  begin
    LynPrintErrors(Chk);
    Exit(1);
  end;
  Root := ExpandFileName(RootDir);
  if not DirectoryExists(Root) then Root := ExtractFileDir(Root);
  All := nil;
  SetLength(All, Length(Args) + 1);
  All[0] := Chk.BinaryPath;
  for I := 0 to High(Args) do All[I + 1] := Args[I];
  Result := Become(Root, All);
end;

{ Who may use it, from the lines above it }
function WhoMayUse(const C: TLynCompiledComponent): AnsiString;
var
  I: SizeInt;
  ForPages: Boolean;

  procedure Also(const S: AnsiString);
  begin
    if Result <> '' then Result := Result + ', ';
    Result := Result + S;
  end;

begin
  Result := '';
  ForPages := C.IsPublic or not C.HasAdmin;
  for I := 0 to High(C.Directives) do ForPages := ForPages or (C.Directives[I].Name = 'rpc') or (C.Directives[I].Name = 'server');
  if (C.Kind = dkRpc) and not ForPages then Also('Lyn Admin');
  if C.AuthRole <> '' then Also('role ' + C.AuthRole)
  else if C.HasAuth then Also('signed in');
  if C.PermKey <> '' then Also('permission ' + C.PermKey);
  if C.MiddlewareName <> '' then Also('middleware ' + C.MiddlewareName);
  if (Result = '') and (C.Kind = dkRpc) and C.HasAdmin and not C.IsPublic then Result := 'Lyn Admin';
  if (Result = '') and (C.Kind in [dkPage, dkRoute, dkRpc]) then Result := 'everybody';
end;

procedure LynListProject(const RootDir: AnsiString; AsJson: Boolean);
var
  Chk: TLynCheckResult;
  I, J: SizeInt;
  OutArr: TLynVal;
  Comp: TLynCompiledComponent;
  KindStr: AnsiString;
begin
  Chk := LynCheckProject(RootDir, False);
  if not Chk.Ok then
  begin
    LynPrintErrors(Chk);
    ExitCode := 1;
    Exit;
  end;
  OutArr := LynArr;
  for I := 0 to High(Chk.Compiled) do
    for J := 0 to High(Chk.Compiled[I].Components) do
    begin
      Comp := Chk.Compiled[I].Components[J];
      case Comp.Kind of
        dkPage: KindStr := 'page';
        dkLayout: KindStr := 'layout';
        dkNotFound: KindStr := 'not_found';
        dkComponent: KindStr := 'component';
        dkRoute: KindStr := 'route';
        dkRpc: KindStr := 'rpc';
      else
        KindStr := 'helper';
      end;
      OutArr.Push(LynObj([
        LynStr('kind'), LynStr(KindStr),
        LynStr('name'), LynStr(Comp.Name),
        LynStr('route'), LynStr(Comp.RoutePath),
        LynStr('method'), LynStr(Comp.RouteMethod),
        LynStr('interactive'), LynBool(Comp.IsInteractive),
        LynStr('access'), LynStr(WhoMayUse(Comp)),
        LynStr('file'), LynStr(Chk.Compiled[I].SourceFile)
      ]));
      if not AsJson then
        WriteLn(Format('%-10s %-24s %-24s %-28s %s', [KindStr, Comp.Name, Trim(Comp.RouteMethod + ' ' + Comp.RoutePath), WhoMayUse(Comp), ExtractFileName(Chk.Compiled[I].SourceFile)]));
    end;
  if AsJson then WriteLn(OutArr.ToJson);
end;

function IsEmptyDir(const Dir: AnsiString): Boolean;
var
  SR: TSearchRec;
begin
  Result := True;
  if FindFirst(LynJoinPath(Dir, '*'), faAnyFile or faHidden, SR) <> 0 then Exit;
  repeat
    if (SR.Name <> '.') and (SR.Name <> '..') and (SR.Name <> '.git') and (SR.Name <> '.DS_Store') then Result := False;
  until FindNext(SR) <> 0;
  FindClose(SR);
end;

{ my-shop -> My Shop }
function NameOfApp(const Dir: AnsiString): AnsiString;
var
  I: SizeInt;
begin
  Result := '';
  for I := 1 to Length(ExtractFileName(Dir)) do
    if ExtractFileName(Dir)[I] in ['a'..'z', 'A'..'Z', '0'..'9', #128..#255] then Result := Result + ExtractFileName(Dir)[I]
    else if (Result <> '') and (Result[Length(Result)] <> ' ') then Result := Result + ' ';
  Result := Trim(Result);
  if Result = '' then Exit('My App');
  for I := 1 to Length(Result) do
    if (I = 1) or (Result[I - 1] = ' ') then Result[I] := UpCase(Result[I]);
end;

procedure LynScaffoldNewProject(const TargetDir, Preset, Ext: AnsiString);
var
  AbsDir, P, AppKey, AppName: AnsiString;
begin
  AbsDir := ExpandFileName(TargetDir);
  P := LowerCase(Trim(Preset));
  if P = '' then P := 'default';
  if (P <> 'default') and (P <> 'minimal') and (P <> 'api') and (P <> 'saas') then
    raise Exception.Create('Unknown starter preset ''' + P + '''. Valid presets: default, minimal, api, saas');

  if FileExists(AbsDir) and not DirectoryExists(AbsDir) or not IsEmptyDir(AbsDir) then
    raise Exception.Create(TargetDir + ' isn''t empty: choose another folder, or an empty one');

  if (Ext <> 'lynpa') and (Ext <> 'lpas') then raise Exception.Create('--ext is lynpa or lpas, not ' + Ext);

  AppKey := LynRandomHex(32);
  AppName := NameOfApp(AbsDir);
  if not LynEnsureDir(AbsDir) or not LynEnsureDir(LynJoinPath(AbsDir, 'app')) then
    raise Exception.Create('The folder ' + AbsDir + ' can''t be made: choose one that you may write to');
  LynWriteFileText(LynJoinPath(AbsDir, 'database/migrations/.gitkeep'), '');
  if P <> 'api' then LynWriteFileText(LynJoinPath(AbsDir, 'ui/components/.gitkeep'), '');
  LynWriteFileText(LynJoinPath(AbsDir, '.gitignore'), '.env' + #10 + '/.lyn-cache/' + #10 + '/storage/' + #10 + '*.sqlite' + #10 + '*.sqlite-*' + #10 + '/dist/' + #10 + '/build/' + #10 + '*.log' + #10 + '.DS_Store' + #10);
  LynWriteFileText(LynJoinPath(AbsDir, 'lyn.json'),
    '{' + #10 +
    '    "name": ' + LynStr(AppName).ToJson + ',' + #10 +
    '    "sources": ["ui"],' + #10 +
    '    "pages": ' + StrUtils.IfThen(P = 'api', 'false', '"ui/pages"') + ',' + #10 +
    '    "components": "ui/components",' + #10 +
    '    "extension": "' + Ext + '",' + #10 +
    '    "public": "public",' + #10 +
    '    "cache": ".lyn-cache",' + #10 +
    '    "navigation": "spa",' + #10 +
    '    "bootstrap": "app/boot.pas",' + #10 +
    '    "database": "database/app.sqlite",' + #10 +
    '    "migrations": "database/migrations",' + #10 +
    '    "port": 8080' + #10 +
    '}' + #10);
  LynWriteFileText(LynJoinPath(AbsDir, 'public/.gitkeep'), '');
  LynWriteSecretFile(LynJoinPath(AbsDir, '.env'),
    'APP_NAME=' + LynStr(AppName).ToJson + #10 +
    'APP_ENV=development' + #10 +
    'APP_KEY=' + AppKey + #10);

  if P = 'minimal' then
  begin
    LynWriteFileText(LynJoinPath(AbsDir, 'app/boot.pas'),
      'unit boot;' + #10 +
      '{$mode objfpc}{$H+}' + #10 +
      'interface' + #10 +
      'procedure BootstrapInit;' + #10 +
      'implementation' + #10 +
      '{ Runs once, before the first request: tables, roles, jobs }' + #10 +
      'procedure BootstrapInit;' + #10 +
      'begin' + #10 +
      'end;' + #10 +
      'end.' + #10);
    LynWriteFileText(LynJoinPath(AbsDir, 'ui/pages/Layout.' + Ext),
      '// @Layout' + #10 +
      'function Layout(props: TLynVal): TLynNode;' + #10 +
      'begin' + #10 +
      '  Result := (' + #10 +
      '    <main style="max-width:720px;margin:56px auto;padding:0 20px;font-family:system-ui,-apple-system,sans-serif">' + #10 +
      '      {props[''children'']}' + #10 +
      '    </main>' + #10 +
      '  );' + #10 +
      'end;' + #10);
    LynWriteFileText(LynJoinPath(AbsDir, 'ui/pages/Index.' + Ext),
      '// @Page(''/'')' + #10 +
      'function Index(props: TLynVal): TLynNode;' + #10 +
      'var' + #10 +
      '  countVal: TLynVal;' + #10 +
      'begin' + #10 +
      '  countVal := state(0);' + #10 +
      '  Result := (' + #10 +
      '    <section style="background:#fff;border:1px solid #e2e8f0;border-radius:8px;padding:28px">' + #10 +
      '      <h1 style="margin:0 0 8px">Welcome to Lyn Pascal</h1>' + #10 +
      '      <p style="margin:0 0 18px;color:#475569">A page with one counter. It is in ui/pages/Index.' + Ext + '.</p>' + #10 +
      '      <div style="display:flex;align-items:center;gap:12px">' + #10 +
      '        <button type="button" onClick={procedure begin if countVal > 0 then countVal := countVal - 1; end} style="padding:8px 14px;cursor:pointer">- 1</button>' + #10 +
      '        <strong style="font-size:20px;min-width:32px;text-align:center">{countVal}</strong>' + #10 +
      '        <button type="button" onClick={procedure begin countVal := countVal + 1; end} style="padding:8px 14px;cursor:pointer">+ 1</button>' + #10 +
      '      </div>' + #10 +
      '    </section>' + #10 +
      '  );' + #10 +
      'end;' + #10);
    Exit;
  end;

  if P = 'api' then
  begin
    LynWriteFileText(LynJoinPath(AbsDir, 'app/boot.pas'),
      'unit boot;' + #10 +
      '{$mode objfpc}{$H+}' + #10 +
      'interface' + #10 +
      'procedure BootstrapInit;' + #10 +
      'implementation' + #10 +
      'uses lyn_db, lyn_types;' + #10 +
      'procedure BootstrapInit;' + #10 +
      'begin' + #10 +
      '  LynDbInstance.Exec(''CREATE TABLE IF NOT EXISTS items (id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL, status TEXT NOT NULL DEFAULT ''''open'''', created_at TEXT NOT NULL DEFAULT (datetime(''''now'''')))'', []);' + #10 +
      'end;' + #10 +
      'end.' + #10);
    LynWriteFileText(LynJoinPath(AbsDir, 'ui/api/Health.' + Ext),
      '// @Route(''GET'', ''/api/health'')' + #10 +
      'function api_health(const Req: TLynRequest): TLynResponse;' + #10 +
      'begin' + #10 +
      '  Result := LynResJson(LynObj([LynStr(''ok''), LynBool(True), LynStr(''service''), LynStr(''lyn-pascal-api'')]));' + #10 +
      'end;' + #10);
    LynWriteFileText(LynJoinPath(AbsDir, 'ui/api/Items.' + Ext),
      '// @Route(''GET'', ''/api/items'')' + #10 +
      'function list_items(const Req: TLynRequest): TLynResponse;' + #10 +
      'begin' + #10 +
      '  Result := LynResJson(LynObj([LynStr(''items''), LynDbInstance.Query(''SELECT * FROM items ORDER BY id DESC'', [])]));' + #10 +
      'end;' + #10#10 +
      '// Everybody may add and delete here. With // @Auth above a route, only who is signed in' + #10 +
      '// @Route(''POST'', ''/api/items'')' + #10 +
      '// @RateLimit(60, 60)' + #10 +
      'function create_item(const Req: TLynRequest): TLynResponse;' + #10 +
      'var' + #10 +
      '  Title, Status: AnsiString;' + #10 +
      '  NewId: Int64;' + #10 +
      'begin' + #10 +
      '  Title := Trim(Req.BodyJson.GetStr(''title'', ''''));' + #10 +
      '  if Length(Title) < 2 then Exit(LynResJson(LynObj([LynStr(''ok''), LynBool(False), LynStr(''error''), LynStr(''title min 2 chars'')]), 422));' + #10 +
      '  Status := Req.BodyJson.GetStr(''status'', ''open'');' + #10 +
      '  if (Status <> ''open'') and (Status <> ''done'') then Status := ''open'';' + #10 +
      '  NewId := LynDbInstance.InsertExec(''INSERT INTO items (title, status) VALUES (?, ?)'', [LynStr(Title), LynStr(Status)]);' + #10 +
      '  Result := LynResJson(LynObj([LynStr(''ok''), LynBool(True), LynStr(''id''), LynInt(NewId)]), 201);' + #10 +
      'end;' + #10#10 +
      '// @Route(''DELETE'', ''/api/items/:id::int'')' + #10 +
      'function delete_item(const Req: TLynRequest): TLynResponse;' + #10 +
      'var' + #10 +
      '  Del: Int64;' + #10 +
      'begin' + #10 +
      '  Del := LynDbInstance.Exec(''DELETE FROM items WHERE id = ?'', [LynInt(Req.Params.GetInt(''id'', 0))]);' + #10 +
      '  Result := LynResJson(LynObj([LynStr(''ok''), LynBool(Del > 0), LynStr(''deleted''), LynInt(Del)]));' + #10 +
      'end;' + #10);
    Exit;
  end;

  // default, and saas on top of it

  LynWriteFileText(LynJoinPath(AbsDir, 'app/boot.pas'),
    'unit boot;' + #10 +
    '{$mode objfpc}{$H+}' + #10 +
    'interface' + #10 +
    'procedure BootstrapInit;' + #10 +
    'implementation' + #10 +
    'uses lyn_db, lyn_types, lyn_auth;' + #10 +
    'procedure BootstrapInit;' + #10 +
    'begin' + #10 +
    '  LynDbInstance.Exec(''CREATE TABLE IF NOT EXISTS users (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, email TEXT NOT NULL UNIQUE, password TEXT NOT NULL, role TEXT NOT NULL DEFAULT ''''member'''', created_at TEXT NOT NULL DEFAULT (datetime(''''now'''')))'', []);' + #10 +
    StrUtils.IfThen(P = 'saas',
      '  LynDbInstance.Exec(''CREATE TABLE IF NOT EXISTS projects (id INTEGER PRIMARY KEY AUTOINCREMENT, user_id INTEGER NOT NULL REFERENCES users(id), name TEXT NOT NULL, plan TEXT NOT NULL DEFAULT ''''free'''', status TEXT NOT NULL DEFAULT ''''active'''', created_at TEXT NOT NULL DEFAULT (datetime(''''now'''')))'', []);' + #10, '') +
    '  LynPermRegister(''admin.access'', ''Access Admin Console'', ''System'');' + #10 +
    '  LynPermGrantRole(''admin'', ''*'');' + #10 +
    'end;' + #10 +
    'end.' + #10);

  LynWriteFileText(LynJoinPath(AbsDir, 'ui/pages/Index.' + Ext),
    '// @Page(''/'')' + #10 +
    'function Index(props: TLynVal): TLynNode;' + #10 +
    'var' + #10 +
    '  user, countVal: TLynVal;' + #10 +
    '  appName: AnsiString;' + #10 +
    'begin' + #10 +
    '  appName := LynAppName; // lyn.json''s name, which is the title of a page without one, too' + #10 +
    '  user := LynAuthUser;' + #10 +
    '  countVal := state(0);' + #10 +
    '  Result := (' + #10 +
    '    <main style="max-width:640px;margin:48px auto;font-family:system-ui,sans-serif;padding:0 16px">' + #10 +
    '      <h1>Welcome to {appName}</h1>' + #10 +
    '      <p>{if user <> null then ''Signed in as '' + str(user[''email'']) else ''Full-stack Free Pascal without the bloat.''}</p>' + #10 +
    '      <div style="display:flex;gap:12px;align-items:center;margin:20px 0">' + #10 +
    '        <button type="button" onClick={procedure begin countVal := countVal + 1; end}>Clicked {countVal} times</button>' + #10 +
    '        <a href="/register">Sign up</a>' + #10 +
    '        <a href="/login">Sign in</a>' + #10 +
    '        <a href="/dashboard">Dashboard</a>' + #10 +
    '        <a href="/_lyn/studio">Lyn Studio</a>' + #10 +
    '        <a href="/_lyn/admin">Lyn Admin</a>' + #10 +
    '      </div>' + #10 +
    '    </main>' + #10 +
    '  );' + #10 +
    'end;' + #10);

  LynWriteFileText(LynJoinPath(AbsDir, 'ui/pages/Login.' + Ext),
    '// @Rpc' + #10 +
    '// @Public' + #10 +
    '// @RateLimit(10, 60)' + #10 +
    'function sign_in(const email, password: AnsiString): TLynVal;' + #10 +
    'var' + #10 +
    '  Row: TLynVal;' + #10 +
    'begin' + #10 +
    '  Row := LynDbInstance.QueryOne(''SELECT * FROM users WHERE email = ?'', [LynStr(LowerCase(Trim(email)))]);' + #10 +
    '  // Without an account it takes as long: the time does not tell who has one' + #10 +
    '  if not LynVerifyPassword(password, Row.GetStr(''password'', '''')) or Row.IsNull then' + #10 +
    '    LynThrow(401, ''Invalid email or password.'');' + #10 +
    '  LynAuthLogin(LynObj([LynStr(''id''), Row[''id''], LynStr(''name''), Row[''name''], LynStr(''email''), Row[''email''], LynStr(''role''), Row[''role'']]));' + #10 +
    '  Result := LynStr(''/dashboard'');' + #10 +
    'end;' + #10#10 +
    '// @Page(''/login'')' + #10 +
    'function Login(props: TLynVal): TLynNode;' + #10 +
    'var' + #10 +
    '  email, password, errMsg: TLynVal;' + #10 +
    'begin' + #10 +
    '  LynPageTitle(''Sign in'');' + #10 +
    '  email := state('''');' + #10 +
    '  password := state('''');' + #10 +
    '  errMsg := state('''');' + #10 +
    '  Result := (' + #10 +
    '    <main style="max-width:420px;margin:48px auto;font-family:system-ui,sans-serif;padding:0 16px">' + #10 +
    '      <h1>Sign in</h1>' + #10 +
    '      {if errMsg <> '''' then <p role="alert" style="color:#dc2626">{errMsg}</p> else null}' + #10 +
    '      <form style="display:flex;flex-direction:column;gap:10px" onSubmit={procedure(e) begin' + #10 +
    '        e.preventDefault();' + #10 +
    '        try' + #10 +
    '          navigate(sign_in(email, password), { reload: true });' + #10 +
    '        except' + #10 +
    '          on E: Exception do errMsg := E.Message;' + #10 +
    '        end;' + #10 +
    '      end}>' + #10 +
    '        <label>Email <input type="email" name="email" autocomplete="username" required={true} value={email} onInput={procedure(e) begin email := e.target.value; end} /></label>' + #10 +
    '        <label>Password <input type="password" name="password" autocomplete="current-password" required={true} value={password} onInput={procedure(e) begin password := e.target.value; end} /></label>' + #10 +
    '        <button type="submit">Sign in</button>' + #10 +
    '      </form>' + #10 +
    '      <p>No account yet? <a href="/register">Sign up</a></p>' + #10 +
    '    </main>' + #10 +
    '  );' + #10 +
    'end;' + #10);

  LynWriteFileText(LynJoinPath(AbsDir, 'ui/pages/Register.' + Ext),
    '// @Rpc' + #10 +
    '// @Public' + #10 +
    '// @RateLimit(10, 60)' + #10 +
    'function sign_up(const name, email, password: AnsiString): TLynVal;' + #10 +
    'var' + #10 +
    '  Clean: TLynVal;' + #10 +
    '  Hash: AnsiString;' + #10 +
    '  Id: Int64;' + #10 +
    'begin' + #10 +
    '  if (Trim(name) = '''') or (Length(name) > 80) then LynThrow(422, ''A name of 1 to 80 characters, please.'');' + #10 +
    '  if (Length(password) < 8) or (Length(password) > 200) then LynThrow(422, ''A password of 8 characters or more, please.'');' + #10 +
    '  Clean := LynValidate(LynObj([LynStr(''name''), LynStr(Trim(name)), LynStr(''email''), LynStr(LowerCase(Trim(email))), LynStr(''password''), LynStr(password)]),' + #10 +
    '    LynObj([LynStr(''name''), LynStr(''required|string|max:80''), LynStr(''email''), LynStr(''required|email|max:200''), LynStr(''password''), LynStr(''required|string|min:8|max:200'')]));' + #10 +
    '  Hash := LynHashPassword(password); // before the look: it takes as long when the account is there already' + #10 +
    '  if not LynDbInstance.QueryOne(''SELECT id FROM users WHERE email = ?'', [Clean[''email'']]).IsNull then' + #10 +
    '    LynThrow(422, ''There is an account with this email already.'');' + #10 +
    '  // Everybody starts as a member; Lyn Admin on this computer can make somebody an admin' + #10 +
    '  Id := LynDbInstance.InsertExec(''INSERT INTO users (name, email, password, role) VALUES (?, ?, ?, ''''member'''')'', [Clean[''name''], Clean[''email''], LynStr(Hash)]);' + #10 +
    '  LynAuthLogin(LynObj([LynStr(''id''), LynInt(Id), LynStr(''name''), Clean[''name''], LynStr(''email''), Clean[''email''], LynStr(''role''), LynStr(''member'')]));' + #10 +
    '  Result := LynStr(''/dashboard'');' + #10 +
    'end;' + #10#10 +
    '// @Page(''/register'')' + #10 +
    'function Register(props: TLynVal): TLynNode;' + #10 +
    'var' + #10 +
    '  name, email, password, errMsg: TLynVal;' + #10 +
    'begin' + #10 +
    '  LynPageTitle(''Sign up'');' + #10 +
    '  name := state('''');' + #10 +
    '  email := state('''');' + #10 +
    '  password := state('''');' + #10 +
    '  errMsg := state('''');' + #10 +
    '  Result := (' + #10 +
    '    <main style="max-width:420px;margin:48px auto;font-family:system-ui,sans-serif;padding:0 16px">' + #10 +
    '      <h1>Sign up</h1>' + #10 +
    '      {if errMsg <> '''' then <p role="alert" style="color:#dc2626">{errMsg}</p> else null}' + #10 +
    '      <form style="display:flex;flex-direction:column;gap:10px" onSubmit={procedure(e) begin' + #10 +
    '        e.preventDefault();' + #10 +
    '        try' + #10 +
    '          navigate(sign_up(name, email, password), { reload: true });' + #10 +
    '        except' + #10 +
    '          on E: Exception do errMsg := E.Message;' + #10 +
    '        end;' + #10 +
    '      end}>' + #10 +
    '        <label>Name <input type="text" name="name" autocomplete="name" required={true} value={name} onInput={procedure(e) begin name := e.target.value; end} /></label>' + #10 +
    '        <label>Email <input type="email" name="email" autocomplete="username" required={true} value={email} onInput={procedure(e) begin email := e.target.value; end} /></label>' + #10 +
    '        <label>Password, 8 characters or more <input type="password" name="password" autocomplete="new-password" minlength="8" required={true} value={password} onInput={procedure(e) begin password := e.target.value; end} /></label>' + #10 +
    '        <button type="submit">Sign up</button>' + #10 +
    '      </form>' + #10 +
    '      <p>You have an account? <a href="/login">Sign in</a></p>' + #10 +
    '    </main>' + #10 +
    '  );' + #10 +
    'end;' + #10);

  LynWriteFileText(LynJoinPath(AbsDir, 'ui/pages/Dashboard.' + Ext),
    '// @Rpc' + #10 +
    '// @Auth' + #10 +
    'function sign_out: TLynVal;' + #10 +
    'begin' + #10 +
    '  LynAuthLogout;' + #10 +
    '  Result := LynStr(''/'');' + #10 +
    'end;' + #10#10 +
    '// @Page(''/dashboard'')' + #10 +
    '// @Auth' + #10 +
    'function Dashboard(props: TLynVal): TLynNode;' + #10 +
    'var' + #10 +
    '  user: TLynVal;' + #10 +
    'begin' + #10 +
    '  LynPageTitle(''Dashboard'');' + #10 +
    '  user := LynAuthUser;' + #10 +
    '  Result := (' + #10 +
    '    <main style="max-width:640px;margin:48px auto;font-family:system-ui,sans-serif;padding:0 16px">' + #10 +
    '      <h1>Dashboard</h1>' + #10 +
    '      <p>Hello, {coalesce(user[''name''], ''User'')} ({coalesce(user[''email''], '''')})!</p>' + #10 +
    '      <button type="button" onClick={procedure begin navigate(sign_out(), { reload: true }); end}>Sign out</button>' + #10 +
    '    </main>' + #10 +
    '  );' + #10 +
    'end;' + #10);

  if P = 'saas' then
  begin
    LynWriteFileText(LynJoinPath(AbsDir, 'ui/pages/Projects.' + Ext),
      '// @Rpc' + #10 +
      '// @Auth' + #10 +
      'function fetch_projects: TLynVal;' + #10 +
      'begin' + #10 +
      '  Result := LynDbInstance.Query(''SELECT * FROM projects WHERE user_id = ? ORDER BY id DESC'', [LynAuthUser[''id'']]);' + #10 +
      'end;' + #10#10 +
      '// @Rpc' + #10 +
      '// @Auth' + #10 +
      'function add_project(const name, plan: AnsiString): TLynVal;' + #10 +
      'var' + #10 +
      '  Clean, PlanSafe: AnsiString;' + #10 +
      'begin' + #10 +
      '  Clean := Trim(name);' + #10 +
      '  if Clean = '''' then Exit(LynObj([LynStr(''ok''), LynBool(False), LynStr(''error''), LynStr(''Project name is required.'')]));' + #10 +
      '  PlanSafe := plan;' + #10 +
      '  if (PlanSafe <> ''free'') and (PlanSafe <> ''pro'') and (PlanSafe <> ''enterprise'') then PlanSafe := ''free'';' + #10 +
      '  LynDbInstance.Exec(''INSERT INTO projects (user_id, name, plan, status) VALUES (?, ?, ?, ''''active'''')'', [LynAuthUser[''id''], LynStr(Clean), LynStr(PlanSafe)]);' + #10 +
      '  Result := LynObj([LynStr(''ok''), LynBool(True), LynStr(''items''), fetch_projects()]);' + #10 +
      'end;' + #10#10 +
      '// @Page(''/projects'')' + #10 +
      '// @Auth' + #10 +
      'function Projects(props: TLynVal): TLynNode;' + #10 +
      'var' + #10 +
      '  items, nameVal, planVal, errMsg: TLynVal;' + #10 +
      'begin' + #10 +
      '  LynPageTitle(''Projects'');' + #10 +
      '  items := state(fetch_projects());' + #10 +
      '  nameVal := state('''');' + #10 +
      '  planVal := state(''pro'');' + #10 +
      '  errMsg := state('''');' + #10 +
      '  Result := (' + #10 +
      '    <main style="max-width:780px;margin:40px auto;font-family:system-ui,sans-serif;padding:0 16px">' + #10 +
      '      <h1>Projects</h1>' + #10 +
      '      <div style="display:flex;gap:8px;margin-bottom:16px">' + #10 +
      '        <input type="text" value={nameVal} onInput={procedure(e) begin nameVal := e.target.value; end} placeholder="New project name..." style="flex:1;padding:8px 10px" />' + #10 +
      '        <select value={planVal} onChange={procedure(e) begin planVal := e.target.value; end} style="padding:8px 10px">' + #10 +
      '          <option value="free">Free</option>' + #10 +
      '          <option value="pro">Pro</option>' + #10 +
      '          <option value="enterprise">Enterprise</option>' + #10 +
      '        </select>' + #10 +
      '        <button type="button" onClick={procedure begin let res := add_project(nameVal, planVal); if res[''ok''] then begin items := res[''items'']; nameVal := ''''; errMsg := ''''; end else begin errMsg := coalesce(res[''error''], ''Failed''); end; end} style="padding:8px 14px;cursor:pointer">Create</button>' + #10 +
      '      </div>' + #10 +
      '      {if errMsg <> '''' then <p style="color:#b91c1c">{errMsg}</p> else null}' + #10 +
      '      <ul style="list-style:none;padding:0;display:grid;gap:8px">' + #10 +
      '        {map(items, item =>' + #10 +
      '          <li style="border:1px solid #e2e8f0;border-radius:6px;padding:12px 14px;display:flex;justify-content:space-between">' + #10 +
      '            <strong>{item[''name'']}</strong>' + #10 +
      '            <span style="color:#475569;font-size:13px">{item[''plan'']} · {item[''status'']}</span>' + #10 +
      '          </li>' + #10 +
      '        )}' + #10 +
      '      </ul>' + #10 +
      '    </main>' + #10 +
      '  );' + #10 +
      'end;' + #10);

    LynWriteFileText(LynJoinPath(AbsDir, 'ui/pages/Settings.' + Ext),
      '// @Page(''/settings'')' + #10 +
      '// @Auth' + #10 +
      'function Settings(props: TLynVal): TLynNode;' + #10 +
      'var' + #10 +
      '  user: TLynVal;' + #10 +
      'begin' + #10 +
      '  LynPageTitle(''Workspace Settings'');' + #10 +
      '  user := LynAuthUser;' + #10 +
      '  Result := (' + #10 +
      '    <main style="max-width:640px;margin:40px auto;font-family:system-ui,sans-serif;padding:0 16px">' + #10 +
      '      <h1>Workspace Settings</h1>' + #10 +
      '      <p>Signed in as <strong>{coalesce(user[''email''], ''member'')}</strong>.</p>' + #10 +
      '      <p><a href="/projects">Manage Projects</a></p>' + #10 +
      '    </main>' + #10 +
      '  );' + #10 +
      'end;' + #10);
  end;
end;

function LynMakeMigration(const Name, MigrationsDir: AnsiString): AnsiString;
var
  Slug, Table: AnsiString;
  I: SizeInt;
begin
  Slug := '';
  for I := 1 to Length(Name) do
    if Name[I] in ['a'..'z', 'A'..'Z', '0'..'9'] then Slug := Slug + LowerCase(Name[I])
    else if (Length(Slug) > 0) and (Slug[Length(Slug)] <> '_') then Slug := Slug + '_';
  Slug := TrimSet(Slug, ['_']);
  if Slug = '' then raise Exception.Create('Invalid migration name: ' + Name);
  // create_posts and create_posts_table make the table posts
  Table := Slug;
  if Copy(Table, 1, 7) = 'create_' then Delete(Table, 1, 7);
  if (Length(Table) > 6) and (Copy(Table, Length(Table) - 5, 6) = '_table') then SetLength(Table, Length(Table) - 6);
  LynEnsureDir(MigrationsDir);
  Result := LynMigrationPath(MigrationsDir, Slug);
  LynWriteFileText(Result,
    '-- up' + #10 +
    'CREATE TABLE "' + Table + '" (' + #10 +
    '  id INTEGER PRIMARY KEY AUTOINCREMENT,' + #10 +
    '  created_at TEXT NOT NULL DEFAULT (datetime(''now''))' + #10 +
    ');' + #10#10 +
    '-- down' + #10 +
    'DROP TABLE "' + Table + '";' + #10);
end;

function LynMakeModel(const Name, ModelsDir: AnsiString): AnsiString;
var
  Clean: AnsiString;
  I: SizeInt;
begin
  Clean := '';
  for I := 1 to Length(Name) do
    if Name[I] in ['a'..'z', 'A'..'Z', '0'..'9', '_'] then Clean := Clean + Name[I];
  if Clean = '' then raise Exception.Create('Invalid model name: ' + Name);
  if Clean[1] in ['0'..'9'] then raise Exception.Create('A model''s name starts with a letter: ' + Name);
  Clean := UpCase(Clean[1]) + Copy(Clean, 2, Length(Clean));
  LynEnsureDir(ModelsDir);
  Result := LynJoinPath(ModelsDir, Clean + '.pas');
  if FileExists(Result) then raise Exception.Create(Result + ' is there already');
  LynWriteFileText(Result,
    'unit ' + Clean + ';' + #10 +
    '{$mode objfpc}{$H+}' + #10 +
    'interface' + #10 +
    'uses lyn_types, lyn_db;' + #10 +
    'function ' + Clean + 'All: TLynVal;' + #10 +
    'function ' + Clean + 'Find(Id: Int64): TLynVal;' + #10 +
    'implementation' + #10 +
    'function ' + Clean + 'All: TLynVal;' + #10 +
    'begin' + #10 +
    '  Result := DbTable(''' + LowerCase(Clean) + 's'').OrderBy(''id'', ''DESC'').Get;' + #10 +
    'end;' + #10 +
    'function ' + Clean + 'Find(Id: Int64): TLynVal;' + #10 +
    'begin' + #10 +
    '  Result := DbTable(''' + LowerCase(Clean) + 's'').Where(''id'', ''='', LynInt(Id)).First;' + #10 +
    'end;' + #10 +
    'end.' + #10);
end;

end.
