unit lyn_types;

{$mode objfpc}{$H+}{$modeswitch advancedrecords}

interface

uses
  SysUtils, Classes, Math;


const
  FD_CLOEXEC = 1; { fcntl: closed in programs that are started. FPC 3.2.2 has no name for it on Linux }
type
  TLynValKind = (lvNull, lvBool, lvInt, lvFloat, lvStr, lvArr, lvObj, lvRawHtml);
  TStringArray = array of AnsiString;

  ILynContainer = interface;

  TLynVal = record
  public
    Kind: TLynValKind;
    BVal: Boolean;
    IVal: Int64;
    FVal: Double;
    SVal: AnsiString;
    Ref: ILynContainer;

    function GetKey(const K: AnsiString): TLynVal;
    procedure SetKey(const K: AnsiString; const V: TLynVal);
    function GetIdx(Idx: SizeInt): TLynVal;
    procedure SetIdx(Idx: SizeInt; const V: TLynVal);

    property Items[const K: AnsiString]: TLynVal read GetKey write SetKey; default;
    property At[Idx: SizeInt]: TLynVal read GetIdx write SetIdx;

    function IsNull: Boolean;
    function Truthy: Boolean;
    function Len: SizeInt;
    function AsStr(const Def: AnsiString = ''): AnsiString;
    function AsInt(Def: Int64 = 0): Int64;
    function AsFloat(Def: Double = 0.0): Double;
    function AsBool(Def: Boolean = False): Boolean;
    function Has(const K: AnsiString): Boolean;
    function Get(const K: AnsiString; const Def: TLynVal): TLynVal;
    function GetStr(const K: AnsiString; const Def: AnsiString = ''): AnsiString;
    function GetInt(const K: AnsiString; Def: Int64 = 0): Int64;
    function GetFloat(const K: AnsiString; Def: Double = 0.0): Double;
    function GetBool(const K: AnsiString; Def: Boolean = False): Boolean;
    procedure Push(const V: TLynVal);
    procedure Del(const K: AnsiString);
    function Keys: TStringArray;
    function Clone: TLynVal;
    function ToJson: AnsiString;
    function ToSafeJson: AnsiString;
  end;

  PLynVal = ^TLynVal;
  TLynValArray = array of TLynVal;

  TLynPair = record
    Key: AnsiString;
    Val: TLynVal;
  end;
  TLynPairArray = array of TLynPair;

  ILynContainer = interface
    ['{7D3B9E10-2C41-4A89-9E71-04E31F8A2101}']
    function Count: SizeInt;
    function GetItem(Idx: SizeInt): TLynVal;
    procedure SetItem(Idx: SizeInt; const V: TLynVal);
    procedure PushItem(const V: TLynVal);
    function HasKey(const K: AnsiString): Boolean;
    function GetByKey(const K: AnsiString; out Found: Boolean): TLynVal;
    procedure SetByKey(const K: AnsiString; const V: TLynVal);
    procedure DeleteKey(const K: AnsiString);
    function GetPair(Idx: SizeInt): TLynPair;
    function CloneContainer(Depth: Integer = 0): ILynContainer;
  end;

  TLynNode = record
    Html: AnsiString;
  end;
  TLynNodeArray = array of TLynNode;

  TLynUploadedFile = record
    FieldName: AnsiString;
    FileName: AnsiString;
    MimeType: AnsiString;
    Size: Int64;
    Content: RawByteString;
  end;
  TLynUploadedFileArray = array of TLynUploadedFile;

  ELynRpcError = class(Exception)
  public
    StatusCode: Integer;
    Details: TLynVal;
    constructor Create(AStatus: Integer; const AMsg: AnsiString);
    constructor CreateWithDetails(AStatus: Integer; const AMsg: AnsiString; const ADetails: TLynVal);
  end;

  ELynCompileError = class(Exception)
  public
    FileName: AnsiString;
    Line: Integer;
    Col: Integer;
    Code: AnsiString;
    constructor Create(const ACode, AFile: AnsiString; ALine, ACol: Integer; const AMsg: AnsiString);
  end;

  ELynRedirect = class(Exception)
  public
    Location: AnsiString;
    StatusCode: Integer;
    constructor Create(const ALoc: AnsiString; AStatus: Integer = 302);
  end;

  ELynNotFound = class(Exception);

operator := (const S: AnsiString): TLynVal;
operator := (N: Int64): TLynVal;
operator := (N: Integer): TLynVal;
operator := (F: Double): TLynVal;
operator := (B: Boolean): TLynVal;

operator + (const A, B: TLynVal): TLynVal;
operator + (const A: TLynVal; const B: AnsiString): TLynVal;
operator + (const A: AnsiString; const B: TLynVal): TLynVal;
operator + (const A: TLynVal; B: Int64): TLynVal;
operator + (A: Int64; const B: TLynVal): TLynVal;
operator - (const A, B: TLynVal): TLynVal;
operator - (const A: TLynVal; B: Int64): TLynVal;
operator - (A: Int64; const B: TLynVal): TLynVal;
operator * (const A, B: TLynVal): TLynVal;
operator / (const A, B: TLynVal): TLynVal;
operator div (const A, B: TLynVal): TLynVal;
operator mod (const A, B: TLynVal): TLynVal;
operator - (const A: TLynVal): TLynVal;
operator = (const A, B: TLynVal): Boolean;
operator = (const A: TLynVal; const B: AnsiString): Boolean;
operator = (const A: AnsiString; const B: TLynVal): Boolean;
operator = (const A: TLynVal; B: Int64): Boolean;
operator = (A: Int64; const B: TLynVal): Boolean;
operator = (const A: TLynVal; B: Boolean): Boolean;
operator <> (const A, B: TLynVal): Boolean;
operator <> (const A: TLynVal; const B: AnsiString): Boolean;
operator <> (const A: AnsiString; const B: TLynVal): Boolean;
operator <> (const A: TLynVal; B: Int64): Boolean;
operator <> (A: Int64; const B: TLynVal): Boolean;
operator <> (const A: TLynVal; B: Boolean): Boolean;
operator < (const A, B: TLynVal): Boolean;
operator < (const A: TLynVal; B: Int64): Boolean;
operator <= (const A, B: TLynVal): Boolean;
operator <= (const A: TLynVal; B: Int64): Boolean;
operator > (const A, B: TLynVal): Boolean;
operator > (const A: TLynVal; B: Int64): Boolean;
operator >= (const A, B: TLynVal): Boolean;
operator >= (const A: TLynVal; B: Int64): Boolean;
operator not (const A: TLynVal): Boolean;
operator and (const A, B: TLynVal): Boolean;
operator and (A: Boolean; const B: TLynVal): Boolean;
operator and (const A: TLynVal; B: Boolean): Boolean;
operator or (const A, B: TLynVal): Boolean;
operator or (A: Boolean; const B: TLynVal): Boolean;
operator or (const A: TLynVal; B: Boolean): Boolean;

operator := (const S: AnsiString): TLynNode;
operator := (const V: TLynVal): TLynNode;
operator := (N: Int64): TLynNode;
operator := (N: Integer): TLynNode;
operator := (B: Boolean): TLynNode;
operator + (const A, B: TLynNode): TLynNode;

function LynPairAt(const V: TLynVal; Idx: SizeInt): TLynPair;
function LynNull: TLynVal;
function LynBool(B: Boolean): TLynVal;
function LynInt(N: Int64): TLynVal;
function LynFloat(F: Double): TLynVal;
function LynStr(const S: AnsiString): TLynVal;
function LynRaw(const Html: AnsiString): TLynVal;
function LynArr: TLynVal; overload;
function LynArr(const Vals: array of TLynVal): TLynVal; overload;
function LynObj: TLynVal; overload;
function LynObj(const Pairs: array of TLynVal): TLynVal; overload;

function LynJsonEncode(const V: TLynVal): AnsiString;
function LynSafeJson(const V: TLynVal): AnsiString;
const
  { How deep arrays and objects may be nested in JSON that is read: deeper is refused, never followed }
  LYN_JSON_MAX_DEPTH = 64;

{ The text of a number, as JavaScript writes it: the shortest one that reads back as the same number. What the
  server draws and what the browser draws again are then the same text. }
