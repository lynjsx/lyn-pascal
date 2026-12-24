unit lyn_builtins;

{$mode objfpc}{$H+}

{ The functions that markup and handlers can use on values the browser has too. The compiler turns length(x) in
  markup into LynB('length', [x]) here and into __pe.pas.length(x) in the browser (runtime/pascal.js): both give the
  same, so the page doesn't change when the browser takes over. Pascal code outside markup calls Pascal's own. }

interface

uses
  SysUtils, Classes, StrUtils, Math, lyn_types, lyn_html, lyn_state;

type
  TLynArgs = array of TLynVal;

const
  LYN_BUILTIN_NAMES: array[0..69] of AnsiString = (
    'length', 'count', 'copy', 'pos', 'lowercase', 'lower', 'uppercase', 'upper', 'trim', 'trimstr', 'trimleft',
    'trimright', 'inttostr', 'strtoint', 'strtointdef', 'floattostr', 'strtofloat', 'strtofloatdef', 'booltostr',
    'str', 'num', 'truthy', 'coalesce', 'formatfloat', 'formatmoney', 'format', 'stringreplace', 'splitstring',
    'join', 'containsstr', 'containstext', 'startswith', 'endswith', 'urlencode', 'encodeuricomponent', 'round',
    'trunc', 'abs', 'ceil', 'floor', 'min', 'max', 'sum', 'get', 'haskey', 'keys', 'values', 'entries', 'merge',
    'reverse', 'push', 'slice', 'concat', 'includes', 'range', 'json_encode', 'json_decode', 'classes', 'z_index',
    'z_index_next', 'z_index_current', 'z_index_release', 'sort', 'map', 'filter', 'find', 'some', 'every',
    'asint', 'asstr');

{ Calls the function with that name (in lower case) }
function LynB(const Name: AnsiString; const A: array of TLynVal): TLynVal;
{ N with Dec digits after the point, rounded as the number is written: 1.005 is 1.01 }
function LynFixed(N: Double; Dec: Integer): AnsiString;
function LynFormatNumber(const Fmt: AnsiString; N: Double): AnsiString;
function LynFormatText(const Fmt: AnsiString; const Args: TLynVal): AnsiString;
function LynUrlEncode(const S: AnsiString): AnsiString;
function UrlEncode(const V: TLynVal): AnsiString;
{ Whether Item is in List: "x in [a, b]" in markup }
function LynIsIn(const Item, List: TLynVal): Boolean;
{ List in order: smaller first }
function LynSort(const List: TLynVal): TLynVal;
{ A reads K: X[K] in markup, where X can be a list and K a number }
function LynIdx(const X, K: TLynVal): TLynVal;
{ The values of a list, or of a map, one by one }
function LynElem(const X: TLynVal; I: SizeInt): TLynVal;
{ The rows of a list with only these fields, each only where When says so: what a page gets of what the server has }
function LynPick(const Rows: TLynVal; const Fields: array of AnsiString; const When: array of Boolean): TLynVal;

implementation

function LynPick(const Rows: TLynVal; const Fields: array of AnsiString; const When: array of Boolean): TLynVal;
var
  I, J: SizeInt;
  Row, Less: TLynVal;
begin
  if not (Rows.Kind in [lvArr, lvObj]) then Exit(Rows);
  if Rows.Kind = lvArr then Result := LynArr else Result := LynObj;
  for I := 0 to Rows.Len - 1 do
  begin
    if Rows.Kind = lvArr then Row := Rows.At[I] else Row := LynPairAt(Rows, I).Val;
    Less := Row;
    if Row.Kind = lvObj then
    begin
      Less := LynObj;
      for J := 0 to High(Fields) do
        if When[J] and Row.Has(Fields[J]) then Less[Fields[J]] := Row[Fields[J]];
    end;
    if Rows.Kind = lvArr then Result.Push(Less) else Result[LynPairAt(Rows, I).Key] := Less;
  end;
end;

function LynElem(const X: TLynVal; I: SizeInt): TLynVal;
begin
  if (I < 0) or (I >= X.Len) then Exit(LynNull);
  case X.Kind of
    lvArr: Result := X.At[I];
    lvObj: Result := LynPairAt(X, I).Val;
  else
    Result := LynNull;
  end;
