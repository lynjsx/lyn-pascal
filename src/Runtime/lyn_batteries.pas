unit lyn_batteries;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, StrUtils, DateUtils, Math, Sockets, Unix, BaseUnix,
  lyn_types, lyn_crypto, lyn_config, lyn_db, lyn_html, lyn_activity;

type
  TLynJobHandler = function(JobId: Int64; const Payload: TLynVal): TLynVal;
  TLynCronTask = procedure;

  TLynCronEntry = record
    Name: AnsiString;
    Expr: AnsiString;
    Task: TLynCronTask;
    Problem: AnsiString;    // why it can't run by itself: its expression can't be read
  end;

// 1. Live updates
{ Every page that shows live(Channel, ...) gets Payload as its new value. With a database file also what another
  process publishes, e.g. queue:work; the last 500 events are kept for an hour }
procedure LynLivePublish(const Channel: AnsiString; const Payload: TLynVal);
{ -> cursor, events. Only the channels named }
function LynLiveSince(const Channels: TStringArray; SinceVersion: Int64): TLynVal;
{ Where a page starts that began at this time: what came later is told again }
function LynLiveCursor(StartUnix: Int64): Int64;
procedure LynLiveClear;
{ For Studio. -> events (newest first), channels (of the newest 1,000 events, the last one first), transport, scope }
function LynLiveKept(Limit: Integer): TLynVal;

// 2. Cache: in this process's memory (10,000 entries), or in files
procedure LynCachePut(const Key: AnsiString; const Val: TLynVal; TtlSec: Integer = 300);
function LynCacheGet(const Key: AnsiString; const Def: TLynVal): TLynVal; overload;
function LynCacheGet(const Key: AnsiString): TLynVal; overload;
procedure LynCacheForget(const Key: AnsiString);
procedure LynCacheClear;
function LynCacheEntries: TLynVal;
procedure LynCacheFilePut(const Dir, Key: AnsiString; const Val: TLynVal; TtlSec: Integer = 300);
function LynCacheFileGet(const Dir, Key: AnsiString; const Def: TLynVal): TLynVal;

// 3. Jobs, in the database
{ A handler that raises an ELynRpcError says why to whoever may see the job; of any other error only Studio and the log
  tell more than "The job failed" }
procedure LynQueueRegister(const JobName: AnsiString; Handler: TLynJobHandler);
function LynQueueDispatch(const JobName: AnsiString; const Payload: TLynVal; const OwnerId: AnsiString = ''): Int64;
procedure LynQueueUpdateProgress(JobId: Int64; Pct: Integer; const Msg: AnsiString);
function LynQueueProgress(JobId: Int64): TLynVal;
function LynQueueOwnsJob(JobId: Int64; const OwnerId: AnsiString): Boolean;
function LynQueueList(Limit: Integer = 50): TLynVal;
function LynQueueStats: TLynVal;
{ For Studio, with the errors as they were: jobs (not done and not failed), failed, progress }
function LynQueueShow: TLynVal;
{ Whether there is a failed job with this id }
function LynQueueHasFailed(const Id: AnsiString): Boolean;
function LynQueueRetry(JobId: Int64): Int64;
function LynQueueRetryAll: Integer;
function LynQueueForget(JobId: Int64): Boolean;
function LynQueueFlushFailed: Integer;
function LynQueueWork(MaxJobs: Integer = 10): Integer;

