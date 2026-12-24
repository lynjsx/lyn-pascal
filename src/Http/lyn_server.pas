unit lyn_server;

{$mode objfpc}{$H+}

{ The app as a program: what it answers to a request, the HTTP server, and its commands (LynRunApp). }

interface

uses
  SysUtils, Classes, StrUtils, DateUtils, Math, Sockets, BaseUnix,
  lyn_types, lyn_config, lyn_html, lyn_state, lyn_visitor, lyn_http, lyn_auth, lyn_db, lyn_batteries,
  lyn_crypto, lyn_runtime, lyn_mask, lyn_activity, lyn_profiler, lyn_runnow, lyn_where, lyn_studio, lyn_admin;

{ Never raises: an error becomes a response }
function LynHandleRequest(const Req: TLynRequest): TLynResponse;
{ Until SIGTERM or SIGINT }
procedure LynServeTcp(const Host: AnsiString; Port: Word);
{ A socket that listens there; raises when somebody else does }
function LynListenOn(const Host: AnsiString; Port: Word): cint;
{ The main program of every app. Root '': the folder of the program itself (lynpa build).
  Commands: serve (also without a name) [--host H] [--port P], migrate, migrate:rollback [N], migrate:status,
  queue:work [--once], schedule:run, schedule:work, --oneshot METHOD PATH; schedule:task ID FILE is Studio's Run now }
procedure LynRunApp(const Root, RuntimeDir: AnsiString; Boot, Reg: TProcedure);

implementation

const
  MAX_LINE = 8192;           // the request line
  MAX_HEAD = 32768;          // it and the headers
  MAX_HEADERS = 100;
  MAX_THREADS = 200;         // connections at a time
  HEAD_SECONDS = 15;         // for the whole head
  BODY_SECONDS = 120;        // for the whole body
  WAIT_SECONDS = 10;         // for the next piece of either
  MAX_BATCH = 100;           // calls in one request (runtime/server.js sends as many at most)
  MAX_CHANNELS = 50;

var
  GStopServer: Boolean = False;
  GRunning: LongInt = 0;
  GLogRequests: Boolean = False;

{ ---- answers ---- }

function ErrorJson(const Msg: AnsiString; Status: Integer): TLynResponse;
begin
  Result := LynResJson(LynObj([LynStr('ok'), LynBool(False), LynStr('error'), LynStr(Msg)]), Status);
end;

{ A plain page for an error that the app has no page for. Detail: only for who develops the app }
const
  WHERE_DETAILS = 'The details are in the terminal, and in a browser on the developer''s computer.';

function ErrorPage(Status: Integer; const Detail: AnsiString = ''): TLynResponse;
var
  Body: AnsiString;
begin
  Body := '<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>' +
    IntToStr(Status) + ' ' + LynStatusReason(Status) + '</title><style>body{font:16px/1.5 system-ui,sans-serif;margin:15vh auto;max-width:44rem;padding:0 1.5rem;color:#333}' +
    'pre{background:#1e293b;color:#fca5a5;padding:1rem;border-radius:8px;overflow:auto;white-space:pre-wrap}</style></head><body><h1>' +
    IntToStr(Status) + ' ' + LynStatusReason(Status) + '</h1>';
  if Detail <> '' then Body := Body + '<pre>' + LynEscapeHtml(Detail) + '</pre>'
  else if (Status = 500) and GLynConfig.AppDebug then Body := Body + '<p>' + WHERE_DETAILS + '</p>';
  Result := LynResHtml(Body + '</body></html>', Status);
end;

{ Who may read why something went wrong: a developer at this computer, while APP_DEBUG is on }
function ShowsDetail(const Req: TLynRequest): Boolean;
var
  Why: AnsiString;
begin
  Result := GLynConfig.AppDebug and LynIsDevVisitor(Req, GLynConfig, Why);
end;

{ To the terminal with all that is known; what the page of a developer at this computer shows of it }
function LogError(const Req: TLynRequest; E: Exception): AnsiString;
var
  Place: TLynPlace;
begin
  Place := Default(TLynPlace);
  if GLynConfig.AppDebug and not LynConfigIsProd(GLynConfig) then Place := LynErrorPlace(GLynConfig);
  WriteLn(StdErr, FormatDateTime('yyyy-mm-dd hh:nn:ss', Now), ' ', Req.Method, ' ', LynLogText(Req.Path, 200), ': ', E.ClassName, ': ', LynLogText(LynMaskSecrets(E.Message), 1000),
    IfThen(Place.FileName <> '', ' (' + LynLogText(Place.FileName) + ':' + IntToStr(Place.Line) + ')'));
  LynProfilerError(E.ClassName + ': ' + E.Message);
  Result := '';
  if not ShowsDetail(Req) then Exit;
  Result := E.ClassName + ': ' + LynMaskMessage(E.Message);
  if Place.FileName <> '' then Result := Result + #10 + Place.FileName + ':' + IntToStr(Place.Line) + #10#10 + LynMaskSecrets(Place.Source);
end;

{ ---- who may ---- }

{ '' when this visitor may; otherwise why not, with the status }
function Refusal(HasAuth: Boolean; const Role, Perm: AnsiString; out Status: Integer): AnsiString;
var
  User: TLynVal;
  Roles: TStringArray;
  I: SizeInt;
  Mine: AnsiString;
begin
  Result := '';
  Status := 200;
  if not HasAuth and (Role = '') and (Perm = '') then Exit;
  User := LynAuthUser;
  if User.IsNull then
  begin
    Status := 401;
    Exit('Authentication required');
  end;
  if Role <> '' then
  begin
    Mine := LowerCase(User.GetStr('role'));
    Status := 403;
    Roles := SplitString(StringReplace(LowerCase(Role), '|', ',', [rfReplaceAll]), ',');
    for I := 0 to High(Roles) do
      if (Mine <> '') and (Trim(Roles[I]) = Mine) then Status := 200;
    if Mine = 'admin' then Status := 200;
    if Status <> 200 then Exit('Not allowed');
  end;
  if (Perm <> '') and not is_allowed(Perm) then
  begin
    Status := 403;
    Exit('Not allowed');
  end;
end;

function TooMany(const Key: AnsiString; const Req: TLynRequest; Max, Per: Integer; out RetryAfter: Integer): Boolean;
begin
  RetryAfter := 0;
  Result := (Max > 0) and not LynRateLimitAllow(Key + ':' + LynIpKey(Req.RemoteIp), Max, Per, RetryAfter);
end;

{ ---- functions that the browser calls ---- }

function CallOne(const Req: TLynRequest; const Call: TLynVal; out Status, RetryAfter: Integer): TLynVal;

  function No(Code: Integer; const Msg: AnsiString): TLynVal;
  begin
    Status := Code;
    Result := LynObj([LynStr('ok'), LynBool(False), LynStr('error'), LynStr(Msg), LynStr('status'), LynInt(Code)]);
  end;

var
  Name, Why: AnsiString;
  Args, OutVal: TLynVal;
  I, N: SizeInt;
  Rpc: TLynRpcReg;
  Res: TLynResponse;
begin
  Status := 200;
  RetryAfter := 0;
  if (Call.Kind <> lvObj) or (Call['fn'].Kind <> lvStr) then Exit(No(400, 'The request names no function'));
  Name := Call['fn'].AsStr;
  Args := Call.Get('args', LynArr);
  if Args.IsNull then Args := LynArr;
  if not (Args.Kind in [lvArr, lvObj]) then Exit(No(400, 'The arguments must be a list'));
  N := -1;
  for I := 0 to High(GLynApp.Rpcs) do
    if (GLynApp.Rpcs[I].Name = Name) and not GLynApp.Rpcs[I].AdminOnly then N := I;
  if N < 0 then Exit(No(404, 'There is no such function'));
  Rpc := GLynApp.Rpcs[N];
  if Args.Kind = lvObj then
  begin
    // By name, as the Admin Console sends them; one that isn't there gets the function's own default
    OutVal := LynArr;
    for I := 0 to High(Rpc.ParamNames) do OutVal.Push(Args[Rpc.ParamNames[I]]);
    for I := 0 to Args.Len - 1 do
      if AnsiIndexStr(LynPairAt(Args, I).Key, Rpc.ParamNames) < 0 then Exit(No(422, Rpc.Name + ' has no argument "' + LynCutText(LynPairAt(Args, I).Key, 100) + '"'));
    Args := OutVal;
  end;
  LynProfilerRpc(Rpc.Name, Args, Rpc.ParamNames);
  // The compiler asks for this already; a function that was registered by hand is held to it here
  if not Rpc.IsPublic and not Rpc.HasAuth and (Rpc.PermKey = '') then Exit(No(403, 'Nobody may call this function: it needs @Public, @Auth or @Permission'));
  if TooMany('rpc:' + Rpc.Name, Req, Rpc.RateLimitMax, Rpc.RateLimitPer, RetryAfter) then Exit(No(429, 'Too many requests'));
  Why := Refusal(Rpc.HasAuth, Rpc.AuthRole, Rpc.PermKey, Status);
  if Why <> '' then Exit(No(Status, Why));
  if Args.Len > Length(Rpc.ParamNames) then Exit(No(422, 'Too many arguments'));
  try
    if Rpc.MiddlewareName <> '' then
    begin
      Res := LynResMake(403, 'application/json; charset=utf-8', '');
      if not LynFindMiddleware(Rpc.MiddlewareName)(Req, Res) then Exit(No(IfThen(Res.StatusCode >= 400, Res.StatusCode, 403), 'Not allowed'));
    end;
    OutVal := Rpc.Handler(Args);
    Result := LynObj([LynStr('ok'), LynBool(True), LynStr('result'), OutVal]);
  except
    on E: ELynRpcError do
    begin
      Result := No(E.StatusCode, E.Message);
      if not E.Details.IsNull then
      begin
        Result['data'] := E.Details;
        // (what is wrong with each field)
        if (E.StatusCode = 422) and (E.Details.Kind = lvObj) then Result['errors'] := E.Details;
      end;
    end;
    on E: ELynNotFound do Result := No(404, E.Message);
    on E: Exception do
    begin
      Why := LogError(Req, E);
      if Why <> '' then Result := No(500, Rpc.Name + '(): ' + Why)
      else Result := No(500, 'Something went wrong on the server' + IfThen(GLynConfig.AppDebug, '. ' + WHERE_DETAILS));
    end;
  end;
  LynDbInstance.EndRequest;
end;

function HandleRpc(const Req: TLynRequest): TLynResponse;
var
  Why, CT: AnsiString;
  Batch, Results, One: TLynVal;
  I: SizeInt;
  Status, RetryAfter: Integer;
begin
  if Req.Method <> 'POST' then
  begin
    Result := ErrorJson('Method not allowed', 405);
    LynResSetHeader(Result, 'Allow', 'POST');
    Exit;
  end;
  // No other site can send all of this from a visitor's browser: a form can't have this type nor this header, and
  // fetch() would have to ask first (CORS)
  CT := LowerCase(Trim(Copy(LynHeaderGet(Req, 'content-type') + ';', 1, Pos(';', LynHeaderGet(Req, 'content-type') + ';') - 1)));
  if CT <> 'application/json' then Exit(ErrorJson('The request must be application/json', 415));
  if LynHeaderGet(Req, 'x-lyn-rpc') <> '1' then Exit(ErrorJson('The header X-Lyn-Rpc is missing', 403));
  Why := LynFromElsewhere(Req, GLynConfig);
  if Why <> '' then Exit(ErrorJson(Why, 403));
  if Req.BodyError <> '' then Exit(ErrorJson(Req.BodyError, 400));
  if Req.BodyJson.Kind <> lvObj then Exit(ErrorJson('The request must be an object', 400));

  if Req.BodyJson.Has('batch') then
  begin
    Batch := Req.BodyJson['batch'];
    if (Batch.Kind <> lvArr) or (Batch.Len = 0) or (Batch.Len > MAX_BATCH) then
      Exit(ErrorJson('A batch has 1 to ' + IntToStr(MAX_BATCH) + ' calls', 400));
    Results := LynArr;
    for I := 0 to Batch.Len - 1 do Results.Push(CallOne(Req, Batch.At[I], Status, RetryAfter));
    Exit(LynResJson(LynObj([LynStr('ok'), LynBool(True), LynStr('results'), Results])));
  end;
  One := CallOne(Req, Req.BodyJson, Status, RetryAfter);
  Result := LynResJson(One, Status);
  if RetryAfter > 0 then LynResSetHeader(Result, 'Retry-After', IntToStr(RetryAfter));
end;

{ ---- /_lyn/ ---- }

function HandleLive(const Req: TLynRequest): TLynResponse;
var
  Asked, Names, Allowed: TStringArray;
  Channel, Tag: AnsiString;
  Events: TLynVal;
  I, J: SizeInt;
begin
  if Req.Method <> 'GET' then
  begin
    Result := ErrorJson('Method not allowed', 405);
    LynResSetHeader(Result, 'Allow', 'GET');
    Exit;
  end;
  // Only channels that a page of this visitor listens to: the page knows them by a signed name
  Asked := SplitString(Req.Query.GetStr('channels'), ',');
  Allowed := nil;
  Names := nil;
  if Length(Asked) <= MAX_CHANNELS then
    for I := 0 to High(Asked) do
      if LynVerifySignedValue(Asked[I], GLynConfig.AppKey, Channel, LynLivePurpose) then
      begin
        SetLength(Allowed, Length(Allowed) + 1);
        Allowed[High(Allowed)] := Channel;
        SetLength(Names, Length(Allowed));
        Names[High(Names)] := Asked[I];
      end;
  if Length(Allowed) = 0 then Exit(ErrorJson('No channel that this page may listen to', 403));
  Result := LynResMake;
  Events := LynLiveSince(Allowed, Req.Query.GetInt('since', 0));
  for I := 0 to Events['events'].Len - 1 do
    for J := 0 to High(Allowed) do
      if Events['events'].At[I].GetStr('channel') = Allowed[J] then
      begin
        Events['events'].At[I]['channel'] := LynStr(Names[J]);
        Break;
      end;
  Result := LynResJson(Events);
  Tag := '"' + Copy(LynSha256Hex(Result.Body), 1, 32) + '"';
  if LynHeaderGet(Req, 'if-none-match') = Tag then Result := LynResMake(304, '', '');
  LynResSetHeader(Result, 'ETag', Tag);
end;

function HandleHot(const Req: TLynRequest): TLynResponse;
var
  Why: AnsiString;
begin
  if (LynEnv('LYN_DEV', '') <> '1') or not LynIsDevVisitor(Req, GLynConfig, Why) or (LynFromElsewhere(Req, GLynConfig) <> '') then Exit(ErrorPage(404));
  if Pos('text/event-stream', LynHeaderGet(Req, 'accept')) > 0 then
    // (the browser then asks twice a second)
    Exit(LynResMake(200, 'text/event-stream', 'event: poll'#10'data: 1'#10#10));
  Result := LynResJson(LynHotFingerprint);
end;

function HandleAsset(const Req: TLynRequest): TLynResponse;
var
  Rel, Content, Tag: AnsiString;
begin
  Rel := Copy(Req.Path, Length('/_lyn/assets/') + 1, Length(Req.Path));
  // The scripts and nothing else: admin.html and studio.html have their own addresses
  if (LowerCase(ExtractFileExt(Rel)) <> '.js') or (Pos('/', Rel) > 0) or (Rel = 'studio-graph.js') then Exit(ErrorPage(404));
  Content := LynLoadRuntimeAsset(Rel);
  if Content = '' then Exit(ErrorPage(404));
  Tag := '"' + Copy(LynSha256Hex(Content), 1, 32) + '"';
  if LynHeaderGet(Req, 'if-none-match') = Tag then Result := LynResMake(304, '', '')
  else Result := LynResMake(200, LynMimeOfName(Rel), Content);
  LynResSetHeader(Result, 'ETag', Tag);
  LynResSetHeader(Result, 'Cache-Control', 'public, max-age=3600');
end;

{ ---- pages ---- }

{ Whether a page in PageDir is inside the layout's folder: 'ui/Admin' isn't in 'ui/Ad' }
function InFolder(const Folder, PageDir: AnsiString): Boolean;
begin
  Result := (Folder = '') or (Folder = PageDir) or (Copy(PageDir, 1, Length(Folder) + 1) = Folder + '/');
end;

function WrapWithLayouts(const PageDir: AnsiString; const Inner: TLynNode): TLynNode;
var
  I, Depth: SizeInt;
  Deepest: SizeInt;
begin
  Result := Inner;
  GPageState.Layouts := '';
  Deepest := 0;
  for I := 0 to High(GLynApp.Layouts) do Deepest := Max(Deepest, Length(GLynApp.Layouts[I].SourceDir));
  // The nearest folder's layout is the innermost
  for Depth := Deepest downto 0 do
    for I := High(GLynApp.Layouts) downto 0 do
      if (Length(GLynApp.Layouts[I].SourceDir) = Depth) and InFolder(GLynApp.Layouts[I].SourceDir, PageDir) then
      begin
        Result := GLynApp.Layouts[I].RenderFn(LynObj([
          LynStr('children'), LynRaw('<lyn-slot data-pe-slot="' + LynEscapeHtml(GLynApp.Layouts[I].CompName) + '">' + Result.Html + '</lyn-slot>'),
          LynStr('title'), LynStr(LynPageGetTitle)
        ]));
        GPageState.Layouts := GLynApp.Layouts[I].CompName + IfThen(GPageState.Layouts <> '', ',' + GPageState.Layouts, '');
      end;
end;

function NotFoundPage(const Req: TLynRequest): TLynResponse;
begin
  if not GLynApp.HasNotFound then Exit(ErrorPage(404));
  LynPageReset(Req.Path);
  GPageState.StatusCode := 404;
  Result := LynResHtml(LynRenderDocument(WrapWithLayouts('', GLynApp.NotFoundFn(LynObj)).Html, Req, GLynConfig), 404);
end;

{ The page or route for a path; -1: none. Of several the most precise pattern }
function FindPage(const Path: AnsiString; out Params: TLynVal): SizeInt;
var
  I: SizeInt;
  P: TLynVal;
begin
  Result := -1;
  Params := LynObj;
  for I := 0 to High(GLynApp.Pages) do
    if LynMatchRoutePattern(GLynApp.Pages[I].Pattern, Path, P) and
      ((Result < 0) or (LynRouteRank(GLynApp.Pages[I].Pattern) < LynRouteRank(GLynApp.Pages[Result].Pattern))) then
    begin
      Result := I;
      Params := P;
    end;
end;

function FindRoute(const Method, Path: AnsiString; out Params: TLynVal; out Methods: AnsiString): SizeInt;
var
  I: SizeInt;
  P: TLynVal;
  M: AnsiString;
begin
  Result := -1;
  Params := LynObj;
  Methods := '';
  for I := 0 to High(GLynApp.ApiRoutes) do
    if LynMatchRoutePattern(GLynApp.ApiRoutes[I].Pattern, Path, P) then
    begin
      M := GLynApp.ApiRoutes[I].Method;
      if (M <> '*') and (M <> 'ANY') and (M <> Method) and not ((M = 'GET') and (Method = 'HEAD')) then
      begin
        if Pos(M, Methods) = 0 then Methods := Methods + IfThen(Methods <> '', ', ', '') + IfThen(M = 'GET', 'GET, HEAD', M);
        Continue;
      end;
      if (Result < 0) or (LynRouteRank(GLynApp.ApiRoutes[I].Pattern) < LynRouteRank(GLynApp.ApiRoutes[Result].Pattern)) then
      begin
        Result := I;
        Params := P;
      end;
    end;
end;

function Reads(const Method: AnsiString): Boolean;
begin
  Result := (Method = 'GET') or (Method = 'HEAD') or (Method = 'OPTIONS');
end;

function AnswerRoute(const Route: TLynApiRoute; const Req: TLynRequest): TLynResponse;
var
  Why: AnsiString;
  Status, RetryAfter: Integer;
begin
  if TooMany('route:' + Route.Name, Req, Route.RateLimitMax, Route.RateLimitPer, RetryAfter) then
  begin
    Result := ErrorJson('Too many requests', 429);
    LynResSetHeader(Result, 'Retry-After', IntToStr(RetryAfter));
    Exit;
  end;
  if not Reads(Req.Method) then
  begin
    Why := LynFromElsewhere(Req, GLynConfig);
    if Why <> '' then Exit(ErrorJson(Why, 403));
  end;
  Why := Refusal(Route.HasAuth, Route.AuthRole, Route.PermKey, Status);
  if Why <> '' then Exit(ErrorJson(Why, Status));
  if Req.BodyError <> '' then Exit(ErrorJson(Req.BodyError, 400));
  if Route.MiddlewareName <> '' then
  begin
    Result := ErrorJson('Not allowed', 403);
    if not LynFindMiddleware(Route.MiddlewareName)(Req, Result) then Exit;
  end;
  Result := Route.Handler(Req);
  if Result.StatusCode = 0 then raise Exception.Create(Route.Name + ' gave no response');
end;

function AnswerPage(const Page: TLynPageRoute; const Req: TLynRequest): TLynResponse;
var
  Why: AnsiString;
  Status, RetryAfter: Integer;
  Inner: TLynNode;
  P: TLynVal;
begin
  if not Reads(Req.Method) then
  begin
    Result := ErrorPage(405);
    LynResSetHeader(Result, 'Allow', 'GET, HEAD');
    Exit;
  end;
  if TooMany('page:' + Page.CompName, Req, Page.RateLimitMax, Page.RateLimitPer, RetryAfter) then
  begin
    Result := ErrorPage(429);
    LynResSetHeader(Result, 'Retry-After', IntToStr(RetryAfter));
    Exit;
  end;
  Why := Refusal(Page.HasAuth, Page.AuthRole, Page.PermKey, Status);
  if (Status = 401) and (Req.Path <> '/login') and (FindPage('/login', P) >= 0) then Exit(LynResRedirect('/login', 302));
  if Why <> '' then Exit(ErrorPage(Status));
  if Page.MiddlewareName <> '' then
  begin
    Result := ErrorPage(403);
    if not LynFindMiddleware(Page.MiddlewareName)(Req, Result) then Exit;
  end;
  // (what the address says wins over what stands behind the ?)
  Inner := Page.RenderFn(LynMerge(Req.Query, Req.Params));
  Result := LynResHtml(LynRenderDocument(WrapWithLayouts(Page.SourceDir, Inner).Html, Req, GLynConfig), GPageState.StatusCode);
  LynResSetHeader(Result, 'Vary', 'X-Lyn-Navigate');
end;

procedure SetToolHeaders(var Res: TLynResponse);
begin
  // The pages of Studio and Admin have their scripts and handlers in the markup
  LynResSetHeader(Res, 'Cache-Control', 'no-store');
  LynResSetHeader(Res, 'X-Content-Type-Options', 'nosniff');
  LynResSetHeader(Res, 'X-Frame-Options', 'DENY');
  LynResSetHeader(Res, 'Referrer-Policy', 'no-referrer');
  LynResSetHeader(Res, 'Cross-Origin-Resource-Policy', 'same-origin');
  LynResSetHeader(Res, 'Content-Security-Policy',
    'default-src ''self''; script-src ''self'' ''unsafe-inline''; style-src ''self'' ''unsafe-inline''; img-src ''self'' data: https:; ' +
    'object-src ''none''; form-action ''self''; frame-src ''self''; frame-ancestors ''none''; base-uri ''none''');
end;

function InTree(const Path, Root: AnsiString): Boolean;
begin
  Result := (Path = Root) or (Copy(Path, 1, Length(Root) + 1) = Root + '/');
end;

function LynHandleRequest(const Req: TLynRequest): TLynResponse;
var
  T0: Double;
  I, PageNo, RouteNo: SizeInt;
  RouteParams, PageParams: TLynVal;
  PubDir, Full, Methods, Err: AnsiString;
  R: TLynRequest;
begin
  T0 := LynClockMs;
  R := Req;
  GCurrentRequest := R;
  LynProfilerBegin;
  SetLength(GResponseCookies, 0);
  GResponseExtraHeaders := LynObj;
  LynSessionReset;
  Result := Default(TLynResponse);
  try
    try
      LynPageReset(R.Path);
      if Copy(R.Path, 1, 13) = '/_lyn/assets/' then Result := HandleAsset(R)
      else if R.Path = '/_lyn/hmr' then Result := HandleHot(R)
      else if R.Path = '/_lyn/health' then Result := LynResJson(LynObj([LynStr('ok'), LynBool(True)]))
      else
      begin
        RouteNo := FindRoute(R.Method, R.Path, RouteParams, Methods);
        PageNo := FindPage(R.Path, PageParams);
        PubDir := LynJoinPath(GLynConfig.RootDir, GLynConfig.PublicDir);
        // (a page /[name] doesn't take /style.css away)
        if ((RouteNo < 0) or (RouteParams.Len > 0)) and ((PageNo < 0) or (PageParams.Len > 0)) and ((R.Method = 'GET') or (R.Method = 'HEAD')) and not InTree(R.Path, '/_lyn') and
          LynResolveSafePath(PubDir, R.Path, Full) and FileExists(Full) and not DirectoryExists(Full) then
          Result := LynResFile(PubDir, R.Path, True)
        else
        begin
          if (R.Path = '/_lyn/rpc') or (R.Path = '/_lyn/call') then
          begin
            if R.Method = 'OPTIONS' then Result := LynResMake(204, '', '') else Result := HandleRpc(R);
          end
          else if R.Path = '/_lyn/live' then Result := HandleLive(R)
          else if InTree(R.Path, '/_lyn/studio') then Result := LynHandleStudio(R, GLynConfig)
          else if InTree(R.Path, '/_lyn/admin') then Result := LynHandleAdmin(R, GLynConfig)
          else if InTree(R.Path, '/_lyn') then Result := ErrorPage(404)
          else if RouteNo >= 0 then
          begin
            R.Params := RouteParams;
            GCurrentRequest := R;
            LynProfilerRoute('endpoint', GLynApp.ApiRoutes[RouteNo].Pattern, GLynApp.ApiRoutes[RouteNo].Name, RouteParams);
            Result := AnswerRoute(GLynApp.ApiRoutes[RouteNo], R);
          end
          else if (R.Method = 'OPTIONS') and ((PageNo >= 0) or (Methods <> '')) then
          begin
            Result := LynResMake(204, '', '');
            LynResSetHeader(Result, 'Allow', IfThen(PageNo >= 0, 'GET, HEAD', Methods));
          end
          else if PageNo >= 0 then
          begin
            Err := LynDevError;
            if (Err <> '') and ShowsDetail(R) then Result := ErrorPage(500, Err)
            else
            begin
              R.Params := PageParams;
              GCurrentRequest := R;
              LynProfilerRoute('page', GLynApp.Pages[PageNo].Pattern, GLynApp.Pages[PageNo].CompName, PageParams);
              Result := AnswerPage(GLynApp.Pages[PageNo], R);
            end;
          end
          else if Methods <> '' then
          begin
            Result := ErrorJson('Method not allowed', 405);
            LynResSetHeader(Result, 'Allow', Methods);
          end
          else Result := NotFoundPage(R);
        end;
      end;
    except
      on E: ELynRedirect do Result := LynResRedirect(E.Location, E.StatusCode);
      on E: ELynNotFound do Result := NotFoundPage(R);
      on E: ELynRpcError do
        if Copy(R.Path, 1, 6) = '/_lyn/' then Result := ErrorJson(E.Message, E.StatusCode)
        else
        begin
          Result := LynResJson(LynObj([LynStr('ok'), LynBool(False), LynStr('error'), LynStr(E.Message), LynStr('data'), E.Details]), E.StatusCode);
          if (E.StatusCode = 422) and (E.Details.Kind = lvObj) then
            Result := LynResJson(LynObj([LynStr('ok'), LynBool(False), LynStr('error'), LynStr(E.Message), LynStr('data'), E.Details, LynStr('errors'), E.Details]), 422);
          if FindPage(R.Path, PageParams) >= 0 then Result := ErrorPage(E.StatusCode, E.Message);
        end;
    end;
  except
    on E: Exception do
    begin
      Result := ErrorPage(500, LogError(R, E));
    end;
  end;

  try
    LynDbInstance.EndRequest;
    LynSessionSave;
    for I := 0 to High(GResponseCookies) do LynResAddCookie(Result, GResponseCookies[I]);
    for I := 0 to GResponseExtraHeaders.Len - 1 do
      LynResSetHeader(Result, LynPairAt(GResponseExtraHeaders, I).Key, LynPairAt(GResponseExtraHeaders, I).Val.AsStr);
    if InTree(R.Path, '/_lyn/studio') or InTree(R.Path, '/_lyn/admin') then SetToolHeaders(Result);
    // (a request that asked for nobody is the same for everybody)
    LynApplySecurityHeaders(Result, R, GLynConfig, LynSessionUsed and not InTree(R.Path, '/_lyn/studio') and not InTree(R.Path, '/_lyn/admin') and (LynAuthCheck or LynAdminSignedIn));
  except
    on E: Exception do
    begin
      LogError(R, E);
      Result := ErrorPage(500);
      LynApplySecurityHeaders(Result, R, GLynConfig, True);
    end;
  end;

  // (Studio's own, and what a page asks for by itself every few seconds)
  if InTree(R.Path, '/_lyn') and (R.Path <> '/_lyn/rpc') and (R.Path <> '/_lyn/call') then LynProfilerSkip;
  LynProfilerEnd(R, Result, LynClockMs - T0);
  if GLogRequests and (Copy(R.Path, 1, 6) <> '/_lyn/') then WriteLn(R.Method, ' ', LynLogText(R.Path, 200), ' ', Result.StatusCode, ' ', Round(LynClockMs - T0), ' ms');
end;

{ ---- the server ---- }

type
  EBadRequest = class(Exception)
    Status: Integer;
    constructor Create(AStatus: Integer; const Msg: AnsiString);
  end;

  TClientThread = class(TThread)
  private
    FSock: cint;
    FPeer: AnsiString;
    FData: RawByteString;     // received and not used yet
    procedure Receive(Until_: QWord);
    procedure Send(const Data: RawByteString);
    procedure Serve;
    function ReadRequest(out IsHead: Boolean): TLynRequest;
  protected
    procedure Execute; override;
  public
    constructor Create(ASock: cint; const APeer: AnsiString);
  end;

constructor EBadRequest.Create(AStatus: Integer; const Msg: AnsiString);
begin
  inherited Create(Msg);
  Status := AStatus;
end;

constructor TClientThread.Create(ASock: cint; const APeer: AnsiString);
begin
  FSock := ASock;
  FPeer := APeer;
  FreeOnTerminate := True;
  inherited Create(False);
end;

procedure TClientThread.Receive(Until_: QWord);
var
  Buf: array[0..16383] of Byte;
  Got: ssize_t;
  P: tpollfd;
  T: QWord;
begin
  T := GetTickCount64;
  if T >= Until_ then raise EBadRequest.Create(408, 'Too slow');
  P.fd := FSock;
  P.events := POLLIN;
  P.revents := 0;
  if fpPoll(@P, 1, Min(Until_ - T, WAIT_SECONDS * 1000)) <= 0 then raise EBadRequest.Create(408, 'Too slow');
  Got := fpRecv(FSock, @Buf[0], SizeOf(Buf), 0);
  if Got <= 0 then raise EBadRequest.Create(0, 'Gone');
  SetLength(FData, Length(FData) + Got);
  Move(Buf[0], FData[Length(FData) - Got + 1], Got);
end;

procedure TClientThread.Send(const Data: RawByteString);
var
  Sent: SizeInt;
  N: ssize_t;
begin
  Sent := 0;
  while Sent < Length(Data) do
  begin
    N := fpSend(FSock, @Data[Sent + 1], Length(Data) - Sent, 0);
    if N <= 0 then
    begin
      if (N < 0) and (fpGetErrno = ESysEINTR) then Continue;
      Exit;
    end;
    Inc(Sent, N);
  end;
end;

{ Strict: what can be read in two ways is refused, because a proxy in front may have read it in the other one }
function TClientThread.ReadRequest(out IsHead: Boolean): TLynRequest;
var
  Began: QWord;
  HeadEnd, I, J, Col: SizeInt;
  Head, Name, Value, Method, Target, Version, Host, Low: AnsiString;
  Lines: TStringArray;
  Heads: THeaderLines;
  Need: Int64;
  Hosts, Lengths: Integer;
begin
  IsHead := False;
  Began := GetTickCount64;
  HeadEnd := 0;
  while HeadEnd = 0 do
  begin
    // (some clients send an empty line first)
    while (Length(FData) >= 2) and (FData[1] = #13) and (FData[2] = #10) do Delete(FData, 1, 2);
    I := Pos(#13#10, FData);
    if (I = 0) and (Length(FData) > MAX_LINE) or (I > MAX_LINE) then raise EBadRequest.Create(414, 'The address is too long');
    HeadEnd := Pos(#13#10#13#10, FData);
    if (HeadEnd > MAX_HEAD) or ((HeadEnd = 0) and (Length(FData) > MAX_HEAD)) then raise EBadRequest.Create(431, 'The headers are too long');
    if HeadEnd = 0 then Receive(Began + HEAD_SECONDS * 1000);
  end;
  Head := Copy(FData, 1, HeadEnd - 1);
  Delete(FData, 1, HeadEnd + 3);
  for I := 1 to Length(Head) do
    if (Head[I] = #0) or ((Head[I] = #10) and ((I = 1) or (Head[I - 1] <> #13))) or ((Head[I] = #13) and ((I = Length(Head)) or (Head[I + 1] <> #10))) then
      raise EBadRequest.Create(400, 'The headers have a line end that isn''t one');
  Lines := SplitString(StringReplace(Head, #13, '', [rfReplaceAll]), #10);

  I := Pos(' ', Lines[0]);
  J := RPos(' ', Lines[0]);
  if (I < 2) or (J = I) then raise EBadRequest.Create(400, 'Not a request');
  Method := Copy(Lines[0], 1, I - 1);
  Target := Copy(Lines[0], I + 1, J - I - 1);
  Version := Copy(Lines[0], J + 1, Length(Lines[0]));
  if (Version <> 'HTTP/1.1') and (Version <> 'HTTP/1.0') then raise EBadRequest.Create(505, 'Only HTTP/1.1');
  if (Target = '') or (Target[1] <> '/') or (Pos(' ', Target) > 0) then raise EBadRequest.Create(400, 'Not an address');
  for I := 1 to Length(Target) do
    if (Target[I] < ' ') or (Target[I] = #127) then raise EBadRequest.Create(400, 'Not an address');
  IsHead := Method = 'HEAD';

  if Length(Lines) - 1 > MAX_HEADERS then raise EBadRequest.Create(431, 'Too many headers');
  Heads := nil;
  Need := 0;
  Hosts := 0;
  Lengths := 0;
  Host := '';
  for I := 1 to High(Lines) do
  begin
    Col := Pos(':', Lines[I]);
    if Col < 2 then raise EBadRequest.Create(400, 'Not a header');
    Name := Copy(Lines[I], 1, Col - 1);
    // Also refuses a line that goes on the one before (it starts with a space), and a space before the colon
    for J := 1 to Length(Name) do
      if not (Name[J] in ['a'..'z', 'A'..'Z', '0'..'9', '!', '#', '$', '%', '&', '''', '*', '+', '-', '.', '^', '_', '`', '|', '~']) then
        raise EBadRequest.Create(400, 'Not a header');
    Value := Trim(Copy(Lines[I], Col + 1, Length(Lines[I])));
    for J := 1 to Length(Value) do
      if ((Value[J] < ' ') and (Value[J] <> #9)) or (Value[J] = #127) then raise EBadRequest.Create(400, 'Not a header');
    Low := LowerCase(Name);
    if Low = 'transfer-encoding' then raise EBadRequest.Create(501, 'Send the length of the body: Transfer-Encoding isn''t supported');
    if Low = 'content-length' then
    begin
      Inc(Lengths);
      if (Lengths > 1) or (Value = '') or (Length(Value) > 15) then raise EBadRequest.Create(400, 'Not a length');
      for J := 1 to Length(Value) do
        if not (Value[J] in ['0'..'9']) then raise EBadRequest.Create(400, 'Not a length');
      Need := StrToInt64(Value);
    end
    else if Low = 'host' then
    begin
      Inc(Hosts);
      Host := Value;
    end
    else if (Low = 'expect') and (LowerCase(Value) <> '100-continue') then raise EBadRequest.Create(417, 'Not supported');
    LynAddHeader(Heads, Name, Value);
  end;
  if (Hosts > 1) or ((Hosts = 0) and (Version = 'HTTP/1.1')) or ((Hosts = 1) and not LynHostName(Host, Name)) then raise EBadRequest.Create(400, 'The Host header isn''t one');
  if Need > GLynConfig.MaxBodyBytes then raise EBadRequest.Create(413, 'The request is too large');
  for I := 0 to High(Heads) do
    if (Need > Length(FData)) and (LowerCase(Heads[I].Name) = 'expect') then Send('HTTP/1.1 100 Continue'#13#10#13#10);
  Began := GetTickCount64;
  while Length(FData) < Need do Receive(Began + BODY_SECONDS * 1000);
  SetLength(FData, Need);
  Result := LynParseRequest(Method, Target, FPeer, Heads, FData);
end;

procedure TClientThread.Serve;
var
  Req: TLynRequest;
  Res: TLynResponse;
  Wire: RawByteString;
  IsHead: Boolean;
  Buf: array[0..4095] of Byte;
  P: tpollfd;
  I: Integer;
begin
  IsHead := False;
  Req := Default(TLynRequest);
  try
    Req := ReadRequest(IsHead);
    Res := LynHandleRequest(Req);
  except
    on E: EBadRequest do
    begin
      if E.Status = 0 then Exit;
      Res := LynResText(E.Message, E.Status);
      LynApplySecurityHeaders(Res, Req, GLynConfig, True);
    end;
    on E: ELynRpcError do
    begin
      Res := LynResText(E.Message, E.StatusCode);
      LynApplySecurityHeaders(Res, Req, GLynConfig, True);
    end;
    on E: Exception do
    begin
      LogError(Req, E);
      Res := LynResText('Something went wrong on the server', 500);
      LynApplySecurityHeaders(Res, Req, GLynConfig, True);
    end;
  end;
  Wire := LynFormatHttpResponse(Res);
  if IsHead then SetLength(Wire, Pos(#13#10#13#10, Wire) + 3);
  Send(Wire);
  // What is still coming is read and thrown away: closing at once would take the answer from the client
  fpShutdown(FSock, 1);
  P.fd := FSock;
  P.events := POLLIN;
  for I := 1 to 256 do
  begin
    P.revents := 0;
    if (fpPoll(@P, 1, 1000) <= 0) or (fpRecv(FSock, @Buf[0], SizeOf(Buf), 0) <= 0) then Break;
  end;
end;

procedure TClientThread.Execute;
begin
  try
    try
      Serve;
    except
      on E: Exception do WriteLn(StdErr, 'A connection failed: ', LynLogText(E.Message));
    end;
    // The values of this thread go with it
    GCurrentRequest := Default(TLynRequest);
    GPageState := Default(TLynPageState);
    GSession := Default(TLynSessionState);
    GResponseExtraHeaders := LynNull;
    SetLength(GResponseCookies, 0);
    LynProfilerSkip;
  finally
    CloseSocket(FSock);
    InterlockedDecrement(GRunning);
  end;
end;

procedure OnStop(Sig: cint); cdecl;
begin
  GStopServer := True;
end;

{ An address as text; IPv4 also when it came through an IPv6 socket }
function PeerText(const A: TInetSockAddr6): AnsiString;
var
  B: TIpBytes;
begin
  if A.sin6_family = AF_INET then Exit(NetAddrToStr(PInetSockAddr(@A)^.sin_addr));
  Move(A.sin6_addr, B, 16);
  if LynIpIsV4(B) then Result := IntToStr(B[12]) + '.' + IntToStr(B[13]) + '.' + IntToStr(B[14]) + '.' + IntToStr(B[15])
  else Result := NetAddrToStr6(A.sin6_addr);
end;

function LynListenOn(const Host: AnsiString; Port: Word): cint;
var
  B: TIpBytes;
  A4: TInetSockAddr;
  A6: TInetSockAddr6;
  One, Zero, Fam: cint;
  Addr: PSockAddr;
  Len: TSockLen;
  Name: AnsiString;
begin
  Name := Host;
  if LowerCase(Name) = 'localhost' then Name := '127.0.0.1';
  if not LynParseIp(Name, B) then raise Exception.Create('--host needs an address, such as 127.0.0.1 or 0.0.0.0');
  Zero := 0;
  One := 1;
  FillChar(A4, SizeOf(A4), 0);
  FillChar(A6, SizeOf(A6), 0);
  if Pos(':', Name) = 0 then
  begin
    Fam := AF_INET;
    A4.sin_family := AF_INET;
    A4.sin_port := htons(Port);
    Move(B[12], A4.sin_addr, 4);
    Addr := PSockAddr(@A4);
    Len := SizeOf(A4);
  end
  else
  begin
    Fam := AF_INET6;
    A6.sin6_family := AF_INET6;
    A6.sin6_port := htons(Port);
    Move(B[0], A6.sin6_addr, 16);
    Addr := PSockAddr(@A6);
    Len := SizeOf(A6);
  end;
  Result := fpSocket(Fam, SOCK_STREAM, 0);
  if Result < 0 then raise Exception.Create('Can''t open a socket');
  fpSetSockOpt(Result, SOL_SOCKET, SO_REUSEADDR, @One, SizeOf(One));
  if Fam = AF_INET6 then fpSetSockOpt(Result, 41 {IPPROTO_IPV6}, {$IFDEF DARWIN}27{$ELSE}26{$ENDIF} {IPV6_V6ONLY}, @Zero, SizeOf(Zero));
  // Programs that this one starts don't get its socket
  FpFcntl(Result, F_SETFD, FD_CLOEXEC);
  if (fpBind(Result, Addr, Len) <> 0) or (fpListen(Result, 128) <> 0) then
  begin
    CloseSocket(Result);
    raise Exception.Create('Can''t listen on ' + Host + ':' + IntToStr(Port) + ': ' + SysErrorMessage(fpGetErrno));
  end;
end;

procedure LynServeTcp(const Host: AnsiString; Port: Word);
var
  Server, Client: cint;
  A: TInetSockAddr6;
  Len: TSockLen;
  P: tpollfd;
  Act: SigActionRec;
  Wait: TTimeVal;
  I: Integer;
  Shown: AnsiString;
begin
  Server := LynListenOn(Host, Port);
  try
    FillChar(Act, SizeOf(Act), 0);
    Act.sa_handler := SigActionHandler(@OnStop);
    FpSigAction(SIGTERM, @Act, nil);
    FpSigAction(SIGINT, @Act, nil);
    // Writing to a visitor who has gone is an error like others, not the end of the program
    Act.sa_handler := SigActionHandler(SIG_IGN);
    FpSigAction(SIGPIPE, @Act, nil);

    Shown := Host;
    if Pos(':', Host) > 0 then Shown := '[' + Host + ']';
    WriteLn('Lyn Pascal listens on http://', Shown, ':', Port);
    Flush(Output);

    P.fd := Server;
    P.events := POLLIN;
    while not GStopServer do
    begin
      P.revents := 0;
      if fpPoll(@P, 1, 250) <= 0 then Continue;
      Len := SizeOf(A);
      FillChar(A, SizeOf(A), 0);
      Client := fpAccept(Server, @A, @Len);
      if Client < 0 then
      begin
        // (no file handles left: wait for one)
        if fpGetErrno in [ESysEMFILE, ESysENFILE] then Sleep(50);
        Continue;
      end;
      FpFcntl(Client, F_SETFD, FD_CLOEXEC);
      Wait.tv_sec := 30;
      Wait.tv_usec := 0;
      fpSetSockOpt(Client, SOL_SOCKET, SO_SNDTIMEO, @Wait, SizeOf(Wait));
      I := 1;
      fpSetSockOpt(Client, 6 {IPPROTO_TCP}, 1 {TCP_NODELAY}, @I, SizeOf(I));
      if InterlockedIncrement(GRunning) > MAX_THREADS then
      begin
        InterlockedDecrement(GRunning);
        Shown := 'HTTP/1.1 503 Service Unavailable'#13#10'Content-Length: 0'#13#10'Retry-After: 1'#13#10'Connection: close'#13#10#13#10;
        fpSend(Client, @Shown[1], Length(Shown), 0);
        CloseSocket(Client);
        Continue;
      end;
      try
        TClientThread.Create(Client, PeerText(A));
      except
        InterlockedDecrement(GRunning);
        CloseSocket(Client);
      end;
    end;
  finally
    CloseSocket(Server);
  end;
  // What is being answered is finished first
  for I := 1 to 100 do
    if GRunning > 0 then Sleep(50);
end;

{ ---- the program ---- }

procedure Fail(const Msg: AnsiString);
begin
  Flush(Output);
  WriteLn(StdErr, Msg);
  Halt(1);
end;

procedure ShowMigrations;
var
  L: TLynVal;
  I: SizeInt;
begin
  L := LynMigrateStatus;
  if L.Len = 0 then WriteLn('No migrations');
  for I := 0 to L.Len - 1 do
    WriteLn(IfThen(L.At[I].GetStr('applied') = 'true', 'done     ', 'pending  '), L.At[I].GetStr('version'));
end;

function PendingMigrations: Integer;
var
  L: TLynVal;
  I: SizeInt;
  Why: AnsiString;
begin
  Result := 0;
  if not LynDbInstance.IsOpen then Exit;
  if not LynDbInstance.Reachable(Why) then
  begin
    // The app starts all the same: its pages without data, and Studio's diagnostics, work
    WriteLn(StdErr, 'The database can''t be opened: ', LynLogText(LynMaskSecrets(Why)));
    Exit;
  end;
  L := LynMigrateStatus;
  for I := 0 to L.Len - 1 do
    if not L.At[I]['applied'].AsBool then Inc(Result);
end;

procedure ShowNames(const Names: TStringArray; const What: AnsiString);
var
  Name: AnsiString;
begin
  for Name in Names do WriteLn(What, Name);
  if Length(Names) = 0 then WriteLn('Nothing to do');
end;

procedure ShowFailedJobs;
var
  Rows: TLynVal;
  I: SizeInt;
begin
  Rows := LynArr;
  if LynDbInstance.IsOpen and LynDbInstance.HasTable('_lyn_jobs') then
    Rows := LynDbInstance.Query('SELECT id, name, attempts, error FROM _lyn_jobs WHERE status = ''failed'' ORDER BY id DESC LIMIT 200', []);
  if Rows.Len = 0 then WriteLn('No failed jobs');
  for I := 0 to Rows.Len - 1 do
    WriteLn(Rows.At[I].GetStr('id'), '  ', Rows.At[I].GetStr('name'), '  ', Rows.At[I].GetStr('attempts'), ' times  ', LynLogText(LynMaskSecrets(Rows.At[I].GetStr('error'))));
end;

procedure ShowTasks;
var
  L: TLynVal;
  I: SizeInt;
begin
  L := LynScheduleList;
  if L.Len = 0 then WriteLn('No scheduled tasks');
  for I := 0 to L.Len - 1 do WriteLn(L.At[I].GetStr('name'), '  ', L.At[I].GetStr('expr'));
end;

{ Every minute what is due, until the process is stopped }
procedure ScheduleWork;
var
  Last, Now_: TDateTime;
begin
  Last := Now;
  WriteLn('The scheduler runs ', LynScheduleList.Len, ' task(s)');
  Flush(Output);
  while not GStopServer do
  begin
    Sleep(500);
    Now_ := Now;
    if FormatDateTime('yyyymmddhhnn', Now_) = FormatDateTime('yyyymmddhhnn', Last) then Continue;
    LynScheduleRunBetween(Last, Now_);
    Last := Now_;
    Flush(Output);
  end;
end;

procedure LynRunApp(const Root, RuntimeDir: AnsiString; Boot, Reg: TProcedure);
var
  Dir, Cmd, Host, A, V, Sent: AnsiString;
  Port, I, N: Integer;
  Once: Boolean;
  Act: SigActionRec;
  Res: TLynResponse;
  Rest: array of AnsiString;
begin
  Cmd := 'serve';
  Host := '127.0.0.1';
  Port := 0;
  Once := False;
  Rest := nil;
  I := 1;
  if (ParamCount > 0) and (Copy(ParamStr(1), 1, 1) <> '-') then
  begin
    Cmd := ParamStr(1);
    I := 2;
  end
  else if ParamStr(1) = '--oneshot' then
  begin
    Cmd := 'oneshot';
    I := 2;
  end;
  while I <= ParamCount do
  begin
    A := ParamStr(I);
    V := '';
    if (Copy(A, 1, 7) = '--host=') or (Copy(A, 1, 7) = '--port=') then
    begin
      V := Copy(A, 8, Length(A));
      SetLength(A, 6);
    end
    else if (A = '--host') or (A = '--port') then
    begin
      Inc(I);
      V := ParamStr(I);
    end;
    if A = '--host' then Host := V
    else if A = '--port' then
    begin
      if not TryStrToInt(V, Port) or (Port < 1) or (Port > 65535) then Fail('--port needs a number from 1 to 65535');
    end
    else if (A = '--once') and (Cmd = 'queue:work') then Once := True
    else if Copy(A, 1, 2) = '--' then Fail('Not an option of ' + Cmd + ': ' + A)
    else
    begin
      SetLength(Rest, Length(Rest) + 1);
      Rest[High(Rest)] := A;
    end;
    Inc(I);
  end;

  try
    Dir := Root;
    if Dir = '' then Dir := LynExeDir;
    GLynRuntimeDir := RuntimeDir;
    GLynBuilt := Root = '';
    LynLoadConfig(Dir);
    for A in GLynConfig.Notes do WriteLn(StdErr, 'lyn: ', LynLogText(A));
    for A in GLynConfig.Problems do WriteLn(StdErr, 'lyn.json: ', LynLogText(A));
    if GLynConfig.StopsServer then Halt(1);
    if Port = 0 then Port := GLynConfig.Port;
    LynEnsureAppKey(GLynConfig);
    LynValidateProductionConfig(GLynConfig);
    LynAppReset;
    for A in GLynConfig.Services.Keys do LynServiceRegister(A, GLynConfig.Services.GetStr(A), '');
    if (GLynConfig.DatabasePath = '') or (GLynConfig.DatabasePath = ':memory:') or (GLynConfig.DatabasePath[1] = '/') then LynDbPrepare(GLynConfig.DatabasePath)
    else LynDbPrepare(LynJoinPath(GLynConfig.RootDir, GLynConfig.DatabasePath));

    // Before the app's own start: its tables may be needed there
    if (Copy(Cmd, 1, 7) = 'migrate') and not LynDbInstance.IsOpen then Fail('This app has no database: name its file in lyn.json, "database": "database/app.sqlite"');
    if Cmd = 'migrate' then
    begin
      ShowNames(LynMigrateRun(LynDbInstance, LynMigrations), 'done  ');
      Exit;
    end
    else if Cmd = 'migrate:rollback' then
    begin
      // Without a number what the last migrate did
      if Length(Rest) = 0 then ShowNames(LynMigrateRollback(LynDbInstance, LynMigrations), 'taken back  ')
      else
      begin
        N := StrToIntDef(Rest[0], 0);
        if N < 1 then Fail('migrate:rollback needs a number');
        WriteLn(LynMigrateDown(N), ' migration(s) taken back');
      end;
      Exit;
    end
    else if Cmd = 'migrate:status' then
    begin
      ShowMigrations;
      Exit;
    end;

    if (Cmd = 'serve') and not LynConfigIsProd(GLynConfig) and GLynConfig.StudioEnabled then
      try
        LynActivityRenew(LynJoinPath(GLynConfig.RootDir, GLynConfig.CacheDir));
        LynForgetTaskFiles(GLynConfig);
      except
        on E: Exception do WriteLn(StdErr, 'Studio keeps no mails and runs: ', LynLogText(E.Message));
      end;
    if (Cmd = 'serve') or (Cmd = 'queue:work') or (Copy(Cmd, 1, 9) = 'schedule:') then LynKeepActivity(LynJoinPath(GLynConfig.RootDir, GLynConfig.CacheDir));
    if Assigned(Reg) then Reg();
    if Assigned(Boot) then Boot();
    LynDbInstance.EndRequest;
    LynCheckMiddleware;

    if not LynConfigIsProd(GLynConfig) and GLynConfig.StudioEnabled and ((Cmd = 'serve') or (Cmd = 'oneshot')) then LynProfilerOn;
    if Cmd = 'serve' then
    begin
      N := PendingMigrations;
      if N > 0 then WriteLn(StdErr, N, ' migration(s) not done yet: run migrate');
      GLogRequests := not LynConfigIsProd(GLynConfig) and (LynEnv('LYN_DEV', '') = '1');
      if LynConfigIsProd(GLynConfig) and (GLynConfig.AdminEnabled) and (GLynConfig.AdminPassword = '') and (GLynConfig.AdminPasswordHash = '') then
        try
          if LynAccountsTable = '' then WriteLn(StdErr, 'Admin has no password (LYN_ADMIN_PASSWORD_HASH) and the app no users table: nobody can sign in there');
        except
          on E: Exception do ; // (said above)
        end;
      LynServeTcp(Host, Port);
    end
    else if Cmd = 'queue:work' then
    begin
      repeat
        N := LynQueueWork(20);
        if N > 0 then WriteLn(N, ' job(s) done');
        if not Once and (N = 0) then Sleep(1000);
      until Once and (N = 0);
    end
    else if Cmd = 'queue:failed' then ShowFailedJobs
    else if Cmd = 'schedule:list' then ShowTasks
    else if (Cmd = 'schedule:run') and (LynScheduleList.Len = 0) then WriteLn('No scheduled tasks')
    else if Cmd = 'schedule:run' then WriteLn(LynScheduleRunDue(Now), ' task(s) run')
    else if Cmd = 'schedule:work' then
    begin
      Act := Default(SigActionRec);
      Act.sa_handler := SigActionHandler(@OnStop);
      FpSigAction(SIGTERM, @Act, nil);
      FpSigAction(SIGINT, @Act, nil);
      ScheduleWork;
    end
    else if (Cmd = 'schedule:task') and (Length(Rest) = 2) then Halt(LynRunTaskHere(GLynConfig, Rest[0], Rest[1]))
    else if Cmd = 'oneshot' then
    begin
      if Length(Rest) < 2 then Fail('--oneshot METHOD PATH');
      Res := LynHandleRequest(LynParseRequest(Rest[0], Rest[1], '127.0.0.1', LynObj([LynStr('Host'), LynStr('localhost')]), ''));
      WriteLn('STATUS:', Res.StatusCode);
      Sent := Res.Body;
      Write(Sent);
    end
    else Fail('Not a command: ' + Cmd + '. There are serve, migrate, migrate:rollback, migrate:status, queue:work, queue:failed, schedule:list, schedule:run and schedule:work');
  except
    on E: Exception do Fail(E.Message);
  end;
end;

end.
