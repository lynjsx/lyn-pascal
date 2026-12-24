unit lyn_http;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, StrUtils, DateUtils, BaseUnix, Unix, lyn_types, lyn_crypto, lyn_html, lyn_config, lyn_visitor;

type
  TLynCookie = record
    Name: AnsiString;
    Value: AnsiString;
    Path: AnsiString;
    HttpOnly: Boolean;
    Secure: Boolean;
    SameSite: AnsiString;
    MaxAge: Integer;
  end;
  TLynCookieArray = array of TLynCookie;

  TLynRequest = record
    Method: AnsiString;
    RawTarget: AnsiString;
    Path: AnsiString;
    QueryString: AnsiString;
    PeerIp: AnsiString;       // the address that connected
    RemoteIp: AnsiString;     // the visitor's: what a trusted proxy says, otherwise the same
    IsHttps: Boolean;         // a trusted proxy says so
    Sent: THeaderLines;       // the headers as they came
    Headers: TLynVal;
    Query: TLynVal;
    Cookies: TLynVal;
    Params: TLynVal;
    BodyRaw: RawByteString;
    BodyJson: TLynVal;        // nothing when the body isn't JSON: see BodyError
    BodyError: AnsiString;
    Form: TLynVal;
    Files: TLynUploadedFileArray;
    CspNonce: AnsiString;
  end;

  TLynResponse = record
    StatusCode: Integer;
    StatusText: AnsiString;
    Headers: TLynVal;
    Cookies: TLynCookieArray;
    Body: RawByteString;
    IsBinary: Boolean;
    IsSse: Boolean;
  end;

threadvar
  GCurrentRequest: TLynRequest;
  GResponseCookies: TLynCookieArray;
  GResponseExtraHeaders: TLynVal;

