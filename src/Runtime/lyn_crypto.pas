unit lyn_crypto;

{$mode objfpc}{$H+}
// Hashing counts in 32 bits and wraps around on purpose, also in a build that checks for overflow
{$Q-}{$R-}
{$OPTIMIZATION LEVEL3}

interface

uses
  SysUtils, Classes, BaseUnix, base64, lyn_types;

type
  TSha256Digest = array[0..31] of Byte;

function LynRandomBytes(Len: Integer): RawByteString;
function LynRandomHex(BytesLen: Integer): AnsiString;
function LynBytesToHex(const Data: RawByteString): AnsiString;
function LynBase64Encode(const Data: RawByteString): AnsiString;
function LynBase64Decode(const S: AnsiString): RawByteString;
function LynBase64UrlEncode(const Data: RawByteString): AnsiString;
function LynBase64UrlDecode(const S: AnsiString): RawByteString;

function LynSha256Bytes(const Data: RawByteString): TSha256Digest;
function LynSha256Raw(const Data: RawByteString): RawByteString;
function LynSha256Hex(const Data: RawByteString): AnsiString;
function LynHmacSha256Raw(const Key, Data: RawByteString): RawByteString;
function LynHmacSha256Hex(const Key, Data: RawByteString): AnsiString;
function LynPbkdf2Sha256(const Password, Salt: RawByteString; Iterations, KeyLen: Integer): RawByteString;

function LynConstTimeEq(const A, B: RawByteString): Boolean;
{ PBKDF2 with SHA-256; never fewer rounds than GLynHashRounds }
function LynHashPassword(const Password: AnsiString; Iterations: Integer = 0): AnsiString;
{ With StoredHash '' (nobody has that name) it takes as long as with a real one, and says False }
function LynVerifyPassword(const Password, StoredHash: AnsiString): Boolean;
{ Whether a hash was made with fewer rounds than now: hash the password again after a sign-in }
function LynPasswordNeedsRehash(const StoredHash: AnsiString): Boolean;

