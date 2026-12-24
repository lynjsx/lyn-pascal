unit lyn_port;

{$mode objfpc}{$H+}

{ What Lyn Studio and the Admin Console know about this port: its name, which of their sections it has, and the hints and
  samples in its own syntax (runtime/port). Their pages are the same files in every port. }

interface

uses
  SysUtils, lyn_types, lyn_config, lyn_visitor, lyn_http, lyn_runtime;

function LynFramework: TLynVal;
{ The sections there are now: in production no mail is kept }
function LynStudioFeatures: TLynVal;
function LynAdminFeatures: TLynVal;
{ Which: studio or admin }
function LynPortText(const Which: AnsiString): TLynVal;
function LynAdminDocs: TLynVal;

{ A page of runtime/ui with its placeholders filled in one pass: a value that has another placeholder's name in it stays
  as it is }
function LynToolPage(const FileName: AnsiString; const Names, Values: array of AnsiString): AnsiString;

{ A text as a string of JavaScript inside a page }
function LynScriptJson(const V: TLynVal): AnsiString;

{ Whether Req names a Host that a tool answers to: this computer, an address, or one of the names in Setting }
function LynToolHost(const Req: TLynRequest; const Setting: AnsiString; out Named: Boolean): Boolean;
{ Why a request comes from another site; Strict: also from another name of this one }
function LynToolElsewhere(const Req: TLynRequest; Strict: Boolean): AnsiString;

implementation

uses
  StrUtils;

function PortFile(const Name: AnsiString): TLynVal;
var
  Ok: Boolean;
begin
  Result := LynJsonDecode(LynLoadRuntimeAsset(Name), Ok);
  if not Ok then raise Exception.Create('runtime/dist has no ' + Name + ': build it with node runtime/build.mjs');
end;

function LynFramework: TLynVal;
var
  Ext: AnsiString;
begin
  Ext := GLynConfig.Extension;
  if Ext = '' then Ext := 'lynpa';
  Result := PortFile('text.json')['framework'].Clone;
  Result['version'] := LynStr(LYN_VERSION);
  Result['fileExt'] := LynStr('.' + Ext);
  Result['runtimeVersion'] := LynStr({$I %FPCVERSION%});
end;

function LynStudioFeatures: TLynVal;
var
  Name: AnsiString;
begin
  Result := LynArr;
  for Name in TStringArray.Create('overview.summary', 'overview.env', 'overview.cache', 'routes.pages', 'routes.endpoints', 'routes.rpc',
    'routes.services', 'routes.playground', 'graph', 'auth.impersonation', 'auth.matrix', 'auth.global', 'auth.builtin', 'db.tables',
    'db.sql', 'db.migrations', 'db.queue', 'activity.live', 'activity.schedules', 'activity.mail', 'ui.catalog', 'ui.remote', 'ui.crud',
    'ui.export', 'ui.install', 'profiler', 'diagnostics', 'diagnostics.files') do
    if (Name <> 'activity.mail') or not LynConfigIsProd(GLynConfig) then Result.Push(LynStr(Name));
end;

function LynAdminFeatures: TLynVal;
var
  Name: AnsiString;
begin
  Result := LynArr;
  for Name in TStringArray.Create('groups', 'login', 'devLogin', 'rbac', 'rbac.inspect', 'docs', 'csv.import', 'csv.export') do Result.Push(LynStr(Name));
end;

function LynPortText(const Which: AnsiString): TLynVal;
begin
  Result := PortFile('text.json')[Which];
end;

function LynAdminDocs: TLynVal;
begin
  Result := PortFile('admin-docs.json')['sections'];
end;

function LynToolPage(const FileName: AnsiString; const Names, Values: array of AnsiString): AnsiString;
var
  Page: AnsiString;
  From, At, I, Hit: SizeInt;
begin
  Page := LynLoadRuntimeAsset(FileName);
  if Page = '' then raise Exception.Create('runtime/dist has no ' + FileName + ': build it with node runtime/build.mjs');
  Result := '';
  From := 1;
  repeat
    At := PosEx('__', Page, From);
    if At = 0 then Break;
    Hit := -1;
    for I := 0 to High(Names) do
      if Copy(Page, At, Length(Names[I])) = Names[I] then Hit := I;
    if Hit < 0 then
    begin
      Result := Result + Copy(Page, From, At - From + 1);
      From := At + 1;
      Continue;
    end;
    Result := Result + Copy(Page, From, At - From) + Values[Hit];
    From := At + Length(Names[Hit]);
  until False;
  Result := Result + Copy(Page, From, Length(Page));
end;

function LynScriptJson(const V: TLynVal): AnsiString;
var
  I: SizeInt;
  Raw: AnsiString;
begin
  Raw := V.ToJson;
  Result := '';
  for I := 1 to Length(Raw) do
    case Raw[I] of
      '<': Result := Result + '\u003C';
      '>': Result := Result + '\u003E';
      '&': Result := Result + '\u0026';
      '''': Result := Result + '\u0027';
    else
      Result := Result + Raw[I];
    end;
  Result := StringReplace(StringReplace(Result, '\/', '/', [rfReplaceAll]), '\"', '\u0022', [rfReplaceAll]);
end;

function LynToolHost(const Req: TLynRequest; const Setting: AnsiString; out Named: Boolean): Boolean;
var
  Host, Name, One: AnsiString;
  I: SizeInt;
begin
  Named := False;
  Host := LynHeaderGet(Req, 'host');
  if Host = '' then Exit(True);
  for I := 1 to Length(Host) do
    if (Host[I] < ' ') or (Host[I] > #126) then Exit(False);
  if not LynHostName(Host, Name) then Exit(False);
  for One in SplitString(LynEnv(Setting), ',') do
    if (Trim(One) <> '') and (LowerCase(Trim(One)) = Name) then
    begin
      Named := True;
      Exit(True);
    end;
  Result := (Name = 'localhost') or EndsStr('.localhost', Name) or LynIsIp(Name);
end;

function LynToolElsewhere(const Req: TLynRequest; Strict: Boolean): AnsiString;
var
  Site, Origin, Host, Scheme: AnsiString;

  function WithPort(const S, OfScheme: AnsiString): AnsiString;
  begin
    Result := S;
    if (Pos(':', Copy(S, RPos(']', S) + 1, Length(S))) = 0) then Result := S + StrUtils.IfThen(OfScheme = 'https', ':443', ':80');
  end;

begin
  Result := '';
  Site := LynHeaderGet(Req, 'sec-fetch-site');
  if (Site <> '') and (Site <> 'same-origin') and (Site <> 'none') and (Strict or (Site <> 'same-site')) then Exit('The request comes from another site');
  Origin := LowerCase(LynHeaderGet(Req, 'origin'));
  if (Origin = '') or (Origin = 'null') then Exit;
  Result := 'The request comes from another site';
  if Copy(Origin, 1, 7) = 'http://' then Scheme := 'http'
  else if Copy(Origin, 1, 8) = 'https://' then Scheme := 'https'
  else Exit;
  Host := LowerCase(LynHeaderGet(Req, 'host'));
  if WithPort(Copy(Origin, Length(Scheme) + 4, Length(Origin)), Scheme) = WithPort(Host, Scheme) then Result := '';
end;

end.
