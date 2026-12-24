unit lyn_runnow;

{$mode objfpc}{$H+}

{ Run now in Studio's Schedules: the task runs in a process of its own (this program with schedule:task), so that one that
  ends its process, or takes for ever, doesn't take the server with it. }

interface

uses
  SysUtils, Classes, process, BaseUnix, lyn_types, lyn_config, lyn_crypto, lyn_db, lyn_batteries, lyn_activity;

{ Status: ran, failed, skipped or running (it goes on; its result is in the last runs later) }
procedure LynRunTaskNow(const Cfg: TLynConfig; Index: SizeInt; const Id, Key: AnsiString; out Status, Error_: AnsiString; out DurationMs: Double);
{ What the process does: runs the task and leaves its result, when somebody still waits for it. The exit code }
function LynRunTaskHere(const Cfg: TLynConfig; const Id, ResultFile: AnsiString): Integer;
{ When a server starts: files of runs that nobody waits for any more }
procedure LynForgetTaskFiles(const Cfg: TLynConfig);

implementation

const
  WAIT_MS = 30000;
  STILL = 'Not run: it is still running';

function RunDir(const Cfg: TLynConfig): AnsiString;
begin
  Result := LynJoinPath(LynJoinPath(Cfg.RootDir, Cfg.CacheDir), 'studio/run');
end;

function LockOf(const Cfg: TLynConfig; const Key: AnsiString): AnsiString;
begin
  Result := LynJoinPath(RunDir(Cfg), 'run-now-' + Copy(LynSha256Hex(Key), 1, 24) + '.lock');
end;

function MakeDir(const Cfg: TLynConfig): Boolean;
begin
  Result := LynEnsureDir(RunDir(Cfg));
  if Result then FpChmod(RunDir(Cfg), &700);
end;

procedure RunLocked(const Cfg: TLynConfig; Index: SizeInt; const Key: AnsiString; out Status, Error_: AnsiString; out DurationMs: Double);
var
  Fd: cint;
begin
  DurationMs := -1;
  Fd := LynTryLock(LockOf(Cfg, Key));
  if Fd < 0 then
  begin
    Status := 'skipped';
    Error_ := STILL;
    Exit;
  end;
  // (the lock is given back before the caller hears that the run is over)
  try
    LynScheduleRunTask(Index, Status, Error_, DurationMs);
  finally
    LynUnlock(Fd);
  end;
end;

procedure LynRunTaskNow(const Cfg: TLynConfig; Index: SizeInt; const Id, Key: AnsiString; out Status, Error_: AnsiString; out DurationMs: Double);
var
  P: TProcess;
  Res: AnsiString;
  Began: QWord;
  V: TLynVal;
begin
  Status := 'failed';
  Error_ := '';
  DurationMs := -1;
  if not MakeDir(Cfg) then
  begin
    Error_ := 'The folder ' + Cfg.CacheDir + '/studio can''t be written';
    Exit;
  end;
  // A database in this process's memory is nowhere else
  if LynDbInstance.Path = ':memory:' then
  begin
    RunLocked(Cfg, Index, Key, Status, Error_, DurationMs);
    Exit;
  end;
  Res := LynJoinPath(RunDir(Cfg), LynRandomHex(12) + '.json');
  LynWriteSecretFile(Res + '.wait', '');
  P := TProcess.Create(nil);
  try
    P.Executable := ParamStr(0);
    P.Parameters.Add('schedule:task');
    P.Parameters.Add(Id);
    P.Parameters.Add(Res);
    P.CurrentDirectory := Cfg.RootDir;
    P.Options := [];
    P.Execute;
    Began := GetTickCount64;
    while P.Running and (GetTickCount64 - Began < WAIT_MS) and not FileExists(Res) do Sleep(20);
    if P.Running and not FileExists(Res) then
    begin
      // It goes on. When it is done, nobody waits for its result
      DeleteFile(Res + '.wait');
      Status := 'running';
      Exit;
    end;
    // (the process ends right after it)
    Began := GetTickCount64;
    while P.Running and (GetTickCount64 - Began < 5000) do Sleep(5);
    if FileExists(Res) then
    begin
      V := LynJsonDecode(LynReadFileText(Res));
      Status := V.GetStr('status', 'failed');
      Error_ := V.GetStr('error');
      DurationMs := V.GetFloat('durationMs', -1);
      if V['durationMs'].IsNull then DurationMs := -1;
    end
    else if P.ExitCode <> 0 then Error_ := 'The task ended its process (exit code ' + IntToStr(P.ExitCode) + ')'
    else if WIFSIGNALED(P.ExitStatus) then Error_ := 'The task ended its process (signal ' + IntToStr(WTERMSIG(P.ExitStatus)) + ')'
    else Error_ := 'The task ended its process (exit code 0)';
  finally
    if Status <> 'running' then
    begin
      DeleteFile(Res + '.wait');
      DeleteFile(Res);
    end;
    P.Free;
  end;
end;

function LynRunTaskHere(const Cfg: TLynConfig; const Id, ResultFile: AnsiString): Integer;
var
  Tasks, Ms, Err: TLynVal;
  I: SizeInt;
  Status, Error_: AnsiString;
  Took: Double;
begin
  Result := 0;
  Tasks := LynScheduleList;
  Status := 'failed';
  Error_ := 'No task has this id';
  Took := -1;
  for I := 0 to Tasks.Len - 1 do
    if Tasks.At[I].GetStr('id') = Id then
    begin
      if not MakeDir(Cfg) then Exit(1);
      RunLocked(Cfg, I, Tasks.At[I].GetStr('key'), Status, Error_, Took);
    end;
  if Took < 0 then Ms := LynNull else Ms := LynFloat(Took);
  if Error_ = '' then Err := LynNull else Err := LynStr(Error_);
  if (ResultFile <> '') and FileExists(ResultFile + '.wait') then
    LynWriteSecretFile(ResultFile, LynObj([LynStr('status'), LynStr(Status), LynStr('error'), Err, LynStr('durationMs'), Ms]).ToJson);
end;

procedure LynForgetTaskFiles(const Cfg: TLynConfig);
var
  SR: TSearchRec;
begin
  if FindFirst(LynJoinPath(RunDir(Cfg), '*.json*'), faAnyFile, SR) <> 0 then Exit;
  try
    repeat
      if (SR.Attr and faDirectory) = 0 then DeleteFile(LynJoinPath(RunDir(Cfg), SR.Name));
    until FindNext(SR) <> 0;
  finally
    FindClose(SR);
  end;
end;

end.
