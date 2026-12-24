unit lyn_admin;

{$mode objfpc}{$H+}

{ The Admin Console at /_lyn/admin: panels for the functions and addresses marked with @Admin, and who may do what. Its
  page is the same file in every port of Lyn. }

interface

uses
  SysUtils, Classes, StrUtils, Math,
  lyn_types, lyn_config, lyn_crypto, lyn_visitor, lyn_http, lyn_auth, lyn_db, lyn_runtime, lyn_html, lyn_mask, lyn_port;

type
  { Gets the values by their names }
  TLynAdminFn = function(const Args: TLynVal): TLynVal;

function LynHandleAdmin(const Req: TLynRequest; const Cfg: TLynConfig): TLynResponse;
{ How a tab looks. Call both of these while the app starts, in BootstrapInit }
procedure LynAdminGroup(const Name: AnsiString; const Icon: AnsiString = ''; Order: Integer = 100; const Description: AnsiString = '');
{ A panel for a function that has no annotation. Options: group, type, title, description, icon, order, groupOrder, ability,
  params ('tag, dry_run:bool'), fields, columns, confirm, danger, autoLoad, submitLabel }
procedure LynAdminRegister(const Id: AnsiString; const Options: TLynVal; Fn: TLynAdminFn);
{ Forgets both: for tests }
procedure LynAdminReset;
{ Whether this request looked at the console's session }
function LynAdminSignedIn: Boolean;

implementation

const
  PREFIX = '/_lyn/admin';
  READS: array[0..4] of AnsiString = ('table', 'stats', 'log', 'detail', 'chart');

type
  TPanel = record
    Item: TLynVal;
    Kind: (paRoute, paRpc, paOwn);
    Index: SizeInt;
    Ability, Role, Perm: AnsiString;
    HasGate: Boolean;              // something says who may
    GroupOrder: Integer;           // -1: nothing said
    GroupIcon, GroupText: AnsiString;
  end;
  TPanels = array of TPanel;
  TAccess = (acOk, acLogin, acDenied, acDown);
  TOwn = record
    Id: AnsiString;
    Options: TLynVal;
    Fn: TLynAdminFn;
  end;

var
  GOwn: array of TOwn;
  GGroups: TLynVal;

procedure LynAdminReset;
begin
  GOwn := nil;
  GGroups := LynArr;
end;

procedure LynAdminGroup(const Name, Icon: AnsiString; Order: Integer; const Description: AnsiString);
begin
  if GGroups.Kind <> lvArr then GGroups := LynArr;
  GGroups.Push(LynObj([LynStr('name'), LynStr(Name), LynStr('icon'), LynStr(Icon), LynStr('order'), LynInt(Order), LynStr('description'), LynStr(Description)]));
end;

procedure LynAdminRegister(const Id: AnsiString; const Options: TLynVal; Fn: TLynAdminFn);
var
  I: SizeInt;
begin
  if (Id = '') or not Assigned(Fn) then raise Exception.Create('LynAdminRegister needs a name and a function');
  for I := 0 to High(GOwn) do
    if GOwn[I].Id = Id then raise Exception.Create('LynAdminRegister: "' + Id + '" is there twice');
  SetLength(GOwn, Length(GOwn) + 1);
  GOwn[High(GOwn)].Id := Id;
  if Options.Kind = lvObj then GOwn[High(GOwn)].Options := Options.Clone else GOwn[High(GOwn)].Options := LynObj;
  GOwn[High(GOwn)].Fn := Fn;
end;

function OrNull(const S: AnsiString): TLynVal;
begin
  if S = '' then Result := LynNull else Result := LynStr(S);
end;

function ErrJson(const Msg: AnsiString; Status: Integer): TLynResponse;
begin
  Result := LynResJson(LynObj([LynStr('ok'), LynBool(False), LynStr('error'), LynStr(LynMaskMessage(Msg))]), Status);
end;

procedure Refuse(Status: Integer; const Msg: AnsiString);
begin
  raise ELynRpcError.Create(Status, Msg);
end;

function IsAdminRole(const Role: AnsiString): Boolean;
begin
  Result := AnsiIndexStr(LowerCase(Trim(Role)), ['admin', 'super', 'superadmin', 'super_admin', 'owner']) >= 0;
end;

{ ---- what the console shows ---- }

function OneOf(const Low: AnsiString; const Parts: array of AnsiString): Boolean;
var
  P: AnsiString;
begin
  Result := False;
  for P in Parts do Result := Result or (Pos(P, Low) > 0);
end;

function StartsWith(const Low: AnsiString; const Parts: array of AnsiString): Boolean;
var
  P: AnsiString;
begin
  Result := False;
  for P in Parts do Result := Result or (Copy(Low, 1, Length(P)) = P);
end;

function Humanized(const S: AnsiString): AnsiString;
var
  I: SizeInt;
begin
  Result := '';
  for I := 1 to Length(S) do
    if S[I] in ['_', '-', '.', ' '] then
    begin
      if (Result <> '') and (Result[Length(Result)] <> ' ') then Result := Result + ' ';
    end
    else if (Result = '') or (Result[Length(Result)] = ' ') then Result := Result + UpCase(S[I])
    else if (S[I] in ['A'..'Z']) and (I > 1) and (S[I - 1] in ['a'..'z', '0'..'9']) then Result := Result + ' ' + S[I]
    else Result := Result + S[I];
  Result := Trim(Result);
end;

function Slugged(const S: AnsiString): AnsiString;
var
  C: Char;
begin
  Result := '';
  for C in LowerCase(S) do
    if C in ['a'..'z', '0'..'9'] then Result := Result + C
    else if (Result <> '') and (Result[Length(Result)] <> '-') then Result := Result + '-';
  Result := TrimSet(Result, ['-']);
  if Result = '' then Result := 'group';
end;

{ Named: the name alone says it. A name like clear_log is about a log and still an action, so what starts it counts last }
function TypeOf(const Fn, Method: AnsiString; HasParams, Annotated: Boolean): AnsiString;
var
  Low: AnsiString;
begin
  Low := LowerCase(Fn);
  if StartsWith(Low, ['import_', 'bulk_import']) then Exit('import');
  if (Method = 'DELETE') or StartsWith(Low, ['delete_', 'remove_', 'purge_', 'prune_', 'clear_', 'reset_', 'flush_', 'run_', 'trigger_', 'dispatch_', 'revoke_', 'suspend_', 'ban_']) then Exit('action');
  if OneOf(Low, ['stats', 'metrics', 'kpi', 'summary', 'overview', 'counts']) then Exit('stats');
  if OneOf('_' + Low + '_', ['audit', '_log_', '_logs_', 'activity', 'activities', '_events_', '_feed_', 'history']) then Exit('log');
  if OneOf(Low, ['chart', 'breakdown', 'series', 'trend', 'distribution']) then Exit('chart');
  if OneOf('_' + Low + '_', ['health', '_status_', '_info_', '_config_', '_detail', 'inspect']) or StartsWith(Low, ['get_', 'show_']) then Exit('detail');
  if (Method = 'GET') or StartsWith(Low, ['list_', 'all_', 'search_', 'find_', 'browse_', 'fetch_']) then Exit('table');
  if Annotated and (Method = '') then Exit('table');
  if HasParams then Result := 'form' else Result := 'action';
end;

function InputOf(const Name, Kind: AnsiString): AnsiString;
var
  Low: AnsiString;
begin
  if Kind = 'file' then Exit('file');
  if Kind = 'bool' then Exit('checkbox');
  if (Kind = 'int') or (Kind = 'float') then Exit('number');
  if (Kind = 'mixed') or (Kind = 'array') then Exit('json');
  Low := LowerCase(Name);
  if OneOf(Low, ['password', 'passwd', 'secret', 'token']) then Exit('password');
  if Pos('email', Low) > 0 then Exit('email');
  if (Low = 'date') or EndsStr('_date', Low) then Exit('date');
  if (Low = 'url') or EndsStr('_url', Low) or OneOf(Low, ['website', 'webhook']) then Exit('url');
  if OneOf(Low, ['body', 'content', 'description', 'notes', 'message', 'reason', 'sql', 'json', 'payload', 'markdown', 'html']) then Exit('textarea');
  Result := 'text';
end;

{ int float bool string array mixed (and file) for a type of Pascal, or the word in params= }
function KindOf(const PascalType: AnsiString): AnsiString;
begin
  case LowerCase(Trim(PascalType)) of
    'int', 'integer', 'int64', 'longint', 'cardinal', 'word', 'byte', 'smallint', 'qword', 'longword', 'sizeint', 'shortint', 'number': Result := 'int';
    'float', 'double', 'single', 'extended', 'currency', 'real': Result := 'float';
    'bool', 'boolean': Result := 'bool';
    'array', 'tstringarray': Result := 'array';
    'file': Result := 'file';
    'mixed', 'json', 'tlynval': Result := 'mixed';
  else
    Result := 'string';
  end;
end;

{ A default as it stands in the source ('all', True, 10), or as a text in @Field }
function DefaultOf(const Text, Kind: AnsiString): TLynVal;
var
  S: AnsiString;
  N: Int64;
  F: Double;
  FS: TFormatSettings;
begin
  S := Trim(Text);
  if (Length(S) >= 2) and (S[1] = '''') and (S[Length(S)] = '''') then S := StringReplace(Copy(S, 2, Length(S) - 2), '''''', '''', [rfReplaceAll]);
  if Text = '' then Exit(LynNull);
  FS := DefaultFormatSettings;
  FS.DecimalSeparator := '.';
  if Kind = 'bool' then Exit(LynBool(SameText(S, 'true') or (S = '1')));
  if (Kind = 'int') and TryStrToInt64(S, N) then Exit(LynInt(N));
  if (Kind = 'float') and TryStrToFloat(S, F, FS) then Exit(LynFloat(F));
  if Kind = 'mixed' then
    if SameText(S, 'LynNull') or SameText(S, 'null') then Exit(LynNull);
  Result := LynStr(S);
end;

function OptionsOf(const V: TLynVal): TLynVal;
var
  Part: AnsiString;
  I, P: SizeInt;
  List: TStringArray;
begin
  Result := LynArr;
  List := nil;
  if V.Kind = lvStr then List := SplitString(V.AsStr, ',')
  else if V.Kind = lvArr then
  begin
    SetLength(List, V.Len);
    for I := 0 to V.Len - 1 do List[I] := V.At[I].AsStr;
  end;
  for Part in List do
  begin
    P := Pos('=', Part);
    if Trim(Part) = '' then Continue;
    if P > 0 then Result.Push(LynObj([LynStr('value'), LynStr(Trim(Copy(Part, 1, P - 1))), LynStr('label'), LynStr(Trim(Copy(Part, P + 1, Length(Part))))]))
    else Result.Push(LynObj([LynStr('value'), LynStr(Trim(Part)), LynStr('label'), LynStr(Humanized(Trim(Part)))]));
  end;
end;

function Truth(const V: TLynVal; Def: Boolean): Boolean;
begin
  if V.IsNull then Exit(Def);
  if V.Kind = lvStr then Exit(SameText(V.AsStr, 'true') or (V.AsStr = '1') or SameText(V.AsStr, 'yes'));
  Result := V.AsBool;
end;

{ Preset: the default as text, '' for none }
function Param(const Name, Kind, Source, Preset: AnsiString; Required: Boolean; const Fields: TLynVal): TLynVal;
var
  F, Def, Opts: TLynVal;
  Input, Value: AnsiString;

  function Bound(const Key: AnsiString): TLynVal;
  begin
    Result := F[Key];
    if not (Result.Kind in [lvInt, lvFloat, lvStr]) then Result := LynNull;
  end;

begin
  F := Fields[Name];
  if F.Kind <> lvObj then F := LynObj;
  Def := DefaultOf(Preset, Kind);
  if F['default'].Kind = lvStr then Def := DefaultOf(F.GetStr('default'), Kind) else if not F['default'].IsNull then Def := F['default'];
  Opts := OptionsOf(F['options']);
  Input := F.GetStr('input', StrUtils.IfThen(Opts.Len > 0, 'select', InputOf(Name, Kind)));
  Value := StrUtils.IfThen(Kind = 'file', 'mixed', Kind);
  Required := Truth(F['required'], Required and Def.IsNull);
  Result := LynObj([LynStr('name'), LynStr(Name), LynStr('label'), LynStr(F.GetStr('label', Humanized(Name))), LynStr('valueType'), LynStr(Value), LynStr('input'), LynStr(Input),
    LynStr('source'), LynStr(StrUtils.IfThen(Kind = 'file', 'file', Source)), LynStr('required'), LynBool(Required), LynStr('nullable'), LynBool(not Required and Def.IsNull),
    LynStr('default'), Def, LynStr('placeholder'), LynStr(F.GetStr('placeholder')), LynStr('help'), LynStr(F.GetStr('help')), LynStr('options'), Opts,
    LynStr('min'), Bound('min'), LynStr('max'), Bound('max'), LynStr('step'), Bound('step'), LynStr('rows'), LynInt(Max(1, F.GetInt('rows', 3)))]);
  if Result['step'].IsNull then
    if Kind = 'int' then Result['step'] := LynStr('1') else if Kind = 'float' then Result['step'] := LynStr('any');
end;

procedure AddParams(const Spec, Source: AnsiString; const Into, Fields: TLynVal);
var
  Part, Name, Kind: AnsiString;
  P, I: SizeInt;
  Known, Must: Boolean;
begin
  for Part in SplitString(Spec, ',') do
  begin
    P := Pos(':', Part + ':');
    Name := Trim(Copy(Part, 1, P - 1));
    Kind := Trim(Copy(Part, P + 1, Length(Part)));
    if Name = '' then Continue;
    // name:text! : it has to be there
    Must := (Kind <> '') and (Kind[Length(Kind)] = '!') or (Name[Length(Name)] = '!');
    Name := TrimRightSet(Name, ['!']);
    Kind := TrimRightSet(Kind, ['!']);
    Known := False;
    for I := 0 to Into.Len - 1 do Known := Known or (Into.At[I].GetStr('name') = Name);
    if not Known then Into.Push(Param(Name, KindOf(StrUtils.IfThen(Kind = '', 'text', Kind)), Source, StrUtils.IfThen(LowerCase(Copy(Kind, 1, 4)) = 'bool', 'False'), Must, Fields));
  end;
end;

function LabelOf(const PanelType: AnsiString): AnsiString;
begin
  case PanelType of
    'table', 'log': Result := 'Load';
    'stats', 'chart', 'detail': Result := 'Fetch';
    'form': Result := 'Submit';
    'action': Result := 'Run Action';
    'import': Result := 'Import CSV';
  else
    Result := 'Execute';
  end;
end;

{ What @Admin or the options say, over what the name and the address say }
function Panel(const Id, Kind, Fn, Method: AnsiString; const Path: TLynVal; const Given, Params, Attrs: TLynVal; const Source, Discovery, InGroup: AnsiString): TPanel;
var
  T, Title, Low: AnsiString;
  Danger, Needs, Annotated, Upload: Boolean;
  Columns, GroupOrder: TLynVal;
  I: SizeInt;
  One: AnsiString;

  function Said(const Key: AnsiString): AnsiString;
  begin
    // (annotations keep their names in small letters)
    Result := Given.GetStr(Key, Given.GetStr(LowerCase(Key)));
  end;

  function SaidVal(const Key: AnsiString): TLynVal;
  begin
    Result := Given[Key];
    if Result.IsNull then Result := Given[LowerCase(Key)];
  end;

begin
  Result := Default(TPanel);
  Annotated := (Discovery = 'attribute') or (Discovery = 'registered');
  T := LowerCase(Said('type'));
  if AnsiIndexStr(T, ['table', 'stats', 'chart', 'log', 'detail', 'form', 'import', 'action', 'custom']) < 0 then
    T := TypeOf(Fn, StrUtils.IfThen(Kind = 'endpoint', Method), Params.Len > 0, Annotated);
  Title := Said('title');
  if Title = '' then Title := Humanized(Fn);
  Low := LowerCase(Fn);
  Danger := Truth(Given['danger'], not Annotated and ((Method = 'DELETE') or OneOf(Low, ['delete', 'remove', 'purge', 'prune', 'flush', 'revoke', 'reset', 'drop', 'destroy', 'suspend']) or StartsWith(Low, ['ban_'])));
  Needs := False;
  Upload := False;
  for I := 0 to Params.Len - 1 do
  begin
    Needs := Needs or Params.At[I].GetBool('required');
    Upload := Upload or (Params.At[I].GetStr('source') = 'file');
  end;
  Columns := LynArr;
  if Given['columns'].Kind = lvArr then Columns := Given['columns']
  else
    for One in SplitString(Said('columns'), ',') do
      if Trim(One) <> '' then Columns.Push(LynStr(Trim(One)));
  Result.GroupOrder := -1;
  GroupOrder := SaidVal('groupOrder');
  if TryStrToInt(GroupOrder.AsStr, Result.GroupOrder) then GroupOrder := LynInt(Result.GroupOrder)
  else
  begin
    Result.GroupOrder := -1;
    GroupOrder := LynNull;
  end;
  Result.GroupIcon := Said('groupIcon');
  Result.GroupText := Said('groupDescription');
  Result.Item := LynObj([LynStr('id'), LynStr(Id), LynStr('kind'), LynStr(Kind), LynStr('group'), LynStr(StrUtils.IfThen(Trim(Said('group')) <> '', Trim(Said('group')), InGroup)), LynStr('groupSlug'), LynStr(''),
    LynStr('groupOrder'), GroupOrder, LynStr('type'), LynStr(T), LynStr('title'), LynStr(Title), LynStr('description'), LynStr(Said('description')), LynStr('icon'), LynStr(Said('icon')),
    LynStr('order'), LynInt(StrToIntDef(Said('order'), 100)), LynStr('ability'), LynNull, LynStr('method'), LynStr(Method), LynStr('path'), Path, LynStr('fn'), LynStr(Fn),
    LynStr('placeholders'), LynArr, LynStr('hasUpload'), LynBool(Upload), LynStr('columns'), Columns, LynStr('attributes'), Attrs, LynStr('source'), LynStr(Source), LynStr('confirm'), LynNull,
    LynStr('danger'), LynBool(Danger), LynStr('autoLoad'), LynBool(Truth(SaidVal('autoLoad'), (AnsiIndexStr(T, READS) >= 0) and not Needs)), LynStr('submitLabel'), LynStr(LabelOf(T)),
    LynStr('discovery'), LynStr(Discovery), LynStr('params'), Params]);
  if Said('confirm') <> '' then Result.Item['confirm'] := LynStr(Said('confirm'))
  else if Danger and not Annotated then Result.Item['confirm'] := LynStr('Are you sure you want to run ' + Title + '?');
  if Said('submitLabel') <> '' then Result.Item['submitLabel'] := LynStr(Said('submitLabel'));
  Result.Ability := Said('ability');
end;

{ /api/admin/reports/summary -> Reports }
function GroupOfPath(const Path: AnsiString): AnsiString;
var
  Seg: AnsiString;
begin
  for Seg in SplitString(Path, '/') do
    if (Seg <> '') and (Seg <> 'api') and (Seg <> 'admin') and not (Seg[1] in ['[', '{', ':']) then Exit(Humanized(Seg));
  Result := 'General';
end;

function AttributesOf(const Meta: TLynVal; HasAuth: Boolean; const Role, Perm: AnsiString): TLynVal;
begin
  if Meta['attributes'].Kind = lvArr then Exit(Meta['attributes']);
  Result := LynArr;
  if HasAuth then Result.Push(LynStr('@Auth' + StrUtils.IfThen(Role <> '', '(''' + Role + ''')')));
  if Perm <> '' then Result.Push(LynStr('@Permission(''' + Perm + ''')'));
end;

function SourceOf(const Meta: TLynVal; const Fn: AnsiString): AnsiString;
begin
  Result := Meta.GetStr('file');
  if Result = '' then Result := Fn else Result := Result + ':' + Meta.GetStr('line', '1');
end;

procedure Gate(var P: TPanel; const Role, Perm: AnsiString; HasAuth, IsPublic: Boolean);
begin
  P.Role := Role;
  P.Perm := Perm;
  P.HasGate := HasAuth or IsPublic or (Role <> '') or (Perm <> '') or (P.Ability <> '');
  if P.Ability <> '' then P.Item['ability'] := LynStr(P.Ability)
  else if Perm <> '' then P.Item['ability'] := LynStr(Perm)
  else P.Item['ability'] := OrNull(Role);
end;

function Discovered(const Cfg: TLynConfig): TPanels;
var
  Auto, All: Boolean;
  Settings: TLynVal;

  procedure Add(const P: TPanel);
  begin
    SetLength(Result, Length(Result) + 1);
    Result[High(Result)] := P;
  end;

  function HowFound(const Admin: TLynVal; const Fn, Role, Perm, Path: AnsiString): AnsiString;
  begin
    if Admin.Kind = lvObj then
    begin
      if Truth(Admin['hidden'], False) then Exit('');
      Exit('attribute');
    end;
    if Auto and (StartsWith(LowerCase(Fn), ['admin_']) or (Pos('admin', LowerCase(Role)) > 0) or (Pos('admin', LowerCase(Perm)) > 0) or
      (Path = '/admin') or (Path = '/api/admin') or StartsWith(Path, ['/admin/', '/api/admin/']) or (Pos('/admin/', Path) > 0)) then Exit('convention');
    if All then Result := 'all' else Result := '';
  end;

var
  I, J: SizeInt;
  R: TLynApiRoute;
  F: TLynRpcReg;
  Meta, Admin, Fields, Params, Places, One: TLynVal;
  How, Path, Seg, Shown, Name, Method: AnsiString;
  P: TPanel;
begin
  Result := nil;
  Settings := Cfg.RawJson['admin'];
  if Settings.Kind <> lvObj then Settings := LynObj;
  Auto := Settings.GetBool('autoDiscover', True);
  All := Settings.GetBool('includeAll');
  for I := 0 to High(GLynApp.ApiRoutes) do
  begin
    R := GLynApp.ApiRoutes[I];
    Meta := LynMetaOf('route', R.Name);
    Admin := Meta['admin'];
    How := HowFound(Admin, R.Name, R.AuthRole, R.PermKey, R.Pattern);
    if How = '' then Continue;
    if Admin.Kind <> lvObj then Admin := LynObj;
    Fields := Admin.Get('fields', LynObj);
    Params := LynArr;
    Places := LynArr;
    Path := '';
    for Seg in SplitString(Copy(R.Pattern, 2, Length(R.Pattern)), '/') do
    begin
      Name := '';
      if (Length(Seg) > 2) and (Seg[1] in ['[', '{']) then Name := Copy(Seg, 2, Length(Seg) - 2) else if (Length(Seg) > 1) and (Seg[1] = ':') then Name := Copy(Seg, 2, Length(Seg));
      if Pos(':', Name) > 0 then Name := Copy(Name, 1, Pos(':', Name) - 1);
      Name := TrimLeftSet(Name, ['.', '*']);
      if Name = '' then Path := Path + '/' + Seg
      else
      begin
        Path := Path + '/{' + Name + '}';
        Places.Push(LynStr(Name));
        Params.Push(Param(Name, 'string', 'path', '', True, Fields));
      end;
    end;
    Method := R.Method;
    if (Method = '*') or (Method = 'ANY') then Method := 'GET';
    AddParams(Admin.GetStr('params'), StrUtils.IfThen((Method = 'GET') or (Method = 'DELETE'), 'query', 'body'), Params, Fields);
    P := Panel('endpoint:' + Method + ':' + Path, 'endpoint', R.Name, Method, LynStr(Path), Admin, Params, AttributesOf(Meta, R.HasAuth, R.AuthRole, R.PermKey), SourceOf(Meta, R.Name), How,
      StrUtils.IfThen(How = 'attribute', 'General', GroupOfPath(R.Pattern)));
    P.Item['placeholders'] := Places;
    P.Kind := paRoute;
    P.Index := I;
    Gate(P, R.AuthRole, R.PermKey, R.HasAuth, True);
    // (an address without a guard is open to everybody already)
    Add(P);
  end;
  for I := 0 to High(GLynApp.Rpcs) do
  begin
    F := GLynApp.Rpcs[I];
    Meta := LynMetaOf('rpc', F.Name);
    Admin := Meta['admin'];
    if (Admin.Kind <> lvObj) and F.HasAdmin then
      Admin := LynObj([LynStr('group'), LynStr(F.AdminGroup), LynStr('type'), LynStr(F.AdminType), LynStr('title'), LynStr(F.AdminTitle), LynStr('order'), LynInt(F.AdminOrder), LynStr('description'), LynStr(F.AdminDescription),
        LynStr('icon'), LynStr(F.AdminIcon), LynStr('confirm'), LynStr(F.AdminConfirm), LynStr('danger'), LynBool(F.AdminDanger)]);
    How := HowFound(Admin, F.Name, F.AuthRole, F.PermKey, '');
    if How = '' then Continue;
    if Admin.Kind <> lvObj then Admin := LynObj;
    Fields := Admin.Get('fields', LynObj);
    Params := LynArr;
    One := Meta['params'];
    for J := 0 to High(F.ParamNames) do
      if (One.Kind = lvArr) and (J < One.Len) then
        // (what the source gives a default for may be left out)
        Params.Push(Param(F.ParamNames[J], KindOf(One.At[J].GetStr('type')), 'arg', One.At[J].GetStr('default'), not One.At[J].GetBool('optional'), Fields))
      else Params.Push(Param(F.ParamNames[J], KindOf(F.ParamTypes[J]), 'arg', '', True, Fields));
    Shown := StrUtils.IfThen(F.AdminOnly, 'admin_rpc', 'rpc');
    P := Panel(Shown + ':' + F.Name, Shown, F.Name, 'POST', LynNull, Admin, Params, AttributesOf(Meta, F.HasAuth, F.AuthRole, F.PermKey), SourceOf(Meta, F.Name), How, 'General');
    P.Kind := paRpc;
    P.Index := I;
    Gate(P, F.AuthRole, F.PermKey, F.HasAuth, F.IsPublic);
    Add(P);
  end;
  for I := 0 to High(GOwn) do
  begin
    Params := LynArr;
    AddParams(GOwn[I].Options.GetStr('params'), 'arg', Params, GOwn[I].Options.Get('fields', LynObj));
    P := Panel('registered:' + GOwn[I].Id, 'admin_rpc', GOwn[I].Id, 'POST', LynNull, GOwn[I].Options, Params, LynArr([LynStr('LynAdminRegister(''' + GOwn[I].Id + ''')')]), 'LynAdminRegister', 'registered', 'General');
    P.Kind := paOwn;
    P.Index := I;
    Gate(P, '', '', False, False);
    Add(P);
  end;
end;

function HasRole(const Role, Wanted: AnsiString): Boolean;
var
  One: AnsiString;
begin
  Result := False;
  for One in SplitString(StringReplace(LowerCase(Wanted), '|', ',', [rfReplaceAll]), ',') do
    if (Trim(One) <> '') and (Trim(One) = LowerCase(Role)) then Exit(True);
end;

{ The function's own guards count here too: who may only enter the console can't run what needs another permission }
function MayUse(const P: TPanel; All: Boolean): Boolean;
var
  Role: AnsiString;
begin
  if All then Exit(True);
  // Nothing says who may: then only somebody who may do everything
  if not P.HasGate then Exit(False);
  Role := LynAuthUser.GetStr('role');
  Result := ((P.Ability = '') or is_allowed(P.Ability) or HasRole(Role, P.Ability)) and ((P.Perm = '') or is_allowed(P.Perm)) and ((P.Role = '') or HasRole(Role, P.Role));
end;

{ ---- groups ---- }

function IconOf(const Name: AnsiString): AnsiString;
var
  Low: AnsiString;
begin
  Low := LowerCase(Name);
  if OneOf(Low, ['dash', 'over']) then Result := 'dashboard'
  else if OneOf(Low, ['user', 'team', 'member']) then Result := 'users'
  else if OneOf(Low, ['task', 'audit', 'order']) then Result := 'tasks'
  else if OneOf(Low, ['mail', 'notif']) then Result := 'mail'
  else if OneOf(Low, ['data', 'db']) then Result := 'database'
  else if OneOf(Low, ['op', 'maint', 'sys', 'set']) then Result := 'settings'
  else Result := 'folder';
end;

function Before(const A, B: TLynVal; const Text: AnsiString): Boolean;
begin
  if A.GetInt('order') <> B.GetInt('order') then Exit(A.GetInt('order') < B.GetInt('order'));
  Result := AnsiCompareText(A.GetStr(Text), B.GetStr(Text)) < 0;
end;

function Sorted(const List: TLynVal; const Text: AnsiString): TLynVal;
var
  All: TLynValArray;
  I, J: SizeInt;
  T: TLynVal;
begin
  All := nil;
  SetLength(All, List.Len);
  for I := 0 to List.Len - 1 do
  begin
    All[I] := List.At[I];
    J := I;
    while (J > 0) and Before(All[J], All[J - 1], Text) do
    begin
      T := All[J];
      All[J] := All[J - 1];
      All[J - 1] := T;
      Dec(J);
    end;
  end;
  Result := LynArr;
  for I := 0 to High(All) do Result.Push(All[I]);
end;

{ Groups of what this visitor may use; the items get their group's slug }
function GroupsOf(const Cfg: TLynConfig; const Panels: TPanels; const Shown: TLynVal): TLynVal;
var
  Said, G, Found: TLynVal;
  I, J, N: SizeInt;
  Name, Slug: AnsiString;
  Lowest: Integer;
  Taken: Boolean;

  procedure AddSaid(const List: TLynVal);
  var
    K: SizeInt;
  begin
    if List.Kind <> lvArr then Exit;
    for K := 0 to List.Len - 1 do
      if List.At[K].Kind = lvObj then Said.Push(List.At[K]);
  end;

begin
  Said := LynArr;
  // (the code's word counts before lyn.json's)
  AddSaid(GGroups);
  AddSaid(Cfg.RawJson['admin']['groups']);
  Result := LynArr;
  for I := 0 to High(Panels) do
  begin
    if not Shown.At[I].AsBool then Continue;
    Name := Panels[I].Item.GetStr('group');
    G := LynNull;
    for J := 0 to Result.Len - 1 do
      if SameText(Result.At[J].GetStr('name'), Name) then G := Result.At[J];
    if G.IsNull then
    begin
      Found := LynObj;
      for J := Said.Len - 1 downto 0 do
        if SameText(Said.At[J].GetStr('name'), Name) then Found := Said.At[J];
      Slug := Slugged(Name);
      N := 1;
      repeat
        Taken := (N = 1) and (AnsiIndexStr(Slug, ['overview', 'rbac', 'docs']) >= 0);
        for J := 0 to Result.Len - 1 do Taken := Taken or (Result.At[J].GetStr('slug') = Slug + StrUtils.IfThen(N > 1, '-' + IntToStr(N)));
        if Taken then Inc(N);
      until not Taken;
      if N > 1 then Slug := Slug + '-' + IntToStr(N);
      G := LynObj([LynStr('name'), LynStr(Found.GetStr('name', Name)), LynStr('slug'), LynStr(Slug), LynStr('icon'), LynStr(Found.GetStr('icon')), LynStr('order'), Found['order'],
        LynStr('description'), LynStr(Found.GetStr('description')), LynStr('count'), LynInt(0), LynStr('types'), LynObj]);
      Result.Push(G);
    end;
    if G.GetStr('icon') = '' then G['icon'] := LynStr(Panels[I].GroupIcon);
    if G.GetStr('description') = '' then G['description'] := LynStr(Panels[I].GroupText);
    G['count'] := LynInt(G.GetInt('count') + 1);
    G['types'][Panels[I].Item.GetStr('type')] := LynInt(G['types'].GetInt(Panels[I].Item.GetStr('type')) + 1);
    Panels[I].Item['group'] := G['name'];
    Panels[I].Item['groupSlug'] := G['slug'];
  end;
  for J := 0 to Result.Len - 1 do
  begin
    G := Result.At[J];
    if G.GetStr('icon') = '' then G['icon'] := LynStr(IconOf(G.GetStr('name')));
    if G['order'].Kind in [lvInt, lvFloat] then Continue;
    Lowest := MaxInt;
    for I := 0 to High(Panels) do
      if Shown.At[I].AsBool and (Panels[I].Item.GetStr('groupSlug') = G.GetStr('slug')) and (Panels[I].GroupOrder >= 0) then Lowest := Min(Lowest, Panels[I].GroupOrder);
    if Lowest = MaxInt then
      for I := 0 to High(Panels) do
        if Shown.At[I].AsBool and (Panels[I].Item.GetStr('groupSlug') = G.GetStr('slug')) then Lowest := Min(Lowest, Panels[I].Item.GetInt('order'));
    G['order'] := LynInt(Lowest);
  end;
  Result := Sorted(Result, 'name');
end;

{ ---- who is here ---- }

function HasPassword(const Cfg: TLynConfig): Boolean;
begin
  Result := (Cfg.AdminPassword <> '') or (Cfg.AdminPasswordHash <> '');
end;

{ What a sign-in with the configured password stands for: another password ends it }
function PasswordMark(const Cfg: TLynConfig): AnsiString;
begin
  Result := LynHmacSha256Hex(Cfg.AppKey, 'admin' + #0 + Cfg.AdminPassword + #0 + Cfg.AdminPasswordHash);
end;

{ An account that may sign in here, with its password's hash; LynNull when there is none. ById: Value is its id }
function AdminRow(ById: Boolean; const Value: AnsiString; out Hash: AnsiString; out Known: Boolean): TLynVal;
var
  Table, Column: AnsiString;
  Cols: TLynVal;
  I: SizeInt;
begin
  Result := LynNull;
  Hash := '';
  Known := False;
  Table := LynAccountsTable;
  if (Table = '') or (Value = '') then Exit;
  if ById then
    Result := LynDbInstance.QueryOne('SELECT * FROM ' + LynQuoteName(Table) + ' WHERE CAST(id AS TEXT) = ? LIMIT 1', [LynStr(Value)])
  else
  begin
    Cols := LynDbInstance.Query('SELECT name FROM pragma_table_info(?) WHERE LOWER(name) IN (''email'', ''username'') ORDER BY LOWER(name)', [LynStr(Table)]);
    // (an address first: somebody else's user name may look like it)
    for I := 0 to Cols.Len - 1 do
    begin
      Column := LynQuoteName(Cols.At[I].GetStr('name'));
      Result := LynDbInstance.QueryOne('SELECT * FROM ' + LynQuoteName(Table) + ' WHERE LOWER(' + Column + ') = LOWER(?) LIMIT 1', [LynStr(Value)]);
      if not Result.IsNull then Break;
    end;
  end;
  if Result.IsNull then Exit;
  Hash := Result.GetStr('password_hash', Result.GetStr('password'));
  Known := True;
  if not IsAdminRole(Result.GetStr('role')) then Result := LynNull;
end;

function LynAdminSignedIn: Boolean;
begin
  Result := LynSessionUsed and not LynSessionGet('_admin').IsNull;
end;

{ The console's own session, or LynNull }
function Signed(const Cfg: TLynConfig): TLynVal;
var
  A, Row: TLynVal;
  Hash: AnsiString;
  Known: Boolean;
begin
  Result := LynNull;
  A := LynSessionGet('_admin');
  if A.Kind <> lvObj then Exit;
  case A.GetStr('how') of
    'password': if HasPassword(Cfg) and LynConstTimeEq(A.GetStr('mark'), PasswordMark(Cfg)) then Exit(A['user']);
    'quick', 'account':
      // Read again: the role or the password may have changed since. (A quick session also ends as soon as quick sign-in
      // doesn't apply any more: see lyn_auth)
      if (A.GetStr('how') = 'account') or (LynSessionGet('_by').AsStr = 'quick') then
      begin
        Row := AdminRow(True, A['user'].GetStr('id'), Hash, Known);
        if not Row.IsNull and LynConstTimeEq(A.GetStr('mark'), LynSha256Hex(Hash)) and not HasPassword(Cfg) then
          Exit(LynObj([LynStr('id'), Row['id'], LynStr('name'), LynCoalesce(Row['name'], Row['email']), LynStr('email'), Row['email'], LynStr('role'), Row['role']]));
        // Another password: whoever knew the old one is signed out of the app too
        if not Known or not LynConstTimeEq(A.GetStr('mark'), LynSha256Hex(Hash)) then
        begin
          LynAuthLogout;
          Exit;
        end;
      end;
  end;
  LynSessionDelete('_admin');
end;

const
  NO_ACCOUNTS = 'The accounts can''t be read: the database doesn''t answer. The log of the server says why.';
  NO_BACKEND = 'In production the Admin Console opens for administrators of a users table, or with LYN_ADMIN_PASSWORD_HASH, and this app has neither.';

{ All: may do everything. Open: development on this computer, with nothing that says who may come in }
function Access(const Req: TLynRequest; const Cfg: TLynConfig; out User: TLynVal; out All, Open_: Boolean; out Why: AnsiString): TAccess;
var
  Table: Boolean;
  Row: TLynVal;
begin
  User := LynNull;
  All := False;
  Open_ := False;
  Why := '';
  try
    User := Signed(Cfg);
    if not User.IsNull then
    begin
      All := True;
      Exit(acOk);
    end;
    Table := LynAccountsTable <> '';
    User := LynAuthUser;
    if User.Kind = lvObj then
    begin
      // The role as it is now: the session has the one from when it was made
      // (for this whole request: the guards below ask the session. A table without roles says nothing about one)
      Row := LynNull;
      if Table and not LynAuthHasProvider then Row := LynAuthFindAccount(User.GetStr('id'));
      if (Row.Kind = lvObj) and not Row['role'].IsNull then User['role'] := Row['role'];
      // (a password for the console says that this one alone comes in)
      All := not HasPassword(Cfg) and Table and IsAdminRole(User.GetStr('role'));
      if All or is_allowed('admin.access') then Exit(acOk);
    end;
    User := LynNull;
  except
    on E: ELynDbError do
    begin
      WriteLn(StdErr, 'Admin: the accounts can''t be read: ', LynLogText(LynMaskSecrets(E.Message)));
      User := LynNull;
      All := False;
      if HasPassword(Cfg) then Exit(acLogin);
      Why := NO_ACCOUNTS;
      Exit(acDown);
    end;
  end;
  if Table or HasPassword(Cfg) then
  begin
    if Table and not HasPassword(Cfg) then
    try
      // (that somebody can sign in is only known when the accounts can be read)
      LynDbInstance.QueryOne('SELECT * FROM ' + LynQuoteName(LynAccountsTable) + ' LIMIT 1');
    except
      on E: ELynDbError do
      begin
        WriteLn(StdErr, 'Admin: the accounts can''t be read: ', LynLogText(LynMaskSecrets(E.Message)));
        Why := NO_ACCOUNTS;
        Exit(acDown);
      end;
    end;
    if LynAuthCheck then
    begin
      Why := 'Your account is not an administrator''s, and it doesn''t have the permission admin.access.';
      Exit(acDenied);
    end;
    Exit(acLogin);
  end;
  if LynConfigIsProd(Cfg) then
  begin
    Why := NO_BACKEND;
    Exit(acDenied);
  end;
  // (that the visitor is at this computer was asked before)
  All := True;
  Open_ := True;
  Result := acOk;
end;

{ Every condition of quick sign-in but the Host's }
function QuickAllowed(const Req: TLynRequest; const Cfg: TLynConfig; out AtLocalhost: Boolean; out Why: AnsiString): Boolean;
var
  Name: AnsiString;
begin
  AtLocalhost := True;
  Result := LynQuickSignInAllowed(Req, Cfg, Why);
  if not Result or (LynHeaderGet(Req, 'host') = '') then Exit;
  if not LynHostName(LynHeaderGet(Req, 'host'), Name) then Exit(False);
  AtLocalhost := (Name = 'localhost') or EndsStr('.localhost', Name) or LynIsLoopback(Name);
  if not AtLocalhost then Why := 'it works at localhost only';
end;

function DevAccounts: TLynVal;
var
  All: TLynVal;
  I: SizeInt;
begin
  Result := LynArr;
  All := LynAuthListAccounts(200);
  for I := 0 to All.Len - 1 do
    if IsAdminRole(All.At[I].GetStr('role')) then Result.Push(All.At[I]);
end;

{ ---- pages ---- }

function TitleOf(const Cfg: TLynConfig): AnsiString;
begin
  Result := Cfg.RawJson['admin'].GetStr('title');
  if Result = '' then Result := StrUtils.IfThen(Cfg.AppName <> '', Cfg.AppName, 'Lyn') + ' Admin';
end;

function StudioUrl(const Req: TLynRequest; const Cfg: TLynConfig): TLynVal;
var
  Why: AnsiString;
begin
  if Cfg.StudioEnabled and LynIsDevVisitor(Req, Cfg, Why) then Result := LynStr('/_lyn/studio') else Result := LynNull;
end;

function LoginPage(const Req: TLynRequest; const Cfg: TLynConfig): TLynResponse;
var
  Login: TLynVal;
  AtLocalhost: Boolean;
  Why: AnsiString;
begin
  Login := LynObj([LynStr('studioUrl'), StudioUrl(Req, Cfg), LynStr('devAccounts'), LynArr]);
  try
    if QuickAllowed(Req, Cfg, AtLocalhost, Why) then
      if AtLocalhost then Login['devAccounts'] := DevAccounts
      else if DevAccounts.Len > 0 then Login['openAtLocalhost'] := LynBool(True);
  except
    on E: ELynDbError do ; // (then nobody is listed)
  end;
  Result := LynResHtml(LynToolPage('admin-login.html', ['__BASE_JSON__', '__ADMIN_TITLE__', '__ADMIN_PREFIX__', '__LOGIN_JSON__'],
    [LynScriptJson(LynStr(PREFIX)), LynEscapeHtml(LynValidUtf8(TitleOf(Cfg))), PREFIX, LynScriptJson(LynJsonDecode(LynValidUtf8(Login.ToJson)))]));
end;

function ForbiddenPage(const Cfg: TLynConfig; const Why: AnsiString): TLynResponse;
begin
  Result := LynResHtml(LynToolPage('admin-forbidden.html', ['__BASE_JSON__', '__ADMIN_TITLE__', '__REASON__'], [LynScriptJson(LynStr(PREFIX)), LynEscapeHtml(TitleOf(Cfg)), LynEscapeHtml(Why)]), 403);
end;

{ ---- the API ---- }

{ A text of the body; '' when it isn't there }
function Text_(const Body: TLynVal; const Name: AnsiString; Id: Boolean = False): AnsiString;
begin
  Result := '';
  case Body[Name].Kind of
    lvNull: ;
    lvStr: Result := Body[Name].AsStr;
    lvInt: if Id then Result := Body[Name].AsStr else Refuse(422, '"' + Name + '" has to be a text');
  else
    if Id then Refuse(422, '"' + Name + '" has to be a number or a text') else Refuse(422, '"' + Name + '" has to be a text');
  end;
end;

{ A list of texts, or of ids }
function List_(const Body: TLynVal; const Name: AnsiString; Ids: Boolean): TLynVal;
var
  I: SizeInt;
begin
  Result := Body[Name];
  if Result.IsNull then Exit(LynArr);
  if Result.Kind <> lvArr then Refuse(422, '"' + Name + '" has to be a list');
  for I := 0 to Result.Len - 1 do
    if not (Result.At[I].Kind = lvStr) and not (Ids and (Result.At[I].Kind = lvInt)) then Refuse(422, '"' + Name + '" has to be a list of ' + StrUtils.IfThen(Ids, 'ids', 'texts'));
end;

{ With where each permission is asked for }
function Permissions: TLynVal;
var
  I: SizeInt;
  Src: TLynVal;
begin
  Result := LynPermDiscoverAll;
  for I := 0 to Result.Len - 1 do
  begin
    Src := LynMetaOf('permission', Result.At[I].GetStr('key'))['sources'];
    if (Src.Kind = lvArr) and (Src.Len > 0) then Result.At[I]['sources'] := Src;
  end;
end;

function Schema(const Req: TLynRequest; const Cfg: TLynConfig; const User: TLynVal; All, Open_: Boolean): TLynVal;
var
  Panels: TPanels;
  Shown, Groups, Items, ByType, Who, Summary: TLynVal;
  I, J: SizeInt;
  Ends, Rpcs, Own: Integer;
  Mine: TLynVal;
begin
  Panels := Discovered(Cfg);
  Shown := LynArr;
  ByType := LynObj;
  Ends := 0;
  Rpcs := 0;
  Own := 0;
  for I := 0 to High(Panels) do
  begin
    Shown.Push(LynBool(MayUse(Panels[I], All)));
    if not Shown.At[I].AsBool then Continue;
    case Panels[I].Item.GetStr('kind') of
      'endpoint': Inc(Ends);
      'rpc': Inc(Rpcs);
    else
      Inc(Own);
    end;
    ByType[Panels[I].Item.GetStr('type')] := LynInt(ByType.GetInt(Panels[I].Item.GetStr('type')) + 1);
  end;
  Groups := GroupsOf(Cfg, Panels, Shown);
  Items := LynArr;
  for J := 0 to Groups.Len - 1 do
  begin
    Mine := LynArr;
    for I := 0 to High(Panels) do
      if Shown.At[I].AsBool and (Panels[I].Item.GetStr('groupSlug') = Groups.At[J].GetStr('slug')) then Mine.Push(Panels[I].Item);
    Mine := Sorted(Mine, 'title');
    for I := 0 to Mine.Len - 1 do Items.Push(Mine.At[I]);
  end;
  Who := LynNull;
  if User.Kind = lvObj then Who := LynObj([LynStr('id'), User['id'], LynStr('name'), User['name'], LynStr('email'), User['email'], LynStr('role'), User['role']]);
  Summary := LynObj([LynStr('permissions'), LynInt(0), LynStr('roles'), LynInt(0), LynStr('groups'), LynInt(0)]);
  try
    Summary := LynObj([LynStr('permissions'), LynInt(LynPermDiscoverAll.Len), LynStr('roles'), LynInt(LynPermListRoles.Len), LynStr('groups'), LynInt(LynPermListGroups.Len)]);
  except
    on E: ELynDbError do ; // (the console opens all the same: with a configured password it doesn't need the database)
  end;
  Result := LynObj([LynStr('ok'), LynBool(True), LynStr('title'), LynStr(TitleOf(Cfg)), LynStr('prefix'), LynStr(PREFIX), LynStr('rpcPath'), LynStr('/_lyn/rpc'), LynStr('studioUrl'), StudioUrl(Req, Cfg),
    LynStr('mode'), LynStr(StrUtils.IfThen(LynConfigIsProd(Cfg) or HasPassword(Cfg), 'guarded', 'dev-loopback')), LynStr('loggedIn'), LynBool(not Who.IsNull), LynStr('loginAvailable'), LynBool(not Open_), LynStr('user'), Who,
    LynStr('framework'), LynFramework, LynStr('features'), LynAdminFeatures, LynStr('text'), LynPortText('admin'), LynStr('rbacSummary'), Summary,
    LynStr('counts'), LynObj([LynStr('total'), LynInt(Items.Len), LynStr('groups'), LynInt(Groups.Len), LynStr('endpoints'), LynInt(Ends), LynStr('rpcs'), LynInt(Rpcs), LynStr('adminRpcs'), LynInt(Own), LynStr('byType'), ByType]),
    LynStr('groups'), Groups, LynStr('items'), Items]);
end;

{ What a function gets for a field: what came, the default, or an error }
function ValueOf(const P, V, Errors: TLynVal): TLynVal;
var
  Kind, Must: AnsiString;
  Ok: Boolean;
begin
  Kind := P.GetStr('valueType');
  if V.IsNull or (V.Kind = lvStr) and (V.AsStr = '') and ((Kind <> 'string') or P.GetBool('required')) then
  begin
    if P.GetBool('required') then
    begin
      Errors[P.GetStr('name')] := LynArr([LynStr(P.GetStr('label') + ' is required')]);
      Exit(LynNull);
    end;
    // (the function's own default stands in its source: nothing is sent for it)
    if (P.GetStr('source') = 'arg') and P['default'].IsNull then Exit(LynNull);
    Exit(P['default']);
  end;
  Result := V;
  Ok := True;
  Must := '';
  case Kind of
    'int': begin Ok := V.Kind = lvInt; Must := 'a whole number'; end;
    'float': begin Ok := V.Kind in [lvInt, lvFloat]; Must := 'a number'; end;
    'bool': begin Ok := V.Kind = lvBool; Must := 'true or false'; end;
    'string':
      begin
        // A select sends '3' and a number field 3
        Ok := V.Kind in [lvStr, lvInt, lvFloat];
        if Ok then Result := LynStr(V.AsStr);
        Must := 'a text';
      end;
    'array': begin Ok := V.Kind = lvArr; Must := 'a list'; end;
  end;
  if not Ok then Errors[P.GetStr('name')] := LynArr([LynStr(P.GetStr('label') + ' has to be ' + Must)]);
end;

function RunRoute(const Route: TLynApiRoute; const P: TPanel; const Values: TLynVal; const Real: TLynRequest; out Status: Integer): TLynVal;
var
  R: TLynRequest;
  Res: TLynResponse;
  I: SizeInt;
  Name: AnsiString;
  Ok: Boolean;
begin
  R := Real;
  R.Method := P.Item.GetStr('method');
  R.Path := P.Item.GetStr('path');
  R.Query := LynObj;
  R.Params := LynObj;
  R.BodyJson := LynObj;
  for I := 0 to P.Item['params'].Len - 1 do
  begin
    Name := P.Item['params'].At[I].GetStr('name');
    if Values[Name].IsNull then Continue;
    case P.Item['params'].At[I].GetStr('source') of
      'path': R.Params[Name] := LynStr(Values.GetStr(Name));
      'query': R.Query[Name] := LynStr(Values.GetStr(Name));
    else
      R.BodyJson[Name] := Values[Name];
    end;
  end;
  R.BodyRaw := R.BodyJson.ToJson;
  GCurrentRequest := R;
  try
    Res := Route.Handler(R);
  finally
    GCurrentRequest := Real;
  end;
  Status := Res.StatusCode;
  Result := LynJsonDecode(Res.Body, Ok);
  if not Ok then Result := LynStr(LynValidUtf8(Res.Body));
end;

function Invoke(const Req: TLynRequest; const Cfg: TLynConfig; const Body: TLynVal; All: Boolean): TLynResponse;
var
  Id, Middleware, Msg, Key: AnsiString;
  Panels: TPanels;
  P: TPanel;
  Given, Values, Pos_, Errors, Out_, Ran, Data: TLynVal;
  I: SizeInt;
  Found: Boolean;
  Status, Retry, Most, Per: Integer;
  T0: Double;
  Res: TLynResponse;

  procedure Fail(AStatus: Integer; const AMsg: AnsiString);
  begin
    Status := AStatus;
    Msg := AMsg;
    Ran := LynNull;
  end;

begin
  Id := Text_(Body, 'id');
  Given := Body['args'];
  if Given.IsNull or (Given.Kind = lvArr) and (Given.Len = 0) then Given := LynObj;
  if Given.Kind <> lvObj then Refuse(422, '"args" has to be an object, a value for each name');
  if Id = '' then Refuse(400, 'Specify an admin item id');
  Panels := Discovered(Cfg);
  Found := False;
  P := Default(TPanel);
  for I := 0 to High(Panels) do
    if not Found and (Panels[I].Item.GetStr('id') = Id) then
    begin
      P := Panels[I];
      Found := True;
    end;
  if not Found then Refuse(404, 'Unknown admin action ''' + LynCutText(Id, 200) + '''');
  if not MayUse(P, All) then Refuse(403, 'Forbidden');

  T0 := LynClockMs;
  Status := 200;
  Msg := '';
  Retry := 0;
  Ran := LynNull;
  Data := LynNull;
  Errors := LynObj;
  Values := LynObj;
  for I := 0 to P.Item['params'].Len - 1 do
    Values[P.Item['params'].At[I].GetStr('name')] := ValueOf(P.Item['params'].At[I], Given[P.Item['params'].At[I].GetStr('name')], Errors);
  if Errors.Len > 0 then Fail(422, LynPairAt(Errors, 0).Val.At[0].AsStr)
  else
  begin
    Most := 0;
    Per := 0;
    Middleware := '';
    Key := '';
    if P.Kind = paRoute then
    begin
      Most := GLynApp.ApiRoutes[P.Index].RateLimitMax;
      Per := GLynApp.ApiRoutes[P.Index].RateLimitPer;
      Middleware := GLynApp.ApiRoutes[P.Index].MiddlewareName;
      Key := 'route:' + GLynApp.ApiRoutes[P.Index].Name;
    end
    else if P.Kind = paRpc then
    begin
      Most := GLynApp.Rpcs[P.Index].RateLimitMax;
      Per := GLynApp.Rpcs[P.Index].RateLimitPer;
      Middleware := GLynApp.Rpcs[P.Index].MiddlewareName;
      Key := 'rpc:' + GLynApp.Rpcs[P.Index].Name;
    end;
    try
      if (Most > 0) and not LynRateLimitAllow(Key + ':' + LynIpKey(Req.RemoteIp), Most, Per, Retry) then Fail(429, 'Too many requests')
      else
      begin
        Res := LynResMake(403, 'application/json; charset=utf-8', '');
        if (Middleware <> '') and not LynFindMiddleware(Middleware)(Req, Res) then Fail(IfThen(Res.StatusCode >= 400, Res.StatusCode, 403), 'Not allowed')
        else if P.Kind = paOwn then Ran := GOwn[P.Index].Fn(Values)
        else if P.Kind = paRoute then
        begin
          Ran := RunRoute(GLynApp.ApiRoutes[P.Index], P, Values, Req, Status);
          if Status >= 400 then
          begin
            Data := Ran;
            Fail(Status, 'The endpoint answered ' + IntToStr(Status));
            if Data.Kind = lvObj then
            begin
              Msg := Data.GetStr('error', Msg);
              if Data['errors'].Kind = lvObj then Errors := Data['errors'];
            end;
          end;
        end
        else
        begin
          Pos_ := LynArr;
          for I := 0 to High(GLynApp.Rpcs[P.Index].ParamNames) do Pos_.Push(Values[GLynApp.Rpcs[P.Index].ParamNames[I]]);
          Ran := GLynApp.Rpcs[P.Index].Handler(Pos_);
        end;
      end;
    except
      on E: ELynRpcError do
      begin
        Fail(E.StatusCode, E.Message);
        Data := E.Details;
        if (Status = 422) and (Data.Kind = lvObj) then Errors := Data;
      end;
      on E: ELynNotFound do Fail(404, E.Message);
      on E: Exception do
      begin
        WriteLn(StdErr, 'Admin: ', P.Item.GetStr('fn'), ': ', E.ClassName, ': ', LynLogText(LynMaskSecrets(E.Message)));
        if LynConfigIsProd(Cfg) then Fail(500, 'Internal Server Error') else Fail(500, E.Message);
      end;
    end;
    LynDbInstance.EndRequest;
  end;
  Out_ := LynObj([LynStr('ok'), LynBool(Msg = ''), LynStr('status'), LynInt(Status)]);
  if Msg = '' then
  begin
    Status := 200;
    Out_['status'] := LynInt(200);
    Out_['result'] := Ran;
  end
  else
  begin
    Out_['error'] := LynStr(LynMaskMessage(Msg));
    if Errors.Len > 0 then Out_['errors'] := Errors else if not Data.IsNull then Out_['data'] := Data;
  end;
  Out_['durationMs'] := LynFloat(RoundTo(LynClockMs - T0, -2));
  Result := LynResJson(Out_, Status);
  if Retry > 0 then LynResSetHeader(Result, 'Retry-After', IntToStr(Retry));
end;

{ Counts the attempts: for the address, and for the account however many addresses try. Whoever signed in to it from here in
  the last 30 days isn't locked out by the others }
function TooManyLogins(const Req: TLynRequest; const Id: AnsiString; out Retry: Integer): Boolean;
var
  Mark: AnsiString;
begin
  Result := not LynRateLimitAllow('admin_login:' + LynIpKey(Req.RemoteIp), 10, 60, Retry);
  if Result then Exit;
  if LynVerifySignedValue(LynCookie('lyn_admin_known'), GLynConfig.AppKey, Mark, 'admin-known') and LynConstTimeEq(Mark, LynSha256Hex(Id)) then Exit;
  Result := not LynRateLimitAllow('admin_login_id:' + Id, 20, 300, Retry);
end;

function SignIn(const Req: TLynRequest; const Cfg: TLynConfig; const Body: TLynVal): TLynResponse;
var
  Id, Password, Hash, Name: AnsiString;
  Row, A, User: TLynVal;
  Good, Known: Boolean;
  Retry: Integer;
begin
  Id := Trim(Text_(Body, 'email'));
  if Id = '' then Id := Trim(Text_(Body, 'username'));
  Password := Text_(Body, 'password');
  if (Id = '') or (Password = '') then Refuse(422, 'Enter your email or username, and your password');
  Id := LowerCase(Id);
  if TooManyLogins(Req, Id, Retry) then
  begin
    Result := ErrJson('Too many attempts. Try again later', 429);
    LynResSetHeader(Result, 'Retry-After', IntToStr(Max(1, Retry)));
    Exit;
  end;
  if HasPassword(Cfg) then
  begin
    Name := LowerCase(Trim(LynEnv('LYN_ADMIN_EMAIL', LynEnv('LYN_ADMIN_USER', 'admin'))));
    if Cfg.AdminPasswordHash <> '' then Good := LynVerifyPassword(Password, Cfg.AdminPasswordHash)
    // (hashes of both: the comparison takes as long for every length)
    else Good := LynConstTimeEq(LynSha256Hex(Password), LynSha256Hex(Cfg.AdminPassword));
    if not LynConstTimeEq(LynSha256Hex(Id), LynSha256Hex(Name)) then Good := False;
    if not Good then Refuse(401, 'Invalid email/username or password');
    User := LynObj([LynStr('id'), LynStr('env-admin'), LynStr('name'), LynStr(Name), LynStr('email'), OrNull(StrUtils.IfThen(Pos('@', Name) > 0, Name)), LynStr('role'), LynStr('admin')]);
    A := LynObj([LynStr('how'), LynStr('password'), LynStr('mark'), LynStr(PasswordMark(Cfg)), LynStr('user'), User]);
  end
  else
  begin
    try
      if LynAccountsTable = '' then Refuse(400, 'There is nothing to sign in to: the app has no users table, and no LYN_ADMIN_PASSWORD_HASH');
      Row := AdminRow(False, Id, Hash, Known);
    except
      on E: ELynDbError do
      begin
        WriteLn(StdErr, 'Admin: ', LynLogText(LynMaskSecrets(E.Message)));
        Refuse(503, NO_ACCOUNTS);
      end;
    end;
    // (as long for a name that nobody has)
    Good := LynVerifyPassword(Password, Hash);
    if not Good or not Known then Refuse(401, 'Invalid email/username or password');
    if Row.IsNull then Refuse(403, 'This account is not an administrator''s');
    User := LynObj([LynStr('id'), Row['id'], LynStr('name'), LynCoalesce(Row['name'], Row['email']), LynStr('email'), Row['email'], LynStr('role'), Row['role']]);
    A := LynObj([LynStr('how'), LynStr('account'), LynStr('mark'), LynStr(LynSha256Hex(Hash)), LynStr('user'), User]);
    LynAuthLogin(User);
  end;
  LynSessionSet('_admin', A);
  LynSessionDelete('_by');
  LynSessionRegenerate;
  LynSetCookie('lyn_admin_known', LynSignValue(LynSha256Hex(Id), Cfg.AppKey, 'admin-known', 30 * 86400), 30 * 86400);
  Result := LynResJson(LynObj([LynStr('ok'), LynBool(True), LynStr('user'), User]));
end;

function DevSignIn(const Req: TLynRequest; const Cfg: TLynConfig; const Body: TLynVal): TLynResponse;
var
  Id, Why, Hash: AnsiString;
  Row, User: TLynVal;
  AtLocalhost, Known: Boolean;
begin
  if not QuickAllowed(Req, Cfg, AtLocalhost, Why) or not AtLocalhost then Refuse(403, 'Signing in without a password is off: ' + Why);
  Id := Text_(Body, 'id', True);
  if Id = '' then Refuse(422, 'An id is required');
  try
    Row := AdminRow(True, Id, Hash, Known);
  except
    on E: ELynDbError do
    begin
      WriteLn(StdErr, 'Admin: ', LynLogText(LynMaskSecrets(E.Message)));
      Refuse(503, NO_ACCOUNTS);
    end;
  end;
  if Row.IsNull then Refuse(403, 'There is no administrator with this id');
  User := LynObj([LynStr('id'), Row['id'], LynStr('name'), LynCoalesce(Row['name'], Row['email']), LynStr('email'), Row['email'], LynStr('role'), Row['role']]);
  LynAuthLogin(User);
  LynSessionSet('_by', LynStr('quick'));
  LynSessionSet('_admin', LynObj([LynStr('how'), LynStr('quick'), LynStr('mark'), LynStr(LynSha256Hex(Hash)), LynStr('user'), User]));
  LynSessionRegenerate;
  Result := LynResJson(LynObj([LynStr('ok'), LynBool(True), LynStr('user'), User]));
end;

{ ---- who may do what ---- }

{ Who isn't an administrator gives only what he has himself }
procedure MustHold(const Keys: TLynVal; All: Boolean);
var
  I: SizeInt;
begin
  if All then Exit;
  for I := 0 to Keys.Len - 1 do
    if not LynPermCovers(LynPermUserKeys(LynAuthUser), Keys.At[I].AsStr) then Refuse(403, 'You may only give permissions that you have yourself: ' + LynCutText(Keys.At[I].AsStr, 200));
end;

function Rbac(const Action: AnsiString; const Req: TLynRequest; const Body: TLynVal; All: Boolean): TLynResponse;
var
  Id: TLynVal;
  Key, Check_: AnsiString;
  R, List, Given, Held: TLynVal;
  I, J: SizeInt;
  Gone: Boolean;

  procedure MustChange;
  var
    One: TLynVal;
    N: SizeInt;
  begin
    // Also what the role or group gives now: taking it over is a way to get it
    if All or Id.IsNull then Exit;
    if Action = 'rbac/roles' then List := LynPermListRoles else List := LynPermListGroups;
    for N := 0 to List.Len - 1 do
    begin
      One := List.At[N];
      if One.GetStr('id') = Id.AsStr then
        if Action = 'rbac/roles' then MustHold(One['permissions'], All) else MustHold(One['effectivePermissions'], All);
    end;
  end;

begin
  if (Action = 'rbac') and (Req.Method = 'GET') then
  begin
    Given := LynAuthListAccounts(200);
    List := LynArr;
    for I := 0 to Given.Len - 1 do
      List.Push(LynObj([LynStr('id'), Given.At[I]['id'], LynStr('name'), LynStr(Given.At[I].GetStr('name')), LynStr('email'), LynStr(Given.At[I].GetStr('email')), LynStr('role'), LynStr(Given.At[I].GetStr('role'))]));
    Exit(LynResJson(LynObj([LynStr('ok'), LynBool(True), LynStr('dbAvailable'), LynBool(LynDbInstance.IsOpen), LynStr('permissions'), Permissions, LynStr('roles'), LynPermListRoles,
      LynStr('groups'), LynPermListGroups, LynStr('users'), List])));
  end;
  if (Action = 'rbac/inspect') and (Req.Method = 'GET') then
  begin
    Key := Trim(Req.Query.GetStr('userId'));
    if Key = '' then Refuse(400, 'Specify userId');
    R := LynPermInspectUser(Key);
    if R.IsNull then Refuse(404, 'No user has this id');
    R['ok'] := LynBool(True);
    Check_ := Trim(Req.Query.GetStr('check'));
    if Check_ <> '' then R['check'] := LynObj([LynStr('key'), LynStr(Check_), LynStr('allowed'), LynBool(LynPermCovers(R['permissions'], Check_))]);
    Exit(LynResJson(R));
  end;
  if AnsiIndexStr(Action, ['rbac', 'rbac/inspect', 'rbac/permissions', 'rbac/roles', 'rbac/groups']) < 0 then Refuse(404, 'Not Found');
  if (Action = 'rbac') or (Action = 'rbac/inspect') or (Req.Method <> 'POST') and (Req.Method <> 'DELETE') then
  begin
    Result := ErrJson('Method Not Allowed', 405);
    LynResSetHeader(Result, 'Allow', StrUtils.IfThen((Action = 'rbac') or (Action = 'rbac/inspect'), 'GET', 'POST, DELETE'));
    Exit;
  end;
  if not LynDbInstance.IsOpen then Refuse(400, 'Roles and groups need a database');

  if Action = 'rbac/permissions' then
  begin
    Key := Trim(Text_(Body, 'key'));
    if Req.Method = 'DELETE' then
    begin
      if Key = '' then Key := Trim(Req.Query.GetStr('key'));
      if Key = '' then Refuse(400, 'Specify a permission key');
      Exit(LynResJson(LynObj([LynStr('ok'), LynBool(True), LynStr('deleted'), LynBool(LynPermDeleteCustom(Key))])));
    end;
    MustHold(LynArr([LynStr(LowerCase(Key))]), All);
    Exit(LynResJson(LynObj([LynStr('ok'), LynBool(True), LynStr('permission'), LynPermSaveCustom(Key, Trim(Text_(Body, 'label')), Trim(Text_(Body, 'category')), Trim(Text_(Body, 'description')))])));
  end;

  Key := Text_(Body, 'id', True);
  Id := Body['id'];
  if (Key = '') and (Req.Method = 'DELETE') then
  begin
    Key := Trim(Req.Query.GetStr('id'));
    Id := LynStr(Key);
  end;
  if Key = '' then Id := LynNull;
  if Req.Method = 'DELETE' then
  begin
    if Key = '' then Refuse(400, 'Specify an id');
    MustChange;
    if Action = 'rbac/roles' then Gone := LynPermDeleteRole(Id) else Gone := LynPermDeleteGroup(Id);
    Exit(LynResJson(LynObj([LynStr('ok'), LynBool(True), LynStr('deleted'), LynBool(Gone)])));
  end;
  if Trim(Text_(Body, 'name')) = '' then Refuse(422, 'A name is required');
  if Action = 'rbac/roles' then
  begin
    Given := List_(Body, 'permissions', False);
    MustHold(Given, All);
    MustChange;
    Exit(LynResJson(LynObj([LynStr('ok'), LynBool(True), LynStr('role'), LynPermSaveRole(Id, Trim(Text_(Body, 'name')), Trim(Text_(Body, 'slug')), Trim(Text_(Body, 'description')), Given)])));
  end;
  Given := List_(Body, 'roleIds', True);
  if not All then
  begin
    Held := LynPermListRoles;
    for I := 0 to Given.Len - 1 do
      for J := 0 to Held.Len - 1 do
        if Held.At[J].GetStr('id') = Given.At[I].AsStr then MustHold(Held.At[J]['permissions'], All);
  end;
  MustChange;
  Result := LynResJson(LynObj([LynStr('ok'), LynBool(True), LynStr('group'),
    LynPermSaveGroup(Id, Trim(Text_(Body, 'name')), Trim(Text_(Body, 'slug')), Trim(Text_(Body, 'description')), Given, List_(Body, 'memberIds', True))]));
end;

function Api(const Action: AnsiString; const Req: TLynRequest; const Cfg: TLynConfig): TLynResponse;
var
  Why, Site: AnsiString;
  Body, User: TLynVal;
  Ok, All, Open_: Boolean;

  { True when it is another method: the answer says which one it takes }
  function Not_(const Method: AnsiString): Boolean;
  begin
    Result := Req.Method <> Method;
    if not Result then Exit;
    Api := ErrJson('Method Not Allowed', 405);
    LynResSetHeader(Api, 'Allow', Method);
  end;

begin
  Site := LynHeaderGet(Req, 'sec-fetch-site');
  if LynHeaderGet(Req, 'x-lyn-admin') <> '1' then Exit(ErrJson('The header X-Lyn-Admin: 1 is missing', 403));
  if (Site <> '') and (Site <> 'same-origin') and (Site <> 'none') then Exit(ErrJson('The request comes from another site', 403));
  Why := LynToolElsewhere(Req, True);
  if Why <> '' then Exit(ErrJson(Why, 403));
  Body := LynObj;
  Ok := True;
  if (Req.Method <> 'GET') and (Req.Method <> 'HEAD') and (Trim(Req.BodyRaw) <> '') then Body := LynJsonDecode(Req.BodyRaw, Ok);
  if not Ok or (Body.Kind <> lvObj) then Exit(ErrJson('Send a JSON object', 400));

  if Action = 'login' then
  begin
    if not Not_('POST') then Result := SignIn(Req, Cfg, Body);
    Exit;
  end;
  if Action = 'dev-login' then
  begin
    if not Not_('POST') then Result := DevSignIn(Req, Cfg, Body);
    Exit;
  end;
  if Action = 'logout' then
  begin
    if Not_('POST') then Exit;
    LynSessionDelete('_admin');
    LynAuthLogout;
    Exit(LynResJson(LynObj([LynStr('ok'), LynBool(True)])));
  end;

  case Access(Req, Cfg, User, All, Open_, Why) of
    acLogin: Exit(ErrJson('Unauthenticated', 401));
    acDenied: Exit(ErrJson(Why, 403));
    acDown: Exit(ErrJson(Why, 503));
  end;
  case Action of
    'schema': if not Not_('GET') then Result := LynResJson(Schema(Req, Cfg, User, All, Open_));
    'docs': if not Not_('GET') then Result := LynResJson(LynObj([LynStr('ok'), LynBool(True), LynStr('sections'), LynAdminDocs]));
    'invoke': if not Not_('POST') then Result := Invoke(Req, Cfg, Body, All);
  else
    if (Action <> 'rbac') and (Copy(Action, 1, 5) <> 'rbac/') then Exit(ErrJson('Unknown admin API endpoint', 404));
    if not All and not is_allowed('admin.rbac') then Exit(ErrJson('Only an administrator, or who has the permission admin.rbac, may see and change roles', 403));
    Result := Rbac(Action, Req, Body, All);
  end;
end;

function LynHandleAdmin(const Req: TLynRequest; const Cfg: TLynConfig): TLynResponse;
var
  Sub, Why: AnsiString;
  User: TLynVal;
  Named, All, Open_, Prod, Page: Boolean;
begin
  if not Cfg.AdminEnabled then Exit(LynResText('Not Found', 404));
  Sub := Copy(Req.Path, Length(PREFIX) + 1, Length(Req.Path));
  if Sub = '/' then Sub := '';
  Page := (Sub = '') or (Sub = '/login');
  Prod := LynConfigIsProd(Cfg);
  // On a server the name is only asked when some are named; while developing always: another site's page must not reach this
  // computer under a name of its own
  if not LynToolHost(Req, 'LYN_ADMIN_HOSTS', Named) or Prod and (Trim(LynEnv('LYN_ADMIN_HOSTS')) <> '') and not Named and (LynHeaderGet(Req, 'host') <> '') then
    if not Prod or (Trim(LynEnv('LYN_ADMIN_HOSTS')) <> '') then
      Exit(ErrJson('Lyn Admin does not answer to Host ''' + LynCutText(LynValidUtf8(LynHeaderGet(Req, 'host')), 200) + '''. Add the name to LYN_ADMIN_HOSTS if it is yours', 403));
  if not Prod and not HasPassword(Cfg) and not LynIsDevVisitor(Req, Cfg, Why) then
  begin
    Why := 'While developing, the Admin Console is only for this computer: ' + Why;
    if Page then Exit(ForbiddenPage(Cfg, Why)) else Exit(ErrJson(Why, 403));
  end;

  try
    if Copy(Sub, 1, 5) = '/api/' then Exit(Api(Copy(Sub, 6, Length(Sub)), Req, Cfg));
    if not Page then Exit(ErrJson('Not Found', 404));
    if (Req.Method <> 'GET') and (Req.Method <> 'HEAD') then
    begin
      Result := ErrJson('Method Not Allowed', 405);
      LynResSetHeader(Result, 'Allow', 'GET, HEAD');
      Exit;
    end;
    if Sub = '/login' then Exit(LoginPage(Req, Cfg));
    case Access(Req, Cfg, User, All, Open_, Why) of
      acLogin: Exit(LoginPage(Req, Cfg));
      acDenied, acDown: Exit(ForbiddenPage(Cfg, Why));
    end;
    Result := LynResHtml(LynToolPage('admin.html', ['__BASE_JSON__', '__ADMIN_TITLE__', '__ADMIN_PREFIX__'], [LynScriptJson(LynStr(PREFIX)), LynEscapeHtml(LynValidUtf8(TitleOf(Cfg))), PREFIX]));
  except
    on E: ELynRpcError do Result := ErrJson(E.Message, E.StatusCode);
    on E: Exception do
    begin
      LynDbInstance.EndRequest;
      WriteLn(StdErr, 'Admin: ', LynLogText(LynMaskSecrets(E.ClassName + ': ' + E.Message)));
      if Prod then Result := ErrJson('Internal Server Error', 500) else Result := ErrJson(E.Message, 500);
    end;
  end;
end;

initialization
  LynAdminReset;

end.
