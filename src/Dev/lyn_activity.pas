unit lyn_activity;

{$mode objfpc}{$H+}

{ What Lyn Studio keeps of what an app does when nobody looks at it: the last mails and each task's last run, in files of
  .lyn-cache/studio. Only while developing, only while Studio is in use on this machine (on.json), and only in a process
  that one of Lyn's own commands started. Keeping never changes sending, and never holds a task up. }

interface

uses
  SysUtils, Classes, DateUtils, Math, BaseUnix, Unix, lyn_types, lyn_config, lyn_crypto, lyn_mask;

type
  { A task that runs: its file is locked as long as its process lives }
  TLynRunMark = record
    Fd: cint;
    FileName, Key, At: AnsiString;
  end;

{ This process keeps mails and runs in Dir (the cache folder), as long as it may; '' for no longer }
procedure LynKeepActivity(const CacheDir: AnsiString);
{ Whether it does now }
function LynKeepsActivity: Boolean;
{ Studio is in use here, for the next 24 hours }
procedure LynActivityRenew(const CacheDir: AnsiString);

{ Mail: sentAt, from, replyTo, to, cc, bcc, subject, transport, status, error, text, html, headers, attachments }
procedure LynKeepMail(const Mail: TLynVal);
{ Newest first, each with its id }
function LynKeptMails(const CacheDir: AnsiString): TLynVal;
procedure LynClearMails(const CacheDir: AnsiString);
{ Deletes the mails older than a day, and all past the limits }
procedure LynPruneMails(const CacheDir: AnsiString);

{ Key: LynTaskKey. False when nothing is kept }
function LynRunStarted(const Key: AnsiString; out Mark: TLynRunMark): Boolean;
{ Keys: of all tasks there are; others are forgotten }
procedure LynRunEnded(var Mark: TLynRunMark; const Error_: AnsiString; Failed: Boolean; DurationMs: Double; const Keys: TStringArray);
{ key -> running, last (startedAt, status, durationMs, error) }
function LynKeptRuns(const CacheDir: AnsiString): TLynVal;
{ The same for a task when others are added or moved: its name, and which one of that name }
function LynTaskKey(const Name: AnsiString; Number: Integer): AnsiString;
{ This machine's name }
function LynMachine: AnsiString;
{ A lock file, held until the process ends or closes it; -1 when somebody else has it. Programs that are started don't get it }
function LynTryLock(const Path: AnsiString; Tries: Integer = 1): cint;
procedure LynUnlock(Fd: cint);

implementation

const
  DAY = 86400;
  MAILS = 50;
  MAIL_BYTES = 8 * 1024 * 1024;
  BODY_BYTES = 256 * 1024;
  ITEMS = 100;

var
  GKeepIn: AnsiString = '';

function UnixNow: Int64;
begin
  Result := DateTimeToUnix(Now, False);
end;

{ 16 digits of microseconds, which sort by time }
function Stamp(AgoSeconds: Int64 = 0): AnsiString;
var
  T: timeval;
begin
  fpGetTimeOfDay(@T, nil);
  Result := Format('%.16d-', [(Int64(T.tv_sec) - AgoSeconds) * 1000000 + T.tv_usec]);
end;

function LynMachine: AnsiString;
begin
  Result := GetHostName;
end;

{ Dir of the store with permissions for this user only, made when it isn't there; '' when it can't be }
function Folder(const CacheDir, Name: AnsiString): AnsiString;
var
  St: Stat;
  One: AnsiString;
begin
  Result := '';
  LynEnsureDir(CacheDir);
  One := LynJoinPath(CacheDir, 'studio');
  while True do
  begin
    FpMkdir(One, &700);
    if (FpLstat(One, St) <> 0) or not FpS_ISDIR(St.st_mode) or (St.st_uid <> FpGetEUid) then Exit;
    if (St.st_mode and &077 <> 0) and (FpChmod(One, &700) <> 0) then Exit;
    if (Name = '') or (ExtractFileName(One) = Name) then Exit(One);
    One := LynJoinPath(One, Name);
  end;
end;

function ReadJson(const Path: AnsiString): TLynVal;
var
  Ok: Boolean;
begin
  Result := LynNull;
  try
    if FileExists(Path) then Result := LynJsonDecode(LynReadFileText(Path), Ok);
    if Result.Kind <> lvObj then Result := LynNull;
  except
    on E: Exception do Result := LynNull;
  end;
end;

function Files(const Dir, Ending: AnsiString): TStringList;
var
  SR: TSearchRec;
begin
  Result := TStringList.Create;
  Result.CaseSensitive := True;
  if FindFirst(LynJoinPath(Dir, '*'), faAnyFile, SR) = 0 then
  try
    repeat
      if (SR.Attr and faDirectory = 0) and (Copy(SR.Name, Length(SR.Name) - Length(Ending) + 1, Length(Ending)) = Ending) then Result.Add(SR.Name);
    until FindNext(SR) <> 0;
  finally
    FindClose(SR);
  end;
  Result.Sort;
end;

{ The files of studio/mail that Lyn wrote, by their names: <16 digits>-<hex>.json, and with .<hex> behind it while one is
  written. The cache folder can be one that others use too. }
function MailFiles(const Dir: AnsiString): TStringList;
var
  I, N: Integer;
  Ours: Boolean;
begin
  Result := Files(Dir, '');
  for I := Result.Count - 1 downto 0 do
  begin
    Ours := (Length(Result[I]) > 22) and (Result[I][17] = '-') and (Pos('.json', Result[I]) > 18);
    for N := 1 to 16 do Ours := Ours and (Result[I][N] in ['0'..'9']);
    if not Ours then Result.Delete(I);
  end;
end;

procedure LynKeepActivity(const CacheDir: AnsiString);
begin
  GKeepIn := CacheDir;
end;

function LynKeepsActivity: Boolean;
var
  On_: TLynVal;
begin
  Result := False;
  if (GKeepIn = '') or LynConfigIsProd(GLynConfig) then Exit;
  On_ := ReadJson(LynJoinPath(GKeepIn, 'studio/on.json'));
  if On_.IsNull or (On_['until'].Kind <> lvInt) then Exit;
  if On_.GetStr('machine') <> LynMachine then Exit;
  if On_.GetInt('until') <= UnixNow then
  begin
    LynClearMails(GKeepIn); // nobody looks at them any more
    Exit;
  end;
  Result := True;
end;

procedure LynActivityRenew(const CacheDir: AnsiString);
var
  On_: TLynVal;
  Dir: AnsiString;
begin
  if LynConfigIsProd(GLynConfig) then Exit;
  On_ := ReadJson(LynJoinPath(CacheDir, 'studio/on.json'));
  // (a page of Studio makes several requests)
  if not On_.IsNull and (On_.GetStr('machine') = LynMachine) and (Abs(On_.GetInt('until') - UnixNow - DAY) < 60) then Exit;
  try
    Dir := Folder(CacheDir, '');
    if Dir <> '' then LynWriteSecretFile(LynJoinPath(Dir, 'on.json'), LynObj([LynStr('machine'), LynStr(LynMachine), LynStr('until'), LynInt(UnixNow + DAY)]).ToJson);
  except
    on E: Exception do ; // a folder that can't be written: Studio has nothing to show then
  end;
end;

{ ---- mails ---- }

function Short(const S: AnsiString): AnsiString;
begin
  Result := LynCutText(LynValidUtf8(Copy(S, 1, 8192)), 1000);
end;

function ShortList(const V: TLynVal): TLynVal;
var
  I: SizeInt;
begin
  Result := LynArr;
  if V.Kind = lvArr then
    for I := 0 to Min(V.Len, ITEMS) - 1 do Result.Push(LynStr(Short(V.At[I].AsStr)));
end;

procedure LynKeepMail(const Mail: TLynVal);
var
  Dir, Text, Html: AnsiString;
  CutText, CutHtml: Boolean;
  Headers, Attachments, One, Error_: TLynVal;
  I: SizeInt;

  { A text, or null when there is none }
  function OrNull(const S: AnsiString): TLynVal;
  begin
    if S = '' then Result := LynNull else Result := LynStr(S);
  end;

begin
  try
    if not LynKeepsActivity then Exit;
    Dir := Folder(GKeepIn, 'mail');
    if Dir = '' then Exit;
    Text := LynCutBytes(Copy(Mail.GetStr('text'), 1, BODY_BYTES + 8), BODY_BYTES, CutText);
    Html := LynCutBytes(Copy(Mail.GetStr('html'), 1, BODY_BYTES + 8), BODY_BYTES, CutHtml);
    Headers := LynArr;
    for I := 0 to Min(Mail['headers'].Len, ITEMS) - 1 do
    begin
      One := Mail['headers'].At[I];
      Headers.Push(LynObj([LynStr('name'), LynStr(Short(One.GetStr('name'))), LynStr('value'), LynStr(Short(One.GetStr('value')))]));
    end;
    Attachments := LynArr;
    for I := 0 to Min(Mail['attachments'].Len, ITEMS) - 1 do
    begin
      One := Mail['attachments'].At[I];
      Attachments.Push(LynObj([LynStr('name'), LynStr(Short(One.GetStr('name'))), LynStr('type'), OrNull(Short(One.GetStr('type'))), LynStr('bytes'), LynInt(One.GetInt('bytes'))]));
    end;
    if Mail.GetStr('error') = '' then Error_ := LynNull else Error_ := LynStr(LynMaskMessage(Mail.GetStr('error')));
    LynWriteSecretFile(LynJoinPath(Dir, Stamp + LynRandomHex(4) + '.json'), LynObj([
      LynStr('sentAt'), LynInt(UnixNow),
      LynStr('from'), OrNull(Short(Mail.GetStr('from'))),
      LynStr('replyTo'), OrNull(Short(Mail.GetStr('replyTo'))),
      LynStr('to'), ShortList(Mail['to']), LynStr('cc'), ShortList(Mail['cc']), LynStr('bcc'), ShortList(Mail['bcc']),
      LynStr('recipients'), LynInt(Mail['to'].Len + Mail['cc'].Len + Mail['bcc'].Len),
      LynStr('subject'), LynStr(Short(Mail.GetStr('subject'))),
      LynStr('transport'), LynStr(Short(Mail.GetStr('transport'))),
      LynStr('status'), Mail['status'], LynStr('error'), Error_,
      LynStr('text'), OrNull(LynValidUtf8(Text)), LynStr('html'), OrNull(LynValidUtf8(Html)), LynStr('cut'), LynBool(CutText or CutHtml),
      LynStr('headers'), Headers, LynStr('attachments'), Attachments]).ToJson);
    LynPruneMails(GKeepIn);
  except
    on E: Exception do ; // the mail is on its way all the same
  end;
end;

{ The files that stay, newest first }
function Pruned(const CacheDir: AnsiString): TStringList;
var
  Dir, Oldest, Path: AnsiString;
  All: TStringList;
  I: Integer;
  Bytes: Int64;
  SR: TSearchRec;
begin
  Result := TStringList.Create;
  Dir := LynJoinPath(CacheDir, 'studio/mail');
  Oldest := Stamp(DAY);
  Bytes := 0;
  All := MailFiles(Dir);
  try
    for I := All.Count - 1 downto 0 do
    begin
      Path := LynJoinPath(Dir, All[I]);
      if ExtractFileExt(All[I]) <> '.json' then
      begin
        // of a process that died while it wrote
        if (FileAge(Path) > 0) and (FileDateToDateTime(FileAge(Path)) < Now - 1 / 1440) then DeleteFile(Path);
        Continue;
      end;
      if FindFirst(Path, faAnyFile, SR) = 0 then Bytes := Bytes + SR.Size;
      FindClose(SR);
      if (Result.Count >= MAILS) or (Bytes > MAIL_BYTES) or (All[I] < Oldest) then DeleteFile(Path) else Result.Add(All[I]);
    end;
  finally
    All.Free;
  end;
end;

procedure LynPruneMails(const CacheDir: AnsiString);
begin
  Pruned(CacheDir).Free;
end;

function LynKeptMails(const CacheDir: AnsiString): TLynVal;
var
  Names: TStringList;
  I: Integer;
  M: TLynVal;
begin
  Result := LynArr;
  Names := Pruned(CacheDir);
  try
    for I := 0 to Names.Count - 1 do
    begin
      M := ReadJson(LynJoinPath(CacheDir, 'studio/mail/' + Names[I]));
      // (not one that this version wrote)
      if M.IsNull or (M['sentAt'].Kind <> lvInt) or (M['to'].Kind <> lvArr) or (M['headers'].Kind <> lvArr) or (M['cut'].Kind <> lvBool) or (M['subject'].Kind <> lvStr) then Continue;
      Result.Push(LynMerge(LynObj([LynStr('id'), LynStr(ChangeFileExt(Names[I], ''))]), M));
    end;
  finally
    Names.Free;
  end;
end;

procedure LynClearMails(const CacheDir: AnsiString);
var
  All: TStringList;
  I: Integer;
begin
  All := MailFiles(LynJoinPath(CacheDir, 'studio/mail'));
  try
    for I := 0 to All.Count - 1 do DeleteFile(LynJoinPath(CacheDir, 'studio/mail/' + All[I]));
  finally
    All.Free;
  end;
end;

{ ---- runs ---- }

function LynTaskKey(const Name: AnsiString; Number: Integer): AnsiString;
begin
  Result := Copy(LynSha256Hex(Name + #10 + IntToStr(Number)), 1, 40);
end;

function LynTryLock(const Path: AnsiString; Tries: Integer): cint;
begin
  Result := FpOpen(Path, O_RDWR or O_CREAT, &600);
  if Result < 0 then Exit(-1);
  FpFcntl(Result, F_SETFD, FD_CLOEXEC);
  while fpFlock(Result, LOCK_EX or LOCK_NB) <> 0 do
  begin
    Dec(Tries);
    if Tries <= 0 then
    begin
      FpClose(Result);
      Exit(-1);
    end;
    Sleep(5);
  end;
end;

procedure LynUnlock(Fd: cint);
begin
  if Fd < 0 then Exit;
  fpFlock(Fd, LOCK_UN);
  FpClose(Fd);
end;

function LynRunStarted(const Key: AnsiString; out Mark: TLynRunMark): Boolean;
var
  Dir: AnsiString;
begin
  Mark := Default(TLynRunMark);
  Mark.Fd := -1;
  Result := False;
  try
    if not LynKeepsActivity then Exit;
    Dir := Folder(GKeepIn, 'runs');
    if Dir = '' then Exit;
    Mark.Key := Key;
    Mark.At := Stamp + LynRandomHex(4);
    Mark.FileName := LynJoinPath(Dir, Mark.At + '-' + Key + '.run');
    Mark.Fd := LynTryLock(Mark.FileName);
    if Mark.Fd < 0 then Exit;
    FpWrite(Mark.Fd, '1', 1); // (empty: not locked yet)
    Result := True;
  except
    on E: Exception do Result := False;
  end;
end;

{ The runs that have a file: going holds the keys of those whose process lives; the others died }
procedure Marks(const CacheDir: AnsiString; out Going: TStringArray; var Last: TLynVal; Gone: TStringList);
var
  All: TStringList;
  I: Integer;
  Path, Key, At: AnsiString;
  Fd: cint;
  St: Stat;
begin
  Going := nil;
  All := Files(LynJoinPath(CacheDir, 'studio/runs'), '.run');
  try
    for I := 0 to All.Count - 1 do
    begin
      if Length(All[I]) <> 16 + 1 + 8 + 1 + 40 + 4 then Continue;
      Path := LynJoinPath(CacheDir, 'studio/runs/' + All[I]);
      At := Copy(All[I], 1, 25);
      Key := Copy(All[I], 27, 40);
      Fd := FpOpen(Path, O_RDONLY);
      if Fd < 0 then Continue; // it ended just now
      if fpFlock(Fd, LOCK_SH or LOCK_NB) <> 0 then
      begin
        SetLength(Going, Length(Going) + 1);
        Going[High(Going)] := Key;
      end
      else if (FpFstat(Fd, St) = 0) and (St.st_size > 0) and FileExists(Path) then
      begin
        if Last[Key].GetStr('at') < At then
          Last[Key] := LynObj([LynStr('at'), LynStr(At), LynStr('status'), LynStr('failed'), LynStr('durationMs'), LynNull,
            LynStr('error'), LynStr('The task''s process ended before it finished')]);
        if Gone <> nil then Gone.Add(Path);
      end;
      FpClose(Fd);
    end;
  finally
    All.Free;
  end;
end;

{ schedule.json, without what isn't a run }
function LastRuns(const CacheDir: AnsiString): TLynVal;
var
  All, One: TLynVal;
  I: SizeInt;
begin
  Result := LynObj;
  All := ReadJson(LynJoinPath(CacheDir, 'studio/schedule.json'));
  if All.IsNull then Exit;
  for I := 0 to All.Len - 1 do
  begin
    One := LynPairAt(All, I).Val;
    if (One.Kind = lvObj) and (Length(One.GetStr('at')) = 25) and ((One.GetStr('status') = 'ran') or (One.GetStr('status') = 'failed')) and
      (One['durationMs'].Kind in [lvNull, lvInt, lvFloat]) and (One['error'].Kind in [lvNull, lvStr]) then Result[LynPairAt(All, I).Key] := One;
  end;
end;

procedure LynRunEnded(var Mark: TLynRunMark; const Error_: AnsiString; Failed: Boolean; DurationMs: Double; const Keys: TStringArray);
var
  Dir, Why: AnsiString;
  Fd: cint;
  Last, Kept, Err: TLynVal;
  Going: TStringArray;
  Gone: TStringList;
  I: SizeInt;
begin
  if Mark.Fd < 0 then Exit;
  try
    Dir := LynJoinPath(GKeepIn, 'studio');
    Fd := LynTryLock(LynJoinPath(Dir, 'schedule.lock'), 20); // the task isn't held up for this
    if Fd >= 0 then
    begin
      Gone := TStringList.Create;
      try
        Last := LastRuns(GKeepIn);
        Marks(GKeepIn, Going, Last, Gone);
        Err := LynNull;
        if Failed then
        begin
          Why := LynMaskMessage(Error_);
          if Why = '' then Why := 'The task failed';
          Err := LynStr(Why);
        end;
        if Last[Mark.Key].GetStr('at') < Mark.At then
          Last[Mark.Key] := LynObj([LynStr('at'), LynStr(Mark.At), LynStr('status'), LynStr(BoolToStr(Failed, 'failed', 'ran')),
            LynStr('durationMs'), LynFloat(Round(DurationMs * 100) / 100), LynStr('error'), Err]);
        Kept := LynObj;
        for I := 0 to High(Keys) do
          if Last.Has(Keys[I]) then Kept[Keys[I]] := Last[Keys[I]];
        LynWriteSecretFile(LynJoinPath(Dir, 'schedule.json'), Kept.ToJson);
        for I := 0 to Gone.Count - 1 do DeleteFile(Gone[I]);
      finally
        Gone.Free;
        LynUnlock(Fd);
      end;
    end;
  except
    on E: Exception do ;
  end;
  DeleteFile(Mark.FileName);
  LynUnlock(Mark.Fd);
  Mark.Fd := -1;
end;

function LynKeptRuns(const CacheDir: AnsiString): TLynVal;
var
  Last, One, Entry: TLynVal;
  Going: TStringArray;
  I: SizeInt;
begin
  Result := LynObj;
  Last := LastRuns(CacheDir);
  Marks(CacheDir, Going, Last, nil);
  for I := 0 to Last.Len - 1 do
  begin
    One := LynPairAt(Last, I).Val;
    Result[LynPairAt(Last, I).Key] := LynObj([LynStr('running'), LynBool(False), LynStr('last'), LynObj([
      LynStr('startedAt'), LynInt(StrToInt64Def(Copy(One.GetStr('at'), 1, 16), 0) div 1000000), LynStr('status'), One['status'],
      LynStr('durationMs'), One['durationMs'], LynStr('error'), One['error']])]);
  end;
  for I := 0 to High(Going) do
  begin
    Entry := Result[Going[I]];
    if Entry.IsNull then Entry := LynObj([LynStr('running'), LynBool(True), LynStr('last'), LynNull]) else Entry['running'] := LynBool(True);
    Result[Going[I]] := Entry;
  end;
end;

end.
