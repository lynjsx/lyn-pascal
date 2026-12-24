unit lyn_studio;

{$mode objfpc}{$H+}

{ Lyn Studio: the page and the answers it asks for. The page is the same file in every port of Lyn, so what each action is
  called, what it sends and when it refuses is written down once for all of them. }

interface

uses
  SysUtils, Classes, StrUtils, DateUtils, Math,
  lyn_types, lyn_config, lyn_visitor, lyn_http, lyn_db, lyn_runtime, lyn_batteries, lyn_auth, lyn_html, lyn_graph, lyn_project,
  lyn_mask, lyn_activity, lyn_profiler, lyn_port, lyn_runnow, lyn_studio_ui;

function LynHandleStudio(const Req: TLynRequest; const Cfg: TLynConfig): TLynResponse;

implementation

const
  BASE = '/_lyn/studio';

type
  TGuard = (guRead, guCall, guMutation, guFrame);

function ErrJson(const Msg: AnsiString; Status: Integer): TLynResponse;
begin
  Result := LynResJson(LynObj([LynStr('error'), LynStr(LynMaskMessage(Msg))]), Status);
end;

procedure Refuse(Status: Integer; const Msg: AnsiString);
begin
  raise ELynRpcError.Create(Status, Msg);
end;

function OrNull(const S: AnsiString): TLynVal;
begin
  if S = '' then Result := LynNull else Result := LynStr(S);
end;

function UnixNow: Int64;
begin
  Result := DateTimeToUnix(Now, False);
end;

{ ---- what a request sends ---- }

