unit lyn_fetch;

{$mode objfpc}{$H+}

{ Requests from the app to other servers, and mail over SMTP. Through libcurl, which every macOS has and nearly every
  Linux (libcurl4): certificates are checked with the system's own list. It is loaded when it is first needed. }

interface

uses
  SysUtils, lyn_types;

type
  ELynFetchError = class(Exception);

{ Method, address, headers, body -> status, headers, body. Address must be http(s), without a name and password in it.
  Where it leads is checked when the connection is made, so that a name which leads to this computer, to the network
  around it or to a cloud's metadata address is refused too. AllowLocal is for an address of the app's own
  configuration, never for one that came from a visitor. Redirects aren't followed: they come back as they are. }
function LynFetch(const Method, Url: AnsiString; const Headers: TLynVal; const Body: RawByteString = '';
  TimeoutMs: Integer = 10000; MaxBytes: Int64 = 5242880; AllowLocal: Boolean = False): TLynVal;
{ The body of an address of the internet; anything but a 200 is an error }
{ A host that LynFetch refuses by its name alone }
function LynIsBlockedHost(const Host: AnsiString): Boolean;

{ Server: smtp://host:587 (STARTTLS is required unless the server is this computer) or smtps://host:465 }
procedure LynSmtpSend(const Server, User, Password, FromAddr: AnsiString; const Rcpt: array of AnsiString; const Message: RawByteString; TimeoutMs: Integer = 20000);

implementation

uses
  ctypes, dynlibs, Sockets, Classes, StrUtils, lyn_visitor;

type
  PCurl = Pointer;
  PSlist = Pointer;
  TSetOpt = function(C: PCurl; Option: cint): cint; cdecl; varargs;
  TGetInfo = function(C: PCurl; Info: cint): cint; cdecl; varargs;

  TJob = record
    Out_: RawByteString;
    Head: TStringList;
    Max: Int64;
    TooMuch, Refused, AllowLocal: Boolean;
    In_: RawByteString;
    InPos: SizeInt;
  end;
  PJob = ^TJob;

  { struct curl_sockaddr }
  TCurlAddr = record
    Family, SockType, Protocol: cint;
    Len: cuint;
    Addr: array[0..127] of Byte;
  end;
  PCurlAddr = ^TCurlAddr;

var
  Lock: TRTLCriticalSection;
  Lib: TLibHandle = NilHandle;
  global_init: function(Flags: clong): cint; cdecl;
  easy_init: function: PCurl; cdecl;
  easy_cleanup: procedure(C: PCurl); cdecl;
  easy_perform: function(C: PCurl): cint; cdecl;
  easy_strerror: function(Code: cint): PAnsiChar; cdecl;
  easy_setopt: TSetOpt;
  easy_getinfo: TGetInfo;
  slist_append: function(L: PSlist; S: PAnsiChar): PSlist; cdecl;
  slist_free_all: procedure(L: PSlist); cdecl;

const
  OPT_WRITEDATA = 10001; OPT_URL = 10002; OPT_PROXY = 10004; OPT_READDATA = 10009; OPT_POSTFIELDS = 10015;
  OPT_HTTPHEADER = 10023; OPT_HEADERDATA = 10029; OPT_CUSTOMREQUEST = 10036; OPT_OPENSOCKETDATA = 10164;
  OPT_USERNAME = 10173; OPT_PASSWORD = 10174; OPT_MAIL_FROM = 10186; OPT_MAIL_RCPT = 10187;
  OPT_WRITEFUNCTION = 20011; OPT_READFUNCTION = 20012; OPT_HEADERFUNCTION = 20079; OPT_OPENSOCKETFUNCTION = 20163;
  OPT_NOBODY = 44; OPT_UPLOAD = 46; OPT_FOLLOWLOCATION = 52; OPT_SSL_VERIFYPEER = 64; OPT_SSL_VERIFYHOST = 81;
  OPT_NOSIGNAL = 99; OPT_USE_SSL = 119; OPT_TIMEOUT_MS = 155; OPT_CONNECTTIMEOUT_MS = 156; OPT_PROTOCOLS = 181;
  OPT_POSTFIELDSIZE_LARGE = 30120; OPT_INFILESIZE_LARGE = 30115;
  INFO_RESPONSE_CODE = $200002;

procedure LoadCurl;
const
  {$IFDEF DARWIN}
  NAMES: array[0..1] of AnsiString = ('/usr/lib/libcurl.4.dylib', 'libcurl.4.dylib');
  {$ELSE}
  NAMES: array[0..2] of AnsiString = ('libcurl.so.4', 'libcurl-gnutls.so.4', 'libcurl.so');
  {$ENDIF}
var
  I: Integer;

  function Need(const Name: AnsiString): Pointer;
  begin
    Result := GetProcedureAddress(Lib, Name);
    if Result = nil then raise ELynFetchError.Create('libcurl has no ' + Name);
  end;

begin
  EnterCriticalSection(Lock);
  try
    if Lib <> NilHandle then Exit;
    for I := 0 to High(NAMES) do
      if Lib = NilHandle then Lib := LoadLibrary(NAMES[I]);
    if Lib = NilHandle then raise ELynFetchError.Create('Requests to other servers and SMTP need libcurl (on Debian and Ubuntu: apt install libcurl4)');
    Pointer(global_init) := Need('curl_global_init');
    Pointer(easy_init) := Need('curl_easy_init');
    Pointer(easy_cleanup) := Need('curl_easy_cleanup');
    Pointer(easy_perform) := Need('curl_easy_perform');
    Pointer(easy_strerror) := Need('curl_easy_strerror');
    Pointer(easy_setopt) := Need('curl_easy_setopt');
    Pointer(easy_getinfo) := Need('curl_easy_getinfo');
    Pointer(slist_append) := Need('curl_slist_append');
    Pointer(slist_free_all) := Need('curl_slist_free_all');
    global_init(3);
  finally
    LeaveCriticalSection(Lock);
  end;
end;

function OnData(P: PAnsiChar; Size, N: csize_t; Job: PJob): csize_t; cdecl;
var
  L: SizeInt;
begin
  N := Size * N;
  L := Length(Job^.Out_);
  if L + Int64(N) > Job^.Max then
  begin
    Job^.TooMuch := True;
    Exit(0);
  end;
  SetLength(Job^.Out_, L + SizeInt(N));
  if N > 0 then Move(P^, Job^.Out_[L + 1], N);
  Result := N;
end;

function OnHeader(P: PAnsiChar; Size, N: csize_t; Job: PJob): csize_t; cdecl;
var
  S: AnsiString;
begin
  N := Size * N;
  SetString(S, P, N);
  if Job^.Head.Count > 200 then Exit(0);
  // (a 100 Continue has headers of its own before the real ones)
  if Copy(S, 1, 5) = 'HTTP/' then Job^.Head.Clear
  else if Trim(S) <> '' then Job^.Head.Add(Trim(S));
  Result := N;
end;

function OnRead(P: PAnsiChar; Size, N: csize_t; Job: PJob): csize_t; cdecl;
var
  Left: SizeInt;
begin
  Left := Length(Job^.In_) - Job^.InPos;
  Result := Size * N;
  if Result > csize_t(Left) then Result := Left;
  if Result > 0 then Move(Job^.In_[Job^.InPos + 1], P^, Result);
  Inc(Job^.InPos, Result);
end;

function OnSocket(Job: PJob; Purpose: cint; A: PCurlAddr): cint; cdecl;
var
  B: TIpBytes;
  Known: Boolean;
begin
  FillChar(B, SizeOf(B), 0);
  Known := True;
  if A^.Family = AF_INET then
  begin
    B[10] := $FF;
    B[11] := $FF;
    Move(A^.Addr[4], B[12], 4);
  end
  else if A^.Family = AF_INET6 then Move(A^.Addr[8], B[0], 16)
  else Known := False;
  if not Known or not (Job^.AllowLocal or LynIsPublicIp(B)) then
  begin
    Job^.Refused := True;
    Exit(-1);
  end;
  Result := fpSocket(A^.Family, A^.SockType, A^.Protocol);
end;

function LynIsBlockedHost(const Host: AnsiString): Boolean;
var
  H: AnsiString;
  B: TIpBytes;
  I: Integer;
  Digits: Boolean;
begin
  if not LynHostName(Host, H) then Exit(True);
  while (H <> '') and (H[Length(H)] = '.') do SetLength(H, Length(H) - 1);
  if LynParseIp(H, B) then Exit(not LynIsPublicIp(B));
  // 2130706433, 0x7f.1 and 127.1 are addresses for some resolvers: only a.b.c.d is one here
  Digits := H <> '';
  for I := RPos('.', H) + 1 to Length(H) do
    if not (H[I] in ['0'..'9']) then Digits := False;
  Result := (H = '') or Digits or (Pos('.', H) = 0) or (Copy(H, RPos('.', H) + 1, 2) = '0x') or AnsiEndsStr('.localhost', H) or
    AnsiEndsStr('.local', H) or AnsiEndsStr('.internal', H) or AnsiEndsStr('.lan', H) or AnsiEndsStr('.home.arpa', H);
end;

{ The host of an http(s) address, or an error }
function HostOf(const Url: AnsiString): AnsiString;
var
  Rest: AnsiString;
  I: SizeInt;
begin
  if AnsiStartsText('https://', Url) then Rest := Copy(Url, 9, Length(Url))
  else if AnsiStartsText('http://', Url) then Rest := Copy(Url, 8, Length(Url))
  else raise ELynFetchError.Create('Only http:// and https:// addresses');
  for I := 1 to Length(Url) do
    if (Url[I] <= ' ') or (Url[I] in ['\', #127]) then raise ELynFetchError.Create('Not a proper address');
  I := 1;
  while (I <= Length(Rest)) and not (Rest[I] in ['/', '?', '#']) do Inc(I);
  Result := Copy(Rest, 1, I - 1);
  if (Result = '') or (Pos('@', Result) > 0) then raise ELynFetchError.Create('Not a proper address');
end;

function LynFetch(const Method, Url: AnsiString; const Headers: TLynVal; const Body: RawByteString; TimeoutMs: Integer; MaxBytes: Int64; AllowLocal: Boolean): TLynVal;
var
  C: PCurl;
  List: PSlist;
  Job: TJob;
  RC, I: Integer;
  Status: clong;
  P: TLynPair;
  Line, M: AnsiString;
  Heads: TLynVal;
  Col: SizeInt;
begin
  Line := HostOf(Url);
  if not AllowLocal and LynIsBlockedHost(Line) then raise ELynFetchError.Create('Requests to ' + Line + ' are not allowed');
  M := UpperCase(Method);
  for I := 1 to Length(M) do
    if not (M[I] in ['A'..'Z']) then raise ELynFetchError.Create('Not a method');
  LoadCurl;
  Job := Default(TJob);
  Job.Max := MaxBytes;
  Job.AllowLocal := AllowLocal;
  Job.Head := TStringList.Create;
  List := nil;
  C := easy_init();
  try
    if C = nil then raise ELynFetchError.Create('libcurl can''t start');
    easy_setopt(C, OPT_URL, PAnsiChar(Url));
    easy_setopt(C, OPT_PROTOCOLS, clong(3));
    easy_setopt(C, OPT_PROXY, PAnsiChar(''));
    easy_setopt(C, OPT_FOLLOWLOCATION, clong(0));
    easy_setopt(C, OPT_SSL_VERIFYPEER, clong(1));
    easy_setopt(C, OPT_SSL_VERIFYHOST, clong(2));
    easy_setopt(C, OPT_NOSIGNAL, clong(1));
    easy_setopt(C, OPT_TIMEOUT_MS, clong(TimeoutMs));
    easy_setopt(C, OPT_CONNECTTIMEOUT_MS, clong(TimeoutMs));
    easy_setopt(C, OPT_WRITEFUNCTION, Pointer(@OnData));
    easy_setopt(C, OPT_WRITEDATA, Pointer(@Job));
    easy_setopt(C, OPT_HEADERFUNCTION, Pointer(@OnHeader));
    easy_setopt(C, OPT_HEADERDATA, Pointer(@Job));
    easy_setopt(C, OPT_OPENSOCKETFUNCTION, Pointer(@OnSocket));
    easy_setopt(C, OPT_OPENSOCKETDATA, Pointer(@Job));
    if M = 'HEAD' then easy_setopt(C, OPT_NOBODY, clong(1))
    else easy_setopt(C, OPT_CUSTOMREQUEST, PAnsiChar(M));
    if Body <> '' then
    begin
      easy_setopt(C, OPT_POSTFIELDS, PAnsiChar(Body));
      easy_setopt(C, OPT_POSTFIELDSIZE_LARGE, Int64(Length(Body)));
    end;
    if Headers.Kind = lvObj then
      for I := 0 to Headers.Len - 1 do
      begin
        P := LynPairAt(Headers, I);
        Line := P.Key + ': ' + P.Val.AsStr;
        if (Pos(#13, Line) > 0) or (Pos(#10, Line) > 0) or (Pos(#0, Line) > 0) then raise ELynFetchError.Create('A header is one line');
        List := slist_append(List, PAnsiChar(Line));
      end;
    if List <> nil then easy_setopt(C, OPT_HTTPHEADER, List);
    RC := easy_perform(C);
    if Job.Refused then raise ELynFetchError.Create('Requests to ' + HostOf(Url) + ' are not allowed: it leads into this network');
    if Job.TooMuch then raise ELynFetchError.Create('The answer is larger than ' + IntToStr(MaxBytes) + ' bytes');
    if RC <> 0 then raise ELynFetchError.Create(HostOf(Url) + ': ' + AnsiString(easy_strerror(RC)));
    Status := 0;
    easy_getinfo(C, INFO_RESPONSE_CODE, Pointer(@Status));
    Heads := LynObj;
    for I := 0 to Job.Head.Count - 1 do
    begin
      Col := Pos(':', Job.Head[I]);
      if Col > 1 then Heads[LowerCase(Copy(Job.Head[I], 1, Col - 1))] := LynStr(Trim(Copy(Job.Head[I], Col + 1, Length(Job.Head[I]))));
    end;
    Result := LynObj([LynStr('status'), LynInt(Status), LynStr('headers'), Heads, LynStr('body'), LynStr(Job.Out_)]);
  finally
    if C <> nil then easy_cleanup(C);
    if List <> nil then slist_free_all(List);
    Job.Head.Free;
  end;
end;

procedure LynSmtpSend(const Server, User, Password, FromAddr: AnsiString; const Rcpt: array of AnsiString; const Message: RawByteString; TimeoutMs: Integer);
var
  C: PCurl;
  List: PSlist;
  Job: TJob;
  RC, I: Integer;
  Rest: AnsiString;

  function Mailbox(const S: AnsiString): AnsiString;
  var
    J: Integer;
  begin
    for J := 1 to Length(S) do
      if (S[J] <= ' ') or (S[J] in ['<', '>', #127]) then raise ELynFetchError.Create('Not a mail address');
    if Pos('@', S) < 2 then raise ELynFetchError.Create('Not a mail address');
    Result := '<' + S + '>';
  end;

begin
  if AnsiStartsText('smtps://', Server) then Rest := Copy(Server, 9, Length(Server))
  else if AnsiStartsText('smtp://', Server) then Rest := Copy(Server, 8, Length(Server))
  else raise ELynFetchError.Create('The mail server is smtp://host:587 or smtps://host:465');
  LoadCurl;
  Job := Default(TJob);
  Job.Max := 1 shl 20;
  Job.In_ := Message;
  Job.Head := TStringList.Create;
  List := nil;
  C := easy_init();
  try
    if C = nil then raise ELynFetchError.Create('libcurl can''t start');
    easy_setopt(C, OPT_URL, PAnsiChar(Server));
    easy_setopt(C, OPT_PROTOCOLS, clong((1 shl 16) or (1 shl 17)));
    easy_setopt(C, OPT_PROXY, PAnsiChar(''));
    easy_setopt(C, OPT_SSL_VERIFYPEER, clong(1));
    easy_setopt(C, OPT_SSL_VERIFYHOST, clong(2));
    if not LynIsLocalHost(Rest) then easy_setopt(C, OPT_USE_SSL, clong(3));
    easy_setopt(C, OPT_NOSIGNAL, clong(1));
    easy_setopt(C, OPT_TIMEOUT_MS, clong(TimeoutMs));
    if User <> '' then
    begin
      easy_setopt(C, OPT_USERNAME, PAnsiChar(User));
      easy_setopt(C, OPT_PASSWORD, PAnsiChar(Password));
    end;
    easy_setopt(C, OPT_MAIL_FROM, PAnsiChar(Mailbox(FromAddr)));
    for I := 0 to High(Rcpt) do List := slist_append(List, PAnsiChar(Mailbox(Rcpt[I])));
    easy_setopt(C, OPT_MAIL_RCPT, List);
    easy_setopt(C, OPT_UPLOAD, clong(1));
    easy_setopt(C, OPT_READFUNCTION, Pointer(@OnRead));
    easy_setopt(C, OPT_READDATA, Pointer(@Job));
    easy_setopt(C, OPT_INFILESIZE_LARGE, Int64(Length(Message)));
    easy_setopt(C, OPT_WRITEFUNCTION, Pointer(@OnData));
    easy_setopt(C, OPT_WRITEDATA, Pointer(@Job));
    RC := easy_perform(C);
    if RC <> 0 then raise ELynFetchError.Create('Mail through ' + Rest + ': ' + AnsiString(easy_strerror(RC)));
  finally
    if C <> nil then easy_cleanup(C);
    if List <> nil then slist_free_all(List);
    Job.Head.Free;
  end;
end;

initialization
  InitCriticalSection(Lock);

finalization
  DoneCriticalSection(Lock);

end.
