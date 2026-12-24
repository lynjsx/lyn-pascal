unit lyn_mask;

{$mode objfpc}{$H+}

{ The one place that takes secrets out of what Studio, the Admin Console and error pages show, or Studio keeps: a message
  of a driver can repeat the address it was given, password included. }

interface

uses
  SysUtils, StrUtils, lyn_types, lyn_config;

const
  LYN_MASKED = '••••••••';

{ Whether a setting, field, header or column of this name holds a secret }
function LynIsSecretName(const Name: AnsiString): Boolean;
{ The same for a setting of .env: there every KEY is one, and an address with a password in it }
function LynIsSecretSetting(const Name, Value: AnsiString): Boolean;
{ Text without the user and password of an address (also one that can't be parsed), the values of password= and the like,
  and the values of secret settings }
function LynMaskSecrets(const Text: AnsiString): AnsiString;
{ The same, of at most 1,000 characters }
function LynMaskMessage(const Text: AnsiString): AnsiString;
{ An address without the values of secret names in its query: /reset?token= }
function LynMaskUrl(const Url: AnsiString): AnsiString;
{ The middle of a secret hidden: shorter than 8 characters hidden whole, up to 15 with two at each end, then four }
function LynMaskMiddle(const Value: AnsiString): AnsiString;
{ V without the values of secret names, however deep. Texts are cut at 2,000 characters }
function LynMaskValue(const V: TLynVal): TLynVal;
{ The first Max characters of S, then an ellipsis. Never cuts a character in two }
function LynCutText(const S: AnsiString; Max: SizeInt): AnsiString;
{ The same with a limit in bytes. Cut: whether something is gone }
function LynCutBytes(const S: AnsiString; Max: SizeInt; out Cut: Boolean): AnsiString;
function LynCountChars(const S: AnsiString): SizeInt;

implementation

uses
  lyn_http;

const
  WORDS: array[0..17] of AnsiString = ('password', 'passwd', 'passphrase', 'pwd', 'secret', 'token', 'apikey', 'accesskey', 'privatekey', 'appkey',
    'credential', 'authorization', 'cookie', 'sessionid', 'csrf', 'signature', 'salt', 'otp');

function LynIsSecretName(const Name: AnsiString): Boolean;
var
  Plain, Low: AnsiString;
  I: SizeInt;
  Parts: TStringArray;
begin
  Low := '';
  for I := 1 to Length(Name) do
  begin
    // (apiKey is api_key)
    if (I > 1) and (Name[I] in ['A'..'Z']) and (Name[I - 1] in ['a'..'z', '0'..'9']) then Low := Low + '_';
    if Name[I] in ['a'..'z', 'A'..'Z', '0'..'9'] then Low := Low + LowerCase(Name[I]) else Low := Low + '_';
  end;
  Plain := StringReplace(Low, '_', '', [rfReplaceAll]);
  for I := 0 to High(WORDS) - 2 do
    if Pos(WORDS[I], Plain) > 0 then Exit(True);
  // Short words count only by themselves: tone_salty is no salt
  Parts := SplitString(Low, '_');
  for I := 0 to High(Parts) do
    case Parts[I] of
      'salt', 'otp', 'pass', 'pin', 'dsn', 'jwt', 'hash', 'auth', 'bearer', 'cvv', 'cvc', 'ssn': Exit(True);
    end;
  // DATABASE_URL and the like hold a password in their address
  Result := (Plain = 'key') or (Copy(Low, Length(Low) - 3, 4) = '_key') and ((Pos('encryption', Low) > 0) or (Pos('signing', Low) > 0) or (Pos('app_', Low) = 1) or (Pos('api', Low) > 0)) or
    (Copy(Low, Length(Low) - 3, 4) = '_url') and ((Pos('database', Low) > 0) or (Pos('redis', Low) > 0) or (Pos('smtp', Low) > 0) or (Pos('db_', Low) = 1) or (Pos('mail', Low) > 0));
end;

function LynIsSecretSetting(const Name, Value: AnsiString): Boolean;
var
  Scheme, Colon: SizeInt;
begin
  if LynIsSecretName(Name) or EndsText('_KEY', Name) or SameText(Name, 'KEY') then Exit(True);
  Scheme := Pos('://', Value);
  if Scheme = 0 then Exit(False);
  Colon := PosEx(':', Value, Scheme + 1);
  Result := (Colon > 0) and (PosEx('@', Value, Colon) > 0);
end;

function LynCountChars(const S: AnsiString): SizeInt;
var
  I: SizeInt;
begin
  Result := 0;
  for I := 1 to Length(S) do
    if Ord(S[I]) and $C0 <> $80 then Inc(Result);
end;

function LynCutText(const S: AnsiString; Max: SizeInt): AnsiString;
var
  I, N: SizeInt;
begin
  if Length(S) <= Max then Exit(S);
  N := 0;
  for I := 1 to Length(S) do
    if Ord(S[I]) and $C0 <> $80 then
    begin
      Inc(N);
      if N > Max then Exit(Copy(S, 1, I - 1) + '…');
    end;
  Result := S;
end;

function LynCutBytes(const S: AnsiString; Max: SizeInt; out Cut: Boolean): AnsiString;
begin
  Cut := Length(S) > Max;
  if not Cut then Exit(S);
  while (Max > 0) and (Ord(S[Max + 1]) and $C0 = $80) do Dec(Max);
  Result := Copy(S, 1, Max) + '…';
end;

function LynMaskMiddle(const Value: AnsiString): AnsiString;
var
  N, Keep, Head, Tail, Seen: SizeInt;
begin
  N := LynCountChars(Value);
  if N < 8 then Exit(LYN_MASKED);
  if N >= 16 then Keep := 4 else Keep := 2;
  Head := 0;
  Seen := 0;
  while Seen <= Keep do
  begin
    Inc(Head);
    if Ord(Value[Head]) and $C0 <> $80 then Inc(Seen);
  end;
  Tail := Length(Value) + 1;
  Seen := 0;
  while Seen < Keep do
  begin
    Dec(Tail);
    if Ord(Value[Tail]) and $C0 <> $80 then Inc(Seen);
  end;
  Result := Copy(Value, 1, Head - 1) + LYN_MASKED + Copy(Value, Tail, Length(Value));
end;

{ Whether Text ends with a quote that closes: one at the start, or after a sign, opens }
function QuoteEnds(const Text: AnsiString): Boolean;
var
  N: SizeInt;
begin
  if (Text = '') or not (Text[Length(Text)] in ['"', '''']) then Exit(False);
  N := Length(Text);
  while (N > 0) and (Text[N] in ['"', '''', '\']) do Dec(N);
  Result := (N > 0) and not (Text[N] in ['(', '<', '[', '{', '=', ',', ';', ':', '`']);
end;

{ A word without what an address in it has before its last @ }
function MaskAddress(const Word_: AnsiString): AnsiString;
var
  At, Scheme, Colon, User: SizeInt;
  Before: AnsiString;
begin
  At := RPos('@', Word_);
  if At = 0 then Exit(Word_);
  Before := Copy(Word_, 1, At - 1);
  Scheme := Pos('://', Before);
  if Scheme > 0 then Exit(Copy(Before, 1, Scheme + 2) + LYN_MASKED + Copy(Word_, At, Length(Word_)));
  Colon := Pos(':', Before);
  while Colon > 0 do
  begin
    if (Colon < At - 1) and not QuoteEnds(Copy(Before, 1, Colon - 1)) then
    begin
      User := Colon;
      while (User > 1) and not (Before[User - 1] in ['"', '''', '`', '(', '<', '[', '{', '=', ',', ';']) do Dec(User);
      Exit(Copy(Before, 1, User - 1) + LYN_MASKED + Copy(Word_, At, Length(Word_)));
    end;
    Colon := PosEx(':', Before, Colon + 1);
  end;
  Result := Word_;
end;

{ password=..., passwd=..., pwd=... }
function MaskAssignments(const S: AnsiString): AnsiString;
var
  Low, Word_: AnsiString;
  I, From, P: SizeInt;
  Quote: Char;
  Found: Boolean;
begin
  Low := LowerCase(S);
  if (Pos('passw', Low) = 0) and (Pos('pwd', Low) = 0) then Exit(S);
  Result := '';
  From := 1;
  I := 1;
  while I <= Length(S) do
  begin
    Found := False;
    for Word_ in TStringArray.Create('password', 'passwd', 'pwd') do
    begin
      if Copy(Low, I, Length(Word_)) <> Word_ then Continue;
      if (I > 1) and (S[I - 1] in ['a'..'z', 'A'..'Z', '0'..'9', '_']) then Continue;
      P := I + Length(Word_);
      while (P <= Length(S)) and (S[P] in [' ', #9]) do Inc(P);
      if (P > Length(S)) or (S[P] <> '=') then Continue;
      Inc(P);
      while (P <= Length(S)) and (S[P] in [' ', #9]) do Inc(P);
      if P > Length(S) then Continue;
      Result := Result + Copy(S, From, P - From) + LYN_MASKED;
      if S[P] in ['"', ''''] then
      begin
        Quote := S[P];
        Inc(P);
        while (P <= Length(S)) and (S[P] <> Quote) do Inc(P);
        Inc(P);
      end
      else
        while (P <= Length(S)) and not (S[P] in [#0..' ', ';', ',', '&', ')']) do Inc(P);
      From := P;
      I := P;
      Found := True;
      Break;
    end;
    if not Found then Inc(I);
  end;
  Result := Result + Copy(S, From, Length(S));
end;

function LynMaskSecrets(const Text: AnsiString): AnsiString;
var
  Env: TLynVal;
  I, From: SizeInt;
  Key, Value, S: AnsiString;
begin
  S := LynValidUtf8(Text);
  Env := LynEnvAll;
  for I := 0 to Env.Len - 1 do
  begin
    Key := LynPairAt(Env, I).Key;
    Value := LynPairAt(Env, I).Val.AsStr;
    if (Length(Value) < 4) or not LynIsSecretSetting(Key, Value) then Continue;
    if (Key = 'PWD') or (Key = 'OLDPWD') or (Key = 'SSH_AUTH_SOCK') or ((Value[1] = '/') and DirectoryExists(Value)) then Continue;
    S := StringReplace(S, Value, LYN_MASKED, [rfReplaceAll]);
    if LynUrlEncode(Value) <> Value then S := StringReplace(S, LynUrlEncode(Value), LYN_MASKED, [rfReplaceAll]);
  end;
  Result := '';
  I := 1;
  while I <= Length(S) do
  begin
    From := I;
    while (I <= Length(S)) and (S[I] > ' ') do Inc(I);
    Result := Result + MaskAddress(Copy(S, From, I - From));
    From := I;
    while (I <= Length(S)) and (S[I] <= ' ') do Inc(I);
    Result := Result + Copy(S, From, I - From);
  end;
  Result := MaskAssignments(Result);
end;

function LynMaskMessage(const Text: AnsiString): AnsiString;
begin
  Result := LynCutText(LynMaskSecrets(Copy(Text, 1, 65536)), 1000);
end;

function HoldsSecret(const Value: AnsiString): Boolean;
var
  Now_, Plain: AnsiString;
  I, P, E: SizeInt;
begin
  Now_ := Value;
  for I := 1 to 4 do
  begin
    P := 1;
    while P <= Length(Now_) do
    begin
      if Now_[P] in ['?', '&', ';'] then
      begin
        E := P + 1;
        while (E <= Length(Now_)) and not (Now_[E] in ['=', '&', ';', '?', '#', ' ']) do Inc(E);
        if (E < Length(Now_)) and (Now_[E] = '=') and LynIsSecretName(LynUrlDecode(Copy(Now_, P + 1, E - P - 1))) then Exit(True);
      end;
      Inc(P);
    end;
    Plain := LynUrlDecode(Now_);
    if Plain = Now_ then Exit(False);
    Now_ := Plain;
  end;
  Result := True;
end;

function LynMaskUrl(const Url: AnsiString): AnsiString;
var
  P, E, V: SizeInt;
begin
  Result := '';
  P := 1;
  while P <= Length(Url) do
  begin
    Result := Result + Url[P];
    if Url[P] in ['?', '&', ';'] then
    begin
      E := P + 1;
      while (E <= Length(Url)) and not (Url[E] in ['=', '&', ';', '?', '#', ' ']) do Inc(E);
      if (E <= Length(Url)) and (Url[E] = '=') then
      begin
        V := E + 1;
        while (V <= Length(Url)) and not (Url[V] in ['&', ';', '#', ' ']) do Inc(V);
        if (V > E + 1) and (LynIsSecretName(LynUrlDecode(Copy(Url, P + 1, E - P - 1))) or HoldsSecret(Copy(Url, E + 1, V - E - 1))) then
        begin
          Result := Result + Copy(Url, P + 1, E - P) + LYN_MASKED;
          P := V;
          Continue;
        end;
      end;
    end;
    Inc(P);
  end;
end;

function LynMaskValue(const V: TLynVal): TLynVal;
var
  I: SizeInt;
  P: TLynPair;
begin
  case V.Kind of
    lvArr:
      begin
        Result := LynArr;
        for I := 0 to V.Len - 1 do
        begin
          if I >= 200 then Break;
          Result.Push(LynMaskValue(V.At[I]));
        end;
      end;
    lvObj:
      begin
        Result := LynObj;
        for I := 0 to V.Len - 1 do
        begin
          if I >= 200 then Break;
          P := LynPairAt(V, I);
          if LynIsSecretName(P.Key) and not P.Val.IsNull then Result[P.Key] := LynStr(LYN_MASKED) else Result[P.Key] := LynMaskValue(P.Val);
        end;
      end;
    lvStr, lvRawHtml: Result := LynStr(LynCutText(LynMaskSecrets(Copy(LynMaskUrl(Copy(V.AsStr, 1, 16384)), 1, 16384)), 2000));
  else
    Result := V;
  end;
end;

end.