// 4. Vixie 5-field Cron Scheduler
function LynCronMatches(const Expr: AnsiString; Dt: TDateTime): Boolean;
{ The next minute it matches after From, within four years; 0 when there is none }
function LynCronNext(const Expr: AnsiString; From: TDateTime): TDateTime;
{ An expression that can't be read doesn't stop the app: that task doesn't run by itself, and Studio and the log say so }
procedure LynScheduleAdd(const Name, Expr: AnsiString; Task: TLynCronTask);
function LynScheduleRunDue(Dt: TDateTime): Integer;
{ The same for every minute after From up to Upto; a task runs once at most }
function LynScheduleRunBetween(From, Upto: TDateTime): Integer;
{ Runs one task now. Status: ran or failed }
procedure LynScheduleRunTask(Index: SizeInt; out Status, Error_: AnsiString; out DurationMs: Double);
{ -> id, name, expr, problem, key }
function LynScheduleList: TLynVal;

// 5. Mail: over SMTP when LYN_SMTP_URL is set (smtp://host:587, smtps://host:465; LYN_SMTP_USER, LYN_SMTP_PASSWORD).
//    Without it nothing leaves the computer: LynMailSent, and Sent Mail in Lyn Studio, is what would have been sent
procedure LynMailSend(const ToAddr, Subject, Body: AnsiString; const FromAddr: AnsiString = 'noreply@localhost');
function LynMailSent: TLynVal;
procedure LynMailClear;

// 6. Storage: files under StorageDir, which only this user can read
procedure LynStoragePut(const RelPath: AnsiString; const Content: RawByteString);
function LynStorageGet(const RelPath: AnsiString; out Content: RawByteString): Boolean;
function LynStorageExists(const RelPath: AnsiString): Boolean;
procedure LynStorageDelete(const RelPath: AnsiString);
function LynStorageList(const SubDir: AnsiString = ''): TStringArray;

// 7. Microservices Mesh (HMAC + Replay Nonce + Hop Cap)
procedure LynServiceRegister(const Name, BaseUrl, Secret: AnsiString);
function LynServiceSignToken(const ServiceName, Action, PayloadJson, Secret: AnsiString; Hop: Integer = 0): AnsiString;
{ Once per token. Service, Action and the payload are part of what is signed: compare them, or let LynServiceVerify do it }
function LynServiceVerifyToken(const Token, Secret: AnsiString; out Claims: TLynVal): Boolean;
function LynServiceVerify(const Token, Secret, ServiceName, Action, PayloadJson: AnsiString; out Claims: TLynVal): Boolean;
function LynServiceRegistry: TLynVal;

implementation

uses
  contnrs, lyn_fetch;

type
  TLiveEvent = record
    Version: Int64;
    Channel: AnsiString;
    Payload: TLynVal;
    AtUnix: Int64;
  end;

  TCacheEntry = class
    Key: AnsiString;
    Val: TLynVal;
    ExpiresAt: Int64;
  end;

  TJobHandlerEntry = record
    Name: AnsiString;
    Handler: TLynJobHandler;
  end;

var
  GBatLock: TRTLCriticalSection;
  GLiveVer: Int64 = 0;
  GLivePublished: LongInt = 0;
  GLiveEvents: array of TLiveEvent;
  GCache: TFPHashObjectList;
  GJobHandlers: array of TJobHandlerEntry;
  GSchedules: array of TLynCronEntry;
  GMailOutbox: TLynVal;
  GServices: TLynVal;
  GSeenNonces: TStringList;

function UnixNow: Int64;
begin
  Result := DateTimeToUnix(Now, False);
end;

{ 1. Live updates }

const
  LIVE_KEEP = 500;
  LIVE_AGE = 3600;

function LiveInDb: Boolean;
begin
  Result := LynDbInstance.IsOpen and (LynDbInstance.Path <> ':memory:');
end;

function ClockMs: Int64;
var
  T: timeval;
begin
  fpGetTimeOfDay(@T, nil);
  Result := Int64(T.tv_sec) * 1000 + T.tv_usec div 1000;
end;

function MissingTable(E: Exception): Boolean;
begin
  Result := Pos('no such table: _lyn_live', E.Message) > 0;
end;

procedure LynLivePublish(const Channel: AnsiString; const Payload: TLynVal);
const
  // Numbers never start over, also not with a new database: a page that is open would ignore them
  ADD = 'INSERT INTO _lyn_live (version, channel, payload, at) VALUES (MAX(?, (SELECT COALESCE(MAX(seq), 0) + 1 FROM sqlite_sequence WHERE name = ''_lyn_live'')), ?, ?, ?)';
var
  N, I: SizeInt;
  Text: AnsiString;
begin
  if LiveInDb then
  begin
    Text := Payload.ToJson;
    try
      LynDbInstance.Exec(ADD, [LynInt(ClockMs), LynStr(Channel), LynStr(Text), LynInt(UnixNow)]);
    except
      on E: ELynDbError do
      begin
        if not MissingTable(E) then raise;
        LynDbInstance.Exec('CREATE TABLE IF NOT EXISTS _lyn_live (version INTEGER PRIMARY KEY AUTOINCREMENT, channel TEXT NOT NULL, payload TEXT NOT NULL, at INTEGER NOT NULL)');
        LynDbInstance.Exec(ADD, [LynInt(ClockMs), LynStr(Channel), LynStr(Text), LynInt(UnixNow)]);
      end;
    end;
    if InterlockedIncrement(GLivePublished) mod 50 = 0 then
      LynDbInstance.Exec('DELETE FROM _lyn_live WHERE at < ? OR version <= (SELECT version FROM _lyn_live ORDER BY version DESC LIMIT 1 OFFSET ?)', [LynInt(UnixNow - LIVE_AGE), LynInt(LIVE_KEEP)]);
    Exit;
  end;
  EnterCriticalSection(GBatLock);
  try
    GLiveVer := Max(GLiveVer + 1, ClockMs);
    N := Length(GLiveEvents);
    if N >= LIVE_KEEP then
    begin
      for I := 100 to N - 1 do GLiveEvents[I - 100] := GLiveEvents[I];
      N := N - 100;
    end;
    SetLength(GLiveEvents, N + 1);
    GLiveEvents[N].Version := GLiveVer;
    GLiveEvents[N].Channel := Channel;
    // (a copy: what the caller does with its value later has nothing to do with the event)
    GLiveEvents[N].Payload := Payload.Clone;
    GLiveEvents[N].AtUnix := UnixNow;
  finally
    LeaveCriticalSection(GBatLock);
  end;
end;

{ The answer of a query about events; nothing while there is no table yet, and none is made }
function LiveQuery(const Sql: AnsiString; const Params: array of TLynVal): TLynVal;
begin
  try
    Result := LynDbInstance.Query(Sql, Params);
  except
    on E: ELynDbError do
      if MissingTable(E) then Result := LynArr else raise;
  end;
end;

function LynLiveCursor(StartUnix: Int64): Int64;
var
  I: SizeInt;
begin
  if LiveInDb then Exit(LiveQuery('SELECT MAX(version) AS v FROM _lyn_live WHERE at < ?', [LynInt(StartUnix)]).At[0].GetInt('v'));
  EnterCriticalSection(GBatLock);
  try
    Result := 0;
    if Length(GLiveEvents) > 0 then Result := GLiveEvents[0].Version - 1;
    for I := 0 to High(GLiveEvents) do
      if GLiveEvents[I].AtUnix < StartUnix then Result := GLiveEvents[I].Version;
  finally
    LeaveCriticalSection(GBatLock);
  end;
end;

function LynLiveSince(const Channels: TStringArray; SinceVersion: Int64): TLynVal;
var
  I, J: SizeInt;
  Rows, Events: TLynVal;
  Params: array of TLynVal;
  Cursor: Int64;
  Marks: AnsiString;
begin
  Events := LynArr;
  Cursor := SinceVersion;
  if LiveInDb then
  begin
    // All channels in one step: one after the other, an event could come between two of them
    Params := nil;
    SetLength(Params, Length(Channels) + 1);
    Params[0] := LynInt(SinceVersion);
    Marks := '';
    for J := 0 to High(Channels) do
    begin
      Params[J + 1] := LynStr(Channels[J]);
      Marks := Marks + IfThen(J > 0, ', ', '') + '?';
    end;
    Rows := LiveQuery('SELECT version, channel, payload FROM _lyn_live WHERE version > ? AND channel IN (' + Marks + ') ORDER BY version', Params);
    for I := 0 to Rows.Len - 1 do
    begin
      Cursor := Rows.At[I].GetInt('version');
      Events.Push(LynObj([LynStr('id'), LynInt(Cursor), LynStr('channel'), Rows.At[I]['channel'], LynStr('payload'), LynJsonDecode(Rows.At[I].GetStr('payload'))]));
    end;
  end
  else
  begin
    EnterCriticalSection(GBatLock);
    try
      for I := 0 to High(GLiveEvents) do
        if GLiveEvents[I].Version > SinceVersion then
          for J := 0 to High(Channels) do
            if Channels[J] = GLiveEvents[I].Channel then
            begin
              Cursor := GLiveEvents[I].Version;
              Events.Push(LynObj([LynStr('id'), LynInt(Cursor), LynStr('channel'), LynStr(GLiveEvents[I].Channel), LynStr('payload'), GLiveEvents[I].Payload.Clone]));
              Break;
            end;
    finally
      LeaveCriticalSection(GBatLock);
    end;
  end;
  Result := LynObj([LynStr('cursor'), LynInt(Cursor), LynStr('events'), Events]);
end;

function LynLiveKept(Limit: Integer): TLynVal;
var
  Events, Names, Rows: TLynVal;
  I, J: SizeInt;
  Known: Boolean;
begin
  Events := LynArr;
  Names := LynArr;
  if LiveInDb then
  begin
    Rows := LiveQuery('SELECT version, channel, payload, at FROM _lyn_live ORDER BY version DESC LIMIT ?', [LynInt(Limit)]);
    for I := 0 to Rows.Len - 1 do
      Events.Push(LynObj([LynStr('id'), Rows.At[I]['version'], LynStr('channel'), Rows.At[I]['channel'], LynStr('payload'), Rows.At[I]['payload'], LynStr('at'), Rows.At[I]['at']]));
    Rows := LiveQuery('SELECT channel FROM (SELECT channel, version FROM _lyn_live ORDER BY version DESC LIMIT 1000) GROUP BY channel ORDER BY MAX(version) DESC LIMIT 200', []);
    for I := 0 to Rows.Len - 1 do Names.Push(Rows.At[I]['channel']);
  end
  else
  begin
    EnterCriticalSection(GBatLock);
    try
      for I := High(GLiveEvents) downto 0 do
      begin
        if Events.Len < Limit then
          Events.Push(LynObj([LynStr('id'), LynInt(GLiveEvents[I].Version), LynStr('channel'), LynStr(GLiveEvents[I].Channel), LynStr('payload'), LynStr(GLiveEvents[I].Payload.ToJson), LynStr('at'), LynInt(GLiveEvents[I].AtUnix)]));
        Known := Names.Len >= 200;
        for J := 0 to Names.Len - 1 do Known := Known or (Names.At[J].AsStr = GLiveEvents[I].Channel);
        if not Known then Names.Push(LynStr(GLiveEvents[I].Channel));
      end;
    finally
      LeaveCriticalSection(GBatLock);
    end;
  end;
  Result := LynObj([LynStr('events'), Events, LynStr('channels'), Names, LynStr('transport'), LynStr(IfThen(LiveInDb, 'database', 'memory')),
    LynStr('scope'), LynStr(IfThen(LiveInDb, 'shared', 'process'))]);
end;

procedure LynLiveClear;
begin
  if LiveInDb then
    LiveQuery('DELETE FROM _lyn_live', []);
  EnterCriticalSection(GBatLock);
  try
    SetLength(GLiveEvents, 0);
  finally
    LeaveCriticalSection(GBatLock);
  end;
end;

{ 2. Cache }

const
  CACHE_MAX = 10000;

{ TFPHashObjectList takes names of up to 255 characters }
function CacheName(const Key: AnsiString): ShortString;
begin
  if Length(Key) > 200 then Result := 'sha256:' + LynSha256Hex(Key) else Result := Key;
end;

procedure LynCachePut(const Key: AnsiString; const Val: TLynVal; TtlSec: Integer);
var
  E: TCacheEntry;
  I: Integer;
  T: Int64;
begin
  T := UnixNow;
  EnterCriticalSection(GBatLock);
  try
    E := TCacheEntry(GCache.Find(CacheName(Key)));
    if E = nil then
    begin
      if GCache.Count >= CACHE_MAX then
      begin
        for I := GCache.Count - 1 downto 0 do
          if (TCacheEntry(GCache[I]).ExpiresAt > 0) and (TCacheEntry(GCache[I]).ExpiresAt <= T) then GCache.Delete(I);
        if GCache.Count >= CACHE_MAX then
          for I := CACHE_MAX div 4 downto 0 do GCache.Delete(I);
        GCache.Pack;
      end;
      E := TCacheEntry.Create;
      E.Key := Key;
      GCache.Add(CacheName(Key), E);
    end;
    // (copies on the way in and out: other requests work with the same entry)
    E.Val := Val.Clone;
    if TtlSec <= 0 then E.ExpiresAt := 0 else E.ExpiresAt := T + TtlSec;
  finally
    LeaveCriticalSection(GBatLock);
  end;
end;

function LynCacheGet(const Key: AnsiString; const Def: TLynVal): TLynVal;
var
  E: TCacheEntry;
begin
  Result := Def;
  EnterCriticalSection(GBatLock);
  try
    E := TCacheEntry(GCache.Find(CacheName(Key)));
    if (E <> nil) and ((E.ExpiresAt = 0) or (UnixNow < E.ExpiresAt)) then Result := E.Val.Clone;
  finally
    LeaveCriticalSection(GBatLock);
  end;
end;

function LynCacheGet(const Key: AnsiString): TLynVal;
begin
  Result := LynCacheGet(Key, LynNull);
end;

procedure LynCacheForget(const Key: AnsiString);
var
  E: TObject;
begin
  EnterCriticalSection(GBatLock);
  try
    E := TObject(GCache.Find(CacheName(Key)));
    if E <> nil then GCache.Remove(E);
  finally
    LeaveCriticalSection(GBatLock);
  end;
end;

procedure LynCacheClear;
begin
  EnterCriticalSection(GBatLock);
  try
    GCache.Clear;
  finally
    LeaveCriticalSection(GBatLock);
  end;
end;

function LynCacheEntries: TLynVal;
var
  I: SizeInt;
  E: TCacheEntry;
  T, Rem: Int64;
begin
  Result := LynArr;
  T := UnixNow;
  EnterCriticalSection(GBatLock);
  try
    for I := 0 to GCache.Count - 1 do
    begin
      E := TCacheEntry(GCache[I]);
      if (E.ExpiresAt > 0) and (T >= E.ExpiresAt) then Continue;
      if E.ExpiresAt > 0 then Rem := E.ExpiresAt - T else Rem := -1;
      Result.Push(LynObj([
        LynStr('key'), LynStr(E.Key),
        LynStr('expiresAt'), LynInt(E.ExpiresAt),
        LynStr('ttl'), LynInt(Rem),
        LynStr('bytes'), LynInt(Length(E.Val.ToJson))
      ]));
    end;
  finally
    LeaveCriticalSection(GBatLock);
  end;
end;

procedure LynCacheFilePut(const Dir, Key: AnsiString; const Val: TLynVal; TtlSec: Integer);
var
  Exp: Int64;
  Wrap: TLynVal;
  F: AnsiString;
begin
  LynEnsureDir(Dir);
  if TtlSec <= 0 then Exp := 0 else Exp := DateTimeToUnix(Now, False) + TtlSec;
  Wrap := LynObj([LynStr('exp'), LynInt(Exp), LynStr('val'), Val]);
  F := LynJoinPath(Dir, LynSha256Hex(Key) + '.json');
  LynWriteSecretFile(F, Wrap.ToJson);
end;

function LynCacheFileGet(const Dir, Key: AnsiString; const Def: TLynVal): TLynVal;
var
  F, Raw: AnsiString;
  Wrap: TLynVal;
  Ok: Boolean;
  Exp: Int64;
begin
  Result := Def;
  F := LynJoinPath(Dir, LynSha256Hex(Key) + '.json');
  if not FileExists(F) then Exit;
  Raw := LynReadFileText(F);
  Wrap := LynJsonDecode(Raw, Ok);
  if (not Ok) or (Wrap.Kind <> lvObj) then Exit;
  Exp := Wrap.GetInt('exp', 0);
  if (Exp > 0) and (UnixNow >= Exp) then
  begin
    DeleteFile(F);
    Exit(Def);
  end;
  Result := Wrap.Get('val', Def);
end;

{ 3. Durable SQLite Queue }

procedure EnsureJobsTable;
begin
  LynDbInstance.Exec(
    'CREATE TABLE IF NOT EXISTS _lyn_jobs (' +
    'id INTEGER PRIMARY KEY AUTOINCREMENT, ' +
    'name TEXT NOT NULL, ' +
    'owner_id TEXT NOT NULL DEFAULT '''', ' +
    'status TEXT NOT NULL DEFAULT ''pending'', ' +
    'progress INTEGER NOT NULL DEFAULT 0, ' +
    'message TEXT NOT NULL DEFAULT '''', ' +
    'payload TEXT NOT NULL DEFAULT ''{}'', ' +
    'result TEXT NOT NULL DEFAULT ''{}'', ' +
    'error TEXT NOT NULL DEFAULT '''', ' +
    'public_error TEXT NOT NULL DEFAULT '''', ' +
    'attempts INTEGER NOT NULL DEFAULT 0, ' +
    'created_at TEXT NOT NULL DEFAULT (datetime(''now'')), ' +
    'updated_at TEXT NOT NULL DEFAULT (datetime(''now'')))');
  // (of a version before)
  if LynDbInstance.Scalar('SELECT COUNT(*) FROM pragma_table_info(''_lyn_jobs'') WHERE name = ''public_error''').AsInt = 0 then
    LynDbInstance.Exec('ALTER TABLE _lyn_jobs ADD COLUMN public_error TEXT NOT NULL DEFAULT ''''');
end;

{ Reading makes no table }
function HasJobs: Boolean;
begin
  Result := LynDbInstance.HasTable('_lyn_jobs');
  if Result then EnsureJobsTable;
end;

const
  JOB_FAILED = 'The job failed';
  // What may be shown to whoever the job is for
  JOB_ROW = 'SELECT id, name, owner_id, status, progress, message, payload, result, public_error AS error, attempts, created_at, updated_at FROM _lyn_jobs';

procedure LynQueueRegister(const JobName: AnsiString; Handler: TLynJobHandler);
var
  I, N: SizeInt;
begin
  EnterCriticalSection(GBatLock);
  try
    for I := 0 to High(GJobHandlers) do
      if GJobHandlers[I].Name = JobName then begin GJobHandlers[I].Handler := Handler; Exit; end;
    N := Length(GJobHandlers);
    SetLength(GJobHandlers, N + 1);
    GJobHandlers[N].Name := JobName;
    GJobHandlers[N].Handler := Handler;
  finally
    LeaveCriticalSection(GBatLock);
  end;
end;

function LynQueueDispatch(const JobName: AnsiString; const Payload: TLynVal; const OwnerId: AnsiString): Int64;
begin
  EnsureJobsTable;
  Result := LynDbInstance.InsertExec(
    'INSERT INTO _lyn_jobs (name, owner_id, status, progress, message, payload) VALUES (?, ?, ''pending'', 0, ''Queued'', ?)',
    [LynStr(JobName), LynStr(OwnerId), LynStr(Payload.ToJson)]);
  LynLivePublish('job:' + IntToStr(Result), LynObj([LynStr('id'), LynInt(Result), LynStr('status'), LynStr('pending')]));
end;

procedure LynQueueUpdateProgress(JobId: Int64; Pct: Integer; const Msg: AnsiString);
begin
  EnsureJobsTable;
  if Pct < 0 then Pct := 0 else if Pct > 100 then Pct := 100;
  LynDbInstance.Exec(
    'UPDATE _lyn_jobs SET progress = ?, message = ?, updated_at = datetime(''now'') WHERE id = ?',
    [LynInt(Pct), LynStr(Msg), LynInt(JobId)]);
  LynLivePublish('job:' + IntToStr(JobId), LynObj([LynStr('id'), LynInt(JobId), LynStr('progress'), LynInt(Pct), LynStr('message'), LynStr(Msg)]));
end;

function LynQueueProgress(JobId: Int64): TLynVal;
var
  Row, ResObj: TLynVal;
  Ok: Boolean;
begin
  if not HasJobs then Exit(LynNull);
  Row := LynDbInstance.QueryOne(JOB_ROW + ' WHERE id = ?', [LynInt(JobId)]);
  if Row.IsNull then Exit(LynNull);
  ResObj := LynJsonDecode(Row.GetStr('result', '{}'), Ok);
  if not Ok then ResObj := LynObj;
  Result := LynObj([
    LynStr('id'), Row['id'],
    LynStr('name'), Row['name'],
    LynStr('owner_id'), Row['owner_id'],
    LynStr('status'), Row['status'],
    LynStr('progress'), Row['progress'],
    LynStr('message'), Row['message'],
    LynStr('result'), ResObj,
    LynStr('error'), Row['error'],
    LynStr('attempts'), Row['attempts'],
    LynStr('created_at'), Row['created_at'],
    LynStr('updated_at'), Row['updated_at']
  ]);
end;

function LynQueueOwnsJob(JobId: Int64; const OwnerId: AnsiString): Boolean;
var
  Row: TLynVal;
  Own: AnsiString;
begin
  if not HasJobs then Exit(False);
  Row := LynDbInstance.QueryOne('SELECT owner_id FROM _lyn_jobs WHERE id = ?', [LynInt(JobId)]);
  if Row.IsNull then Exit(False);
  Own := Row.GetStr('owner_id', '');
  // A job that nobody was named for is nobody's
  Result := (Own <> '') and (Own = OwnerId);
end;

function LynQueueList(Limit: Integer): TLynVal;
begin
  if not HasJobs then Exit(LynArr);
  Result := LynDbInstance.Query(JOB_ROW + ' ORDER BY id DESC LIMIT ?', [LynInt(Limit)]);
end;

function LynQueueStats: TLynVal;
var
  Row: TLynVal;
begin
  Row := LynObj;
  if HasJobs then
    Row := LynDbInstance.QueryOne('SELECT SUM(status = ''pending'') AS p, SUM(status = ''running'') AS r, SUM(status = ''failed'') AS f, SUM(status = ''completed'') AS c FROM _lyn_jobs');
  Result := LynObj([
    LynStr('pending'), LynInt(Row.GetInt('p')),
    LynStr('delayed'), LynInt(0),
    LynStr('reserved'), LynInt(Row.GetInt('r')),
    LynStr('failed'), LynInt(Row.GetInt('f')),
    LynStr('completed'), LynInt(Row.GetInt('c')),
    LynStr('queues'), LynObj
  ]);
  if Row.GetInt('p') + Row.GetInt('r') > 0 then Result['queues'] := LynObj([LynStr('default'), LynInt(Row.GetInt('p') + Row.GetInt('r'))]);
end;

function LynQueueShow: TLynVal;
const
  SHOWN = 'SELECT id, name, status, progress, message, payload, result, error, attempts, CAST(strftime(''%s'', created_at) AS INTEGER) AS created, CAST(strftime(''%s'', updated_at) AS INTEGER) AS updated FROM _lyn_jobs';
begin
  if not HasJobs then Exit(LynObj([LynStr('jobs'), LynArr, LynStr('failed'), LynArr, LynStr('progress'), LynArr, LynStr('initialized'), LynBool(False)]));
  Result := LynObj([LynStr('initialized'), LynBool(True),
    LynStr('jobs'), LynDbInstance.Query(SHOWN + ' WHERE status IN (''pending'', ''running'') ORDER BY id DESC LIMIT 50'),
    LynStr('failed'), LynDbInstance.Query(SHOWN + ' WHERE status = ''failed'' ORDER BY id DESC LIMIT 50'),
    LynStr('progress'), LynDbInstance.Query(SHOWN + ' WHERE status <> ''pending'' ORDER BY updated_at DESC, id DESC LIMIT 25')]);
end;

function LynQueueHasFailed(const Id: AnsiString): Boolean;
begin
  Result := HasJobs and not LynDbInstance.QueryOne('SELECT 1 AS x FROM _lyn_jobs WHERE status = ''failed'' AND CAST(id AS TEXT) = ?', [LynStr(Id)]).IsNull;
end;

const
  AGAIN = 'UPDATE _lyn_jobs SET status = ''pending'', error = '''', public_error = '''', attempts = 0, progress = 0, message = ''Retrying'', updated_at = datetime(''now'') WHERE status = ''failed''';

function LynQueueRetry(JobId: Int64): Int64;
begin
  // (only one that failed: another worker may be at any other)
  if HasJobs then LynDbInstance.Exec(AGAIN + ' AND id = ?', [LynInt(JobId)]);
  Result := JobId;
end;

function LynQueueRetryAll: Integer;
begin
  if not HasJobs then Exit(0);
  Result := LynDbInstance.Exec(AGAIN, []);
end;

function LynQueueForget(JobId: Int64): Boolean;
begin
  Result := HasJobs and (LynDbInstance.Exec('DELETE FROM _lyn_jobs WHERE id = ?', [LynInt(JobId)]) > 0);
end;

function LynQueueFlushFailed: Integer;
begin
  if not HasJobs then Exit(0);
  Result := LynDbInstance.Exec('DELETE FROM _lyn_jobs WHERE status = ''failed''', []);
end;

function FindJobHandler(const Name: AnsiString): TLynJobHandler;
var
  I: SizeInt;
begin
  Result := nil;
  EnterCriticalSection(GBatLock);
  try
    for I := 0 to High(GJobHandlers) do
      if GJobHandlers[I].Name = Name then Exit(GJobHandlers[I].Handler);
  finally
    LeaveCriticalSection(GBatLock);
  end;
end;

const
  JOB_MINUTES = '-15 minutes'; // a job that hasn't reported progress for so long: its worker is gone
  JOB_ATTEMPTS = 3;

function LynQueueWork(MaxJobs: Integer): Integer;
var
  Row, Payload, Res: TLynVal;
  N: Integer;
  JobId, Attempt: Int64;
  JobName: AnsiString;
  Handler: TLynJobHandler;
  Ok: Boolean;

  { Why: for Studio; the visitor's part is what the handler wrote for visitors, or that it failed.
    Attempt: of this worker. When another one took the job over meanwhile, this one has nothing to say any more }
  procedure Failed(const Why, Public_: AnsiString);
  begin
    if LynDbInstance.Exec('UPDATE _lyn_jobs SET status = ''failed'', error = ?, public_error = ?, message = ''Failed'', updated_at = datetime(''now'') WHERE id = ? AND status = ''running'' AND attempts = ?',
      [LynStr(Why), LynStr(Public_), LynInt(JobId), LynInt(Attempt)]) = 0 then Exit;
    LynLivePublish('job:' + IntToStr(JobId), LynObj([LynStr('id'), LynInt(JobId), LynStr('status'), LynStr('failed'), LynStr('error'), LynStr(Public_)]));
  end;

begin
  Result := 0;
  if not HasJobs then Exit;
  for N := 1 to MaxJobs do
  begin
    Row := LynDbInstance.QueryOne('SELECT * FROM _lyn_jobs WHERE status = ''pending'' OR (status = ''running'' AND updated_at < datetime(''now'', ?)) ORDER BY id ASC LIMIT 1', [LynStr(JOB_MINUTES)]);
    if Row.IsNull then Exit;
    JobId := Row.GetInt('id', 0);
    // Only one worker gets it
    if LynDbInstance.Exec('UPDATE _lyn_jobs SET status = ''running'', attempts = attempts + 1, updated_at = datetime(''now'') WHERE id = ? AND status = ? AND attempts = ?',
      [LynInt(JobId), Row['status'], Row['attempts']]) = 0 then Continue;
    Attempt := Row.GetInt('attempts') + 1;
    JobName := Row.GetStr('name', '');
    if Row.GetInt('attempts') >= JOB_ATTEMPTS then
    begin
      Failed('Its worker ended ' + Row.GetStr('attempts') + ' times without finishing it', JOB_FAILED);
      Continue;
    end;
    Payload := LynJsonDecode(Row.GetStr('payload', '{}'), Ok);
    if not Ok then Payload := LynObj;
    Handler := FindJobHandler(JobName);
    if not Assigned(Handler) then
    begin
      Failed('No handler registered for job: ' + JobName, JOB_FAILED);
      Continue;
    end;
    try
      Res := Handler(JobId, Payload);
      LynDbInstance.EndRequest;
      if LynDbInstance.Exec(
        'UPDATE _lyn_jobs SET status = ''completed'', progress = 100, message = ''Completed'', error = '''', public_error = '''', result = ?, updated_at = datetime(''now'') WHERE id = ? AND status = ''running'' AND attempts = ?',
        [LynStr(Res.ToJson), LynInt(JobId), LynInt(Attempt)]) > 0 then
        LynLivePublish('job:' + IntToStr(JobId), LynObj([LynStr('id'), LynInt(JobId), LynStr('status'), LynStr('completed'), LynStr('progress'), LynInt(100)]));
      Inc(Result);
    except
      on E: Exception do
      begin
        LynDbInstance.EndRequest;
        WriteLn(StdErr, 'Job ', JobId, ' (', LynLogText(JobName), ') failed: ', LynLogText(E.Message));
        if E is ELynRpcError then Failed(E.Message, E.Message) else Failed(E.ClassName + ': ' + E.Message, JOB_FAILED);
      end;
    end;
  end;
end;

{ 4. Cron Scheduler }

{ One field: *, 5, 1-5, */15, 10-30/5, 5/10 and lists of them. Bad: it isn't one }
function CronFieldMatch(const Field: AnsiString; Value, Lo, Hi: Integer; out Bad: Boolean): Boolean;
var
  Parts: TStringArray;
  I, Step, A, B, Sl, Dash: SizeInt;
  Base: AnsiString;

  function Num(const S: AnsiString): Integer;
  begin
    Result := -1;
    if (S <> '') and (Length(S) <= 2) and (S[1] in ['0'..'9']) and (S[Length(S)] in ['0'..'9']) then Result := StrToIntDef(S, -1);
    if (Result < Lo) or (Result > Hi) then Bad := True;
  end;

begin
  Result := False;
  Bad := False;
  Parts := SplitString(Field, ',');
  if Field = '' then Bad := True;
  for I := 0 to High(Parts) do
  begin
    Base := Parts[I];
    Step := 1;
    A := Lo;
    B := Hi;
    Sl := Pos('/', Base);
    if Sl > 0 then
    begin
      Step := StrToIntDef(Copy(Base, Sl + 1, Length(Base)), 0);
      if (Step < 1) or (Step > 59) then
      begin
        Bad := True;
        Exit(False);
      end;
      Base := Copy(Base, 1, Sl - 1);
    end;
    if Base <> '*' then
    begin
      Dash := Pos('-', Base);
      if Dash > 0 then
      begin
        A := Num(Copy(Base, 1, Dash - 1));
        B := Num(Copy(Base, Dash + 1, Length(Base)));
        if A > B then Bad := True;
      end
      else
      begin
        A := Num(Base);
        if Sl = 0 then B := A;
      end;
    end;
    if (Value >= A) and (Value <= B) and ((Value - A) mod Step = 0) then Result := True;
  end;
  if Bad then Result := False;
end;

function CronCheck(const Expr: AnsiString; Dt: TDateTime; out Bad: Boolean): Boolean;
var
  Fields: TStringArray;
  Words: TStringList;
  Y, M, D, H, Mn, S, Ms: Word;
  Dow: Integer;
  B: array[0..5] of Boolean;
  Day, Week: Boolean;
begin
  Bad := True;
  Result := False;
  Words := TStringList.Create;
  try
    Words.Delimiter := ' ';
    Words.DelimitedText := StringReplace(Trim(Expr), #9, ' ', [rfReplaceAll]);
    if Words.Count <> 5 then Exit;
    Fields := Words.ToStringArray;
  finally
    Words.Free;
  end;
  DecodeDateTime(Dt, Y, M, D, H, Mn, S, Ms);
  Dow := DayOfWeek(Dt) - 1; // 0=Sunday .. 6=Saturday
  Result := CronFieldMatch(Fields[0], Mn, 0, 59, B[0]);
  Result := CronFieldMatch(Fields[1], H, 0, 23, B[1]) and Result;
  Result := CronFieldMatch(Fields[3], M, 1, 12, B[3]) and Result;
  Day := CronFieldMatch(Fields[2], D, 1, 31, B[2]);
  Week := CronFieldMatch(Fields[4], Dow, 0, 7, B[4]);
  if Dow = 0 then Week := CronFieldMatch(Fields[4], 7, 0, 7, B[5]) or Week;
  // Like cron: with a day of the month and a day of the week, either is enough
  if (Fields[2][1] <> '*') and (Fields[4][1] <> '*') then Result := Result and (Day or Week)
  else Result := Result and Day and Week;
  Bad := B[0] or B[1] or B[2] or B[3] or B[4];
  if Bad then Result := False;
end;

function LynCronMatches(const Expr: AnsiString; Dt: TDateTime): Boolean;
var
  Bad: Boolean;
begin
  Result := CronCheck(Expr, Dt, Bad);
end;

function LynCronNext(const Expr: AnsiString; From: TDateTime): TDateTime;
var
  Fields: TStringArray;
  Words: TStringList;
  Day, At: TDateTime;
  I, M, First: Integer;
  DayOnly: AnsiString;
begin
  Result := 0;
  Words := TStringList.Create;
  try
    Words.Delimiter := ' ';
    Words.DelimitedText := StringReplace(Trim(Expr), #9, ' ', [rfReplaceAll]);
    if Words.Count <> 5 then Exit;
    Fields := Words.ToStringArray;
  finally
    Words.Free;
  end;
  DayOnly := '* * ' + Fields[2] + ' ' + Fields[3] + ' ' + Fields[4];
  Day := Trunc(From);
  First := HourOf(From) * 60 + MinuteOf(From) + 1;
  for I := 0 to 4 * 366 do
  begin
    // (a day that can't match isn't gone through minute by minute)
    if LynCronMatches(DayOnly, Day + I) then
      for M := First to 1439 do
      begin
        At := Day + I + EncodeTime(M div 60, M mod 60, 0, 0);
        if LynCronMatches(Expr, At) then Exit(At);
      end;
    First := 0;
  end;
end;

procedure LynScheduleAdd(const Name, Expr: AnsiString; Task: TLynCronTask);
var
  N: SizeInt;
  Bad: Boolean;
begin
  CronCheck(Expr, Now, Bad);
  EnterCriticalSection(GBatLock);
  try
    N := Length(GSchedules);
    SetLength(GSchedules, N + 1);
    GSchedules[N].Name := Name;
    GSchedules[N].Expr := Expr;
    GSchedules[N].Task := Task;
    if Bad then GSchedules[N].Problem := 'Not a cron expression: ' + Expr;
  finally
    LeaveCriticalSection(GBatLock);
  end;
  if Bad then WriteLn(StdErr, 'The task ', LynLogText(Name), ' won''t run by itself. Not a cron expression: ', LynLogText(Expr));
end;

{ The keys Studio keeps the runs under, in the order of the tasks }
function TaskKeys: TStringArray;
var
  I, J: SizeInt;
  N: Integer;
begin
  Result := nil;
  SetLength(Result, Length(GSchedules));
  for I := 0 to High(GSchedules) do
  begin
    N := 1;
    for J := 0 to I - 1 do if GSchedules[J].Name = GSchedules[I].Name then Inc(N);
    Result[I] := LynTaskKey(GSchedules[I].Name, N);
  end;
end;

procedure LynScheduleRunTask(Index: SizeInt; out Status, Error_: AnsiString; out DurationMs: Double);
var
  Mark: TLynRunMark;
  Keys: TStringArray;
  T0: Double;
begin
  Status := 'ran';
  Error_ := '';
  Keys := TaskKeys;
  LynRunStarted(Keys[Index], Mark);
  T0 := LynClockMs;
  try
    if Assigned(GSchedules[Index].Task) then GSchedules[Index].Task();
    // (a transaction that it left open doesn't count)
    LynDbInstance.EndRequest;
  except
    on E: Exception do
    begin
      LynDbInstance.EndRequest;
      Status := 'failed';
      Error_ := E.Message;
      if Error_ = '' then Error_ := 'The task failed';
      WriteLn(StdErr, 'The task ', LynLogText(GSchedules[Index].Name), ' failed: ', LynLogText(E.Message));
    end;
  end;
  DurationMs := Round((LynClockMs - T0) * 100) / 100;
  LynRunEnded(Mark, Error_, Status = 'failed', DurationMs, Keys);
end;

function LynScheduleRunBetween(From, Upto: TDateTime): Integer;
var
  I: SizeInt;
  M, Count: Integer;
  Start: TDateTime;
  Due: Boolean;
  Status, Error_: AnsiString;
  Ms: Double;
begin
  Result := 0;
  Start := RecodeSecond(RecodeMilliSecond(From, 0), 0);
  Count := Min(1440, Max(1, Round((RecodeSecond(RecodeMilliSecond(Upto, 0), 0) - Start) * 1440)));
  for I := 0 to High(GSchedules) do
  begin
    if GSchedules[I].Problem <> '' then
    begin
      WriteLn(StdErr, 'The task ', LynLogText(GSchedules[I].Name), ' wasn''t run. ', LynLogText(GSchedules[I].Problem));
      Continue;
    end;
    Due := False;
    for M := 1 to Count do Due := Due or LynCronMatches(GSchedules[I].Expr, IncMinute(Start, M));
    if not Due then Continue;
    LynScheduleRunTask(I, Status, Error_, Ms);
    if Status = 'ran' then Inc(Result);
  end;
end;

function LynScheduleRunDue(Dt: TDateTime): Integer;
begin
  Result := LynScheduleRunBetween(IncMinute(Dt, -1), Dt);
end;

function LynScheduleList: TLynVal;
var
  I: SizeInt;
  Keys: TStringArray;
  Problem: TLynVal;
begin
  Result := LynArr;
  Keys := TaskKeys;
  for I := 0 to High(GSchedules) do
  begin
    if GSchedules[I].Problem = '' then Problem := LynNull else Problem := LynStr(GSchedules[I].Problem);
    Result.Push(LynObj([LynStr('id'), LynStr(IntToStr(I) + ':' + GSchedules[I].Name), LynStr('name'), LynStr(GSchedules[I].Name), LynStr('expr'), LynStr(GSchedules[I].Expr),
      LynStr('problem'), Problem, LynStr('key'), LynStr(Keys[I])]));
  end;
end;

{ 5. Mail }

function MailAddress(const S, What: AnsiString): AnsiString;
var
  I: SizeInt;
begin
  Result := Trim(S);
  for I := 1 to Length(S) do
    if (S[I] < ' ') or (S[I] in ['<', '>', ',', ';', '"', #127]) then Result := '';
  if (Pos('@', Result) < 2) or (Pos('@', Result) = Length(Result)) or (Pos(' ', Result) > 0) or (Pos('@', Copy(Result, Pos('@', Result) + 1, Length(Result))) > 0) then
    raise Exception.Create('Invalid ' + What + ' email address');
end;

{ Lines of 76 characters }
function Base64Lines(const S: RawByteString): AnsiString;
var
  All: AnsiString;
  I: SizeInt;
begin
  All := LynBase64Encode(S);
  Result := '';
  I := 1;
  while I <= Length(All) do
  begin
    Result := Result + Copy(All, I, 76) + #13#10;
    Inc(I, 76);
  end;
end;

procedure LynMailSend(const ToAddr, Subject, Body: AnsiString; const FromAddr: AnsiString);
const
  DAYS: array[1..7] of AnsiString = ('Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat');
  MONTHS: array[1..12] of AnsiString = ('Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec');
var
  SafeTo, SafeFrom, Server, Head, Piece: AnsiString;
  I: SizeInt;
  U: TDateTime;
  Kept, Headers: TLynVal;
begin
  SafeTo := MailAddress(ToAddr, 'recipient');
  SafeFrom := MailAddress(FromAddr, 'sender');
  for I := 1 to Length(Subject) do
    if Subject[I] in [#0..#31, #127] then raise Exception.Create('The subject of a mail is one line');
  Server := LynEnv('LYN_SMTP_URL', '');
  Headers := LynArr;
  Kept := LynObj([LynStr('from'), LynStr(SafeFrom), LynStr('to'), LynArr([LynStr(SafeTo)]), LynStr('cc'), LynArr, LynStr('bcc'), LynArr, LynStr('subject'), LynStr(Trim(Subject)),
    LynStr('transport'), LynStr(IfThen(Server <> '', 'smtp', 'memory')), LynStr('status'), LynStr(IfThen(Server <> '', 'sent', 'logged')), LynStr('text'), LynStr(Body),
    LynStr('headers'), Headers, LynStr('attachments'), LynArr]);
  if Server <> '' then
  begin
    U := LocalTimeToUniversal(Now);
    Head := 'From: <' + SafeFrom + '>'#13#10'To: <' + SafeTo + '>'#13#10;
    if Subject <> '' then
    begin
      // Pieces of at most 75 characters, without cutting a character in two
      Head := Head + 'Subject:';
      I := 1;
      while I <= Length(Subject) do
      begin
        Piece := Copy(Subject, I, 42);
        while (I + Length(Piece) <= Length(Subject)) and (Ord(Subject[I + Length(Piece)]) and $C0 = $80) and (Length(Piece) > 1) do SetLength(Piece, Length(Piece) - 1);
        Head := Head + ' =?utf-8?B?' + LynBase64Encode(Piece) + '?='#13#10;
        Inc(I, Length(Piece));
      end;
    end;
    I := Length(Head);
    Head := Head + 'Date: ' + DAYS[DayOfWeek(U)] + ', ' + FormatDateTime('dd', U) + ' ' + MONTHS[MonthOf(U)] + ' ' + FormatDateTime('yyyy hh:nn:ss', U) + ' +0000'#13#10 +
      'Message-ID: <' + LynRandomHex(16) + '@' + Copy(SafeFrom, Pos('@', SafeFrom) + 1, Length(SafeFrom)) + '>'#13#10 +
      'MIME-Version: 1.0'#13#10'Content-Type: text/plain; charset=utf-8'#13#10'Content-Transfer-Encoding: base64'#13#10#13#10;
    for Piece in SplitString(Trim(Copy(Head, I + 1, Length(Head))), #10) do
      Headers.Push(LynObj([LynStr('name'), LynStr(Copy(Piece, 1, Pos(':', Piece) - 1)), LynStr('value'), LynStr(Trim(Copy(Piece, Pos(':', Piece) + 1, Length(Piece))))]));
    try
      LynSmtpSend(Server, LynEnv('LYN_SMTP_USER', ''), LynEnv('LYN_SMTP_PASSWORD', ''), SafeFrom, [SafeTo], Head + Base64Lines(Body));
    except
      on E: Exception do
      begin
        Kept['status'] := LynStr('failed');
        Kept['error'] := LynStr(IfThen(E.Message = '', 'The mail wasn''t sent', E.Message));
        LynKeepMail(Kept);
        raise;
      end;
    end;
  end
  else if LynConfigIsProd(GLynConfig) then
    WriteLn(StdErr, 'A mail was not sent: LYN_SMTP_URL is not set');
  LynKeepMail(Kept);
  EnterCriticalSection(GBatLock);
  try
    if GMailOutbox.Len >= 200 then GMailOutbox := slice(GMailOutbox, 100);
    GMailOutbox.Push(LynObj([
      LynStr('to'), LynStr(SafeTo),
      LynStr('from'), LynStr(SafeFrom),
      LynStr('subject'), LynStr(Trim(Subject)),
      LynStr('body'), LynStr(Body),
      LynStr('sent'), LynBool(Server <> ''),
      LynStr('sent_at'), LynStr(FormatDateTime('yyyy-mm-dd hh:nn:ss', Now))
    ]));
  finally
    LeaveCriticalSection(GBatLock);
  end;
end;

function LynMailSent: TLynVal;
begin
  EnterCriticalSection(GBatLock);
  try
    Result := GMailOutbox.Clone;
  finally
    LeaveCriticalSection(GBatLock);
  end;
end;

procedure LynMailClear;
begin
  EnterCriticalSection(GBatLock);
  try
    GMailOutbox := LynArr;
  finally
    LeaveCriticalSection(GBatLock);
  end;
end;

{ 6. Storage }

function StorageBaseDir: AnsiString;
begin
  if GLynConfig.RootDir <> '' then
    Result := LynJoinPath(GLynConfig.RootDir, GLynConfig.StorageDir)
  else
    Result := ExpandFileName('storage');
end;

procedure LynStoragePut(const RelPath: AnsiString; const Content: RawByteString);
var
  Full: AnsiString;
begin
  LynEnsureDir(StorageBaseDir);
  if not LynResolveSafePath(StorageBaseDir, RelPath, Full) or (Full = StorageBaseDir) then
    raise Exception.Create('Not a name to store a file under');
  LynEnsureDir(ExtractFileDir(Full));
  FpChmod(StorageBaseDir, &700);
  LynWriteSecretFile(Full, Content);
end;

function LynStorageGet(const RelPath: AnsiString; out Content: RawByteString): Boolean;
var
  Full: AnsiString;
  FS: TFileStream;
begin
  Result := False;
  Content := '';
  if (not LynResolveSafePath(StorageBaseDir, RelPath, Full)) or (not FileExists(Full)) then Exit;
  FS := TFileStream.Create(Full, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Content, FS.Size);
    if FS.Size > 0 then FS.ReadBuffer(Content[1], FS.Size);
    Result := True;
  finally
    FS.Free;
  end;
end;

function LynStorageExists(const RelPath: AnsiString): Boolean;
var
  Full: AnsiString;
begin
  Result := LynResolveSafePath(StorageBaseDir, RelPath, Full) and FileExists(Full);
end;

procedure LynStorageDelete(const RelPath: AnsiString);
var
  Full: AnsiString;
begin
  if LynResolveSafePath(StorageBaseDir, RelPath, Full) and FileExists(Full) then
    DeleteFile(Full);
end;

function LynStorageList(const SubDir: AnsiString): TStringArray;
var
  Dir: AnsiString;
  SR: TSearchRec;
  N: SizeInt;
begin
  Result := nil;
  if not LynResolveSafePath(StorageBaseDir, SubDir, Dir) then Exit;
  if FindFirst(LynJoinPath(Dir, '*'), faAnyFile, SR) = 0 then
  try
    repeat
      if (SR.Name = '.') or (SR.Name = '..') then Continue;
      if (SR.Attr and faDirectory) = 0 then
      begin
        N := Length(Result);
        SetLength(Result, N + 1);
        Result[N] := SR.Name;
      end;
    until FindNext(SR) <> 0;
  finally
    FindClose(SR);
  end;
end;

{ 7. Microservices Mesh }

procedure LynServiceRegister(const Name, BaseUrl, Secret: AnsiString);
begin
  EnterCriticalSection(GBatLock);
  try
    GServices[Name] := LynObj([
      LynStr('name'), LynStr(Name),
      LynStr('url'), LynStr(BaseUrl),
      LynStr('secret'), LynStr(Secret)
    ]);
  finally
    LeaveCriticalSection(GBatLock);
  end;
end;

function LynServiceSignToken(const ServiceName, Action, PayloadJson, Secret: AnsiString; Hop: Integer): AnsiString;
var
  Claims: TLynVal;
begin
  if Hop >= 8 then raise Exception.Create('SECURITY(H-15): Microservice mesh hop limit exceeded');
  Claims := LynObj([
    LynStr('svc'), LynStr(ServiceName),
    LynStr('act'), LynStr(Action),
    LynStr('ph'), LynStr(LynSha256Hex(PayloadJson)),
    LynStr('hop'), LynInt(Hop + 1),
    LynStr('nonce'), LynStr(LynRandomHex(16))
  ]);
  Result := LynJwtSign(Claims, Secret, 60, 'lyn-service');
end;

function LynServiceVerifyToken(const Token, Secret: AnsiString; out Claims: TLynVal): Boolean;
var
  Nonce: AnsiString;
  Hop, T: Int64;
  I: Integer;
begin
  Result := False;
  if not LynJwtVerify(Token, Secret, Claims, 'lyn-service') then Exit;
  Hop := Claims.GetInt('hop', 99);
  if (Hop < 1) or (Hop > 8) then Exit(False);
  Nonce := Claims.GetStr('nonce', '');
  if Nonce = '' then Exit(False);
  EnterCriticalSection(GBatLock);
  try
    if GSeenNonces.IndexOf(Nonce) >= 0 then Exit(False); // Replay protection
    // Kept for as long as the token counts. Too many at once: refuse, because forgetting one would let it in again
    T := UnixNow;
    if GSeenNonces.Count >= 1000 then
      for I := GSeenNonces.Count - 1 downto 0 do
        if PtrInt(GSeenNonces.Objects[I]) < T then GSeenNonces.Delete(I);
    if GSeenNonces.Count >= 100000 then Exit(False);
    GSeenNonces.AddObject(Nonce, TObject(PtrInt(T + 120)));
  finally
    LeaveCriticalSection(GBatLock);
  end;
  Result := True;
end;

function LynServiceVerify(const Token, Secret, ServiceName, Action, PayloadJson: AnsiString; out Claims: TLynVal): Boolean;
begin
  Result := LynServiceVerifyToken(Token, Secret, Claims) and (Claims.GetStr('svc') = ServiceName) and (Claims.GetStr('act') = Action) and
    LynConstTimeEq(Claims.GetStr('ph'), LynSha256Hex(PayloadJson));
end;

function LynServiceRegistry: TLynVal;
begin
  EnterCriticalSection(GBatLock);
  try
    Result := GServices.Clone;
  finally
    LeaveCriticalSection(GBatLock);
  end;
end;

initialization
  InitCriticalSection(GBatLock);
  GMailOutbox := LynArr;
  GServices := LynObj;
  GSeenNonces := TStringList.Create;
  GSeenNonces.CaseSensitive := True;
  GSeenNonces.Sorted := True;
  GCache := TFPHashObjectList.Create(True);

finalization
  GSeenNonces.Free;
  GCache.Free;
  DoneCriticalSection(GBatLock);

end.