{ Audience says what the token is for; one made for something else, or for nothing, isn't accepted for it }
function LynJwtSign(const Payload: TLynVal; const Secret: AnsiString; TtlSec: Int64 = 3600; const Audience: AnsiString = ''): AnsiString;
function LynJwtVerify(const Token, Secret: AnsiString; out Claims: TLynVal; const Audience: AnsiString = ''): Boolean;
{ Until_: when the token ends by itself; without it the jti is kept for a year }
procedure LynJwtRevoke(const Jti: AnsiString; Until_: Int64 = 0);
function LynJwtIsRevoked(const Jti: AnsiString): Boolean;

function LynPkceVerifier: AnsiString;
function LynPkceChallengeS256(const Verifier: AnsiString): AnsiString;

{ A text that a visitor may see but not change. Purpose: what it is for; TtlSec: how long it counts, 0 for always }
function LynSignValue(const Value, Secret: AnsiString; const Purpose: AnsiString = 'value'; TtlSec: Int64 = 0): AnsiString;
{ The same up to a moment (in Unix seconds): two that end at the same one are the same text }
function LynSignValueUntil(const Value, Secret, Purpose: AnsiString; UntilUnix: Int64): AnsiString;
function LynVerifySignedValue(const Signed, Secret: AnsiString; out Value: AnsiString; const Purpose: AnsiString = 'value'): Boolean;

function LynAwsSigV4Headers(const Method, Host, CanonicalUri, CanonicalQuery, Payload, AccessKey, SecretKey, Region, Service, AmzDate: AnsiString): TLynVal;

var
  { What OWASP asks for PBKDF2 with SHA-256 (2023). Tests lower it }
  GLynHashRounds: Integer = 600000;
  { Where withdrawn tokens are kept besides the memory (lyn_auth: the database) }
  GLynJwtKeep: procedure(const Jti: AnsiString; Until_: Int64) = nil;
  GLynJwtKept: function(const Jti: AnsiString): Boolean = nil;

implementation

uses
  DateUtils, StrUtils;

const
  SHA256_K: array[0..63] of Cardinal = (
    $428a2f98, $71374491, $b5c0fbcf, $e9b5dba5, $3956c25b, $59f111f1, $923f82a4, $ab1c5ed5,
    $d807aa98, $12835b01, $243185be, $550c7dc3, $72be5d74, $80deb1fe, $9bdc06a7, $c19bf174,
    $e49b69c1, $efbe4786, $0fc19dc6, $240ca1cc, $2de92c6f, $4a7484aa, $5cb0a9dc, $76f988da,
    $983e5152, $a831c66d, $b00327c8, $bf597fc7, $c6e00bf3, $d5a79147, $06ca6351, $14292967,
    $27b70a85, $2e1b2138, $4d2c6dfc, $53380d13, $650a7354, $766a0abb, $81c2c92e, $92722c85,
    $a2bfe8a1, $a81a664b, $c24b8b70, $c76c51a3, $d192e819, $d6990624, $f40e3585, $106aa070,
    $19a4c116, $1e376c08, $2748774c, $34b0bcb5, $391c0cb3, $4ed8aa4a, $5b9cca4f, $682e6ff3,
    $748f82ee, $78a5636f, $84c87814, $8cc70208, $90befffa, $a4506ceb, $bef9a3f7, $c67178f2
  );

var
  GRevokedLock: TRTLCriticalSection;
  GRevokedJtis: TStringList;

type
  TShaState = array[0..7] of Cardinal;
  TShaBlock = array[0..63] of Byte;

const
  SHA_START: TShaState = ($6a09e667, $bb67ae85, $3c6ef372, $a54ff53a, $510e527f, $9b05688c, $1f83d9ab, $5be0cd19);

procedure ShaBlock(var H: TShaState; const Data);
var
  W: array[0..63] of Cardinal;
  P: PCardinal;
  I: Integer;
  A, B, C, D, E, F, G, V, T1, T2, X, Y: Cardinal;
begin
  P := @Data;
  for I := 0 to 15 do W[I] := BEtoN(Unaligned(P[I]));
  for I := 16 to 63 do
  begin
    X := W[I - 15];
    Y := W[I - 2];
    W[I] := W[I - 16] + W[I - 7] + (RorDWord(X, 7) xor RorDWord(X, 18) xor (X shr 3)) + (RorDWord(Y, 17) xor RorDWord(Y, 19) xor (Y shr 10));
  end;
  A := H[0]; B := H[1]; C := H[2]; D := H[3];
  E := H[4]; F := H[5]; G := H[6]; V := H[7];
  for I := 0 to 63 do
  begin
    T1 := V + (RorDWord(E, 6) xor RorDWord(E, 11) xor RorDWord(E, 25)) + (G xor (E and (F xor G))) + SHA256_K[I] + W[I];
    T2 := (RorDWord(A, 2) xor RorDWord(A, 13) xor RorDWord(A, 22)) + ((A and B) or (C and (A or B)));
    V := G; G := F; F := E; E := D + T1;
    D := C; C := B; B := A; A := T1 + T2;
  end;
  Inc(H[0], A); Inc(H[1], B); Inc(H[2], C); Inc(H[3], D);
  Inc(H[4], E); Inc(H[5], F); Inc(H[6], G); Inc(H[7], V);
end;

{ The end of a message that has Before bytes in front of Data }
procedure ShaFinish(var H: TShaState; const Data: RawByteString; Before: QWord);
var
  Pos_, Left: SizeInt;
  B: TShaBlock;
  Bits: QWord;
begin
  Pos_ := 1;
  while Length(Data) - Pos_ + 1 >= 64 do
  begin
    ShaBlock(H, Data[Pos_]);
    Inc(Pos_, 64);
  end;
  Left := Length(Data) - Pos_ + 1;
  FillChar(B, SizeOf(B), 0);
  if Left > 0 then Move(Data[Pos_], B[0], Left);
  B[Left] := $80;
  if Left > 55 then
  begin
    ShaBlock(H, B);
    FillChar(B, SizeOf(B), 0);
  end;
  Bits := NtoBE(QWord((Before + QWord(Length(Data))) * 8));
  Move(Bits, B[56], 8);
  ShaBlock(H, B);
end;

function ShaDigest(const H: TShaState): TSha256Digest;
var
  I: Integer;
  W: Cardinal;
begin
  for I := 0 to 7 do
  begin
    W := NtoBE(H[I]);
    Move(W, Result[I * 4], 4);
  end;
end;

function LynSha256Bytes(const Data: RawByteString): TSha256Digest;
var
  H: TShaState;
begin
  H := SHA_START;
  ShaFinish(H, Data, 0);
  Result := ShaDigest(H);
end;

function LynSha256Raw(const Data: RawByteString): RawByteString;
var
  D: TSha256Digest;
begin
  D := LynSha256Bytes(Data);
  SetLength(Result, 32);
  Move(D[0], Result[1], 32);
end;

function LynBytesToHex(const Data: RawByteString): AnsiString;
const
  HEX: array[0..15] of Char = '0123456789abcdef';
var
  I: SizeInt;
  B: Byte;
begin
  SetLength(Result, Length(Data) * 2);
  for I := 1 to Length(Data) do
  begin
    B := Ord(Data[I]);
    Result[I * 2 - 1] := HEX[B shr 4];
    Result[I * 2] := HEX[B and $0F];
  end;
end;

function LynSha256Hex(const Data: RawByteString): AnsiString;
begin
  Result := LynBytesToHex(LynSha256Raw(Data));
end;

{ The two halves of HMAC after the key: every message starts from here }
procedure HmacStart(const Key: RawByteString; out Inner, Outer: TShaState);
var
  B: TShaBlock;
  K: RawByteString;
  I: Integer;
begin
  if Length(Key) > 64 then K := LynSha256Raw(Key) else K := Key;
  FillChar(B, SizeOf(B), 0);
  if K <> '' then Move(K[1], B[0], Length(K));
  for I := 0 to 63 do B[I] := B[I] xor $36;
  Inner := SHA_START;
  ShaBlock(Inner, B);
  for I := 0 to 63 do B[I] := B[I] xor $36 xor $5C;
  Outer := SHA_START;
  ShaBlock(Outer, B);
end;

function LynHmacSha256Raw(const Key, Data: RawByteString): RawByteString;
var
  Inner, Outer: TShaState;
  D: TSha256Digest;
begin
  HmacStart(Key, Inner, Outer);
  ShaFinish(Inner, Data, 64);
  D := ShaDigest(Inner);
  Result := '';
  SetLength(Result, 32);
  Move(D[0], Result[1], 32);
  ShaFinish(Outer, Result, 64);
  D := ShaDigest(Outer);
  Move(D[0], Result[1], 32);
end;

function LynHmacSha256Hex(const Key, Data: RawByteString): AnsiString;
begin
  Result := LynBytesToHex(LynHmacSha256Raw(Key, Data));
end;

function LynPbkdf2Sha256(const Password, Salt: RawByteString; Iterations, KeyLen: Integer): RawByteString;
var
  Block, Iter, I: Integer;
  Inner, Outer, H, T: TShaState;
  M: array[0..15] of Cardinal; // a message of 32 bytes with its padding
  First: RawByteString;
  Index: Cardinal;
  D: TSha256Digest;
begin
  Result := '';
  if Iterations < 1 then Iterations := 1;
  if KeyLen < 1 then KeyLen := 32;
  HmacStart(Password, Inner, Outer);
  for Block := 1 to (KeyLen + 31) div 32 do
  begin
    Index := NtoBE(Cardinal(Block));
    First := Salt + '    ';
    Move(Index, First[Length(First) - 3], 4);
    H := Inner;
    ShaFinish(H, First, 64);
    FillChar(M, SizeOf(M), 0);
    M[8] := NtoBE(Cardinal($80000000));
    M[15] := NtoBE(Cardinal((64 + 32) * 8));
    for I := 0 to 7 do M[I] := NtoBE(H[I]);
    H := Outer;
    ShaBlock(H, M);
    T := H;
    for Iter := 2 to Iterations do
    begin
      for I := 0 to 7 do M[I] := NtoBE(H[I]);
      H := Inner;
      ShaBlock(H, M);
      for I := 0 to 7 do M[I] := NtoBE(H[I]);
      H := Outer;
      ShaBlock(H, M);
      for I := 0 to 7 do T[I] := T[I] xor H[I];
    end;
    D := ShaDigest(T);
    SetLength(Result, Length(Result) + 32);
    Move(D[0], Result[Length(Result) - 31], 32);
  end;
  SetLength(Result, KeyLen);
end;

var
  // Opened once: a page needs a nonce for every answer. Two threads that open it at the same moment: one is closed
  GRandom: cint = -1;

function LynRandomBytes(Len: Integer): RawByteString;
var
  Fd: cint;
  Got, R: ssize_t;
begin
  if Len <= 0 then Exit('');
  if GRandom < 0 then
  begin
    Fd := fpOpen('/dev/urandom', O_RdOnly);
    if Fd < 0 then raise Exception.Create('Unable to open /dev/urandom');
    fpfcntl(Fd, F_SETFD, FD_CLOEXEC);
    if InterlockedCompareExchange(GRandom, Fd, -1) <> -1 then fpClose(Fd);
  end;
  SetLength(Result, Len);
  Got := 0;
  while Got < Len do
  begin
    R := fpRead(GRandom, Result[Got + 1], Len - Got);
    if (R < 0) and (fpGetErrno = ESysEINTR) then Continue;
    if R <= 0 then raise Exception.Create('Short read from /dev/urandom');
    Inc(Got, R);
  end;
end;

function LynRandomHex(BytesLen: Integer): AnsiString;
begin
  Result := LynBytesToHex(LynRandomBytes(BytesLen));
end;

function LynBase64Encode(const Data: RawByteString): AnsiString;
begin
  Result := EncodeStringBase64(Data);
end;

function LynBase64Decode(const S: AnsiString): RawByteString;
begin
  try
    Result := DecodeStringBase64(S);
  except
    Result := '';
  end;
end;

function LynBase64UrlEncode(const Data: RawByteString): AnsiString;
begin
  Result := EncodeStringBase64(Data);
  Result := StringReplace(Result, '+', '-', [rfReplaceAll]);
  Result := StringReplace(Result, '/', '_', [rfReplaceAll]);
  Result := StringReplace(Result, '=', '', [rfReplaceAll]);
end;

function LynBase64UrlDecode(const S: AnsiString): RawByteString;
var
  T: AnsiString;
begin
  T := StringReplace(S, '-', '+', [rfReplaceAll]);
  T := StringReplace(T, '_', '/', [rfReplaceAll]);
  while (Length(T) mod 4) <> 0 do
    T := T + '=';
  Result := LynBase64Decode(T);
end;

function LynConstTimeEq(const A, B: RawByteString): Boolean;
var
  I: SizeInt;
  Diff: Byte;
begin
  if Length(A) <> Length(B) then Exit(False);
  Diff := 0;
  for I := 1 to Length(A) do
    Diff := Diff or (Ord(A[I]) xor Ord(B[I]));
  Result := Diff = 0;
end;

function LynHashPassword(const Password: AnsiString; Iterations: Integer): AnsiString;
var
  Salt: RawByteString;
begin
  if Length(Password) > 1024 then raise Exception.Create('A password has at most 1024 bytes');
  if Iterations < GLynHashRounds then Iterations := GLynHashRounds;
  Salt := LynRandomBytes(16);
  Result := 'pbkdf2_sha256$' + IntToStr(Iterations) + '$' + LynBase64UrlEncode(Salt) + '$' + LynBase64UrlEncode(LynPbkdf2Sha256(Password, Salt, Iterations, 32));
end;

function HashParts(const StoredHash: AnsiString; out Rounds: Integer; out Salt, Expected: RawByteString): Boolean;
var
  Parts: TStringArray;
begin
  Rounds := 0;
  Salt := '';
  Expected := '';
  Parts := SplitString(StoredHash, '$');
  if (Length(Parts) <> 4) or (Parts[0] <> 'pbkdf2_sha256') then Exit(False);
  Rounds := StrToIntDef(Parts[1], 0);
  Salt := LynBase64UrlDecode(Parts[2]);
  Expected := LynBase64UrlDecode(Parts[3]);
  // (the bounds: a hash from elsewhere can't keep the server busy)
  Result := (Rounds >= 1000) and (Rounds <= 5000000) and (Length(Salt) >= 8) and (Length(Expected) = 32);
end;

function LynVerifyPassword(const Password, StoredHash: AnsiString): Boolean;
var
  Rounds: Integer;
  Salt, Expected: RawByteString;
begin
  if Length(Password) > 1024 then Exit(False);
  if HashParts(StoredHash, Rounds, Salt, Expected) then
    Exit(LynConstTimeEq(LynPbkdf2Sha256(Password, Salt, Rounds, 32), Expected));
  // As long as for somebody who is there: the time says nothing about who has an account
  LynPbkdf2Sha256(Password, 'nobody has this', GLynHashRounds, 32);
  Result := False;
end;

function LynPasswordNeedsRehash(const StoredHash: AnsiString): Boolean;
var
  Rounds: Integer;
  Salt, Expected: RawByteString;
begin
  Result := not HashParts(StoredHash, Rounds, Salt, Expected) or (Rounds < GLynHashRounds);
end;

function LynJwtSign(const Payload: TLynVal; const Secret: AnsiString; TtlSec: Int64; const Audience: AnsiString): AnsiString;
var
  Header, Body: TLynVal;
  NowUnix: Int64;
  SigningInput, Sig: AnsiString;
begin
  if Length(Secret) < 32 then raise Exception.Create('A token''s secret needs at least 32 bytes');
  NowUnix := DateTimeToUnix(Now, False);
  Header := LynObj([LynStr('alg'), LynStr('HS256'), LynStr('typ'), LynStr('JWT')]);
  Body := Payload.Clone;
  if Body.Kind <> lvObj then Body := LynObj;
  if not Body.Has('iat') then Body['iat'] := NowUnix;
  if (TtlSec > 0) and (not Body.Has('exp')) then Body['exp'] := NowUnix + TtlSec;
  if Audience <> '' then Body['aud'] := Audience;
  if not Body.Has('jti') then Body['jti'] := LynRandomHex(16);
  SigningInput := LynBase64UrlEncode(Header.ToJson) + '.' + LynBase64UrlEncode(Body.ToJson);
  Sig := LynBase64UrlEncode(LynHmacSha256Raw(Secret, SigningInput));
  Result := SigningInput + '.' + Sig;
end;

function LynJwtVerify(const Token, Secret: AnsiString; out Claims: TLynVal; const Audience: AnsiString): Boolean;
var
  Parts: TStringArray;
  Hdr, Body: TLynVal;
  OkH, OkB: Boolean;
  ExpectedSig, ActualSig, Jti: AnsiString;
  NowUnix, ExpVal, NbfVal: Int64;
begin
  Result := False;
  Claims := LynNull;
  if (Length(Secret) < 32) or (Length(Token) > 16384) then Exit;
  Parts := SplitString(Token, '.');
  if Length(Parts) <> 3 then Exit;
  Hdr := LynJsonDecode(LynBase64UrlDecode(Parts[0]), OkH);
  if (not OkH) or (Hdr.GetStr('alg') <> 'HS256') then Exit;
  ExpectedSig := LynBase64UrlEncode(LynHmacSha256Raw(Secret, Parts[0] + '.' + Parts[1]));
  ActualSig := Parts[2];
  if not LynConstTimeEq(ExpectedSig, ActualSig) then Exit;
  Body := LynJsonDecode(LynBase64UrlDecode(Parts[1]), OkB);
  if (not OkB) or (Body.Kind <> lvObj) then Exit;
  NowUnix := DateTimeToUnix(Now, False);
  if Body.GetStr('aud') <> Audience then Exit;
  if Body.Has('exp') then
  begin
    ExpVal := Body.GetInt('exp', 0);
    if NowUnix >= ExpVal then Exit;
  end;
  if Body.Has('nbf') then
  begin
    NbfVal := Body.GetInt('nbf', 0);
    if NowUnix < NbfVal then Exit;
  end;
  Jti := Body.GetStr('jti', '');
  if (Jti <> '') and LynJwtIsRevoked(Jti) then Exit;
  Claims := Body;
  Result := True;
end;

procedure LynJwtRevoke(const Jti: AnsiString; Until_: Int64);
var
  I: Integer;
  T: Int64;
begin
  if Jti = '' then Exit;
  T := DateTimeToUnix(Now, False);
  if Until_ <= 0 then Until_ := T + 366 * 86400;
  EnterCriticalSection(GRevokedLock);
  try
    for I := GRevokedJtis.Count - 1 downto 0 do
      if PtrInt(GRevokedJtis.Objects[I]) < T then GRevokedJtis.Delete(I);
    if GRevokedJtis.IndexOf(Jti) < 0 then GRevokedJtis.AddObject(Jti, TObject(PtrInt(Until_)));
  finally
    LeaveCriticalSection(GRevokedLock);
  end;
  if Assigned(GLynJwtKeep) then GLynJwtKeep(Jti, Until_);
end;

function LynJwtIsRevoked(const Jti: AnsiString): Boolean;
begin
  EnterCriticalSection(GRevokedLock);
  try
    Result := GRevokedJtis.IndexOf(Jti) >= 0;
  finally
    LeaveCriticalSection(GRevokedLock);
  end;
  if not Result and Assigned(GLynJwtKept) then Result := GLynJwtKept(Jti);
end;

function LynPkceVerifier: AnsiString;
begin
  Result := LynBase64UrlEncode(LynRandomBytes(32));
end;

function LynPkceChallengeS256(const Verifier: AnsiString): AnsiString;
begin
  Result := LynBase64UrlEncode(LynSha256Raw(Verifier));
end;

function LynSignValueUntil(const Value, Secret, Purpose: AnsiString; UntilUnix: Int64): AnsiString;
begin
  Result := LynBase64UrlEncode(Value) + '.' + IntToStr(UntilUnix) + '.' + LynBase64UrlEncode(LynHmacSha256Raw(Secret, Purpose + #0 + IntToStr(UntilUnix) + #0 + Value));
end;

function LynSignValue(const Value, Secret, Purpose: AnsiString; TtlSec: Int64): AnsiString;
begin
  if TtlSec > 0 then Result := LynSignValueUntil(Value, Secret, Purpose, DateTimeToUnix(Now, False) + TtlSec)
  else Result := LynSignValueUntil(Value, Secret, Purpose, 0);
end;

function LynVerifySignedValue(const Signed, Secret: AnsiString; out Value: AnsiString; const Purpose: AnsiString): Boolean;
var
  Parts: TStringArray;
  Raw: AnsiString;
  Until_: Int64;
begin
  Result := False;
  Value := '';
  if (Secret = '') or (Length(Signed) > 65536) then Exit;
  Parts := SplitString(Signed, '.');
  if Length(Parts) <> 3 then Exit;
  Raw := LynBase64UrlDecode(Parts[0]);
  if not LynConstTimeEq(Parts[2], LynBase64UrlEncode(LynHmacSha256Raw(Secret, Purpose + #0 + Parts[1] + #0 + Raw))) then Exit;
  Until_ := StrToInt64Def(Parts[1], -1);
  if (Until_ < 0) or ((Until_ > 0) and (DateTimeToUnix(Now, False) >= Until_)) then Exit;
  Value := Raw;
  Result := True;
end;

function LynAwsSigV4Headers(const Method, Host, CanonicalUri, CanonicalQuery, Payload, AccessKey, SecretKey, Region, Service, AmzDate: AnsiString): TLynVal;
var
  DateStamp, PayloadHash, CanonicalHeaders, SignedHeaders, CanonicalReq,
  CredScope, StringToSign, Signature, AuthHeader: AnsiString;
  KDate, KRegion, KService, KSigning: RawByteString;
begin
  DateStamp := Copy(AmzDate, 1, 8);
  PayloadHash := LynSha256Hex(Payload);
  CanonicalHeaders := 'host:' + LowerCase(Host) + #10 +
                      'x-amz-content-sha256:' + PayloadHash + #10 +
                      'x-amz-date:' + AmzDate + #10;
  SignedHeaders := 'host;x-amz-content-sha256;x-amz-date';
  CanonicalReq := UpperCase(Method) + #10 + CanonicalUri + #10 + CanonicalQuery + #10 +
                  CanonicalHeaders + #10 + SignedHeaders + #10 + PayloadHash;
  CredScope := DateStamp + '/' + Region + '/' + Service + '/aws4_request';
  StringToSign := 'AWS4-HMAC-SHA256' + #10 + AmzDate + #10 + CredScope + #10 + LynSha256Hex(CanonicalReq);
  KDate := LynHmacSha256Raw('AWS4' + SecretKey, DateStamp);
  KRegion := LynHmacSha256Raw(KDate, Region);
  KService := LynHmacSha256Raw(KRegion, Service);
  KSigning := LynHmacSha256Raw(KService, 'aws4_request');
  Signature := LynHmacSha256Hex(KSigning, StringToSign);
  AuthHeader := 'AWS4-HMAC-SHA256 Credential=' + AccessKey + '/' + CredScope +
                ', SignedHeaders=' + SignedHeaders + ', Signature=' + Signature;
  Result := LynObj([
    LynStr('Host'), LynStr(Host),
    LynStr('x-amz-date'), LynStr(AmzDate),
    LynStr('x-amz-content-sha256'), LynStr(PayloadHash),
    LynStr('Authorization'), LynStr(AuthHeader)
  ]);
end;

initialization
  InitCriticalSection(GRevokedLock);
  GRevokedJtis := TStringList.Create;
  GRevokedJtis.CaseSensitive := True;
  GRevokedJtis.Sorted := True;

finalization
  GRevokedJtis.Free;
  DoneCriticalSection(GRevokedLock);

end.