{ A text of the body; '' when it isn't there. A number where one is asked for as Id }
function Text_(const Body: TLynVal; const Name: AnsiString; Id: Boolean = False): AnsiString;
var
  V: TLynVal;
begin
  V := Body[Name];
  case V.Kind of
    lvNull: Result := '';
    lvStr: Result := V.AsStr;
    lvInt: if Id then Result := V.AsStr else Refuse(422, '"' + Name + '" has to be a text');
  else
    if Id then Refuse(422, '"' + Name + '" has to be a number or a text') else Refuse(422, '"' + Name + '" has to be a text');
  end;
end;

function Flag(const Body: TLynVal; const Name: AnsiString): Boolean;
var
  V: TLynVal;
begin
  V := Body[Name];
  Result := False;
  case V.Kind of
    lvNull: ;
    lvBool: Result := V.AsBool;
    lvInt: if (V.AsInt = 0) or (V.AsInt = 1) then Result := V.AsInt = 1 else Refuse(422, '"' + Name + '" has to be true or false');
  else
    Refuse(422, '"' + Name + '" has to be true or false');
  end;
end;

function Number(const Body: TLynVal; const Name: AnsiString; Def, Least, Most: Int64): Int64;
var
  V: TLynVal;
begin
  V := Body[Name];
  if V.IsNull then Exit(Def);
  if V.Kind <> lvInt then Refuse(422, '"' + Name + '" has to be a whole number');
  Result := Min(Most, Max(Least, V.AsInt));
end;

{ A list in the address (?table[]=x) isn't a text }
function Asked(const Req: TLynRequest; const Name: AnsiString; const Def: AnsiString = ''): AnsiString;
begin
  if not (Req.Query[Name].Kind in [lvNull, lvStr, lvInt, lvFloat, lvBool]) then Refuse(422, '"' + Name + '" has to be a text');
  Result := Req.Query.GetStr(Name, Def);
end;

{ This port has one database: only its own name is known }
procedure OneConnection(const Name: AnsiString);
begin
  if (Name <> '') and (Name <> 'default') then Refuse(404, 'No connection is called "' + LynCutText(Name, 100) + '"');
end;

procedure NeedsDb;
begin
  if not LynDbInstance.IsOpen then Refuse(400, 'Database is not connected');
end;

{ ---- overview and routes ---- }

function LastCompile(const Cfg: TLynConfig): TLynVal;
var
  F: AnsiString;
begin
  Result := LynNull;
  F := LynJoinPath(LynJoinPath(Cfg.RootDir, Cfg.CacheDir), 'last-compile.json');
  if not FileExists(F) then Exit;
  Result := LynJsonDecode(LynReadFileText(F));
  if Result.Kind <> lvObj then Exit(LynNull);
  Result := LynObj([LynStr('durationMs'), Result['durationMs'], LynStr('compiledFiles'), Result['compiledFiles'], LynStr('totalFiles'), Result['totalFiles'],
    LynStr('time'), Result['time'], LynStr('timestamp'), Result['timestamp']]);
end;

function Overview(const Cfg: TLynConfig): TLynVal;
var
  T0: Double;
  All, Errors, Tables, I, Parts, Comps: Integer;
  Env, Mine, Driver, Refresh: TLynVal;
  Name, Why, Value: AnsiString;
  Connected: Boolean;
begin
  T0 := LynClockMs;
  LynProfilerCounts(All, Errors);
  Env := LynArr;
  Mine := LynEnvAll;
  for I := 0 to Mine.Len - 1 do
  begin
    Name := LynPairAt(Mine, I).Key;
    Value := LynPairAt(Mine, I).Val.AsStr;
    if LynIsSecretSetting(Name, Value) and (Value <> '') then
      Env.Push(LynObj([LynStr('key'), LynStr(Name), LynStr('value'), LynStr(LynMaskMiddle(Value)), LynStr('masked'), LynBool(True)]))
    else Env.Push(LynObj([LynStr('key'), LynStr(Name), LynStr('value'), LynStr(LynMaskMessage(Value)), LynStr('masked'), LynBool(False)]));
  end;
  Parts := 0;
  for I := 0 to High(GLynApp.CompAssets) do
    if Pos(':', GLynApp.CompAssets[I].Name) = 0 then Inc(Parts);
  Comps := Max(GLynApp.TotalComponentsCount, Parts);
  // A database that can't be reached must not take the whole page away
  Connected := False;
  Tables := 0;
  Driver := LynNull;
  if LynDbInstance.IsOpen then
  begin
    Driver := LynStr('sqlite');
    Connected := LynDbInstance.Reachable(Why);
    if Connected then
    try
      Tables := Length(LynDbInstance.TableNames);
    except
      on E: Exception do Connected := False;
    end;
  end;
  Result := LynObj([
    LynStr('root'), LynStr(Cfg.RootDir),
    LynStr('navigation'), LynStr(StrUtils.IfThen(Cfg.NavMode = 'mpa', 'mpa', 'spa')),
    LynStr('filesCount'), LynInt(Length(LynSourceFiles(Cfg))),
    LynStr('componentsCount'), LynInt(Comps),
    LynStr('interactiveComponentsCount'), LynInt(Parts),
    LynStr('staticComponentsCount'), LynInt(Comps - Parts),
    LynStr('pagesCount'), LynInt(Length(GLynApp.Pages)),
    LynStr('endpointsCount'), LynInt(Length(GLynApp.ApiRoutes)),
    LynStr('serverFunctionsCount'), LynInt(Length(GLynApp.Rpcs)),
    LynStr('dbConnected'), LynBool(Connected),
    LynStr('dbDriver'), Driver,
    LynStr('tablesCount'), LynInt(Tables),
    LynStr('recentRequests'), LynInt(All),
    LynStr('recentErrors'), LynInt(Errors),
    LynStr('lastCompile'), LastCompile(Cfg),
    LynStr('env'), Env,
    LynStr('framework'), LynFramework,
    LynStr('features'), LynStudioFeatures,
    LynStr('text'), LynPortText('studio')]);
  Refresh := LynFloat(RoundTo(LynClockMs - T0, -2));
  Result['refreshMs'] := Refresh;
end;

{ What is written above a page, route or function }
function Attributes(const Kind, Name: AnsiString; HasAuth: Boolean; const Role, Perm, Middleware: AnsiString; Max_, Per: Integer): TLynVal;
var
  M: TLynVal;
begin
  M := LynMetaOf(Kind, Name)['attributes'];
  if M.Kind = lvArr then Exit(M);
  // Registered by hand
  Result := LynArr;
  if HasAuth then Result.Push(LynStr('@Auth' + StrUtils.IfThen(Role <> '', '(''' + Role + ''')')));
  if Perm <> '' then Result.Push(LynStr('@Permission(''' + Perm + ''')'));
  if Middleware <> '' then Result.Push(LynStr('@Middleware(''' + Middleware + ''')'));
  if Max_ > 0 then Result.Push(LynStr('@RateLimit(' + IntToStr(Max_) + ', ' + IntToStr(Per) + ')'));
end;

function LayoutsOf(const SourceDir: AnsiString): TLynVal;
var
  Depth: Integer;
  I: SizeInt;
  Dir: AnsiString;
begin
  // From the outermost in
  Result := LynArr;
  for Depth := 0 to Length(SourceDir) do
    for I := 0 to High(GLynApp.Layouts) do
    begin
      Dir := GLynApp.Layouts[I].SourceDir;
      if (Length(Dir) = Depth) and ((Dir = '') or (Dir = SourceDir) or (Copy(SourceDir, 1, Length(Dir) + 1) = Dir + '/')) then Result.Push(LynStr(GLynApp.Layouts[I].CompName));
    end;
end;

function PageAttributes(const P: TLynPageRoute): TLynVal;
begin
  Result := Attributes('page', P.CompName, P.HasAuth, P.AuthRole, P.PermKey, P.MiddlewareName, P.RateLimitMax, P.RateLimitPer);
end;

function RouteAttributes(const R: TLynApiRoute): TLynVal;
begin
  Result := Attributes('route', R.Name, R.HasAuth, R.AuthRole, R.PermKey, R.MiddlewareName, R.RateLimitMax, R.RateLimitPer);
end;

function RpcAttributes(const R: TLynRpcReg): TLynVal;
begin
  Result := Attributes('rpc', R.Name, R.HasAuth, R.AuthRole, R.PermKey, R.MiddlewareName, R.RateLimitMax, R.RateLimitPer);
end;

function Routes: TLynVal;
var
  Pages, Ends, Fns, Params, Meta: TLynVal;
  I, J: SizeInt;
  PathParams: TStringArray;
  One: AnsiString;
begin
  Pages := LynArr;
  for I := 0 to High(GLynApp.Pages) do
    Pages.Push(LynObj([LynStr('method'), LynStr('GET'), LynStr('path'), LynStr(GLynApp.Pages[I].Pattern), LynStr('component'), LynStr(GLynApp.Pages[I].CompName),
      LynStr('layouts'), LayoutsOf(GLynApp.Pages[I].SourceDir), LynStr('attributes'), PageAttributes(GLynApp.Pages[I])]));
  Ends := LynArr;
  for I := 0 to High(GLynApp.ApiRoutes) do
  begin
    // A route gets the whole request; what its address has in it is what can be named
    Params := LynArr;
    PathParams := SplitString(GLynApp.ApiRoutes[I].Pattern, '/');
    for One in PathParams do
      if (Length(One) > 2) and (One[1] = '[') and (One[Length(One)] = ']') then
        Params.Push(LynObj([LynStr('name'), LynStr(TrimLeftSet(Copy(One, 2, Length(One) - 2), ['.'])), LynStr('type'), LynStr('string'), LynStr('optional'), LynBool(False)]));
    Ends.Push(LynObj([LynStr('method'), LynStr(GLynApp.ApiRoutes[I].Method), LynStr('path'), LynStr(GLynApp.ApiRoutes[I].Pattern), LynStr('function'), LynStr(GLynApp.ApiRoutes[I].Name),
      LynStr('params'), Params, LynStr('attributes'), RouteAttributes(GLynApp.ApiRoutes[I])]));
  end;
  Fns := LynArr;
  for I := 0 to High(GLynApp.Rpcs) do
  begin
    Meta := LynMetaOf('rpc', GLynApp.Rpcs[I].Name);
    Params := LynArr;
    if Meta['params'].Kind = lvArr then
      for J := 0 to Meta['params'].Len - 1 do
        Params.Push(LynObj([LynStr('name'), Meta['params'].At[J]['name'], LynStr('type'), Meta['params'].At[J]['type'], LynStr('optional'), Meta['params'].At[J]['optional']]))
    else
      for J := 0 to High(GLynApp.Rpcs[I].ParamNames) do
        Params.Push(LynObj([LynStr('name'), LynStr(GLynApp.Rpcs[I].ParamNames[J]), LynStr('type'), LynStr(StrUtils.IfThen(J <= High(GLynApp.Rpcs[I].ParamTypes), GLynApp.Rpcs[I].ParamTypes[J], 'TLynVal')),
          LynStr('optional'), LynBool(False)]));
    Fns.Push(LynObj([LynStr('function'), LynStr(GLynApp.Rpcs[I].Name), LynStr('path'), LynStr(Meta.GetStr('file', GLynApp.Rpcs[I].SourceFile)), LynStr('line'), LynInt(Meta.GetInt('line', GLynApp.Rpcs[I].LineNo)),
      LynStr('callers'), Meta.Get('callers', LynArr), LynStr('signature'), LynStr(Meta.GetStr('signature', 'function ' + GLynApp.Rpcs[I].Name)), LynStr('params'), Params,
      LynStr('attributes'), RpcAttributes(GLynApp.Rpcs[I])]));
  end;
  Result := LynObj([LynStr('pages'), Pages, LynStr('endpoints'), Ends, LynStr('serverFunctions'), Fns]);
end;

function Graph(const Cfg: TLynConfig): TLynVal;
var
  I, J: SizeInt;
  C: TLynVal;
begin
  Result := LynComponentGraph(Cfg.RootDir, LynSourceFiles(Cfg));
  for I := 0 to Result['components'].Len - 1 do
  begin
    C := Result['components'].At[I];
    for J := 0 to High(GLynApp.Pages) do
      if GLynApp.Pages[J].CompName = C.GetStr('name') then
      begin
        C['kind'] := LynStr('page');
        C['route'] := LynStr(GLynApp.Pages[J].Pattern);
        C['layouts'] := LayoutsOf(GLynApp.Pages[J].SourceDir);
      end;
  end;
end;

function Services: TLynVal;
var
  All, One, Arr: TLynVal;
  I: SizeInt;
  Url: AnsiString;
begin
  All := LynServiceRegistry;
  Arr := LynArr;
  for I := 0 to All.Len - 1 do
  begin
    One := LynPairAt(All, I).Val;
    Url := LynMaskSecrets(One.GetStr('url'));
    Arr.Push(LynObj([LynStr('name'), One['name'], LynStr('url'), LynStr(Url), LynStr('urls'), LynArr([LynStr(Url)]), LynStr('replicas'), LynInt(1), LynStr('prefixes'), LynArr,
      LynStr('timeoutSeconds'), LynInt(0), LynStr('retries'), LynInt(0), LynStr('signed'), LynBool(One.GetStr('secret') <> '')]));
  end;
  Result := LynObj([LynStr('self'), LynStr(LynEnv('LYN_SERVICE', 'app')), LynStr('services'), Arr]);
end;

function Middlewares: TLynVal;
var
  Rows, Built: TLynVal;
  I: SizeInt;

  procedure Row(const Kind, Method, Target, Symbol: AnsiString; const Attrs: TLynVal; Guarded: Boolean);
  begin
    Rows.Push(LynObj([LynStr('kind'), LynStr(Kind), LynStr('method'), LynStr(Method), LynStr('target'), LynStr(Target), LynStr('symbol'), LynStr(Symbol),
      LynStr('middlewares'), Attrs, LynStr('protected'), LynBool(Guarded)]));
  end;

  procedure Comes(const Name, Usage, What: AnsiString);
  begin
    Built.Push(LynObj([LynStr('name'), LynStr(Name), LynStr('usage'), LynStr(Usage), LynStr('description'), LynStr(What)]));
  end;

begin
  Rows := LynArr;
  for I := 0 to High(GLynApp.Pages) do
    Row('page', 'GET', GLynApp.Pages[I].Pattern, GLynApp.Pages[I].CompName, PageAttributes(GLynApp.Pages[I]), GLynApp.Pages[I].HasAuth or (GLynApp.Pages[I].PermKey <> ''));
  for I := 0 to High(GLynApp.ApiRoutes) do
    Row('endpoint', GLynApp.ApiRoutes[I].Method, GLynApp.ApiRoutes[I].Pattern, GLynApp.ApiRoutes[I].Name, RouteAttributes(GLynApp.ApiRoutes[I]), GLynApp.ApiRoutes[I].HasAuth or (GLynApp.ApiRoutes[I].PermKey <> ''));
  for I := 0 to High(GLynApp.Rpcs) do
    Row('rpc', 'POST', GLynApp.Rpcs[I].Name + '()', GLynApp.Rpcs[I].Name, RpcAttributes(GLynApp.Rpcs[I]), GLynApp.Rpcs[I].HasAuth or (GLynApp.Rpcs[I].PermKey <> ''));
  Built := LynArr;
  Comes('@Auth', '// @Auth or // @Auth(''admin'')', 'Only for who is signed in, with this role when one is named');
  Comes('@Permission', '// @Permission(''tasks.edit'')', 'Only for who has this permission');
  Comes('@RateLimit', '// @RateLimit(60, 60)', 'So many requests in so many seconds from one address; more are a 429 with Retry-After');
  Comes('@Middleware', '// @Middleware(''office_hours'')', 'Runs the function that LynMiddleware(''office_hours'', @Fn) named, before the page or function');
  Result := LynObj([LynStr('global'), LynArr, LynStr('builtin'), Built, LynStr('routes'), Rows]);
end;

function WhoNow: TLynVal;
begin
  Result := LynObj([LynStr('currentUser'), LynMaskValue(LynAuthUser), LynStr('isImpersonating'), LynBool(LynAuthIsImpersonating), LynStr('impersonatorId'), LynAuthImpersonatorId]);
end;

{ ---- database ---- }

{ Tables and views, without the one that says who is signed in }
function Listed: TStringArray;
var
  Rows: TLynVal;
  I: SizeInt;
begin
  Rows := LynDbInstance.StudioReadOnlyQuery('SELECT name FROM sqlite_master WHERE type IN (''table'', ''view'') AND name NOT LIKE ''sqlite_%'' AND name <> ''_lyn_sessions'' ORDER BY name', [], 10000)['rows'];
  Result := nil;
  SetLength(Result, Rows.Len);
  for I := 0 to Rows.Len - 1 do Result[I] := Rows.At[I].GetStr('name');
end;

function Columns(const Table: AnsiString): TLynVal;
var
  Rows, R: TLynVal;
  I: SizeInt;
begin
  Rows := LynDbInstance.StudioReadOnlyQuery('SELECT name, type, "notnull" AS nn, dflt_value AS preset, pk FROM pragma_table_info(?)', [LynStr(Table)], 5000)['rows'];
  Result := LynArr;
  for I := 0 to Rows.Len - 1 do
  begin
    R := Rows.At[I];
    Result.Push(LynObj([LynStr('name'), R['name'], LynStr('type'), LynStr(R.GetStr('type')), LynStr('nullable'), LynBool((R.GetInt('nn') = 0) and (R.GetInt('pk') = 0)),
      LynStr('default'), R['preset'], LynStr('pk'), LynBool(R.GetInt('pk') > 0)]));
  end;
end;

function CountOf(const Table: AnsiString): Int64;
begin
  Result := LynDbInstance.StudioReadOnlyQuery('SELECT COUNT(*) AS n FROM ' + LynQuoteName(Table), [], 1)['rows'].At[0].GetInt('n');
end;

function DbTables: TLynVal;
var
  Arr: TLynVal;
  Name: AnsiString;
begin
  if not LynDbInstance.IsOpen then Exit(LynObj([LynStr('connected'), LynBool(False), LynStr('tables'), LynArr]));
  Arr := LynArr;
  for Name in Listed do
    try
      Arr.Push(LynObj([LynStr('name'), LynStr(Name), LynStr('rows'), LynInt(CountOf(Name)), LynStr('columns'), Columns(Name)]));
    except
      on E: Exception do
        Arr.Push(LynObj([LynStr('name'), LynStr(Name), LynStr('rows'), LynNull, LynStr('columns'), LynArr, LynStr('error'), LynStr(LynMaskMessage(E.Message))]));
    end;
  Result := LynObj([LynStr('connected'), LynBool(True), LynStr('driver'), LynStr('sqlite'), LynStr('tables'), Arr]);
end;

function DbRows(const Req: TLynRequest): TLynVal;
var
  Table, Name, Col: AnsiString;
  Page, Per, Total, Last: Int64;
  Rows, Cols, Row: TLynVal;
  I, J: SizeInt;
  Known: Boolean;
begin
  NeedsDb;
  Table := Asked(Req, 'table');
  Known := False;
  for Name in Listed do Known := Known or (Name = Table);
  if not Known then Refuse(404, 'Unknown table');
  Page := Max(1, StrToInt64Def(Asked(Req, 'page', '1'), 1));
  Per := Min(100, Max(1, StrToInt64Def(Asked(Req, 'perPage', '25'), 25)));
  Total := CountOf(Table);
  Last := Max(1, (Total + Per - 1) div Per);
  if Page > Last then Page := Last;
  Rows := LynDbInstance.StudioReadOnlyQuery('SELECT * FROM ' + LynQuoteName(Table) + ' LIMIT ? OFFSET ?', [LynInt(Per), LynInt((Page - 1) * Per)], 100)['rows'];
  Cols := Columns(Table);
  // Passwords and tokens stay out of sight. Who needs one asks for its column with a query
  for I := 0 to Rows.Len - 1 do
    for J := 0 to Cols.Len - 1 do
    begin
      Col := Cols.At[J].GetStr('name');
      Row := Rows.At[I];
      if LynIsSecretColumn(Col) and (Row.GetStr(Col) <> '') then Row[Col] := LynStr(LYN_MASKED);
    end;
  Result := LynObj([LynStr('items'), Rows, LynStr('total'), LynInt(Total), LynStr('page'), LynInt(Page), LynStr('perPage'), LynInt(Per), LynStr('lastPage'), LynInt(Last),
    LynStr('hasMore'), LynBool(Page < Last), LynStr('columns'), Cols]);
end;

{ The first word of a statement, without the comments before it }
function FirstWord(const Sql: AnsiString): AnsiString;
var
  I, E: SizeInt;
begin
  I := 1;
  while I <= Length(Sql) do
    if Sql[I] in [#1..' ', '(', ';'] then Inc(I)
    else if Copy(Sql, I, 2) = '--' then
    begin
      while (I <= Length(Sql)) and (Sql[I] <> #10) do Inc(I);
    end
    else if Copy(Sql, I, 2) = '/*' then
    begin
      E := PosEx('*/', Sql, I + 2);
      if E = 0 then Break;
      I := E + 2;
    end
    else Break;
  E := I;
  while (E <= Length(Sql)) and (Sql[E] in ['a'..'z', 'A'..'Z']) do Inc(E);
  Result := UpperCase(Copy(Sql, I, E - I));
end;

function DbQuery_(const Body: TLynVal): TLynVal;
var
  Sql, Word_, Why, Low: AnsiString;
  Write_: Boolean;
  T0: Double;
  R: TLynVal;
  I, J: SizeInt;
  Done: Int64;
begin
  Sql := Text_(Body, 'sql');
  Write_ := Flag(Body, 'allowWrite');
  NeedsDb;
  if Trim(Sql) = '' then Refuse(400, 'SQL query is required');
  if not LynDbInstance.Reachable(Why) then raise ELynDbError.Create(Why);
  Word_ := FirstWord(Sql);
  T0 := LynClockMs;
  Why := '';
  if (Word_ = 'SELECT') or (Word_ = 'WITH') or (Word_ = 'VALUES') or (Word_ = 'EXPLAIN') or (Word_ = 'PRAGMA') then
  try
    R := LynDbInstance.StudioReadOnlyQuery(Sql, 200);
    for I := 0 to R['rows'].Len - 1 do
      for J := 0 to R['rows'].At[I].Len - 1 do
        if LynIsSecretColumn(LynPairAt(R['rows'].At[I], J).Key) and (LynPairAt(R['rows'].At[I], J).Val.AsStr <> '') then R['rows'].At[I][LynPairAt(R['rows'].At[I], J).Key] := LynStr(LYN_MASKED);
    Exit(LynObj([LynStr('type'), LynStr('select'), LynStr('rows'), R['rows'], LynStr('count'), R['count'], LynStr('durationMs'), LynFloat(RoundTo(LynClockMs - T0, -2))]));
  except
    on E: ELynDbError do
    begin
      Low := LowerCase(E.Message);
      if (Pos('not authorized', Low) > 0) or (Pos('prohibited', Low) > 0) then Why := 'it does something that a query which only reads may not do'
      else if Pos('readonly', StringReplace(Low, '-', '', [rfReplaceAll])) > 0 then Why := 'it writes'
      else if Pos('one statement at a time', Low) > 0 then Why := 'it is more than one statement'
      else if Pos('only a query that reads', Low) > 0 then Why := 'it gives no rows'
      else Refuse(422, E.Message);
    end;
  end
  else Why := 'it isn''t a SELECT';
  if not Write_ then Refuse(403, 'Not run, because ' + Why + '. To run it anyway, enable "Allow write queries"');
  if Pos('_lyn_sessions', LowerCase(Sql)) > 0 then Refuse(403, 'Not run, because the table _lyn_sessions says who is signed in');
  T0 := LynClockMs;
  try
    Done := LynDbInstance.Exec(Sql);
  except
    on E: ELynDbError do
    begin
      LynDbInstance.EndRequest;
      Refuse(422, E.Message);
    end;
  end;
  Result := LynObj([LynStr('type'), LynStr('statement'), LynStr('affected'), LynInt(Done), LynStr('durationMs'), LynFloat(RoundTo(LynClockMs - T0, -2))]);
end;

function MigrationRows: TLynVal;
var
  All: TLynVal;
  I: SizeInt;
begin
  Result := LynArr;
  All := LynMigrateStatus;
  for I := 0 to All.Len - 1 do
    Result.Push(LynObj([LynStr('migration'), All.At[I]['migration'], LynStr('status'), All.At[I]['status'], LynStr('batch'), All.At[I]['batch'], LynStr('ran_at'), All.At[I]['ran_at']]));
end;

function Migrations(const Cfg: TLynConfig): TLynVal;
begin
  Result := LynObj([LynStr('connected'), LynBool(LynDbInstance.IsOpen), LynStr('directory'), LynStr(Cfg.MigrationsDir), LynStr('runnable'), LynBool(True), LynStr('migrations'), LynArr]);
  if LynDbInstance.IsOpen then Result['migrations'] := MigrationRows;
end;

{ ---- jobs ---- }

function Stats: TLynVal;
var
  S: TLynVal;
begin
  S := LynQueueStats;
  Result := LynObj([LynStr('pending'), S['pending'], LynStr('delayed'), S['delayed'], LynStr('reserved'), S['reserved'], LynStr('failed'), S['failed'], LynStr('queues'), S['queues']]);
end;

function Parsed(const V: TLynVal): TLynVal;
var
  Ok: Boolean;
begin
  if V.Kind <> lvStr then Exit(V);
  Result := LynJsonDecode(V.AsStr, Ok);
  if not Ok then Result := V;
end;

function Masked(const V: TLynVal): TLynVal;
begin
  if (V.Kind <> lvStr) or (V.AsStr = '') then Exit(LynNull);
  Result := LynStr(LynMaskSecrets(V.AsStr));
end;

{ "EConvertError: '12kg' is an invalid integer" -> the class and what it says }
procedure SplitError(const S: AnsiString; out Kind, Msg: AnsiString);
var
  P: SizeInt;
begin
  Kind := 'Exception';
  Msg := S;
  P := Pos(': ', S);
  if (P < 2) or not IsValidIdent(Copy(S, 1, P - 1)) or not ((S[1] = 'E') or (S[1] = 'T')) then Exit;
  Kind := Copy(S, 1, P - 1);
  Msg := Copy(S, P + 2, Length(S));
end;

function Queue: TLynVal;
var
  Shown, R, Jobs, Failed, Progress, Reserved, By: TLynVal;
  Kind, Msg: AnsiString;
  I: SizeInt;
begin
  Jobs := LynArr;
  Failed := LynArr;
  Progress := LynArr;
  if not LynDbInstance.IsOpen then
    Exit(LynObj([LynStr('connected'), LynBool(False), LynStr('initialized'), LynBool(False), LynStr('stats'), LynNull, LynStr('jobs'), Jobs, LynStr('failed'), Failed, LynStr('progress'), Progress]));
  Shown := LynQueueShow;
  for I := 0 to Shown['jobs'].Len - 1 do
  begin
    R := Shown['jobs'].At[I];
    Reserved := LynNull;
    By := LynNull;
    if R.GetStr('status') = 'running' then Reserved := R['updated'];
    Jobs.Push(LynObj([LynStr('id'), R['id'], LynStr('queue'), LynStr('default'), LynStr('name'), R['name'], LynStr('payload'), Parsed(R['payload']), LynStr('attempts'), R['attempts'],
      LynStr('maxAttempts'), LynInt(3), LynStr('priority'), LynInt(0), LynStr('availableAt'), R['created'], LynStr('reservedAt'), Reserved, LynStr('reservedBy'), By,
      LynStr('uniqueKey'), LynNull, LynStr('lastError'), Masked(R['error']), LynStr('createdAt'), R['created']]));
  end;
  for I := 0 to Shown['failed'].Len - 1 do
  begin
    R := Shown['failed'].At[I];
    SplitError(R.GetStr('error', 'The job failed'), Kind, Msg);
    Failed.Push(LynObj([LynStr('id'), R['id'], LynStr('queue'), LynStr('default'), LynStr('name'), R['name'], LynStr('payload'), LynStr(R.GetStr('payload')), LynStr('attempts'), R['attempts'],
      LynStr('exception_class'), LynStr(Kind), LynStr('error_message'), LynStr(LynMaskSecrets(Msg)), LynStr('trace'), LynNull, LynStr('failed_at'), R['updated']]));
  end;
  for I := 0 to Shown['progress'].Len - 1 do
  begin
    R := Shown['progress'].At[I];
    Progress.Push(LynObj([LynStr('jobId'), R['id'], LynStr('queue'), LynStr('default'), LynStr('name'), R['name'], LynStr('status'), R['status'], LynStr('progress'), LynInt(R.GetInt('progress')),
      LynStr('message'), LynStr(LynMaskSecrets(R.GetStr('message'))), LynStr('result'), Parsed(R['result']), LynStr('error'), Masked(R['error']), LynStr('updatedAt'), R['updated']]));
  end;
  Result := LynObj([LynStr('connected'), LynBool(True), LynStr('initialized'), Shown['initialized'], LynStr('stats'), LynNull, LynStr('jobs'), Jobs, LynStr('failed'), Failed, LynStr('progress'), Progress]);
  if Shown['initialized'].AsBool then Result['stats'] := Stats;
end;

function QueueChange(const Action: AnsiString; const Body: TLynVal): TLynVal;
var
  Id, Name: AnsiString;
  All: Boolean;
  N: Int64;
begin
  if Action = 'work' then
  begin
    Name := Text_(Body, 'queue');
    N := Number(Body, 'maxJobs', 25, 1, 100);
    NeedsDb;
    // (there is one queue; another name has no jobs)
    if (Name <> '') and (Name <> 'default') then N := 0 else N := LynQueueWork(N);
    Exit(LynObj([LynStr('ok'), LynBool(True), LynStr('processed'), LynInt(N), LynStr('stats'), Stats]));
  end;
  Id := Text_(Body, 'id', True);
  All := Flag(Body, 'all');
  NeedsDb;
  if (Id = '') and not All then Refuse(400, 'An id is required');
  if (Id <> '') and not All and not LynQueueHasFailed(Id) then Refuse(404, 'No failed job has this id');
  if Action = 'retry' then
  begin
    if All then N := LynQueueRetryAll
    else
    begin
      LynQueueRetry(StrToInt64(Id));
      N := 1;
    end;
    Result := LynObj([LynStr('ok'), LynBool(True), LynStr('retried'), LynInt(N), LynStr('stats'), Stats]);
    if not All then Result['jobId'] := LynInt(StrToInt64(Id));
    Exit;
  end;
  if All then N := LynQueueFlushFailed
  else N := Ord(LynQueueForget(StrToInt64(Id)));
  Result := LynObj([LynStr('ok'), LynBool(True), LynStr('removed'), LynInt(N), LynStr('stats'), Stats]);
end;

{ ---- activity ---- }

function Live: TLynVal;
var
  Kept, Channels, Events, R: TLynVal;
  I: SizeInt;
  Cut: Boolean;
begin
  Kept := LynLiveKept(50);
  Channels := LynArr;
  for I := 0 to Kept['channels'].Len - 1 do
    Channels.Push(LynObj([LynStr('name'), Kept['channels'].At[I], LynStr('pattern'), LynBool(False), LynStr('subscribers'), LynNull]));
  Events := LynArr;
  for I := 0 to Kept['events'].Len - 1 do
  begin
    R := Kept['events'].At[I];
    Events.Push(LynObj([LynStr('id'), R['id'], LynStr('channel'), R['channel'], LynStr('event'), LynNull, LynStr('payload'), LynStr(LynCutBytes(R.GetStr('payload', 'null'), 8192, Cut)),
      LynStr('createdAt'), R['at']]));
  end;
  Result := LynObj([LynStr('transport'), Kept['transport'], LynStr('scope'), Kept['scope'], LynStr('history'), LynStr('all'), LynStr('payloads'), LynBool(True), LynStr('error'), LynNull,
    LynStr('channels'), Channels, LynStr('events'), Events]);
end;

function LiveSend(const Body: TLynVal): TLynVal;
var
  Channel, Raw: AnsiString;
  V: TLynVal;
  Ok: Boolean;
begin
  Channel := Trim(Text_(Body, 'channel'));
  Raw := Text_(Body, 'payload');
  if Channel = '' then Refuse(400, 'A channel is required');
  if Length(Raw) > 65536 then Refuse(422, '"payload" is longer than 64 KiB');
  if (Pos(',', Channel) > 0) or (LynCountChars(Channel) > 200) then Refuse(422, 'The name of a channel has no comma and at most 200 characters');
  V := LynNull;
  if Trim(Raw) <> '' then
  begin
    Ok := False;
    try
      V := LynJsonDecode(Raw, Ok);
      if Ok then
      begin
        // (what can be read and not sent on: 1e400)
        Raw := V.ToJson;
        LynJsonDecode(Raw, Ok);
        Ok := Ok and (Pos('Inf', StringReplace(Raw, '"', '', [rfReplaceAll])) <> 1);
      end;
    except
      on E: Exception do Ok := False;
    end;
    if not Ok then Refuse(422, '"payload" isn''t valid JSON');
  end;
  try
    LynLivePublish(Channel, V);
  except
    on E: ELynRpcError do raise;
    on E: Exception do
    begin
      WriteLn(StdErr, 'Studio: an event wasn''t published: ', LynLogText(LynMaskSecrets(E.Message)));
      Refuse(500, 'The event wasn''t published: the server''s log says why');
    end;
  end;
  Result := LynObj([LynStr('ok'), LynBool(True), LynStr('registered'), LynBool(True)]);
end;

function CacheOf(const Cfg: TLynConfig): AnsiString;
begin
  Result := LynJoinPath(Cfg.RootDir, Cfg.CacheDir);
end;

function Schedules(const Cfg: TLynConfig): TLynVal;
var
  Tasks, Kept, T, Arr, Next, Running, Last, Mine: TLynVal;
  I: SizeInt;
  At: TDateTime;
begin
  Tasks := LynScheduleList;
  Kept := LynKeptRuns(CacheOf(Cfg));
  Arr := LynArr;
  for I := 0 to Tasks.Len - 1 do
  begin
    T := Tasks.At[I];
    Next := LynNull;
    if T['problem'].IsNull then
    begin
      At := LynCronNext(T.GetStr('expr'), Now);
      if At > 0 then Next := LynInt(DateTimeToUnix(At, False));
    end;
    Mine := Kept[T.GetStr('key')];
    Running := LynNull;
    if LynKeepsActivity then Running := LynBool(Mine.GetBool('running'));
    Last := Mine['last'];
    if Last.Kind = lvObj then Last['error'] := Masked(Last['error']);
    Arr.Push(LynObj([LynStr('id'), T['id'], LynStr('name'), T['name'], LynStr('description'), LynNull, LynStr('expression'), T['expr'], LynStr('timezone'), LynNull, LynStr('problem'), T['problem'],
      LynStr('nextRun'), Next, LynStr('running'), Running, LynStr('lastRun'), Last]));
  end;
  Result := LynObj([LynStr('scope'), LynStr(StrUtils.IfThen(LynKeepsActivity, 'shared', 'process')), LynStr('tasks'), Arr]);
end;

function RunNow(const Cfg: TLynConfig; const Body: TLynVal): TLynVal;
var
  Id, Status, Error_: AnsiString;
  Tasks, Ms: TLynVal;
  I: SizeInt;
  Took: Double;
begin
  Id := Text_(Body, 'id', True);
  if Id = '' then Refuse(400, 'An id is required');
  Tasks := LynScheduleList;
  for I := 0 to Tasks.Len - 1 do
    if Tasks.At[I].GetStr('id') = Id then
    begin
      LynRunTaskNow(Cfg, I, Id, Tasks.At[I].GetStr('key'), Status, Error_, Took);
      if (Status = 'failed') and (Error_ = '') then Error_ := 'The task failed';
      if Took < 0 then Ms := LynNull else Ms := LynFloat(RoundTo(Took, -2));
      Exit(LynObj([LynStr('ok'), LynBool((Status = 'ran') or (Status = 'running')), LynStr('status'), LynStr(Status), LynStr('durationMs'), Ms, LynStr('error'), OrNull(LynMaskMessage(Error_))]));
    end;
  Refuse(404, 'No task has this id');
end;

function Mails(const Cfg: TLynConfig): TLynVal;
var
  All, Arr, M: TLynVal;
  I: SizeInt;
begin
  All := LynKeptMails(CacheOf(Cfg));
  Arr := LynArr;
  for I := 0 to Min(50, All.Len) - 1 do
  begin
    M := All.At[I];
    Arr.Push(LynObj([LynStr('id'), M['id'], LynStr('sentAt'), M['sentAt'], LynStr('to'), M['to'], LynStr('recipients'), M['recipients'], LynStr('subject'), M['subject'],
      LynStr('transport'), M['transport'], LynStr('status'), M['status'], LynStr('error'), M['error']]));
  end;
  Result := LynObj([LynStr('scope'), LynStr('shared'), LynStr('messages'), Arr]);
end;

function OneMail(const Cfg: TLynConfig; const Id: AnsiString): TLynVal;
var
  All: TLynVal;
  I: SizeInt;
begin
  if Id = '' then Refuse(400, 'An id is required');
  All := LynKeptMails(CacheOf(Cfg));
  for I := 0 to All.Len - 1 do
    if All.At[I].GetStr('id') = Id then Exit(All.At[I]);
  Refuse(404, 'This mail is no longer kept');
end;

{ ---- cache and diagnostics ---- }

function Cache: TLynVal;
var
  All, Arr, Ends: TLynVal;
  I: SizeInt;
begin
  All := LynCacheEntries;
  Arr := LynArr;
  for I := 0 to Min(200, All.Len) - 1 do
  begin
    Ends := All.At[I]['expiresAt'];
    if Ends.AsInt <= 0 then Ends := LynNull;
    Arr.Push(LynObj([LynStr('key'), All.At[I]['key'], LynStr('bytes'), All.At[I]['bytes'], LynStr('expiresAt'), Ends]));
  end;
  Result := LynObj([LynStr('store'), LynStr('memory'), LynStr('listed'), LynBool(True), LynStr('entries'), Arr, LynStr('now'), LynInt(UnixNow), LynStr('error'), LynNull]);
end;

function Diagnostics(const Cfg: TLynConfig): TLynVal;
var
  Chk: TLynCheckResult;
  Problems, Rows, Row, Errors, Old: TLynVal;
  I, J: SizeInt;
  F, Name: AnsiString;

  function Shown(const Path: AnsiString): AnsiString;
  begin
    Result := Path;
    if Copy(Path, 1, Length(Cfg.RootDir) + 1) = Cfg.RootDir + '/' then Result := Copy(Path, Length(Cfg.RootDir) + 2, Length(Path));
  end;

  procedure AddRow(const FileName: AnsiString);
  begin
    Rows.Push(LynObj([LynStr('file'), LynStr(FileName), LynStr('errors'), LynInt(0), LynStr('warnings'), LynInt(0)]));
  end;

  function RowOf(const FileName: AnsiString): TLynVal;
  var
    N: SizeInt;
  begin
    for N := 0 to Rows.Len - 1 do
      if Rows.At[N].GetStr('file') = FileName then Exit(Rows.At[N]);
    AddRow(FileName);
    Result := Rows.At[Rows.Len - 1];
  end;

begin
  Chk := LynCheckProject(Cfg.RootDir, False);
  Errors := Chk.Errors;
  // What only the Pascal compiler sees, from the last time lynpa dev ran it
  F := LynJoinPath(CacheOf(Cfg), 'last-compile.json');
  if (Errors.Len = 0) and FileExists(F) then
  begin
    Old := LynJsonDecode(LynReadFileText(F))['errors'];
    if Old.Kind = lvArr then Errors := Old;
  end;
  Problems := LynArr;
  Rows := LynArr;
  for Name in LynSourceFiles(Cfg) do AddRow(Shown(Name));
  for I := 0 to Errors.Len - 1 do
  begin
    F := Shown(Errors.At[I].GetStr('file'));
    Problems.Push(LynObj([LynStr('message'), LynStr(LynMaskMessage(Errors.At[I].GetStr('message'))), LynStr('file'), LynStr(F), LynStr('line'), LynInt(Max(1, Errors.At[I].GetInt('line', 1))),
      LynStr('column'), LynInt(1), LynStr('severity'), LynStr('error')]));
    Row := RowOf(F);
    Row['errors'] := LynInt(Row.GetInt('errors') + 1);
  end;
  // Most errors first; they are by name already
  Old := LynArr;
  for I := Errors.Len downto 0 do
    for J := 0 to Rows.Len - 1 do
      if Rows.At[J].GetInt('errors') = I then Old.Push(Rows.At[J]);
  Result := LynObj([LynStr('files'), LynInt(Chk.FileCount), LynStr('checked'), Old, LynStr('problems'), Problems]);
end;

{ ---- the API ---- }

{ Everything that changes something, and what holds what the app sent to people: from Studio's own page only }
function StudioCall(const Req: TLynRequest): AnsiString;
var
  Site: AnsiString;
begin
  Site := LynHeaderGet(Req, 'sec-fetch-site');
  if LynHeaderGet(Req, 'x-lyn-studio') <> '1' then Exit('The header X-Lyn-Studio: 1 is missing');
  if (Site <> '') and (Site <> 'same-origin') and (Site <> 'none') then Exit('The request comes from another site');
  Result := LynToolElsewhere(Req, True);
end;

function GuardOf(const Action: AnsiString; out Known: Boolean): TGuard;
const
  READS: array[0..19] of AnsiString = ('overview', 'routes', 'graph', 'services', 'middlewares', 'impersonation', 'db/tables', 'db/rows', 'migrations', 'queue', 'schedules', 'cache', 'profiler', 'ui/catalog',
    'diagnostics', '', '', '', '', '');
  CALLS: array[0..4] of AnsiString = ('live', 'mail', 'mail/message', 'ui/remote', 'ui/remote/preview');
  CHANGES: array[0..19] of AnsiString = ('impersonation/start', 'impersonation/stop', 'env/reveal', 'db/query', 'migrations/run', 'migrations/rollback', 'queue/work', 'queue/retry', 'queue/forget', 'live/send',
    'schedules/run', 'mail/clear', 'cache/forget', 'cache/flush', 'profiler/clear', 'ui/add', 'ui/crud', 'ui/export', 'ui/install', 'ui/remote/install');
begin
  Known := (Action <> '') and (AnsiIndexStr(Action, READS) >= 0);
  Result := guRead;
  if Known then Exit;
  Result := guCall;
  Known := AnsiIndexStr(Action, CALLS) >= 0;
  if Known then Exit;
  Result := guMutation;
  Known := AnsiIndexStr(Action, CHANGES) >= 0;
  if Known then Exit;
  Result := guFrame;
  Known := Action = 'ui/remote/demo';
end;

function Answer(const Action: AnsiString; const Req: TLynRequest; const Cfg: TLynConfig; const Body: TLynVal): TLynVal;
var
  Made: AnsiString;
  Id, Email, Name: AnsiString;
  Who, Row: TLynVal;
  Names: TStringArray;
begin
  case Action of
    'overview': Result := Overview(Cfg);
    'routes': Result := Routes;
    'graph': Result := Graph(Cfg);
    'services': Result := Services;
    'middlewares': Result := Middlewares;
    'impersonation':
      begin
        Result := WhoNow;
        Result['accounts'] := LynArr;
        if LynDbInstance.IsOpen then Result['accounts'] := LynAuthListAccounts(50);
      end;
    'impersonation/start':
      begin
        Id := Text_(Body, 'id', True);
        Email := Trim(Text_(Body, 'email'));
        if (Id = '') and (Email = '') then Refuse(400, 'An id or an email is required');
        Who := LynNull;
        if Id <> '' then Who := LynAuthFindAccount(Id)
        else if LynDbInstance.IsOpen and (LynAccountsTable <> '') then
        begin
          Row := LynDbInstance.QueryOne('SELECT id FROM ' + LynQuoteName(LynAccountsTable) + ' WHERE LOWER(email) = LOWER(?)', [LynStr(Email)]);
          if not Row.IsNull then Who := LynAuthFindAccount(Row.GetStr('id'));
        end;
        if Who.IsNull then Refuse(404, 'No account has this ' + StrUtils.IfThen(Id <> '', 'id', 'email'));
        if Who['role'].IsNull then Who['role'] := LynStr('member');
        if not LynAuthQuick(Req, Cfg, Who, Name) then Refuse(403, 'Signing in without a password is off: ' + Name);
        Result := WhoNow;
        Result['ok'] := LynBool(True);
      end;
    'impersonation/stop':
      begin
        LynAuthStopImpersonating;
        Result := WhoNow;
        Result['ok'] := LynBool(True);
      end;
    'env/reveal':
      begin
        Name := Text_(Body, 'key');
        Row := LynEnvAll;
        if not Row.Has(Name) then Refuse(404, '.env has no such variable');
        Result := LynObj([LynStr('key'), LynStr(Name), LynStr('value'), LynStr(LynValidUtf8(Row.GetStr(Name)))]);
      end;
    'db/tables':
      begin
        OneConnection(Asked(Req, 'connection'));
        Result := DbTables;
      end;
    'db/rows':
      begin
        OneConnection(Asked(Req, 'connection'));
        Result := DbRows(Req);
      end;
    'db/query':
      begin
        OneConnection(Text_(Body, 'connection'));
        Result := DbQuery_(Body);
      end;
    'migrations':
      begin
        OneConnection(Asked(Req, 'connection'));
        Result := Migrations(Cfg);
      end;
    'migrations/run', 'migrations/rollback':
      begin
        OneConnection(Text_(Body, 'connection'));
        NeedsDb;
        Result := LynObj([LynStr('ok'), LynBool(True)]);
        if Action = 'migrations/run' then
        begin
          Names := LynMigrateRun(LynDbInstance, LynMigrations);
          Result['applied'] := LynVal(Names);
        end
        else
        begin
          Names := LynMigrateRollback(LynDbInstance, LynMigrations);
          Result['rolledBack'] := LynVal(Names);
        end;
        Result['migrations'] := MigrationRows;
      end;
    'queue': Result := Queue;
    'queue/work', 'queue/retry', 'queue/forget': Result := QueueChange(Copy(Action, 7, 10), Body);
    'live': Result := Live;
    'live/send': Result := LiveSend(Body);
    'schedules': Result := Schedules(Cfg);
    'schedules/run': Result := RunNow(Cfg, Body);
    'mail': Result := Mails(Cfg);
    'mail/message': Result := OneMail(Cfg, Asked(Req, 'id'));
    'mail/clear':
      begin
        LynClearMails(CacheOf(Cfg));
        Result := LynObj([LynStr('ok'), LynBool(True)]);
      end;
    'cache': Result := Cache;
    'cache/forget':
      begin
        Name := Text_(Body, 'key');
        if Name = '' then Refuse(422, 'A key is required');
        LynCacheForget(Name);
        Result := LynObj([LynStr('ok'), LynBool(True)]);
      end;
    'cache/flush':
      begin
        LynCacheClear;
        Result := LynObj([LynStr('ok'), LynBool(True)]);
      end;
    'profiler': Result := LynObj([LynStr('entries'), LynProfilerEntries]);
    'profiler/clear':
      begin
        LynProfilerClear;
        Result := LynObj([LynStr('ok'), LynBool(True)]);
      end;
    'diagnostics': Result := Diagnostics(Cfg);
    'ui/catalog': Result := LynUiCatalog(Cfg);
    'ui/remote': Result := LynUiRemote(Cfg, Trim(Asked(Req, 'repo')), Trim(Asked(Req, 'branch')), Asked(Req, 'refresh') = '1');
    'ui/remote/preview': Result := LynUiRemotePreview(Trim(Asked(Req, 'file')), Trim(Asked(Req, 'repo')), Trim(Asked(Req, 'branch')));
    'ui/remote/install': Result := LynUiRemoteInstall(Cfg, Trim(Text_(Body, 'file')), Trim(Text_(Body, 'repo')), Trim(Text_(Body, 'branch')), Trim(Text_(Body, 'commit')), Flag(Body, 'force'));
    'ui/add': Result := LynUiAdd(Cfg, Trim(Text_(Body, 'name')), Flag(Body, 'force'));
    'ui/crud': Result := LynUiCrud(Cfg, Text_(Body, 'model'), Text_(Body, 'fields'), Flag(Body, 'virtual'), Flag(Body, 'auth'), Flag(Body, 'public'), Flag(Body, 'force'), Made);
    'ui/export': Result := LynUiExport(Cfg, Trim(Text_(Body, 'file')), Trim(Text_(Body, 'name')), Trim(Text_(Body, 'version')), Trim(Text_(Body, 'author')), Trim(Text_(Body, 'description')));
    'ui/install': Result := LynUiInstall(Cfg, Text_(Body, 'bundle'), Flag(Body, 'force'));
  else
    Refuse(404, 'Unknown studio endpoint');
  end;
end;

{ A component's demo is code from the internet. A compiled program can't be told what it may not do, so there is none }
function Demo(const Req: TLynRequest): TLynResponse;
begin
  if (Asked(Req, 'file') = '') or (Asked(Req, 'demo') = '') then Exit(LynResText('The parameters file and demo are required', 400));
  Result := LynResText('Lyn Pascal doesn''t run the demos of remote components: read the source, and install it to try it.', 500);
end;

function LynHandleStudio(const Req: TLynRequest; const Cfg: TLynConfig): TLynResponse;
var
  Action, Why: AnsiString;
  Named, Known: Boolean;
  Body: TLynVal;
  Guard: TGuard;
begin
  // Only while developing; in production there is nothing here
  if LynConfigIsProd(Cfg) or not Cfg.StudioEnabled then Exit(LynResText('Not Found', 404));
  if not LynToolHost(Req, 'LYN_STUDIO_HOSTS', Named) then
    Exit(ErrJson('Lyn Studio does not answer to Host "' + LynCutText(LynValidUtf8(LynHeaderGet(Req, 'host')), 200) + '". Add the name to LYN_STUDIO_HOSTS if it is yours', 403));
  Why := LynToolElsewhere(Req, False);
  if Why <> '' then Exit(ErrJson(Why, 403));
  if not LynIsDevVisitor(Req, Cfg, Why) then Exit(ErrJson('Lyn Studio is only for this computer: ' + Why, 403));
  LynActivityRenew(CacheOf(Cfg));

  if (Req.Path = BASE) or (Req.Path = BASE + '/') then
  begin
    if (Req.Method <> 'GET') and (Req.Method <> 'HEAD') then
    begin
      Result := ErrJson('Method Not Allowed', 405);
      LynResSetHeader(Result, 'Allow', 'GET, HEAD');
      Exit;
    end;
    Exit(LynResHtml(LynToolPage('studio.html', ['__STUDIO_GRAPH_JS__'], [LynLoadRuntimeAsset('studio-graph.js')])));
  end;
  if Copy(Req.Path, 1, Length(BASE) + 5) <> BASE + '/api/' then Exit(ErrJson('Not Found', 404));
  Action := Copy(Req.Path, Length(BASE) + 6, Length(Req.Path));

  try
    Guard := GuardOf(Action, Known);
    if not Known then Exit(ErrJson('Unknown studio endpoint', 404));
    if Guard = guFrame then
    begin
      if (LynHeaderGet(Req, 'sec-fetch-site') <> 'same-origin') or (LynToolElsewhere(Req, True) <> '') then Exit(LynResText('Only Lyn Studio''s own page may show this', 403));
      Exit(Demo(Req));
    end;
    if (Guard = guMutation) and (Req.Method <> 'POST') then
    begin
      Result := ErrJson('Method Not Allowed', 405);
      LynResSetHeader(Result, 'Allow', 'POST');
      Exit;
    end;
    if Guard <> guRead then
    begin
      Why := StudioCall(Req);
      if Why <> '' then Exit(ErrJson(Why, 403));
    end;
    Body := LynObj;
    if Guard = guMutation then
    begin
      if Trim(Req.BodyRaw) <> '' then Body := LynJsonDecode(Req.BodyRaw, Known);
      if not Known or (Body.Kind <> lvObj) then Exit(ErrJson('Send a JSON object', 400));
    end;
    Result := LynResJson(Answer(Action, Req, Cfg, Body));
  except
    on E: ELynRpcError do Result := ErrJson(E.Message, E.StatusCode);
    on E: Exception do
    begin
      LynDbInstance.EndRequest;
      WriteLn(StdErr, 'Studio: ', Action, ': ', LynLogText(LynMaskSecrets(E.Message)));
      Result := ErrJson(E.Message, 500);
    end;
  end;
end;

end.
