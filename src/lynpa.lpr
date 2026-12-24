program lynpa;

{$mode objfpc}{$H+}

uses
  cthreads, SysUtils, Classes, StrUtils,
  lyn_types, lyn_config, lyn_db, lyn_runtime, lyn_jsx_parser, lyn_file_compiler, lyn_project, lyn_studio_ui, lyn_lsp;

const
  LYN_PASCAL_VERSION = LYN_VERSION;

procedure PrintHelp;
begin
  WriteLn('Lyn Pascal ' + LYN_PASCAL_VERSION + ', incubating: early, not security-reviewed, may change');
  WriteLn;
  WriteLn('Usage: lynpa <command> [options]');
  WriteLn;
  WriteLn('Commands:');
  WriteLn('  new <dir> [--minimal|--api|--saas]  Make a new app (--ext=lpas: its files end in .lpas)');
  WriteLn('  dev [dir] [--port=8080]             Serve the app, with Studio; start it again when a file changes');
  WriteLn('  serve [dir] [--port=8080]           Serve the app (--host=127.0.0.1)');
  WriteLn('  check [dir] [--no-fpc]              Compile everything and tell what is wrong');
  WriteLn('  build [dir] [--out=dist]            Make a folder with the app''s server and the files it needs');
  WriteLn('  list [dir] [--json]                 List pages, routes, functions and components (also: routes)');
  WriteLn('  compile <file.lynpa>                Print the Pascal and JavaScript a file becomes');
  WriteLn('  make:migration <name> [dir]         Make an SQL migration in the app of that folder');
  WriteLn('  make:model <Name> [dir]             Make a unit with a table''s queries');
  WriteLn('  make:crud <Name> [dir]              Make a page that shows a table, adds rows and deletes them');
  WriteLn('                                      (--fields=''name, price:float'' --auth --virtual --force)');
  WriteLn('  ui:list [dir]                       List the ready-made components');
  WriteLn('  ui:add <Name> [dir] [--force]       Copy one into the app');
  WriteLn('  ui:install <file> [dir] [--force]   Put in a component that Studio exported (.lyn-ui.json)');
  WriteLn('  migrate [dir]                       Do the migrations that are not done yet');
  WriteLn('  migrate:rollback [dir] [--steps=1]  Take the last ones back');
  WriteLn('  migrate:status [dir]                List them');
  WriteLn('  queue:work [dir] [--once]           Do the jobs in the queue');
  WriteLn('  schedule:run [dir]                  Run the scheduled functions that are due (call it each minute)');
  WriteLn('  schedule:work [dir]                 Run them each minute, until it is stopped');
  WriteLn('  lsp                                 The language server, over stdin and stdout');
  WriteLn('  version, help');
end;

procedure Stop(const Msg: AnsiString);
begin
  WriteLn(StdErr, Msg);
  Halt(1);
end;

var
  Cmd: AnsiString;
  Given: TStringArray; // what isn't an option
  Names, Values: TStringArray;

