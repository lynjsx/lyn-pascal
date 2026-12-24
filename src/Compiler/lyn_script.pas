unit lyn_script;

{$mode objfpc}{$H+}

{ The language of what stands between the braces in markup, of handlers, and of the statements in a component that
  follow its state: Pascal's expressions and statements, with arrow functions, [lists], maps written as "id: x" in
  braces and c ? a : b. This unit reads it into a tree; lyn_client_emitter makes JavaScript of the tree and
  lyn_file_compiler the Pascal that draws the first page. }

interface

uses
  SysUtils, Classes, contnrs, lyn_types, lyn_jsx_parser;

type
  TAstKind = (
    akNull, akBool, akNum, akStr, akIdent, akMember, akIndex, akCall, akBin, akNot, akNeg, akCond, akArr, akObj,
    akLambda, akJsx,
    akBlock, akVar, akAssign, akIf, akFor, akForIn, akWhile, akRepeat, akTry, akExit, akBreak, akContinue, akExpr,
    akCase, akRaise);

  TAst = class
  public
    Kind: TAstKind;
    Op: AnsiString;           // a name, a text, a number, an operator (see lyn_script.pas), a declared type (akVar)
    Line: Integer;
    Kids: array of TAst;      // may hold nil where something is left out
    Names: TStringArray;      // parameters, keys of a map (Kids then has nil for the keys that are names)
    Flag: Boolean;            // akLambda: its body is a block; akFor: downto; akMember: ?.; akBin, akNot: in brackets
    Jsx: PJsxNode;
    FromPos, ToPos: SizeInt;  // where it stands in the source text given to the parser
    function Kid(I: SizeInt): TAst;
    function IsName(const N: AnsiString): Boolean;
  end;
  TAstArray = array of TAst;

  TTokKind = (tkEnd, tkIdent, tkNum, tkStr, tkOp);

  TScriptParser = class
  private
    FOwned: TFPObjectList;
    FJsx: array of PJsxNode;
    FBaseLine: Integer;
    TK: TTokKind;
    TS: AnsiString;           // the token: a name as written, a number for JavaScript, a text's content, an operator
    TL: AnsiString;           // a name in lower case
    TStart, TEnd: SizeInt;
    TLine: Integer;
    LastEnd: SizeInt;
    procedure Next;
    procedure SkipBlank(var P: SizeInt; var L: Integer);
    function IsOp(const O: AnsiString): Boolean;
    function IsWord(const W: AnsiString): Boolean;
    function TakeOp(const O: AnsiString): Boolean;
    function TakeWord(const W: AnsiString): Boolean;
    procedure NeedOp(const O: AnsiString);
    procedure NeedWord(const W: AnsiString);
    function Node(K: TAstKind; const AOp: AnsiString = ''): TAst;
    function Finish(N: TAst): TAst;
    procedure Add(N, Child: TAst);
    procedure AddName(N: TAst; const S: AnsiString);
    function LooksLikeLambda: Boolean;
    function ParseLambda: TAst;
    function ParseProcedure: TAst;
    procedure ParseParams(N: TAst; const CloseOp: AnsiString);
    function ParseCond: TAst;
    function ParseNullish: TAst;
    function ParseOrOr: TAst;
    function ParseAndAnd: TAst;
    function ParseRelation: TAst;
    function ParseSum: TAst;
    function ParseTerm: TAst;
    function ParseUnary: TAst;
    function ParsePostfix: TAst;
    procedure ReplaceFlags(A: TAst);
    function ParsePrimary: TAst;
    function ParseArray: TAst;
    function ParseMap: TAst;
    function ParseBlockBody(const Enders: array of AnsiString): TAst;
    function ParseVar: TAst;
    function ParseTry: TAst;
    function ParseCase: TAst;
  public
    Src, FileName: AnsiString;
    constructor Create(const ASrc, AFile: AnsiString; ALine: Integer; AFrom: SizeInt = 1);
    destructor Destroy; override;
    procedure Fail(const Msg: AnsiString);
    function Near: AnsiString;
    { A whole expression; anything after it is an error }
    function ParseWhole: TAst;
    { What stands in an on... attribute: a function, or statements }
    function ParseHandler: TAst;
    function ParseExpr: TAst;
    function ParseStatement: TAst;
    function AtEnd: Boolean;
    property TokenStart: SizeInt read TStart;
    property TokenLine: Integer read TLine;
    property Word: AnsiString read TL;
    procedure Skip;
    function OnWord(const W: AnsiString): Boolean;
    function OnOp(const O: AnsiString): Boolean;
    function OnIdent: Boolean;
    function TokenText: AnsiString;
  end;

  { One statement of a component's body, or of a function that the browser runs }
  TBodyStmt = record
    Ast: TAst;                // nil: only Pascal understands it
    Assigns: TStringArray;    // names that get a value, in lower case
    Reads: TStringArray;      // names in it, in lower case
    Why: AnsiString;          // why Ast is nil
    WhyLine: Integer;
    Text: AnsiString;         // its source, when Ast is nil
    Line: Integer;
    HasResult: Boolean;       // it sets Result or leaves the function
  end;

  TBodyVar = record
    Name, TypeName: AnsiString;
  end;

  TLynBody = class
  public
    Vars: array of TBodyVar;
    Stmts: array of TBodyStmt;
    BeginPos: SizeInt;        // of the outermost begin, in the declaration's text
    Parsers: TFPObjectList;
    constructor Create;
    destructor Destroy; override;
    function VarType(const Name: AnsiString): AnsiString;
    function VarName(const Name: AnsiString): AnsiString;
  end;

{ Reads a declaration (TLynDecl.RawBody) into its variables and top-level statements }
function LynParseBody(const Decl: TLynDecl; const FileName: AnsiString): TLynBody;

function LynInList(const Arr: TStringArray; const S: AnsiString): Boolean;
{ The names that statement A gives a value, in lower case; not what functions in it do }
function LynAssignsOf(A: TAst): TStringArray;
{ The names that A declares or changes, also in functions inside it }
function LynNamesIn(A: TAst): TStringArray;
{ Of handler A: the names that a function in it changes, and those that get a value more than once }
procedure LynSetOften(A: TAst; out Loose, Often: TStringArray);
procedure LynAddTo(var Arr: TStringArray; const S: AnsiString);
{ Every name in N, in lower case; not what follows a dot, nor names a function in N declares itself }
procedure LynCollectNames(N: TAst; var Names: TStringArray);

implementation

function LynInList(const Arr: TStringArray; const S: AnsiString): Boolean;
var
  I: SizeInt;
begin
  for I := 0 to High(Arr) do
    if Arr[I] = S then Exit(True);
  Result := False;
end;

procedure LynAddTo(var Arr: TStringArray; const S: AnsiString);
begin
  if (S = '') or LynInList(Arr, S) then Exit;
  SetLength(Arr, Length(Arr) + 1);
  Arr[High(Arr)] := S;
end;

function TAst.Kid(I: SizeInt): TAst;
begin
  if (I >= 0) and (I < Length(Kids)) then Result := Kids[I] else Result := nil;
end;

function TAst.IsName(const N: AnsiString): Boolean;
begin
  Result := (Kind = akIdent) and (LowerCase(Op) = N);
end;

{ ---- tokens ---- }

constructor TScriptParser.Create(const ASrc, AFile: AnsiString; ALine: Integer; AFrom: SizeInt);
begin
  inherited Create;
  FOwned := TFPObjectList.Create(True);
  Src := ASrc;
  FileName := AFile;
  FBaseLine := ALine;
  TEnd := AFrom;
  TLine := ALine;
  LastEnd := AFrom;
  Next;
end;

destructor TScriptParser.Destroy;
var
  I: SizeInt;
begin
  for I := 0 to High(FJsx) do JsxFreeNode(FJsx[I]);
  FOwned.Free;
  inherited Destroy;
end;

{ What stands here, for a message: at most 20 signs of this line }
function TScriptParser.Near: AnsiString;
begin
  Result := Copy(Src, TStart, 20);
  if Pos(#10, Result) > 0 then Result := Trim(Copy(Result, 1, Pos(#10, Result) - 1));
end;

procedure TScriptParser.Fail(const Msg: AnsiString);
begin
  raise ELynCompileError.Create('LYN20', FileName, TLine, 1, Msg);
end;

procedure TScriptParser.SkipBlank(var P: SizeInt; var L: Integer);
var
  Close: AnsiString;
begin
  while P <= Length(Src) do
  begin
    if Src[P] in [#9, #10, #13, ' '] then
    begin
      if Src[P] = #10 then Inc(L);
      Inc(P);
    end
    else if Copy(Src, P, 2) = '//' then
      while (P <= Length(Src)) and (Src[P] <> #10) do Inc(P)
    else if (Copy(Src, P, 2) = '/*') or (Copy(Src, P, 2) = '(*') then
    begin
      if Src[P] = '/' then Close := '*/' else Close := '*)';
      Inc(P, 2);
      while (P <= Length(Src)) and (Copy(Src, P, 2) <> Close) do
      begin
        if Src[P] = #10 then Inc(L);
        Inc(P);
      end;
      Inc(P, 2);
    end
    else
      Exit;
  end;
end;

procedure TScriptParser.Next;
const
  OPS3: array[0..2] of AnsiString = ('===', '!==', '...');
  OPS2: array[0..15] of AnsiString = (':=', '<>', '<=', '>=', '=>', '==', '!=', '&&', '||', '??', '?.', '+=', '-=', '*=', '/=', '..');
var
  P, From: SizeInt;
  V: Int64;
  Code: Integer;
  Buf: AnsiString;
  I: Integer;
begin
  LastEnd := TEnd;
  P := TEnd;
  SkipBlank(P, TLine);
  TStart := P;
  TL := '';
  if P > Length(Src) then
  begin
    TK := tkEnd;
    TS := '';
    TEnd := P;
    Exit;
  end;
  case Src[P] of
    'a'..'z', 'A'..'Z', '_':
      begin
        while (P <= Length(Src)) and (Src[P] in ['a'..'z', 'A'..'Z', '0'..'9', '_']) do Inc(P);
        TK := tkIdent;
        TS := Copy(Src, TStart, P - TStart);
        TL := LowerCase(TS);
      end;
    '0'..'9':
      begin
        while (P <= Length(Src)) and (Src[P] in ['0'..'9']) do Inc(P);
        if (P < Length(Src)) and (Src[P] = '.') and (Src[P + 1] in ['0'..'9']) then
        begin
          Inc(P);
          while (P <= Length(Src)) and (Src[P] in ['0'..'9']) do Inc(P);
        end;
        if (P < Length(Src)) and (Src[P] in ['e', 'E']) and
           ((Src[P + 1] in ['0'..'9']) or ((P + 1 < Length(Src)) and (Src[P + 1] in ['+', '-']) and (Src[P + 2] in ['0'..'9']))) then
        begin
          Inc(P, 2);
          while (P <= Length(Src)) and (Src[P] in ['0'..'9']) do Inc(P);
        end;
        TK := tkNum;
        TS := Copy(Src, TStart, P - TStart);
        while (Length(TS) > 1) and (TS[1] = '0') and (TS[2] in ['0'..'9']) do Delete(TS, 1, 1);
      end;
    '$':
      begin
        Inc(P);
        while (P <= Length(Src)) and (Src[P] in ['0'..'9', 'a'..'f', 'A'..'F']) do Inc(P);
        Val(Copy(Src, TStart, P - TStart), V, Code);
        if Code <> 0 then Fail('A name can''t start with $');
        TK := tkNum;
        TS := IntToStr(V);
      end;
    '''', '#':
      begin
        // 'it''s'#10'two lines' is one text
        Buf := '';
        while P <= Length(Src) do
          if Src[P] = '''' then
          begin
            Inc(P);
            while True do
            begin
              if (P > Length(Src)) or (Src[P] = #10) then Fail('A text that starts with '' has no end on its line');
              if Src[P] = '''' then
              begin
                Inc(P);
                if (P <= Length(Src)) and (Src[P] = '''') then begin Buf := Buf + ''''; Inc(P); Continue; end;
                Break;
              end;
              Buf := Buf + Src[P];
              Inc(P);
            end;
          end
          else if (Src[P] = '#') and (P < Length(Src)) and (Src[P + 1] in ['0'..'9', '$']) then
          begin
            From := P + 1;
            Inc(P, 2);
            while (P <= Length(Src)) and ((Src[P] in ['0'..'9']) or ((Src[From] = '$') and (Src[P] in ['a'..'f', 'A'..'F']))) do Inc(P);
            Val(Copy(Src, From, P - From), V, Code);
            if (Code <> 0) or (V > 255) then Fail('#' + Copy(Src, From, P - From) + ' is no character');
            Buf := Buf + Chr(V);
          end
          else
            Break;
        if P = TStart then Fail('Unexpected #');
        TK := tkStr;
        TS := Buf;
      end;
    '"':
      begin
        Buf := '';
        Inc(P);
        while True do
        begin
          if P > Length(Src) then Fail('A text that starts with " has no end');
          if Src[P] = '"' then Break;
          if (Src[P] = '\') and (P < Length(Src)) then
          begin
            Inc(P);
            case Src[P] of
              'n': Buf := Buf + #10;
              't': Buf := Buf + #9;
              'r': Buf := Buf + #13;
            else
              Buf := Buf + Src[P];
            end;
          end
          else
            Buf := Buf + Src[P];
          Inc(P);
        end;
        Inc(P);
        TK := tkStr;
        TS := Buf;
      end;
    '`': Fail('Texts stand in '' or ", not in `');
  else
    TK := tkOp;
    for I := 0 to High(OPS3) do
      if Copy(Src, P, 3) = OPS3[I] then begin TS := OPS3[I]; TEnd := P + 3; Exit; end;
    for I := 0 to High(OPS2) do
      if Copy(Src, P, 2) = OPS2[I] then
      begin
        // c ?.5 : 1 is a condition, x?.name isn't
        if (OPS2[I] = '?.') and (P + 2 <= Length(Src)) and (Src[P + 2] in ['0'..'9']) then Continue;
        TS := OPS2[I];
        TEnd := P + 2;
        Exit;
      end;
    TS := Src[P];
    Inc(P);
  end;
  TEnd := P;
end;

function TScriptParser.IsOp(const O: AnsiString): Boolean;
begin
  Result := (TK = tkOp) and (TS = O);
end;

function TScriptParser.IsWord(const W: AnsiString): Boolean;
begin
  Result := (TK = tkIdent) and (TL = W);
end;

function TScriptParser.OnWord(const W: AnsiString): Boolean; begin Result := IsWord(W); end;
function TScriptParser.OnOp(const O: AnsiString): Boolean; begin Result := IsOp(O); end;
function TScriptParser.OnIdent: Boolean; begin Result := TK = tkIdent; end;
function TScriptParser.TokenText: AnsiString; begin Result := TS; end;
procedure TScriptParser.Skip; begin Next; end;
function TScriptParser.AtEnd: Boolean; begin Result := TK = tkEnd; end;

function TScriptParser.TakeOp(const O: AnsiString): Boolean;
begin
  Result := IsOp(O);
  if Result then Next;
end;

function TScriptParser.TakeWord(const W: AnsiString): Boolean;
begin
  Result := IsWord(W);
  if Result then Next;
end;

procedure TScriptParser.NeedOp(const O: AnsiString);
begin
  if TakeOp(O) then Exit;
  if TK = tkEnd then Fail('Expected ' + O + ' at the end');
  Fail('Expected ' + O + ' before "' + Near + '"');
end;

procedure TScriptParser.NeedWord(const W: AnsiString);
begin
  if TakeWord(W) then Exit;
  if TK = tkEnd then Fail('Expected ' + W + ' at the end');
  Fail('Expected ' + W + ' before "' + Near + '"');
end;

{ ---- the tree ---- }

function TScriptParser.Node(K: TAstKind; const AOp: AnsiString): TAst;
begin
  if FOwned.Count > 200000 then Fail('This is too long to compile');
  Result := TAst.Create;
  FOwned.Add(Result);
  Result.Kind := K;
  Result.Op := AOp;
  Result.Line := TLine;
  Result.FromPos := TStart;
end;

function TScriptParser.Finish(N: TAst): TAst;
begin
  N.ToPos := LastEnd;
  Result := N;
end;

procedure TScriptParser.Add(N, Child: TAst);
begin
  SetLength(N.Kids, Length(N.Kids) + 1);
  N.Kids[High(N.Kids)] := Child;
end;

procedure TScriptParser.AddName(N: TAst; const S: AnsiString);
begin
  SetLength(N.Names, Length(N.Names) + 1);
  N.Names[High(N.Names)] := S;
end;

function TScriptParser.ParseWhole: TAst;
begin
  if TK = tkEnd then Exit(Finish(Node(akNull)));
  Result := ParseExpr;
  if TK <> tkEnd then Fail('Unexpected "' + Near + '"');
end;

function TScriptParser.ParseHandler: TAst;
var
  B, S: TAst;
begin
  if IsWord('procedure') or IsWord('function') or LooksLikeLambda then
  begin
    Result := ParseWhole;
    Exit;
  end;
  // Statements without a function around them: onClick={n := n + 1}
  Result := Node(akLambda);
  Result.Flag := True;
  B := Node(akBlock);
  while TK <> tkEnd do
  begin
    if TakeOp(';') then Continue;
    S := ParseStatement;
    Add(B, S);
    if (TK <> tkEnd) and not IsOp(';') then Fail('Expected ; before "' + Near + '"');
  end;
  Add(Result, Finish(B));
  Finish(Result);
end;

{ Whether what comes next is x => or (a, b) => }
function TScriptParser.LooksLikeLambda: Boolean;
var
  P: SizeInt;
  L, Depth: Integer;
begin
  Result := False;
  L := 0;
  if (TK = tkIdent) then
  begin
    P := TEnd;
    SkipBlank(P, L);
    if (TL = 'async') and (P <= Length(Src)) and (Src[P] in ['(', 'a'..'z', 'A'..'Z', '_']) and (Copy(Src, P, 2) <> '=>') then
    begin
      if Src[P] <> '(' then Exit(True);
    end
    else
      Exit(Copy(Src, P, 2) = '=>');
  end
  else if IsOp('(') then
    P := TStart
  else
    Exit;
  Depth := 0;
  while P <= Length(Src) do
  begin
    case Src[P] of
      '(': Inc(Depth);
      ')':
        begin
          Dec(Depth);
          if Depth = 0 then
          begin
            Inc(P);
            SkipBlank(P, L);
            Exit(Copy(Src, P, 2) = '=>');
          end;
        end;
      'a'..'z', 'A'..'Z', '0'..'9', '_', ',', ' ', #9, #10, #13, ':': ;
    else
      Exit; // parameters are only names
    end;
    Inc(P);
  end;
end;

procedure TScriptParser.ParseParams(N: TAst; const CloseOp: AnsiString);
begin
  while not IsOp(CloseOp) do
  begin
    if TakeOp(',') or TakeOp(';') then Continue;
    if IsWord('const') or IsWord('var') then Next;
    if TK <> tkIdent then Fail('Expected the name of a parameter');
    AddName(N, TS);
    Next;
    if TakeOp(':') then
      while not (IsOp(CloseOp) or IsOp(',') or IsOp(';') or (TK = tkEnd)) do Next;
  end;
  Next;
end;

function TScriptParser.ParseLambda: TAst;
begin
  Result := Node(akLambda);
  if IsWord('async') then
  begin
    Next;
    if IsOp('=>') then
    begin
      AddName(Result, 'async');
      Next;
      Add(Result, ParseExpr);
      Exit(Finish(Result));
    end;
  end;
  if TakeOp('(') then ParseParams(Result, ')')
  else
  begin
    AddName(Result, TS);
    Next;
  end;
  NeedOp('=>');
  if IsOp('{') or IsWord('begin') or IsWord('try') then
  begin
    Result.Flag := True;
    Add(Result, ParseStatement);
  end
  else
  begin
    Add(Result, ParseExpr);
    // onClick={() => n := n + 1}
    if IsOp(':=') or IsOp('+=') or IsOp('-=') then
    begin
      Result.Flag := True;
      Result.Kids[0] := Node(akAssign, TS);
      Result.Kids[0].Kids := nil;
      Fail('Put the assignment between begin and end: () => begin x := 1; end');
    end;
  end;
  Finish(Result);
end;

function TScriptParser.ParseProcedure: TAst;
var
  Block: TAst;
begin
  Result := Node(akLambda);
  Result.Flag := True;
  if IsWord('function') then Result.Op := 'function';
  Next;
  if TakeOp('(') then ParseParams(Result, ')');
  if TakeOp(':') then Next; // the type of what it gives
  TakeOp(';');
  Block := Node(akBlock);
  while IsWord('var') do Add(Block, ParseVar);
  if not IsWord('begin') then Fail('Expected begin');
  Add(Block, ParseStatement);
  Add(Result, Finish(Block));
  Finish(Result);
end;

function TScriptParser.ParseExpr: TAst;
begin
  if IsWord('procedure') or IsWord('function') then Exit(ParseProcedure);
  if LooksLikeLambda then Exit(ParseLambda);
  Result := ParseCond;
end;

function TScriptParser.ParseCond: TAst;
var
  C: TAst;
begin
  if IsWord('if') then
  begin
    Result := Node(akCond);
    Next;
    Add(Result, ParseExpr);
    NeedWord('then');
    Add(Result, ParseExpr);
    if TakeWord('else') then Add(Result, ParseExpr)
    else Add(Result, Finish(Node(akNull)));
    Exit(Finish(Result));
  end;
  C := ParseNullish;
  if not IsOp('?') then Exit(C);
  Result := Node(akCond);
  Result.FromPos := C.FromPos;
  Next;
  Add(Result, C);
  Add(Result, ParseExpr);
  NeedOp(':');
  Add(Result, ParseExpr);
  Finish(Result);
end;

function TScriptParser.ParseNullish: TAst;
var
  B: TAst;
begin
  Result := ParseOrOr;
  while IsOp('??') do
  begin
    B := Node(akBin, '??');
    B.FromPos := Result.FromPos;
    Next;
    Add(B, Result);
    Add(B, ParseOrOr);
    Result := Finish(B);
  end;
end;

function TScriptParser.ParseOrOr: TAst;
var
  B: TAst;
begin
  Result := ParseAndAnd;
  while IsOp('||') do
  begin
    B := Node(akBin, 'or');
    B.FromPos := Result.FromPos;
    Next;
    Add(B, Result);
    Add(B, ParseAndAnd);
    Result := Finish(B);
  end;
end;

function TScriptParser.ParseAndAnd: TAst;
var
  B: TAst;
begin
  Result := ParseRelation;
  while IsOp('&&') do
  begin
    B := Node(akBin, 'and');
    B.FromPos := Result.FromPos;
    Next;
    Add(B, Result);
    Add(B, ParseRelation);
    Result := Finish(B);
  end;
end;

function TScriptParser.ParseRelation: TAst;
var
  B: TAst;
  O: AnsiString;

  { a and b > 0 is (a and b) > 0 to Pascal, and hardly ever meant }
  procedure Unclear(X: TAst);
  begin
    if X.Flag then Exit;
    if (X.Kind = akBin) and ((X.Op = 'and') or (X.Op = 'or') or (X.Op = 'xor')) then
      Fail('Brackets are missing: Pascal takes ' + X.Op + ' before ' + O + ', so write a ' + X.Op + ' (b ' + O + ' c)');
    if (X.Kind = akNot) and (X = Result) then Fail('Brackets are missing: Pascal takes not before ' + O + ', so write not (a ' + O + ' b)');
  end;

begin
  Result := ParseSum;
  while (TK = tkOp) or IsWord('in') do
  begin
    O := TS;
    if (O = '==') or (O = '===') then O := '='
    else if (O = '!=') or (O = '!==') then O := '<>'
    else if TK = tkIdent then O := 'in'
    else if (O <> '=') and (O <> '<>') and (O <> '<') and (O <> '>') and (O <> '<=') and (O <> '>=') then Exit;
    B := Node(akBin, O);
    B.FromPos := Result.FromPos;
    Unclear(Result);
    Next;
    Add(B, Result);
    Add(B, ParseSum);
    Unclear(B.Kids[1]);
    Result := Finish(B);
  end;
end;

function TScriptParser.ParseSum: TAst;
var
  B: TAst;
begin
  Result := ParseTerm;
  while IsOp('+') or IsOp('-') or IsWord('or') or IsWord('xor') do
  begin
    B := Node(akBin, LowerCase(TS));
    B.FromPos := Result.FromPos;
    Next;
    Add(B, Result);
    Add(B, ParseTerm);
    Result := Finish(B);
  end;
end;

function TScriptParser.ParseTerm: TAst;
var
  B: TAst;
  O: AnsiString;
begin
  Result := ParseUnary;
  while IsOp('*') or IsOp('/') or IsOp('%') or IsWord('div') or IsWord('mod') or IsWord('and') or IsWord('shl') or IsWord('shr') do
  begin
    O := LowerCase(TS);
    if O = '%' then O := 'mod';
    if (O = 'shl') or (O = 'shr') then Fail(O + ' isn''t available here');
    B := Node(akBin, O);
    B.FromPos := Result.FromPos;
    Next;
    Add(B, Result);
    Add(B, ParseUnary);
    Result := Finish(B);
  end;
end;

function TScriptParser.ParseUnary: TAst;
begin
  if IsWord('not') or IsOp('!') then
  begin
    Result := Node(akNot);
    Next;
    Add(Result, ParseUnary());
    Exit(Finish(Result));
  end;
  if IsOp('-') then
  begin
    Result := Node(akNeg);
    Next;
    Add(Result, ParseUnary());
    Exit(Finish(Result));
  end;
  if IsOp('+') then
  begin
    Next;
    Exit(ParseUnary());
  end;
  if IsWord('await') then
  begin
    Next; // a function of the server is waited for anyway
    Result := ParseUnary();
    if Result.Kind = akCall then Result.Op := 'await';
    Exit;
  end;
  Result := ParsePostfix;
end;

function TScriptParser.ParsePostfix: TAst;
var
  N: TAst;
begin
  Result := ParsePrimary();
  while True do
  begin
    if IsOp('.') or IsOp('?.') then
    begin
      N := Node(akMember);
      N.FromPos := Result.FromPos;
      N.Flag := IsOp('?.');
      Next;
      if N.Flag and IsOp('[') then
      begin
        // a?.['x']: reading into nothing gives nothing anyway
        Continue;
      end;
      if TK <> tkIdent then Fail('Expected a name after the dot');
      N.Op := TS;
      Next;
      Add(N, Result);
      Result := Finish(N);
    end
    else if IsOp('[') then
    begin
      N := Node(akIndex);
      N.FromPos := Result.FromPos;
      Next;
      Add(N, Result);
      Add(N, ParseExpr);
      if TakeOp(',') then Fail('Use a[i][j] for a value inside a value');
      NeedOp(']');
      Result := Finish(N);
    end
    else if IsOp('(') then
    begin
      N := Node(akCall);
      N.FromPos := Result.FromPos;
      Next;
      Add(N, Result);
      while not IsOp(')') do
      begin
        Add(N, ParseExpr);
        if not TakeOp(',') then Break;
      end;
      NeedOp(')');
      Result := Finish(N);
      if N.Kids[0].IsName('stringreplace') and (Length(N.Kids) = 5) and (N.Kids[4].Kind = akArr) then ReplaceFlags(N.Kids[4]);
    end
    else
      Exit;
  end;
end;

{ [rfReplaceAll] as a text, which both sides can have: see lyn_builtins }
procedure TScriptParser.ReplaceFlags(A: TAst);
var
  I: SizeInt;
  How: AnsiString;
begin
  How := '';
  for I := 0 to High(A.Kids) do
    if (A.Kids[I] <> nil) and A.Kids[I].IsName('rfreplaceall') then How := How + 'all '
    else if (A.Kids[I] <> nil) and A.Kids[I].IsName('rfignorecase') then How := How + 'case '
    else Fail('StringReplace takes [rfReplaceAll, rfIgnoreCase]');
  A.Kind := akStr;
  A.Op := Trim(How);
  A.Kids := nil;
end;

function TScriptParser.ParsePrimary: TAst;
var
  P: SizeInt;
  L, C: Integer;
begin
  case TK of
    tkEnd: Fail('Something is missing at the end');
    tkNum:
      begin
        Result := Node(akNum, TS);
        Next;
        Exit(Finish(Result));
      end;
    tkStr:
      begin
        Result := Node(akStr, TS);
        Next;
        Exit(Finish(Result));
      end;
    tkIdent:
      begin
        if (TL = 'true') or (TL = 'false') then Result := Node(akBool, TL)
        else if (TL = 'nil') or (TL = 'null') or (TL = 'undefined') then Result := Node(akNull, TL)
        else if (TL = 'then') or (TL = 'else') or (TL = 'begin') or (TL = 'end') or (TL = 'do') or (TL = 'of') then
          Fail('Unexpected ' + TS)
        else if (TL = 'case') or (TL = 'while') or (TL = 'repeat') or (TL = 'for') then
          Fail(TS + ' is a statement and gives no value: use if ... then ... else, or map() and filter()')
        else if TL = 'typeof' then Fail(TS + ' isn''t available here')
        else if TL = 'new' then
        begin
          // new FormData(): the call that follows, with the word before it
          Next;
          if TK <> tkIdent then Fail('Expected a name after new');
          Result := Node(akCall, 'new');
          Add(Result, Node(akIdent, TS));
          Next;
          Finish(Result.Kids[0]);
          if TakeOp('(') then
          begin
            while not IsOp(')') do
            begin
              Add(Result, ParseExpr);
              if not TakeOp(',') then Break;
            end;
            NeedOp(')');
          end;
          Exit(Finish(Result));
        end
        else Result := Node(akIdent, TS);
        Next;
        Exit(Finish(Result));
      end;
  else
    if IsOp('(') then
    begin
      Next;
      Result := ParseExpr;
      NeedOp(')');
      if Result.Kind in [akBin, akNot] then Result.Flag := True; // it is in brackets
      Exit;
    end;
    if IsOp('[') then Exit(ParseArray);
    if IsOp('{') then Exit(ParseMap);
    if (TS = '<') or (TS = '<>') then
      if (TS = '<>') or ((TStart < Length(Src)) and (Src[TStart + 1] in ['a'..'z', 'A'..'Z'])) then
      begin
        Result := Node(akJsx);
        P := TStart;
        L := TLine;
        C := 1;
        Result.Jsx := JsxParseElement(Src, FileName, P, L, C);
        SetLength(FJsx, Length(FJsx) + 1);
        FJsx[High(FJsx)] := Result.Jsx;
        TEnd := P;
        TLine := L;
        Next;
        Exit(Finish(Result));
      end;
    if IsOp('@') then Fail('The address of a function (@) isn''t available here');
    if IsOp('...') then Fail('Use concat() or merge() instead of ...');
    Fail('Unexpected "' + Near + '"');
  end;
  Result := nil;
end;

function TScriptParser.ParseArray: TAst;
begin
  Result := Node(akArr);
  Next;
  while not IsOp(']') do
  begin
    Add(Result, ParseExpr);
    if not TakeOp(',') then Break;
  end;
  NeedOp(']');
  Finish(Result);
end;

function TScriptParser.ParseMap: TAst;
var
  K: TAst;
begin
  Result := Node(akObj);
  Next;
  while not IsOp('}') do
  begin
    if TK in [tkIdent, tkStr, tkNum] then
    begin
      AddName(Result, TS);
      Add(Result, nil);
      K := Node(akIdent, TS);
      if TK = tkIdent then
      begin
        Next;
        Finish(K);
        if IsOp(',') or IsOp('}') then
        begin
          Add(Result, K); // { id } is { id: id }
          if not TakeOp(',') then Break;
          Continue;
        end;
      end
      else
        Next;
    end
    else if TakeOp('[') then
    begin
      AddName(Result, '');
      Add(Result, ParseExpr);
      NeedOp(']');
    end
    else
      Fail('Expected a key before "' + Near + '"');
    NeedOp(':');
    Add(Result, ParseExpr);
    if not TakeOp(',') then Break;
  end;
  NeedOp('}');
  Finish(Result);
end;

{ ---- statements ---- }

function TScriptParser.ParseBlockBody(const Enders: array of AnsiString): TAst;

  function AtEnder: Boolean;
  var
    I: Integer;
  begin
    for I := 0 to High(Enders) do
      if IsWord(Enders[I]) or IsOp(Enders[I]) then Exit(True);
    Result := False;
  end;

begin
  Result := Node(akBlock);
  while not AtEnder do
  begin
    if TK = tkEnd then Fail('Expected ' + Enders[0]);
    if TakeOp(';') then Continue;
    if IsWord('end') then Fail('Expected ' + Enders[0] + ' before "end"');
    Add(Result, ParseStatement);
    if not AtEnder and not IsOp(';') then
    begin
      // As in JavaScript, a block needs no ; behind it
      if (LastEnd > 1) and ((Src[LastEnd - 1] = '}') or (LowerCase(Copy(Src, LastEnd - 3, 3)) = 'end')) then Continue;
      Fail('Expected ; before "' + Near + '"');
    end;
  end;
  Finish(Result);
end;

function TScriptParser.ParseVar: TAst;

  { Whether behind the ; stands another "name: type" of the same var section; takes the ; then }
  function MoreNames: Boolean;
  var
    P: SizeInt;
    L: Integer;
  begin
    Result := False;
    if not IsOp(';') then Exit;
    P := TEnd;
    L := 0;
    SkipBlank(P, L);
    if (P > Length(Src)) or not (Src[P] in ['a'..'z', 'A'..'Z', '_']) then Exit;
    while (P <= Length(Src)) and (Src[P] in ['a'..'z', 'A'..'Z', '0'..'9', '_']) do Inc(P);
    SkipBlank(P, L);
    Result := (P < Length(Src)) and ((Src[P] = ',') or ((Src[P] = ':') and (Src[P + 1] <> '=')));
    if Result then Next;
  end;

var
  V: TAst;
  First, I: SizeInt;
  T: AnsiString;
begin
  Result := Node(akBlock, 'vars'); // no block of its own in JavaScript
  Next;
  repeat
    First := Length(Result.Kids);
    repeat
      if TK <> tkIdent then Fail('Expected a name');
      V := Node(akVar);
      AddName(V, TS);
      Next;
      Add(V, nil);
      Add(Result, Finish(V));
    until not TakeOp(',');
    T := '';
    if TakeOp(':') then
      while not (IsOp(':=') or IsOp('=') or IsOp(';') or (TK = tkEnd)) do
      begin
        T := T + TS;
        Next;
      end;
    for I := First to High(Result.Kids) do Result.Kids[I].Op := T;
    if IsOp(':=') or IsOp('=') then
    begin
      if High(Result.Kids) > First then Fail('One name for one value');
      Next;
      Result.Kids[First].Kids[0] := ParseExpr;
    end;
    // more lines of a var section: var a: Integer; b: AnsiString; begin
  until not MoreNames;
  Finish(Result);
end;

function TScriptParser.ParseTry: TAst;
var
  H: TAst;
begin
  Result := Node(akTry);
  Next;
  if IsOp('{') or IsWord('begin') then
  begin
    // try begin ... end catch (err) begin ... end
    Add(Result, ParseStatement);
    if not (IsWord('catch') or IsWord('finally')) then
    begin
      TakeOp(';');
      Result.Kids[0] := Finish(Result.Kids[0]);
    end;
  end
  else
    Add(Result, ParseBlockBody(['except', 'finally', 'catch']));
  Add(Result, nil);
  Add(Result, nil);
  if TakeWord('catch') then
  begin
    if TakeOp('(') then
    begin
      AddName(Result, TS);
      Next;
      NeedOp(')');
    end;
    Result.Kids[1] := ParseStatement;
    if TakeWord('finally') then Result.Kids[2] := ParseStatement;
    Exit(Finish(Result));
  end;
  if TakeWord('except') then
  begin
    H := Node(akBlock);
    if IsWord('on') then
    begin
      Next;
      AddName(Result, TS);
      Next;
      if TakeOp(':') then Next;
      NeedWord('do');
      Add(H, ParseStatement);
      TakeOp(';');
      if IsWord('on') or IsWord('else') then Fail('Only one "on" is available here');
      NeedWord('end');
      Result.Kids[1] := Finish(H);
    end
    else
    begin
      Result.Kids[1] := ParseBlockBody(['end']);
      Next;
    end;
    Exit(Finish(Result));
  end;
  if TakeWord('finally') then
  begin
    if IsOp('{') then Result.Kids[2] := ParseStatement
    else
    begin
      Result.Kids[2] := ParseBlockBody(['end']);
      Next;
    end;
    Exit(Finish(Result));
  end;
  Fail('Expected except or finally');
end;

function TScriptParser.ParseCase: TAst;
var
  Item, Vals: TAst;
begin
  // Kids: the value, then pairs of (akArr of values or nil for else, statement)
  Result := Node(akCase);
  Next;
  Add(Result, ParseExpr);
  NeedWord('of');
  while not IsWord('end') do
  begin
    if TakeWord('else') then
    begin
      Add(Result, nil);
      Add(Result, ParseBlockBody(['end']));
      Break;
    end;
    Vals := Node(akArr);
    repeat
      Item := ParseSum;
      if IsOp('..') then Fail('Ranges in case aren''t available here: use if');
      Add(Vals, Item);
    until not TakeOp(',');
    NeedOp(':');
    Add(Result, Finish(Vals));
    Add(Result, ParseStatement);
    TakeOp(';');
  end;
  NeedWord('end');
  Finish(Result);
end;

function TScriptParser.ParseStatement: TAst;
var
  E: TAst;
begin
  if IsWord('begin') then
  begin
    Next;
    Result := ParseBlockBody(['end']);
    Next;
    Exit(Finish(Result));
  end;
  if IsOp('{') then
  begin
    Next;
    Result := ParseBlockBody(['}']);
    Next;
    Exit(Finish(Result));
  end;
  if IsWord('if') then
  begin
    Result := Node(akIf);
    Next;
    Add(Result, ParseExpr);
    if not TakeWord('then') then
      if not (IsOp('{') or IsWord('begin')) then NeedWord('then');
    if IsWord('else') then Add(Result, Finish(Node(akBlock))) else Add(Result, ParseStatement());
    if TakeWord('else') then
    begin
      if IsOp(';') or IsWord('end') then Add(Result, Finish(Node(akBlock))) else Add(Result, ParseStatement());
    end;
    Exit(Finish(Result));
  end;
  if IsWord('let') or IsWord('const') or IsWord('var') then Exit(ParseVar);
  if IsWord('try') then Exit(ParseTry);
  if IsWord('case') then Exit(ParseCase);
  if IsWord('while') then
  begin
    Result := Node(akWhile);
    Next;
    Add(Result, ParseExpr);
    NeedWord('do');
    Add(Result, ParseStatement());
    Exit(Finish(Result));
  end;
  if IsWord('repeat') then
  begin
    Result := Node(akRepeat);
    Next;
    Add(Result, ParseBlockBody(['until']));
    Next;
    Add(Result, ParseExpr);
    Exit(Finish(Result));
  end;
  if IsWord('for') then
  begin
    Result := Node(akFor);
    Next;
    if IsWord('var') then Next;
    AddName(Result, TS);
    Next;
    if TakeWord('in') then
    begin
      Result.Kind := akForIn;
      Add(Result, ParseExpr);
    end
    else
    begin
      NeedOp(':=');
      Add(Result, ParseExpr);
      Result.Flag := IsWord('downto');
      if not Result.Flag and not IsWord('to') then NeedWord('to');
      Next;
      Add(Result, ParseExpr);
    end;
    NeedWord('do');
    Add(Result, ParseStatement());
    Exit(Finish(Result));
  end;
  if IsWord('exit') or IsWord('return') then
  begin
    Result := Node(akExit);
    Next;
    if not (IsOp(';') or IsWord('end') or IsOp('}') or IsWord('else') or (TK = tkEnd)) then Add(Result, ParseExpr);
    Exit(Finish(Result));
  end;
  if IsWord('break') then begin Result := Node(akBreak); Next; Exit(Finish(Result)); end;
  if IsWord('continue') then begin Result := Node(akContinue); Next; Exit(Finish(Result)); end;
  if IsWord('raise') or IsWord('with') or IsWord('goto') or IsWord('asm') then Fail(TS + ' isn''t available here');

  E := ParseExpr;
  if IsOp(':=') or IsOp('+=') or IsOp('-=') or IsOp('*=') or IsOp('/=') then
  begin
    if not (E.Kind in [akIdent, akIndex, akMember]) then Fail('Only a variable can get a value');
    Result := Node(akAssign, TS);
    Result.FromPos := E.FromPos;
    Next;
    Add(Result, E);
    Add(Result, ParseExpr);
    Exit(Finish(Result));
  end;
  if (E.Kind = akBin) and (E.Op = '=') then Fail('Use := to give a variable a value; = compares');
  Result := Node(akExpr);
  Result.FromPos := E.FromPos;
  Result.Line := E.Line;
  Add(Result, E);
  Finish(Result);
end;

{ ---- names ---- }

procedure JsxNames(J: PJsxNode; const FileName: AnsiString; var Names: TStringArray);
var
  I: SizeInt;
  P: TScriptParser;

  procedure FromText(const T: AnsiString; Handler: Boolean; L: Integer);
  begin
    P := TScriptParser.Create(T, FileName, L);
    try
      if Handler then LynCollectNames(P.ParseHandler, Names) else LynCollectNames(P.ParseWhole, Names);
    finally
      P.Free;
    end;
  end;

begin
  if J = nil then Exit;
  if J^.Kind = jnExpr then FromText(J^.TextOrExpr, False, J^.Line);
  if J^.IsComponent then LynAddTo(Names, LowerCase(J^.Tag));
  for I := 0 to High(J^.Attrs) do
    if J^.Attrs[I].Kind = jakExpr then
      FromText(J^.Attrs[I].Value, (Length(J^.Attrs[I].Name) > 2) and (Copy(J^.Attrs[I].Name, 1, 2) = 'on') and (J^.Attrs[I].Name[3] in ['A'..'Z']), J^.Attrs[I].Line);
  for I := 0 to High(J^.Children) do JsxNames(J^.Children[I], FileName, Names);
end;

procedure LynCollectNames(N: TAst; var Names: TStringArray);
var
  I: SizeInt;
  Inner: TStringArray;
  J: SizeInt;
  Own: Boolean;
begin
  if N = nil then Exit;
  case N.Kind of
    akIdent: LynAddTo(Names, LowerCase(N.Op));
    akJsx: JsxNames(N.Jsx, '', Names);
    akLambda:
      begin
        Inner := nil;
        for I := 0 to High(N.Kids) do LynCollectNames(N.Kids[I], Inner);
        for I := 0 to High(Inner) do
        begin
          Own := False;
          for J := 0 to High(N.Names) do Own := Own or (LowerCase(N.Names[J]) = Inner[I]);
          if not Own then LynAddTo(Names, Inner[I]);
        end;
        Exit;
      end;
    akFor, akForIn: LynAddTo(Names, LowerCase(N.Names[0]));
  end;
  for I := 0 to High(N.Kids) do LynCollectNames(N.Kids[I], Names);
end;

{ ---- a declaration's body ---- }

constructor TLynBody.Create;
begin
  inherited Create;
  Parsers := TFPObjectList.Create(True);
end;

destructor TLynBody.Destroy;
begin
  Parsers.Free;
  inherited Destroy;
end;

function TLynBody.VarType(const Name: AnsiString): AnsiString;
var
  I: SizeInt;
begin
  Result := '';
  for I := 0 to High(Vars) do
    if LowerCase(Vars[I].Name) = LowerCase(Name) then Exit(LowerCase(Vars[I].TypeName));
end;

function TLynBody.VarName(const Name: AnsiString): AnsiString;
var
  I: SizeInt;
begin
  Result := Name;
  for I := 0 to High(Vars) do
    if LowerCase(Vars[I].Name) = LowerCase(Name) then Exit(Vars[I].Name);
end;

procedure CollectAssigns(N: TAst; var S: TBodyStmt);
var
  I: SizeInt;
  T: TAst;
begin
  if (N = nil) or (N.Kind = akLambda) then Exit;
  if N.Kind = akExit then S.HasResult := True;
  if N.Kind in [akFor, akForIn] then LynAddTo(S.Assigns, LowerCase(N.Names[0]));
  if N.Kind = akAssign then
  begin
    T := N.Kids[0];
    while T.Kind in [akIndex, akMember] do T := T.Kids[0];
    if T.Kind = akIdent then LynAddTo(S.Assigns, LowerCase(T.Op));
    if T.IsName('result') then S.HasResult := True;
  end;
  if (N.Kind = akCall) and (N.Kids[0].Kind = akIdent) and (Length(N.Kids) > 1) and (N.Kids[1].Kind = akIdent) and
     ((LowerCase(N.Kids[0].Op) = 'inc') or (LowerCase(N.Kids[0].Op) = 'dec')) then
    LynAddTo(S.Assigns, LowerCase(N.Kids[1].Op));
  // items.Push(x) changes items
  if (N.Kind = akCall) and (N.Kids[0].Kind = akMember) and (N.Kids[0].Kids[0].Kind = akIdent) and
     ((LowerCase(N.Kids[0].Op) = 'push') or (LowerCase(N.Kids[0].Op) = 'del')) then
    LynAddTo(S.Assigns, LowerCase(N.Kids[0].Kids[0].Op));
  for I := 0 to High(N.Kids) do CollectAssigns(N.Kids[I], S);
end;

function LynAssignsOf(A: TAst): TStringArray;
var
  S: TBodyStmt;
begin
  S := Default(TBodyStmt);
  CollectAssigns(A, S);
  Result := S.Assigns;
end;

function LynNamesIn(A: TAst): TStringArray;

  procedure Look(N: TAst);
  var
    I: SizeInt;
    Name: AnsiString;
  begin
    if N = nil then Exit;
    if N.Kind in [akVar, akLambda, akFor, akForIn, akTry] then
      for Name in N.Names do LynAddTo(Result, LowerCase(Name));
    if N.Kind = akTry then LynAddTo(Result, 'err'); // (its name when it has none)
    for Name in LynAssignsOf(N) do LynAddTo(Result, Name);
    for I := 0 to High(N.Kids) do Look(N.Kids[I]);
  end;

begin
  Result := nil;
  Look(A);
end;

procedure LynSetOften(A: TAst; out Loose, Often: TStringArray);
var
  Once: TStringArray;

  procedure One(const Name: AnsiString; Inside: Boolean);
  begin
    if LynInList(Once, Name) then LynAddTo(Often, Name) else LynAddTo(Once, Name);
    if Inside then LynAddTo(Loose, Name);
  end;

  procedure Look(N: TAst; Inside: Boolean);
  var
    I: SizeInt;
    Name: AnsiString;
  begin
    if N = nil then Exit;
    case N.Kind of
      akLambda: Inside := True;
      akVar: One(LowerCase(N.Names[0]), Inside);
      akFor, akForIn: begin One(LowerCase(N.Names[0]), Inside); LynAddTo(Often, LowerCase(N.Names[0])); end;
      akAssign, akCall: for Name in LynAssignsOf(N) do One(Name, Inside);
    end;
    for I := 0 to High(N.Kids) do Look(N.Kids[I], Inside);
  end;

begin
  Once := nil;
  Loose := nil;
  Often := nil;
  Look(A, False);
end;

{ The end of the statement at the parser's place: behind its ; or at the end of the body }
procedure SkipStatement(P: TScriptParser; var S: TBodyStmt);
var
  Depth: Integer;
  Name: AnsiString;
begin
  Depth := 0;
  while not P.AtEnd do
  begin
    if P.OnIdent then
    begin
      Name := P.Word;
      if (Name = 'begin') or (Name = 'case') or (Name = 'try') or (Name = 'repeat') or (Name = 'record') then Inc(Depth)
      else if (Name = 'end') or (Name = 'until') then
      begin
        if Depth = 0 then Exit;
        Dec(Depth);
      end
      else if (Name = 'exit') or (Name = 'result') then S.HasResult := True;
      LynAddTo(S.Reads, Name);
      P.Skip;
      if P.OnOp(':=') then LynAddTo(S.Assigns, Name);
      Continue;
    end;
    if P.OnOp('(') or P.OnOp('[') then Inc(Depth)
    else if P.OnOp(')') or P.OnOp(']') then Dec(Depth)
    else if P.OnOp(';') and (Depth <= 0) then Exit;
    P.Skip;
  end;
end;

function LynParseBody(const Decl: TLynDecl; const FileName: AnsiString): TLynBody;
var
  P, Q: TScriptParser;
  S: TBodyStmt;
  N, From, Nested, Blocks, First, I: SizeInt;
  Section, W, T: AnsiString;
  Line: Integer;
  Text: AnsiString;

  { Pascal's comments are blanks here: in a body, unlike in markup, braces hold no value. Texts and markup stay. }
  function WithoutComments(const A: AnsiString): AnsiString;
  var
    K, J: SizeInt;
    Prev: Char;
    Sp: SizeInt;
    L, C: Integer;
    El: PJsxNode;
  begin
    Result := A;
    K := 1;
    Prev := #0;
    while K <= Length(Result) do
    begin
      case Result[K] of
        '''':
          begin
            Inc(K);
            while (K <= Length(Result)) and (Result[K] <> '''') and (Result[K] <> #10) do Inc(K);
            Prev := '''';
          end;
        '{':
          begin
            J := K;
            while (J <= Length(Result)) and (Result[J] <> '}') do
            begin
              if Result[J] <> #10 then Result[J] := ' ';
              Inc(J);
            end;
            if J <= Length(Result) then Result[J] := ' ';
            K := J;
          end;
        '/':
          if (K < Length(Result)) and (Result[K + 1] = '/') then
            while (K <= Length(Result)) and (Result[K] <> #10) do begin Result[K] := ' '; Inc(K); end;
        '<':
          // Markup: its braces aren't comments
          if (K < Length(Result)) and (Result[K + 1] in ['a'..'z', 'A'..'Z', '>']) and (Prev in ['(', ',', '=', 'n', 'e']) then
          begin
            Sp := K;
            L := 1;
            C := 1;
            El := nil;
            try
              El := JsxParseElement(Result, FileName, Sp, L, C);
              K := Sp - 1;
              Prev := ')';
            except
              on ELynCompileError do ; // a < b
            end;
            JsxFreeNode(El);
          end;
      end;
      if (K <= Length(Result)) and not (Result[K] in [' ', #9, #10, #13]) then Prev := Result[K];
      Inc(K);
    end;
  end;

begin
  Result := TLynBody.Create;
  try
    Text := WithoutComments(Decl.RawBody);
    P := TScriptParser.Create(Text, FileName, Decl.Line);
    Result.Parsers.Add(P);
    // the header, up to its ;
    N := 0;
    while not P.AtEnd do
    begin
      if P.OnOp('(') then Inc(N) else if P.OnOp(')') then Dec(N);
      if P.OnOp(';') and (N = 0) then Break;
      P.Skip;
    end;
    P.Skip;
    // var, const and functions of its own, up to begin
    Section := '';
    Nested := 0;
    Blocks := 0;
    while not P.AtEnd do
    begin
      W := P.Word;
      if (Nested = 0) and P.OnWord('begin') then Break;
      if (Blocks = 0) and (P.OnWord('function') or P.OnWord('procedure')) then begin Inc(Nested); P.Skip; Continue; end;
      if Nested > 0 then
      begin
        if P.OnIdent then
        begin
          if (W = 'begin') or (W = 'case') or (W = 'try') then Inc(Blocks)
          else if W = 'end' then
          begin
            Dec(Blocks);
            if Blocks = 0 then Dec(Nested);
          end;
        end;
        P.Skip;
        Continue;
      end;
      if P.OnWord('var') or P.OnWord('const') or P.OnWord('type') then begin Section := W; P.Skip; Continue; end;
      if (Section = 'var') and P.OnIdent then
      begin
        First := Length(Result.Vars);
        repeat
          if P.OnOp(',') then P.Skip;
          SetLength(Result.Vars, Length(Result.Vars) + 1);
          Result.Vars[High(Result.Vars)].Name := P.TokenText;
          P.Skip;
        until not P.OnOp(',');
        T := '';
        if P.OnOp(':') then P.Skip;
        while not (P.OnOp(';') or P.AtEnd) do begin T := T + P.TokenText; P.Skip; end;
        for I := First to High(Result.Vars) do Result.Vars[I].TypeName := T;
      end;
      P.Skip;
    end;
    Result.BeginPos := P.TokenStart;
    if P.AtEnd then Exit;
    P.Skip;
    while not P.AtEnd and not P.OnWord('end') do
    begin
      if P.OnOp(';') then begin P.Skip; Continue; end;
      S := Default(TBodyStmt);
      From := P.TokenStart;
      Line := P.TokenLine;
      S.Line := Line;
      Q := TScriptParser.Create(Text, FileName, Line, From);
      Result.Parsers.Add(Q);
      try
        S.Ast := Q.ParseStatement;
        if not (Q.OnOp(';') or Q.OnWord('end') or Q.AtEnd) then Q.Fail('Unexpected "' + Q.TokenText + '"');
        CollectAssigns(S.Ast, S);
        LynCollectNames(S.Ast, S.Reads);
        P := Q;
      except
        on E: ELynCompileError do
        begin
          S := Default(TBodyStmt);
          S.Line := Line;
          S.Why := E.Message;
          S.WhyLine := E.Line;
          SkipStatement(P, S);
          S.Text := Copy(Text, From, P.TokenStart - From);
        end;
      end;
      SetLength(Result.Stmts, Length(Result.Stmts) + 1);
      Result.Stmts[High(Result.Stmts)] := S;
    end;
  except
    Result.Free;
    raise;
  end;
end;

end.
