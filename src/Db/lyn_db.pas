unit lyn_db;

{$mode objfpc}{$H+}{$modeswitch advancedrecords}

interface

uses
  SysUtils, Classes, DateUtils, StrUtils, Math, ctypes, BaseUnix, sqlite3dyn, lyn_types, lyn_config;

type
  TLynAfterCommitProc = procedure;
  { A statement that ran: for Studio's profiler }
  TLynDbQueryHook = procedure(const Sql: AnsiString; const Params: array of TLynVal; DurationMs: Double; Rows: Int64);

  { What the database refused; the statement isn't in it }
  ELynDbError = class(Exception);

  TLynDb = class
  private
    FNoFile: Boolean;         // there is no database at all
    FHandle: psqlite3;
    FPath: AnsiString;
    FLock: TRTLCriticalSection;
    FTxDepth: Integer;
    FTxThread: TThreadID;
    FAfterCommit: array of TLynAfterCommitProc;
    procedure EnsureOpen;
    function Prepare(const Sql: AnsiString; const Params: array of TLynVal): psqlite3_stmt; overload;
  public
    constructor Create(const APath: AnsiString = '');
    destructor Destroy; override;
    procedure Open(const APath: AnsiString);
    { The same at the first statement: an app starts, and shows what needs no data, while its database can't be reached.
      '' for an app without a database }
    procedure Prepare(const APath: AnsiString); overload;
    procedure Close;
    { Whether there is a database; it is opened when it is needed }
    function IsOpen: Boolean;
    { Opens it if it isn't open. False: Why it can't be read }
    function Reachable(out Why: AnsiString): Boolean;
    function HasTable(const Name: AnsiString): Boolean;
    property Path: AnsiString read FPath;

    function Exec(const Sql: AnsiString): Int64; overload;
    function Exec(const Sql: AnsiString; const Params: array of TLynVal): Int64; overload;
    function Query(const Sql: AnsiString; const Params: array of TLynVal): TLynVal; overload;
    function Query(const Sql: AnsiString): TLynVal; overload;
    function QueryOne(const Sql: AnsiString; const Params: array of TLynVal): TLynVal; overload;
    function QueryOne(const Sql: AnsiString): TLynVal; overload;
    function Scalar(const Sql: AnsiString; const Params: array of TLynVal): TLynVal; overload;
    function Scalar(const Sql: AnsiString): TLynVal; overload;
    function InsertExec(const Sql: AnsiString; const Params: array of TLynVal): Int64;
    function LastInsertId: Int64;
    function Changes: Integer;

    { Until it is over, other threads wait: they share the connection }
    procedure BeginTx;
    procedure CommitTx;
    procedure RollbackTx;
    { Whether this thread has begun one }
    function InTx: Boolean;
    { After a request: a transaction that nobody ended doesn't count, and doesn't keep the others waiting }
    procedure EndRequest;
    procedure AfterCommit(Proc: TLynAfterCommitProc);

    { One statement that reads, on a connection that can't write. Params only for Studio's own statements }
    function StudioReadOnlyQuery(const Sql: AnsiString; MaxRows: Integer = 200): TLynVal; overload;
    function StudioReadOnlyQuery(const Sql: AnsiString; const Params: array of TLynVal; MaxRows: Integer): TLynVal; overload;
    function TableNames: TStringArray;
  end;

  TLynQuery = record
  private
    FDb: TLynDb;
    FTable: AnsiString;
    FSelectCols: AnsiString;
    FJoins: AnsiString;
    FWheres: TStringArray;
    FParams: TLynValArray;
    FOrderBy: AnsiString;
    FGroupBy: AnsiString;
    FLimit: Integer;
    FOffset: Integer;
    procedure AddParam(const V: TLynVal);
  public
    class function Make(ADb: TLynDb; const ATable: AnsiString): TLynQuery; static;
    function Select(const Cols: AnsiString): TLynQuery;
    function Where(const Col, Op: AnsiString; const Val: TLynVal): TLynQuery; overload;
    function Where(const Col: AnsiString; const Val: TLynVal): TLynQuery; overload;
    function OrWhere(const Col, Op: AnsiString; const Val: TLynVal): TLynQuery;
    function WhereNull(const Col: AnsiString): TLynQuery;
    function WhereNotNull(const Col: AnsiString): TLynQuery;
    function WhereIn(const Col: AnsiString; const Vals: TLynVal): TLynQuery;
    function Join(const OtherTable, LeftCol, RightCol: AnsiString; const Kind: AnsiString = 'INNER'): TLynQuery;
    function OrderBy(const Col: AnsiString; const Dir: AnsiString = 'ASC'): TLynQuery;
    function GroupBy(const Col: AnsiString): TLynQuery;
    function Limit(N: Integer): TLynQuery;
    function Offset(N: Integer): TLynQuery;

    function Get: TLynVal;
    function First: TLynVal;
    function Value(const Col: AnsiString): TLynVal;
    function Count: Int64;
    function Sum(const Col: AnsiString): Double;
    function Exists: Boolean;
    function Insert(const Data: TLynVal): Int64;
    function Update(const Data: TLynVal): Integer;
    function Delete: Integer;
    function Paginate(Page, PerPage: Integer): TLynVal;
  end;

  TLynMigration = record
    Version: AnsiString;
    UpSql: AnsiString;
    DownSql: AnsiString;
  end;
  TLynMigrationArray = array of TLynMigration;

var
  { Asked before a statement is measured; nil in production }
  LynDbOnQuery: TLynDbQueryHook = nil;
  { Statements since the program started, and how often a database was opened: for the tests of what a request costs }
  LynDbStatements: Int64 = 0;
  LynDbOpened: Int64 = 0;

{ Milliseconds with their fraction, from a clock that only goes forward }
function LynClockMs: Double;
function LynValidSqlIdent(const Ident: AnsiString): Boolean;
function LynValidSqlOp(const Op: AnsiString): Boolean;
function LynQuoteIdent(const Ident: AnsiString): AnsiString;

{ Whether a column of this name holds a password, a token or another secret }
function LynIsSecretColumn(const Name: AnsiString): Boolean;
{ Rows for the browser: a whole number past 2^53 becomes text, because JavaScript would round it }
function LynBrowserRows(const Rows: TLynVal): TLynVal;
{ What was typed for a column, as the value that is stored. Kind: string, int, float or bool. An empty one is left out of
  Row unless it is Required. Raises a 422 that names Title }
procedure LynFormColumn(const Row: TLynVal; const Column, Text, Kind, Title: AnsiString; Required: Boolean = False);
{ Adds Row; how many rows that made. What the database refuses about the values is a 422 with its reason }
function LynInsertRow(const Table: AnsiString; const Row: TLynVal): Int64;

{ Any name that a table or column can have, in quotes: also order-items, select, or one with a quote in it }
function LynQuoteName(const Name: AnsiString): AnsiString;

function LynDbInstance: TLynDb;
function LynDbOpen(const APath: AnsiString): TLynDb;
{ The app's database, opened by its first statement; '' for an app without one }
procedure LynDbPrepare(const APath: AnsiString);
function DbTable(const TableName: AnsiString): TLynQuery;
function DbQuery(const Sql: AnsiString; const Params: array of TLynVal): TLynVal; overload;
function DbQuery(const Sql: AnsiString): TLynVal; overload;
function DbOne(const Sql: AnsiString; const Params: array of TLynVal): TLynVal; overload;
function DbOne(const Sql: AnsiString): TLynVal; overload;
function DbScalar(const Sql: AnsiString; const Params: array of TLynVal): TLynVal; overload;
function DbScalar(const Sql: AnsiString): TLynVal; overload;
function DbExec(const Sql: AnsiString; const Params: array of TLynVal): Int64; overload;
function DbExec(const Sql: AnsiString): Int64; overload;
function DbInsert(const Sql: AnsiString; const Params: array of TLynVal): Int64;

function LynLoadDirMigrations(const Dir: AnsiString): TLynMigrationArray;
function LynMigrateUp(ADb: TLynDb; const Migs: array of TLynMigration): Integer; overload;
function LynMigrateUp: Integer; overload;
function LynMigrateDown(ADb: TLynDb; const Migs: array of TLynMigration; Steps: Integer = 1): Integer; overload;
function LynMigrateDown(Steps: Integer = 1): Integer; overload;
function LynMigrateStatus(ADb: TLynDb; const Migs: array of TLynMigration): TLynVal; overload;
function LynMigrateStatus: TLynVal; overload;
{ Does what is pending, as one batch; the names }
function LynMigrateRun(ADb: TLynDb; const Migs: array of TLynMigration): TStringArray;
{ Takes the last batch back, the newest first; the names }
function LynMigrateRollback(ADb: TLynDb; const Migs: array of TLynMigration): TStringArray;
{ The app's own }
function LynMigrations: TLynMigrationArray;
{ A path for a new migration in Dir: its name has the time in UTC, and is always later than the newest one there }
function LynMigrationPath(const Dir, Slug: AnsiString): AnsiString;
function LynFilterFillable(const Data: TLynVal; const Fillable: array of AnsiString): TLynVal;
function LynEagerLoad(ADb: TLynDb; const Parents: TLynVal; const ChildTable, ForeignKey, LocalKey, AttachAs: AnsiString): TLynVal;

implementation

const
  CLOCK_MONOTONIC_ = {$ifdef darwin}6{$else}1{$endif};

function clock_gettime(Clock: cint; T: ptimespec): cint; cdecl; external 'c' name 'clock_gettime';

var
  GDb: TLynDb = nil;
  GSqliteReady: Boolean = False;

procedure EnsureSqliteLoaded;
begin
  if not GSqliteReady then
  begin
    try
      InitializeSQLite;
    except
      // Without the development package there is only the file with the version in its name
      InitializeSQLite('libsqlite3.so.0');
    end;
    GSqliteReady := True;
  end;
end;

function LynValidSqlIdent(const Ident: AnsiString): Boolean;
var
  I: SizeInt;
  C: Char;
begin
  if (Ident = '') or (Length(Ident) > 128) then Exit(False);
  if not (Ident[1] in ['a'..'z', 'A'..'Z', '_']) then Exit(False);
  for I := 1 to Length(Ident) do
  begin
    C := Ident[I];
    if not (C in ['a'..'z', 'A'..'Z', '0'..'9', '_', '.']) then
      Exit(False);
  end;
  Result := (Pos('..', Ident) = 0) and (Ident[Length(Ident)] <> '.');
end;

function LynValidSqlOp(const Op: AnsiString): Boolean;
var
  U: AnsiString;
begin
  U := UpperCase(Trim(Op));
  Result := (Pos(#0, Op) = 0) and ( (U = '=') or (U = '!=') or (U = '<>') or (U = '<') or (U = '<=') or
            (U = '>') or (U = '>=') or (U = 'LIKE') or (U = 'NOT LIKE') or
            (U = 'GLOB') or (U = 'IS') or (U = 'IS NOT'));
end;

function LynQuoteIdent(const Ident: AnsiString): AnsiString;
var
  Parts: TStringArray;
  I: Integer;
begin
  if not LynValidSqlIdent(Ident) then
    raise ELynDbError.Create('Not the name of a table or column: ' + Ident);
  Parts := SplitString(Ident, '.');
  Result := '';
  for I := 0 to High(Parts) do
  begin
    if I > 0 then Result := Result + '.';
    Result := Result + '"' + Parts[I] + '"';
  end;
end;

{ TLynDb }

constructor TLynDb.Create(const APath: AnsiString);
begin
  inherited Create;
  InitCriticalSection(FLock);
  FHandle := nil;
  FTxDepth := 0;
  if APath <> '' then Open(APath);
end;

destructor TLynDb.Destroy;
begin
  Close;
  DoneCriticalSection(FLock);
  inherited Destroy;
end;

procedure TLynDb.Open(const APath: AnsiString);
var
  Dir: AnsiString;
  RC: Integer;
  Fd: cint;
  ErrMsg: AnsiString;
begin
  EnterCriticalSection(FLock);
  try
    if (FHandle <> nil) and (APath = FPath) and (APath <> ':memory:') then Exit;
    if FHandle <> nil then Close;
    EnsureSqliteLoaded;
    FPath := APath;
    if (APath <> ':memory:') and (Pos('file:', APath) <> 1) then
    begin
      Dir := ExtractFileDir(APath);
      if Dir <> '' then LynEnsureDir(Dir);
      // Accounts and sessions are in it: a new one is for this user only, and SQLite makes the files beside it alike
      if not FileExists(APath) then
      begin
        Fd := FpOpen(APath, O_WRONLY or O_CREAT or O_EXCL, &600);
        if Fd >= 0 then FpClose(Fd);
      end;
    end;
    Inc(LynDbOpened);
    RC := sqlite3_open(PAnsiChar(APath), @FHandle);
    if RC <> SQLITE_OK then
    begin
      if FHandle <> nil then
      begin
        ErrMsg := AnsiString(sqlite3_errmsg(FHandle));
        sqlite3_close(FHandle);
        FHandle := nil;
      end
      else
        ErrMsg := 'sqlite3_open failed';
      raise ELynDbError.Create('The database ' + APath + ' can''t be opened: ' + ErrMsg);
    end;
    sqlite3_busy_timeout(FHandle, 5000);
    if APath <> ':memory:' then
      sqlite3_exec(FHandle, 'PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA foreign_keys=ON;', nil, nil, nil)
    else
      sqlite3_exec(FHandle, 'PRAGMA foreign_keys=ON;', nil, nil, nil);
  finally
    LeaveCriticalSection(FLock);
  end;
end;

procedure TLynDb.Close;
begin
  EnterCriticalSection(FLock);
  try
    if FHandle <> nil then
    begin
      sqlite3_close(FHandle);
      FHandle := nil;
    end;
    FTxDepth := 0;
    SetLength(FAfterCommit, 0);
  finally
    LeaveCriticalSection(FLock);
  end;
end;

procedure TLynDb.Prepare(const APath: AnsiString);
begin
  EnterCriticalSection(FLock);
  try
    if FHandle <> nil then Close;
    FPath := APath;
    FNoFile := APath = '';
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TLynDb.IsOpen: Boolean;
begin
  Result := (FHandle <> nil) or (FPath <> '');
end;

procedure TLynDb.EnsureOpen;
begin
  if FHandle <> nil then Exit;
  if FPath = '' then raise ELynDbError.Create('Database is not connected');
  Open(FPath);
end;

function TLynDb.Reachable(out Why: AnsiString): Boolean;
begin
  Why := '';
  Result := False;
  if not IsOpen then
  begin
    Why := 'Database is not connected';
    Exit;
  end;
  try
    // (sqlite3_open says nothing about a file that is no database)
    Query('SELECT COUNT(*) FROM sqlite_master');
    Result := True;
  except
    on E: Exception do Why := E.Message;
  end;
end;

function TLynDb.HasTable(const Name: AnsiString): Boolean;
begin
  Result := IsOpen and not QueryOne('SELECT 1 AS x FROM sqlite_master WHERE type = ''table'' AND name = ?', [LynStr(Name)]).IsNull;
end;

procedure BindParams(Stmt: psqlite3_stmt; const Params: array of TLynVal);
type
  TSqliteDestr = procedure(p: Pointer); cdecl;
var
  I: SizeInt;
  Idx: Integer;
  V: TLynVal;
  S: AnsiString;
begin
  for I := 0 to High(Params) do
  begin
    Idx := I + 1;
    V := Params[I];
    case V.Kind of
      lvNull: sqlite3_bind_null(Stmt, Idx);
      lvBool: sqlite3_bind_int64(Stmt, Idx, Ord(V.BVal));
      lvInt: sqlite3_bind_int64(Stmt, Idx, V.IVal);
      lvFloat: sqlite3_bind_double(Stmt, Idx, V.FVal);
    else
      S := V.AsStr;
      sqlite3_bind_text(Stmt, Idx, PAnsiChar(S), Length(S), TSqliteDestr(Pointer(-1)));
    end;
  end;
end;

function LynClockMs: Double;
var
  T: timespec;
begin
  clock_gettime(CLOCK_MONOTONIC_, @T);
  Result := T.tv_sec * 1000.0 + T.tv_nsec / 1e6;
end;

procedure Ran(const Sql: AnsiString; const Params: array of TLynVal; T0: Double; Rows: Int64);
begin
  Inc(LynDbStatements);
  if Assigned(LynDbOnQuery) then LynDbOnQuery(Sql, Params, LynClockMs - T0, Rows);
end;

function TLynDb.Exec(const Sql: AnsiString): Int64;
var
  Err: PAnsiChar;
  RC: Integer;
  Msg: AnsiString;
  T0: Double;
begin
  Result := 0;
  EnterCriticalSection(FLock);
  try
    EnsureOpen;
    Err := nil;
    T0 := LynClockMs;
    RC := sqlite3_exec(FHandle, PAnsiChar(Sql), nil, nil, @Err);
    if RC <> SQLITE_OK then
    begin
      if Err <> nil then
      begin
        Msg := AnsiString(Err);
        sqlite3_free(Err);
      end
      else
        Msg := AnsiString(sqlite3_errmsg(FHandle));
      raise ELynDbError.Create(Msg);
    end;
    Result := sqlite3_changes(FHandle);
    Ran(Sql, [], T0, Result);
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TLynDb.Prepare(const Sql: AnsiString; const Params: array of TLynVal): psqlite3_stmt;
var
  Tail: PAnsiChar;
  Rest: AnsiString;
begin
  EnsureOpen;
  if Pos(#0, Sql) > 0 then raise ELynDbError.Create('A statement can''t contain a NUL character');
  Result := nil;
  Tail := nil;
  if sqlite3_prepare_v2(FHandle, PAnsiChar(Sql), Length(Sql), @Result, @Tail) <> SQLITE_OK then
    raise ELynDbError.Create(AnsiString(sqlite3_errmsg(FHandle)));
  Rest := '';
  if Tail <> nil then Rest := Trim(AnsiString(Tail));
  try
    if Result = nil then raise ELynDbError.Create('An empty statement');
    if (Rest <> '') and (Copy(Rest, 1, 2) <> '--') then raise ELynDbError.Create('One statement at a time');
    if sqlite3_bind_parameter_count(Result) <> Length(Params) then
      raise ELynDbError.Create('The statement has ' + IntToStr(sqlite3_bind_parameter_count(Result)) + ' places for values and was given ' + IntToStr(Length(Params)));
    BindParams(Result, Params);
  except
    sqlite3_finalize(Result);
    raise;
  end;
end;

function TLynDb.Exec(const Sql: AnsiString; const Params: array of TLynVal): Int64;
var
  Stmt: psqlite3_stmt;
  RC: Integer;
  T0: Double;
begin
  Result := 0;
  EnterCriticalSection(FLock);
  try
    T0 := LynClockMs;
    Stmt := Prepare(Sql, Params);
    try
      RC := sqlite3_step(Stmt);
      if (RC <> SQLITE_DONE) and (RC <> SQLITE_ROW) then
        raise ELynDbError.Create(AnsiString(sqlite3_errmsg(FHandle)));
    finally
      sqlite3_finalize(Stmt);
    end;
    Result := sqlite3_changes(FHandle);
    Ran(Sql, Params, T0, Result);
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TLynDb.InsertExec(const Sql: AnsiString; const Params: array of TLynVal): Int64;
begin
  EnterCriticalSection(FLock);
  try
    Exec(Sql, Params);
    Result := sqlite3_last_insert_rowid(FHandle);
  finally
    LeaveCriticalSection(FLock);
  end;
end;

{ Show: for a person, in Studio. What the browser would round is a text, and bytes that are no text say so }
function ReadColVal(Stmt: psqlite3_stmt; ColIdx: Integer; Show: Boolean = False): TLynVal;
var
  ColType, Bytes: Integer;
  P: PAnsiChar;
  S: AnsiString;
begin
  ColType := sqlite3_column_type(Stmt, ColIdx);
  case ColType of
    SQLITE_NULL: Result := LynNull;
    SQLITE_INTEGER: Result := LynInt(sqlite3_column_int64(Stmt, ColIdx));
    SQLITE_FLOAT: Result := LynFloat(sqlite3_column_double(Stmt, ColIdx));
    SQLITE_BLOB:
      begin
        Bytes := sqlite3_column_bytes(Stmt, ColIdx);
        if Show then Exit(LynStr('(binary, ' + IntToStr(Bytes) + ' bytes)'));
        SetLength(S, Bytes);
        if Bytes > 0 then Move(sqlite3_column_blob(Stmt, ColIdx)^, S[1], Bytes);
        Result := LynStr(S);
      end;
  else
    P := sqlite3_column_text(Stmt, ColIdx);
    Bytes := sqlite3_column_bytes(Stmt, ColIdx);
    if (P = nil) or (Bytes <= 0) then
      Result := LynStr('')
    else
    begin
      SetLength(S, Bytes);
      Move(P^, S[1], Bytes);
      Result := LynStr(S);
    end;
  end;
  if Show and (Result.Kind = lvInt) and ((Result.IVal > 9007199254740991) or (Result.IVal < -9007199254740991)) then Result := LynStr(IntToStr(Result.IVal));
end;

function TLynDb.Query(const Sql: AnsiString; const Params: array of TLynVal): TLynVal;
var
  Stmt: psqlite3_stmt;
  RC, ColCount, I: Integer;
  Row: TLynVal;
  ColName: AnsiString;
  T0: Double;
begin
  Result := LynArr;
  EnterCriticalSection(FLock);
  try
    T0 := LynClockMs;
    Stmt := Prepare(Sql, Params);
    try
      ColCount := sqlite3_column_count(Stmt);
      while True do
      begin
        RC := sqlite3_step(Stmt);
        if RC = SQLITE_ROW then
        begin
          Row := LynObj;
          for I := 0 to ColCount - 1 do
          begin
            ColName := AnsiString(sqlite3_column_name(Stmt, I));
            Row[ColName] := ReadColVal(Stmt, I);
          end;
          Result.Push(Row);
        end
        else if RC = SQLITE_DONE then
          Break
        else
          raise ELynDbError.Create(AnsiString(sqlite3_errmsg(FHandle)));
      end;
    finally
      sqlite3_finalize(Stmt);
    end;
    Ran(Sql, Params, T0, Result.Len);
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TLynDb.Query(const Sql: AnsiString): TLynVal;
begin
  Result := Query(Sql, []);
end;

function TLynDb.QueryOne(const Sql: AnsiString; const Params: array of TLynVal): TLynVal;
var
  Rows: TLynVal;
begin
  Rows := Query(Sql, Params);
  if Rows.Len > 0 then Result := Rows.At[0]
  else Result := LynNull;
end;

function TLynDb.QueryOne(const Sql: AnsiString): TLynVal;
begin
  Result := QueryOne(Sql, []);
end;

function TLynDb.Scalar(const Sql: AnsiString; const Params: array of TLynVal): TLynVal;
var
  Row: TLynVal;
begin
  Row := QueryOne(Sql, Params);
  if (Row.Kind = lvObj) and (Row.Len > 0) then
    Result := LynPairAt(Row, 0).Val
  else
    Result := LynNull;
end;

function TLynDb.Scalar(const Sql: AnsiString): TLynVal;
begin
  Result := Scalar(Sql, []);
end;

function TLynDb.LastInsertId: Int64;
begin
  EnterCriticalSection(FLock);
  try
    if FHandle <> nil then Result := sqlite3_last_insert_rowid(FHandle)
    else Result := 0;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TLynDb.Changes: Integer;
begin
  EnterCriticalSection(FLock);
  try
    if FHandle <> nil then Result := sqlite3_changes(FHandle)
    else Result := 0;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

procedure TLynDb.BeginTx;
begin
  // The lock stays with this thread until the end of the transaction
  EnterCriticalSection(FLock);
  try
    EnsureOpen;
    if FTxDepth = 0 then Exec('BEGIN IMMEDIATE')
    else Exec('SAVEPOINT sp_' + IntToStr(FTxDepth));
    FTxThread := GetCurrentThreadId;
    Inc(FTxDepth);
  except
    LeaveCriticalSection(FLock);
    raise;
  end;
end;

function TLynDb.InTx: Boolean;
begin
  EnterCriticalSection(FLock);
  try
    Result := (FTxDepth > 0) and (FTxThread = GetCurrentThreadId);
  finally
    LeaveCriticalSection(FLock);
  end;
end;

procedure TLynDb.CommitTx;
var
  Hooks: array of TLynAfterCommitProc;
  I: SizeInt;
begin
  if not InTx then raise ELynDbError.Create('No transaction to commit');
  Hooks := nil;
  // (when COMMIT itself fails, the transaction goes on, for RollbackTx)
  if FTxDepth = 1 then Exec('COMMIT')
  else Exec('RELEASE SAVEPOINT sp_' + IntToStr(FTxDepth - 1));
  Dec(FTxDepth);
  if FTxDepth = 0 then
  begin
    Hooks := Copy(FAfterCommit, 0, Length(FAfterCommit));
    SetLength(FAfterCommit, 0);
  end;
  LeaveCriticalSection(FLock);
  for I := 0 to High(Hooks) do
    if Assigned(Hooks[I]) then Hooks[I]();
end;

procedure TLynDb.RollbackTx;
begin
  if not InTx then Exit;
  try
    if FTxDepth > 1 then
      Exec('ROLLBACK TO SAVEPOINT sp_' + IntToStr(FTxDepth - 1) + '; RELEASE SAVEPOINT sp_' + IntToStr(FTxDepth - 1))
    else if sqlite3_get_autocommit(FHandle) = 0 then // (SQLite may have ended it by itself, e.g. with a full disk)
      Exec('ROLLBACK');
  finally
    Dec(FTxDepth);
    if FTxDepth = 0 then SetLength(FAfterCommit, 0);
    LeaveCriticalSection(FLock);
  end;
end;

procedure TLynDb.EndRequest;
begin
  while InTx do
    try
      RollbackTx;
    except
      on E: Exception do WriteLn(StdErr, 'A transaction that was left open can''t be rolled back: ', E.Message);
    end;
end;

procedure TLynDb.AfterCommit(Proc: TLynAfterCommitProc);
var
  N: SizeInt;
begin
  if not Assigned(Proc) then Exit;
  if not InTx then
  begin
    Proc();
    Exit;
  end;
  EnterCriticalSection(FLock);
  try
    N := Length(FAfterCommit);
    SetLength(FAfterCommit, N + 1);
    FAfterCommit[N] := Proc;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

const
  READ_STEPS = 20000;    // so many times 1000 instructions; WITH RECURSIVE could go on for ever

function StudioMay(Data: Pointer; Action: cint; A, B, C, D: PAnsiChar): cint; cdecl;
var
  Name: AnsiString;
begin
  Result := SQLITE_DENY;
  case Action of
    SQLITE_SELECT, 33 {RECURSIVE}: Result := SQLITE_OK;
    SQLITE_READ: if LowerCase(AnsiString(A)) <> '_lyn_sessions' then Result := SQLITE_OK;
    SQLITE_FUNCTION:
      begin
        Name := LowerCase(AnsiString(B));
        if (Name <> 'load_extension') and (Name <> 'readfile') and (Name <> 'writefile') and (Name <> 'edit') and (Name <> 'fts3_tokenizer') then
          Result := SQLITE_OK;
      end;
    SQLITE_PRAGMA:
      begin
        Name := LowerCase(AnsiString(A));
        if (Name = 'table_info') or (Name = 'table_xinfo') or (Name = 'index_list') or (Name = 'index_info') or (Name = 'foreign_key_list') then
          Result := SQLITE_OK;
      end;
  end;
end;

function StudioStep(Data: Pointer): cint; cdecl;
begin
  Inc(PInteger(Data)^);
  Result := Ord(PInteger(Data)^ > READ_STEPS);
end;

function TLynDb.StudioReadOnlyQuery(const Sql: AnsiString; MaxRows: Integer): TLynVal;
begin
  Result := StudioReadOnlyQuery(Sql, [], MaxRows);
end;

function TLynDb.StudioReadOnlyQuery(const Sql: AnsiString; const Params: array of TLynVal; MaxRows: Integer): TLynVal;
var
  Stmt: psqlite3_stmt;
  Main: psqlite3;
  RC, ColCount, I, Steps: Integer;
  Cols, Rows, Row: TLynVal;
  Found: Int64;
  More, OwnConnection: Boolean;
begin
  if Trim(Sql) = '' then raise ELynDbError.Create('Empty SQL query');
  Cols := LynArr;
  Rows := LynArr;
  More := False;
  Found := 0;
  Steps := 0;
  EnterCriticalSection(FLock);
  try
    EnsureOpen;
    Main := FHandle;
    // A connection that can't write: what the statement says doesn't matter
    OwnConnection := FPath <> ':memory:';
    if OwnConnection then
    begin
      if sqlite3_open_v2(PAnsiChar(FPath), @FHandle, SQLITE_OPEN_READONLY, nil) <> SQLITE_OK then
      begin
        sqlite3_close(FHandle);
        FHandle := Main;
        raise ELynDbError.Create('The database can''t be opened for reading');
      end;
      sqlite3_busy_timeout(FHandle, 5000);
    end;
    try
      sqlite3_exec(FHandle, 'PRAGMA query_only = ON;', nil, nil, nil);
      sqlite3_set_authorizer(FHandle, @StudioMay, nil);
      sqlite3_progress_handler(FHandle, 1000, @StudioStep, @Steps);
      Stmt := Prepare(Sql, Params);
      try
        ColCount := sqlite3_column_count(Stmt);
        if ColCount = 0 then raise ELynDbError.Create('Only a query that reads');
        for I := 0 to ColCount - 1 do
          Cols.Push(LynStr(AnsiString(sqlite3_column_name(Stmt, I))));
        while True do
        begin
          RC := sqlite3_step(Stmt);
          if RC = SQLITE_DONE then Break;
          if RC <> SQLITE_ROW then
          begin
            // (the rows are there; only how many more there are takes too long to find out)
            if (Steps > READ_STEPS) and More then Break;
            if Steps > READ_STEPS then raise ELynDbError.Create('The query took too long');
            raise ELynDbError.Create(AnsiString(sqlite3_errmsg(FHandle)));
          end;
          Inc(Found);
          if Rows.Len >= MaxRows then
          begin
            More := True;
            Continue;
          end;
          Row := LynObj;
          for I := 0 to ColCount - 1 do
            Row[AnsiString(sqlite3_column_name(Stmt, I))] := ReadColVal(Stmt, I, True);
          Rows.Push(Row);
        end;
      finally
        sqlite3_finalize(Stmt);
      end;
    finally
      sqlite3_progress_handler(FHandle, 0, nil, nil);
      sqlite3_set_authorizer(FHandle, nil, nil);
      if OwnConnection then sqlite3_close(FHandle)
      else sqlite3_exec(FHandle, 'PRAGMA query_only = OFF;', nil, nil, nil);
      FHandle := Main;
    end;
  finally
    LeaveCriticalSection(FLock);
  end;
  Result := LynObj([LynStr('columns'), Cols, LynStr('rows'), Rows, LynStr('count'), LynInt(Found), LynStr('more'), LynBool(More)]);
end;

function TLynDb.TableNames: TStringArray;
var
  Rows: TLynVal;
  I: SizeInt;
begin
  Result := nil;
  Rows := Query('SELECT name FROM sqlite_master WHERE type = ''table'' AND name NOT LIKE ''sqlite_%'' ORDER BY name ASC');
  SetLength(Result, Rows.Len);
  for I := 0 to Rows.Len - 1 do
    Result[I] := Rows.At[I].GetStr('name');
end;

{ TLynQuery }

class function TLynQuery.Make(ADb: TLynDb; const ATable: AnsiString): TLynQuery;
begin
  Result := Default(TLynQuery);
  Result.FDb := ADb;
  Result.FTable := ATable;
  Result.FSelectCols := '*';
  Result.FLimit := -1;
  Result.FOffset := -1;
end;

procedure TLynQuery.AddParam(const V: TLynVal);
var
  N: SizeInt;
begin
  N := Length(FParams);
  SetLength(FParams, N + 1);
  FParams[N] := V;
end;

{ '*', 'users.*', 'name', 'users.name AS owner', 'COUNT(*) AS n', 'SUM(total) AS total'; anything else is for DbQuery }
function SafeColumns(const Cols: AnsiString): AnsiString;
var
  Parts: TStringArray;
  I, P: SizeInt;
  Item, Alias, Fn, Arg: AnsiString;
begin
  Result := '';
  Parts := SplitString(Cols, ',');
  for I := 0 to High(Parts) do
  begin
    Item := Trim(Parts[I]);
    Alias := '';
    P := Pos(' AS ', UpperCase(Item));
    if P > 0 then
    begin
      Alias := ' AS ' + LynQuoteIdent(Trim(Copy(Item, P + 4, Length(Item))));
      Item := Trim(Copy(Item, 1, P - 1));
    end;
    Fn := '';
    P := Pos('(', Item);
    if (P > 1) and (Item[Length(Item)] = ')') then
    begin
      Fn := UpperCase(Trim(Copy(Item, 1, P - 1)));
      if (Fn <> 'COUNT') and (Fn <> 'SUM') and (Fn <> 'MIN') and (Fn <> 'MAX') and (Fn <> 'AVG') and (Fn <> 'LOWER') and (Fn <> 'UPPER') and (Fn <> 'LENGTH') then
        raise ELynDbError.Create('Select() doesn''t know ' + Fn + '(): write the statement yourself, with DbQuery');
      Item := Trim(Copy(Item, P + 1, Length(Item) - P - 1));
    end;
    if (Length(Item) >= 2) and (Item[1] = '"') and (Item[Length(Item)] = '"') then Item := StringReplace(Item, '"', '', [rfReplaceAll]);
    if Item = '*' then Arg := '*'
    else if (Length(Item) > 2) and (Copy(Item, Length(Item) - 1, 2) = '.*') then Arg := LynQuoteIdent(Copy(Item, 1, Length(Item) - 2)) + '.*'
    else Arg := LynQuoteIdent(Item);
    if Fn <> '' then Arg := Fn + '(' + Arg + ')';
    if Result <> '' then Result := Result + ', ';
    Result := Result + Arg + Alias;
  end;
end;

function TLynQuery.Select(const Cols: AnsiString): TLynQuery;
begin
  Result := Self;
  Result.FSelectCols := SafeColumns(Cols);
end;

function TLynQuery.Where(const Col, Op: AnsiString; const Val: TLynVal): TLynQuery;
var
  N: SizeInt;
  Prefix: AnsiString;
begin
  if not LynValidSqlOp(Op) then
    raise ELynDbError.Create('Not an operator that a query can use: ' + Op);
  Result := Self;
  N := Length(Result.FWheres);
  if N = 0 then Prefix := '' else Prefix := 'AND ';
  SetLength(Result.FWheres, N + 1);
  if Val.IsNull and ((Trim(Op) = '=') or (UpperCase(Trim(Op)) = 'IS')) then
    Result.FWheres[N] := Prefix + LynQuoteIdent(Col) + ' IS NULL'
  else if Val.IsNull and ((Trim(Op) = '!=') or (Trim(Op) = '<>') or (UpperCase(Trim(Op)) = 'IS NOT')) then
    Result.FWheres[N] := Prefix + LynQuoteIdent(Col) + ' IS NOT NULL'
  else
  begin
    Result.FWheres[N] := Prefix + LynQuoteIdent(Col) + ' ' + UpperCase(Trim(Op)) + ' ?';
    Result.AddParam(Val);
  end;
end;

function TLynQuery.Where(const Col: AnsiString; const Val: TLynVal): TLynQuery;
begin
  Result := Where(Col, '=', Val);
end;

function TLynQuery.OrWhere(const Col, Op: AnsiString; const Val: TLynVal): TLynQuery;
var
  N: SizeInt;
  Prefix: AnsiString;
begin
  if not LynValidSqlOp(Op) then
    raise ELynDbError.Create('Not an operator that a query can use: ' + Op);
  Result := Self;
  N := Length(Result.FWheres);
  if N = 0 then Prefix := '' else Prefix := 'OR ';
  SetLength(Result.FWheres, N + 1);
  if Val.IsNull and ((Trim(Op) = '=') or (UpperCase(Trim(Op)) = 'IS')) then
  begin
    Result.FWheres[N] := Prefix + LynQuoteIdent(Col) + ' IS NULL';
    Exit;
  end;
  if Val.IsNull and ((Trim(Op) = '!=') or (Trim(Op) = '<>') or (UpperCase(Trim(Op)) = 'IS NOT')) then
  begin
    Result.FWheres[N] := Prefix + LynQuoteIdent(Col) + ' IS NOT NULL';
    Exit;
  end;
  Result.FWheres[N] := Prefix + LynQuoteIdent(Col) + ' ' + UpperCase(Trim(Op)) + ' ?';
  Result.AddParam(Val);
end;

function TLynQuery.WhereNull(const Col: AnsiString): TLynQuery;
var
  N: SizeInt;
  Prefix: AnsiString;
begin
  Result := Self;
  N := Length(Result.FWheres);
  if N = 0 then Prefix := '' else Prefix := 'AND ';
  SetLength(Result.FWheres, N + 1);
  Result.FWheres[N] := Prefix + LynQuoteIdent(Col) + ' IS NULL';
end;

function TLynQuery.WhereNotNull(const Col: AnsiString): TLynQuery;
var
  N: SizeInt;
  Prefix: AnsiString;
begin
  Result := Self;
  N := Length(Result.FWheres);
  if N = 0 then Prefix := '' else Prefix := 'AND ';
  SetLength(Result.FWheres, N + 1);
  Result.FWheres[N] := Prefix + LynQuoteIdent(Col) + ' IS NOT NULL';
end;

function TLynQuery.WhereIn(const Col: AnsiString; const Vals: TLynVal): TLynQuery;
var
  N, I: SizeInt;
  Prefix, Ph: AnsiString;
begin
  Result := Self;
  N := Length(Result.FWheres);
  if N = 0 then Prefix := '' else Prefix := 'AND ';
  SetLength(Result.FWheres, N + 1);
  if (Vals.Kind <> lvArr) or (Vals.Len = 0) then
  begin
    Result.FWheres[N] := Prefix + '1 = 0';
    Exit;
  end;
  Ph := '';
  for I := 0 to Vals.Len - 1 do
  begin
    if I > 0 then Ph := Ph + ',';
    Ph := Ph + '?';
    Result.AddParam(Vals.At[I]);
  end;
  Result.FWheres[N] := Prefix + LynQuoteIdent(Col) + ' IN (' + Ph + ')';
end;

function TLynQuery.Join(const OtherTable, LeftCol, RightCol: AnsiString; const Kind: AnsiString): TLynQuery;
var
  K: AnsiString;
begin
  K := UpperCase(Trim(Kind));
  if (K <> 'INNER') and (K <> 'LEFT') and (K <> 'CROSS') then K := 'INNER';
  Result := Self;
  Result.FJoins := Result.FJoins + ' ' + K + ' JOIN ' + LynQuoteIdent(OtherTable) +
                   ' ON ' + LynQuoteIdent(LeftCol) + ' = ' + LynQuoteIdent(RightCol);
end;

function TLynQuery.OrderBy(const Col: AnsiString; const Dir: AnsiString): TLynQuery;
var
  D: AnsiString;
begin
  if UpperCase(Trim(Dir)) = 'DESC' then D := 'DESC' else D := 'ASC';
  Result := Self;
  if Result.FOrderBy <> '' then Result.FOrderBy := Result.FOrderBy + ', ';
  Result.FOrderBy := Result.FOrderBy + LynQuoteIdent(Col) + ' ' + D;
end;

function TLynQuery.GroupBy(const Col: AnsiString): TLynQuery;
begin
  Result := Self;
  if Result.FGroupBy <> '' then Result.FGroupBy := Result.FGroupBy + ', ';
  Result.FGroupBy := Result.FGroupBy + LynQuoteIdent(Col);
end;

function TLynQuery.Limit(N: Integer): TLynQuery;
begin
  Result := Self;
  Result.FLimit := N;
end;

function TLynQuery.Offset(N: Integer): TLynQuery;
begin
  Result := Self;
  Result.FOffset := N;
end;

function BuildWhereClause(const Wheres: TStringArray): AnsiString;
var
  I: SizeInt;
begin
  if Length(Wheres) = 0 then Exit('');
  Result := ' WHERE ';
  for I := 0 to High(Wheres) do
  begin
    if I > 0 then Result := Result + ' ';
    Result := Result + Wheres[I];
  end;
end;

function TLynQuery.Get: TLynVal;
var
  Sql: AnsiString;
begin
  Sql := 'SELECT ' + FSelectCols + ' FROM ' + LynQuoteIdent(FTable) + FJoins + BuildWhereClause(FWheres);
  if FGroupBy <> '' then Sql := Sql + ' GROUP BY ' + FGroupBy;
  if FOrderBy <> '' then Sql := Sql + ' ORDER BY ' + FOrderBy;
  if FLimit >= 0 then Sql := Sql + ' LIMIT ' + IntToStr(FLimit);
  if (FLimit < 0) and (FOffset >= 0) then Sql := Sql + ' LIMIT -1';
  if FOffset >= 0 then Sql := Sql + ' OFFSET ' + IntToStr(FOffset);
  Result := FDb.Query(Sql, FParams);
end;

function TLynQuery.First: TLynVal;
var
  Rows: TLynVal;
begin
  Rows := Limit(1).Get;
  if Rows.Len > 0 then Result := Rows.At[0]
  else Result := LynNull;
end;

function TLynQuery.Value(const Col: AnsiString): TLynVal;
var
  Row: TLynVal;
begin
  Row := Select(LynQuoteIdent(Col)).First;
  // (a column of another table, posts.title, is there under its own name)
  if (Row.Kind = lvObj) and (Row.Len > 0) then Result := LynPairAt(Row, 0).Val
  else Result := LynNull;
end;

function TLynQuery.Count: Int64;
var
  Sql: AnsiString;
begin
  Sql := 'SELECT COUNT(*) AS c FROM ' + LynQuoteIdent(FTable) + FJoins + BuildWhereClause(FWheres);
  Result := FDb.Scalar(Sql, FParams).AsInt(0);
end;

function TLynQuery.Sum(const Col: AnsiString): Double;
var
  Sql: AnsiString;
begin
  Sql := 'SELECT COALESCE(SUM(' + LynQuoteIdent(Col) + '), 0) AS s FROM ' + LynQuoteIdent(FTable) + FJoins + BuildWhereClause(FWheres);
  Result := FDb.Scalar(Sql, FParams).AsFloat(0.0);
end;

function TLynQuery.Exists: Boolean;
begin
  Result := Count > 0;
end;

function TLynQuery.Insert(const Data: TLynVal): Int64;
var
  Cols, Ph: AnsiString;
  Vals: TLynValArray;
  I: SizeInt;
  P: TLynPair;
begin
  if (Data.Kind <> lvObj) or (Data.Len = 0) then
    raise Exception.Create('Insert requires a non-empty object');
  SetLength(Vals, Data.Len);
  Cols := '';
  Ph := '';
  for I := 0 to Data.Len - 1 do
  begin
    P := LynPairAt(Data, I);
    if I > 0 then begin Cols := Cols + ', '; Ph := Ph + ', '; end;
    Cols := Cols + LynQuoteIdent(P.Key);
    Ph := Ph + '?';
    Vals[I] := P.Val;
  end;
  Result := FDb.InsertExec('INSERT INTO ' + LynQuoteIdent(FTable) + ' (' + Cols + ') VALUES (' + Ph + ')', Vals);
end;

{ SQLite changes and deletes by conditions alone: with a limit that nobody looks at, all rows would go }
procedure ByConditions(const Q: TLynQuery; const What: AnsiString);
begin
  if (Q.FLimit >= 0) or (Q.FOffset >= 0) or (Q.FJoins <> '') or (Q.FGroupBy <> '') then
    raise ELynDbError.Create(What + '() takes only conditions, no Limit, Offset, Join or GroupBy: get the ids first, then use WhereIn');
end;

function TLynQuery.Update(const Data: TLynVal): Integer;
var
  Sets, Sql: AnsiString;
  AllParams: TLynValArray;
  I: SizeInt;
  P: TLynPair;
begin
  ByConditions(Self, 'Update');
  if (Data.Kind <> lvObj) or (Data.Len = 0) then Exit(0);
  SetLength(AllParams, Data.Len + Length(FParams));
  Sets := '';
  for I := 0 to Data.Len - 1 do
  begin
    P := LynPairAt(Data, I);
    if I > 0 then Sets := Sets + ', ';
    Sets := Sets + LynQuoteIdent(P.Key) + ' = ?';
    AllParams[I] := P.Val;
  end;
  for I := 0 to High(FParams) do
    AllParams[Data.Len + I] := FParams[I];
  Sql := 'UPDATE ' + LynQuoteIdent(FTable) + ' SET ' + Sets + BuildWhereClause(FWheres);
  FDb.Exec(Sql, AllParams);
  Result := FDb.Changes;
end;

function TLynQuery.Delete: Integer;
var
  Sql: AnsiString;
begin
  ByConditions(Self, 'Delete');
  Sql := 'DELETE FROM ' + LynQuoteIdent(FTable) + BuildWhereClause(FWheres);
  FDb.Exec(Sql, FParams);
  Result := FDb.Changes;
end;

function TLynQuery.Paginate(Page, PerPage: Integer): TLynVal;
var
  Total, LastPage: Int64;
  Items: TLynVal;
begin
  if Page < 1 then Page := 1;
  if PerPage < 1 then PerPage := 20;
  if PerPage > 1000 then PerPage := 1000;
  Total := Count;
  LastPage := (Total + PerPage - 1) div PerPage;
  if LastPage < 1 then LastPage := 1;
  Items := Limit(PerPage).Offset(Min(Int64(Page - 1) * PerPage, High(Integer))).Get;
  Result := LynObj([
    LynStr('data'), Items,
    LynStr('total'), LynInt(Total),
    LynStr('page'), LynInt(Page),
    LynStr('per_page'), LynInt(PerPage),
    LynStr('last_page'), LynInt(LastPage)
  ]);
end;

{ Singleton helpers }

function LynDbInstance: TLynDb;
begin
  if GDb = nil then
    GDb := TLynDb.Create(':memory:');
  Result := GDb;
end;

procedure LynDbPrepare(const APath: AnsiString);
begin
  if GDb = nil then GDb := TLynDb.Create('');
  GDb.Prepare(APath);
end;

function LynDbOpen(const APath: AnsiString): TLynDb;
begin
  if GDb = nil then GDb := TLynDb.Create(APath)
  else GDb.Open(APath);
  Result := GDb;
end;

function DbTable(const TableName: AnsiString): TLynQuery;
begin
  Result := TLynQuery.Make(LynDbInstance, TableName);
end;

function DbQuery(const Sql: AnsiString; const Params: array of TLynVal): TLynVal;
begin
  Result := LynDbInstance.Query(Sql, Params);
end;

function DbQuery(const Sql: AnsiString): TLynVal;
begin
  Result := LynDbInstance.Query(Sql);
end;

function DbOne(const Sql: AnsiString; const Params: array of TLynVal): TLynVal;
begin
  Result := LynDbInstance.QueryOne(Sql, Params);
end;

function DbOne(const Sql: AnsiString): TLynVal;
begin
  Result := LynDbInstance.QueryOne(Sql);
end;

function DbScalar(const Sql: AnsiString; const Params: array of TLynVal): TLynVal;
begin
  Result := LynDbInstance.Scalar(Sql, Params);
end;

function DbScalar(const Sql: AnsiString): TLynVal;
begin
  Result := LynDbInstance.Scalar(Sql);
end;

function DbExec(const Sql: AnsiString; const Params: array of TLynVal): Int64;
begin
  Result := LynDbInstance.Exec(Sql, Params);
end;

function DbExec(const Sql: AnsiString): Int64;
begin
  Result := LynDbInstance.Exec(Sql);
end;

function DbInsert(const Sql: AnsiString; const Params: array of TLynVal): Int64;
begin
  Result := LynDbInstance.InsertExec(Sql, Params);
end;

{ Migrations & Models }

function LynLoadDirMigrations(const Dir: AnsiString): TLynMigrationArray;
var
  SR: TSearchRec;
  Files: TStringList;
  I, N, PDown: SizeInt;
  Content, UpS, DownS: AnsiString;
begin
  Result := nil;
  if (Dir = '') or (not DirectoryExists(Dir)) then Exit;
  Files := TStringList.Create;
  try
    Files.Sorted := True;
    if FindFirst(LynJoinPath(Dir, '*.sql'), faAnyFile, SR) = 0 then
    begin
      repeat
        if (SR.Attr and faDirectory) = 0 then
          Files.Add(SR.Name);
      until FindNext(SR) <> 0;
      FindClose(SR);
    end;
    for I := 0 to Files.Count - 1 do
    begin
      Content := LynReadFileText(LynJoinPath(Dir, Files[I]));
      PDown := Pos(#10'-- @down', #10 + LowerCase(Content));
      if PDown = 0 then PDown := Pos(#10'-- down', #10 + LowerCase(Content));
      if PDown > 0 then
      begin
        UpS := Trim(Copy(Content, 1, PDown - 1));
        DownS := Trim(Copy(Content, PDown, Length(Content))); // (with the line itself, a comment)
      end
      else
      begin
        UpS := Trim(Content);
        DownS := '';
      end;
      N := Length(Result);
      SetLength(Result, N + 1);
      Result[N].Version := Files[I];
      Result[N].UpSql := UpS;
      Result[N].DownSql := DownS;
    end;
  finally
    Files.Free;
  end;
end;

procedure EnsureMigrationsTable(ADb: TLynDb);
begin
  ADb.Exec('CREATE TABLE IF NOT EXISTS _lyn_migrations (version TEXT PRIMARY KEY, applied_at TEXT NOT NULL, batch INTEGER NOT NULL DEFAULT 1)');
  // (of before there were batches)
  if ADb.Scalar('SELECT COUNT(*) FROM pragma_table_info(''_lyn_migrations'') WHERE name = ''batch''').AsInt = 0 then
    ADb.Exec('ALTER TABLE _lyn_migrations ADD COLUMN batch INTEGER NOT NULL DEFAULT 1');
end;

{ 2026_12_24_093000 as a time; 0 for another name }
function TimeOfName(const Name: AnsiString): TDateTime;
var
  I: Integer;
  D, T: TDateTime;
begin
  Result := 0;
  if Length(Name) < 17 then Exit;
  for I := 1 to 17 do
    if (I in [5, 8, 11]) <> (Name[I] = '_') then Exit
    else if not (I in [5, 8, 11]) and not (Name[I] in ['0'..'9']) then Exit;
  if TryEncodeDate(StrToInt(Copy(Name, 1, 4)), StrToInt(Copy(Name, 6, 2)), StrToInt(Copy(Name, 9, 2)), D) and
     TryEncodeTime(StrToInt(Copy(Name, 12, 2)), StrToInt(Copy(Name, 14, 2)), StrToInt(Copy(Name, 16, 2)), 0, T) then Result := D + T;
end;

function LynMigrationPath(const Dir, Slug: AnsiString): AnsiString;
var
  SR: TSearchRec;
  When_, Newest: TDateTime;
begin
  When_ := LocalTimeToUniversal(Now);
  Newest := 0;
  if FindFirst(LynJoinPath(Dir, '*.sql'), faAnyFile, SR) = 0 then
  try
    repeat
      if TimeOfName(SR.Name) > Newest then Newest := TimeOfName(SR.Name);
    until FindNext(SR) <> 0;
  finally
    FindClose(SR);
  end;
  if FormatDateTime('yyyymmddhhnnss', When_) <= FormatDateTime('yyyymmddhhnnss', Newest) then When_ := IncSecond(Newest);
  Result := LynJoinPath(Dir, FormatDateTime('yyyy"_"mm"_"dd"_"hhnnss', When_) + '_' + Slug + '.sql');
end;

function LynMigrations: TLynMigrationArray;
begin
  if GLynConfig.MigrationsDir = '' then Result := LynLoadDirMigrations('')
  else Result := LynLoadDirMigrations(LynJoinPath(GLynConfig.RootDir, GLynConfig.MigrationsDir));
end;

function LynMigrateUp: Integer;
begin
  if not LynDbInstance.IsOpen then Exit(0);
  Result := LynMigrateUp(LynDbInstance, LynMigrations);
end;

function LynMigrateDown(Steps: Integer): Integer;
begin
  if not LynDbInstance.IsOpen then Exit(0);
  Result := LynMigrateDown(LynDbInstance, LynMigrations, Steps);
end;

function LynMigrateStatus: TLynVal;
begin
  if not LynDbInstance.IsOpen then Exit(LynArr);
  Result := LynMigrateStatus(LynDbInstance, LynMigrations);
end;

function LynQuoteName(const Name: AnsiString): AnsiString;
begin
  Result := '"' + StringReplace(StringReplace(Name, #0, '', [rfReplaceAll]), '"', '""', [rfReplaceAll]) + '"';
end;

function LynIsSecretColumn(const Name: AnsiString): Boolean;
var
  U: AnsiString;
begin
  U := StringReplace(StringReplace(LowerCase(Name), '_', '', [rfReplaceAll]), '-', '', [rfReplaceAll]);
  Result := (Pos('pass', U) > 0) or (Pos('secret', U) > 0) or (Pos('token', U) > 0) or (Pos('apikey', U) > 0) or (Pos('privatekey', U) > 0) or
    (Pos('credential', U) > 0) or (Pos('salt', U) = 1) or (Pos('otp', U) = 1) or (Pos('recoverycode', U) > 0) or (Pos('hash', U) = 1);
end;

function LynBrowserRows(const Rows: TLynVal): TLynVal;
const
  MOST = Int64(9007199254740991);
var
  I, J: SizeInt;
  Row: TLynVal;
  P: TLynPair;
begin
  Result := Rows;
  for I := 0 to Rows.Len - 1 do
  begin
    Row := Rows.At[I];
    for J := 0 to Row.Len - 1 do
    begin
      P := LynPairAt(Row, J);
      if (P.Val.Kind = lvInt) and ((P.Val.AsInt > MOST) or (P.Val.AsInt < -MOST)) then Row[P.Key] := LynStr(P.Val.AsStr);
    end;
  end;
end;

procedure LynFormColumn(const Row: TLynVal; const Column, Text, Kind, Title: AnsiString; Required: Boolean);
var
  S: AnsiString;
  N: Int64;
  F: Double;
begin
  S := Text;
  if Kind <> 'string' then S := Trim(S);
  if S = '' then
  begin
    if Required and (Kind <> 'string') then LynThrow(422, Title + ' needs a number');
    if Required then Row[Column] := LynStr('');
    Exit;
  end;
  if Kind = 'int' then
  begin
    if (S[1] = '$') or (S[1] = '%') or (S[1] = '&') or (LowerCase(Copy(S, 1, 2)) = '0x') or not TryStrToInt64(S, N) then LynThrow(422, Title + ' has to be a whole number');
    Row[Column] := LynInt(N);
  end
  else if Kind = 'float' then
  begin
    if not LynTryStrToFloat(S, F) or IsNan(F) or IsInfinite(F) then LynThrow(422, Title + ' has to be a number');
    Row[Column] := LynFloat(F);
  end
  else if Kind = 'bool' then Row[Column] := LynBool((LowerCase(S) = 'true') or (S = '1') or (LowerCase(S) = 'yes'))
  else Row[Column] := LynStr(S);
end;

function LynInsertRow(const Table: AnsiString; const Row: TLynVal): Int64;
var
  Cols, Marks: AnsiString;
  Vals: TLynValArray;
  I: SizeInt;
begin
  Cols := '';
  Marks := '';
  SetLength(Vals, Row.Len);
  for I := 0 to Row.Len - 1 do
  begin
    Cols := Cols + IfThen(I > 0, ', ', '') + LynQuoteName(LynPairAt(Row, I).Key);
    Marks := Marks + IfThen(I > 0, ', ?', '?');
    Vals[I] := LynPairAt(Row, I).Val;
  end;
  try
    if Row.Len = 0 then Result := LynDbInstance.Exec('INSERT INTO ' + LynQuoteName(Table) + ' DEFAULT VALUES')
    else Result := LynDbInstance.Exec('INSERT INTO ' + LynQuoteName(Table) + ' (' + Cols + ') VALUES (' + Marks + ')', Vals);
  except
    on E: ELynDbError do
    begin
      // (UNIQUE, NOT NULL, CHECK, FOREIGN KEY: about what was typed, and nothing in it is a secret)
      if Pos('constraint', LowerCase(E.Message)) = 0 then raise;
      LynThrow(422, E.Message);
      Result := 0;
    end;
  end;
end;

function LynMigrateRun(ADb: TLynDb; const Migs: array of TLynMigration): TStringArray;
var
  I: SizeInt;
  Batch: Int64;
begin
  Result := nil;
  if Length(Migs) = 0 then Exit;
  EnsureMigrationsTable(ADb);
  Batch := ADb.Scalar('SELECT COALESCE(MAX(batch), 0) + 1 FROM _lyn_migrations').AsInt(1);
  for I := 0 to High(Migs) do
  begin
    // Asked inside the transaction: another process may be migrating too
    ADb.BeginTx;
    try
      if ADb.Scalar('SELECT COUNT(*) FROM _lyn_migrations WHERE version = ?', [LynStr(Migs[I].Version)]).AsInt(0) = 0 then
      begin
        ADb.Exec(Migs[I].UpSql);
        ADb.Exec('INSERT INTO _lyn_migrations (version, applied_at, batch) VALUES (?, datetime(''now''), ?)', [LynStr(Migs[I].Version), LynInt(Batch)]);
        SetLength(Result, Length(Result) + 1);
        Result[High(Result)] := Migs[I].Version;
      end;
      ADb.CommitTx;
    except
      on E: Exception do
      begin
        ADb.RollbackTx;
        E.Message := Migs[I].Version + ': ' + E.Message;
        raise;
      end;
    end;
  end;
end;

function LynMigrateUp(ADb: TLynDb; const Migs: array of TLynMigration): Integer;
begin
  Result := Length(LynMigrateRun(ADb, Migs));
end;

{ Takes one migration back; False when it wasn't done }
function TakeBack(ADb: TLynDb; const Mig: TLynMigration; Batch: Int64 = -1): Boolean;
var
  Row: TLynVal;
begin
  Result := False;
  ADb.BeginTx;
  try
    Row := ADb.QueryOne('SELECT batch FROM _lyn_migrations WHERE version = ?', [LynStr(Mig.Version)]);
    if not Row.IsNull and ((Batch < 0) or (Row.GetInt('batch') = Batch)) then
    begin
      if Trim(Mig.DownSql) <> '' then ADb.Exec(Mig.DownSql);
      ADb.Exec('DELETE FROM _lyn_migrations WHERE version = ?', [LynStr(Mig.Version)]);
      Result := True;
    end;
    ADb.CommitTx;
  except
    on E: Exception do
    begin
      ADb.RollbackTx;
      E.Message := Mig.Version + ': ' + E.Message;
      raise;
    end;
  end;
end;

function LynMigrateRollback(ADb: TLynDb; const Migs: array of TLynMigration): TStringArray;
var
  I: SizeInt;
  Batch: Int64;
begin
  Result := nil;
  if not ADb.HasTable('_lyn_migrations') then Exit;
  EnsureMigrationsTable(ADb);
  Batch := ADb.Scalar('SELECT COALESCE(MAX(batch), 0) FROM _lyn_migrations').AsInt(0);
  for I := High(Migs) downto 0 do
    if TakeBack(ADb, Migs[I], Batch) then
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := Migs[I].Version;
    end;
end;

function LynMigrateDown(ADb: TLynDb; const Migs: array of TLynMigration; Steps: Integer): Integer;
var
  I: SizeInt;
begin
  Result := 0;
  if not ADb.HasTable('_lyn_migrations') then Exit;
  EnsureMigrationsTable(ADb);
  for I := High(Migs) downto 0 do
    if (Result < Steps) and TakeBack(ADb, Migs[I]) then Inc(Result);
end;

function IfNull(const R: TLynVal; const Key: AnsiString): TLynVal;
begin
  if R.IsNull then Result := LynNull else Result := R[Key];
end;

{ Reads only: without the table all are pending, and none is made }
function LynMigrateStatus(ADb: TLynDb; const Migs: array of TLynMigration): TLynVal;
var
  I, J: SizeInt;
  Done, Row: TLynVal;
  Known: Boolean;

  procedure Add(const Name: AnsiString; const R: TLynVal);
  begin
    Result.Push(LynObj([
      LynStr('migration'), LynStr(Name),
      LynStr('version'), LynStr(Name),
      LynStr('status'), LynStr(IfThen(R.IsNull, 'pending', 'ran')),
      LynStr('applied'), LynBool(not R.IsNull),
      LynStr('batch'), IfNull(R, 'batch'),
      LynStr('ran_at'), IfNull(R, 'applied_at'),
      LynStr('applied_at'), IfNull(R, 'applied_at')
    ]));
  end;

begin
  Result := LynArr;
  Done := LynArr;
  if ADb.HasTable('_lyn_migrations') then
    if ADb.Scalar('SELECT COUNT(*) FROM pragma_table_info(''_lyn_migrations'') WHERE name = ''batch''').AsInt = 0 then
      Done := ADb.Query('SELECT version, applied_at, 1 AS batch FROM _lyn_migrations ORDER BY version')
    else
      Done := ADb.Query('SELECT version, applied_at, batch FROM _lyn_migrations ORDER BY version');
  for I := 0 to High(Migs) do
  begin
    Row := LynNull;
    for J := 0 to Done.Len - 1 do
      if Done.At[J].GetStr('version') = Migs[I].Version then Row := Done.At[J];
    Add(Migs[I].Version, Row);
  end;
  // Also those that are done and have no file any more
  for J := 0 to Done.Len - 1 do
  begin
    Known := False;
    for I := 0 to High(Migs) do Known := Known or (Migs[I].Version = Done.At[J].GetStr('version'));
    if not Known then Add(Done.At[J].GetStr('version'), Done.At[J]);
  end;
end;

function LynFilterFillable(const Data: TLynVal; const Fillable: array of AnsiString): TLynVal;
var
  I: SizeInt;
begin
  Result := LynObj;
  if Data.Kind <> lvObj then Exit;
  for I := 0 to High(Fillable) do
    if Data.Has(Fillable[I]) then
      Result[Fillable[I]] := Data[Fillable[I]];
end;

function LynEagerLoad(ADb: TLynDb; const Parents: TLynVal; const ChildTable, ForeignKey, LocalKey, AttachAs: AnsiString): TLynVal;
var
  Ids, Children, Buckets, Row, Item: TLynVal;
  I: SizeInt;
  KeyStr: AnsiString;
begin
  Result := Parents.Clone;
  if (Result.Kind <> lvArr) or (Result.Len = 0) then Exit;
  Ids := LynArr;
  for I := 0 to Result.Len - 1 do
    Ids.Push(Result.At[I][LocalKey]);
  Children := TLynQuery.Make(ADb, ChildTable).WhereIn(ForeignKey, Ids).Get;
  Buckets := LynObj;
  for I := 0 to Children.Len - 1 do
  begin
    Row := Children.At[I];
    KeyStr := Row[ForeignKey].AsStr;
    if not Buckets.Has(KeyStr) then Buckets[KeyStr] := LynArr;
    Item := Buckets[KeyStr];
    Item.Push(Row);
    Buckets[KeyStr] := Item;
  end;
  for I := 0 to Result.Len - 1 do
  begin
    Row := Result.At[I];
    KeyStr := Row[LocalKey].AsStr;
    if Buckets.Has(KeyStr) then Row[AttachAs] := Buckets[KeyStr]
    else Row[AttachAs] := LynArr;
    Result.At[I] := Row;
  end;
end;

finalization
  if GDb <> nil then FreeAndNil(GDb);
  if GSqliteReady then ReleaseSQLite;

end.