{ Reads the arguments: an option the command doesn't have is an error, not something to pass over }
procedure ReadArgs(const WithValue, Flags: array of AnsiString);
var
  I, J, Eq: Integer;
  A, V: AnsiString;
  Known, Takes: Boolean;
begin
  I := 2;
  while I <= ParamCount do
  begin
    A := ParamStr(I);
    Inc(I);
    if (A = '') or (A[1] <> '-') then
    begin
      SetLength(Given, Length(Given) + 1);
      Given[High(Given)] := A;
      Continue;
    end;
    V := '';
    Eq := Pos('=', A);
    if Eq > 0 then
    begin
      V := Copy(A, Eq + 1, Length(A));
      SetLength(A, Eq - 1);
    end;
    Known := False;
    Takes := False;
    for J := 0 to High(WithValue) do if WithValue[J] = A then Takes := True;
    for J := 0 to High(Flags) do if Flags[J] = A then Known := True;
    if not Known and not Takes then Stop('lynpa ' + Cmd + ' has no option ' + A);
    if Known and (Eq > 0) then Stop(A + ' takes no value');
    if Takes and (Eq = 0) then
    begin
      if I > ParamCount then Stop(A + ' needs a value');
      V := ParamStr(I);
      Inc(I);
    end;
    SetLength(Names, Length(Names) + 1);
    SetLength(Values, Length(Names));
    Names[High(Names)] := A;
    Values[High(Names)] := V;
  end;
end;

function Has(const Name: AnsiString): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to High(Names) do if Names[I] = Name then Exit(True);
end;

function Option(const Name, Def: AnsiString): AnsiString;
var
  I: Integer;
begin
  Result := Def;
  for I := 0 to High(Names) do if Names[I] = Name then Result := Values[I];
end;

{ The argument at this place; more than Max of them are an error }
function Arg(Index, Max: Integer; const Def: AnsiString): AnsiString;
begin
  if Length(Given) > Max then Stop('lynpa ' + Cmd + ': too many arguments (' + Given[Max] + ')');
  if Index < Length(Given) then Result := Given[Index] else Result := Def;
  if Result = '' then Stop('lynpa ' + Cmd + ' needs a name: see lynpa help');
end;

function AppDir(Index: Integer): AnsiString;
begin
  Result := Arg(Index, Index + 1, '.');
  if not DirectoryExists(Result) and not FileExists(Result) then Stop('There is no ' + Result);
end;

{ An app may also be a single file: its folder }
function FolderOf(const Path: AnsiString): AnsiString;
begin
  Result := Path;
  if not DirectoryExists(Result) then Result := ExtractFileDir(ExpandFileName(Result));
end;

{ What the UI kit has written }
procedure ShowMade(const Res: TLynVal);
begin
  WriteLn('Made ', Res.GetStr('path'));
  if Res.GetStr('namespace') <> '' then WriteLn('In files that show it: ', Res.GetStr('namespace'));
  if Res.GetStr('route') <> '' then WriteLn('Its address: ', Res.GetStr('route'));
end;

procedure Run;
var
  Dir, Preset, OutDir, Ext: AnsiString;
  Port, N: Integer;
  Chk: TLynCheckResult;
  CF: TLynCompiledFile;
  Cfg: TLynConfig;
  Res: TLynVal;
  I: SizeInt;
begin
  if (Cmd = 'help') or (Cmd = '--help') or (Cmd = '-h') then PrintHelp
  else if (Cmd = 'version') or (Cmd = '--version') or (Cmd = '-v') then WriteLn('lyn-pascal ' + LYN_PASCAL_VERSION)
  else if Cmd = 'lsp' then LynLspRunStdio
  else if Cmd = 'new' then
  begin
    ReadArgs(['--preset', '--ext'], ['--minimal', '--api', '--saas']);
    Dir := Arg(0, 1, '');
    Preset := Option('--preset', 'default');
    if Has('--minimal') then Preset := 'minimal'
    else if Has('--api') then Preset := 'api'
    else if Has('--saas') then Preset := 'saas';
    Ext := Option('--ext', 'lynpa');
    if Copy(Ext, 1, 1) = '.' then Delete(Ext, 1, 1);
    LynScaffoldNewProject(Dir, Preset, Ext);
    WriteLn('Made a new app (', Preset, ') in ', Dir, '. Next: lynpa dev ', Dir);
  end
  else if Cmd = 'make:migration' then
  begin
    ReadArgs([], []);
    Cfg := LynLoadConfig(AppDir(1));
    WriteLn('Made ', LynMakeMigration(Arg(0, 2, ''), LynJoinPath(Cfg.RootDir, Cfg.MigrationsDir)));
  end
  else if Cmd = 'make:model' then
  begin
    ReadArgs([], []);
    WriteLn('Made ', LynMakeModel(Arg(0, 2, ''), LynJoinPath(AppDir(1), 'app/Models')));
  end
  else if Cmd = 'make:crud' then
  begin
    ReadArgs(['--fields'], ['--auth', '--virtual', '--force']);
    Cfg := LynLoadConfig(AppDir(1));
    if (Cfg.DatabasePath <> '') and (Cfg.DatabasePath <> ':memory:') then LynDbPrepare(LynJoinPath(Cfg.RootDir, Cfg.DatabasePath));
    ShowMade(LynUiCrud(Cfg, Arg(0, 2, ''), Option('--fields', ''), Has('--virtual'), Has('--auth'), Has('--force')));
  end
  else if Cmd = 'ui:list' then
  begin
    ReadArgs([], []);
    Res := LynUiCatalog(LynLoadConfig(AppDir(0)))['catalog'];
    for I := 0 to Res.Len - 1 do
      WriteLn(PadRight(Res.At[I].GetStr('name'), 14), StrUtils.IfThen(Res.At[I].GetBool('installed'), 'in the app  ', '            '), Res.At[I].GetStr('desc'));
  end
  else if (Cmd = 'ui:add') or (Cmd = 'ui:install') then
  begin
    ReadArgs([], ['--force']);
    Cfg := LynLoadConfig(AppDir(1));
    if Cmd = 'ui:add' then ShowMade(LynUiAdd(Cfg, Arg(0, 2, ''), Has('--force')))
    else if not FileExists(Arg(0, 2, '')) then Stop('There is no file ' + Given[0])
    else ShowMade(LynUiInstall(Cfg, LynReadFileText(Given[0]), Has('--force')));
  end
  else if Cmd = 'compile' then
  begin
    ReadArgs([], []);
    Dir := Arg(0, 1, '');
    if not FileExists(Dir) or DirectoryExists(Dir) then Stop('There is no file ' + Dir);
    CF := LynCheckOneFile(Dir, LynReadFileText(Dir));
    WriteLn('// Pascal');
    WriteLn(CF.PascalCode);
    if CF.JsCode <> '' then
    begin
      WriteLn('// JavaScript');
      WriteLn(CF.JsCode);
    end
    else WriteLn('// No JavaScript: nothing in this file has state or handlers');
  end
  else if Cmd = 'check' then
  begin
    ReadArgs([], ['--no-fpc']);
    Chk := LynCheckProject(AppDir(0), not Has('--no-fpc'));
    if not Chk.Ok then
    begin
      LynPrintErrors(Chk);
      Halt(1);
    end;
    WriteLn('Checked ', Chk.FileCount, ' source files: 0 problems.');
  end
  else if (Cmd = 'list') or (Cmd = 'routes') then
  begin
    ReadArgs([], ['--json']);
    LynListProject(AppDir(0), Has('--json'));
  end
  else if Cmd = 'build' then
  begin
    ReadArgs(['--out'], []);
    Dir := AppDir(0);
    OutDir := Option('--out', LynJoinPath(Dir, 'dist'));
    if not LynBuildProject(Dir, OutDir) then Halt(1);
    WriteLn('Built ', OutDir, ': start it with ', LynJoinPath(OutDir, 'server'), ' --port 8080. It needs APP_ENV=production and an APP_KEY.');
  end
  else if (Cmd = 'serve') or (Cmd = 'dev') then
  begin
    ReadArgs(['--host', '--port'], []);
    if not TryStrToInt(Option('--port', IntToStr(LynReadConfig(FolderOf(AppDir(0))).Port)), Port) or (Port < 1) or (Port > 65535) then Stop('--port needs a number from 1 to 65535');
    Halt(LynServeProject(AppDir(0), Option('--host', '127.0.0.1'), Port, Cmd = 'dev'));
  end
  else if (Cmd = 'migrate') or (Cmd = 'migrate:status') or (Cmd = 'schedule:run') or (Cmd = 'schedule:work') then
  begin
    ReadArgs([], []);
    Halt(LynRunInApp(AppDir(0), [Cmd]));
  end
  else if Cmd = 'migrate:rollback' then
  begin
    ReadArgs(['--steps'], []);
    if not TryStrToInt(Option('--steps', '1'), N) or (N < 1) then Stop('--steps needs a number');
    Halt(LynRunInApp(AppDir(0), [Cmd, IntToStr(N)]));
  end
  else if Cmd = 'queue:work' then
  begin
    ReadArgs([], ['--once']);
    if Has('--once') then Halt(LynRunInApp(AppDir(0), [Cmd, '--once']));
    Halt(LynRunInApp(AppDir(0), [Cmd]));
  end
  else
  begin
    WriteLn(StdErr, 'lynpa has no command ', Cmd);
    PrintHelp;
    Halt(1);
  end;
end;

begin
  Cmd := LowerCase(ParamStr(1));
  if Cmd = '' then Cmd := 'help';
  try
    Run;
  except
    on E: ELynCompileError do Stop(E.FileName + ':' + IntToStr(E.Line) + ': [' + E.Code + '] ' + E.Message);
    on E: Exception do Stop(E.Message);
  end;
end.
