unit lyn_visitor;

{$mode objfpc}{$H+}

{ Who a request comes from. LynIsThisComputer is the one answer to "is this the developer at this computer?" for Lyn
  Studio, the Admin Console without a sign-in, the quick sign-in, hot reload and source maps.

  A connection from 127.0.0.1 isn't enough: a tunnel (ngrok, cloudflared) or a proxy on this computer connects from
  there too, for visitors anywhere. Most say in a header for whom they connect, so every address in such a header has to
  be this computer's as well. The headers can only make a visitor less local.

  What passes on nothing can't be told from a local browser: raw TCP (ssh -R, ngrok tcp), and a proxy that isn't set to
  send X-Forwarded-For. docs/security.md says so. }

interface

uses
  SysUtils;

type
  THeaderLine = record
    Name, Value: AnsiString;
  end;
  { Every header as it was sent, also when one name comes twice }
  THeaderLines = array of THeaderLine;

  { An address in 16 bytes; IPv4 as ::ffff:a.b.c.d }
  TIpBytes = array[0..15] of Byte;

procedure LynAddHeader(var Lines: THeaderLines; const Name, Value: AnsiString);

{ Only the usual ways to write one: 127.0.0.1, 2001:db8::1, ::ffff:127.0.0.1. No port, no zone, no 127.1 or 0177.0.0.1 }
function LynParseIp(const S: AnsiString; out B: TIpBytes): Boolean;
function LynIsIp(const S: AnsiString): Boolean;
function LynIpIsV4(const B: TIpBytes): Boolean;
function LynIsLoopback(const Address: AnsiString): Boolean;
{ Whether Address is one of the list: addresses or networks (10.0.0.0/8, 2001:db8::/32) }
function LynIpInList(const Address: AnsiString; const List: array of AnsiString): Boolean;
{ An address of the internet: not this computer, not a private network, nothing reserved }
function LynIsPublicIp(const B: TIpBytes): Boolean;
{ What a rate limit counts: an IPv4 address, or the /64 that one IPv6 customer has }
function LynIpKey(const Address: AnsiString): AnsiString;

{ The name in a Host header in lower case, without port and brackets; False when it names nothing }
function LynHostName(const Host: AnsiString; out Name: AnsiString): Boolean;
{ localhost, *.localhost, 127.0.0.1 or [::1], with any port }
function LynIsLocalHost(const Host: AnsiString): Boolean;

{ Peer: the address that connected, never one from a header. Why: what a refusal can say.
  OwnNames: names besides localhost that the developer gave this computer, with commas between them }
function LynIsThisComputer(const Peer: AnsiString; const Lines: THeaderLines; out Why: AnsiString; const OwnNames: AnsiString = ''): Boolean;

implementation

procedure LynAddHeader(var Lines: THeaderLines; const Name, Value: AnsiString);
begin
  SetLength(Lines, Length(Lines) + 1);
  Lines[High(Lines)].Name := Name;
  Lines[High(Lines)].Value := Value;
end;

function TrimBlank(const S: AnsiString): AnsiString;
var
  A, B: SizeInt;