end;

function ListLen(const X: TLynVal): SizeInt;
begin
  if X.Kind in [lvArr, lvObj] then Result := X.Len else Result := 0;
end;

function LynIdx(const X, K: TLynVal): TLynVal;
var
  N: Int64;
begin
  Result := LynNull;
  case X.Kind of
    lvArr:
      begin
        N := K.AsInt(-1);
        if (N >= 0) and (N < X.Len) then Result := X.At[N];
      end;
    lvObj: Result := X[K.AsStr];
  end;
end;

function LynIsIn(const Item, List: TLynVal): Boolean;
var
  I: SizeInt;
begin
  for I := 0 to ListLen(List) - 1 do
    if LynElem(List, I) = Item then Exit(True);
  Result := False;
end;

{ Rounded, cut off, up or down; what no whole number can hold stays a float }
function LynFloatWhole(F: Double; How: Char): TLynVal;
begin
  if Abs(F) >= 9007199254740992.0 then Exit(LynFloat(F));
  case How of
    'r': Result := LynInt(Round(F)); // to the even one when it is halfway, as Pascal's Round
    'c': Result := LynInt(Ceil64(F));
    'f': Result := LynInt(Floor64(F));
  else
    Result := LynInt(Trunc(F));
  end;
end;

function CompareVals(const A, B: TLynVal): Integer;
begin
  if A < B then Result := -1
  else if A > B then Result := 1
  else Result := 0;
end;

{ Merge sort: equal values keep their order, as in the browser }
function LynSort(const List: TLynVal): TLynVal;
var
  A, T: array of TLynVal;
  N, W, L, M, R, I, J, K: SizeInt;
begin
  N := ListLen(List);
  A := nil;
  T := nil;
  SetLength(A, N);
  SetLength(T, N);
  for I := 0 to N - 1 do A[I] := LynElem(List, I);
  W := 1;
  while W < N do
  begin
    L := 0;
    while L < N do
    begin
      M := Min(L + W, N);
      R := Min(L + 2 * W, N);
      I := L;
      J := M;
      for K := L to R - 1 do
        if (I < M) and ((J >= R) or (CompareVals(A[I], A[J]) <= 0)) then begin T[K] := A[I]; Inc(I); end
        else begin T[K] := A[J]; Inc(J); end;
      L := L + 2 * W;
    end;
    for I := 0 to N - 1 do A[I] := T[I];
    W := W * 2;
  end;
  Result := LynArr;
  for I := 0 to N - 1 do Result.Push(A[I]);
end;

function LynFixed(N: Double; Dec: Integer): AnsiString;
var
  S, Whole, Frac: AnsiString;
  P, E, I: Integer;
  Up, Neg, Zero: Boolean;
begin
  if IsNan(N) or IsInfinite(N) then N := 0;
  if Dec < 0 then Dec := 0;
  if Dec > 100 then Dec := 100;
  Neg := N < 0;
  S := LynFloatToStr(Abs(N));
  E := 0;
  P := Pos('e', S);
  if P > 0 then
  begin
    E := StrToInt(StringReplace(Copy(S, P + 1, 10), '+', '', []));
    S := Copy(S, 1, P - 1);
  end;
  P := Pos('.', S);
  if P > 0 then begin Whole := Copy(S, 1, P - 1); Frac := Copy(S, P + 1, Length(S)); end
  else begin Whole := S; Frac := ''; end;
  if E > 0 then
  begin
    while Length(Frac) < E do Frac := Frac + '0';
    Whole := Whole + Copy(Frac, 1, E);
    Delete(Frac, 1, E);
  end
  else if E < 0 then
  begin
    Frac := StringOfChar('0', -E - Length(Whole)) + Whole + Frac;
    Whole := '0';
  end;
  Up := (Length(Frac) > Dec) and (Frac[Dec + 1] >= '5');
  Frac := Copy(Frac, 1, Dec);
  Frac := Frac + StringOfChar('0', Dec - Length(Frac));
  S := Whole + Frac;
  if Up then
  begin
    I := Length(S);
    while (I > 0) and (S[I] = '9') do begin S[I] := '0'; System.Dec(I); end;
    if I = 0 then S := '1' + S else S[I] := Chr(Ord(S[I]) + 1);
  end;
  Zero := True;
  for I := 1 to Length(S) do Zero := Zero and (S[I] = '0');
  if Dec > 0 then Insert('.', S, Length(S) - Dec + 1);
  if Neg and not Zero then S := '-' + S;
  Result := S;
