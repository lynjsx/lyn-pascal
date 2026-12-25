unit lyn_value_params;

{$mode objfpc}{$H+}

{ Free Pascal on ARM64 (3.2.2 and 3.2.4) copies a large record that is given by value without counting what it refers to, and
  uses the place it was in for the next function's result: in `F(LynNull, LynArr)` with `F(A, B: TLynVal)` the list is freed
  before F has begun, and F reads memory that belongs to something else. A `const` parameter isn't copied by the caller.
  So a parameter by value becomes a `const` one, and F makes its own copy, which it may change as before:

    function F(A: TLynVal): Boolean;             function F(const lyn_v_A: TLynVal): Boolean; var A: TLynVal;
    begin ... end;                               begin A := lyn_v_A; ... end;

  No line is added, so the compiler's messages keep their lines.

  A routine whose address is taken (`Pick := @F`) keeps its header: it has to be the one that the type of Pick says. }

interface

uses
  SysUtils, Classes, lyn_types;

type
  TLynValueParam = record
    Name, TypeName, Routine: AnsiString;
    At: SizeInt;              // where its group begins in the text
    Left: Boolean;            // it stays as it is
  end;
  TLynValueParamArray = array of TLynValueParam;

  { What the files of an app say about each other's routines }
  TLynParamRules = class
  public
    Addressed: TStringList;   // names behind an @, in small letters
    Records: TStringList;     // records of the app's own units
    constructor Create;
    destructor Destroy; override;
    procedure Look(const Code: AnsiString; IsUnit: Boolean);
  end;

{ Pascal with the bodies of its routines: headers and bodies are changed }
function LynCopyValueParams(const Code: AnsiString; Rules: TLynParamRules = nil): AnsiString;
{ The parameters that LynCopyValueParams leaves as they are, though they are given by value }
function LynLeftValueParams(const Code: AnsiString; Rules: TLynParamRules): TLynValueParamArray;
{ The same for headers alone, as the interface has them, of routines in Code }
procedure LynCopyValueHeaders(var Headers: TStringArray; const Code: AnsiString; Rules: TLynParamRules = nil);
{ What LynCopyValueParams would change in Code, methods and routines without a body too: for a unit of the app's own, which Lyn doesn't write }
function LynFindValueParams(const Code: AnsiString): TLynValueParamArray;

implementation

type
  TTok = record
    T: AnsiString;            // in small letters; '' at the end
    From, Upto: SizeInt;      // Upto: behind it
  end;

  TPiece = record
    At, Len: SizeInt;         // Len characters at At are replaced
    Text: AnsiString;
  end;

  TReader = class
  private
    S: AnsiString;
    Toks: array of TTok;
    N: SizeInt;
    Records: TStringList;     // the records that S declares, in small letters
    Kept: TStringList;        // routines whose header stands twice, or whose address is taken
    Pieces: array of TPiece;
    Found: TLynValueParamArray;
    HeaderOnly: Boolean;
    procedure Split;
    function Tok(I: SizeInt): AnsiString;
    function BehindGroup(I: SizeInt): SizeInt;
    function BehindEnd(I: SizeInt): SizeInt;
    function IsRoutine(I: SizeInt): Boolean;
    function IsLarge(const TypeName: AnsiString): Boolean;
    procedure Replace(At, Len: SizeInt; const Text: AnsiString);
    function Routine(I: SizeInt): SizeInt;
    procedure Params(Open, Close: SizeInt; Change: Boolean; const Name: AnsiString; out Vars, Copies: AnsiString);
  public
    constructor Create(const ACode: AnsiString; Rules: TLynParamRules = nil);
    destructor Destroy; override;
    procedure FindAddressed(Names: TStringList);
    procedure FindRecords(Names: TStringList);
    procedure Run;
    function Text: AnsiString;
  end;

constructor TLynParamRules.Create;
begin
  inherited Create;
  Addressed := TStringList.Create;
  Records := TStringList.Create;
end;

destructor TLynParamRules.Destroy;
begin
  Addressed.Free;
  Records.Free;
  inherited Destroy;
end;

procedure TLynParamRules.Look(const Code: AnsiString; IsUnit: Boolean);
var
  R: TReader;
begin
  R := TReader.Create(Code);
  try
    R.FindAddressed(Addressed);
    if IsUnit then R.FindRecords(Records);
  finally
    R.Free;
  end;
end;

constructor TReader.Create(const ACode: AnsiString; Rules: TLynParamRules);
begin
  inherited Create;
  S := ACode;
  Records := TStringList.Create;
  Kept := TStringList.Create;
  if Rules <> nil then
  begin
    Records.Assign(Rules.Records);
    Kept.Assign(Rules.Addressed);
  end;
  Split;
end;

{ `@Name` and `@Unit.Name`. (In an address such as me@example.com a letter stands before it) }
procedure TReader.FindAddressed(Names: TStringList);
var
  I, K: SizeInt;
begin
  for I := 0 to N - 2 do
    if (Toks[I].T = '@') and not ((I > 0) and (Toks[I - 1].Upto = Toks[I].From) and (S[Toks[I].From - 1] in ['a'..'z', 'A'..'Z', '0'..'9', '_'])) then
    begin
      K := I + 1;
      while (Tok(K + 1) = '.') and (K + 2 < N) do Inc(K, 2);
      if Names.IndexOf(Toks[K].T) < 0 then Names.Add(Toks[K].T);
    end;
end;

procedure TReader.FindRecords(Names: TStringList);
var
  I: SizeInt;
begin
  for I := 0 to N - 3 do
    if (Toks[I + 1].T = '=') and ((Toks[I + 2].T = 'record') or ((Toks[I + 2].T = 'packed') and (Tok(I + 3) = 'record'))) and (Names.IndexOf(Toks[I].T) < 0) then
      Names.Add(Toks[I].T);
end;

destructor TReader.Destroy;
begin
  Records.Free;
  Kept.Free;
  inherited Destroy;
end;

procedure TReader.Split;
var
  I, From: SizeInt;
begin
  I := 1;
  N := 0;
  while I <= Length(S) do
  begin
    From := I;
    case S[I] of
      #0..' ': begin Inc(I); Continue; end;
      '{':
        begin
          while (I <= Length(S)) and (S[I] <> '}') do Inc(I);
          Inc(I);
          Continue;
        end;
      '''':
        begin
          Inc(I);
          while (I <= Length(S)) and (S[I] <> '''') and (S[I] <> #10) do Inc(I);
          Inc(I);
        end;
      'a'..'z', 'A'..'Z', '_', '&':
        begin
          Inc(I);
          while (I <= Length(S)) and (S[I] in ['a'..'z', 'A'..'Z', '0'..'9', '_']) do Inc(I);
        end;
    else
      if (S[I] = '/') and (I < Length(S)) and (S[I + 1] = '/') then
      begin
        while (I <= Length(S)) and (S[I] <> #10) do Inc(I);
        Continue;
      end;
      if (S[I] = '(') and (I < Length(S)) and (S[I + 1] = '*') then
      begin
        Inc(I, 2);
        while (I < Length(S)) and not ((S[I] = '*') and (S[I + 1] = ')')) do Inc(I);
        Inc(I, 2);
        Continue;
      end;
      Inc(I);
    end;
    if N = Length(Toks) then SetLength(Toks, 256 + N * 2);
    Toks[N].T := LowerCase(Copy(S, From, I - From));
    Toks[N].From := From;
    Toks[N].Upto := I;
    Inc(N);
  end;
end;

function TReader.Tok(I: SizeInt): AnsiString;
begin
  if (I >= 0) and (I < N) then Result := Toks[I].T else Result := '';
end;

{ I: at a '(' or '['; what stands behind its end }
function TReader.BehindGroup(I: SizeInt): SizeInt;
var
  Depth: SizeInt = 0;
begin
  while I < N do
  begin
    if (Toks[I].T = '(') or (Toks[I].T = '[') then Inc(Depth)
    else if (Toks[I].T = ')') or (Toks[I].T = ']') then Dec(Depth);
    Inc(I);
    if Depth <= 0 then Break;
  end;
  Result := I;
end;

{ I: at a word that has an 'end'; what stands behind that }
function TReader.BehindEnd(I: SizeInt): SizeInt;
var
  Depth: SizeInt = 0;
  Types: Boolean;
  W: AnsiString;
begin
  Types := (Tok(I) = 'record') or (Tok(I) = 'class') or (Tok(I) = 'object') or (Tok(I) = 'interface');
  while I < N do
  begin
    W := Toks[I].T;
    if Tok(I - 1) <> '.' then
    begin
      if Depth = 0 then Inc(Depth)
      else if Types then
      begin
        if W = 'record' then Inc(Depth);
      end
      else if (W = 'begin') or (W = 'case') or (W = 'try') or (W = 'asm') then Inc(Depth);
      if W = 'end' then Dec(Depth);
    end;
    Inc(I);
    if Depth <= 0 then Break;
  end;
  Result := I;
end;

function TReader.IsRoutine(I: SizeInt): Boolean;
var
  W, B: AnsiString;
begin
  W := Tok(I);
  if (W <> 'function') and (W <> 'procedure') and (W <> 'constructor') and (W <> 'destructor') and (W <> 'operator') then Exit(False);
  B := Tok(I - 1);
  Result := (B <> ':') and (B <> '=') and (B <> 'to') and (B <> '(') and (B <> ',') and (B <> 'of') and (Tok(I + 1) <> '(') and (Tok(I + 1) <> ';') and (Tok(I + 1) <> ':');
end;

{ Lyn's records that hold texts or lists, and those of the same file. (TLynNode holds one text, which goes in a register) }
function TReader.IsLarge(const TypeName: AnsiString): Boolean;
const
  LARGE = ' tlynval tlynpair tlynrequest tlynresponse tlynuploadedfile tlyncookie tlynquery tlynmodelquery tlynmail tlynoauthuser tlynurl ';
begin
  Result := (Pos(' ' + TypeName + ' ', LARGE) > 0) or (Records.IndexOf(TypeName) >= 0);
end;

procedure TReader.Replace(At, Len: SizeInt; const Text: AnsiString);
begin
  SetLength(Pieces, Length(Pieces) + 1);
  Pieces[High(Pieces)].At := At;
  Pieces[High(Pieces)].Len := Len;
  Pieces[High(Pieces)].Text := Text;
end;

procedure TReader.Params(Open, Close: SizeInt; Change: Boolean; const Name: AnsiString; out Vars, Copies: AnsiString);
var
  I, K, First, Colon: SizeInt;
  P: AnsiString;
begin
  Vars := '';
  Copies := '';
  I := Open + 1;
  while I < Close do
  begin
    First := I;
    Colon := 0;
    while (I < Close) and (Toks[I].T <> ';') do
    begin
      if (Colon = 0) and (Toks[I].T = ':') then Colon := I;
      if (Toks[I].T = '(') or (Toks[I].T = '[') then I := BehindGroup(I) else Inc(I);
    end;
    // `Name, Name: Type` and nothing else: a word before the names (const, var, out) would make two words follow each other
    if (Colon > First) and (Colon + 2 = I) and ((Colon - First = 1) or (Toks[First + 1].T = ',')) and IsLarge(Toks[Colon + 1].T) then
    begin
      if Change then Replace(Toks[First].From, 0, 'const ');
      K := First;
      while K < Colon do
      begin
        P := Copy(S, Toks[K].From, Toks[K].Upto - Toks[K].From);
        SetLength(Found, Length(Found) + 1);
        Found[High(Found)].Name := P;
        Found[High(Found)].TypeName := Copy(S, Toks[Colon + 1].From, Toks[Colon + 1].Upto - Toks[Colon + 1].From);
        Found[High(Found)].Routine := Name;
        Found[High(Found)].At := Toks[First].From;
        Found[High(Found)].Left := not Change;
        if Change then Replace(Toks[K].From, 0, 'lyn_v_');
        Vars := Vars + ' ' + P + ': ' + Found[High(Found)].TypeName + ';';
        Copies := Copies + ' ' + P + ' := lyn_v_' + P + ';';
        Inc(K, 2);
      end;
    end;
    Inc(I);
  end;
end;

{ I: at the word function or procedure. What stands behind the routine }
function TReader.Routine(I: SizeInt): SizeInt;
const
  WORDS = ' overload inline cdecl stdcall register safecall static virtual override reintroduce abstract final dynamic assembler nostackframe platform deprecated experimental ';
var
  Name, Vars, Copies, V, C: AnsiString;
  NameAt, Open, Close, Behind, Look: SizeInt;
  Method: Boolean;
begin
  Method := False;
  Inc(I);
  NameAt := I;
  Name := Copy(S, Toks[NameAt].From, Toks[NameAt].Upto - Toks[NameAt].From);
  Open := -1;
  Close := -1;
  while (I < N) and (Toks[I].T <> ';') do
  begin
    if (Toks[I].T = '.') and (Open < 0) then Method := True;
    if (Toks[I].T = '(') and (Open < 0) then
    begin
      Open := I;
      I := BehindGroup(I);
      Close := I - 1;
    end
    else Inc(I);
  end;
  Inc(I);
  Look := I;
  while Look < N do
  begin
    if (Toks[Look].T = 'forward') or (Toks[Look].T = 'external') then
    begin
      if Kept.IndexOf(LowerCase(Name)) < 0 then Kept.Add(LowerCase(Name));
      if Open >= 0 then Params(Open, Close, False, Name, V, C);
      while (Look < N) and (Toks[Look].T <> ';') do Inc(Look);
      Exit(Look + 1);
    end;
    if (Pos(' ' + Toks[Look].T + ' ', WORDS) = 0) or (Toks[Look].T = ';') then Break;
    while (Look < N) and (Toks[Look].T <> ';') do Inc(Look);
    Inc(Look);
  end;
  Behind := Look;

  Method := Method or (Kept.IndexOf(LowerCase(Name)) >= 0);
  Vars := '';
  Copies := '';
  if (Open >= 0) and (Behind > 0) and (Behind <= N) then Params(Open, Close, not Method, Name, Vars, Copies);
  if Method or HeaderOnly then begin Vars := ''; Copies := ''; end;
  if Vars <> '' then Replace(Toks[Behind - 1].Upto, 0, ' var' + Vars);

  // Its declarations, with the routines inside of it, and its body
  I := Behind;
  while I < N do
  begin
    if Toks[I].T = 'implementation' then Exit(I)
    else if IsRoutine(I) then I := Routine(I)
    else if (Toks[I].T = 'begin') and (Tok(I - 1) <> '.') then
    begin
      if Copies <> '' then Replace(Toks[I].Upto, 0, Copies);
      Exit(BehindEnd(I) + 1);
    end
    else if Toks[I].T = 'asm' then Exit(BehindEnd(I) + 1)
    else if (Toks[I].T = 'record') or ((Toks[I].T = 'object') and (Tok(I - 1) = '=')) then I := BehindEnd(I)
    else Inc(I);
  end;
  Result := I;
end;

procedure TReader.Run;
var
  I, K: SizeInt;
  W: AnsiString;
begin
  FindRecords(Records);
  FindAddressed(Kept);
  // A header that stands twice: with `forward`, or with a unit's interface
  for I := 0 to N - 1 do
    if (Toks[I].T = 'forward') and (Tok(I - 1) = ';') and (Tok(I + 1) = ';') then
    begin
      K := I;
      while (K > 0) and not IsRoutine(K) do Dec(K);
      if IsRoutine(K) then Kept.Add(Tok(K + 1));
    end;
  I := 0;
  while I < N do
  begin
    W := Toks[I].T;
    if IsRoutine(I) then I := Routine(I)
    else if W = 'record' then I := BehindEnd(I)
    else if ((W = 'class') or (W = 'object') or (W = 'interface')) and (Tok(I - 1) = '=') then
    begin
      K := I + 1;
      if Tok(K) = '(' then K := BehindGroup(K);
      if (Tok(K) = ';') or (Tok(K) = 'of') then I := K else I := BehindEnd(I);
    end
    else if W = 'begin' then I := BehindEnd(I)
    else Inc(I);
  end;
end;

function TReader.Text: AnsiString;
var
  I, J, From: SizeInt;
  P: TPiece;
  SB: TStringBuilder;
begin
  if Length(Pieces) = 0 then Exit(S);
  // (nearly in order already; those at one place keep theirs)
  for I := 1 to High(Pieces) do
  begin
    P := Pieces[I];
    J := I - 1;
    while (J >= 0) and (Pieces[J].At > P.At) do begin Pieces[J + 1] := Pieces[J]; Dec(J); end;
    Pieces[J + 1] := P;
  end;
  SB := TStringBuilder.Create(Length(S) + Length(Pieces) * 32);
  try
    From := 1;
    for I := 0 to High(Pieces) do
    begin
      SB.Append(Copy(S, From, Pieces[I].At - From));
      SB.Append(Pieces[I].Text);
      From := Pieces[I].At + Pieces[I].Len;
    end;
    SB.Append(Copy(S, From, Length(S) - From + 1));
    Result := SB.ToString;
  finally
    SB.Free;
  end;
end;

function LynCopyValueParams(const Code: AnsiString; Rules: TLynParamRules): AnsiString;
var
  R: TReader;
begin
  R := TReader.Create(Code, Rules);
  try
    R.Run;
    Result := R.Text;
  finally
    R.Free;
  end;
end;

function LynLeftValueParams(const Code: AnsiString; Rules: TLynParamRules): TLynValueParamArray;
var
  R: TReader;
  I: SizeInt;
begin
  Result := nil;
  R := TReader.Create(Code, Rules);
  try
    R.Run;
    for I := 0 to High(R.Found) do
      if R.Found[I].Left then Insert([R.Found[I]], Result, Length(Result));
  finally
    R.Free;
  end;
end;

procedure LynCopyValueHeaders(var Headers: TStringArray; const Code: AnsiString; Rules: TLynParamRules);
const
  BODY = ' begin end;';
var
  All, R: TReader;
  I: SizeInt;
begin
  All := TReader.Create(Code, Rules);
  try
    All.Run;
    for I := 0 to High(Headers) do
    begin
      R := TReader.Create(Headers[I] + BODY);
      try
        R.HeaderOnly := True;
        R.Records.Assign(All.Records);
        R.Kept.Assign(All.Kept);
        R.Run;
        Headers[I] := Copy(R.Text, 1, Length(R.Text) - Length(BODY));
      finally
        R.Free;
      end;
    end;
  finally
    All.Free;
  end;
end;

function LynFindValueParams(const Code: AnsiString): TLynValueParamArray;
var
  R: TReader;
begin
  R := TReader.Create(Code);
  try
    R.Run;
    Result := R.Found;
  finally
    R.Free;
  end;
end;

end.
