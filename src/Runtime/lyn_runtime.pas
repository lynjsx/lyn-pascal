unit lyn_runtime;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, StrUtils, DateUtils, BaseUnix,
  lyn_types, lyn_html, lyn_state, lyn_config, lyn_http, lyn_auth, lyn_crypto;

type
  TLynPageRenderFn = function(const Props: TLynVal): TLynNode;
  TLynRouteHandlerFn = function(const Req: TLynRequest): TLynResponse;
  TLynRpcHandlerFn = function(const Args: TLynVal): TLynVal;
  TLynMiddlewareFn = function(const Req: TLynRequest; var Res: TLynResponse): Boolean;

  TLynPageRoute = record
    Pattern: AnsiString;
    CompName: AnsiString;
    SourceDir: AnsiString;
    HasAuth: Boolean;
    AuthRole: AnsiString;
    PermKey: AnsiString;
    MiddlewareName: AnsiString;
    RateLimitMax: Integer;
    RateLimitPer: Integer;
    RenderFn: TLynPageRenderFn;
  end;

  TLynLayoutReg = record
    CompName: AnsiString;
    SourceDir: AnsiString;
    RenderFn: TLynPageRenderFn;
  end;

  TLynApiRoute = record
    Method: AnsiString;
    Pattern: AnsiString;
    Name: AnsiString;
    HasAuth: Boolean;
    AuthRole: AnsiString;
    PermKey: AnsiString;
    RateLimitMax: Integer;
    RateLimitPer: Integer;
    MiddlewareName: AnsiString;
    Handler: TLynRouteHandlerFn;
  end;

  TLynRpcReg = record
    Name: AnsiString;
    IsPublic: Boolean;
    HasAuth: Boolean;
    AuthRole: AnsiString;
    PermKey: AnsiString;
    RateLimitMax: Integer;
    RateLimitPer: Integer;
    MiddlewareName: AnsiString;
    ServiceName: AnsiString;
    HasAdmin: Boolean;
    AdminGroup: AnsiString;
    AdminType: AnsiString;
    AdminTitle: AnsiString;
    AdminOrder: Integer;
    AdminDescription: AnsiString;
    AdminIcon: AnsiString;
    AdminConfirm: AnsiString;
    AdminDanger: Boolean;
    ParamNames: TStringArray;
    ParamTypes: TStringArray;
    SourceFile: AnsiString;
    LineNo: Integer;
    AdminOnly: Boolean;       // no page may call it: the Admin Console alone
    Handler: TLynRpcHandlerFn;
  end;

  TLynModule = (lmBlocks, lmComponents, lmContext, lmLive, lmCall, lmServer, lmNav);
  TLynModules = set of TLynModule;

  { A piece of JavaScript for the page: a component, a component's browser form (comp:Name) or a function (fn:name) }
  TLynCompAsset = record
    Name: AnsiString;
    JsCode: AnsiString;
    Builtins: TStringArray;     // functions of runtime/pascal.js that it calls
    Assets: TStringArray;       // other pieces that it calls
    Modules: TLynModules;       // of runtime/ that it needs
  end;


  TLynAppRegistry = record
    Pages: array of TLynPageRoute;
    Layouts: array of TLynLayoutReg;
    HasNotFound: Boolean;
    NotFoundFn: TLynPageRenderFn;
    NotFoundName: AnsiString;
    ApiRoutes: array of TLynApiRoute;
    Rpcs: array of TLynRpcReg;
    CompAssets: array of TLynCompAsset;
    RuntimeDistDir: AnsiString;
    HmrVersion: AnsiString;
    { What Studio and the Admin Console show of pages, layouts, routes and functions:
      kind, name, file, line, attributes, signature, params, callers, admin }
    Meta: TLynVal;
    TotalFilesCount: Integer;
    TotalComponentsCount: Integer;
  end;

var
  GLynApp: TLynAppRegistry;
  { Where the files of runtime/dist are when they aren't next to the program (lynpa dev and serve) }
  GLynRuntimeDir: AnsiString = '';

procedure LynAppReset;
procedure LynRegisterPage(const Pattern, CompName, SourceDir: AnsiString; Fn: TLynPageRenderFn; HasAuth: Boolean = False; const AuthRole: AnsiString = ''; const PermKey: AnsiString = ''; const MiddlewareName: AnsiString = ''; RLMax: Integer = 0; RLPer: Integer = 60);
procedure LynRegisterLayout(const CompName, SourceDir: AnsiString; Fn: TLynPageRenderFn);
procedure LynRegisterNotFound(const CompName: AnsiString; Fn: TLynPageRenderFn);
procedure LynRegisterApiRoute(const Method, Pattern, Name: AnsiString; Fn: TLynRouteHandlerFn; HasAuth: Boolean = False; const AuthRole: AnsiString = ''; const PermKey: AnsiString = ''; RLMax: Integer = 0; RLPer: Integer = 60);
procedure LynRegisterRpc(const Name: AnsiString; Fn: TLynRpcHandlerFn; IsPublic: Boolean = False; HasAuth: Boolean = False; const AuthRole: AnsiString = ''; const PermKey: AnsiString = ''; RLMax: Integer = 0; RLPer: Integer = 60; const ServiceName: AnsiString = ''; HasAdmin: Boolean = False; const AdminGroup: AnsiString = ''; const AdminType: AnsiString = ''; const AdminTitle: AnsiString = ''; AdminOrder: Integer = 10);
procedure LynRegisterRpcMeta(const Name: AnsiString; const ParamNames, ParamTypes: array of AnsiString; const SourceFile: AnsiString; LineNo: Integer; const AdminDesc: AnsiString = ''; const AdminIcon: AnsiString = ''; const AdminConfirm: AnsiString = ''; AdminDanger: Boolean = False);
{ A function that only the Admin Console calls: /_lyn/rpc doesn't know it }
procedure LynRegisterAdminOnly(const Name: AnsiString);
{ Json: see TLynAppRegistry.Meta }
procedure LynRegisterMeta(const Json: AnsiString);
function LynMetaOf(const Kind, Name: AnsiString): TLynVal;
procedure LynRegisterCompAsset(const Name, JsCode: AnsiString; const Builtins, Assets: array of AnsiString; Modules: TLynModules);

{ // @Middleware('name'): runs before the page, route or function; False: Res is the answer. A name that nobody added stops
  the app when it starts }
procedure LynMiddleware(const Name: AnsiString; Fn: TLynMiddlewareFn);
function LynFindMiddleware(const Name: AnsiString): TLynMiddlewareFn;
procedure LynUseMiddleware(const FunctionName, Name: AnsiString);
procedure LynCheckMiddleware;

{ The folder of the program itself }
function LynExeDir: AnsiString;
{ Path: decoded, see LynCleanPath }
function LynMatchRoutePattern(const Pattern, Path: AnsiString; out Params: TLynVal): Boolean;
{ Which of two patterns that both match is meant: /users/new before /users/[id]. The smaller text }
function LynRouteRank(const Pattern: AnsiString): AnsiString;
{ The compiled markup of a component calls these: see lyn_client_emitter. An island is a component with state or
  handlers, as the browser knows it. }
procedure LynIslandOpen;
function LynIslandClose(const CompName: AnsiString; const Markup: TLynNode; const StateObj, PropsObj, LiveObj: TLynVal): TLynNode;
procedure LynIslandAbort;
{ Around a component that the browser draws again: no marks in it, only its state on its root element }
procedure LynPlainEnter;
procedure LynPlainLeave;
function LynMarkText(N: Integer; const V: TLynNode): TLynNode;
function LynMarkBlock(N: Integer; const V: TLynNode): TLynNode;
function LynMarkEl(N: Integer): TLynVal;
{ Markup that only the server can make, inside markup that the browser draws again: shown here, or kept for later }
function LynKept(N: Integer; const V: TLynNode): TLynNode;
procedure LynKeepRest(N: Integer; const V: TLynNode);
function LynLoadRuntimeAsset(const AssetName: AnsiString): AnsiString;
function LynFindRuntimeDistDir: AnsiString;
{ What the name of a live channel is signed for: it counts for this account only }
function LynLivePurpose: AnsiString;
function LynBuildPageJsBundle(out Modules: TLynModules): AnsiString;
function LynRenderDocument(const BodyHtml: AnsiString; const Req: TLynRequest; const Cfg: TLynConfig): AnsiString;
{ The code and the styles that run, as hot reload compares them }
function LynHotFingerprint: TLynVal;
{ What lynpa dev could not compile; '' when all is well }
function LynDevError: AnsiString;


// Ergonomic helpers for .lynpa code
function LynIf(Cond: Boolean; const A, B: TLynNode): TLynNode;
function LynIfVal(Cond: Boolean; const A, B: TLynVal): TLynVal;

implementation

uses
  lyn_db, lyn_batteries;

var
  GMiddlewares: array of record
    Name: AnsiString;
    Fn: TLynMiddlewareFn;
  end;
  GPascalSpec: TLynVal;         // pascal.json, read once
  GAssetLock: TRTLCriticalSection;
  GAssetCache: TLynVal;
  GRuntimeVersion: AnsiString = '';

procedure LynRegisterAdminOnly(const Name: AnsiString);
var
  I: SizeInt;
begin
  for I := 0 to High(GLynApp.Rpcs) do
    if GLynApp.Rpcs[I].Name = Name then GLynApp.Rpcs[I].AdminOnly := True;
end;

procedure LynRegisterMeta(const Json: AnsiString);
begin
  if GLynApp.Meta.Kind <> lvArr then GLynApp.Meta := LynArr;
  GLynApp.Meta.Push(LynJsonDecode(Json));
end;

function LynMetaOf(const Kind, Name: AnsiString): TLynVal;
var
  I: SizeInt;
begin
  if GLynApp.Meta.Kind = lvArr then
    for I := 0 to GLynApp.Meta.Len - 1 do
      if (GLynApp.Meta.At[I].GetStr('kind') = Kind) and (GLynApp.Meta.At[I].GetStr('name') = Name) then Exit(GLynApp.Meta.At[I]);
  Result := LynObj;
end;

procedure LynAppReset;
begin
  GLynApp := Default(TLynAppRegistry);
  GLynApp.Meta := LynArr;
  GLynApp.RuntimeDistDir := LynFindRuntimeDistDir;
  // (the name has the hash of everything it was made of)
  GLynApp.HmrVersion := ExtractFileName(ParamStr(0));
end;

{ Where this program is: found through PATH when it was started by its name, and behind the links that lead to it }
function LynExeDir: AnsiString;
var
  Exe, Target: AnsiString;
  Links: Integer;
begin
  Exe := fpReadLink('/proc/self/exe');
  if Exe = '' then Exe := ParamStr(0);
  if Pos('/', Exe) = 0 then Exe := ExeSearch(Exe, GetEnvironmentVariable('PATH')); // started by its name
  Exe := ExpandFileName(Exe);
  for Links := 1 to 32 do
  begin
    Target := fpReadLink(Exe);
    if Target = '' then Break;
    if Target[1] <> '/' then Target := LynJoinPath(ExtractFileDir(Exe), Target);
    Exe := ExpandFileName(Target);
  end;
  Result := ExtractFileDir(Exe);
end;

function LynFindRuntimeDistDir: AnsiString;
var
  ExeDir, Candidate: AnsiString;
begin
  Candidate := LynEnv('LYN_RUNTIME_DIST', '');
  if (Candidate <> '') and FileExists(LynJoinPath(Candidate, 'lyn.js')) then Exit(Candidate);

  if (GLynRuntimeDir <> '') and FileExists(LynJoinPath(GLynRuntimeDir, 'lyn.js')) then Exit(GLynRuntimeDir);

  // A built app has them in assets/, lynpa in runtime/dist next to its own folder
  ExeDir := LynExeDir;
  Candidate := LynJoinPath(ExeDir, 'assets');
  if FileExists(LynJoinPath(Candidate, 'lyn.js')) then Exit(Candidate);
  Candidate := ExpandFileName(LynJoinPath(ExeDir, '../runtime/dist'));
  if FileExists(LynJoinPath(Candidate, 'lyn.js')) then Exit(Candidate);

  Result := 'runtime/dist';
end;

procedure LynRegisterPage(const Pattern, CompName, SourceDir: AnsiString; Fn: TLynPageRenderFn; HasAuth: Boolean; const AuthRole, PermKey, MiddlewareName: AnsiString; RLMax, RLPer: Integer);
var
  N: SizeInt;
begin
  N := Length(GLynApp.Pages);
  SetLength(GLynApp.Pages, N + 1);
  GLynApp.Pages[N].Pattern := Pattern;
  GLynApp.Pages[N].CompName := CompName;
  GLynApp.Pages[N].SourceDir := SourceDir;
  GLynApp.Pages[N].HasAuth := HasAuth;
  GLynApp.Pages[N].AuthRole := AuthRole;
  GLynApp.Pages[N].PermKey := PermKey;
  GLynApp.Pages[N].MiddlewareName := MiddlewareName;
  GLynApp.Pages[N].RateLimitMax := RLMax;
  GLynApp.Pages[N].RateLimitPer := RLPer;
  GLynApp.Pages[N].RenderFn := Fn;
end;

procedure LynRegisterLayout(const CompName, SourceDir: AnsiString; Fn: TLynPageRenderFn);
var
  N: SizeInt;
begin
  N := Length(GLynApp.Layouts);
  SetLength(GLynApp.Layouts, N + 1);
  GLynApp.Layouts[N].CompName := CompName;
  GLynApp.Layouts[N].SourceDir := SourceDir;
  GLynApp.Layouts[N].RenderFn := Fn;
end;

procedure LynRegisterNotFound(const CompName: AnsiString; Fn: TLynPageRenderFn);
begin
  GLynApp.HasNotFound := True;
  GLynApp.NotFoundName := CompName;
  GLynApp.NotFoundFn := Fn;
end;

procedure LynRegisterApiRoute(const Method, Pattern, Name: AnsiString; Fn: TLynRouteHandlerFn; HasAuth: Boolean; const AuthRole, PermKey: AnsiString; RLMax, RLPer: Integer);
var
  N: SizeInt;
begin
  N := Length(GLynApp.ApiRoutes);
  SetLength(GLynApp.ApiRoutes, N + 1);
  GLynApp.ApiRoutes[N].Method := UpperCase(Method);
  GLynApp.ApiRoutes[N].Pattern := Pattern;
  GLynApp.ApiRoutes[N].Name := Name;
  GLynApp.ApiRoutes[N].HasAuth := HasAuth;
  GLynApp.ApiRoutes[N].AuthRole := AuthRole;
  GLynApp.ApiRoutes[N].PermKey := PermKey;
  GLynApp.ApiRoutes[N].RateLimitMax := RLMax;
  GLynApp.ApiRoutes[N].RateLimitPer := RLPer;
  GLynApp.ApiRoutes[N].Handler := Fn;
end;

procedure LynRegisterRpc(const Name: AnsiString; Fn: TLynRpcHandlerFn; IsPublic, HasAuth: Boolean; const AuthRole, PermKey: AnsiString; RLMax, RLPer: Integer; const ServiceName: AnsiString; HasAdmin: Boolean; const AdminGroup, AdminType, AdminTitle: AnsiString; AdminOrder: Integer);
var
  N: SizeInt;
begin
  N := Length(GLynApp.Rpcs);
  SetLength(GLynApp.Rpcs, N + 1);
  GLynApp.Rpcs[N].Name := Name;
  GLynApp.Rpcs[N].Handler := Fn;
  GLynApp.Rpcs[N].IsPublic := IsPublic;
  GLynApp.Rpcs[N].HasAuth := HasAuth;
  GLynApp.Rpcs[N].AuthRole := AuthRole;
  GLynApp.Rpcs[N].PermKey := PermKey;
  GLynApp.Rpcs[N].RateLimitMax := RLMax;
  GLynApp.Rpcs[N].RateLimitPer := RLPer;
  GLynApp.Rpcs[N].ServiceName := ServiceName;
  GLynApp.Rpcs[N].HasAdmin := HasAdmin;
  GLynApp.Rpcs[N].AdminGroup := AdminGroup;
  GLynApp.Rpcs[N].AdminType := AdminType;
  GLynApp.Rpcs[N].AdminTitle := AdminTitle;
  GLynApp.Rpcs[N].AdminOrder := AdminOrder;
end;

procedure LynRegisterRpcMeta(const Name: AnsiString; const ParamNames, ParamTypes: array of AnsiString; const SourceFile: AnsiString; LineNo: Integer; const AdminDesc, AdminIcon, AdminConfirm: AnsiString; AdminDanger: Boolean);
var
  I, J: SizeInt;
begin
  for I := High(GLynApp.Rpcs) downto 0 do
    if LowerCase(GLynApp.Rpcs[I].Name) = LowerCase(Name) then
    begin
      SetLength(GLynApp.Rpcs[I].ParamNames, Length(ParamNames));
      for J := 0 to High(ParamNames) do GLynApp.Rpcs[I].ParamNames[J] := ParamNames[J];
      SetLength(GLynApp.Rpcs[I].ParamTypes, Length(ParamTypes));
      for J := 0 to High(ParamTypes) do GLynApp.Rpcs[I].ParamTypes[J] := ParamTypes[J];
      GLynApp.Rpcs[I].SourceFile := SourceFile;
      GLynApp.Rpcs[I].LineNo := LineNo;
      GLynApp.Rpcs[I].AdminDescription := AdminDesc;
      GLynApp.Rpcs[I].AdminIcon := AdminIcon;
      GLynApp.Rpcs[I].AdminConfirm := AdminConfirm;
      GLynApp.Rpcs[I].AdminDanger := AdminDanger;
      Exit;
    end;
end;

procedure LynRegisterCompAsset(const Name, JsCode: AnsiString; const Builtins, Assets: array of AnsiString; Modules: TLynModules);
var
  N, I: SizeInt;
begin
  N := Length(GLynApp.CompAssets);
  SetLength(GLynApp.CompAssets, N + 1);
  GLynApp.CompAssets[N].Name := Name;
  GLynApp.CompAssets[N].JsCode := JsCode;
  GLynApp.CompAssets[N].Modules := Modules;
  SetLength(GLynApp.CompAssets[N].Builtins, Length(Builtins));
  for I := 0 to High(Builtins) do GLynApp.CompAssets[N].Builtins[I] := Builtins[I];
  SetLength(GLynApp.CompAssets[N].Assets, Length(Assets));
  for I := 0 to High(Assets) do GLynApp.CompAssets[N].Assets[I] := Assets[I];
end;

function SplitPathSegs(const P: AnsiString): TStringArray;
var
  Clean: AnsiString;
  Parts: TStringArray;
  I, N: SizeInt;
begin
  Result := nil;
  Clean := TrimSet(P, ['/']);
  if Clean = '' then Exit;
  Parts := SplitString(Clean, '/');
  for I := 0 to High(Parts) do
    if Parts[I] <> '' then
    begin
      N := Length(Result);
      SetLength(Result, N + 1);
      Result[N] := Parts[I];
    end;
end;

function LynMatchRoutePattern(const Pattern, Path: AnsiString; out Params: TLynVal): Boolean;
var
  PSegs, RSegs: TStringArray;
  I: SizeInt;
  Seg, PName, Constraint, ValStr: AnsiString;
  IntVal: Int64;
  J: SizeInt;
begin
  Params := LynObj;
  PSegs := SplitPathSegs(Pattern);
  RSegs := SplitPathSegs(Path);
  if Length(PSegs) <> Length(RSegs) then Exit(False);
  for I := 0 to High(PSegs) do
  begin
    Seg := PSegs[I];
    ValStr := RSegs[I];
    PName := '';
    Constraint := '';
    if (Length(Seg) > 1) and (Seg[1] = ':') then
    begin
      PName := Copy(Seg, 2, Length(Seg));
      if Pos('::', PName) > 0 then
      begin
        Constraint := LowerCase(Copy(PName, Pos('::', PName) + 2, Length(PName)));
        PName := Copy(PName, 1, Pos('::', PName) - 1);
      end;
    end
    else if (Length(Seg) > 2) and (((Seg[1] = '[') and (Seg[Length(Seg)] = ']')) or ((Seg[1] = '{') and (Seg[Length(Seg)] = '}'))) then
    begin
      PName := Copy(Seg, 2, Length(Seg) - 2);
      if Pos(':', PName) > 0 then
      begin
        Constraint := LowerCase(Copy(PName, Pos(':', PName) + 1, Length(PName)));
        PName := Copy(PName, 1, Pos(':', PName) - 1);
      end;
    end;

    if PName <> '' then
    begin
      if Constraint = 'int' then
      begin
        // (Val would also take $1F, %101 and +5)
        for J := 1 to Length(ValStr) do
          if not (ValStr[J] in ['0'..'9']) and not ((J = 1) and (ValStr[J] = '-')) then Exit(False);
        if not TryStrToInt64(ValStr, IntVal) then Exit(False);
        Params[PName] := LynInt(IntVal);
      end
      else
        Params[PName] := LynStr(ValStr);
    end
    else if Seg <> RSegs[I] then
      Exit(False);
  end;
  Result := True;
end;

function LynRouteRank(const Pattern: AnsiString): AnsiString;
var
  Segs: TStringArray;
  I: SizeInt;
begin
  Result := '';
  Segs := SplitPathSegs(Pattern);
  for I := 0 to High(Segs) do
    if not (Segs[I][1] in [':', '[', '{']) then Result := Result + 'a'
    else if Pos(':', Copy(Segs[I], 2, Length(Segs[I]))) > 0 then Result := Result + 'b'
    else Result := Result + 'c';
end;

procedure LynMiddleware(const Name: AnsiString; Fn: TLynMiddlewareFn);
begin
  SetLength(GMiddlewares, Length(GMiddlewares) + 1);
  GMiddlewares[High(GMiddlewares)].Name := Name;
  GMiddlewares[High(GMiddlewares)].Fn := Fn;
end;

function LynFindMiddleware(const Name: AnsiString): TLynMiddlewareFn;
var
  I: SizeInt;
begin
  for I := High(GMiddlewares) downto 0 do
    if GMiddlewares[I].Name = Name then Exit(GMiddlewares[I].Fn);
  raise Exception.Create('There is no middleware ' + Name + ': add it with LynMiddleware(''' + Name + ''', @...) in the bootstrap file');
end;

procedure LynUseMiddleware(const FunctionName, Name: AnsiString);
var
  I: SizeInt;
begin
  for I := 0 to High(GLynApp.Pages) do
    if GLynApp.Pages[I].CompName = FunctionName then GLynApp.Pages[I].MiddlewareName := Name;
  for I := 0 to High(GLynApp.ApiRoutes) do
    if GLynApp.ApiRoutes[I].Name = FunctionName then GLynApp.ApiRoutes[I].MiddlewareName := Name;
  for I := 0 to High(GLynApp.Rpcs) do
    if GLynApp.Rpcs[I].Name = FunctionName then GLynApp.Rpcs[I].MiddlewareName := Name;
end;

procedure LynCheckMiddleware;
var
  I: SizeInt;
begin
  for I := 0 to High(GLynApp.Pages) do
    if GLynApp.Pages[I].MiddlewareName <> '' then LynFindMiddleware(GLynApp.Pages[I].MiddlewareName);
  for I := 0 to High(GLynApp.ApiRoutes) do
    if GLynApp.ApiRoutes[I].MiddlewareName <> '' then LynFindMiddleware(GLynApp.ApiRoutes[I].MiddlewareName);
  for I := 0 to High(GLynApp.Rpcs) do
    if GLynApp.Rpcs[I].MiddlewareName <> '' then LynFindMiddleware(GLynApp.Rpcs[I].MiddlewareName);
end;

procedure LynIslandOpen;
var
  N: SizeInt;
begin
  N := Length(GPageState.Islands);
  SetLength(GPageState.Islands, N + 1);
  GPageState.Islands[N] := Default(TLynIsland);
  if GPageState.Plain > 0 then Exit;
  // A page that nav.js puts into the one that is open must not bring the ids that its layout has there
  if GPageState.IslandPrefix = '' then
    if LynHeaderGet(GCurrentRequest, 'x-lyn-navigate') <> '' then GPageState.IslandPrefix := 'i' + LynRandomHex(4) + '-'
    else GPageState.IslandPrefix := 'i';
  Inc(GPageState.IslandCounter);
  GPageState.Islands[N].Id := GPageState.IslandPrefix + IntToStr(GPageState.IslandCounter);
end;

procedure LynIslandAbort;
begin
  if Length(GPageState.Islands) > 0 then SetLength(GPageState.Islands, Length(GPageState.Islands) - 1);
end;

procedure LynPlainEnter;
begin
  Inc(GPageState.Plain);
end;

procedure LynPlainLeave;
begin
  Dec(GPageState.Plain);
end;

function LynMarkText(N: Integer; const V: TLynNode): TLynNode;
begin
  if GPageState.Plain > 0 then Exit(V);
  Result.Html := '<!--pe:t:' + IntToStr(N) + '-->' + V.Html + '<!--/pe:t:' + IntToStr(N) + '-->';
end;

function LynMarkBlock(N: Integer; const V: TLynNode): TLynNode;
begin
  if GPageState.Plain > 0 then Exit(V);
  Result.Html := '<!--pe:b:' + IntToStr(N) + '-->' + V.Html + '<!--/pe:b:' + IntToStr(N) + '-->';
end;

function LynMarkEl(N: Integer): TLynVal;
begin
  if GPageState.Plain > 0 then Result := LynNull else Result := LynStr(IntToStr(N));
end;

function KeepBox(N: Integer; const Html: AnsiString): AnsiString;
begin
  Result := '<div data-lyn-k="' + GPageState.Islands[High(GPageState.Islands)].Id + '.' + IntToStr(N) + '" style="display:contents">' + Html + '</div>';
end;

function LynKept(N: Integer; const V: TLynNode): TLynNode;
var
  I: SizeInt;
begin
  I := High(GPageState.Islands);
  if (I < 0) or (GPageState.Plain > 0) then Exit(V);
  if N >= Length(GPageState.Islands[I].Shown) then SetLength(GPageState.Islands[I].Shown, N + 1);
  GPageState.Islands[I].Shown[N] := True;
  Result.Html := KeepBox(N, V.Html);
end;

procedure LynKeepRest(N: Integer; const V: TLynNode);
var
  I: SizeInt;
begin
  I := High(GPageState.Islands);
  if (I < 0) or (GPageState.Plain > 0) then Exit;
  if (N < Length(GPageState.Islands[I].Shown)) and GPageState.Islands[I].Shown[N] then Exit;
  GPageState.Islands[I].Rest := GPageState.Islands[I].Rest + '<template data-lyn-k="' + GPageState.Islands[I].Id + '.' + IntToStr(N) + '">' +
    KeepBox(N, V.Html) + '</template>';
end;

{ Html with Attr in the opening tag of its root element, or in a wrapper when it has no single root element or
  when that is another component's }
function WithRootAttr(const Source, Attr: AnsiString): AnsiString;
var
  Html, Tag, Low: AnsiString;
  I, NameEnd, TagEnd, Depth: SizeInt;
  Quote: Char;

  { The end of the tag at From: its >, not one in a quoted value }
  function EndOfTag(From: SizeInt): SizeInt;
  begin
    Quote := #0;
    Result := From;
    while Result <= Length(Html) do
    begin
      if Quote <> #0 then begin if Html[Result] = Quote then Quote := #0; end
      else if Html[Result] = '"' then Quote := '"'
      else if Html[Result] = '>' then Exit;
      Inc(Result);
    end;
  end;

  function SingleRoot: Boolean;
  begin
    Result := False;
    if (Length(Html) < 3) or (Html[1] <> '<') or not (Html[2] in ['a'..'z', 'A'..'Z']) then Exit;
    NameEnd := 2;
    while (NameEnd <= Length(Html)) and (Html[NameEnd] in ['a'..'z', 'A'..'Z', '0'..'9', '-']) do Inc(NameEnd);
    Tag := LowerCase(Copy(Html, 2, NameEnd - 2));
    TagEnd := EndOfTag(NameEnd);
    Low := Copy(Html, 1, TagEnd);
    if (Pos(' data-pe-id="', Low) > 0) or (Pos(' data-pe-s="', Low) > 0) or (Pos(' data-lyn-k="', Low) > 0) then Exit;
    if LynIsVoidTag(Tag) then Exit(TagEnd = Length(Html));
    Depth := 1;
    I := TagEnd + 1;
    while I <= Length(Html) do
    begin
      if Html[I] <> '<' then begin Inc(I); Continue; end;
      if Copy(Html, I, 4) = '<!--' then
      begin
        I := PosEx('-->', Html, I);
        if I = 0 then Exit;
        Inc(I, 3);
        Continue;
      end;
      if (I < Length(Html)) and (Html[I + 1] = '/') then
      begin
        if (LowerCase(Copy(Html, I + 2, Length(Tag))) = Tag) and not ((Copy(Html, I + 2 + Length(Tag), 1) + ' ')[1] in ['a'..'z', 'A'..'Z', '0'..'9', '-']) then
        begin
          Dec(Depth);
          I := EndOfTag(I) + 1;
          if Depth = 0 then Exit(I > Length(Html));
          Continue;
        end;
      end
      else if (LowerCase(Copy(Html, I + 1, Length(Tag))) = Tag) and not ((Copy(Html, I + 1 + Length(Tag), 1) + ' ')[1] in ['a'..'z', 'A'..'Z', '0'..'9', '-']) then
        Inc(Depth);
      I := EndOfTag(I) + 1;
    end;
  end;

begin
  Html := Trim(Source);
  if SingleRoot then Result := Copy(Html, 1, NameEnd - 1) + ' ' + Attr + Copy(Html, NameEnd, Length(Html))
  else Result := '<div ' + Attr + ' style="display:contents">' + Html + '</div>';
end;

function LynLivePurpose: AnsiString;
begin
  Result := 'live:' + LynAuthId.AsStr;
end;

{ What stands in a page can be read by its visitor. The hash of a password never belongs there, also when a whole row of
  an account was made state }
function ForPage(const V: TLynVal): TLynVal;
const
  NEVER: array[0..4] of AnsiString = ('password_hash', 'passwordhash', 'pass_hash', 'remember_token', 'totp_secret');

  function Holds(const X: TLynVal; Deep: Integer): Boolean;
  var
    I: SizeInt;
  begin
    Result := False;
    if (Deep > 60) or not (X.Kind in [lvArr, lvObj]) then Exit;
    for I := 0 to X.Len - 1 do
      if X.Kind = lvArr then begin if Holds(X.At[I], Deep + 1) then Exit(True); end
      else if (IndexText(LynPairAt(X, I).Key, NEVER) >= 0) or Holds(LynPairAt(X, I).Val, Deep + 1) then Exit(True);
  end;

  function Without(const X: TLynVal; Deep: Integer): TLynVal;
  var
    I: SizeInt;
  begin
    if not Holds(X, Deep) then Exit(X);
    if X.Kind = lvArr then Result := LynArr else Result := LynObj;
    for I := 0 to X.Len - 1 do
      if X.Kind = lvArr then Result.Push(Without(X.At[I], Deep + 1))
      else if IndexText(LynPairAt(X, I).Key, NEVER) < 0 then Result[LynPairAt(X, I).Key] := Without(LynPairAt(X, I).Val, Deep + 1);
  end;

begin
  Result := Without(V, 0);
end;

function LynIslandClose(const CompName: AnsiString; const Markup: TLynNode; const StateObj, PropsObj, LiveObj: TLynVal): TLynNode;
var
  Id, Html: AnsiString;
  Payload, Props, Live: TLynVal;
  N, I: SizeInt;
  Ends: Int64;
begin
  N := High(GPageState.Islands);
  Id := GPageState.Islands[N].Id;
  Html := Markup.Html + GPageState.Islands[N].Rest;
  SetLength(GPageState.Islands, N);
  if Id = '' then
  begin
    // The browser draws it as part of the markup around it: it only needs to know the state it starts with
    if StateObj.Len = 0 then Exit(Markup);
    Exit(LynNodeRaw(WithRootAttr(Markup.Html, 'data-pe-s="' + LynEscapeHtml(ForPage(StateObj).ToJson) + '"')));
  end;
  N := Length(GPageState.UsedComponents);
  for I := 0 to High(GPageState.UsedComponents) do
    if GPageState.UsedComponents[I] = CompName then N := -1;
  if N >= 0 then
  begin
    SetLength(GPageState.UsedComponents, N + 1);
    GPageState.UsedComponents[N] := CompName;
  end;
  for I := 0 to PropsObj.Len - 1 do
    if LynPairAt(PropsObj, I).Val.Kind = lvRawHtml then
      raise Exception.Create('<' + CompName + '>: a value that its browser code reads is markup, which stays on the server. ' +
        'Put it between tags as it is, or in html={...}');
  Props := LynMerge(PropsObj, LynObj([LynStr('$i'), LynStr(Id)]));
  Payload := LynObj([LynStr('state'), ForPage(StateObj), LynStr('props'), ForPage(Props)]);
  if (LiveObj.Kind = lvObj) and (LiveObj.Len > 0) then
  begin
    // The page may listen to these channels and no others: it gets a signed name for each, and /_lyn/live knows them by
    // that. The same name all day, so that two tabs know that they follow the same channel
    Ends := (GPageState.StartedAt div 86400 + 2) * 86400;
    Live := LynObj;
    if GPageState.LiveCursor.IsNull then GPageState.LiveCursor := LynInt(LynLiveCursor(GPageState.StartedAt));
    for I := 0 to LiveObj.Len - 1 do
      Live[LynPairAt(LiveObj, I).Key] := LynObj([
        LynStr('channels'), LynArr([LynStr(LynSignValueUntil(LynPairAt(LiveObj, I).Val.AsStr, GLynConfig.AppKey, LynLivePurpose, Ends))]),
        LynStr('cursor'), GPageState.LiveCursor]);
    Payload['live'] := Live;
  end;
  Result.Html := WithRootAttr(Html, 'data-pe-id="' + Id + '" data-pe-comp="' + LynEscapeHtml(CompName) + '"') +
    '<script type="application/json" data-pe-state="' + Id + '">' + Payload.ToSafeJson + '</script>';
end;

function LynLoadRuntimeAsset(const AssetName: AnsiString): AnsiString;
var
  Dir, Full: AnsiString;
begin
  // They don't change while the program runs
  EnterCriticalSection(GAssetLock);
  try
    if GAssetCache.Has(AssetName) then Exit(GAssetCache.GetStr(AssetName));
  finally
    LeaveCriticalSection(GAssetLock);
  end;
  Dir := GLynApp.RuntimeDistDir;
  if Dir = '' then Dir := LynFindRuntimeDistDir;
  if not LynResolveSafePath(Dir, AssetName, Full) or not FileExists(Full) then Exit('');
  Result := LynReadFileText(Full);
  EnterCriticalSection(GAssetLock);
  try
    GAssetCache[AssetName] := LynStr(Result);
  finally
    LeaveCriticalSection(GAssetLock);
  end;
end;

{ A module of runtime/ that the page needs: without it the page would only seem to work }
function NeededAsset(const Name: AnsiString): AnsiString;
begin
  Result := LynLoadRuntimeAsset(Name);
  if Result = '' then raise Exception.Create('runtime/dist has no ' + Name + ': build it with node runtime/build.mjs, or name the folder in LYN_RUNTIME_DIST');
end;

function BuildTreeShakenPascalBuiltins(const Needed: TStringArray): AnsiString;
var
  RawJson: AnsiString;
  Spec, HelpersObj, FnsObj, NeedsObj: TLynVal;
  Ok: Boolean;
  Queue: TStringList;
  I, QIdx: Integer;
  Item, DepName, Params: AnsiString;
  Deps: TLynVal;
  SB: TStringBuilder;
  FirstFn: Boolean;
begin
  if Length(Needed) = 0 then Exit('');
  RawJson := NeededAsset('pascal.json');
  EnterCriticalSection(GAssetLock);
  try
    if GPascalSpec.Kind <> lvObj then GPascalSpec := LynJsonDecode(RawJson, Ok);
    Spec := GPascalSpec;
  finally
    LeaveCriticalSection(GAssetLock);
  end;
  if Spec.Kind <> lvObj then raise Exception.Create('runtime/dist/pascal.json isn''t valid JSON');
  HelpersObj := Spec['helpers'];
  FnsObj := Spec['functions'];
  NeedsObj := Spec['needs'];
  Params := Spec.GetStr('params', '{php}');

  Queue := TStringList.Create;
  SB := TStringBuilder.Create(512);
  try
    for I := 0 to High(Needed) do
      if Queue.IndexOf(Needed[I]) < 0 then Queue.Add(Needed[I]);
    QIdx := 0;
    while QIdx < Queue.Count do
    begin
      Item := Queue[QIdx];
      if NeedsObj.Has(Item) and (NeedsObj[Item].Kind = lvArr) then
      begin
        Deps := NeedsObj[Item];
        for I := 0 to Deps.Len - 1 do
        begin
          DepName := Deps.At[I].AsStr;
          if (DepName <> '') and (Queue.IndexOf(DepName) < 0) then Queue.Add(DepName);
        end;
      end;
      Inc(QIdx);
    end;

    SB.Append('__pe.pas = Object.assign(__pe.pas || {}, ((' + Params + ') => {' + #10);
    for I := 0 to Queue.Count - 1 do
      if HelpersObj.Has(Queue[I]) then
        SB.Append(HelpersObj.GetStr(Queue[I]) + ';' + #10);
    SB.Append('const pas = {');
    FirstFn := True;
    for I := 0 to Queue.Count - 1 do
      if FnsObj.Has(Queue[I]) then
      begin
        if not FirstFn then SB.Append(',');
        FirstFn := False;
        SB.Append(FnsObj.GetStr(Queue[I]));
      end
      else if not HelpersObj.Has(Queue[I]) then
        raise Exception.Create('runtime/dist/pascal.json has no ' + Queue[I] + '(): build it again with node runtime/build.mjs');
    SB.Append('}; return pas; })({ php: __pe.php }));' + #10);
    Result := SB.ToString;
  finally
    Queue.Free;
    SB.Free;
  end;
end;

{ The JavaScript of the components on the page, and of what they use }
function LynBuildPageJsBundle(out Modules: TLynModules): AnsiString;
var
  Builtins, Wanted: TStringArray;
  I, J, K: SizeInt;
  Islands, Pieces: AnsiString;

  procedure Want(const Name: AnsiString);
  var
    N: SizeInt;
  begin
    for N := 0 to High(Wanted) do
      if Wanted[N] = Name then Exit;
    SetLength(Wanted, Length(Wanted) + 1);
    Wanted[High(Wanted)] := Name;
  end;

  procedure Use(const Name: AnsiString);
  var
    N: SizeInt;
  begin
    for N := 0 to High(Builtins) do
      if Builtins[N] = Name then Exit;
    SetLength(Builtins, Length(Builtins) + 1);
    Builtins[High(Builtins)] := Name;
  end;

begin
  Modules := [];
  Builtins := nil;
  Wanted := nil;
  Islands := '';
  Pieces := '';
  for I := 0 to High(GPageState.UsedComponents) do Want(GPageState.UsedComponents[I]);
  I := 0;
  while I < Length(Wanted) do
  begin
    for J := 0 to High(GLynApp.CompAssets) do
      if (GLynApp.CompAssets[J].Name = Wanted[I]) and (GLynApp.CompAssets[J].JsCode <> '') then
      begin
        Modules := Modules + GLynApp.CompAssets[J].Modules;
        for K := 0 to High(GLynApp.CompAssets[J].Builtins) do Use(GLynApp.CompAssets[J].Builtins[K]);
        for K := 0 to High(GLynApp.CompAssets[J].Assets) do Want(GLynApp.CompAssets[J].Assets[K]);
        if Pos(':', Wanted[I]) > 0 then Pieces := Pieces + GLynApp.CompAssets[J].JsCode
        else Islands := Islands + GLynApp.CompAssets[J].JsCode;
        Break;
      end;
    Inc(I);
  end;
  if Islands = '' then Exit('');
  // An island can start as soon as it is registered, so what it uses comes first
  Result := BuildTreeShakenPascalBuiltins(Builtins) + Pieces + Islands;
end;

{ Of the browser's part: a page that is open with another one is loaded anew }
function RuntimeVersion: AnsiString;
begin
  EnterCriticalSection(GAssetLock);
  try
    if GRuntimeVersion = '' then
      GRuntimeVersion := Copy(LynSha256Hex(LynLoadRuntimeAsset('lyn.js') + #0 + LynLoadRuntimeAsset('nav.js')), 1, 12);
    Result := GRuntimeVersion;
  finally
    LeaveCriticalSection(GAssetLock);
  end;
end;

function LynRenderDocument(const BodyHtml: AnsiString; const Req: TLynRequest; const Cfg: TLynConfig): AnsiString;
var
  CompJs, MetaHtml, HeadHtml, ScriptsHtml, Title, LowBody, NonceAttr: AnsiString;
  Modules: TLynModules;
  HasJs, Hot: Boolean;
  Why: AnsiString;
  ModSB: TStringBuilder;
  Idx: SizeInt;
begin
  CompJs := LynBuildPageJsBundle(Modules);
  HasJs := CompJs <> '';
  NonceAttr := ' nonce="' + LynEscapeHtml(Req.CspNonce) + '"';

  MetaHtml := '';
  if Cfg.NavMode = 'spa' then
    MetaHtml := MetaHtml + '<meta name="lyn-navigation" content="spa">' + #10 +
      '<meta name="lyn-layouts" content="' + LynEscapeHtml(GPageState.Layouts) + '">' + #10 +
      '<meta name="lyn-version" content="' + RuntimeVersion + '">' + #10 +
      '<style' + NonceAttr + '>lyn-slot{display:contents}</style>' + #10;
  Hot := Cfg.AppDebug and (LynEnv('LYN_DEV', '') = '1') and LynIsDevVisitor(Req, Cfg, Why);
  if Hot then
    MetaHtml := MetaHtml + '<meta name="lyn-hmr" content="/_lyn/hmr">' + #10;
  if HasJs and (GPageState.ContextValues.Kind = lvObj) and (GPageState.ContextValues.Len > 0) then
    MetaHtml := MetaHtml + '<script type="application/json" data-pe-context>' + GPageState.ContextValues.ToSafeJson + '</script>' + #10;

  HeadHtml := LynPageRenderHead;

  ScriptsHtml := '';
  if not HasJs and (Hot or (Cfg.NavMode = 'spa')) then
    ScriptsHtml := '<script' + NonceAttr + ' data-lyn-runtime src="/_lyn/assets/lyn.js"></script>' + #10;
  if HasJs then
  begin
    ModSB := TStringBuilder.Create(2048);
    try
      ScriptsHtml := '<script' + NonceAttr + ' data-lyn-runtime src="/_lyn/assets/lyn.js"></script>' + #10;
      if lmBlocks in Modules then ModSB.Append(NeededAsset('blocks.js') + #10);
      if lmComponents in Modules then ModSB.Append(NeededAsset('components.js') + #10);
      if lmContext in Modules then ModSB.Append(NeededAsset('context.js') + #10);
      if lmLive in Modules then ModSB.Append(NeededAsset('live.js') + #10);
      if lmCall in Modules then ModSB.Append(NeededAsset('call.js') + #10);
      if lmServer in Modules then ModSB.Append(NeededAsset('server.js') + #10);
      ModSB.Append(CompJs);
      ScriptsHtml := ScriptsHtml + '<script' + NonceAttr + ' data-lyn-components>' + ModSB.ToString + '</script>' + #10;
    finally
      ModSB.Free;
    end;
  end;

  if Hot or (Cfg.NavMode = 'spa') or (lmNav in Modules) then
    ScriptsHtml := ScriptsHtml + '<script' + NonceAttr + ' data-lyn-runtime src="/_lyn/assets/nav.js"></script>' + #10;
  if Hot then
    ScriptsHtml := ScriptsHtml + '<script' + NonceAttr + ' data-lyn-runtime src="/_lyn/assets/hmr.js"></script>' + #10;

  LowBody := LowerCase(BodyHtml);
  if Pos('<html', LowBody) > 0 then
  begin
    Result := BodyHtml;
    if Copy(LowBody, 1, 9) <> '<!doctype' then
    begin
      Result := '<!DOCTYPE html>' + #10 + Result;
      LowBody := '<!doctype html>' + #10 + LowBody;
    end;
    Idx := Pos('</head>', LowBody);
    if (Idx > 0) and GPageState.HasTitle and (Pos('<title', LowBody) = 0) then
      MetaHtml := '<title>' + LynEscapeHtml(GPageState.Title) + '</title>' + #10 + MetaHtml;
    if Idx > 0 then
      Result := Copy(Result, 1, Idx - 1) + MetaHtml + HeadHtml + Copy(Result, Idx, Length(Result));
    LowBody := LowerCase(Result);
    Idx := RPos('</body>', LowBody);
    if Idx > 0 then
      Result := Copy(Result, 1, Idx - 1) + ScriptsHtml + Copy(Result, Idx, Length(Result));
  end
  else
  begin
    if GPageState.HasTitle then Title := GPageState.Title else if GLynConfig.AppName <> '' then Title := GLynConfig.AppName else Title := 'Lyn Pascal';
    Result :=
      '<!DOCTYPE html>' + #10 +
      '<html lang="en">' + #10 +
      '<head>' + #10 +
      '<meta charset="utf-8">' + #10 +
      '<meta name="viewport" content="width=device-width, initial-scale=1">' + #10 +
      '<title>' + LynEscapeHtml(Title) + '</title>' + #10 +
      MetaHtml + HeadHtml +
      '</head>' + #10 +
      '<body>' + #10 +
      IfThen(Cfg.NavMode = 'spa', '<lyn-slot data-pe-slot="">' + BodyHtml + '</lyn-slot>', BodyHtml) + #10 +
      ScriptsHtml +
      '</body>' + #10 +
      '</html>';
  end;
end;

function LynDevError: AnsiString;
var
  F: AnsiString;
begin
  Result := '';
  if LynEnv('LYN_DEV', '') <> '1' then Exit;
  F := LynJoinPath(LynJoinPath(GLynConfig.RootDir, GLynConfig.CacheDir), 'dev-error');
  if FileExists(F) then Result := LynReadFileText(F);
end;

function LynHotFingerprint: TLynVal;
var
  Css, Err: AnsiString;

  procedure Walk(const Dir: AnsiString; Depth: Integer);
  var
    SR: TSearchRec;
  begin
    if (Depth > 6) or (FindFirst(LynJoinPath(Dir, '*'), faAnyFile, SR) <> 0) then Exit;
    try
      repeat
        if SR.Name[1] = '.' then Continue;
        if SR.Attr and faDirectory <> 0 then Walk(LynJoinPath(Dir, SR.Name), Depth + 1)
        else if LowerCase(ExtractFileExt(SR.Name)) = '.css' then Css := Css + SR.Name + ':' + IntToStr(SR.Size) + ':' + IntToStr(SR.Time) + ';';
      until FindNext(SR) <> 0;
    finally
      FindClose(SR);
    end;
  end;

begin
  Css := '';
  Walk(LynJoinPath(GLynConfig.RootDir, GLynConfig.PublicDir), 0);
  Err := LynDevError;
  if Err <> '' then Err := LynSha256Hex(Err);
  Result := LynObj([LynStr('code'), LynStr(GLynApp.HmrVersion + Err), LynStr('css'), LynStr(LynSha256Hex(Css))]);
end;

function LynIf(Cond: Boolean; const A, B: TLynNode): TLynNode;
begin
  if Cond then Result := A else Result := B;
end;

function LynIfVal(Cond: Boolean; const A, B: TLynVal): TLynVal;
begin
  if Cond then Result := A else Result := B;
end;

initialization
  InitCriticalSection(GAssetLock);
  GAssetCache := LynObj;
  LynAppReset;

finalization
  DoneCriticalSection(GAssetLock);

end.