end;

function Grouped(const Digits: AnsiString): AnsiString;
var
  I: Integer;
begin
  Result := Digits;
  I := Length(Digits) - 2;
  while I > 1 do
  begin
    Insert(',', Result, I);
    I := I - 3;
  end;
end;

{ 0, 0.00, 0.##, #,##0.00, with text before and after: what LynFormatNumber and runtime/pascal.js understand }
function LynFormatNumber(const Fmt: AnsiString; N: Double): AnsiString;
var
  F, IntPart, DecPart, Whole, Frac, Before, After: AnsiString;
  A, B, P, Least, Zeros: Integer;
  Negative: Boolean;

  function Plain(const S: AnsiString): AnsiString;
  begin
    Result := StringReplace(StringReplace(S, '"', '', [rfReplaceAll]), '''', '', [rfReplaceAll]);
  end;

begin
  F := Fmt;
  if Pos(';', F) > 0 then F := Copy(F, 1, Pos(';', F) - 1);
  A := 1;
  while (A <= Length(F)) and not (F[A] in ['#', '0', '.', ',']) do Inc(A);
  if A > Length(F) then Exit(Fmt);
  B := A;
  while (B <= Length(F)) and (F[B] in ['#', '0', '.', ',']) do Inc(B);
  Before := Copy(F, 1, A - 1);
  After := Copy(F, B, Length(F));
  F := Copy(F, A, B - A);
  P := Pos('.', F);
  if P > 0 then begin IntPart := Copy(F, 1, P - 1); DecPart := StringReplace(Copy(F, P + 1, Length(F)), ',', '', [rfReplaceAll]); end
  else begin IntPart := F; DecPart := ''; end;
  Least := RPos('0', DecPart);
  Whole := LynFixed(Abs(N), Length(DecPart));
  P := Pos('.', Whole);
  Frac := '';
  if P > 0 then begin Frac := Copy(Whole, P + 1, Length(Whole)); Whole := Copy(Whole, 1, P - 1); end;
  while (Length(Frac) > Least) and (Frac[Length(Frac)] = '0') do SetLength(Frac, Length(Frac) - 1);
  Zeros := 0;
  for P := 1 to Length(IntPart) do if IntPart[P] = '0' then Inc(Zeros);
  while Length(Whole) < Zeros do Whole := '0' + Whole;
  if (Whole = '0') and (Zeros = 0) then Whole := '';
  Negative := False;
  if N < 0 then
  begin
    for P := 1 to Length(Whole) do Negative := Negative or (Whole[P] in ['1'..'9']);
    for P := 1 to Length(Frac) do Negative := Negative or (Frac[P] in ['1'..'9']);
  end;
  if Pos(',', IntPart) > 0 then Whole := Grouped(Whole);
  Result := Plain(Before) + Whole;
  if Negative then Result := '-' + Result;
  if Frac <> '' then Result := Result + '.' + Frac;
  Result := Result + Plain(After);
end;

function LynFormatText(const Fmt: AnsiString; const Args: TLynVal): AnsiString;
var
  I, J, Next, Width, Prec, P: Integer;
  Left: Boolean;
  T: Char;
  V: TLynVal;
  O, W: AnsiString;
  N: Int64;
begin
  Result := '';
  Next := 0;
  I := 1;
  while I <= Length(Fmt) do
  begin
    if Fmt[I] <> '%' then begin Result := Result + Fmt[I]; Inc(I); Continue; end;
    J := I + 1;
    if (J <= Length(Fmt)) and (Fmt[J] = '%') then begin Result := Result + '%'; I := J + 1; Continue; end;
    Left := (J <= Length(Fmt)) and (Fmt[J] = '-');
    if Left then Inc(J);
    Width := 0;
    while (J <= Length(Fmt)) and (Fmt[J] in ['0'..'9']) do begin Width := Min(Width * 10 + Ord(Fmt[J]) - 48, 1000); Inc(J); end;
    Prec := -1;
    if (J < Length(Fmt)) and (Fmt[J] = '.') and (Fmt[J + 1] in ['0'..'9']) then
    begin
      Prec := 0;
      Inc(J);
      while (J <= Length(Fmt)) and (Fmt[J] in ['0'..'9']) do begin Prec := Min(Prec * 10 + Ord(Fmt[J]) - 48, 100); Inc(J); end;
    end;
    if (J > Length(Fmt)) or not (Fmt[J] in ['s', 'd', 'u', 'f', 'n', 'x', 'S', 'D', 'U', 'F', 'N', 'X']) then
    begin
      Result := Result + '%';
      Inc(I);
      Continue;
    end;
    T := LowerCase(Fmt[J]);
    V := LynElem(Args, Next);
    Inc(Next);
    case T of
      's': begin O := V.AsStr; if Prec >= 0 then O := Copy(O, 1, Prec); end;
      'd', 'u':
        begin
          N := V.AsInt;
          O := IntToStr(N);
          if N < 0 then Delete(O, 1, 1);
          while Length(O) < Prec do O := '0' + O;
          if N < 0 then O := '-' + O;
        end;
      'x': O := IntToHex(V.AsInt, Max(Prec, 1));
    else
      if Prec < 0 then Prec := 2;
      O := LynFixed(V.AsFloat, Prec);
      if T = 'n' then
      begin
        W := O;
        if W[1] = '-' then Delete(W, 1, 1);
        P := Pos('.', W);
        if P = 0 then W := Grouped(W) else W := Grouped(Copy(W, 1, P - 1)) + Copy(W, P, Length(W));
        if O[1] = '-' then O := '-' + W else O := W;
      end;
    end;
    while Length(O) < Width do
      if Left then O := O + ' ' else O := ' ' + O;
    Result := Result + O;
    I := J + 1;
  end;
end;

function UrlEncode(const V: TLynVal): AnsiString;
begin
  Result := LynUrlEncode(V.AsStr);
end;

function LynUrlEncode(const S: AnsiString): AnsiString;
var
  I: SizeInt;
  T: AnsiString;
begin
  Result := '';
  T := LynValidUtf8(S);
  for I := 1 to Length(T) do
    if T[I] in ['a'..'z', 'A'..'Z', '0'..'9', '-', '_', '.', '~'] then Result := Result + T[I]
    else Result := Result + '%' + IntToHex(Ord(T[I]), 2);
end;

function ToFloatText(F: Double): AnsiString;
var
  FS: TFormatSettings;
begin
  FS := DefaultFormatSettings;
  FS.DecimalSeparator := '.';
  if F = 0 then Exit('0');
  Result := FloatToStrF(F, ffGeneral, 15, 0, FS);
end;

function LynB(const Name: AnsiString; const A: array of TLynVal): TLynVal;

  function V(I: Integer): TLynVal;
  begin
    if I <= High(A) then Result := A[I] else Result := LynNull;
  end;

  function S(I: Integer; const Def: AnsiString = ''): AnsiString;
  begin
    if I <= High(A) then Result := A[I].AsStr else Result := Def;
  end;

  function Layer: AnsiString;
  begin
    if High(A) >= 0 then Result := A[0].AsStr else Result := 'modal';
  end;

var
  How: TReplaceFlags;
  I, F, T: Int64;
  L: SizeInt;
  Total: Double;
  AllInt: Boolean;
  Parts: TStringArray;
  P: TLynPair;
  R: TLynVal;
  Ok: Boolean;
  Ks: TStringArray;

  { A whole float as a float stays one here; the browser has one kind of number }
  function Number(D: Double): TLynVal;
  begin
    if (Frac(D) = 0) and (Abs(D) < 9007199254740992.0) then Result := LynInt(Trunc(D)) else Result := LynFloat(D);
  end;

begin
  Result := LynNull;
  case Name of
    'length', 'count': Result := LynInt(V(0).Len);
    'copy':
      begin
        F := V(1).AsInt(1);
        if F < 1 then F := 1;
        if High(A) >= 2 then T := V(2).AsInt else T := High(SizeInt);
        if T < 0 then T := 0;
        Result := LynStr(System.Copy(S(0), F, T));
      end;
    'pos': Result := LynInt(System.Pos(S(0), S(1)));
    'lowercase', 'lower': Result := LynStr(SysUtils.LowerCase(S(0)));
    'uppercase', 'upper': Result := LynStr(SysUtils.UpperCase(S(0)));
    'trim', 'trimstr': Result := LynStr(SysUtils.Trim(S(0)));
    'trimleft': Result := LynStr(SysUtils.TrimLeft(S(0)));
    'trimright': Result := LynStr(SysUtils.TrimRight(S(0)));
    'inttostr': Result := LynStr(IntToStr(V(0).AsInt));
    'strtoint': Result := LynInt(V(0).AsInt);
    'strtointdef', 'asint': Result := LynInt(V(0).AsInt(V(1).AsInt));
    'floattostr': Result := LynStr(ToFloatText(V(0).AsFloat));
    'strtofloat': Result := Number(V(0).AsFloat);
    'strtofloatdef', 'num': Result := Number(V(0).AsFloat(V(1).AsFloat));
    'booltostr': if V(0).Truthy then Result := LynStr('true') else Result := LynStr('false');
    'str': Result := LynStr(S(0));
    'asstr': Result := LynStr(V(0).AsStr(S(1)));
    'truthy': Result := LynBool(V(0).Truthy);
    'coalesce': Result := LynCoalesce(V(0), V(1));
    'formatfloat': Result := LynStr(LynFormatNumber(S(0), V(1).AsFloat));
    'formatmoney': Result := LynStr(LynFormatNumber('#,##0.00', V(0).AsFloat));
    'format': Result := LynStr(LynFormatText(S(0), V(1)));
    'stringreplace':
      if S(1) = '' then Result := LynStr(S(0))
      else
      begin
        // The compiler makes a text of [rfReplaceAll, rfIgnoreCase]; without them all are replaced
        How := [];
        if (High(A) < 3) or (Pos('all', S(3)) > 0) then Include(How, rfReplaceAll);
        if Pos('case', S(3)) > 0 then Include(How, rfIgnoreCase);
        Result := LynStr(SysUtils.StringReplace(S(0), S(1), S(2), How));
      end;
    'splitstring':
      begin
        Result := LynArr;
        if S(0) = '' then Exit;
        if S(1, ',') = '' then begin Result.Push(LynStr(S(0))); Exit; end;
        Parts := TStringArray(S(0).Split([S(1, ',')]));
        for L := 0 to High(Parts) do Result.Push(LynStr(Parts[L]));
        // Split leaves out an empty text at the end
        if RightStr(S(0), Length(S(1, ','))) = S(1, ',') then
          if (Length(Parts) = 0) or (Parts[High(Parts)] <> '') then Result.Push(LynStr(''));
      end;
    'join':
      begin
        Parts := nil;
        SetLength(Parts, ListLen(V(0)));
        for L := 0 to High(Parts) do Parts[L] := LynElem(V(0), L).AsStr;
        Result := LynStr(string.Join(S(1, ','), Parts));
      end;
    'containsstr': Result := LynBool(System.Pos(S(1), S(0)) > 0);
    'containstext': Result := LynBool(System.Pos(SysUtils.LowerCase(S(1)), SysUtils.LowerCase(S(0))) > 0);
    'startswith': Result := LynBool(System.Copy(S(0), 1, Length(S(1))) = S(1));
    'endswith': Result := LynBool(RightStr(S(0), Length(S(1))) = S(1));
    'urlencode', 'encodeuricomponent': Result := LynStr(LynUrlEncode(S(0)));
    'round': Result := LynFloatWhole(V(0).AsFloat, 'r');
    'trunc': Result := LynFloatWhole(V(0).AsFloat, 't');
    'ceil': Result := LynFloatWhole(V(0).AsFloat, 'c');
    'floor': Result := LynFloatWhole(V(0).AsFloat, 'f');
    'abs': if V(0).AsFloat < 0 then Result := -V(0) else Result := V(0) - LynInt(0);
    'min': if V(0).AsFloat <= V(1).AsFloat then Result := V(0) - LynInt(0) else Result := V(1) - LynInt(0);
    'max': if V(0).AsFloat >= V(1).AsFloat then Result := V(0) - LynInt(0) else Result := V(1) - LynInt(0);
    'sum':
      begin
        Total := 0;
        AllInt := True;
        R := LynInt(0);
        for L := 0 to ListLen(V(0)) - 1 do
        begin
          if LynElem(V(0), L).Kind = lvFloat then AllInt := False;
          if AllInt then R := R + (LynElem(V(0), L) - LynInt(0));
          Total := Total + LynElem(V(0), L).AsFloat;
        end;
        if AllInt then Result := R else Result := LynFloat(Total);
      end;
    'get':
      if V(0).Kind = lvObj then Result := V(0).Get(S(1), V(2))
      else Result := LynIdx(V(0), V(1));
    'haskey': Result := LynBool((V(0).Kind = lvObj) and V(0).Has(S(1)));
    'keys':
      begin
        Result := LynArr;
        if V(0).Kind <> lvObj then Exit;
        Ks := V(0).Keys;
        for L := 0 to High(Ks) do Result.Push(LynStr(Ks[L]));
      end;
    'values':
      begin
        Result := LynArr;
        for L := 0 to ListLen(V(0)) - 1 do Result.Push(LynElem(V(0), L));
      end;
    'entries':
      begin
        Result := LynArr;
        if V(0).Kind = lvObj then
          for L := 0 to V(0).Len - 1 do
          begin
            P := LynPairAt(V(0), L);
            Result.Push(LynObj([LynStr('key'), LynStr(P.Key), LynStr('value'), P.Val]));
          end;
      end;
    'merge': Result := LynMerge(V(0), V(1));
    'reverse':
      begin
        Result := LynArr;
        for L := ListLen(V(0)) - 1 downto 0 do Result.Push(LynElem(V(0), L));
      end;
    'push':
      begin
        Result := LynArr;
        if V(0).Kind = lvArr then for L := 0 to V(0).Len - 1 do Result.Push(V(0).At[L]);
        Result.Push(V(1));
      end;
    'slice':
      begin
        Result := LynArr;
        F := V(1).AsInt;
        if F < 0 then F := Max(0, ListLen(V(0)) + F);
        if High(A) >= 2 then T := V(2).AsInt else T := -1;
        if (T < 0) or (T > ListLen(V(0))) then T := ListLen(V(0));
        for I := F to T - 1 do Result.Push(LynElem(V(0), I));
      end;
    'concat':
      begin
        Result := LynArr;
        for L := 0 to ListLen(V(0)) - 1 do Result.Push(LynElem(V(0), L));
        for L := 0 to ListLen(V(1)) - 1 do Result.Push(LynElem(V(1), L));
      end;
    'includes':
      if V(0).Kind in [lvStr, lvRawHtml] then Result := LynBool(System.Pos(S(1), S(0)) > 0)
      else Result := LynBool((V(0).Kind = lvArr) and LynIsIn(V(1), V(0)));
    'range':
      begin
        Result := LynArr;
        F := V(0).AsInt;
        T := V(1).AsInt;
        if T - F > 99999 then T := F + 99999;
        for I := F to T do Result.Push(LynInt(I));
      end;
    'json_encode': Result := LynStr(V(0).ToJson);
    'json_decode':
      begin
        Result := LynJsonDecode(S(0), Ok);
        if not Ok then Result := LynNull;
      end;
    'classes':
      Result := LynClasses(A);
    'sort': Result := LynSort(V(0));
    'z_index': Result := LynInt(z_index(Layer));
    'z_index_next': Result := LynInt(z_index_next(Layer));
    'z_index_current': Result := LynInt(z_index_current(Layer));
    'z_index_release': Result := LynInt(z_index_release(Layer));
  else
    raise Exception.Create(Name + ' isn''t one of Lyn''s functions');
  end;
end;

end.