function LynFloatToStr(F: Double): AnsiString;
{ Reads a decimal number and nothing else: no '$ff', no '0x10', no text after it }
function LynTryStrToNum(const S: AnsiString; out F: Double; out N: Int64; out IsInt: Boolean): Boolean;
{ TryStrToFloat, but one that is too large is no number on every system (FPC raises EOverflow for it on Linux) }
function LynTryStrToFloat(const S: AnsiString; out F: Double): Boolean;
{ S with every byte that isn't part of valid UTF-8 replaced by U+FFFD, as browsers do }
function LynUtf8Char(C: LongWord): AnsiString;
function LynValidUtf8(const S: AnsiString): AnsiString;
function LynJsonDecode(const S: AnsiString; out Ok: Boolean): TLynVal; overload;
function LynJsonDecode(const S: AnsiString): TLynVal; overload;
function LynJsonEscapeStr(const S: AnsiString; SafeHtml: Boolean = False): AnsiString;

function LynEscapeHtml(const S: AnsiString): AnsiString;
function LynNodeEmpty: TLynNode;
function LynNodeRaw(const Html: AnsiString): TLynNode;
function LynNodeText(const S: AnsiString): TLynNode;
function LynNodeVal(const V: TLynVal): TLynNode; overload;
function LynNodeVal(const N: TLynNode): TLynNode; overload;
function LynNodeVal(const S: AnsiString): TLynNode; overload;
function LynNodeVal(N: Int64): TLynNode; overload;
function LynNodeVal(F: Double): TLynNode; overload;
function LynNodeVal(B: Boolean): TLynNode; overload;

function LynVal(const V: TLynVal): TLynVal; overload;
function LynVal(const S: AnsiString): TLynVal; overload;
function LynVal(N: Int64): TLynVal; overload;
function LynVal(N: Integer): TLynVal; overload;
function LynVal(F: Double): TLynVal; overload;
function LynVal(B: Boolean): TLynVal; overload;
function LynVal(const N: TLynNode): TLynVal; overload;
function LynVal(const A: TStringArray): TLynVal; overload;

{ V as an Integer argument: what doesn't fit is refused, never cut to another number }
function LynToInteger(const V: TLynVal; const Name: AnsiString): Integer;
{ An argument that the browser sent, as the type it is declared with: 422 when it isn't one. null is the empty value;
  a number may come as a text, as an input gives it }
function LynArgInt64(const V: TLynVal; const Name: AnsiString): Int64;
{ An argument that may be left out }
function LynArgOr(const Args: TLynVal; Idx: SizeInt; const Def: TLynVal): TLynVal;
{ A prop that may be left out }
function LynPropOr(const Props: TLynVal; const Name: AnsiString; const Def: TLynVal): TLynVal;
function LynArgInteger(const V: TLynVal; const Name: AnsiString): Integer;
function LynArgFloat(const V: TLynVal; const Name: AnsiString): Double;
function LynArgStr(const V: TLynVal; const Name: AnsiString): AnsiString;
function LynArgBool(const V: TLynVal; const Name: AnsiString): Boolean;

const
  { How deep a value may be nested where it is written, copied or shown }
  LYN_VALUE_MAX_DEPTH = 500;
{ For whatever walks through a value: one that contains itself (L.Push(L)) has no end. An error instead of a server that dies }
procedure LynCheckDepth(Depth: Integer);

function LynTruthy(const V: TLynVal): Boolean; overload;
function LynTruthy(B: Boolean): Boolean; overload;
function LynTruthy(N: Int64): Boolean; overload;
function LynTruthy(const S: AnsiString): Boolean; overload;

{ Shared SSR + Client-JS builtins matching runtime/pascal.js }
function null: TLynVal;
function count(const V: TLynVal): Int64;
function truthy(const V: TLynVal): Boolean; overload;
function truthy(B: Boolean): Boolean; overload;
function str(const V: TLynVal): AnsiString;
function num(const V: TLynVal; Def: Double = 0): Double;
function coalesce(const A, B: TLynVal): TLynVal;
function containsStr(const S, Sub: TLynVal): Boolean;
function containsText(const S, Sub: TLynVal): Boolean;
function startsWith(const S, Pfx: TLynVal): Boolean;
function endsWith(const S, Sfx: TLynVal): Boolean;
function includes(const Container, Item: TLynVal): Boolean;
function join(const Arr: TLynVal; const Sep: AnsiString = ','): AnsiString;
function classes(const Parts: array of TLynVal): AnsiString;
function range(A, B: Int64): TLynVal;
function get(const Obj: TLynVal; const Key: AnsiString; const Def: TLynVal): TLynVal; overload;
function get(const Obj: TLynVal; const Key: AnsiString): TLynVal; overload;
function hasKey(const Obj: TLynVal; const Key: AnsiString): Boolean;
function keys(const Obj: TLynVal): TLynVal;
function values(const Obj: TLynVal): TLynVal;
function merge(const A, B: TLynVal): TLynVal;
function push(const Arr, Item: TLynVal): TLynVal;
function slice(const Arr: TLynVal; StartIdx: SizeInt; EndIdx: SizeInt = -1): TLynVal;
function concat(const A, B: TLynVal): TLynVal;
function reverse(const Arr: TLynVal): TLynVal;
function formatMoney(const V: TLynVal): AnsiString;
function lower(const V: TLynVal): AnsiString;
function upper(const V: TLynVal): AnsiString;
function trimStr(const V: TLynVal): AnsiString;
function sum(const V: TLynVal): Double;

procedure LynThrow(Status: Integer; const Msg: AnsiString);
function LynCoalesce(const A, B: TLynVal): TLynVal;
function LynMerge(const A, B: TLynVal): TLynVal;
function LynFormatFloat(const Fmt: AnsiString; V: Double): AnsiString;
function LynReadFileText(const FilePath: AnsiString): AnsiString;
procedure LynWriteFileText(const FilePath, Content: AnsiString);
function LynEnsureDir(const DirPath: AnsiString): Boolean;

implementation

uses
  StrUtils;

var
  // Other keys collide in every process: nobody can prepare a request whose keys all do
  GHashSeed: SizeUInt;

procedure LynCheckDepth(Depth: Integer);
begin
  if Depth > LYN_VALUE_MAX_DEPTH then
    raise Exception.CreateFmt('This value contains itself, or is nested more than %d deep', [LYN_VALUE_MAX_DEPTH]);
end;

function CloneAt(const V: TLynVal; Depth: Integer): TLynVal;
begin
  LynCheckDepth(Depth);
  Result := V;
  if V.Ref <> nil then Result.Ref := V.Ref.CloneContainer(Depth);
end;

type
  TLynContainer = class(TInterfacedObject, ILynContainer)
  private
    FIsObj: Boolean;
    FArr: TLynValArray;
    FArrLen: SizeInt; // FArr grows in steps, so that filling a list isn't quadratic
    FPairs: TLynPairArray;
    FPairLen: SizeInt;
    FIndex: array of SizeInt; // from 16 keys on: a hash table of positions in FPairs (+1), open addressing
    function FindPair(const K: AnsiString): SizeInt;
    procedure IndexPair(Idx: SizeInt);
    procedure RebuildIndex;
  public
    constructor Create(AIsObj: Boolean);
    function Count: SizeInt;
    function GetItem(Idx: SizeInt): TLynVal;
    procedure SetItem(Idx: SizeInt; const V: TLynVal);
    procedure PushItem(const V: TLynVal);
    function HasKey(const K: AnsiString): Boolean;
    function GetByKey(const K: AnsiString; out Found: Boolean): TLynVal;
    procedure SetByKey(const K: AnsiString; const V: TLynVal);
    procedure DeleteKey(const K: AnsiString);
    function GetPair(Idx: SizeInt): TLynPair;
    function CloneContainer(Depth: Integer = 0): ILynContainer;
  end;

constructor TLynContainer.Create(AIsObj: Boolean);
begin
  inherited Create;
  FIsObj := AIsObj;
end;

{$push}{$Q-}{$R-}
function HashKey(const K: AnsiString): SizeUInt; inline;
var
  I: SizeInt;
begin
  Result := GHashSeed;
  for I := 1 to Length(K) do
    Result := (Result xor Ord(K[I])) * 16777619;
  Result := Result xor (Result shr 15);
end;
{$pop}

procedure TLynContainer.IndexPair(Idx: SizeInt);
var
  Slot, Mask: SizeUInt;
begin
  Mask := Length(FIndex) - 1;
  Slot := HashKey(FPairs[Idx].Key) and Mask;
  while FIndex[Slot] <> 0 do Slot := (Slot + 1) and Mask;
  FIndex[Slot] := Idx + 1;
end;

procedure TLynContainer.RebuildIndex;
var
  I, Size: SizeInt;
begin
  FIndex := nil;
  if FPairLen < 16 then Exit;
  Size := 64;
  while Size < FPairLen * 3 do Size := Size * 2;
  SetLength(FIndex, Size);
  for I := 0 to FPairLen - 1 do IndexPair(I);
end;

function TLynContainer.FindPair(const K: AnsiString): SizeInt;
var
  Slot, Mask: SizeUInt;
begin
  if FIndex <> nil then
  begin
    Mask := Length(FIndex) - 1;
    Slot := HashKey(K) and Mask;
    while FIndex[Slot] <> 0 do
    begin
      if FPairs[FIndex[Slot] - 1].Key = K then Exit(FIndex[Slot] - 1);
      Slot := (Slot + 1) and Mask;
    end;
    Exit(-1);
  end;
  for Result := 0 to FPairLen - 1 do
    if FPairs[Result].Key = K then Exit;
  Result := -1;
end;

function TLynContainer.Count: SizeInt;
begin
  if FIsObj then Result := FPairLen
  else Result := FArrLen;
end;

function TLynContainer.GetItem(Idx: SizeInt): TLynVal;
begin
  if (Idx < 0) or (Idx >= Count) then Exit(LynNull);
  if FIsObj then Result := FPairs[Idx].Val
  else Result := FArr[Idx];
end;

procedure TLynContainer.SetItem(Idx: SizeInt; const V: TLynVal);
begin
  if Idx < 0 then Exit;
  // A number from a visitor must not reserve gigabytes: a list grows by what is put in it
  if Idx > FArrLen + 100000 then
    raise ERangeError.CreateFmt('Position %d is far behind the end of a list of %d', [Idx, FArrLen]);
  while FArrLen < Idx do PushItem(LynNull);
  if Idx = FArrLen then PushItem(V)
  else FArr[Idx] := V;
end;

procedure TLynContainer.PushItem(const V: TLynVal);
begin
  if FArrLen = Length(FArr) then SetLength(FArr, FArrLen + 4 + FArrLen div 2);
  FArr[FArrLen] := V;
  Inc(FArrLen);
end;

function TLynContainer.HasKey(const K: AnsiString): Boolean;
begin
  Result := FIsObj and (FindPair(K) >= 0);
end;

function TLynContainer.GetByKey(const K: AnsiString; out Found: Boolean): TLynVal;
var
  I: SizeInt;
  Idx: SizeInt;
begin
  Found := False;
  Result := LynNull;
  if FIsObj then
  begin
    I := FindPair(K);
    if I < 0 then Exit;
    Found := True;
    Exit(FPairs[I].Val);
  end;
  if (K = '') or (Length(K) > 15) then Exit;
  Idx := 0;
  for I := 1 to Length(K) do
  begin
    if not (K[I] in ['0'..'9']) then Exit;
    Idx := Idx * 10 + Ord(K[I]) - 48;
  end;
  if Idx < FArrLen then
  begin
    Found := True;
    Result := FArr[Idx];
  end;
end;

procedure TLynContainer.SetByKey(const K: AnsiString; const V: TLynVal);
var
  I: SizeInt;
begin
  if not FIsObj then Exit;
  I := FindPair(K);
  if I >= 0 then
  begin
    FPairs[I].Val := V;
    Exit;
  end;
  if FPairLen = Length(FPairs) then SetLength(FPairs, FPairLen + 4 + FPairLen div 2);
  FPairs[FPairLen].Key := K;
  FPairs[FPairLen].Val := V;
  Inc(FPairLen);
  if (FIndex = nil) or (FPairLen * 2 > Length(FIndex)) then RebuildIndex
  else IndexPair(FPairLen - 1);
end;

procedure TLynContainer.DeleteKey(const K: AnsiString);
var
  I, J: SizeInt;
begin
  if not FIsObj then Exit;
  I := FindPair(K);
  if I < 0 then Exit;
  for J := I to FPairLen - 2 do FPairs[J] := FPairs[J + 1];
  Dec(FPairLen);
  FPairs[FPairLen] := Default(TLynPair);
  RebuildIndex;
end;

function TLynContainer.GetPair(Idx: SizeInt): TLynPair;
begin
  if FIsObj and (Idx >= 0) and (Idx < FPairLen) then
    Result := FPairs[Idx]
  else
    Result := Default(TLynPair);
end;

function TLynContainer.CloneContainer(Depth: Integer): ILynContainer;
var
  C: TLynContainer;
  I: SizeInt;
begin
  C := TLynContainer.Create(FIsObj);
  Result := C;
  if FIsObj then
  begin
    SetLength(C.FPairs, FPairLen);
    for I := 0 to FPairLen - 1 do
    begin
      C.FPairs[I].Key := FPairs[I].Key;
      C.FPairs[I].Val := CloneAt(FPairs[I].Val, Depth + 1);
    end;
    C.FPairLen := FPairLen;
    C.RebuildIndex;
  end
  else
  begin
    SetLength(C.FArr, FArrLen);
    for I := 0 to FArrLen - 1 do C.FArr[I] := CloneAt(FArr[I], Depth + 1);
    C.FArrLen := FArrLen;
  end;
end;

{ Constructors }

function LynNull: TLynVal;
begin
  Result := Default(TLynVal);
  Result.Kind := lvNull;
end;

function LynBool(B: Boolean): TLynVal;
begin
  Result := Default(TLynVal);
  Result.Kind := lvBool;
  Result.BVal := B;
end;

function LynInt(N: Int64): TLynVal;
begin
  Result := Default(TLynVal);
  Result.Kind := lvInt;
  Result.IVal := N;
end;

function LynFloat(F: Double): TLynVal;
begin
  Result := Default(TLynVal);
  Result.Kind := lvFloat;
  Result.FVal := F;
end;

function LynStr(const S: AnsiString): TLynVal;
begin
  Result := Default(TLynVal);
  Result.Kind := lvStr;
  Result.SVal := S;
end;

function LynRaw(const Html: AnsiString): TLynVal;
begin
  Result := Default(TLynVal);
  Result.Kind := lvRawHtml;
  Result.SVal := Html;
end;

function LynArr: TLynVal;
begin
  Result := Default(TLynVal);
  Result.Kind := lvArr;
  Result.Ref := TLynContainer.Create(False);
end;

function LynArr(const Vals: array of TLynVal): TLynVal;
var
  I: SizeInt;
begin
  Result := Default(TLynVal);
  Result.Kind := lvArr;
  Result.Ref := TLynContainer.Create(False);
  for I := 0 to High(Vals) do
    Result.Push(Vals[I]);
end;

function LynObj: TLynVal;
begin
  Result := Default(TLynVal);
  Result.Kind := lvObj;
  Result.Ref := TLynContainer.Create(True);
end;

function LynObj(const Pairs: array of TLynVal): TLynVal;
var
  I: SizeInt;
begin
  Result := Default(TLynVal);
  Result.Kind := lvObj;
  Result.Ref := TLynContainer.Create(True);
  I := 0;
  while I + 1 <= High(Pairs) do
  begin
    Result.SetKey(Pairs[I].AsStr, Pairs[I + 1]);
    Inc(I, 2);
  end;
end;

{ TLynVal methods }

function TLynVal.GetKey(const K: AnsiString): TLynVal;
var
  Found: Boolean;
begin
  if Ref <> nil then
    Result := Ref.GetByKey(K, Found)
  else
    Result := LynNull;
end;

{ Null becomes a list or a map with the first thing put in it. Anything else keeps what it is: what it holds is never
  dropped for a value of another kind. pas.put() in runtime/pascal.js has the same rules }
procedure BecomesContainer(var V: TLynVal; Obj: Boolean);
const
  KINDS: array[Boolean] of TLynValKind = (lvArr, lvObj);
begin
  if (V.Kind = KINDS[Obj]) and (V.Ref <> nil) then Exit;
  if (V.Kind <> KINDS[Obj]) and (V.Kind <> lvNull) then
    if Obj then raise Exception.Create('Only a list or a map can get a value under a key')
    else raise Exception.Create('Only a list can get a value at its end or at a position');
  V.Kind := KINDS[Obj];
  V.Ref := TLynContainer.Create(Obj);
end;

procedure TLynVal.SetKey(const K: AnsiString; const V: TLynVal);
var
  I: Integer;
begin
  if Kind = lvArr then
  begin
    if (Length(K) > 9) or not TryStrToInt(K, I) or (IntToStr(I) <> K) or (I < 0) then
      raise Exception.Create('A list has no place "' + Copy(K, 1, 50) + '"');
    BecomesContainer(Self, False);
    Ref.SetItem(I, V);
    Exit;
  end;
  BecomesContainer(Self, True);
  Ref.SetByKey(K, V);
end;

function TLynVal.GetIdx(Idx: SizeInt): TLynVal;
begin
  if Ref <> nil then
    Result := Ref.GetItem(Idx)
  else
    Result := LynNull;
end;

procedure TLynVal.SetIdx(Idx: SizeInt; const V: TLynVal);
begin
  BecomesContainer(Self, False);
  Ref.SetItem(Idx, V);
end;

function TLynVal.IsNull: Boolean;
begin
  Result := Kind = lvNull;
end;

function TLynVal.Truthy: Boolean;
begin
  case Kind of
    lvNull: Result := False;
    lvBool: Result := BVal;
    lvInt: Result := IVal <> 0;
    lvFloat: Result := (not IsNan(FVal)) and (FVal <> 0.0);
    lvStr, lvRawHtml: Result := (SVal <> '') and (SVal <> '0');
    lvArr, lvObj: Result := (Ref <> nil) and (Ref.Count > 0);
  else
    Result := False;
  end;
end;

function TLynVal.Len: SizeInt;
begin
  case Kind of
    lvStr, lvRawHtml: Result := Length(SVal);
    lvArr, lvObj: if Ref <> nil then Result := Ref.Count else Result := 0;
  else
    Result := 0;
  end;
end;

function TLynVal.AsStr(const Def: AnsiString): AnsiString;
begin
  case Kind of
    lvNull: Result := Def;
    lvBool: if BVal then Result := 'true' else Result := 'false';
    lvInt: Result := IntToStr(IVal);
    lvFloat:
      if IsNan(FVal) or IsInfinite(FVal) then Result := Def
      else Result := LynFloatToStr(FVal);
    lvStr, lvRawHtml: Result := SVal;
    lvArr, lvObj: Result := ToJson;
  else
    Result := Def;
  end;
end;

{ A number too large for Int64 is Def, not a crash }
function FloatToIntDef(F: Double; Def: Int64): Int64;
begin
  if IsNan(F) or (F >= 9223372036854775807.0) or (F <= -9223372036854775808.0) then Result := Def
  else Result := Trunc(F);
end;

function TLynVal.AsInt(Def: Int64): Int64;
var
  F: Double;
  IsInt: Boolean;
begin
  case Kind of
    lvNull: Result := Def;
    lvBool: if BVal then Result := 1 else Result := 0;
    lvInt: Result := IVal;
    lvFloat: Result := FloatToIntDef(FVal, Def);
    lvStr, lvRawHtml:
      if not LynTryStrToNum(SVal, F, Result, IsInt) then Result := Def
      else if not IsInt then Result := FloatToIntDef(F, Def);
  else
    Result := Def;
  end;
end;

function TLynVal.AsFloat(Def: Double): Double;
var
  N: Int64;
  IsInt: Boolean;
begin
  case Kind of
    lvNull: Result := Def;
    lvBool: if BVal then Result := 1.0 else Result := 0.0;
    lvInt: Result := IVal;
    lvFloat: if IsNan(FVal) or IsInfinite(FVal) then Result := Def else Result := FVal;
    lvStr, lvRawHtml: if not LynTryStrToNum(SVal, Result, N, IsInt) then Result := Def;
  else
    Result := Def;
  end;
end;

function TLynVal.AsBool(Def: Boolean): Boolean;
begin
  if Kind = lvNull then Result := Def
  else Result := Truthy;
end;

function TLynVal.Has(const K: AnsiString): Boolean;
begin
  Result := (Kind = lvObj) and (Ref <> nil) and Ref.HasKey(K);
end;

function TLynVal.Get(const K: AnsiString; const Def: TLynVal): TLynVal;
var
  Found: Boolean;
begin
  if Ref <> nil then
  begin
    Result := Ref.GetByKey(K, Found);
    if Found then Exit;
  end;
  Result := Def;
end;

function TLynVal.GetStr(const K: AnsiString; const Def: AnsiString): AnsiString;
var
  Found: Boolean;
  V: TLynVal;
begin
  if Ref <> nil then
  begin
    V := Ref.GetByKey(K, Found);
    if Found and (not V.IsNull) then Exit(V.AsStr(Def));
  end;
  Result := Def;
end;

function TLynVal.GetInt(const K: AnsiString; Def: Int64): Int64;
var
  Found: Boolean;
  V: TLynVal;
begin
  if Ref <> nil then
  begin
    V := Ref.GetByKey(K, Found);
    if Found and (not V.IsNull) then Exit(V.AsInt(Def));
  end;
  Result := Def;
end;

function TLynVal.GetFloat(const K: AnsiString; Def: Double): Double;
var
  Found: Boolean;
  V: TLynVal;
begin
  if Ref <> nil then
  begin
    V := Ref.GetByKey(K, Found);
    if Found and (not V.IsNull) then Exit(V.AsFloat(Def));
  end;
  Result := Def;
end;

function TLynVal.GetBool(const K: AnsiString; Def: Boolean): Boolean;
var
  Found: Boolean;
  V: TLynVal;
begin
  if Ref <> nil then
  begin
    V := Ref.GetByKey(K, Found);
    if Found and (not V.IsNull) then Exit(V.AsBool(Def));
  end;
  Result := Def;
end;

procedure TLynVal.Push(const V: TLynVal);
begin
  BecomesContainer(Self, False);
  Ref.PushItem(V);
end;

procedure TLynVal.Del(const K: AnsiString);
begin
  if (Kind = lvObj) and (Ref <> nil) then
    Ref.DeleteKey(K);
end;

function TLynVal.Keys: TStringArray;
var
  I: SizeInt;
begin
  Result := nil;
  if (Kind <> lvObj) or (Ref = nil) then Exit;
  SetLength(Result, Ref.Count);
  for I := 0 to Ref.Count - 1 do
    Result[I] := Ref.GetPair(I).Key;
end;

function LynPairAt(const V: TLynVal; Idx: SizeInt): TLynPair;
begin
  if (V.Kind = lvObj) and (V.Ref <> nil) then
    Result := V.Ref.GetPair(Idx)
  else
  begin
    Result.Key := '';
    Result.Val := LynNull;
  end;
end;

function TLynVal.Clone: TLynVal;
begin
  Result := Self;
  if Ref <> nil then
    Result.Ref := Ref.CloneContainer;
end;

function TLynVal.ToJson: AnsiString;
begin
  Result := LynJsonEncode(Self);
end;

function TLynVal.ToSafeJson: AnsiString;
begin
  Result := LynSafeJson(Self);
end;

{ Operators }

operator := (const S: AnsiString): TLynVal;
begin
  Result := LynStr(S);
end;

operator := (N: Int64): TLynVal;
begin
  Result := LynInt(N);
end;

operator := (N: Integer): TLynVal;
begin
  Result := LynInt(N);
end;

operator := (F: Double): TLynVal;
begin
  Result := LynFloat(F);
end;

operator := (B: Boolean): TLynVal;
begin
  Result := LynBool(B);
end;

{ Whether arithmetic on A counts with fractions: a float, or text with a number that isn't whole }
function IsFractional(const A: TLynVal): Boolean;
var
  F: Double;
  N: Int64;
  IsInt: Boolean;
begin
  if A.Kind = lvFloat then Exit(True);
  Result := (A.Kind in [lvStr, lvRawHtml]) and LynTryStrToNum(A.SVal, F, N, IsInt) and not IsInt;
end;

{ Whole numbers stay whole; what Int64 can't hold goes on as a float instead of turning negative }
function IntOp(Op: Char; A, B: Int64): TLynVal;
var
  R: Int64;
  Fits: Boolean;
begin
  {$push}{$Q-}{$R-}
  case Op of
    '+': begin R := A + B; Fits := ((A xor R) and (B xor R)) >= 0; end;
    '-': begin R := A - B; Fits := ((A xor B) and (A xor R)) >= 0; end;
  else
    R := A * B;
    Fits := (A = 0) or ((R div A = B) and not ((A = -1) and (B = Low(Int64))));
  end;
  {$pop}
  if Fits then Exit(LynInt(R));
  case Op of
    '+': Result := LynFloat(Double(A) + Double(B));
    '-': Result := LynFloat(Double(A) - Double(B));
  else
    Result := LynFloat(Double(A) * Double(B));
  end;
end;

operator + (const A, B: TLynVal): TLynVal;
begin
  if (A.Kind in [lvStr, lvRawHtml, lvArr, lvObj]) or (B.Kind in [lvStr, lvRawHtml, lvArr, lvObj]) then
    Result := LynStr(A.AsStr + B.AsStr)
  else if (A.Kind = lvFloat) or (B.Kind = lvFloat) then
    Result := LynFloat(A.AsFloat + B.AsFloat)
  else
    Result := IntOp('+', A.AsInt, B.AsInt);
end;

operator + (const A: TLynVal; const B: AnsiString): TLynVal; begin Result := LynStr(A.AsStr + B); end;
operator + (const A: AnsiString; const B: TLynVal): TLynVal; begin Result := LynStr(A + B.AsStr); end;
operator + (const A: TLynVal; B: Int64): TLynVal; begin Result := A + LynInt(B); end;
operator + (A: Int64; const B: TLynVal): TLynVal; begin Result := LynInt(A) + B; end;

operator - (const A, B: TLynVal): TLynVal;
begin
  if IsFractional(A) or IsFractional(B) then
    Result := LynFloat(A.AsFloat - B.AsFloat)
  else
    Result := IntOp('-', A.AsInt, B.AsInt);
end;

operator - (const A: TLynVal; B: Int64): TLynVal; begin Result := A - LynInt(B); end;
operator - (A: Int64; const B: TLynVal): TLynVal; begin Result := LynInt(A) - B; end;

operator * (const A, B: TLynVal): TLynVal;
begin
  if IsFractional(A) or IsFractional(B) then
    Result := LynFloat(A.AsFloat * B.AsFloat)
  else
    Result := IntOp('*', A.AsInt, B.AsInt);
end;

operator / (const A, B: TLynVal): TLynVal;
var
  D: Double;
begin
  D := B.AsFloat;
  if D = 0.0 then Result := LynFloat(0.0)
  else Result := LynFloat(A.AsFloat / D);
end;

{ As /, and unlike Pascal's own div and mod on whole numbers: a division by zero is 0, also in the browser }
operator div (const A, B: TLynVal): TLynVal;
var
  D: Int64;
begin
  D := B.AsInt;
  if D = 0 then Result := LynInt(0)
  else if D = -1 then Result := IntOp('-', 0, A.AsInt)
  else Result := LynInt(A.AsInt div D);
end;

operator mod (const A, B: TLynVal): TLynVal;
var
  D: Int64;
begin
  D := B.AsInt;
  if (D = 0) or (D = -1) then Result := LynInt(0)
  else Result := LynInt(A.AsInt mod D);
end;

operator - (const A: TLynVal): TLynVal; begin Result := LynInt(0) - A; end;

operator = (const A, B: TLynVal): Boolean;
begin
  if (A.Kind = lvNull) and (B.Kind = lvNull) then Exit(True);
  if (A.Kind = lvNull) or (B.Kind = lvNull) then Exit(False);
  if (A.Kind = lvBool) or (B.Kind = lvBool) then Exit(A.Truthy = B.Truthy);
  if (A.Kind in [lvInt, lvFloat]) and (B.Kind in [lvInt, lvFloat]) then
    Exit(A.AsFloat = B.AsFloat);
  Result := A.AsStr = B.AsStr;
end;

operator = (const A: TLynVal; const B: AnsiString): Boolean; begin Result := A = LynStr(B); end;
operator = (const A: AnsiString; const B: TLynVal): Boolean; begin Result := LynStr(A) = B; end;
operator = (const A: TLynVal; B: Int64): Boolean; begin Result := A = LynInt(B); end;
operator = (A: Int64; const B: TLynVal): Boolean; begin Result := LynInt(A) = B; end;
operator = (const A: TLynVal; B: Boolean): Boolean; begin Result := (A.Kind <> lvNull) and (A.Truthy = B); end;

operator <> (const A, B: TLynVal): Boolean;
begin
  Result := not (A = B);
end;

operator <> (const A: TLynVal; const B: AnsiString): Boolean; begin Result := not (A = B); end;
operator <> (const A: AnsiString; const B: TLynVal): Boolean; begin Result := not (A = B); end;
operator <> (const A: TLynVal; B: Int64): Boolean; begin Result := not (A = B); end;
operator <> (A: Int64; const B: TLynVal): Boolean; begin Result := not (A = B); end;
operator <> (const A: TLynVal; B: Boolean): Boolean; begin Result := not (A = B); end;

operator < (const A, B: TLynVal): Boolean;
begin
  if (A.Kind = lvStr) and (B.Kind = lvStr) then Result := A.SVal < B.SVal
  else Result := A.AsFloat < B.AsFloat;
end;

operator < (const A: TLynVal; B: Int64): Boolean; begin Result := A.AsFloat < B; end;

operator <= (const A, B: TLynVal): Boolean;
begin
  if (A.Kind = lvStr) and (B.Kind = lvStr) then Result := A.SVal <= B.SVal
  else Result := A.AsFloat <= B.AsFloat;
end;

operator <= (const A: TLynVal; B: Int64): Boolean; begin Result := A.AsFloat <= B; end;

operator > (const A, B: TLynVal): Boolean;
begin
  if (A.Kind = lvStr) and (B.Kind = lvStr) then Result := A.SVal > B.SVal
  else Result := A.AsFloat > B.AsFloat;
end;

operator > (const A: TLynVal; B: Int64): Boolean; begin Result := A.AsFloat > B; end;

operator >= (const A, B: TLynVal): Boolean;
begin
  if (A.Kind = lvStr) and (B.Kind = lvStr) then Result := A.SVal >= B.SVal
  else Result := A.AsFloat >= B.AsFloat;
end;

operator >= (const A: TLynVal; B: Int64): Boolean; begin Result := A.AsFloat >= B; end;

operator not (const A: TLynVal): Boolean; begin Result := not A.Truthy; end;
operator and (const A, B: TLynVal): Boolean; begin Result := A.Truthy and B.Truthy; end;
operator and (A: Boolean; const B: TLynVal): Boolean; begin Result := A and B.Truthy; end;
operator and (const A: TLynVal; B: Boolean): Boolean; begin Result := A.Truthy and B; end;
operator or (const A, B: TLynVal): Boolean; begin Result := A.Truthy or B.Truthy; end;
operator or (A: Boolean; const B: TLynVal): Boolean; begin Result := A or B.Truthy; end;
operator or (const A: TLynVal; B: Boolean): Boolean; begin Result := A.Truthy or B; end;

{ TLynNode }

function LynEscapeHtml(const S: AnsiString): AnsiString;
var
  I: SizeInt;
  SB: TStringBuilder;
  C: Char;
  T: AnsiString;
begin
  if S = '' then Exit('');
  T := LynValidUtf8(S);
  SB := TStringBuilder.Create(Length(T) + 16);
  try
    for I := 1 to Length(T) do
    begin
      C := T[I];
      case C of
        '&': SB.Append('&amp;');
        '<': SB.Append('&lt;');
        '>': SB.Append('&gt;');
        '"': SB.Append('&quot;');
        '''': SB.Append('&#039;');
      else
        SB.Append(C);
      end;
    end;
    Result := SB.ToString;
  finally
    SB.Free;
  end;
end;

function LynNodeRaw(const Html: AnsiString): TLynNode;
begin
  Result.Html := Html;
end;

function LynNodeText(const S: AnsiString): TLynNode;
begin
  Result.Html := LynEscapeHtml(S);
end;

function NodeAt(const V: TLynVal; Depth: Integer): TLynNode;
var
  I: SizeInt;
  SB: TStringBuilder;
begin
  LynCheckDepth(Depth);
  case V.Kind of
    lvNull: Result.Html := '';
    lvBool: Result.Html := ''; // React/Lyn boolean children render empty unless stringified
    lvRawHtml: Result.Html := V.SVal;
    lvArr:
      begin
        SB := TStringBuilder.Create;
        try
          for I := 0 to V.Len - 1 do
            SB.Append(NodeAt(V.At[I], Depth + 1).Html);
          Result.Html := SB.ToString;
        finally
          SB.Free;
        end;
      end;
  else
    Result.Html := LynEscapeHtml(V.AsStr);
  end;
end;

function LynNodeVal(const V: TLynVal): TLynNode; begin Result := NodeAt(V, 0); end;

operator := (const S: AnsiString): TLynNode;
begin
  Result.Html := LynEscapeHtml(S);
end;

operator := (const V: TLynVal): TLynNode;
begin
  Result := LynNodeVal(V);
end;

operator := (N: Int64): TLynNode;
begin
  Result.Html := IntToStr(N);
end;

operator := (N: Integer): TLynNode;
begin
  Result.Html := IntToStr(N);
end;

operator := (B: Boolean): TLynNode;
begin
  Result.Html := ''; // as null: a condition in markup shows nothing of itself (str(b) shows it)
  if B then ;
end;

operator + (const A, B: TLynNode): TLynNode;
begin
  Result.Html := A.Html + B.Html;
end;

{ Exceptions }

constructor ELynRpcError.Create(AStatus: Integer; const AMsg: AnsiString);
begin
  inherited Create(AMsg);
  StatusCode := AStatus;
  Details := LynNull;
end;

constructor ELynRpcError.CreateWithDetails(AStatus: Integer; const AMsg: AnsiString; const ADetails: TLynVal);
begin
  inherited Create(AMsg);
  StatusCode := AStatus;
  Details := ADetails;
end;

constructor ELynCompileError.Create(const ACode, AFile: AnsiString; ALine, ACol: Integer; const AMsg: AnsiString);
begin
  inherited Create(AMsg);
  Code := ACode;
  FileName := AFile;
  Line := ALine;
  Col := ACol;
end;

constructor ELynRedirect.Create(const ALoc: AnsiString; AStatus: Integer);
begin
  inherited Create('Redirect to ' + ALoc);
  Location := ALoc;
  StatusCode := AStatus;
end;

procedure LynThrow(Status: Integer; const Msg: AnsiString);
begin
  raise ELynRpcError.Create(Status, Msg);
end;

{ JSON Serialization & Parsing }

function LynJsonEscapeStr(const S: AnsiString; SafeHtml: Boolean): AnsiString;
var
  T: AnsiString;
  I: SizeInt;
  B: Byte;
  SB: TStringBuilder;
begin
  T := LynValidUtf8(S);
  SB := TStringBuilder.Create(Length(T) + 16);
  try
    SB.Append('"');
    I := 1;
    while I <= Length(T) do
    begin
      B := Ord(T[I]);
      case B of
        Ord('"'): SB.Append('\"');
        Ord('\'): SB.Append('\\');
        8: SB.Append('\b');
        9: SB.Append('\t');
        10: SB.Append('\n');
        12: SB.Append('\f');
        13: SB.Append('\r');
        Ord('<'): if SafeHtml then SB.Append('\u003c') else SB.Append('<');
        Ord('>'): if SafeHtml then SB.Append('\u003e') else SB.Append('>');
        Ord('&'): if SafeHtml then SB.Append('\u0026') else SB.Append('&');
      else
        if B < 32 then
          SB.Append('\u' + LowerCase(IntToHex(B, 4)))
        else if SafeHtml and (B = $E2) and (I + 2 <= Length(T)) and (Ord(T[I + 1]) = $80) and
                ((Ord(T[I + 2]) = $A8) or (Ord(T[I + 2]) = $A9)) then
        begin
          if Ord(T[I + 2]) = $A8 then SB.Append('\u2028') else SB.Append('\u2029');
          Inc(I, 2);
        end
        else
          SB.Append(Chr(B));
      end;
      Inc(I);
    end;
    SB.Append('"');
    Result := SB.ToString;
  finally
    SB.Free;
  end;
end;

procedure AppendJsonVal(SB: TStringBuilder; const V: TLynVal; SafeHtml: Boolean; Depth: Integer = 0);
var
  I: SizeInt;
  P: TLynPair;
begin
  LynCheckDepth(Depth);
  case V.Kind of
    lvNull: SB.Append('null');
    lvBool: if V.BVal then SB.Append('true') else SB.Append('false');
    lvInt: SB.Append(IntToStr(V.IVal));
    lvFloat:
      begin
        if IsNan(V.FVal) or IsInfinite(V.FVal) then
          SB.Append('null')
        else
          SB.Append(LynFloatToStr(V.FVal));
      end;
    lvStr, lvRawHtml: SB.Append(LynJsonEscapeStr(V.SVal, SafeHtml));
    lvArr:
      begin
        SB.Append('[');
        if V.Ref <> nil then
          for I := 0 to V.Ref.Count - 1 do
          begin
            if I > 0 then SB.Append(',');
            AppendJsonVal(SB, V.Ref.GetItem(I), SafeHtml, Depth + 1);
          end;
        SB.Append(']');
      end;
    lvObj:
      begin
        SB.Append('{');
        if V.Ref <> nil then
          for I := 0 to V.Ref.Count - 1 do
          begin
            if I > 0 then SB.Append(',');
            P := V.Ref.GetPair(I);
            SB.Append(LynJsonEscapeStr(P.Key, SafeHtml));
            SB.Append(':');
            AppendJsonVal(SB, P.Val, SafeHtml, Depth + 1);
          end;
        SB.Append('}');
      end;
  end;
end;

function LynJsonEncode(const V: TLynVal): AnsiString;
var
  SB: TStringBuilder;
begin
  SB := TStringBuilder.Create(64);
  try
    AppendJsonVal(SB, V, False);
    Result := SB.ToString;
  finally
    SB.Free;
  end;
end;

function LynSafeJson(const V: TLynVal): AnsiString;
var
  SB: TStringBuilder;
begin
  SB := TStringBuilder.Create(64);
  try
    AppendJsonVal(SB, V, True);
    Result := SB.ToString;
  finally
    SB.Free;
  end;
end;

{ JSON is read by hand: fpjson has no limit on depth, turns numbers past Int64 into errors and accepts comments }
type
  TJsonReader = object
    S: AnsiString;
    P: SizeInt;
    function Value(out V: TLynVal; Depth: Integer): Boolean;
    function Text(out T: AnsiString): Boolean;
    procedure Blank;
  end;

procedure TJsonReader.Blank;
begin
  while (P <= Length(S)) and (S[P] in [' ', #9, #10, #13]) do Inc(P);
end;

function LynUtf8Char(C: LongWord): AnsiString;
begin
  if C < $80 then Result := Chr(C)
  else if C < $800 then Result := Chr($C0 or (C shr 6)) + Chr($80 or (C and $3F))
  else if C < $10000 then Result := Chr($E0 or (C shr 12)) + Chr($80 or ((C shr 6) and $3F)) + Chr($80 or (C and $3F))
  else Result := Chr($F0 or (C shr 18)) + Chr($80 or ((C shr 12) and $3F)) + Chr($80 or ((C shr 6) and $3F)) + Chr($80 or (C and $3F));
end;

function TJsonReader.Text(out T: AnsiString): Boolean;

  function Hex4(out C: LongWord): Boolean;
  var
    I: Integer;
  begin
    C := 0;
    if P + 3 > Length(S) then Exit(False);
    for I := 0 to 3 do
      case S[P + I] of
        '0'..'9': C := C * 16 + Ord(S[P + I]) - 48;
        'a'..'f': C := C * 16 + Ord(S[P + I]) - 87;
        'A'..'F': C := C * 16 + Ord(S[P + I]) - 55;
      else
        Exit(False);
      end;
    Inc(P, 4);
    Result := True;
  end;

var
  From: SizeInt;
  C, Lo: LongWord;
  SB: TStringBuilder;
begin
  Result := False;
  T := '';
  Inc(P);
  From := P;
  while (P <= Length(S)) and not (S[P] in ['"', '\', #0..#31]) do Inc(P);
  if (P <= Length(S)) and (S[P] = '"') then
  begin
    T := Copy(S, From, P - From);
    Inc(P);
    Exit(True);
  end;
  SB := TStringBuilder.Create;
  try
    SB.Append(Copy(S, From, P - From));
    while P <= Length(S) do
    begin
      case S[P] of
        '"': begin Inc(P); T := SB.ToString; Exit(True); end;
        #0..#31: Exit;
        '\':
          begin
            Inc(P);
            if P > Length(S) then Exit;
            case S[P] of
              '"', '\', '/': SB.Append(S[P]);
              'b': SB.Append(#8);
              'f': SB.Append(#12);
              'n': SB.Append(#10);
              'r': SB.Append(#13);
              't': SB.Append(#9);
              'u':
                begin
                  Inc(P);
                  if not Hex4(C) then Exit;
                  if (C >= $D800) and (C <= $DBFF) and (Copy(S, P, 2) = '\u') then
                  begin
                    From := P;
                    Inc(P, 2);
                    if not Hex4(Lo) then Exit;
                    if (Lo >= $DC00) and (Lo <= $DFFF) then C := $10000 + ((C - $D800) shl 10) + (Lo - $DC00)
                    else P := From;
                  end;
                  if (C >= $D800) and (C <= $DFFF) then C := $FFFD; // half of a pair is no character
                  SB.Append(LynUtf8Char(C));
                  Continue;
                end;
            else
              Exit;
            end;
            Inc(P);
          end;
      else
        begin
          From := P;
          while (P <= Length(S)) and not (S[P] in ['"', '\', #0..#31]) do Inc(P);
          SB.Append(Copy(S, From, P - From));
        end;
      end;
    end;
  finally
    SB.Free;
  end;
end;

function TJsonReader.Value(out V: TLynVal; Depth: Integer): Boolean;
var
  T: AnsiString;
  Item: TLynVal;
  From: SizeInt;
  F: Double;
  N: Int64;
  IsInt: Boolean;
begin
  Result := False;
  V := LynNull;
  Blank;
  if P > Length(S) then Exit;
  case S[P] of
    '"':
      begin
        if not Text(T) then Exit;
        V := LynStr(T);
      end;
    '{', '[':
      begin
        if Depth >= LYN_JSON_MAX_DEPTH then Exit;
        if S[P] = '{' then V := LynObj else V := LynArr;
        Inc(P);
        Blank;
        if (P <= Length(S)) and (((V.Kind = lvObj) and (S[P] = '}')) or ((V.Kind = lvArr) and (S[P] = ']'))) then
        begin
          Inc(P);
          Exit(True);
        end;
        while True do
        begin
          if V.Kind = lvObj then
          begin
            Blank;
            if (P > Length(S)) or (S[P] <> '"') or not Text(T) then Exit;
            Blank;
            if (P > Length(S)) or (S[P] <> ':') then Exit;
            Inc(P);
          end;
          if not Value(Item, Depth + 1) then Exit;
          if V.Kind = lvObj then V.SetKey(T, Item) else V.Push(Item);
          Blank;
          if P > Length(S) then Exit;
          Inc(P);
          if S[P - 1] = ',' then Continue;
          if ((V.Kind = lvObj) and (S[P - 1] = '}')) or ((V.Kind = lvArr) and (S[P - 1] = ']')) then Exit(True);
          Exit;
        end;
      end;
    '-', '0'..'9':
      begin
        From := P;
        if S[P] = '-' then Inc(P);
        if (P > Length(S)) or not (S[P] in ['0'..'9']) then Exit;
        if (S[P] = '0') and (P < Length(S)) and (S[P + 1] in ['0'..'9']) then Exit;
        while (P <= Length(S)) and (S[P] in ['0'..'9', '.', 'e', 'E', '+', '-']) do Inc(P);
        if P - From > 400 then Exit;
        T := Copy(S, From, P - From);
        if (T[Length(T)] = '.') or (Pos('.e', LowerCase(T)) > 0) or not LynTryStrToNum(T, F, N, IsInt) then Exit;
        if IsInt then V := LynInt(N) else V := LynFloat(F);
      end;
  else
    if Copy(S, P, 4) = 'true' then begin V := LynBool(True); Inc(P, 4); end
    else if Copy(S, P, 5) = 'false' then begin V := LynBool(False); Inc(P, 5); end
    else if Copy(S, P, 4) = 'null' then Inc(P, 4)
    else Exit;
  end;
  Result := True;
end;

function LynJsonDecode(const S: AnsiString; out Ok: Boolean): TLynVal;
var
  R: TJsonReader;
begin
  R.S := S;
  R.P := 1;
  Ok := R.Value(Result, 0);
  if Ok then
  begin
    R.Blank;
    Ok := R.P > Length(S);
  end;
  if not Ok then Result := LynNull;
end;

function LynJsonDecode(const S: AnsiString): TLynVal;
var
  Ok: Boolean;
begin
  Result := LynJsonDecode(S, Ok);
end;

{ Numbers and text }

function c_strtod(S: PAnsiChar; Rest: PPAnsiChar): Double; cdecl; external 'c' name 'strtod';

{ The Double nearest to a decimal number, as in JavaScript; infinite when it is too large. (Val goes through Extended where
  there is one: on Linux it rounded twice, and raised for 1e999.) S has been looked at: strtod reads more than numbers }
function Nearest(const S: AnsiString): Double;
var
  Was: TFPUExceptionMask;
begin
  Was := SetExceptionMask([exInvalidOp, exDenormalized, exZeroDivide, exOverflow, exUnderflow, exPrecision]);
  try
    Result := c_strtod(PAnsiChar(S), nil);
    ClearExceptions(False);
  finally
    SetExceptionMask(Was);
  end;
end;

function LynTryStrToNum(const S: AnsiString; out F: Double; out N: Int64; out IsInt: Boolean): Boolean;
var
  T: AnsiString;
  I, Digits: SizeInt;
  Code: Integer;
begin
  Result := False;
  F := 0;
  N := 0;
  IsInt := True;
  T := Trim(S);
  if (T = '') or (Length(T) > 400) then Exit;
  I := 1;
  if T[1] in ['+', '-'] then Inc(I);
  Digits := 0;
  while (I <= Length(T)) and (T[I] in ['0'..'9']) do begin Inc(I); Inc(Digits); end;
  if (I <= Length(T)) and (T[I] = '.') then
  begin
    IsInt := False;
    Inc(I);
    while (I <= Length(T)) and (T[I] in ['0'..'9']) do begin Inc(I); Inc(Digits); end;
  end;
  if Digits = 0 then Exit;
  if (I <= Length(T)) and (T[I] in ['e', 'E']) then
  begin
    IsInt := False;
    Inc(I);
    if (I <= Length(T)) and (T[I] in ['+', '-']) then Inc(I);
    Digits := 0;
    while (I <= Length(T)) and (T[I] in ['0'..'9']) do begin Inc(I); Inc(Digits); end;
    if (Digits = 0) or (Digits > 4) then Exit;
  end;
  if I <= Length(T) then Exit;
  if IsInt then
  begin
    Val(T, N, Code);
    if Code = 0 then
    begin
      F := N;
      Exit(True);
    end;
    N := 0;
    IsInt := False; // larger than Int64
  end;
  F := Nearest(T);
  Result := not IsNan(F) and not IsInfinite(F);
  if not Result then F := 0;
end;

function LynTryStrToFloat(const S: AnsiString; out F: Double): Boolean;
var
  N: Int64;
  IsInt: Boolean;
begin
  Result := LynTryStrToNum(S, F, N, IsInt);
end;

function LynFloatToStr(F: Double): AnsiString;
var
  Raw, Digits: AnsiString;
  First, Prec, Exp10, E: Integer;
  Neg: Boolean;
begin
  if IsNan(F) or IsInfinite(F) then Exit('');
  if F = 0 then Exit('0');
  Neg := F < 0;
  if Neg then F := -F;
  // Raw is " 1.2345E+0003": the fewest digits that still read back as F
  // (the smallest numbers there are have fewer digits than others)
  if F < 2.3e-308 then First := 0 else First := 14;
  for Prec := First to 17 do
  begin
    System.Str(F: Prec + 8, Raw);
    Raw := Trim(Raw);
    if Nearest(Raw) = F then Break;
  end;
  E := Pos('E', Raw);
  Exp10 := StrToInt(Copy(Raw, E + 1, 10));
  Digits := Raw[1] + Copy(Raw, 3, E - 3);
  while (Length(Digits) > 1) and (Digits[Length(Digits)] = '0') do SetLength(Digits, Length(Digits) - 1);
  // Str gives two digits at least, and for the very smallest one is enough
  if (First = 0) and (Length(Digits) = 2) then
  begin
    E := (StrToInt(Digits) + 5) div 10; // 10 for 9.9
    if Nearest(IntToStr(E) + 'e' + IntToStr(Exp10)) = F then
    begin
      Digits := Copy(IntToStr(E), 1, 1);
      Inc(Exp10, Ord(E = 10));
    end;
  end;
  if (Exp10 >= 21) or (Exp10 < -6) then
  begin
    Result := Digits[1];
    if Length(Digits) > 1 then Result := Result + '.' + Copy(Digits, 2, 40);
    if Exp10 > 0 then Result := Result + 'e+' + IntToStr(Exp10) else Result := Result + 'e' + IntToStr(Exp10);
  end
  else if Exp10 < 0 then
    Result := '0.' + StringOfChar('0', -Exp10 - 1) + Digits
  else if Length(Digits) <= Exp10 + 1 then
    Result := Digits + StringOfChar('0', Exp10 + 1 - Length(Digits))
  else
    Result := Copy(Digits, 1, Exp10 + 1) + '.' + Copy(Digits, Exp10 + 2, 40);
  if Neg then Result := '-' + Result;
end;

{ How many bytes the character at S[I] has, or 0 if it isn't valid UTF-8; Bad is then what to skip }
function Utf8Len(const S: AnsiString; I: SizeInt; out Bad: SizeInt): Integer;
var
  B, B2: Byte;
  Need, K: Integer;
begin
  B := Ord(S[I]);
  Bad := 1;
  if B < $80 then Exit(1);
  if (B >= $C2) and (B <= $DF) then Need := 1
  else if (B >= $E0) and (B <= $EF) then Need := 2
  else if (B >= $F0) and (B <= $F4) then Need := 3
  else Exit(0);
  if I + 1 > Length(S) then Exit(0);
  B2 := Ord(S[I + 1]);
  if (B2 and $C0 <> $80) or ((B = $E0) and (B2 < $A0)) or ((B = $ED) and (B2 > $9F)) or
     ((B = $F0) and (B2 < $90)) or ((B = $F4) and (B2 > $8F)) then Exit(0);
  for K := 2 to Need do
    if (I + K > Length(S)) or (Ord(S[I + K]) and $C0 <> $80) then
    begin
      Bad := K;
      Exit(0);
    end;
  Result := Need + 1;
end;

function LynValidUtf8(const S: AnsiString): AnsiString;
var
  I, From, Bad: SizeInt;
  L: Integer;
  SB: TStringBuilder;
begin
  SB := nil;
  From := 1;
  I := 1;
  try
    while I <= Length(S) do
    begin
      if Ord(S[I]) < $80 then begin Inc(I); Continue; end;
      L := Utf8Len(S, I, Bad);
      if L > 0 then begin Inc(I, L); Continue; end;
      if SB = nil then SB := TStringBuilder.Create(Length(S) + 8);
      SB.Append(Copy(S, From, I - From));
      SB.Append(#$EF#$BF#$BD);
      Inc(I, Bad);
      From := I;
    end;
    if SB = nil then Exit(S);
    SB.Append(Copy(S, From, Length(S)));
    Result := SB.ToString;
  finally
    SB.Free;
  end;
end;

{ Utilities }

function LynCoalesce(const A, B: TLynVal): TLynVal;
begin
  if A.IsNull or ((A.Kind = lvStr) and (A.SVal = '')) then Result := B
  else Result := A;
end;

function LynMerge(const A, B: TLynVal): TLynVal;
var
  I: SizeInt;
  P: TLynPair;
begin
  Result := LynObj;
  if (A.Kind = lvObj) and (A.Ref <> nil) then
    for I := 0 to A.Ref.Count - 1 do
    begin
      P := A.Ref.GetPair(I);
      Result[P.Key] := P.Val;
    end;
  if (B.Kind = lvObj) and (B.Ref <> nil) then
    for I := 0 to B.Ref.Count - 1 do
    begin
      P := B.Ref.GetPair(I);
      Result[P.Key] := P.Val;
    end;
end;

function LynFormatFloat(const Fmt: AnsiString; V: Double): AnsiString;
var
  FS: TFormatSettings;
begin
  FS := DefaultFormatSettings;
  FS.DecimalSeparator := '.';
  FS.ThousandSeparator := ',';
  Result := FormatFloat(Fmt, V, FS);
end;

function LynReadFileText(const FilePath: AnsiString): AnsiString;
var
  FS: TFileStream;
begin
  Result := '';
  if not FileExists(FilePath) then Exit;
  FS := TFileStream.Create(FilePath, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Result, FS.Size);
    if FS.Size > 0 then
      FS.ReadBuffer(Result[1], FS.Size);
  finally
    FS.Free;
  end;
end;

procedure LynWriteFileText(const FilePath, Content: AnsiString);
var
  Dir: AnsiString;
  FS: TFileStream;
begin
  Dir := ExtractFileDir(FilePath);
  if (Dir <> '') and (not DirectoryExists(Dir)) then
    ForceDirectories(Dir);
  FS := TFileStream.Create(FilePath, fmCreate);
  try
    if Length(Content) > 0 then
      FS.WriteBuffer(Content[1], Length(Content));
  finally
    FS.Free;
  end;
end;

function LynEnsureDir(const DirPath: AnsiString): Boolean;
begin
  if DirPath = '' then Exit(True);
  if DirectoryExists(DirPath) then Exit(True);
  Result := ForceDirectories(DirPath);
end;

function LynNodeEmpty: TLynNode;
begin
  Result.Html := '';
end;

function LynNodeVal(const N: TLynNode): TLynNode;
begin
  Result := N;
end;

function LynNodeVal(const S: AnsiString): TLynNode;
begin
  Result.Html := LynEscapeHtml(S);
end;

function LynNodeVal(N: Int64): TLynNode;
begin
  Result.Html := IntToStr(N);
end;

function LynNodeVal(F: Double): TLynNode;
begin
  Result := LynNodeVal(LynFloat(F));
end;

function LynNodeVal(B: Boolean): TLynNode;
begin
  Result.Html := ''; // as null: a condition in markup shows nothing of itself (str(b) shows it)
  if B then ;
end;

function LynVal(const V: TLynVal): TLynVal; begin Result := V; end;
function LynVal(const S: AnsiString): TLynVal; begin Result := LynStr(S); end;
function LynVal(N: Int64): TLynVal; begin Result := LynInt(N); end;
function LynVal(N: Integer): TLynVal; begin Result := LynInt(N); end;
function LynVal(F: Double): TLynVal; begin Result := LynFloat(F); end;
function LynVal(B: Boolean): TLynVal; begin Result := LynBool(B); end;
function LynVal(const N: TLynNode): TLynVal; begin Result := LynRaw(N.Html); end;

function LynVal(const A: TStringArray): TLynVal;
var
  I: SizeInt;
begin
  Result := LynArr;
  for I := 0 to High(A) do Result.Push(LynStr(A[I]));
end;

function LynToInteger(const V: TLynVal; const Name: AnsiString): Integer;
var
  N: Int64;
begin
  N := V.AsInt(0);
  if (N < Low(Integer)) or (N > High(Integer)) then raise ELynRpcError.Create(422, Name + ' is too large');
  Result := N;
end;

function LynArgOr(const Args: TLynVal; Idx: SizeInt; const Def: TLynVal): TLynVal;
begin
  if Idx < Args.Len then Result := Args.At[Idx] else Result := Def;
end;

function LynPropOr(const Props: TLynVal; const Name: AnsiString; const Def: TLynVal): TLynVal;
begin
  if Props.Has(Name) then Result := Props[Name] else Result := Def;
end;

function LynArgInt64(const V: TLynVal; const Name: AnsiString): Int64;
begin
  Result := 0;
  case V.Kind of
    lvNull: ;
    lvInt: Result := V.IVal;
    lvFloat:
      if (Frac(V.FVal) = 0) and (Abs(V.FVal) <= 9007199254740991) then Result := Trunc(V.FVal)
      else raise ELynRpcError.Create(422, Name + ' must be a whole number');
    lvStr:
      if not TryStrToInt64(Trim(V.SVal), Result) or (Pos('$', V.SVal) + Pos('&', V.SVal) + Pos('%', V.SVal) + Pos('x', LowerCase(V.SVal)) > 0) then
        raise ELynRpcError.Create(422, Name + ' must be a whole number');
  else
    raise ELynRpcError.Create(422, Name + ' must be a whole number');
  end;
end;

function LynArgInteger(const V: TLynVal; const Name: AnsiString): Integer;
var
  N: Int64;
begin
  N := LynArgInt64(V, Name);
  if (N < Low(Integer)) or (N > High(Integer)) then raise ELynRpcError.Create(422, Name + ' is too large');
  Result := N;
end;

function LynArgFloat(const V: TLynVal; const Name: AnsiString): Double;
var
  N: Int64;
  IsInt: Boolean;
begin
  Result := 0;
  case V.Kind of
    lvNull: ;
    lvInt: Result := V.IVal;
    lvFloat: Result := V.FVal;
    lvStr:
      if not LynTryStrToNum(V.SVal, Result, N, IsInt) or (Abs(Result) > 1e300) then raise ELynRpcError.Create(422, Name + ' must be a number');
  else
    raise ELynRpcError.Create(422, Name + ' must be a number');
  end;
end;

function LynArgStr(const V: TLynVal; const Name: AnsiString): AnsiString;
begin
  if V.Kind in [lvArr, lvObj] then raise ELynRpcError.Create(422, Name + ' must be a text');
  Result := V.AsStr;
end;

function LynArgBool(const V: TLynVal; const Name: AnsiString): Boolean;
begin
  Result := False;
  case V.Kind of
    lvNull: ;
    lvBool: Result := V.BVal;
  else
    case V.AsStr of
      '1', 'true': Result := True;
      '0', 'false', '': Result := False;
    else
      raise ELynRpcError.Create(422, Name + ' must be true or false');
    end;
  end;
end;

function LynTruthy(const V: TLynVal): Boolean; begin Result := V.Truthy; end;
function LynTruthy(B: Boolean): Boolean; begin Result := B; end;
function LynTruthy(N: Int64): Boolean; begin Result := N <> 0; end;
function LynTruthy(const S: AnsiString): Boolean; begin Result := (S <> '') and (S <> '0'); end;

function null: TLynVal; begin Result := LynNull; end;
function count(const V: TLynVal): Int64; begin Result := V.Len; end;
function truthy(const V: TLynVal): Boolean; begin Result := V.Truthy; end;
function truthy(B: Boolean): Boolean; begin Result := B; end;
function str(const V: TLynVal): AnsiString; begin Result := V.AsStr; end;
function num(const V: TLynVal; Def: Double): Double; begin Result := V.AsFloat(Def); end;
function coalesce(const A, B: TLynVal): TLynVal; begin Result := LynCoalesce(A, B); end;

function containsStr(const S, Sub: TLynVal): Boolean;
begin
  Result := Pos(Sub.AsStr, S.AsStr) > 0;
end;

function containsText(const S, Sub: TLynVal): Boolean;
begin
  Result := Pos(LowerCase(Sub.AsStr), LowerCase(S.AsStr)) > 0;
end;

function startsWith(const S, Pfx: TLynVal): Boolean;
var
  A, B: AnsiString;
begin
  A := S.AsStr; B := Pfx.AsStr;
  Result := (Length(A) >= Length(B)) and (Copy(A, 1, Length(B)) = B);
end;

function endsWith(const S, Sfx: TLynVal): Boolean;
var
  A, B: AnsiString;
begin
  A := S.AsStr; B := Sfx.AsStr;
  Result := (Length(A) >= Length(B)) and (Copy(A, Length(A) - Length(B) + 1, Length(B)) = B);
end;

function includes(const Container, Item: TLynVal): Boolean;
var
  I: SizeInt;
begin
  if Container.Kind = lvStr then Exit(Pos(Item.AsStr, Container.SVal) > 0);
  if Container.Kind = lvArr then
    for I := 0 to Container.Len - 1 do
      if Container.At[I] = Item then Exit(True);
  Result := False;
end;

function join(const Arr: TLynVal; const Sep: AnsiString): AnsiString;
var
  I: SizeInt;
  SB: TStringBuilder;
begin
  SB := TStringBuilder.Create(64);
  try
    for I := 0 to Arr.Len - 1 do
    begin
      if I > 0 then SB.Append(Sep);
      SB.Append(Arr.At[I].AsStr);
    end;
    Result := SB.ToString;
  finally
    SB.Free;
  end;
end;

function classes(const Parts: array of TLynVal): AnsiString;
var
  I: SizeInt;
  S: AnsiString;
begin
  Result := '';
  for I := 0 to High(Parts) do
  begin
    if not Parts[I].Truthy then Continue;
    S := Trim(Parts[I].AsStr);
    if S = '' then Continue;
    if Result <> '' then Result := Result + ' ';
    Result := Result + S;
  end;
end;

function range(A, B: Int64): TLynVal;
var
  I: Int64;
begin
  Result := LynArr;
  for I := A to B do Result.Push(LynInt(I));
end;

function get(const Obj: TLynVal; const Key: AnsiString; const Def: TLynVal): TLynVal;
begin
  Result := Obj.Get(Key, Def);
end;

function get(const Obj: TLynVal; const Key: AnsiString): TLynVal;
begin
  Result := Obj.Get(Key, LynNull);
end;

function hasKey(const Obj: TLynVal; const Key: AnsiString): Boolean;
begin
  Result := Obj.Has(Key);
end;

function keys(const Obj: TLynVal): TLynVal;
var
  Ks: TStringArray;
  I: SizeInt;
begin
  Result := LynArr;
  Ks := Obj.Keys;
  for I := 0 to High(Ks) do Result.Push(LynStr(Ks[I]));
end;

function values(const Obj: TLynVal): TLynVal;
var
  I: SizeInt;
begin
  Result := LynArr;
  if (Obj.Kind = lvObj) and (Obj.Ref <> nil) then
    for I := 0 to Obj.Ref.Count - 1 do Result.Push(Obj.Ref.GetPair(I).Val)
  else if (Obj.Kind = lvArr) and (Obj.Ref <> nil) then
    for I := 0 to Obj.Ref.Count - 1 do Result.Push(Obj.Ref.GetItem(I));
end;

function merge(const A, B: TLynVal): TLynVal;
begin
  Result := LynMerge(A, B);
end;

function push(const Arr, Item: TLynVal): TLynVal;
begin
  if Arr.Kind = lvArr then Result := Arr.Clone else Result := LynArr;
  Result.Push(Item);
end;

function slice(const Arr: TLynVal; StartIdx: SizeInt; EndIdx: SizeInt): TLynVal;
var
  I, N, S, E: SizeInt;
begin
  Result := LynArr;
  N := Arr.Len;
  if StartIdx < 0 then S := N + StartIdx else S := StartIdx;
  if S < 0 then S := 0;
  if EndIdx < 0 then E := N else E := EndIdx;
  if E > N then E := N;
  for I := S to E - 1 do Result.Push(Arr.At[I]);
end;

function concat(const A, B: TLynVal): TLynVal;
var
  I: SizeInt;
begin
  Result := LynArr;
  for I := 0 to A.Len - 1 do Result.Push(A.At[I]);
  for I := 0 to B.Len - 1 do Result.Push(B.At[I]);
end;

function reverse(const Arr: TLynVal): TLynVal;
var
  I: SizeInt;
begin
  Result := LynArr;
  for I := Arr.Len - 1 downto 0 do Result.Push(Arr.At[I]);
end;

function formatMoney(const V: TLynVal): AnsiString;
begin
  Result := LynFormatFloat('#,##0.00', V.AsFloat(0));
end;

function lower(const V: TLynVal): AnsiString;
begin
  Result := LowerCase(V.AsStr);
end;

function upper(const V: TLynVal): AnsiString;
begin
  Result := UpperCase(V.AsStr);
end;

function trimStr(const V: TLynVal): AnsiString;
begin
  Result := Trim(V.AsStr);
end;

function sum(const V: TLynVal): Double;
var
  I: SizeInt;
begin
  Result := 0.0;
  if (V.Kind = lvArr) and (V.Ref <> nil) then
    for I := 0 to V.Ref.Count - 1 do Result := Result + V.Ref.GetItem(I).AsFloat(0)
  else if (V.Kind = lvObj) and (V.Ref <> nil) then
    for I := 0 to V.Ref.Count - 1 do Result := Result + V.Ref.GetPair(I).Val.AsFloat(0);
end;

initialization
  // What goes wrong is said at once, also when the messages go to a file or another program
  TTextRec(StdErr).FlushFunc := TTextRec(StdErr).InOutFunc;
  Randomize;
  GHashSeed := SizeUInt(Random(MaxInt)) xor SizeUInt(GetTickCount64) xor SizeUInt(PtrUInt(@GHashSeed));

end.
