unit lyn_test;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, StrUtils,
  lyn_types, lyn_config, lyn_http, lyn_server;

type
  { Sends requests to the app in this program, without a network. It keeps cookies, as a browser does. Before the first
    one: LynLoadConfig, LynAppReset, LynDbOpen and the registrations, see tests/units.lpr. }
  TLynTestClient = class
  private
    FCookies: TLynVal;
    procedure CaptureCookies(const Res: TLynResponse);
    function CookieHeaderStr: AnsiString;
  public
    constructor Create;
    function Request(const Method, Path: AnsiString; const Body: RawByteString; const ContentType: AnsiString; const ExtraHeaders: TLynVal; const RemoteIp: AnsiString = '127.0.0.1'): TLynResponse; overload;
    function Request(const Method, Path: AnsiString; const Body: RawByteString = ''; const ContentType: AnsiString = ''): TLynResponse; overload;
    function Get(const Path: AnsiString; const RemoteIp: AnsiString = '127.0.0.1'): TLynResponse;
    function PostForm(const Path: AnsiString; const Fields: TLynVal): TLynResponse;
    function PostJson(const Path: AnsiString; const Payload: TLynVal): TLynResponse;
    { As runtime/server.js sends it; Origin: as if a page from there had }
    function Rpc(const FnName: AnsiString; const Args: TLynVal; const Origin: AnsiString = ''): TLynResponse;
  end;

implementation

constructor TLynTestClient.Create;
begin
  inherited Create;
  FCookies := LynObj;
end;

procedure TLynTestClient.CaptureCookies(const Res: TLynResponse);
var
  I: SizeInt;
begin
  for I := 0 to High(Res.Cookies) do
  begin
    if Res.Cookies[I].MaxAge = 0 then FCookies.Del(Res.Cookies[I].Name)
    else FCookies[Res.Cookies[I].Name] := LynStr(Res.Cookies[I].Value);
  end;
end;

function TLynTestClient.CookieHeaderStr: AnsiString;
var
  I: SizeInt;
  P: TLynPair;
begin
  Result := '';
  if FCookies.Kind <> lvObj then Exit;
  for I := 0 to FCookies.Len - 1 do
  begin
    P := LynPairAt(FCookies, I);
    if Result <> '' then Result := Result + '; ';
    Result := Result + P.Key + '=' + P.Val.AsStr;
  end;
end;

function TLynTestClient.Request(const Method, Path: AnsiString; const Body: RawByteString; const ContentType: AnsiString; const ExtraHeaders: TLynVal; const RemoteIp: AnsiString): TLynResponse;
var
  Hdrs: TLynVal;
  I: SizeInt;
  P: TLynPair;
  Req: TLynRequest;
begin
  Hdrs := LynObj([LynStr('host'), LynStr('127.0.0.1:8080')]);
  if CookieHeaderStr <> '' then Hdrs['cookie'] := LynStr(CookieHeaderStr);
  if ContentType <> '' then Hdrs['content-type'] := LynStr(ContentType);
  if ExtraHeaders.Kind = lvObj then
    for I := 0 to ExtraHeaders.Len - 1 do
    begin
      P := LynPairAt(ExtraHeaders, I);
      Hdrs[LowerCase(P.Key)] := P.Val;
    end;
  Req := LynParseRequest(Method, Path, RemoteIp, Hdrs, Body);
  Result := LynHandleRequest(Req);
  CaptureCookies(Result);
end;

function TLynTestClient.Request(const Method, Path: AnsiString; const Body: RawByteString; const ContentType: AnsiString): TLynResponse;
begin
  Result := Request(Method, Path, Body, ContentType, LynObj, '127.0.0.1');
end;

function TLynTestClient.Get(const Path: AnsiString; const RemoteIp: AnsiString): TLynResponse;
begin
  Result := Request('GET', Path, '', '', LynObj, RemoteIp);
end;

function TLynTestClient.PostForm(const Path: AnsiString; const Fields: TLynVal): TLynResponse;
var
  SB: TStringBuilder;
  I: SizeInt;
  P: TLynPair;
begin
  SB := TStringBuilder.Create(128);
  try
    if Fields.Kind = lvObj then
      for I := 0 to Fields.Len - 1 do
      begin
        P := LynPairAt(Fields, I);
        if SB.Length > 0 then SB.Append('&');
        SB.Append(LynUrlEncode(P.Key) + '=' + LynUrlEncode(P.Val.AsStr));
      end;
    Result := Request('POST', Path, SB.ToString, 'application/x-www-form-urlencoded', LynObj);
  finally
    SB.Free;
  end;
end;

function TLynTestClient.PostJson(const Path: AnsiString; const Payload: TLynVal): TLynResponse;
begin
  Result := Request('POST', Path, Payload.ToJson, 'application/json', LynObj);
end;

function TLynTestClient.Rpc(const FnName: AnsiString; const Args: TLynVal; const Origin: AnsiString): TLynResponse;
var
  Hdrs, Payload: TLynVal;
begin
  Hdrs := LynObj([LynStr('x-lyn-rpc'), LynStr('1')]);
  if Origin <> '' then Hdrs['origin'] := LynStr(Origin);
  Payload := LynObj([LynStr('fn'), LynStr(FnName), LynStr('args'), Args]);
  Result := Request('POST', '/_lyn/rpc', Payload.ToJson, 'application/json', Hdrs);
end;

end.