function LynUrlDecode(const S: AnsiString): AnsiString;
function LynUrlEncode(const S: AnsiString): AnsiString;
function LynParseQueryString(const QS: AnsiString): TLynVal;
function LynParseCookies(const CookieHeader: AnsiString): TLynVal;
{ Raises ELynRpcError for a request that can't be understood }
function LynParseRequest(const RawMethod, RawTarget, Peer: AnsiString; const Lines: THeaderLines; const RawBody: RawByteString): TLynRequest; overload;
function LynParseRequest(const RawMethod, RawTarget, Peer: AnsiString; const RawHeaders: TLynVal; const RawBody: RawByteString; MaxBodyBytes: Int64 = 10485760): TLynRequest; overload;
{ The path of a request target, decoded once: /%61dmin is /admin. False for what no page can have }
function LynCleanPath(const Raw: AnsiString; out Path: AnsiString): Boolean;
{ A request that changes something may only come from this site's own pages (or an origin of LYN_CORS_ORIGINS): why not, or '' }
function LynFromElsewhere(const Req: TLynRequest; const Cfg: TLynConfig): AnsiString;
{ Lyn Studio, hot reload and the like: only while developing, for a visitor at this computer. False: Why says why not }
function LynIsDevVisitor(const Req: TLynRequest; const Cfg: TLynConfig; out Why: AnsiString): Boolean;
procedure LynParseMultipart(const ContentType: AnsiString; const RawBody: RawByteString; out FormFields: TLynVal; out Files: TLynUploadedFileArray);

{ What a file is by its content; FileName only tells kinds of plain text apart (.csv, .json, .md) }
function LynSniffMime(const Data: RawByteString; const FileName: AnsiString = ''): AnsiString;
{ How a file of the app's own is served }
function LynMimeOfName(const FileName: AnsiString): AnsiString;
{ A name to store an upload under: random, with the ending of what it is }
function LynUploadName(const F: TLynUploadedFile): AnsiString;
function LynValidateUpload(const F: TLynUploadedFile; MaxBytes: Int64; const AllowedMimes: array of AnsiString; out ErrMsg: AnsiString): Boolean;

function LynResMake(Status: Integer = 200; const ContentType: AnsiString = 'text/html; charset=utf-8'; const Body: RawByteString = ''): TLynResponse;
function LynResHtml(const Html: AnsiString; Status: Integer = 200): TLynResponse;
function LynResJson(const V: TLynVal; Status: Integer = 200): TLynResponse;
function LynResText(const Txt: AnsiString; Status: Integer = 200): TLynResponse;
{ Within this site; Away: to any http(s) address, which must not come from a visitor }
function LynResRedirect(const Loc: AnsiString; Status: Integer = 302; Away: Boolean = False): TLynResponse;
{ A file of BaseDir and of no other folder. What can hold a script (HTML, SVG, XML) is a download that runs nowhere,
  because somebody may have uploaded it; OfTheApp: it is the app's own, as those of public/ }
function LynResFile(const BaseDir, RelPath: AnsiString; OfTheApp: Boolean = False): TLynResponse;

procedure LynResSetHeader(var Res: TLynResponse; const Name, Value: AnsiString);
procedure LynResAddCookie(var Res: TLynResponse; const C: TLynCookie);
procedure LynSetCookie(const Name, Value: AnsiString; MaxAge: Integer = 86400; HttpOnly: Boolean = True; const SameSite: AnsiString = 'Lax');
procedure LynClearCookie(const Name: AnsiString);
{ A cookie of this request, as LynSetCookie got it }
function LynCookie(const Name: AnsiString): AnsiString;
procedure LynApplySecurityHeaders(var Res: TLynResponse; const Req: TLynRequest; const Cfg: TLynConfig; IsAuthenticated: Boolean);
function LynIsSafeRedirect(const Loc: AnsiString): Boolean;
function LynFormatHttpResponse(const Res: TLynResponse): RawByteString;
function LynStatusReason(Code: Integer): AnsiString;
function LynHeaderGet(const Req: TLynRequest; const Name: AnsiString; const Def: AnsiString = ''): AnsiString;

implementation

const
  MAX_FIELDS = 1000;
  MAX_FILES = 100;

function LynStatusReason(Code: Integer): AnsiString;
begin
  case Code of
    200: Result := 'OK';
    201: Result := 'Created';
    204: Result := 'No Content';
    301: Result := 'Moved Permanently';
    302: Result := 'Found';
    303: Result := 'See Other';
    304: Result := 'Not Modified';
    307: Result := 'Temporary Redirect';
    308: Result := 'Permanent Redirect';
    400: Result := 'Bad Request';
    401: Result := 'Unauthorized';
    403: Result := 'Forbidden';
    404: Result := 'Not Found';
    405: Result := 'Method Not Allowed';
    408: Result := 'Request Timeout';
    409: Result := 'Conflict';
    413: Result := 'Payload Too Large';
    414: Result := 'URI Too Long';
    415: Result := 'Unsupported Media Type';
    417: Result := 'Expectation Failed';
    422: Result := 'Unprocessable Entity';
    429: Result := 'Too Many Requests';
    431: Result := 'Request Header Fields Too Large';
    500: Result := 'Internal Server Error';
    501: Result := 'Not Implemented';
    502: Result := 'Bad Gateway';
    503: Result := 'Service Unavailable';
    505: Result := 'HTTP Version Not Supported';
  else
    if Code < 400 then Result := 'OK' else Result := 'Error';
  end;
end;

function HexDigit(C: Char): Integer;
begin
  case C of
    '0'..'9': Result := Ord(C) - 48;
    'a'..'f': Result := Ord(C) - 87;
    'A'..'F': Result := Ord(C) - 55;
  else
    Result := -1;
  end;
end;

function LynCleanPath(const Raw: AnsiString; out Path: AnsiString): Boolean;
var
  I, From: SizeInt;
  Seg: AnsiString;
begin
  Path := '';
  Result := False;
  if (Raw = '') or (Raw[1] <> '/') then Exit;
  I := 1;
  while I <= Length(Raw) do
  begin
    if Raw[I] = '%' then
    begin
      if (I + 2 > Length(Raw)) or (HexDigit(Raw[I + 1]) < 0) or (HexDigit(Raw[I + 2]) < 0) then Exit;
      Seg := Chr(HexDigit(Raw[I + 1]) * 16 + HexDigit(Raw[I + 2]));
      // An encoded slash would be a border for some programs and a letter for others
      if Seg = '/' then Exit;
      Path := Path + Seg;
      Inc(I, 3);
      Continue;
    end;
    Path := Path + Raw[I];
    Inc(I);
  end;
  for I := 1 to Length(Path) do
    if (Path[I] < ' ') or (Path[I] = #127) or (Path[I] = '\') then Exit;
  if LynValidUtf8(Path) <> Path then Exit;
  From := 2;
  for I := 2 to Length(Path) + 1 do
    if (I > Length(Path)) or (Path[I] = '/') then
    begin
      Seg := Copy(Path, From, I - From);
      if (Seg = '.') or (Seg = '..') then Exit;
      if (Seg = '') and (I <= Length(Path)) then Exit; // //other.example, a//b
      From := I + 1;
    end;
  if (Length(Path) > 1) and (Path[Length(Path)] = '/') then SetLength(Path, Length(Path) - 1);
  Result := True;
end;

function LynUrlDecode(const S: AnsiString): AnsiString;
var
  I, N: SizeInt;
  SB: TStringBuilder;
begin
  SB := TStringBuilder.Create(Length(S));
  try
    I := 1;
    N := Length(S);
    while I <= N do
    begin
      if S[I] = '+' then
      begin
        SB.Append(' ');
        Inc(I);
      end
      else if (S[I] = '%') and (I + 2 <= N) then
      begin
        if (HexDigit(S[I + 1]) >= 0) and (HexDigit(S[I + 2]) >= 0) then
        begin
          SB.Append(Chr(HexDigit(S[I + 1]) * 16 + HexDigit(S[I + 2])));
          Inc(I, 3);
        end
        else
        begin
          SB.Append(S[I]);
          Inc(I);
        end;
      end
      else
      begin
        SB.Append(S[I]);
        Inc(I);
      end;
    end;
    Result := SB.ToString;
  finally
    SB.Free;
  end;
end;

function LynUrlEncode(const S: AnsiString): AnsiString;
var
  I: SizeInt;
  C: Char;
  SB: TStringBuilder;
begin
  SB := TStringBuilder.Create(Length(S) * 2);
  try
    for I := 1 to Length(S) do
    begin
      C := S[I];
      if C in ['a'..'z', 'A'..'Z', '0'..'9', '-', '_', '.', '~'] then
        SB.Append(C)
      else
        SB.Append('%' + IntToHex(Ord(C), 2));
    end;
    Result := SB.ToString;
  finally
    SB.Free;
  end;
end;

function LynParseQueryString(const QS: AnsiString): TLynVal;
var
  From, I, Eq: SizeInt;
  Part, K, V: AnsiString;
begin
  Result := LynObj;
  From := 1;
  for I := 1 to Length(QS) + 1 do
    if (I > Length(QS)) or (QS[I] = '&') then
    begin
      Part := Copy(QS, From, I - From);
      From := I + 1;
      if Part = '' then Continue;
      Eq := Pos('=', Part);
      if Eq = 0 then Eq := Length(Part) + 1;
      K := LynValidUtf8(LynUrlDecode(Copy(Part, 1, Eq - 1)));
      V := LynValidUtf8(LynUrlDecode(Copy(Part, Eq + 1, Length(Part))));
      if K <> '' then Result[K] := LynStr(V);
      if Result.Len > MAX_FIELDS then raise ELynRpcError.Create(413, 'Too many fields');
    end;
end;

function LynParseCookies(const CookieHeader: AnsiString): TLynVal;
var
  Parts: TStringArray;
  I, Eq: SizeInt;
  Pair, K, V: AnsiString;
begin
  Result := LynObj;
  if Trim(CookieHeader) = '' then Exit;
  Parts := SplitString(CookieHeader, ';');
  for I := 0 to High(Parts) do
  begin
    Pair := Trim(Parts[I]);
    Eq := Pos('=', Pair);
    if Eq <= 1 then Continue;
    K := Trim(Copy(Pair, 1, Eq - 1));
    V := Trim(Copy(Pair, Eq + 1, Length(Pair)));
    if (K <> '') and not Result.Has(K) then Result[K] := LynStr(V);
  end;
end;

function LynHeaderGet(const Req: TLynRequest; const Name: AnsiString; const Def: AnsiString): AnsiString;
begin
  if Req.Headers.Kind <> lvObj then Exit(Def);
  Result := Req.Headers.GetStr(LowerCase(Name), Def);
end;

function ExtractBoundary(const CT: AnsiString): AnsiString;
var
  Low, Rest: AnsiString;
  P, Semi: SizeInt;
begin
  Result := '';
  Low := LowerCase(CT);
  P := Pos('boundary=', Low);
  if P <= 0 then Exit;
  Rest := Trim(Copy(CT, P + 9, Length(CT)));
  if (Length(Rest) > 0) and (Rest[1] = '"') then
  begin
    Rest := Copy(Rest, 2, Length(Rest));
    Semi := Pos('"', Rest);
    if Semi > 0 then Rest := Copy(Rest, 1, Semi - 1);
  end
  else
  begin
    Semi := Pos(';', Rest);
    if Semi > 0 then Rest := Trim(Copy(Rest, 1, Semi - 1));
  end;
  if Length(Rest) > 200 then Exit('');
  Result := Rest;
end;

function ExtractDispAttr(const Disp, Attr: AnsiString): AnsiString;
var
  Needle: AnsiString;
  P, Q: SizeInt;
  Rest: AnsiString;
begin
  Result := '';
  Needle := LowerCase(Attr) + '="';
  P := Pos(Needle, LowerCase(Disp));
  if P <= 0 then Exit;
  Rest := Copy(Disp, P + Length(Needle), Length(Disp));
  Q := Pos('"', Rest);
  if Q > 0 then Result := Copy(Rest, 1, Q - 1);
end;

{ The last part of a path, without what a file system or a header stumbles over }
function CleanFileName(const S: AnsiString): AnsiString;
var
  I: SizeInt;
begin
  Result := '';
  for I := 1 to Length(S) do
    if S[I] in ['/', '\'] then Result := ''
    else if (S[I] >= ' ') and (S[I] <> #127) then Result := Result + S[I];
  Result := LynValidUtf8(Trim(Result));
  while (Result <> '') and (Result[1] = '.') do Delete(Result, 1, 1);
  while Length(Result) > 150 do
  begin
    // whole characters
    I := Length(Result);
    while (I > 1) and (Ord(Result[I]) and $C0 = $80) do Dec(I);
    SetLength(Result, I - 1);
  end;
  if Result = '' then Result := 'file';
end;

procedure LynParseMultipart(const ContentType: AnsiString; const RawBody: RawByteString; out FormFields: TLynVal; out Files: TLynUploadedFileArray);
var
  Boundary, Delim, Part, HdrBlock, Disp, NameAttr, FileAttr: AnsiString;
  BodyPart: RawByteString;
  PosCur, NextPos, SepPos, LineIdx: SizeInt;
  Lines: TStringArray;
  F: TLynUploadedFile;
  N: SizeInt;
begin
  FormFields := LynObj;
  Files := nil;
  Boundary := ExtractBoundary(ContentType);
  if Boundary = '' then Exit;
  Delim := '--' + Boundary;
  PosCur := Pos(Delim, RawBody);
  if PosCur <= 0 then Exit;
  PosCur := PosCur + Length(Delim);
  while PosCur <= Length(RawBody) do
  begin
    if Copy(RawBody, PosCur, 2) = '--' then Break;
    if Copy(RawBody, PosCur, 2) = #13#10 then Inc(PosCur, 2)
    else if Copy(RawBody, PosCur, 1) = #10 then Inc(PosCur, 1);

    NextPos := PosEx(Delim, RawBody, PosCur);
    if NextPos <= 0 then Break;
    Part := Copy(RawBody, PosCur, NextPos - PosCur);
    if (Length(Part) >= 2) and (Copy(Part, Length(Part) - 1, 2) = #13#10) then
      SetLength(Part, Length(Part) - 2)
    else if (Length(Part) >= 1) and (Part[Length(Part)] = #10) then
      SetLength(Part, Length(Part) - 1);

    SepPos := Pos(#13#10#13#10, Part);
    if SepPos > 0 then
    begin
      if SepPos > 16384 then raise ELynRpcError.Create(400, 'Multipart part headers exceed 16KB limit');
      HdrBlock := Copy(Part, 1, SepPos - 1);
      BodyPart := Copy(Part, SepPos + 4, Length(Part));
    end
    else
    begin
      SepPos := Pos(#10#10, Part);
      if SepPos <= 0 then begin PosCur := NextPos + Length(Delim); Continue; end;
      if SepPos > 16384 then raise ELynRpcError.Create(400, 'Multipart part headers exceed 16KB limit');
      HdrBlock := Copy(Part, 1, SepPos - 1);
      BodyPart := Copy(Part, SepPos + 2, Length(Part));
    end;

    Disp := '';
    Lines := SplitString(StringReplace(HdrBlock, #13, '', [rfReplaceAll]), #10);
    for LineIdx := 0 to High(Lines) do
    begin
      if Pos('content-disposition:', LowerCase(Lines[LineIdx])) = 1 then
        Disp := Trim(Copy(Lines[LineIdx], 21, Length(Lines[LineIdx])));
    end;

    NameAttr := ExtractDispAttr(Disp, 'name');
    FileAttr := ExtractDispAttr(Disp, 'filename');
    if FileAttr <> '' then
    begin
      F.FieldName := NameAttr;
      F.FileName := CleanFileName(FileAttr);
      F.Content := BodyPart;
      F.Size := Length(BodyPart);
      F.MimeType := LynSniffMime(BodyPart, F.FileName);
      N := Length(Files);
      if N >= MAX_FILES then raise ELynRpcError.Create(413, 'Too many files');
      SetLength(Files, N + 1);
      Files[N] := F;
    end
    else if NameAttr <> '' then
    begin
      FormFields[LynValidUtf8(NameAttr)] := LynStr(LynValidUtf8(BodyPart));
      if FormFields.Len > MAX_FIELDS then raise ELynRpcError.Create(413, 'Too many fields');
    end;

    PosCur := NextPos + Length(Delim);
  end;
end;

function LynParseRequest(const RawMethod, RawTarget, Peer: AnsiString; const RawHeaders: TLynVal; const RawBody: RawByteString; MaxBodyBytes: Int64): TLynRequest;
var
  Lines: THeaderLines;
  I: SizeInt;
  P: TLynPair;
begin
  if Length(RawBody) > MaxBodyBytes then
    raise ELynRpcError.Create(413, 'The request is too large');
  Lines := nil;
  if RawHeaders.Kind = lvObj then
    for I := 0 to RawHeaders.Len - 1 do
    begin
      P := LynPairAt(RawHeaders, I);
      LynAddHeader(Lines, P.Key, P.Val.AsStr);
    end;
  Result := LynParseRequest(RawMethod, RawTarget, Peer, Lines, RawBody);
end;

function LynParseRequest(const RawMethod, RawTarget, Peer: AnsiString; const Lines: THeaderLines; const RawBody: RawByteString): TLynRequest;
var
  QPos, I: SizeInt;
  CT, Key, Raw: AnsiString;
  Ok: Boolean;
  Hops: TStringArray;
begin
  Result := Default(TLynRequest);
  for I := 1 to Length(RawMethod) do
    if not (RawMethod[I] in ['A'..'Z', '-']) then raise ELynRpcError.Create(400, 'The method isn''t one');
  if RawMethod = '' then raise ELynRpcError.Create(400, 'The method is missing');
  Result.Method := RawMethod;
  Result.RawTarget := RawTarget;
  Result.PeerIp := Peer;
  Result.RemoteIp := Peer;
  Result.Sent := Lines;
  Result.Headers := LynObj;
  for I := 0 to High(Lines) do
  begin
    Key := LowerCase(Lines[I].Name);
    if not Result.Headers.Has(Key) then Result.Headers[Key] := LynStr(Lines[I].Value)
    else if Key = 'cookie' then Result.Headers[Key] := LynStr(Result.Headers.GetStr(Key) + '; ' + Lines[I].Value)
    else Result.Headers[Key] := LynStr(Result.Headers.GetStr(Key) + ', ' + Lines[I].Value);
  end;

  QPos := Pos('?', RawTarget);
  if QPos = 0 then QPos := Length(RawTarget) + 1;
  Raw := Copy(RawTarget, 1, QPos - 1);
  Result.QueryString := Copy(RawTarget, QPos + 1, Length(RawTarget));
  if not LynCleanPath(Raw, Result.Path) then raise ELynRpcError.Create(400, 'The address isn''t one of a page');

  Result.Query := LynParseQueryString(Result.QueryString);
  Result.Cookies := LynParseCookies(LynHeaderGet(Result, 'cookie'));
  Result.Params := LynObj;
  Result.BodyRaw := RawBody;
  Result.BodyJson := LynNull;
  Result.Form := LynObj;
  Result.CspNonce := LynBase64UrlEncode(LynRandomBytes(16));

  // What a proxy says counts only when TRUSTED_PROXIES names it. Read from the right: the left part is the visitor's own
  if LynIpInList(Peer, GLynConfig.TrustedProxies) then
  begin
    Hops := SplitString(LynHeaderGet(Result, 'x-forwarded-for'), ',');
    for I := High(Hops) downto 0 do
    begin
      Key := Trim(Hops[I]);
      if not LynIsIp(Key) then Break;
      Result.RemoteIp := Key;
      if not LynIpInList(Key, GLynConfig.TrustedProxies) then Break;
    end;
    Hops := SplitString(LynHeaderGet(Result, 'x-forwarded-proto'), ',');
    Result.IsHttps := (Length(Hops) > 0) and (LowerCase(Trim(Hops[High(Hops)])) = 'https');
  end;

  CT := LynHeaderGet(Result, 'content-type');
  I := Pos(';', CT);
  Key := CT;
  if I > 0 then Key := Copy(CT, 1, I - 1);
  Key := LowerCase(Trim(Key));
  if Key = 'application/json' then
  begin
    if Length(RawBody) > GLynConfig.MaxJsonBytes then raise ELynRpcError.Create(413, 'The request is too large');
    if RawBody <> '' then Result.BodyJson := LynJsonDecode(RawBody, Ok) else Ok := False;
    if not Ok then
    begin
      Result.BodyJson := LynNull;
      Result.BodyError := 'The request isn''t valid JSON';
    end;
  end
  else if Key = 'application/x-www-form-urlencoded' then
  begin
    if Length(RawBody) > GLynConfig.MaxJsonBytes then raise ELynRpcError.Create(413, 'The request is too large');
    Result.Form := LynParseQueryString(RawBody);
  end
  else if Key = 'multipart/form-data' then
    LynParseMultipart(CT, RawBody, Result.Form, Result.Files);
end;

{ ---- who may ask ---- }

function LynFromElsewhere(const Req: TLynRequest; const Cfg: TLynConfig): AnsiString;
var
  Origin, Site, Host: AnsiString;
  I: SizeInt;
begin
  Result := '';
  Origin := LynHeaderGet(Req, 'origin');
  Site := LowerCase(LynHeaderGet(Req, 'sec-fetch-site'));
  Host := LowerCase(LynHeaderGet(Req, 'host'));
  if Origin <> '' then
    for I := 0 to High(Cfg.CorsOrigins) do
      if Cfg.CorsOrigins[I] = Origin then Exit;
  // (same-site: another name of this domain, which may be somebody else's)
  if (Site <> '') and (Site <> 'same-origin') and (Site <> 'none') then Exit('The request comes from another site');
  if Origin = '' then Exit;
  Origin := LowerCase(Origin);
  if (Host <> '') and ((Origin = 'https://' + Host) or (not Req.IsHttps and (Origin = 'http://' + Host))) then Exit;
  Result := 'The request comes from another site';
end;

function LynIsDevVisitor(const Req: TLynRequest; const Cfg: TLynConfig; out Why: AnsiString): Boolean;
begin
  if LynConfigIsProd(Cfg) then begin Why := 'it is off in production'; Exit(False); end;
  Result := LynIsThisComputer(Req.PeerIp, Req.Sent, Why, LynEnv('LYN_STUDIO_HOSTS') + ',' + LynEnv('LYN_ADMIN_HOSTS'));
end;

{ ---- files ---- }

function LynMimeOfName(const FileName: AnsiString): AnsiString;
const
  KINDS: array[0..33, 0..1] of AnsiString = (
    ('.css', 'text/css; charset=utf-8'), ('.js', 'text/javascript; charset=utf-8'), ('.mjs', 'text/javascript; charset=utf-8'),
    ('.json', 'application/json; charset=utf-8'), ('.map', 'application/json; charset=utf-8'), ('.webmanifest', 'application/manifest+json'),
    ('.svg', 'image/svg+xml'), ('.html', 'text/html; charset=utf-8'), ('.htm', 'text/html; charset=utf-8'), ('.xml', 'application/xml; charset=utf-8'),
    ('.txt', 'text/plain; charset=utf-8'), ('.csv', 'text/csv; charset=utf-8'), ('.md', 'text/markdown; charset=utf-8'),
    ('.png', 'image/png'), ('.jpg', 'image/jpeg'), ('.jpeg', 'image/jpeg'), ('.gif', 'image/gif'), ('.webp', 'image/webp'), ('.avif', 'image/avif'),
    ('.ico', 'image/x-icon'), ('.woff2', 'font/woff2'), ('.woff', 'font/woff'), ('.ttf', 'font/ttf'), ('.otf', 'font/otf'), ('.pdf', 'application/pdf'),
    ('.zip', 'application/zip'), ('.gz', 'application/gzip'), ('.mp4', 'video/mp4'), ('.webm', 'video/webm'), ('.mp3', 'audio/mpeg'),
    ('.wav', 'audio/wav'), ('.ogg', 'audio/ogg'), ('.wasm', 'application/wasm'), ('.vtt', 'text/vtt; charset=utf-8'));
var
  Ext: AnsiString;
  I: Integer;
begin
  Ext := LowerCase(ExtractFileExt(FileName));
  for I := 0 to High(KINDS) do
    if KINDS[I][0] = Ext then Exit(KINDS[I][1]);
  Result := 'application/octet-stream';
end;

function LynSniffMime(const Data: RawByteString; const FileName: AnsiString): AnsiString;
const
  MARKUP: array[0..9] of AnsiString = ('<!doctype html', '<html', '<head', '<body', '<script', '<iframe', '<style', '<title', '<a ', '<img');
var
  Head, Ext: AnsiString;
  I: SizeInt;
begin
  if Copy(Data, 1, 8) = #$89'PNG'#$0D#$0A#$1A#$0A then Exit('image/png');
  if Copy(Data, 1, 3) = #$FF#$D8#$FF then Exit('image/jpeg');
  if (Copy(Data, 1, 6) = 'GIF87a') or (Copy(Data, 1, 6) = 'GIF89a') then Exit('image/gif');
  if (Copy(Data, 1, 4) = 'RIFF') and (Copy(Data, 9, 4) = 'WEBP') then Exit('image/webp');
  if (Copy(Data, 5, 8) = 'ftypavif') then Exit('image/avif');
  if (Copy(Data, 5, 4) = 'ftyp') then Exit('video/mp4');
  if Copy(Data, 1, 5) = '%PDF-' then Exit('application/pdf');
  if Copy(Data, 1, 4) = 'PK'#$03#$04 then Exit('application/zip');
  if Copy(Data, 1, 2) = #$1F#$8B then Exit('application/gzip');
  if (Copy(Data, 1, 3) = 'ID3') then Exit('audio/mpeg');
  if Data = '' then Exit('application/octet-stream');

  // What a browser could take for a page is one, whatever its name
  Head := LowerCase(Copy(Data, 1, 1024));
  if Pos('<svg', Head) > 0 then Exit('image/svg+xml');
  for I := 0 to High(MARKUP) do
    if Pos(MARKUP[I], Head) > 0 then Exit('text/html');
  if Pos('<?xml', Head) = 1 then Exit('application/xml');

  for I := 1 to Length(Data) do
    if (Data[I] < ' ') and not (Data[I] in [#9, #10, #13, #12]) then Exit('application/octet-stream');
  if LynValidUtf8(Data) <> Data then Exit('application/octet-stream');
  Ext := LowerCase(ExtractFileExt(FileName));
  if Ext = '.csv' then Exit('text/csv');
  if Ext = '.json' then Exit('application/json');
  if Ext = '.md' then Exit('text/markdown');
  Result := 'text/plain';
end;

function LynUploadName(const F: TLynUploadedFile): AnsiString;
const
  ENDINGS: array[0..15, 0..1] of AnsiString = (
    ('image/png', '.png'), ('image/jpeg', '.jpg'), ('image/gif', '.gif'), ('image/webp', '.webp'), ('image/avif', '.avif'),
    ('application/pdf', '.pdf'), ('application/zip', '.zip'), ('application/gzip', '.gz'), ('video/mp4', '.mp4'), ('audio/mpeg', '.mp3'),
    ('text/plain', '.txt'), ('text/csv', '.csv'), ('application/json', '.json'), ('text/markdown', '.md'), ('image/svg+xml', '.svg.txt'), ('text/html', '.html.txt'));
var
  Mime: AnsiString;
  I: Integer;
begin
  Mime := LynSniffMime(F.Content, F.FileName);
  Result := LynRandomHex(16) + '.bin';
  for I := 0 to High(ENDINGS) do
    if ENDINGS[I][0] = Mime then Exit(LynRandomHex(16) + ENDINGS[I][1]);
end;

function LynValidateUpload(const F: TLynUploadedFile; MaxBytes: Int64; const AllowedMimes: array of AnsiString; out ErrMsg: AnsiString): Boolean;
var
  I: SizeInt;
  Sniffed: AnsiString;
begin
  Result := False;
  ErrMsg := '';
  if F.Size <= 0 then begin ErrMsg := 'Empty upload'; Exit; end;
  if F.Size > MaxBytes then begin ErrMsg := 'File exceeds maximum allowed size'; Exit; end;
  Sniffed := LynSniffMime(F.Content, F.FileName);
  if Length(AllowedMimes) = 0 then Exit(True);
  for I := 0 to High(AllowedMimes) do
    if LowerCase(Sniffed) = LowerCase(AllowedMimes[I]) then
      Exit(True);
  ErrMsg := 'Disallowed file type: ' + Sniffed;
end;

function LynResMake(Status: Integer; const ContentType: AnsiString; const Body: RawByteString): TLynResponse;
begin
  Result := Default(TLynResponse);
  Result.StatusCode := Status;
  Result.StatusText := LynStatusReason(Status);
  Result.Headers := LynObj([LynStr('Content-Type'), LynStr(ContentType)]);
  Result.Body := Body;
end;

function LynResHtml(const Html: AnsiString; Status: Integer): TLynResponse;
begin
  Result := LynResMake(Status, 'text/html; charset=utf-8', Html);
end;

function LynResJson(const V: TLynVal; Status: Integer): TLynResponse;
begin
  Result := LynResMake(Status, 'application/json; charset=utf-8', V.ToJson);
end;

function LynResText(const Txt: AnsiString; Status: Integer): TLynResponse;
begin
  Result := LynResMake(Status, 'text/plain; charset=utf-8', Txt);
end;

function LynIsSafeRedirect(const Loc: AnsiString): Boolean;
var
  I: SizeInt;
begin
  // Browsers drop tabs and line breaks from an address, so /<tab>/other.example is //other.example, another site
  for I := 1 to Length(Loc) do
    if (Loc[I] < ' ') or (Loc[I] = #127) or (Loc[I] = '\') then Exit(False);
  Result := (Loc <> '') and (Loc[1] = '/') and (Copy(Loc, 1, 2) <> '//');
end;

function LynResRedirect(const Loc: AnsiString; Status: Integer; Away: Boolean): TLynResponse;
var
  Target, Low: AnsiString;
  I: SizeInt;
begin
  Target := Loc;
  if not LynIsSafeRedirect(Loc) then
  begin
    Low := LowerCase(Loc);
    if Away and ((Pos('https://', Low) = 1) or (Pos('http://', Low) = 1)) then
    begin
      for I := 1 to Length(Loc) do
        if (Loc[I] <= ' ') or (Loc[I] = #127) or (Loc[I] = '\') then Target := '/';
    end
    else
      Target := '/';
  end;
  if (Status < 300) or (Status > 308) then Status := 302;
  Result := LynResMake(Status, 'text/plain; charset=utf-8', '');
  LynResSetHeader(Result, 'Location', Target);
end;

function LynResFile(const BaseDir, RelPath: AnsiString; OfTheApp: Boolean): TLynResponse;
var
  FullPath, Tag, Mime: AnsiString;
  FS: TFileStream;
  Data: RawByteString;
begin
  if (not LynResolveSafePath(BaseDir, RelPath, FullPath)) or (not FileExists(FullPath)) or DirectoryExists(FullPath) then
    Exit(LynResText('Not Found', 404));
  FS := TFileStream.Create(FullPath, fmOpenRead or fmShareDenyNone);
  try
    Data := '';
    SetLength(Data, FS.Size);
    if Length(Data) > 0 then FS.ReadBuffer(Data[1], Length(Data));
  finally
    FS.Free;
  end;
  Tag := '"' + Copy(LynSha256Hex(Data), 1, 24) + '"';
  if LynHeaderGet(GCurrentRequest, 'if-none-match') = Tag then
    Result := LynResMake(304, LynMimeOfName(FullPath), '')
  else
    Result := LynResMake(200, LynMimeOfName(FullPath), Data);
  LynResSetHeader(Result, 'ETag', Tag);
  if not OfTheApp then
  begin
    LynResSetHeader(Result, 'Content-Security-Policy', 'default-src ''none''; sandbox');
    Mime := LynMimeOfName(FullPath);
    if (Pos('html', Mime) > 0) or (Pos('xml', Mime) > 0) or (Pos('script', Mime) > 0) then
      LynResSetHeader(Result, 'Content-Disposition', 'attachment');
  end;
  LynResSetHeader(Result, 'Cache-Control', 'no-cache');
  Result.IsBinary := True;
end;

procedure LynResSetHeader(var Res: TLynResponse; const Name, Value: AnsiString);
begin
  if Res.Headers.Kind <> lvObj then Res.Headers := LynObj;
  Res.Headers[LynStripCrLf(Name)] := LynStr(LynStripCrLf(Value));
end;

procedure LynResAddCookie(var Res: TLynResponse; const C: TLynCookie);
var
  N: SizeInt;
begin
  N := Length(Res.Cookies);
  SetLength(Res.Cookies, N + 1);
  Res.Cookies[N] := C;
end;

procedure LynSetCookie(const Name, Value: AnsiString; MaxAge: Integer; HttpOnly: Boolean; const SameSite: AnsiString);
var
  C: TLynCookie;
  I, N: SizeInt;
begin
  for I := 1 to Length(Name) do
    if not (Name[I] in ['a'..'z', 'A'..'Z', '0'..'9', '_', '-', '.']) then raise Exception.Create('A cookie''s name has only letters, digits, _, - and .');
  if Name = '' then raise Exception.Create('A cookie needs a name');
  C.Name := Name;
  // Anything a cookie can't hold is written as %XX, and read back by LynCookie
  C.Value := '';
  for I := 1 to Length(Value) do
    if (Value[I] <= ' ') or (Value[I] >= #127) or (Value[I] in ['"', ',', ';', '\', '%']) then C.Value := C.Value + '%' + HexStr(Ord(Value[I]), 2)
    else C.Value := C.Value + Value[I];
  C.Path := '/';
  C.HttpOnly := HttpOnly;
  C.Secure := GCurrentRequest.IsHttps or LynConfigIsProd(GLynConfig);
  if (LowerCase(SameSite) <> 'strict') and (LowerCase(SameSite) <> 'none') then C.SameSite := 'Lax' else C.SameSite := SameSite;
  C.MaxAge := MaxAge;
  for I := 0 to High(GResponseCookies) do
    if GResponseCookies[I].Name = C.Name then
    begin
      GResponseCookies[I] := C;
      Exit;
    end;
  N := Length(GResponseCookies);
  SetLength(GResponseCookies, N + 1);
  GResponseCookies[N] := C;
end;

procedure LynClearCookie(const Name: AnsiString);
begin
  LynSetCookie(Name, '', 0, True, 'Lax');
end;

function LynCookie(const Name: AnsiString): AnsiString;
begin
  Result := '';
  if GCurrentRequest.Cookies.Kind = lvObj then
    Result := LynUrlDecode(StringReplace(GCurrentRequest.Cookies.GetStr(Name), '+', '%2B', [rfReplaceAll]));
end;

procedure LynApplySecurityHeaders(var Res: TLynResponse; const Req: TLynRequest; const Cfg: TLynConfig; IsAuthenticated: Boolean);

  { What the app set itself stays }
  procedure Default_(const Name, Value: AnsiString);
  begin
    if not Res.Headers.Has(Name) then LynResSetHeader(Res, Name, Value);
  end;

var
  Origin, Vary: AnsiString;
  I: SizeInt;
begin
  Default_('X-Content-Type-Options', 'nosniff');
  Default_('X-Frame-Options', 'DENY');
  Default_('Referrer-Policy', 'strict-origin-when-cross-origin');
  Default_('Cross-Origin-Opener-Policy', 'same-origin');
  Default_('Content-Security-Policy',
    'default-src ''self''; script-src ''self'' ''nonce-' + Req.CspNonce + '''; style-src ''self'' ''unsafe-inline''; img-src ''self'' data: blob: https:; ' +
    'font-src ''self'' data:; connect-src ''self''; object-src ''none''; base-uri ''self''; form-action ''self''; frame-ancestors ''none''');
  if Req.IsHttps then Default_('Strict-Transport-Security', 'max-age=31536000');
  // Nobody else may get a signed-in visitor's page from a cache
  if IsAuthenticated then LynResSetHeader(Res, 'Cache-Control', 'private, no-cache')
  else Default_('Cache-Control', 'no-cache');

  // Other sites that may read answers and call functions: only those of LYN_CORS_ORIGINS
  if Length(Cfg.CorsOrigins) = 0 then Exit;
  Vary := Res.Headers.GetStr('Vary');
  if Vary <> '' then Vary := Vary + ', ';
  LynResSetHeader(Res, 'Vary', Vary + 'Origin');
  Origin := LynHeaderGet(Req, 'origin');
  if Origin = '' then Exit;
  for I := 0 to High(Cfg.CorsOrigins) do
    if Cfg.CorsOrigins[I] = Origin then
    begin
      LynResSetHeader(Res, 'Access-Control-Allow-Origin', Origin);
      LynResSetHeader(Res, 'Access-Control-Allow-Credentials', 'true');
      if Req.Method = 'OPTIONS' then
      begin
        LynResSetHeader(Res, 'Access-Control-Allow-Methods', 'GET, POST, PUT, PATCH, DELETE');
        LynResSetHeader(Res, 'Access-Control-Allow-Headers', 'Content-Type, X-Lyn-Rpc, Authorization');
        LynResSetHeader(Res, 'Access-Control-Max-Age', '600');
      end;
      Exit;
    end;
end;

function LynHttpDate: AnsiString;
const
  DAYS: array[1..7] of AnsiString = ('Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat');
  MONTHS: array[1..12] of AnsiString = ('Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec');
var
  D: TDateTime;
  Year, Month, Day: Word;
begin
  D := UnixToDateTime(FpTime);
  DecodeDate(D, Year, Month, Day);
  Result := DAYS[DayOfWeek(D)] + ', ' + Format('%.2d', [Day]) + ' ' + MONTHS[Month] + ' ' + IntToStr(Year) + FormatDateTime(' hh":"nn":"ss', D) + ' GMT';
end;

{ An address goes out in ASCII: other characters as %XX of their UTF-8, also when an app set the header by hand }
function AsciiAddress(const S: AnsiString): AnsiString;
var
  I: SizeInt;
begin
  Result := '';
  for I := 1 to Length(S) do
    if (S[I] <= ' ') or (S[I] >= #127) then Result := Result + '%' + HexStr(Ord(S[I]), 2) else Result := Result + S[I];
end;

function LynFormatHttpResponse(const Res: TLynResponse): RawByteString;
var
  SB: TStringBuilder;
  I: SizeInt;
  P: TLynPair;
  C: TLynCookie;
  CookieLine: AnsiString;
begin
  SB := TStringBuilder.Create(512 + Length(Res.Body));
  try
    SB.Append('HTTP/1.1 ');
    SB.Append(IntToStr(Res.StatusCode));
    SB.Append(' ');
    if Res.StatusText <> '' then SB.Append(Res.StatusText) else SB.Append(LynStatusReason(Res.StatusCode));
    SB.Append(#13#10);
    SB.Append('Date: ' + LynHttpDate + #13#10);

    if Res.Headers.Kind = lvObj then
      for I := 0 to Res.Headers.Len - 1 do
      begin
        P := LynPairAt(Res.Headers, I);
        SB.Append(LynStripCrLf(P.Key));
        SB.Append(': ');
        if SameText(P.Key, 'Location') then SB.Append(AsciiAddress(LynStripCrLf(P.Val.AsStr))) else SB.Append(LynStripCrLf(P.Val.AsStr));
        SB.Append(#13#10);
      end;

    if not Res.IsSse then
    begin
      if (Res.StatusCode <> 204) and (Res.StatusCode <> 304) then
        SB.Append('Content-Length: ' + IntToStr(Length(Res.Body)) + #13#10);
      SB.Append('Connection: close'#13#10);
    end;

    for I := 0 to High(Res.Cookies) do
    begin
      C := Res.Cookies[I];
      CookieLine := C.Name + '=' + C.Value + '; Path=' + C.Path;
      if C.MaxAge >= 0 then CookieLine := CookieLine + '; Max-Age=' + IntToStr(C.MaxAge);
      if C.HttpOnly then CookieLine := CookieLine + '; HttpOnly';
      if C.Secure then CookieLine := CookieLine + '; Secure';
      if C.SameSite <> '' then CookieLine := CookieLine + '; SameSite=' + C.SameSite;
      SB.Append('Set-Cookie: ');
      SB.Append(CookieLine);
      SB.Append(#13#10);
    end;

    SB.Append(#13#10);
    Result := SB.ToString + Res.Body;
  finally
    SB.Free;
  end;
end;

end.