begin
  A := 1;
  B := Length(S);
  while (A <= B) and (S[A] in [' ', #9]) do Inc(A);
  while (B >= A) and (S[B] in [' ', #9]) do Dec(B);
  Result := Copy(S, A, B - A + 1);
end;

{ ---- addresses ---- }

function ParseV4(const S: AnsiString; out B: TIpBytes): Boolean;
var
  P: SizeInt;
  Part, V, Digits: Integer;
begin
  Result := False;
  B := Default(TIpBytes);
  B[10] := $FF;
  B[11] := $FF;
  P := 1;
  for Part := 0 to 3 do
  begin
    if Part > 0 then
    begin
      if (P > Length(S)) or (S[P] <> '.') then Exit;
      Inc(P);
    end;
    V := 0;
    Digits := 0;
    while (P <= Length(S)) and (S[P] in ['0'..'9']) and (Digits < 3) do
    begin
      if (Digits = 1) and (V = 0) then Exit; // 01: some read it as octal
      V := V * 10 + Ord(S[P]) - 48;
      Inc(Digits);
      Inc(P);
    end;
    if (Digits = 0) or (V > 255) then Exit;
    B[12 + Part] := V;
  end;
  Result := P > Length(S);
end;

function LynParseIp(const S: AnsiString; out B: TIpBytes): Boolean;
var
  P, From: SizeInt;
  Words: array[0..7] of Word;
  Count, Gap, V, Digits, I, Tail: Integer;
  Low: Char;
  V4: TIpBytes;
begin
  B := Default(TIpBytes);
  if (Length(S) < 2) or (Length(S) > 45) then Exit(False);
  if Pos(':', S) = 0 then Exit(ParseV4(S, B));
  Result := False;
  Count := 0;
  Gap := -1;
  P := 1;
  if Copy(S, 1, 2) = '::' then
  begin
    Gap := 0;
    P := 3;
  end
  else if S[1] = ':' then Exit;
  while P <= Length(S) do
  begin
    if Count > 7 then Exit;
    From := P;
    V := 0;
    Digits := 0;
    while (P <= Length(S)) and (S[P] in ['0'..'9', 'a'..'f', 'A'..'F']) do
    begin
      if Digits = 4 then Exit;
      Low := LowerCase(S[P]);
      if Low in ['0'..'9'] then V := V * 16 + Ord(Low) - 48 else V := V * 16 + Ord(Low) - 87;
      Inc(Digits);
      Inc(P);
    end;
    if (P <= Length(S)) and (S[P] = '.') then
    begin
      // ::ffff:127.0.0.1
      if (Count > 6) or not ParseV4(Copy(S, From, Length(S)), V4) then Exit;
      Words[Count] := V4[12] * 256 + V4[13];
      Words[Count + 1] := V4[14] * 256 + V4[15];
      Inc(Count, 2);
      P := Length(S) + 1;
      Break;
    end;
    if Digits = 0 then Exit;
    Words[Count] := V;
    Inc(Count);
    if P > Length(S) then Break;
    if S[P] <> ':' then Exit;
    Inc(P);
    if P > Length(S) then Exit; // ends with one :
    if S[P] = ':' then
    begin
      if Gap >= 0 then Exit;
      Gap := Count;
      Inc(P);
    end;
  end;
  if (Gap < 0) and (Count <> 8) then Exit;
  if (Gap >= 0) and (Count > 7) then Exit;
  if Gap < 0 then Gap := Count;
  for I := 0 to Gap - 1 do
  begin
    B[I * 2] := Words[I] shr 8;
    B[I * 2 + 1] := Words[I] and 255;
  end;
  Tail := Count - Gap;
  for I := 0 to Tail - 1 do
  begin
    B[(8 - Tail + I) * 2] := Words[Gap + I] shr 8;
    B[(8 - Tail + I) * 2 + 1] := Words[Gap + I] and 255;
  end;
  Result := True;
end;

function LynIsIp(const S: AnsiString): Boolean;
var
  B: TIpBytes;
begin
  Result := LynParseIp(S, B);
end;

function LynIpIsV4(const B: TIpBytes): Boolean;
var
  I: Integer;
begin
  for I := 0 to 9 do
    if B[I] <> 0 then Exit(False);
  Result := (B[10] = $FF) and (B[11] = $FF);
end;

function LynIsLoopback(const Address: AnsiString): Boolean;
var
  B: TIpBytes;
  I: Integer;
begin
  if not LynParseIp(Address, B) then Exit(False);
  if LynIpIsV4(B) then Exit(B[12] = 127);
  for I := 0 to 14 do
    if B[I] <> 0 then Exit(False);
  Result := B[15] = 1;
end;

function LynIpInList(const Address: AnsiString; const List: array of AnsiString): Boolean;
var
  A, N: TIpBytes;
  I, J, Bits, Code: Integer;
  Net, Item: AnsiString;
  Slash: SizeInt;
  Same: Boolean;
  Mask: Byte;
begin
  Result := False;
  if not LynParseIp(Address, A) then Exit;
  for I := 0 to High(List) do
  begin
    Item := TrimBlank(List[I]);
    Slash := Pos('/', Item);
    Net := Item;
    if Slash > 0 then Net := Copy(Item, 1, Slash - 1);
    if not LynParseIp(Net, N) or (LynIpIsV4(N) <> LynIpIsV4(A)) then Continue;
    Bits := 128;
    if Slash > 0 then
    begin
      Item := Copy(Item, Slash + 1, 4);
      if (Item = '') or not (Item[1] in ['0'..'9']) then Continue;
      Val(Item, Bits, Code);
      if (Code <> 0) or (Bits > 128) then Continue;
      if LynIpIsV4(N) then
      begin
        if Bits > 32 then Continue;
        Inc(Bits, 96);
      end;
    end;
    Same := True;
    for J := 0 to 15 do
    begin
      if Bits <= J * 8 then Break;
      Mask := 255;
      if Bits < (J + 1) * 8 then Mask := (255 shl ((J + 1) * 8 - Bits)) and 255;
      if (A[J] and Mask) <> (N[J] and Mask) then begin Same := False; Break; end;
    end;
    if Same then Exit(True);
  end;
end;

function LynIsPublicIp(const B: TIpBytes): Boolean;
begin
  if not LynIpIsV4(B) then
    // 2000::/3 without documentation (2001:db8), Teredo (2001:0) and 6to4 (2002), which carry an IPv4 address
    Exit((B[0] and $E0 = $20) and not ((B[0] = $20) and (B[1] = $02)) and
      not ((B[0] = $20) and (B[1] = $01) and (((B[2] = 0) and (B[3] = 0)) or ((B[2] = $0D) and (B[3] = $B8)))));
  case B[12] of
    0, 10, 127, 224..255: Result := False;
    100: Result := B[13] and $C0 <> 64;
    169: Result := B[13] <> 254;
    172: Result := B[13] and $F0 <> 16;
    192: Result := not ((B[13] = 168) or ((B[13] = 0) and (B[14] in [0, 2])));
    198: Result := not ((B[13] in [18, 19]) or ((B[13] = 51) and (B[14] = 100)));
    203: Result := not ((B[13] = 0) and (B[14] = 113));
  else
    Result := True;
  end;
end;

function LynIpKey(const Address: AnsiString): AnsiString;
var
  B: TIpBytes;
  I: Integer;
begin
  if not LynParseIp(Address, B) then Exit(Copy(Address, 1, 64));
  if LynIpIsV4(B) then Exit(IntToStr(B[12]) + '.' + IntToStr(B[13]) + '.' + IntToStr(B[14]) + '.' + IntToStr(B[15]));
  Result := '';
  for I := 0 to 7 do Result := Result + LowerCase(HexStr(B[I], 2));
end;

{ ---- names ---- }

{ Text and maybe :port. The text is what stands in front; False when something else follows it }
function WithoutPort(const S: AnsiString; out Name: AnsiString; out Bracket: Boolean): Boolean;
var
  P, I: SizeInt;
  Rest: AnsiString;
begin
  Result := False;
  Name := '';
  Bracket := (S <> '') and (S[1] = '[');
  if S = '' then Exit;
  if Bracket then
  begin
    P := Pos(']', S);
    if P < 3 then Exit;
    Name := Copy(S, 2, P - 2);
    Rest := Copy(S, P + 1, Length(S));
  end
  else
  begin
    P := Pos(':', S);
    if P = 0 then begin Name := S; Exit(True); end;
    Name := Copy(S, 1, P - 1);
    Rest := Copy(S, P, Length(S));
  end;
  if Rest = '' then Exit(True);
  if (Rest[1] <> ':') or (Length(Rest) < 2) or (Length(Rest) > 6) then Exit;
  for I := 2 to Length(Rest) do
    if not (Rest[I] in ['0'..'9']) then Exit;
  Result := Name <> '';
end;

function LynHostName(const Host: AnsiString; out Name: AnsiString): Boolean;
var
  Bracket: Boolean;
  I: SizeInt;
  B: TIpBytes;
begin
  Result := False;
  if (Length(Host) > 260) or not WithoutPort(TrimBlank(Host), Name, Bracket) then begin Name := ''; Exit; end;
  Name := LowerCase(Name);
  if Bracket then Result := (Pos(':', Name) > 0) and LynParseIp(Name, B)
  else
  begin
    Result := Name[1] <> '.';
    for I := 1 to Length(Name) do
      if not (Name[I] in ['a'..'z', '0'..'9', '-', '_', '.']) then Result := False;
  end;
  if not Result then Name := '';
end;

function LynIsLocalHost(const Host: AnsiString): Boolean;
var
  Name: AnsiString;
begin
  Result := LynHostName(Host, Name) and
    ((Name = 'localhost') or ((Length(Name) > 10) and (Copy(Name, Length(Name) - 9, 10) = '.localhost')) or LynIsLoopback(Name));
end;

{ ---- the headers of proxies ---- }

{ One address of a list: '' says nothing. "192.0.2.1:4711", [2001:db8::1]:4711, a quoted one }
function HopIsHere(const Hop: AnsiString; out Empty: Boolean): Boolean;
var
  S, Name: AnsiString;
  Bracket: Boolean;
begin
  S := TrimBlank(Hop);
  if (Length(S) >= 2) and (S[1] = '"') and (S[Length(S)] = '"') then S := TrimBlank(Copy(S, 2, Length(S) - 2));
  Empty := S = '';
  if Empty then Exit(True);
  if LynIsLoopback(S) then Exit(True);
  if not WithoutPort(S, Name, Bracket) then Exit(False);
  if Bracket then Exit((Pos(':', Name) > 0) and LynIsLoopback(Name));
  Result := LynIsLoopback(Name) or (LowerCase(Name) = 'localhost');
end;

function EndsWith(const S, Tail: AnsiString): Boolean;
begin
  Result := (Length(S) >= Length(Tail)) and (Copy(S, Length(S) - Length(Tail) + 1, Length(Tail)) = Tail);
end;

function LynIsThisComputer(const Peer: AnsiString; const Lines: THeaderLines; out Why: AnsiString; const OwnNames: AnsiString): Boolean;
const
  ADDRESSES: array[0..6] of AnsiString = ('forwarded-for', 'x-real-ip', 'cf-connecting-ip', 'true-client-ip', 'x-client-ip',
    'x-cluster-client-ip', 'fly-client-ip');
var
  Host, HostNam, Proxy, Name, Value, Other: AnsiString;
  Hosts, I, J: SizeInt;
  Told, Known: Boolean;

  procedure Elsewhere(const Header: AnsiString);
  begin
    Why := 'it came through a proxy or tunnel (' + Header + ')';
  end;

  { Each part of a list that says "what=" (Forwarded), or each part }
  function Look(const V, What: AnsiString; IsHost: Boolean): Boolean;
  var
    From, P, Eq: SizeInt;
    Part, N: AnsiString;
    Empty: Boolean;
  begin
    Result := True;
    From := 1;
    for P := 1 to Length(V) + 1 do
      if (P > Length(V)) or (V[P] = ',') or ((What <> '') and (V[P] = ';')) then
      begin
        Part := Copy(V, From, P - From);
        From := P + 1;
        if What <> '' then
        begin
          Eq := Pos('=', Part);
          if (Eq = 0) or (LowerCase(TrimBlank(Copy(Part, 1, Eq - 1))) <> What) then Continue;
          Part := Copy(Part, Eq + 1, Length(Part));
        end;
        if not IsHost then
        begin
          if not HopIsHere(Part, Empty) then Exit(False);
          if not Empty then Told := True;
          Continue;
        end;
        Part := TrimBlank(Part);
        if (Length(Part) >= 2) and (Part[1] = '"') and (Part[Length(Part)] = '"') then Part := Copy(Part, 2, Length(Part) - 2);
        if (Part = '') or LynIsLocalHost(Part) then Continue;
        if not LynHostName(Part, N) or (N <> HostNam) then Exit(False);
      end;
  end;

begin
  Result := False;
  Why := 'it is from another computer';
  if not LynIsLoopback(Peer) then Exit;

  Host := '';
  Hosts := 0;
  for I := 0 to High(Lines) do
    if LowerCase(Lines[I].Name) = 'host' then
    begin
      Host := Lines[I].Value;
      Inc(Hosts);
    end;
  if (Hosts <> 1) or not LynIsLocalHost(Host) and
    (not LynHostName(Host, HostNam) or (Pos(',' + HostNam + ',', ',' + LowerCase(StringReplace(OwnNames, ' ', '', [rfReplaceAll])) + ',') = 0)) then
  begin
    Why := 'it asks for another name than localhost';
    Exit;
  end;
  LynHostName(Host, HostNam);

  Proxy := '';
  Told := False;
  for I := 0 to High(Lines) do
  begin
    // X_Forwarded_For and x-forwarded.for reach some programs under the same name
    Name := LowerCase(Lines[I].Name);
    for J := 1 to Length(Name) do
      if not (Name[J] in ['a'..'z', '0'..'9']) then Name[J] := '-';
    Value := TrimBlank(Lines[I].Value);
    if Value = '' then Continue;
    Known := False;
    for J := 0 to High(ADDRESSES) do
      if EndsWith(Name, ADDRESSES[J]) then Known := True;
    Other := Lines[I].Name;
    if Known then
    begin
      Proxy := Other;
      if not Look(Value, '', False) then begin Elsewhere(Other); Exit; end;
    end
    else if (Name = 'forwarded') or (Name = 'x-forwarded') then
    begin
      Proxy := Other;
      if not Look(Value, 'for', False) or not Look(Value, 'host', True) then begin Elsewhere(Other); Exit; end;
    end
    else if Name = 'x-forwarded-host' then
    begin
      Proxy := Other;
      if not Look(Value, '', True) then begin Elsewhere(Other); Exit; end;
    end
    else if (Name = 'via') or (Copy(Name, 1, 12) = 'x-forwarded-') then
      Proxy := Other;
  end;
  if (Proxy <> '') and not Told then
  begin
    Why := 'it came through a proxy that doesn''t say for whom (it sent ' + Proxy + ')';
    Exit;
  end;
  Why := '';
  Result := True;
end;

end.
