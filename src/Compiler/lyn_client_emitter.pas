unit lyn_client_emitter;

{$mode objfpc}{$H+}

{ Compiles a component's markup: into the Pascal that draws it on the server and into the JavaScript that keeps it
  up to date in the browser. Both are written from the same tree (lyn_script), side by side, so that they agree.

  A component is interactive when it has state (state(), context(), live(), call()) or a handler. Of its markup only
  what depends on state is known to the browser: a text, an attribute, or a block, markup that the browser draws
  again (a condition, a list, a component whose props change). Everything else is the server's HTML and stays.

  Values that don't depend on state are worked out by the server and sent with the page (hoisted): of user['name'],
  the browser gets the name, never the user.

  A component inside a block is drawn by the browser, in a form of its own (BrowserForm): then everything in it
  must be computable there, from its props and its state. }

interface

uses
  SysUtils, Classes, contnrs, StrUtils, lyn_types, lyn_jsx_parser, lyn_script, lyn_bdd, lyn_source_map, lyn_value_params;

type
  TBooleanArray = array of Boolean;

  TReactiveVar = record
    Name: AnsiString;         // as declared
    Kind: AnsiString;         // 'state', 'context', 'live', 'call'
    Key: AnsiString;          // context(): its key
    Ast: TAst;                // the call
    Line: Integer;
  end;
  TReactiveVarArray = array of TReactiveVar;

  { What a piece of the browser's code needs on its page }
  TLynNeeds = record
    Builtins: TStringArray;   // of runtime/pascal.js
    Rpcs: TStringArray;
    Assets: TStringArray;     // other pieces: comp:Name (a component's browser form), fn:name (a function)
    Blocks, Components, Context, Live, Call, Server, Nav: Boolean; // modules of runtime/
  end;

  TProjDecl = class
  public
    Decl: TLynDecl;
    FileName: AnsiString;
    Source: AnsiString;       // the file's
    Known: Boolean;           // only its name is known (no source): a server function from elsewhere
    Failure: AnsiString;      // why its body couldn't be read
    FailureLine: Integer;
    Parsers: TFPObjectList;   // own the trees
    Body: TLynBody;
    Analysed: Boolean;
    Root: PJsxNode;           // the markup it gives
    RootFrom, RootTo: SizeInt; // where that stands in Source
    Reactive: TReactiveVarArray;
    Interactive: Boolean;
    // its browser form (a component) or its browser version (a function): '' while unknown, then ok or why not
    FormState: AnsiString;
    FormJs: AnsiString;
    FormNeeds: TLynNeeds;
    constructor Create;
    destructor Destroy; override;
  end;

  { Everything declared in the project's .lynpa files }
  TLynProject = class
  private
    FItems: TFPObjectList;
    FByName: TFPHashObjectList;
  public
    Params: TLynParamRules;
    constructor Create;
    destructor Destroy; override;
    procedure AddSource(const Source, FileName: AnsiString; const Decls: TLynDeclArray);
    procedure AddRpcName(const Name: AnsiString);
    function Find(const Name: AnsiString): TProjDecl;
    procedure Analyse(D: TProjDecl);
    { Makes D's browser form; whether there is one (D.FormState says why not) }
    function BrowserForm(D: TProjDecl): Boolean;
    function BrowserFunction(D: TProjDecl): Boolean;
  end;

  TClientEmitResult = record
    IsInteractive: Boolean;
    JsCode: AnsiString;
    SourceMapJson: AnsiString;
    ReactiveVars: TReactiveVarArray;
    Needs: TLynNeeds;
    Markup: AnsiString;       // Pascal: the function __lyn_markup, to stand before the component's begin
  end;

{ Compiles component D: its markup function, and its JavaScript when it is interactive }
function LynEmitClientComponent(P: TLynProject; D: TProjDecl): TClientEmitResult;
{ The Pascal function Name that draws markup standing elsewhere in D's body: the server's only }
function LynEmitServerMarkup(P: TLynProject; D: TProjDecl; Root: PJsxNode; const FileName, Name: AnsiString): AnsiString;
procedure LynMergeNeeds(var Into: TLynNeeds; const From: TLynNeeds);
function LynPascalText(const S: AnsiString): AnsiString;

implementation

uses
  lyn_builtins;

const
  // Functions of the server that say something about the page or the visitor: a handler can't call them
  BROWSER_ROOTS: array[0..12] of AnsiString = ('window', 'document', 'console', 'localStorage', 'sessionStorage',
    'navigator', 'location', 'history', 'Math', 'JSON', 'event', 'performance', 'screen');
  BROWSER_CLASSES: array[0..12] of AnsiString = ('FormData', 'Date', 'URL', 'URLSearchParams', 'Blob', 'File', 'FileReader',
    'AbortController', 'Event', 'CustomEvent', 'Image', 'Audio', 'IntersectionObserver');
  BROWSER_CALLS: array[0..9] of AnsiString = ('setTimeout', 'clearTimeout', 'setInterval', 'clearInterval', 'confirm',
    'alert', 'prompt', 'requestAnimationFrame', 'queueMicrotask', 'fetch');
  ONLY_BROWSER: array[0..4] of AnsiString = ('navigate', 'e_value', 'e_checked', 'e_prevent', 'e_key');
  LIST_CALLS: array[0..5] of AnsiString = ('map', 'filter', 'find', 'some', 'every', 'sort');
  WRAPPERS: array[0..6] of AnsiString = ('lynval', 'lynstr', 'lynint', 'lynfloat', 'lynbool', 'lynnodetext', 'lynnodeval');
  VAL_METHODS: array[0..16] of AnsiString = ('len', 'at', 'items', 'isnull', 'truthy', 'asstr', 'asint', 'asfloat',
    'asbool', 'has', 'get', 'getstr', 'getint', 'getfloat', 'getbool', 'keys', 'tojson');
  CALL_FIELDS: array[0..7] of AnsiString = ('data', 'loading', 'error', 'status', 'code', 'progress', 'errorData', 'url');

type
  TScan = record
    Names: TStringArray;      // variables it reads, in lower case
    Calls: TStringArray;      // functions it calls, in lower case
    Handler: Boolean;         // it holds an event handler
    Jsx: Boolean;             // it holds markup
    Comps: Boolean;           // with a component in it
  end;

  { A field of the rows that the browser gets, and when (lines of Pascal, all of them; '': always) }
  TPick = record
    Field, Guard: AnsiString;
  end;

  THoist = record
    Pas, Guard: AnsiString;
    Node: Boolean;            // the server's markup, kept (LynKept); else a value
    Mine: Boolean;            // only the server asks for it: it isn't in the page
    Rows: Boolean;            // only its rows' fields in Picks are read
    Picks: array of TPick;
  end;

  { What the server knows of a variable that changes with state: when it can be true at all, and when false.
    '': always, or nobody knows; 'False': never }
  TFact = record
    Name, T, F: AnsiString;
  end;
  TFacts = array of TFact;

  { A name for the rows of a hoisted list; Of_ = -1: of nothing that is known }
  TRowName = record
    Name: AnsiString;
    Of_: Integer;
  end;
  TRowNames = array of TRowName;

  TEmitter = class
  private
    P: TLynProject;
    D: TProjDecl;
    Needs: TLynNeeds;
    FForm: Boolean;           // a browser form or function: nothing comes from the server but props
    FBrowser: Boolean;        // inside what the browser draws
    FHandler: Boolean;        // inside a handler or a statement
    FNoAwait: Integer;        // inside a function that can't wait
    FAwaits: Boolean;
    FLetsWait: Boolean;       // the next function goes to the browser, which doesn't use what it gives
    Locals: TStringArray;
    Declared: TStringArray;   // names with a let of their own in the current block
    Hoists: array of THoist;
    Guard: AnsiString;
    Helpers: TStringList;     // nested functions of the function being written
    TopHelpers: TStringList;
    NextId: Integer;
    Texts, Attrs, Events, Blocks, Computed: TStringList;
    Els, NTexts, NBlocks: Integer;
    FSlice: Boolean;          // inside the statements that compute a value
    Facts, BodyFacts, AnyTime: TFacts;
    Loose, Often: TStringArray; // variables of a handler: set in a function inside it; set more than once
    RowNames: TRowNames;
    Uses_: array of TPick;    // where variables that change with state are read: their names and the guards there
    FMine, FPicking, FKeepRows: Boolean;
    FDeep: Integer;
    // what the server can rule out
    procedure Under(const Q: AnsiString);
    procedure UnderPermission(N: PJsxNode);
    procedure SetFact(const Low, T, F: AnsiString);
    procedure Forget(const Names: TStringArray);
    procedure AtAnyTime(const Low: AnsiString; out T, F: AnsiString);
    procedure LearnAnyTime(A: TAst);
    function MayBe(A: TAst; Want: Boolean): AnsiString;
    function MayEqual(A, Step: TAst; Want: Boolean): AnsiString;
    procedure Walk(A: TAst);
    procedure WalkBlock(A: TAst);
    procedure Rounds(A: TAst);
    function BodyFact(const Low: AnsiString; Want: Boolean): AnsiString;
    procedure SetRow(const Low: AnsiString; Of_: Integer);
    function RowOf(A: TAst): Integer;
    function RowField(B, Key: TAst; out Js_: AnsiString): Boolean;
    function JsRows(List: TAst; out Of_: Integer): AnsiString;
    function SliceOf(const Low: AnsiString; out Use: TBooleanArray): TStringArray;
    procedure Fail(Line: Integer; const Msg: AnsiString);
    procedure Need(var List: TStringArray; const S: AnsiString);
    function Pe(const Name: AnsiString): AnsiString;
    // reading
    function AstOf(N: PJsxNode): TAst;
    function AttrAst(N: PJsxNode; I: Integer): TAst;
    procedure Scan(A: TAst; var S: TScan);
    procedure ScanJsx(N: PJsxNode; var S: TScan);
    function ScanOf(A: TAst): TScan;
    function IsState(const Low: AnsiString; out R: TReactiveVar): Boolean;
    function IsComputed(const Low: AnsiString): Boolean;
    function ReadsState(const S: TScan): Boolean;
    function Closed(A: TAst): Boolean;
    function Literal(A: TAst): Boolean;
    function InBrowser(A: TAst): Boolean;
    function JsxInBrowser(N: PJsxNode): Boolean;
    function CompInBrowser(N: PJsxNode): Boolean;
    function AsCond(A: TAst; out C, X, Y: TAst): Boolean;
    function AsLiteralCall(A: TAst; out Kind: AnsiString): Boolean;
    function ListCall(A: TAst; out Name: AnsiString; out List, Fn: TAst): Boolean;
    function BuiltinName(const Low: AnsiString): Boolean;
    function NodeValue(A: TAst): Boolean;
    function ConstCond(C: TAst; out Value: Boolean): Boolean;
    // values worked out by the server
    function HoistIndex(const Pas: AnsiString; Node: Boolean): Integer;
    function Hoist(A: TAst): Integer;
    function Keep(A: TAst; N: PJsxNode): Integer;
    // Pascal
    function PasV(A: TAst): AnsiString;
    function PasB(A: TAst): AnsiString;
    function PasN(A: TAst): AnsiString;
    function PasNode(A: TAst): AnsiString;
    function PasArg(A: TAst; const TypeName: AnsiString): AnsiString;
    function PasCall(A: TAst; Native: Boolean): AnsiString;
    function PasObj(A: TAst): AnsiString;
    function PasCond(C, X, Y: TAst; Node: Boolean): AnsiString;
    function PasList(const Name: AnsiString; List, Fn: TAst; Node: Boolean): AnsiString;
    function PasJsx(N: PJsxNode): AnsiString;
    function PasChildren(N: PJsxNode): AnsiString;
    function PasComponent(N: PJsxNode): AnsiString;
    function Helper(const Head, Vars, Code: AnsiString; Own: TStringList): AnsiString;
    // JavaScript
    function Js(A: TAst): AnsiString;
    function JsB(A: TAst): AnsiString;
    function JsNode(A: TAst): AnsiString;
    function JsArgs(A: TAst; From: Integer; Browser: Boolean = False): AnsiString;
    function JsCall(A: TAst): AnsiString;
    function JsMethod(A: TAst): AnsiString;
    function JsMember(A: TAst): AnsiString;
    function JsIdent(A: TAst): AnsiString;
    function JsObj(A: TAst): AnsiString;
    function JsLambda(A: TAst): AnsiString;
    function JsAttr(A: TAst): AnsiString;
    function JsJsx(N: PJsxNode): AnsiString;
    function JsChild(N: PJsxNode): AnsiString;
    function JsComponent(N: PJsxNode): AnsiString;
    function JsHandler(A: TAst; Line: Integer): AnsiString;
    function JsStatement(A: TAst): AnsiString;
    function JsBlock(A: TAst): AnsiString;
    function JsAssign(Target: TAst; const Op, Value: AnsiString; Line: Integer): AnsiString;
    function JsSlice(const Low: AnsiString): AnsiString;
    function ComputedJs: AnsiString;
    // the page's markup
    function StaticNode(N: PJsxNode): AnsiString;
    function StaticElement(N: PJsxNode): AnsiString;
    function StaticExpr(N: PJsxNode): AnsiString;
    function Block(const Pas, JsCode: AnsiString): AnsiString;
    function EventName(const Attr: AnsiString): AnsiString;
  public
    constructor Create(AP: TLynProject; AD: TProjDecl);
    destructor Destroy; override;
  end;

{ ---- small things ---- }

function InList(const Arr: array of AnsiString; const S: AnsiString): Boolean;
var
  I: SizeInt;
begin
  for I := 0 to High(Arr) do
    if Arr[I] = S then Exit(True);
  Result := False;
end;

{ The name in Arr that S is, whatever its case; '' if none }
function SameName(const Arr: array of AnsiString; const S: AnsiString): AnsiString;
var
  I: SizeInt;
begin
  for I := 0 to High(Arr) do
    if SameText(Arr[I], S) then Exit(Arr[I]);
  Result := '';
end;

{ JavaScript minds the case of a name, Pascal doesn't: E.Message, e.PreventDefault }
function BrowserMember(const Name: AnsiString): AnsiString;
const
  KNOWN: array[0..22] of AnsiString = ('message', 'target', 'currentTarget', 'value', 'checked', 'files', 'key', 'preventDefault',
    'stopPropagation', 'dataTransfer', 'effectAllowed', 'getData', 'setData', 'status', 'data', 'length', 'name', 'href', 'pathname', 'search',
    'focus', 'blur', 'reset');
begin
  Result := SameName(KNOWN, Name);
  if Result = '' then Result := Name;
  if SameText(Name, 'StatusCode') then Result := 'status'; // of ELynRpcError
end;

function JsText(const S: AnsiString): AnsiString;
begin
  Result := LynJsonEscapeStr(S, True); // no </script> in it
end;

function LynPascalText(const S: AnsiString): AnsiString;
const
  MAX_PIECE = 200; // Pascal's own limit for one quoted piece is 255
var
  I, Len: SizeInt;
  SB: TStringBuilder;
  InQ: Boolean;
begin
  if S = '' then Exit('''''');
  SB := TStringBuilder.Create(Length(S) + 16);
  try
    InQ := False;
    Len := 0;
    for I := 1 to Length(S) do
      if S[I] < ' ' then
      begin
        if InQ then begin SB.Append(''''); InQ := False; end;
        SB.Append('#' + IntToStr(Ord(S[I])));
        Inc(Len);
      end
      else
      begin
        if (Len >= MAX_PIECE) and ((Ord(S[I]) and $C0) <> $80) then
        begin
          if InQ then SB.Append('''');
          SB.Append(' + ''');
          InQ := True;
          Len := 0;
        end;
        if not InQ then begin SB.Append(''''); InQ := True; end;
        if S[I] = '''' then SB.Append('''''') else SB.Append(S[I]);
        Inc(Len);
      end;
    if InQ then SB.Append('''');
    Result := SB.ToString;
    if Pos(''' + ''', Result) > 0 then Result := '(' + Result + ')';
  finally
    SB.Free;
  end;
end;

function IsHandlerName(const S: AnsiString): Boolean;
begin
  Result := (Length(S) > 2) and (S[1] = 'o') and (S[2] = 'n') and (S[3] in ['A'..'Z']);
end;

procedure Merge(var Into: TStringArray; const From: TStringArray);
var
  I: SizeInt;
begin
  for I := 0 to High(From) do LynAddTo(Into, From[I]);
end;

procedure LynMergeNeeds(var Into: TLynNeeds; const From: TLynNeeds);
begin
  Merge(Into.Builtins, From.Builtins);
  Merge(Into.Rpcs, From.Rpcs);
  Merge(Into.Assets, From.Assets);
  Into.Context := Into.Context or From.Context;
  Into.Live := Into.Live or From.Live;
  Into.Call := Into.Call or From.Call;
  Into.Server := Into.Server or From.Server;
  Into.Nav := Into.Nav or From.Nav;
  Into.Components := Into.Components or From.Components;
  Into.Blocks := Into.Blocks or From.Blocks;
end;

function DefaultOf(const TypeName: AnsiString): AnsiString;
begin
  case LowerCase(TypeName) of
    'string', 'ansistring', 'shortstring', 'utf8string', 'char': Result := '""';
    'integer', 'int64', 'longint', 'sizeint', 'word', 'byte', 'cardinal', 'qword', 'double', 'single', 'extended',
    'currency', 'real', 'tdatetime': Result := '0';
    'boolean': Result := 'false';
  else
    Result := 'null';
  end;
end;

{ ---- the project ---- }

constructor TProjDecl.Create;
begin
  inherited Create;
  Parsers := TFPObjectList.Create(True);
end;

destructor TProjDecl.Destroy;
begin
  Parsers.Free;
  Body.Free;
  inherited Destroy;
end;

constructor TLynProject.Create;
begin
  inherited Create;
  FItems := TFPObjectList.Create(True);
  FByName := TFPHashObjectList.Create(False);
  Params := TLynParamRules.Create;
end;

destructor TLynProject.Destroy;
begin
  Params.Free;
  FByName.Free;
  FItems.Free;
  inherited Destroy;
end;

procedure TLynProject.AddSource(const Source, FileName: AnsiString; const Decls: TLynDeclArray);
var
  I: SizeInt;
  D: TProjDecl;
begin
  Params.Look(Source, False);
  for I := 0 to High(Decls) do
  begin
    D := TProjDecl.Create;
    D.Decl := Decls[I];
    D.FileName := FileName;
    D.Source := Source;
    FItems.Add(D);
    if FByName.Find(LowerCase(D.Decl.Name)) = nil then FByName.Add(LowerCase(D.Decl.Name), D);
  end;
end;

procedure TLynProject.AddRpcName(const Name: AnsiString);
var
  D: TProjDecl;
begin
  if Find(Name) <> nil then Exit;
  D := TProjDecl.Create;
  D.Decl.Name := Name;
  D.Decl.Kind := dkRpc;
  D.Known := True;
  FItems.Add(D);
  FByName.Add(LowerCase(Name), D);
end;

function TLynProject.Find(const Name: AnsiString): TProjDecl;
begin
  if Length(Name) > 250 then Exit(nil);
  Result := TProjDecl(FByName.Find(LowerCase(Name)));
end;

{ Reads D's body: its state, and the markup it gives }
procedure TLynProject.Analyse(D: TProjDecl);
var
  I, K: SizeInt;
  A, V: TAst;
  R: TReactiveVar;
  Fn: AnsiString;

  function HasHandlers(N: PJsxNode): Boolean;
  var
    J: SizeInt;
  begin
    Result := False;
    if N = nil then Exit;
    for J := 0 to High(N^.Attrs) do
      if IsHandlerName(N^.Attrs[J].Name) then Exit(True);
    for J := 0 to High(N^.Children) do
      if HasHandlers(N^.Children[J]) then Exit(True);
  end;

  { state() anywhere but in "x := state(...)" at the top of the body would be silently ignored }
  procedure NoReactive(X: TAst);
  var
    J: SizeInt;
  begin
    if X = nil then Exit;
    if (X.Kind = akCall) and (X.Kids[0].Kind = akIdent) and
       InList(['state', 'context', 'live', 'call'], LowerCase(X.Kids[0].Op)) and (Find(X.Kids[0].Op) = nil) then
      raise ELynCompileError.Create('LYN21', D.FileName, X.Line, 1, LowerCase(X.Kids[0].Op) +
        '() gives a variable its value at the top of the component: name := ' + LowerCase(X.Kids[0].Op) + '(...), not inside another statement');
    for J := 0 to High(X.Kids) do NoReactive(X.Kids[J]);
  end;

begin
  if D.Analysed then Exit;
  D.Analysed := True;
  if D.Known then Exit;
  D.Body := LynParseBody(D.Decl, D.FileName);
  for I := 0 to High(D.Body.Stmts) do
  begin
    A := D.Body.Stmts[I].Ast;
    if A = nil then
    begin
      if D.Decl.Kind in [dkComponent, dkPage, dkLayout, dkNotFound] then
        for K := 0 to High(D.Body.Stmts[I].Reads) do
          if InList(['state', 'context', 'live'], D.Body.Stmts[I].Reads[K]) or
             (D.Body.Stmts[I].HasResult and (Pos('<', D.Body.Stmts[I].Text) > 0)) then
            raise ELynCompileError.Create('LYN20', D.FileName, D.Body.Stmts[I].WhyLine, 1, D.Body.Stmts[I].Why);
      Continue;
    end;
    if not (D.Decl.Kind in [dkComponent, dkPage, dkLayout, dkNotFound]) then Continue;
    if (A.Kind = akAssign) and (A.Op = ':=') and (A.Kids[0].Kind = akIdent) then
    begin
      V := A.Kids[1];
      if A.Kids[0].IsName('result') then
      begin
        if V.Kind = akJsx then
        begin
          D.Root := V.Jsx;
          D.RootFrom := D.Decl.StartPos + V.FromPos - 1;
          D.RootTo := D.Decl.StartPos + V.ToPos - 1;
        end;
        Continue;
      end;
      if (V.Kind = akCall) and (V.Kids[0].Kind = akIdent) then
      begin
        Fn := LowerCase(V.Kids[0].Op);
        if InList(['state', 'context', 'live', 'call'], Fn) and (Find(Fn) = nil) then
        begin
          R := Default(TReactiveVar);
          R.Name := D.Body.VarName(A.Kids[0].Op);
          R.Kind := Fn;
          R.Ast := V;
          R.Line := A.Line;
          if (Fn = 'context') then
          begin
            if (Length(V.Kids) < 2) or (V.Kids[1].Kind <> akStr) then
              raise ELynCompileError.Create('LYN21', D.FileName, A.Line, 1, 'context() needs its key as a text: context(''theme'', LynStr(''light''))');
            R.Key := V.Kids[1].Op;
          end;
          for K := 0 to High(D.Reactive) do
            if SameText(D.Reactive[K].Name, R.Name) then
              raise ELynCompileError.Create('LYN21', D.FileName, A.Line, 1, R.Name + ' gets its state twice');
          if (D.Body.VarType(R.Name) <> '') and (D.Body.VarType(R.Name) <> 'tlynval') then
            raise ELynCompileError.Create('LYN21', D.FileName, A.Line, 1, R.Name + ' holds state, so it has to be a TLynVal');
          SetLength(D.Reactive, Length(D.Reactive) + 1);
          D.Reactive[High(D.Reactive)] := R;
          for K := 1 to High(V.Kids) do NoReactive(V.Kids[K]);
          Continue;
        end;
      end;
    end;
    NoReactive(A);
  end;
  D.Interactive := (Length(D.Reactive) > 0) or HasHandlers(D.Root);
  if D.Interactive and (D.Root = nil) and (D.Decl.Kind in [dkComponent, dkPage, dkLayout, dkNotFound]) then
    raise ELynCompileError.Create('LYN21', D.FileName, D.Decl.Line, 1, D.Decl.Name + ' has state, so it has to end with its markup: Result := (<div>...</div>);');
end;

{ ---- the emitter ---- }

constructor TEmitter.Create(AP: TLynProject; AD: TProjDecl);
begin
  inherited Create;
  P := AP;
  D := AD;
  TopHelpers := TStringList.Create;
  Helpers := TopHelpers;
  Texts := TStringList.Create;
  Attrs := TStringList.Create;
  Events := TStringList.Create;
  Blocks := TStringList.Create;
  Computed := TStringList.Create;
end;

destructor TEmitter.Destroy;
begin
  TopHelpers.Free;
  Texts.Free;
  Attrs.Free;
  Events.Free;
  Blocks.Free;
  Computed.Free;
  inherited Destroy;
end;

procedure TEmitter.Fail(Line: Integer; const Msg: AnsiString);
begin
  raise ELynCompileError.Create('LYN21', D.FileName, Line, 1, Msg);
end;

procedure TEmitter.Need(var List: TStringArray; const S: AnsiString);
begin
  LynAddTo(List, S);
end;

function TEmitter.Pe(const Name: AnsiString): AnsiString;
begin
  Need(Needs.Builtins, Name);
  Result := '__pe.pas.' + Name;
end;

function TEmitter.AstOf(N: PJsxNode): TAst;
var
  Q: TScriptParser;
begin
  if N^.Ast <> nil then Exit(TAst(N^.Ast));
  Q := TScriptParser.Create(N^.TextOrExpr, D.FileName, N^.Line);
  D.Parsers.Add(Q);
  Result := Q.ParseWhole;
  N^.Ast := Result;
end;

function TEmitter.AttrAst(N: PJsxNode; I: Integer): TAst;
var
  Q: TScriptParser;
begin
  if N^.Attrs[I].Ast <> nil then Exit(TAst(N^.Attrs[I].Ast));
  Q := TScriptParser.Create(N^.Attrs[I].Value, D.FileName, N^.Attrs[I].Line);
  D.Parsers.Add(Q);
  if IsHandlerName(N^.Attrs[I].Name) then Result := Q.ParseHandler else Result := Q.ParseWhole;
  N^.Attrs[I].Ast := Result;
end;

{ ---- what a piece of source needs ---- }

procedure TEmitter.ScanJsx(N: PJsxNode; var S: TScan);
var
  I: SizeInt;
begin
  if N = nil then Exit;
  if N^.Kind = jnExpr then Scan(AstOf(N), S);
  if N^.IsComponent then S.Comps := True;
  for I := 0 to High(N^.Attrs) do
  begin
    if IsHandlerName(N^.Attrs[I].Name) then S.Handler := True;
    if N^.Attrs[I].Kind = jakExpr then Scan(AttrAst(N, I), S);
  end;
  for I := 0 to High(N^.Children) do ScanJsx(N^.Children[I], S);
end;

procedure TEmitter.Scan(A: TAst; var S: TScan);
var
  I, J: SizeInt;
  Inner: TScan;
  Own: Boolean;
begin
  if A = nil then Exit;
  case A.Kind of
    akIdent: LynAddTo(S.Names, LowerCase(A.Op));
    akJsx:
      begin
        S.Jsx := True;
        ScanJsx(A.Jsx, S);
      end;
    akLambda, akBlock:
      begin
        Inner := Default(TScan);
        for I := 0 to High(A.Kids) do Scan(A.Kids[I], Inner);
        for I := 0 to High(Inner.Names) do
        begin
          Own := False;
          for J := 0 to High(A.Names) do Own := Own or SameText(A.Names[J], Inner.Names[I]);
          if A.Kind = akBlock then
            for J := 0 to High(A.Kids) do
              if (A.Kids[J] <> nil) and (A.Kids[J].Kind = akBlock) and (A.Kids[J].Op = 'vars') then
                Own := Own or ((Length(A.Kids[J].Kids) > 0) and SameText(A.Kids[J].Kids[0].Names[0], Inner.Names[I]));
          if not Own then LynAddTo(S.Names, Inner.Names[I]);
        end;
        Merge(S.Calls, Inner.Calls);
        S.Handler := S.Handler or Inner.Handler;
        S.Jsx := S.Jsx or Inner.Jsx;
        S.Comps := S.Comps or Inner.Comps;
        Exit;
      end;
    akCall:
      if A.Kids[0].Kind = akIdent then
      begin
        LynAddTo(S.Calls, LowerCase(A.Kids[0].Op));
        for I := 1 to High(A.Kids) do Scan(A.Kids[I], S);
        Exit;
      end
      else if (A.Kids[0].Kind = akIndex) and A.Kids[0].Kids[0].IsName('props') and (A.Kids[0].Kids[1].Kind = akStr) and IsHandlerName(A.Kids[0].Kids[1].Op) then
        S.Handler := True; // props['onPick'](1): nothing that the server could work out before the click
    akFor, akForIn: LynAddTo(S.Names, LowerCase(A.Names[0]));
  end;
  for I := 0 to High(A.Kids) do Scan(A.Kids[I], S);
end;

function TEmitter.ScanOf(A: TAst): TScan;
begin
  Result := Default(TScan);
  Scan(A, Result);
end;

function TEmitter.IsState(const Low: AnsiString; out R: TReactiveVar): Boolean;
var
  I: SizeInt;
begin
  Result := False;
  R := Default(TReactiveVar);
  for I := 0 to High(D.Reactive) do
    if LowerCase(D.Reactive[I].Name) = Low then
    begin
      R := D.Reactive[I];
      Exit(True);
    end;
end;

{ Whether a variable of the body is worked out from state, or, in a browser form, from anything at all }
function TEmitter.IsComputed(const Low: AnsiString): Boolean;
var
  I, J: SizeInt;
  Known: TStringArray;
  R: TReactiveVar;
  S: TScan;
  Hit: Boolean;
begin
  if (D.Body = nil) or IsState(Low, R) then Exit(False);
  if FForm then
  begin
    if Low = 'result' then Exit(False);
    for I := 0 to High(D.Body.Vars) do
      if LowerCase(D.Body.Vars[I].Name) = Low then Exit(True);
    Exit(False);
  end;
  if Length(D.Reactive) = 0 then Exit(False);
  Known := nil;
  for I := 0 to High(D.Body.Stmts) do
  begin
    Hit := False;
    if D.Body.Stmts[I].Ast <> nil then
    begin
      S := ScanOf(D.Body.Stmts[I].Ast);
      for J := 0 to High(S.Names) do Hit := Hit or LynInList(Known, S.Names[J]) or IsState(S.Names[J], R);
    end
    else
      for J := 0 to High(D.Body.Stmts[I].Reads) do
        Hit := Hit or LynInList(Known, D.Body.Stmts[I].Reads[J]) or IsState(D.Body.Stmts[I].Reads[J], R);
    if not Hit then Continue;
    for J := 0 to High(D.Body.Stmts[I].Assigns) do
      if not IsState(D.Body.Stmts[I].Assigns[J], R) and (D.Body.Stmts[I].Assigns[J] <> 'result') then
        LynAddTo(Known, D.Body.Stmts[I].Assigns[J]);
  end;
  Result := LynInList(Known, Low);
end;

function TEmitter.ReadsState(const S: TScan): Boolean;
var
  I: SizeInt;
  R: TReactiveVar;
begin
  for I := 0 to High(S.Names) do
  begin
    if LynInList(Locals, S.Names[I]) or IsState(S.Names[I], R) or IsComputed(S.Names[I]) then Exit(True);
    if FForm and (S.Names[I] = 'props') then Exit(True);
  end;
  Result := False;
end;

function TEmitter.BuiltinName(const Low: AnsiString): Boolean;
begin
  Result := (InList(LYN_BUILTIN_NAMES, Low) or InList(ONLY_BROWSER, Low)) and (P.Find(Low) = nil);
end;

{ A value that never changes while the page is shown and that the server can work out }
function TEmitter.Closed(A: TAst): Boolean;
var
  S: TScan;
  I: SizeInt;
  F: TProjDecl;
begin
  S := ScanOf(A);
  if S.Jsx or S.Handler or ReadsState(S) then Exit(False);
  for I := 0 to High(S.Names) do
    if (SameName(BROWSER_ROOTS, S.Names[I]) <> '') and (D.Body <> nil) and (D.Body.VarType(S.Names[I]) = '') and FHandler then Exit(False);
  // Pascal calls a function without brackets too. In a handler that is a call by the click: its result isn't put into the page
  if FHandler then
    for I := 0 to High(S.Names) do
      if (P.Find(S.Names[I]) <> nil) and ((D.Body = nil) or (D.Body.VarType(S.Names[I]) = '')) then Exit(False);
  for I := 0 to High(S.Calls) do
  begin
    if InList(ONLY_BROWSER, S.Calls[I]) and (P.Find(S.Calls[I]) = nil) then Exit(False);
    if FHandler then
    begin
      // In a handler, a function of the server isn't called once and for all when the page is made
      F := P.Find(S.Calls[I]);
      if (F <> nil) or not (BuiltinName(S.Calls[I]) or InList(WRAPPERS, S.Calls[I]) or InList(['lynarr', 'lynobj', 'lynnull'], S.Calls[I])) then Exit(False);
      if Pos('z_index', S.Calls[I]) = 1 then Exit(False);
    end;
  end;
  Result := True;
end;

function TEmitter.AsLiteralCall(A: TAst; out Kind: AnsiString): Boolean;
begin
  Kind := '';
  if A.Kind = akIdent then Kind := LowerCase(A.Op)
  else if (A.Kind = akCall) and (A.Kids[0].Kind = akIdent) then Kind := LowerCase(A.Kids[0].Op);
  if InList(['lynnull', 'lynnodeempty'], Kind) then Kind := 'null'
  else if Kind = 'lynarr' then Kind := 'arr'
  else if Kind = 'lynobj' then Kind := 'obj'
  else Kind := '';
  Result := Kind <> '';
end;

{ What stands in the source as it is: nothing to hide and nothing to work out }
function TEmitter.Literal(A: TAst): Boolean;
var
  I: SizeInt;
  K: AnsiString;
begin
  if A = nil then Exit(True);
  if A.Kind in [akNull, akBool, akNum, akStr] then Exit(True);
  if A.Kind = akNeg then Exit(Literal(A.Kids[0]));
  if AsLiteralCall(A, K) or (A.Kind in [akArr, akObj]) then
  begin
    if A.Kind = akCall then I := 1 else I := 0;
    while I < Length(A.Kids) do
    begin
      if not Literal(A.Kids[I]) then Exit(False);
      Inc(I);
    end;
    Exit(True);
  end;
  Result := (A.Kind = akCall) and (A.Kids[0].Kind = akIdent) and InList(WRAPPERS, LowerCase(A.Kids[0].Op)) and
            (Length(A.Kids) = 2) and Literal(A.Kids[1]);
end;

{ if c then x else y, c ? x : y, LynIf(c, x, y) }
function TEmitter.AsCond(A: TAst; out C, X, Y: TAst): Boolean;
var
  N: AnsiString;
begin
  C := nil; X := nil; Y := nil;
  if A.Kind = akCond then
  begin
    C := A.Kids[0]; X := A.Kids[1]; Y := A.Kids[2];
    Exit(True);
  end;
  Result := False;
  if (A.Kind <> akCall) or (A.Kids[0].Kind <> akIdent) then Exit;
  N := LowerCase(A.Kids[0].Op);
  if ((N = 'lynif') or (N = 'lynifval') or (N = 'ifthen')) and (Length(A.Kids) = 4) and (P.Find(N) = nil) then
  begin
    C := A.Kids[1]; X := A.Kids[2]; Y := A.Kids[3];
    Result := True;
  end;
end;

{ map(list, x => ...) or list.map(x => ...) }
function TEmitter.ListCall(A: TAst; out Name: AnsiString; out List, Fn: TAst): Boolean;
begin
  Result := False;
  Name := ''; List := nil; Fn := nil;
  if A.Kind <> akCall then Exit;
  if A.Kids[0].Kind = akIdent then
  begin
    Name := LowerCase(A.Kids[0].Op);
    if not InList(LIST_CALLS, Name) or (P.Find(Name) <> nil) or (Length(A.Kids) <> 3) or (A.Kids[2].Kind <> akLambda) then Exit;
    List := A.Kids[1];
    Fn := A.Kids[2];
    Exit(True);
  end;
  if (A.Kids[0].Kind = akMember) and (Length(A.Kids) = 2) and (A.Kids[1].Kind = akLambda) then
  begin
    Name := LowerCase(A.Kids[0].Op);
    if not InList(LIST_CALLS, Name) then Exit;
    List := A.Kids[0].Kids[0];
    Fn := A.Kids[1];
    Result := True;
  end;
end;

{ Markup that Pascal made: a TLynNode, or the children a component got }
function TEmitter.NodeValue(A: TAst): Boolean;
var
  F: TProjDecl;
begin
  Result := False;
  case A.Kind of
    akIdent: Result := (D.Body <> nil) and (D.Body.VarType(A.Op) = 'tlynnode');
    akIndex: Result := A.Kids[0].IsName('props') and (A.Kids[1].Kind = akStr) and (A.Kids[1].Op = 'children');
    akCall:
      if A.Kids[0].Kind = akIdent then
      begin
        F := P.Find(A.Kids[0].Op);
        Result := InList(['lynnoderaw', 'lynraw', 'lynh', 'lynfrag', 'lynmapnode'], LowerCase(A.Kids[0].Op)) or
          (Pos('lynui', LowerCase(A.Kids[0].Op)) = 1) or ((F <> nil) and SameText(F.Decl.ReturnType, 'TLynNode'));
      end;
  end;
end;

{ Conditions that come out the same whatever their parts are (a and not a) take no branch to the browser }
function TEmitter.ConstCond(C: TAst; out Value: Boolean): Boolean;
var
  B: TLynBdd;
  R: TBddId;
  Vars: Integer;

  function Id(A: TAst): TBddId;
  begin
    case A.Kind of
      akBool: if A.Op = 'true' then Exit(BDD_TRUE) else Exit(BDD_FALSE);
      akNot: Exit(B.BddNot(Id(A.Kids[0])));
      akBin:
        begin
          if A.Op = 'and' then Exit(B.BddAnd(Id(A.Kids[0]), Id(A.Kids[1])));
          if A.Op = 'or' then Exit(B.BddOr(Id(A.Kids[0]), Id(A.Kids[1])));
          if A.Op = 'xor' then Exit(B.BddXor(Id(A.Kids[0]), Id(A.Kids[1])));
        end;
      akIdent: Exit(B.BddVarByName(LowerCase(A.Op)));
    end;
    Inc(Vars);
    Result := B.BddVarByName('#' + IntToStr(Vars)); // anything else could be true or false
  end;

begin
  B := TLynBdd.Create;
  Vars := 0;
  try
    R := Id(C);
    Value := B.IsTrue(R);
    Result := B.IsTrue(R) or B.IsFalse(R);
  finally
    B.Free;
  end;
end;

{ ---- where the browser has to draw ---- }

function TEmitter.CompInBrowser(N: PJsxNode): Boolean;
var
  I: SizeInt;
  F: TProjDecl;
begin
  Result := False;
  for I := 0 to High(N^.Attrs) do
  begin
    if IsHandlerName(N^.Attrs[I].Name) then Exit(True);
    if (N^.Attrs[I].Kind = jakExpr) and InBrowser(AttrAst(N, I)) then Exit(True);
  end;
  for I := 0 to High(N^.Children) do
    if JsxInBrowser(N^.Children[I]) then
    begin
      // A component without state only wraps its children: they stay this component's
      F := P.Find(N^.Tag);
      if F = nil then Exit(True);
      P.Analyse(F);
      if F.Interactive then Exit(True);
    end;
end;

function TEmitter.JsxInBrowser(N: PJsxNode): Boolean;
var
  I: SizeInt;
begin
  Result := False;
  if N = nil then Exit;
  if N^.Kind = jnExpr then Exit(InBrowser(AstOf(N)));
  for I := 0 to High(N^.Attrs) do
  begin
    if IsHandlerName(N^.Attrs[I].Name) then Exit(True);
    if (N^.Attrs[I].Kind = jakExpr) and InBrowser(AttrAst(N, I)) then Exit(True);
  end;
  for I := 0 to High(N^.Children) do
    if JsxInBrowser(N^.Children[I]) then Exit(True);
end;

function TEmitter.InBrowser(A: TAst): Boolean;
var
  S: TScan;
begin
  S := ScanOf(A);
  Result := S.Handler or ReadsState(S);
end;

{ ---- values the server works out ---- }

function TEmitter.HoistIndex(const Pas: AnsiString; Node: Boolean): Integer;
var
  I, Mine: SizeInt;
begin
  Mine := -1;
  for I := 0 to High(Hoists) do
    if (Hoists[I].Pas = Pas) and (Hoists[I].Node = Node) and ((Hoists[I].Guard = '') or (Pos(Hoists[I].Guard, Guard) = 1)) then
    begin
      if Hoists[I].Mine and not FMine then begin Mine := I; Continue; end;
      if not FMine and not FPicking then Hoists[I].Rows := False;
      Exit(I);
    end;
  // What only the server asked so far goes to the page under the conditions of this place
  if Mine >= 0 then Exit(HoistIndex('__lh' + IntToStr(Mine), Node));
  SetLength(Hoists, Length(Hoists) + 1);
  Result := High(Hoists);
  Hoists[Result].Pas := Pas;
  Hoists[Result].Node := Node;
  Hoists[Result].Guard := Guard;
  Hoists[Result].Mine := FMine;
  Hoists[Result].Rows := FPicking;
end;

{ ---- what the server can rule out: "admin and (n > 0)" changes in the browser, but for a guest it is never true. Then
  what stands behind it isn't sent to him. A guard is a list of conditions that must hold for the browser to come to a
  place; each reads only what the server knows ---- }

function Both(const X, Y: AnsiString): AnsiString;
begin
  if (X = 'False') or (Y = 'False') then Exit('False');
  if X = '' then Exit(Y);
  if (Y = '') or (X = Y) then Exit(X);
  Result := '(' + X + ' and ' + Y + ')';
end;

function Either(const X, Y: AnsiString): AnsiString;
begin
  if (X = '') or (Y = '') then Exit('');
  if X = 'False' then Exit(Y);
  if (Y = 'False') or (X = Y) then Exit(X);
  Result := '(' + X + ' or ' + Y + ')';
  if Length(Result) > 4000 then Result := '';
end;

{ The lines of a guard as one condition }
function OfGuard(const G: AnsiString): AnsiString;
begin
  Result := Trim(G);
  if Result <> '' then Result := '((' + StringReplace(Result, #10, ') and (', [rfReplaceAll]) + '))';
end;

{ Whether a statement always leaves the ones after it }
function Leaves(A: TAst): Boolean;
begin
  if A = nil then Exit(False);
  case A.Kind of
    akExit, akBreak, akContinue: Result := True;
    akBlock: Result := (Length(A.Kids) > 0) and Leaves(A.Kids[High(A.Kids)]);
    akIf: Result := Leaves(A.Kids[1]) and Leaves(A.Kid(2));
  else
    Result := False;
  end;
end;

procedure TEmitter.Under(const Q: AnsiString);
begin
  if Q <> '' then Guard := Guard + Q + #10;
end;

procedure TEmitter.SetFact(const Low, T, F: AnsiString);
var
  I: SizeInt;
begin
  I := High(Facts);
  while (I >= 0) and (Facts[I].Name <> Low) do Dec(I);
  if I < 0 then
  begin
    SetLength(Facts, Length(Facts) + 1);
    I := High(Facts);
    Facts[I].Name := Low;
  end;
  Facts[I].T := T;
  Facts[I].F := F;
  if LynInList(Loose, Low) and ((T <> '') or (F <> '')) then AtAnyTime(Low, Facts[I].T, Facts[I].F);
end;

{ What a variable of a handler can be at any time, whichever of its functions runs when }
procedure TEmitter.AtAnyTime(const Low: AnsiString; out T, F: AnsiString);
var
  I: SizeInt;
begin
  T := '';
  F := '';
  for I := 0 to High(AnyTime) do
    if AnyTime[I].Name = Low then begin T := AnyTime[I].T; F := AnyTime[I].F; end;
end;

{ ... which is what it is given anywhere in handler A }
procedure TEmitter.LearnAnyTime(A: TAst);
var
  Names, Outer: TStringArray;

  procedure Look(N: TAst);
  var
    I: SizeInt;
    V: TAst;
    Name: AnsiString;
    Plain: Boolean;
  begin
    if N = nil then Exit;
    for Name in LynAssignsOf(N) do
      if N.Kind in [akVar, akAssign, akCall, akFor, akForIn] then
      begin
        I := High(AnyTime);
        while (I >= 0) and (AnyTime[I].Name <> Name) do Dec(I);
        if I < 0 then Continue;
        Plain := (N.Kind = akAssign) and (N.Op = ':=') and (N.Kids[0].Kind = akIdent);
        V := nil;
        if Plain then V := N.Kids[1];
        AnyTime[I].T := Either(AnyTime[I].T, MayBe(V, True));
        AnyTime[I].F := Either(AnyTime[I].F, MayBe(V, False));
      end;
    if N.Kind = akVar then
      for I := 0 to High(AnyTime) do
        if AnyTime[I].Name = LowerCase(N.Names[0]) then
        begin
          if N.Kids[0] <> nil then AnyTime[I].T := Either(AnyTime[I].T, MayBe(N.Kids[0], True));
          if N.Kids[0] = nil then AnyTime[I].F := '' else AnyTime[I].F := Either(AnyTime[I].F, MayBe(N.Kids[0], False));
        end;
    for I := 0 to High(N.Kids) do Look(N.Kids[I]);
  end;

var
  Name: AnsiString;
begin
  AnyTime := nil;
  if FForm or (Length(Often) + Length(Loose) = 0) then Exit;
  Outer := Copy(Locals, 0, Length(Locals));
  Names := LynNamesIn(A);
  for Name in Names do LynAddTo(Locals, Name);
  for Name in Names do
    if LynInList(Often, Name) or LynInList(Loose, Name) then
    begin
      SetLength(AnyTime, Length(AnyTime) + 1);
      AnyTime[High(AnyTime)].Name := Name;
      AnyTime[High(AnyTime)].T := 'False';
      AnyTime[High(AnyTime)].F := 'False';
    end;
  Look(A);
  Locals := Outer;
end;

procedure TEmitter.Forget(const Names: TStringArray);
var
  I: SizeInt;
begin
  for I := 0 to High(Names) do SetFact(Names[I], '', '');
end;

function TEmitter.MayBe(A: TAst; Want: Boolean): AnsiString;
var
  C, X, Y: TAst;
  G, Low, One, Two: AnsiString;
  I: SizeInt;
  R: TReactiveVar;

  { B, where Q holds }
  function Then_(const Q: AnsiString; B: TAst; W: Boolean): AnsiString;
  begin
    G := Guard;
    Under(Q);
    Result := MayBe(B, W);
    Guard := G;
  end;

begin
  Result := '';
  if FForm or (A = nil) or (FDeep > 40) then Exit;
  if A.Kind = akBool then Exit(IfThen((A.Op = 'true') <> Want, 'False', ''));
  if A.Kind = akNull then Exit(IfThen(Want, 'False', ''));
  if A.Kind in [akJsx, akLambda, akStr, akNum, akArr, akObj] then Exit;
  Inc(FDeep);
  try
    if Closed(A) then
    begin
      if NodeValue(A) or Literal(A) then Exit;
      FMine := True;
      try
        Result := 'LynTruthy(__lh' + IntToStr(Hoist(A)) + ')';
      finally
        FMine := False;
      end;
      if not Want then Result := '(not ' + Result + ')';
      Exit;
    end;
    if AsCond(A, C, X, Y) then
    begin
      One := MayBe(C, True);
      One := Both(One, Then_(One, X, Want));
      Two := MayBe(C, False);
      Exit(Either(One, Both(Two, Then_(Two, Y, Want))));
    end;
    case A.Kind of
      akIdent:
        begin
          Low := LowerCase(A.Op);
          for I := 0 to High(Facts) do
            if Facts[I].Name = Low then Exit(IfThen(Want, Facts[I].T, Facts[I].F));
          if LynInList(Locals, Low) or IsState(Low, R) or not IsComputed(Low) then Exit;
          Result := BodyFact(Low, Want);
        end;
      akNot: Result := MayBe(A.Kids[0], not Want);
      akBin:
        if (A.Op = 'and') or (A.Op = 'or') then
        begin
          // the second part counts only where the first one lets it
          One := MayBe(A.Kids[0], Want);
          Two := Then_(MayBe(A.Kids[0], A.Op = 'and'), A.Kids[1], Want);
          if (A.Op = 'and') = Want then Result := Both(One, Two) else Result := Either(One, Two);
        end
        else if (A.Op = '=') or (A.Op = '<>') then
          for I := 0 to 1 do
            if A.Kids[I].Kind = akBool then
              Exit(MayBe(A.Kids[1 - I], ((A.Kids[I].Op = 'true') = (A.Op = '=')) = Want));
      akMember: if InList(['truthy', 'asbool'], LowerCase(A.Op)) then Result := MayBe(A.Kids[0], Want);
      akCall:
        if Length(A.Kids) = 1 then
        begin
          if (A.Kids[0].Kind = akMember) and InList(['truthy', 'asbool'], LowerCase(A.Kids[0].Op)) then Result := MayBe(A.Kids[0].Kids[0], Want);
        end
        else if (Length(A.Kids) = 2) and (A.Kids[0].Kind = akIdent) and InList(['lynbool', 'lynval', 'lyntruthy', 'truthy'], LowerCase(A.Kids[0].Op)) then
          Result := MayBe(A.Kids[1], Want);
    end;
  finally
    Dec(FDeep);
  end;
end;

{ case A of Step: }
function TEmitter.MayEqual(A, Step: TAst; Want: Boolean): AnsiString;
var
  Was: Boolean;
  X, Y: AnsiString;

  function Value(B: TAst): AnsiString;
  begin
    if Literal(B) then Result := PasV(B) else Result := '__lh' + IntToStr(Hoist(B));
  end;

begin
  if FForm or not Closed(A) or not Closed(Step) or NodeValue(A) or NodeValue(Step) then Exit('');
  Was := FBrowser;
  FBrowser := False;
  FMine := True;
  try
    X := Value(A);
    Y := Value(Step);
  finally
    FMine := False;
    FBrowser := Was;
  end;
  Result := '(' + X + ' = ' + Y + ')';
  if not Want then Result := '(not ' + Result + ')';
end;

function Allowed(const Key: AnsiString): AnsiString;
begin
  Result := 'LynBool(is_allowed(' + LynPascalText(Key) + '))';
end;

{ What stands in <p permission="..."> is only for those who have it }
procedure TEmitter.UnderPermission(N: PJsxNode);
var
  I: SizeInt;
begin
  if FForm then Exit;
  FMine := True;
  for I := 0 to High(N^.Attrs) do
    if (LowerCase(N^.Attrs[I].Name) = 'permission') and (N^.Attrs[I].Kind = jakString) then
      Under('LynTruthy(__lh' + IntToStr(HoistIndex(Allowed(N^.Attrs[I].Value), False)) + ')');
  FMine := False;
end;

{ What is known of the variables behind statement A }
procedure TEmitter.Walk(A: TAst);
var
  I: SizeInt;
  Before, One: TFacts;
  Yes, No, G, T, F: AnsiString;
  R: TReactiveVar;
  B: TAst;

  procedure Get(const Of_: TFacts; const Name: AnsiString; out T, F: AnsiString);
  var
    K: SizeInt;
  begin
    T := ''; F := '';
    for K := 0 to High(Of_) do
      if Of_[K].Name = Name then begin T := Of_[K].T; F := Of_[K].F; Exit; end;
  end;

  function Has(const Of_: TFacts; const Name: AnsiString): Boolean;
  var
    K: SizeInt;
  begin
    for K := 0 to High(Of_) do
      if Of_[K].Name = Name then Exit(True);
    Result := False;
  end;

  procedure Join;
  var
    K: SizeInt;
    Two: TFacts;
    T1, F1, T2, F2: AnsiString;
  begin
    Two := Facts;
    Facts := Copy(Before, 0, Length(Before));
    for K := 0 to High(Two) do
    begin
      Get(One, Two[K].Name, T1, F1);
      Get(Two, Two[K].Name, T2, F2);
      if (T1 = T2) and (F1 = F2) then SetFact(Two[K].Name, T1, F1)
      else SetFact(Two[K].Name, Either(Both(Yes, T1), Both(No, T2)), Either(Both(Yes, F1), Both(No, F2)));
    end;
    for K := 0 to High(One) do
      if not Has(Two, One[K].Name) then SetFact(One[K].Name, '', '');
  end;

begin
  if (A = nil) or FForm then Exit;
  case A.Kind of
    akBlock:
      begin
        G := Guard;
        for I := 0 to High(A.Kids) do
        begin
          B := A.Kids[I];
          if B = nil then Continue;
          if (B.Kind = akBlock) and (B.Op <> 'vars') then WalkBlock(B) else Walk(B);
          if B.Kind = akIf then
            if Leaves(B.Kids[1]) then Under(MayBe(B.Kids[0], False))
            else if Leaves(B.Kid(2)) then Under(MayBe(B.Kids[0], True));
        end;
        Guard := G;
      end;
    akVar:
      begin
        T := IfThen(A.Kids[0] = nil, 'False', '');
        F := '';
        if A.Kids[0] <> nil then
        begin
          T := MayBe(A.Kids[0], True);
          F := MayBe(A.Kids[0], False);
        end;
        SetFact(LowerCase(A.Names[0]), T, F);
        LynAddTo(Locals, LowerCase(A.Names[0]));
      end;
    akAssign:
      if (A.Kids[0].Kind = akIdent) and (IsState(LowerCase(A.Kids[0].Op), R) or not (FSlice or LynInList(Locals, LowerCase(A.Kids[0].Op)))) then
      else if (A.Kids[0].Kind = akIdent) and (A.Op = ':=') then
      begin
        T := '';
        F := '';
        // (a text or a number isn't asked: it would be worked out once more)
        if FHandler and not FSlice or (D.Body = nil) or InList(['boolean', 'tlynval'], D.Body.VarType(A.Kids[0].Op)) then
        begin
          T := MayBe(A.Kids[1], True);
          F := MayBe(A.Kids[1], False);
        end;
        SetFact(LowerCase(A.Kids[0].Op), T, F);
      end
      else
        Forget(LynAssignsOf(A));
    akIf:
      begin
        Before := Copy(Facts, 0, Length(Facts));
        G := Guard;
        Yes := MayBe(A.Kids[0], True);
        No := MayBe(A.Kids[0], False);
        Under(Yes);
        WalkBlock(A.Kids[1]);
        One := Copy(Facts, 0, Length(Facts));
        Facts := Copy(Before, 0, Length(Before));
        Guard := G;
        Under(No);
        WalkBlock(A.Kid(2));
        Guard := G;
        if Leaves(A.Kids[1]) then Exit;
        if Leaves(A.Kid(2)) then begin Facts := One; Exit; end;
        Join;
      end;
    akFor, akForIn, akWhile, akRepeat: Rounds(A);
  else
    Forget(LynAssignsOf(A));
  end;
end;

{ Whether something in A leaves a loop in the middle }
function Jumps(A: TAst): Boolean;
var
  I: SizeInt;
begin
  if A = nil then Exit(False);
  if A.Kind in [akBreak, akContinue, akTry, akCase] then Exit(True);
  for I := 0 to High(A.Kids) do
    if Jumps(A.Kids[I]) then Exit(True);
  Result := False;
end;

{ What is known at the start of any round of loop A, and behind it: what was known before, or what a round leaves }
procedure TEmitter.Rounds(A: TAst);
var
  Names, Outer: TStringArray;
  Before, Now_: TFacts;
  Round, I: Integer;
  G: AnsiString;
  Same: Boolean;

  procedure Get(const Of_: TFacts; const Name: AnsiString; out T, F: AnsiString);
  var
    K: SizeInt;
  begin
    T := ''; F := '';
    for K := 0 to High(Of_) do
      if Of_[K].Name = Name then begin T := Of_[K].T; F := Of_[K].F; Exit; end;
  end;

var
  T1, F1, T2, F2: AnsiString;
begin
  Names := LynAssignsOf(A);
  if FForm or Jumps(A) then begin Forget(Names); Exit; end;
  if A.Kind in [akFor, akForIn] then SetFact(LowerCase(A.Names[0]), '', '');
  for Round := 1 to 4 do
  begin
    Before := Copy(Facts, 0, Length(Facts));
    Outer := Copy(Locals, 0, Length(Locals));
    G := Guard;
    if A.Kind in [akFor, akForIn] then LynAddTo(Locals, LowerCase(A.Names[0]));
    case A.Kind of
      akFor: WalkBlock(A.Kids[2]);
      akForIn: WalkBlock(A.Kids[1]);
      akRepeat: WalkBlock(A.Kids[0]);
    else
      Under(MayBe(A.Kids[0], True));
      WalkBlock(A.Kids[1]);
    end;
    Guard := G;
    Locals := Outer;
    Now_ := Facts;
    Facts := Copy(Before, 0, Length(Before));
    Same := True;
    for I := 0 to High(Names) do
    begin
      Get(Before, Names[I], T1, F1);
      Get(Now_, Names[I], T2, F2);
      T2 := Either(T1, T2);
      F2 := Either(F1, F2);
      if (T1 = T2) and (F1 = F2) then Continue;
      Same := False;
      SetFact(Names[I], T2, F2);
    end;
    if Same then Exit;
  end;
  Forget(Names);
end;

{ A block: what is declared in it ends with it }
procedure TEmitter.WalkBlock(A: TAst);
var
  Before: TFacts;
  Outer: TStringArray;
  I, J: SizeInt;

  procedure Back(const Low: AnsiString);
  var
    K: SizeInt;
  begin
    for K := 0 to High(Before) do
      if Before[K].Name = Low then begin SetFact(Low, Before[K].T, Before[K].F); Exit; end;
    SetFact(Low, '', '');
  end;

begin
  if A = nil then Exit;
  Before := Copy(Facts, 0, Length(Facts));
  Outer := Copy(Locals, 0, Length(Locals));
  Walk(A);
  Locals := Outer;
  if A.Kind = akVar then Back(LowerCase(A.Names[0]));
  if A.Kind = akBlock then
    for I := 0 to High(A.Kids) do
      if A.Kids[I] <> nil then
        if A.Kids[I].Kind = akVar then Back(LowerCase(A.Kids[I].Names[0]))
        else if (A.Kids[I].Kind = akBlock) and (A.Kids[I].Op = 'vars') then
          for J := 0 to High(A.Kids[I].Kids) do Back(LowerCase(A.Kids[I].Kids[J].Names[0]));
end;

{ The same for a variable of the component's body, behind all its statements }
function TEmitter.BodyFact(const Low: AnsiString; Want: Boolean): AnsiString;
var
  I: SizeInt;
  Was: TFacts;
  WasLocals, WasLoose: TStringArray;
  WasGuard: AnsiString;
  WasHandler, WasSlice, WasBrowser: Boolean;
  Use: TBooleanArray;
  Wanted: TStringArray;
begin
  for I := 0 to High(BodyFacts) do
    if BodyFacts[I].Name = Low then Exit(IfThen(Want, BodyFacts[I].T, BodyFacts[I].F));
  Was := Facts;
  WasLocals := Locals;
  WasLoose := Loose;
  WasGuard := Guard;
  WasHandler := FHandler;
  WasSlice := FSlice;
  WasBrowser := FBrowser;
  Facts := nil;
  Locals := nil;
  Loose := nil;
  Guard := '';
  FHandler := False;
  FSlice := True;
  FBrowser := True;
  try
    Wanted := SliceOf(Low, Use);
    for I := 0 to High(Wanted) do SetFact(Wanted[I], 'False', '');
    for I := 0 to High(Use) do
      if Use[I] then Walk(D.Body.Stmts[I].Ast);
    for I := 0 to High(Facts) do
      if Facts[I].Name = Low then
      begin
        SetLength(BodyFacts, Length(BodyFacts) + 1);
        BodyFacts[High(BodyFacts)] := Facts[I];
      end;
  finally
    Facts := Was;
    Locals := WasLocals;
    Loose := WasLoose;
    Guard := WasGuard;
    FHandler := WasHandler;
    FSlice := WasSlice;
    FBrowser := WasBrowser;
  end;
  Result := '';
  for I := 0 to High(BodyFacts) do
    if BodyFacts[I].Name = Low then Result := IfThen(Want, BodyFacts[I].T, BodyFacts[I].F);
end;

{ ---- the rows of a list that the server has: only the fields that are read go to the page ---- }

procedure TEmitter.SetRow(const Low: AnsiString; Of_: Integer);
begin
  SetLength(RowNames, Length(RowNames) + 1);
  RowNames[High(RowNames)].Name := Low;
  RowNames[High(RowNames)].Of_ := Of_;
end;

function TEmitter.RowOf(A: TAst): Integer;
var
  I: SizeInt;
begin
  if A.Kind = akIdent then
    for I := High(RowNames) downto 0 do
      if RowNames[I].Name = LowerCase(A.Op) then Exit(RowNames[I].Of_);
  Result := -1;
end;

{ row['name'], where row is one of those }
function TEmitter.RowField(B, Key: TAst; out Js_: AnsiString): Boolean;
var
  H, N, I: Integer;
begin
  H := RowOf(B);
  Js_ := '';
  Result := (H >= 0) and (Key.Kind = akStr);
  if not Result then Exit;
  Js_ := '$' + LowerCase(B.Op);
  N := Length(Hoists[H].Picks);
  for I := 0 to N - 1 do
    if (Hoists[H].Picks[I].Field = Key.Op) and ((Hoists[H].Picks[I].Guard = '') or (Hoists[H].Picks[I].Guard = Guard)) then Exit;
  SetLength(Hoists[H].Picks, N + 1);
  Hoists[H].Picks[N].Field := Key.Op;
  Hoists[H].Picks[N].Guard := Guard;
end;

{ The list of a map() in markup, also behind filter() and sort() }
function TEmitter.JsRows(List: TAst; out Of_: Integer): AnsiString;
var
  Name: AnsiString;
  Inner, Fn: TAst;
  I: SizeInt;
  WasRows: TRowNames;
begin
  Of_ := -1;
  if not FForm and not Literal(List) and Closed(List) and not NodeValue(List) then
  begin
    FPicking := True;
    try
      Of_ := Hoist(List);
    finally
      FPicking := False;
    end;
    Exit('p.h' + IntToStr(Of_));
  end;
  if not FForm and ListCall(List, Name, Inner, Fn) and ((Name = 'filter') or (Name = 'sort')) then
  begin
    Result := JsRows(Inner, Of_);
    WasRows := Copy(RowNames, 0, Length(RowNames));
    try
      for I := 0 to High(Fn.Names) do
        if (I = 0) or (Name = 'sort') then SetRow(LowerCase(Fn.Names[I]), Of_);
      FKeepRows := True;
      Result := Pe(Name) + '(' + Result + ', ' + JsLambda(Fn) + ')';
    finally
      RowNames := WasRows;
    end;
    Exit;
  end;
  Result := Js(List);
end;

function TEmitter.Hoist(A: TAst): Integer;
var
  Saved: TStringList;
  WasBrowser: Boolean;
  Pas: AnsiString;
  Id: Integer;
begin
  Saved := Helpers;
  WasBrowser := FBrowser;
  Helpers := TopHelpers;
  FBrowser := False;
  Id := NextId;
  NextId := 1000000 + A.Line * 1000 + Length(Hoists); // the same names for the same value, so it is found again
  try
    Pas := PasV(A);
  finally
    Helpers := Saved;
    FBrowser := WasBrowser;
    NextId := Id;
  end;
  Result := HoistIndex(Pas, False);
end;

function TEmitter.Keep(A: TAst; N: PJsxNode): Integer;
var
  Saved: TStringList;
  WasBrowser: Boolean;
  Pas: AnsiString;
begin
  Saved := Helpers;
  WasBrowser := FBrowser;
  Helpers := TopHelpers;
  FBrowser := False;
  try
    if A <> nil then Pas := PasNode(A) else Pas := PasComponent(N);
  finally
    Helpers := Saved;
    FBrowser := WasBrowser;
  end;
  Result := HoistIndex(Pas, True);
end;

{ ---- Pascal ---- }

{ A nested function: Head is 'X: TLynVal' or 'X(const A: TLynVal): TLynVal' }
function TEmitter.Helper(const Head, Vars, Code: AnsiString; Own: TStringList): AnsiString;
var
  Text: AnsiString;
begin
  Text := '  function ' + Head + ';' + #10;
  if Vars <> '' then Text := Text + '  var ' + Vars + #10;
  Text := Text + Own.Text + '  begin' + #10 + Code + '  end;' + #10;
  if Helpers.IndexOf(Text) < 0 then Helpers.Add(Text);
  Result := Copy(Head, 1, PosSet(['(', ':'], Head) - 1);
end;

function TEmitter.PasB(A: TAst): AnsiString;
var
  G: AnsiString;
begin
  if A.Kind = akNot then Exit('(not ' + PasB(A.Kids[0]) + ')');
  if (A.Kind = akBin) and ((A.Op = 'and') or (A.Op = 'or') or (A.Op = 'xor')) then
  begin
    Result := '(' + PasB(A.Kids[0]) + ' ' + A.Op + ' ';
    G := Guard;
    if FBrowser and (A.Op <> 'xor') then Under(MayBe(A.Kids[0], A.Op = 'and'));
    Result := Result + PasB(A.Kids[1]) + ')';
    Guard := G;
    Exit;
  end;
  if A.Kind = akBool then Exit(A.Op);
  Result := 'LynTruthy(' + PasV(A) + ')';
end;

function TEmitter.PasCond(C, X, Y: TAst; Node: Boolean): AnsiString;
var
  Own, Saved: TStringList;
  Name, Cond, XPas, YPas, T, G: AnsiString;
  V: Boolean;
begin
  if ConstCond(C, V) then
  begin
    if V then Y := X;
    if Node then Exit(PasNode(Y)) else Exit(PasV(Y));
  end;
  Inc(NextId);
  Name := '__lyn_if_' + IntToStr(NextId);
  if Node then T := 'TLynNode' else T := 'TLynVal';
  Own := TStringList.Create;
  Saved := Helpers;
  Helpers := Own;
  G := Guard;
  try
    Cond := PasB(C);
    if FBrowser then Under(MayBe(C, True));
    if Node then XPas := PasNode(X) else XPas := PasV(X);
    Guard := G;
    if FBrowser then Under(MayBe(C, False));
    if Node then YPas := PasNode(Y) else YPas := PasV(Y);
    Guard := G;
    Helpers := Saved;
    Result := Helper(Name + ': ' + T, '', '    if ' + Cond + ' then Result := ' + XPas + #10 + '    else Result := ' + YPas + ';' + #10, Own) + '()';
  finally
    Helpers := Saved;
    Guard := G;
    Own.Free;
  end;
end;

function TEmitter.PasList(const Name: AnsiString; List, Fn: TAst; Node: Boolean): AnsiString;
var
  Own, Saved: TStringList;
  Id, Item, Idx, Vars, Body, Code, ListPas, T: AnsiString;
  Outer: TStringArray;
  WasFacts: TFacts;
begin
  if Fn.Flag then Fail(Fn.Line, 'The function given to ' + Name + '() here gives a value: x => x[''name''], without begin and end');
  if (Length(Fn.Names) = 0) or (Length(Fn.Names) > 2) then Fail(Fn.Line, Name + '() gives its function the item and its number: (item, i) => ...');
  FPicking := FBrowser and not FForm and Closed(List);
  try
    ListPas := PasV(List);
  finally
    FPicking := False;
  end;
  if Name = 'sort' then
    Fail(Fn.Line, 'sort() with a function of its own only works in handlers: sort the list before the markup, or use sort(list)');
  Inc(NextId);
  Id := '__lyn_' + Name + '_' + IntToStr(NextId);
  Own := TStringList.Create;
  Saved := Helpers;
  Outer := Copy(Locals, 0, Length(Locals));
  WasFacts := Copy(Facts, 0, Length(Facts));
  Helpers := Own;
  try
    LynAddTo(Locals, LowerCase(Fn.Names[0]));
    for Item in Fn.Names do SetFact(LowerCase(Item), '', '');
    Item := 'l_' + LowerCase(Fn.Names[0]);
    Vars := '__i: SizeInt; ' + Item + ': TLynVal;';
    Code := '    for __i := 0 to LynB(''count'', [__arr]).IVal - 1 do' + #10 + '    begin' + #10 +
            '      ' + Item + ' := LynElem(__arr, __i);' + #10;
    if Length(Fn.Names) > 1 then
    begin
      LynAddTo(Locals, LowerCase(Fn.Names[1]));
      Idx := 'l_' + LowerCase(Fn.Names[1]);
      Vars := Vars + ' ' + Idx + ': TLynVal;';
      Code := Code + '      ' + Idx + ' := LynInt(__i);' + #10;
    end;
    T := 'TLynVal';
    case Name of
      'map':
        if Node then
        begin
          T := 'TLynNode';
          Vars := Vars + ' __sb: TStringBuilder;';
          Body := PasNode(Fn.Kids[0]);
          Code := '    __sb := TStringBuilder.Create(256);' + #10 + '    try' + #10 + Code +
                  '      __sb.Append(' + Body + '.Html);' + #10 + '    end;' + #10 +
                  '    Result.Html := __sb.ToString;' + #10 + '    finally __sb.Free; end;' + #10;
        end
        else
          Code := '    Result := LynArr;' + #10 + Code + '      Result.Push(' + PasV(Fn.Kids[0]) + ');' + #10 + '    end;' + #10;
      'filter': Code := '    Result := LynArr;' + #10 + Code + '      if ' + PasB(Fn.Kids[0]) + ' then Result.Push(' + Item + ');' + #10 + '    end;' + #10;
      'find': Code := '    Result := LynNull;' + #10 + Code + '      if ' + PasB(Fn.Kids[0]) + ' then Exit(' + Item + ');' + #10 + '    end;' + #10;
      'some': Code := '    Result := LynBool(False);' + #10 + Code + '      if ' + PasB(Fn.Kids[0]) + ' then Exit(LynBool(True));' + #10 + '    end;' + #10;
    else
      Code := '    Result := LynBool(True);' + #10 + Code + '      if not ' + PasB(Fn.Kids[0]) + ' then Exit(LynBool(False));' + #10 + '    end;' + #10;
    end;
    Helpers := Saved;
    Result := Helper(Id + '(const __arr: TLynVal): ' + T, Vars, Code, Own) + '(' + ListPas + ')';
  finally
    Helpers := Saved;
    Locals := Outer;
    Facts := WasFacts;
    Own.Free;
  end;
end;

function TEmitter.PasObj(A: TAst): AnsiString;
var
  I: SizeInt;
begin
  Result := 'LynObj([';
  for I := 0 to High(A.Names) do
  begin
    if I > 0 then Result := Result + ', ';
    if A.Kids[I * 2] <> nil then Result := Result + 'LynB(''str'', [' + PasV(A.Kids[I * 2]) + '])'
    else Result := Result + 'LynStr(' + LynPascalText(A.Names[I]) + ')';
    Result := Result + ', ' + PasV(A.Kids[I * 2 + 1]);
  end;
  Result := Result + '])';
end;

{ A as an argument for a parameter of that type; '' when the type isn't known }
function TEmitter.PasArg(A: TAst; const TypeName: AnsiString): AnsiString;
begin
  case LowerCase(TypeName) of
    'tlynval': Result := PasV(A);
    'string', 'ansistring', 'utf8string': Result := PasV(A) + '.AsStr';
    'integer', 'longint': Result := 'Integer(' + PasV(A) + '.AsInt)';
    'int64', 'sizeint': Result := PasV(A) + '.AsInt';
    'double', 'extended', 'single', 'tdatetime': Result := PasV(A) + '.AsFloat';
    'boolean': Result := PasB(A);
    'tlynnode': Result := PasNode(A);
  else
    Result := PasN(A);
  end;
end;

{ A function call. Native: as Pascal gives it, for the argument of another function; else as a TLynVal }
function TEmitter.PasCall(A: TAst; Native: Boolean): AnsiString;
var
  Low, Name, K, T: AnsiString;
  List, Fn: TAst;
  I: SizeInt;
  F: TProjDecl;
begin
  if A.Op = 'new' then Fail(A.Line, 'new works in handlers, which run in the browser');
  if ListCall(A, Name, List, Fn) then Exit(PasList(Name, List, Fn, False));
  if A.Kids[0].Kind = akIdent then
  begin
    Low := LowerCase(A.Kids[0].Op);
    F := P.Find(Low);
    if LynInList(Locals, Low) then Fail(A.Line, A.Kids[0].Op + ' is a value here, not a function');
    if F = nil then
    begin
      if InList(['state', 'context', 'live', 'call'], Low) then
        Fail(A.Line, Low + '() gives a variable its value before the markup');
      if InList(ONLY_BROWSER, Low) then Fail(A.Line, Low + '() only works in handlers');
      if InList(LIST_CALLS, Low) and (Low <> 'sort') then Fail(A.Line, Low + '() needs a list and a function: ' + Low + '(items, x => ...)');
      if AsLiteralCall(A, K) then
      begin
        if K = 'null' then Exit('LynNull');
        if (Length(A.Kids) = 1) or ((Length(A.Kids) = 2) and (A.Kids[1].Kind = akArr) and (Length(A.Kids[1].Kids) = 0)) then
          if K = 'arr' then Exit('LynArr') else Exit('LynObj');
        if (Length(A.Kids) <> 2) or (A.Kids[1].Kind <> akArr) then Fail(A.Line, A.Kids[0].Op + ' takes a list: ' + A.Kids[0].Op + '([...])');
        Result := '';
        for I := 0 to High(A.Kids[1].Kids) do
        begin
          if I > 0 then Result := Result + ', ';
          Result := Result + PasV(A.Kids[1].Kids[I]);
        end;
        if K = 'arr' then Exit('LynArr([' + Result + '])') else Exit('LynObj([' + Result + '])');
      end;
      if InList(WRAPPERS, Low) and (Length(A.Kids) = 2) then
      begin
        case Low of
          'lynstr', 'lynnodetext': Result := 'LynB(''str'', [' + PasV(A.Kids[1]) + '])';
          'lynint': Result := 'LynB(''asint'', [' + PasV(A.Kids[1]) + '])';
          'lynfloat': Result := 'LynFloat(' + PasV(A.Kids[1]) + '.AsFloat)';
          'lynbool': Result := 'LynBool(' + PasB(A.Kids[1]) + ')';
        else
          Result := PasV(A.Kids[1]);
        end;
        Exit;
      end;
      if BuiltinName(Low) then
      begin
        // Its format settings: markup writes a point and commas everywhere
        if (Low = 'formatfloat') and (Length(A.Kids) = 4) then SetLength(A.Kids, 3);
        Result := '';
        for I := 1 to High(A.Kids) do
        begin
          if I > 1 then Result := Result + ', ';
          Result := Result + PasV(A.Kids[I]);
        end;
        if Result = '' then Result := 'LynB(' + LynPascalText(Low) + ', [])'
        else Result := 'LynB(' + LynPascalText(Low) + ', [' + Result + '])';
        if Native then
        begin
          if InList(['length', 'count', 'pos', 'strtoint', 'strtointdef', 'round', 'trunc', 'ceil', 'floor', 'z_index',
                     'z_index_next', 'z_index_current', 'z_index_release'], Low) then Result := Result + '.AsInt'
          else if InList(['containsstr', 'containstext', 'startswith', 'endswith', 'haskey', 'includes', 'truthy'], Low) then Result := Result + '.Truthy'
          else if InList(['strtofloat', 'strtofloatdef', 'num', 'sum', 'abs', 'min', 'max'], Low) then Result := Result + '.AsFloat'
          else if not InList(['splitstring', 'get', 'keys', 'values', 'entries', 'merge', 'reverse', 'push', 'slice',
                              'concat', 'range', 'json_decode', 'sort', 'coalesce'], Low) then Result := Result + '.AsStr';
        end;
        Exit;
      end;
    end;
    Result := A.Kids[0].Op;
    if Length(A.Kids) > 1 then Result := Result + '(';
    for I := 1 to High(A.Kids) do
    begin
      if I > 1 then Result := Result + ', ';
      T := '';
      if (F <> nil) and (I <= Length(F.Decl.Params)) then T := F.Decl.Params[I - 1].TypeName;
      Result := Result + PasArg(A.Kids[I], T);
    end;
    if Length(A.Kids) > 1 then Result := Result + ')' else Result := Result + '()';
  end
  else if A.Kids[0].Kind = akMember then
  begin
    Low := LowerCase(A.Kids[0].Op);
    if (A.Kids[0].Kids[0].Kind = akIdent) and not LynInList(Locals, LowerCase(A.Kids[0].Kids[0].Op)) then
      Result := A.Kids[0].Kids[0].Op
    else if not InList(VAL_METHODS, Low) then
      Fail(A.Line, '.' + A.Kids[0].Op + '() isn''t available in markup, which the server draws too: use a function such as ' +
        'slice(list, 0, 3), and .' + A.Kids[0].Op + '() only in handlers')
    else
      Result := PasV(A.Kids[0].Kids[0]);
    Result := Result + '.' + A.Kids[0].Op;
    if Length(A.Kids) > 1 then
    begin
      Result := Result + '(';
      for I := 1 to High(A.Kids) do
      begin
        if I > 1 then Result := Result + ', ';
        if I = 1 then T := 'ansistring' else T := '';
        if InList(['getstr', 'getint', 'getfloat', 'getbool', 'has', 'get'], Low) then
        begin
          if I = 2 then
            case Low of
              'getstr': T := 'ansistring';
              'getint': T := 'int64';
              'getfloat': T := 'double';
              'getbool': T := 'boolean';
              'get': T := 'tlynval';
            end;
          Result := Result + PasArg(A.Kids[I], T);
        end
        else
          Result := Result + PasN(A.Kids[I]);
      end;
      Result := Result + ')';
    end;
  end
  else
    Fail(A.Line, 'Only a function with a name can be called here');
  if not Native then Result := 'LynVal(' + Result + ')';
end;

function TEmitter.PasV(A: TAst): AnsiString;
var
  I: SizeInt;
  C, X, Y, B: TAst;
  K: AnsiString;
  N: Int64;
  Code: Integer;
begin
  if FBrowser and not FForm and not Literal(A) and not NodeValue(A) and Closed(A) then
    Exit('__lh' + IntToStr(Hoist(A)));
  if AsCond(A, C, X, Y) then Exit(PasCond(C, X, Y, False));
  if (A.Kind = akIdent) and not LynInList(Locals, LowerCase(A.Op)) and AsLiteralCall(A, K) then
  begin
    if K = 'null' then Exit('LynNull') else if K = 'arr' then Exit('LynArr') else Exit('LynObj');
  end;
  case A.Kind of
    akNull: Result := 'LynNull';
    akBool: Result := 'LynBool(' + A.Op + ')';
    akNum:
      begin
        Val(A.Op, N, Code);
        if (Code = 0) and (Pos('.', A.Op) = 0) and (Pos('e', LowerCase(A.Op)) = 0) then Result := 'LynInt(' + IntToStr(N) + ')'
        else Result := 'LynFloat(' + A.Op + ')';
      end;
    akStr: Result := 'LynStr(' + LynPascalText(A.Op) + ')';
    akIdent:
      if LynInList(Locals, LowerCase(A.Op)) then Result := 'l_' + LowerCase(A.Op)
      else Result := 'LynVal(' + A.Op + ')';
    akMember, akIndex:
      begin
        B := A.Kids[0];
        if A.Kind = akIndex then
        begin
          if (B.Kind = akMember) and (LowerCase(B.Op) = 'at') then Exit('LynElem(' + PasV(B.Kids[0]) + ', ' + PasV(A.Kids[1]) + '.AsInt(-1))');
          if (B.Kind = akMember) and (LowerCase(B.Op) = 'items') then B := B.Kids[0];
          Exit('LynIdx(' + PasV(B) + ', ' + PasV(A.Kids[1]) + ')');
        end;
        Result := 'LynVal(' + PasN(A) + ')';
      end;
    akCall: Result := PasCall(A, False);
    akBin:
      case A.Op of
        'and', 'or', 'xor': Result := 'LynBool(' + PasB(A) + ')';
        '??': Result := PasCond(A.Kids[0], A.Kids[0], A.Kids[1], False);
        'in': Result := 'LynBool(LynIsIn(' + PasV(A.Kids[0]) + ', ' + PasV(A.Kids[1]) + '))';
        '=', '<>', '<', '>', '<=', '>=': Result := 'LynBool(' + PasV(A.Kids[0]) + ' ' + A.Op + ' ' + PasV(A.Kids[1]) + ')';
      else
        Result := '(' + PasV(A.Kids[0]) + ' ' + A.Op + ' ' + PasV(A.Kids[1]) + ')';
      end;
    akNot: Result := 'LynBool(' + PasB(A) + ')';
    akNeg: Result := '(-' + PasV(A.Kids[0]) + ')';
    akArr:
      begin
        if Length(A.Kids) = 0 then Exit('LynArr');
        Result := 'LynArr([';
        for I := 0 to High(A.Kids) do
        begin
          if I > 0 then Result := Result + ', ';
          Result := Result + PasV(A.Kids[I]);
        end;
        Result := Result + '])';
      end;
    akObj: if Length(A.Names) = 0 then Result := 'LynObj' else Result := PasObj(A);
    akJsx: Result := 'LynRaw(' + PasJsx(A.Jsx) + '.Html)';
    akLambda: Fail(A.Line, 'A function can stand here only as the second argument of map(), filter(), find(), some() or every(), or in an on... attribute');
  else
    Fail(A.Line, 'This is a statement, and markup takes values');
  end;
end;

{ As Pascal itself has it, for the arguments of functions this compiler doesn't know }
function TEmitter.PasN(A: TAst): AnsiString;
var
  B, C, X, Y: TAst;
  K: AnsiString;
begin
  if AsCond(A, C, X, Y) then Exit(PasV(A));
  case A.Kind of
    akNum: Result := A.Op;
    akStr: Result := LynPascalText(A.Op);
    akBool: Result := A.Op;
    akIdent:
      if LynInList(Locals, LowerCase(A.Op)) or AsLiteralCall(A, K) then Result := PasV(A) else Result := A.Op;
    akMember:
      begin
        B := A.Kids[0];
        if (B.Kind = akIdent) and not LynInList(Locals, LowerCase(B.Op)) then Exit(B.Op + '.' + A.Op);
        if not InList(VAL_METHODS, LowerCase(A.Op)) then
          Fail(A.Line, 'To read a value of a map, write its name in brackets: [''' + A.Op + '''] instead of .' + A.Op);
        Result := PasV(B) + '.' + A.Op;
      end;
    akIndex:
      begin
        B := A.Kids[0];
        if (B.Kind = akIdent) and not LynInList(Locals, LowerCase(B.Op)) and (D.Body <> nil) and
           (D.Body.VarType(B.Op) <> '') and (D.Body.VarType(B.Op) <> 'tlynval') then
          Result := B.Op + '[' + PasN(A.Kids[1]) + ']'
        else
          Result := PasV(A);
      end;
    akCall: Result := PasCall(A, True);
    akBin:
      if (A.Op = '??') or (A.Op = 'in') then Result := PasV(A)
      else Result := '(' + PasN(A.Kids[0]) + ' ' + A.Op + ' ' + PasN(A.Kids[1]) + ')';
    akNot: Result := '(not ' + PasN(A.Kids[0]) + ')';
    akNeg: Result := '(-' + PasN(A.Kids[0]) + ')';
  else
    Result := PasV(A);
  end;
end;

{ A as markup: a TLynNode }
function TEmitter.PasNode(A: TAst): AnsiString;
var
  C, X, Y, List, Fn: TAst;
  Name: AnsiString;
begin
  if FBrowser and not FForm and NodeValue(A) and Closed(A) then
    Exit('LynKept(' + IntToStr(Keep(A, nil)) + ', __lk' + IntToStr(Keep(A, nil)) + ')');
  if A.Kind = akNull then Exit('LynNodeEmpty');
  if A.Kind = akJsx then Exit(PasJsx(A.Jsx));
  if AsCond(A, C, X, Y) then Exit(PasCond(C, X, Y, True));
  if ListCall(A, Name, List, Fn) and (Name = 'map') then Exit(PasList(Name, List, Fn, True));
  if (A.Kind = akBin) and ((A.Op = 'and') or (A.Op = 'or')) and ScanOf(A).Jsx then
    Fail(A.Line, 'Write if ... then <p>...</p> for markup that depends on a condition');
  Result := 'LynNodeVal(' + PasV(A) + ')';
end;

function TEmitter.PasChildren(N: PJsxNode): AnsiString;
var
  I: SizeInt;
begin
  Result := '';
  for I := 0 to High(N^.Children) do
  begin
    if I > 0 then Result := Result + ', ';
    case N^.Children[I]^.Kind of
      jnText: Result := Result + 'LynNodeText(' + LynPascalText(N^.Children[I]^.TextOrExpr) + ')';
      jnExpr: Result := Result + PasNode(AstOf(N^.Children[I]));
    else
      Result := Result + PasJsx(N^.Children[I]);
    end;
  end;
end;

{ The attributes that Pascal writes: 'name', value, ... }
function PasPair(const Name, Value: AnsiString): AnsiString;
begin
  Result := 'LynStr(' + LynPascalText(Name) + '), ' + Value;
end;

function TEmitter.PasJsx(N: PJsxNode): AnsiString;
var
  I: SizeInt;
  Pairs, V, G: AnsiString;
begin
  case N^.Kind of
    jnText: Exit('LynNodeText(' + LynPascalText(N^.TextOrExpr) + ')');
    jnExpr: Exit(PasNode(AstOf(N)));
    jnFragment: if Length(N^.Children) = 0 then Exit('LynNodeEmpty') else Exit('LynFrag([' + PasChildren(N) + '])');
  end;
  if N^.IsComponent then Exit(PasComponent(N));
  Pairs := '';
  G := Guard;
  if FBrowser then UnderPermission(N);
  for I := 0 to High(N^.Attrs) do
  begin
    if IsHandlerName(N^.Attrs[I].Name) then Continue;
    case N^.Attrs[I].Kind of
      jakBoolTrue: V := 'LynBool(True)';
      jakString: V := 'LynStr(' + LynPascalText(N^.Attrs[I].Value) + ')';
    else
      V := PasV(AttrAst(N, I));
    end;
    if Pairs <> '' then Pairs := Pairs + ', ';
    Pairs := Pairs + PasPair(N^.Attrs[I].Name, V);
  end;
  if Pairs = '' then Pairs := 'LynObj' else Pairs := 'LynObj([' + Pairs + '])';
  if Length(N^.Children) = 0 then Result := 'LynH(''' + N^.Tag + ''', ' + Pairs + ')'
  else Result := 'LynH(''' + N^.Tag + ''', ' + Pairs + ', [' + PasChildren(N) + '])';
  Guard := G;
end;

function TEmitter.PasComponent(N: PJsxNode): AnsiString;
var
  I: SizeInt;
  Pairs, V, Call: AnsiString;
  Own, Saved: TStringList;
  F: TProjDecl;
begin
  F := P.Find(N^.Tag);
  if FBrowser and not FForm and not CompInBrowser(N) and not JsxInBrowser(N) and
     ((F = nil) or not P.BrowserForm(F)) then
    Exit('LynKept(' + IntToStr(Keep(nil, N)) + ', __lk' + IntToStr(Keep(nil, N)) + ')');
  Own := TStringList.Create;
  Saved := Helpers;
  if FBrowser then Helpers := Own;
  try
    Pairs := '';
    for I := 0 to High(N^.Attrs) do
    begin
      if IsHandlerName(N^.Attrs[I].Name) or (N^.Attrs[I].Name = 'key') then Continue;
      case N^.Attrs[I].Kind of
        jakBoolTrue: V := 'LynBool(True)';
        jakString: V := 'LynStr(' + LynPascalText(N^.Attrs[I].Value) + ')';
      else
        V := PasV(AttrAst(N, I));
      end;
      if Pairs <> '' then Pairs := Pairs + ', ';
      Pairs := Pairs + PasPair(N^.Attrs[I].Name, V);
    end;
    if Length(N^.Children) > 0 then
    begin
      V := 'LynRaw(LynFrag([';
      if FBrowser then V := V + PasChildren(N)
      else
        for I := 0 to High(N^.Children) do
        begin
          if I > 0 then V := V + ', ';
          V := V + StaticNode(N^.Children[I]);
        end;
      V := V + ']).Html)';
      if Pairs <> '' then Pairs := Pairs + ', ';
      Pairs := Pairs + PasPair('children', V);
    end;
    if Pairs = '' then Pairs := 'LynObj' else Pairs := 'LynObj([' + Pairs + '])';
    // Typed parameters come from the props too: see __lyn_render_ in lyn_file_compiler
    if (F <> nil) and not ((Length(F.Decl.Params) = 1) and SameText(F.Decl.Params[0].TypeName, 'TLynVal') and SameText(F.Decl.Params[0].Name, 'props')) then
      Call := '__lyn_render_' + F.Decl.Name + '(' + Pairs + ')'
    else
      Call := N^.Tag + '(' + Pairs + ')';
    if not FBrowser then Exit(Call);
    Helpers := Saved;
    Inc(NextId);
    Result := Helper('__lyn_c_' + IntToStr(NextId) + ': TLynNode', '',
      '    LynPlainEnter;' + #10 + '    try Result := ' + Call + ' finally LynPlainLeave end;' + #10, Own) + '()';
  finally
    Helpers := Saved;
    Own.Free;
  end;
end;

{ ---- JavaScript ---- }

function TEmitter.JsB(A: TAst): AnsiString;
var
  G: AnsiString;
begin
  if A.Kind = akBool then Exit(A.Op);
  if A.Kind = akNot then Exit('!' + JsB(A.Kids[0]));
  if not Closed(A) or FForm or Literal(A) then
  begin
    if (A.Kind = akBin) and ((A.Op = 'and') or (A.Op = 'or') or (A.Op = 'xor')) then
    begin
      if A.Op <> 'xor' then
      begin
        Result := '(' + JsB(A.Kids[0]) + IfThen(A.Op = 'and', ' && ', ' || ');
        G := Guard;
        Under(MayBe(A.Kids[0], A.Op = 'and'));
        Result := Result + JsB(A.Kids[1]) + ')';
        Guard := G;
        Exit;
      end;
      Exit('(' + JsB(A.Kids[0]) + ' !== ' + JsB(A.Kids[1]) + ')');
    end;
    if (A.Kind = akBin) and InList(['=', '<>', '<', '>', '<=', '>=', 'in'], A.Op) then Exit(Js(A));
  end;
  Result := '__pe.php.bool(' + Js(A) + ')';
end;

function TEmitter.JsObj(A: TAst): AnsiString;
var
  I: SizeInt;
  Plain: Boolean;
begin
  Plain := True;
  for I := 0 to High(A.Names) do
    if (A.Kids[I * 2] <> nil) or (A.Names[I] = '__proto__') or ((A.Names[I] <> '') and (A.Names[I][1] in ['0'..'9'])) then Plain := False;
  if Plain then Result := '({' else Result := '__pe.php.object([';
  for I := 0 to High(A.Names) do
  begin
    if I > 0 then Result := Result + ', ';
    if Plain then Result := Result + JsText(A.Names[I]) + ': ' + Js(A.Kids[I * 2 + 1])
    else if A.Kids[I * 2] <> nil then Result := Result + '[' + Pe('str') + '(' + Js(A.Kids[I * 2]) + '), ' + Js(A.Kids[I * 2 + 1]) + ']'
    else Result := Result + '[' + JsText(A.Names[I]) + ', ' + Js(A.Kids[I * 2 + 1]) + ']';
  end;
  if Plain then Result := Result + '})' else Result := Result + '])';
end;

function TEmitter.JsIdent(A: TAst): AnsiString;
var
  Low, Root: AnsiString;
  R: TReactiveVar;
begin
  Low := LowerCase(A.Op);
  if LynInList(Locals, Low) then
  begin
    // the row itself goes somewhere: all of it can be read there
    if RowOf(A) >= 0 then Hoists[RowOf(A)].Rows := False;
    Exit('$' + Low);
  end;
  if IsState(Low, R) then
  begin
    if R.Kind = 'call' then
      Fail(A.Line, R.Name + ' is a request: read ' + R.Name + '[''data''], [''loading''], [''error''], [''status''], [''code''] or [''progress'']');
    Exit('s.' + R.Name);
  end;
  if IsComputed(Low) then
  begin
    if Computed.IndexOf(Low) < 0 then Computed.Add(Low);
    SetLength(Uses_, Length(Uses_) + 1);
    Uses_[High(Uses_)].Field := Low;
    Uses_[High(Uses_)].Guard := Guard;
    Exit('$_' + Low + '(s, p)');
  end;
  if FForm and (Low = 'props') then Exit('p.props');
  Root := SameName(BROWSER_ROOTS, A.Op);
  if FHandler and (Root <> '') then Exit(Root);
  if FForm then
    Fail(A.Line, 'the browser doesn''t know ' + A.Op + ', which is the server''s');
  if FHandler and (P.Find(Low) <> nil) then Exit(JsCall(A));
  Fail(A.Line, A.Op + ' isn''t known here');
end;

function TEmitter.JsMember(A: TAst): AnsiString;
var
  Low, B: AnsiString;
begin
  Low := LowerCase(A.Op);
  if (A.Kids[0].Kind = akIdent) and (LowerCase(A.Kids[0].Op) = 'result') then Fail(A.Line, 'Result has no parts here');
  B := Js(A.Kids[0]);
  case Low of
    'len': Exit(Pe('length') + '(' + B + ')');
    'isnull': Exit(Pe('eq') + '(' + B + ', null)');
    'truthy', 'asbool': Exit('__pe.php.bool(' + B + ')');
    'asstr': Exit(Pe('str') + '(' + B + ')');
    'asint': Exit(Pe('asint') + '(' + B + ')');
    'asfloat': Exit(Pe('num') + '(' + B + ')');
    'keys': Exit(Pe('keys') + '(' + B + ')');
    'tojson': Exit('__pe.php.json(' + B + ')');
    'clone': Exit('__pe.php.copy(' + B + ')');
  end;
  if not FHandler then
    Fail(A.Line, 'To read a value of a map, write its name in brackets: [''' + A.Op + '''] instead of .' + A.Op);
  Result := B + '?.' + BrowserMember(A.Op);
end;

{ Browser: the call goes to the browser's own function (setTimeout, addEventListener), so a function in it may wait }
function TEmitter.JsArgs(A: TAst; From: Integer; Browser: Boolean): AnsiString;
var
  I: SizeInt;
begin
  Result := '';
  for I := From to High(A.Kids) do
  begin
    if I > From then Result := Result + ', ';
    if A.Kids[I] <> nil then FLetsWait := Browser and (A.Kids[I].Kind = akLambda) and (A.Kids[I].Flag or (A.Kids[I].Kids[0].Kind = akCall));
    Result := Result + Js(A.Kids[I]);
    FLetsWait := False;
  end;
end;

{ x.GetStr('name') and the other methods of TLynVal; anything else is the browser's own, in handlers }
function TEmitter.JsMethod(A: TAst): AnsiString;
var
  M: TAst;
  Low, B, X, Def: AnsiString;
begin
  M := A.Kids[0];
  Low := LowerCase(M.Op);
  if InList(['getstr', 'getint', 'getfloat', 'getbool', 'get', 'has'], Low) and (Length(A.Kids) >= 2) and RowField(M.Kids[0], A.Kids[1], B) then
  else B := Js(M.Kids[0]);
  if InList(['getstr', 'getint', 'getfloat', 'getbool', 'get', 'has'], Low) and (Length(A.Kids) >= 2) then
  begin
    X := Js(A.Kids[1]);
    if Low = 'has' then Exit(Pe('haskey') + '(' + B + ', ' + X + ')');
    Def := '';
    if Length(A.Kids) > 2 then Def := ', ' + Js(A.Kids[2]);
    case Low of
      'get': Exit(Pe('get') + '(' + B + ', ' + X + Def + ')');
      'getstr': Exit(Pe('asstr') + '(' + Pe('at') + '(' + B + ', ' + X + ')' + Def + ')');
      'getint': Exit(Pe('asint') + '(' + Pe('at') + '(' + B + ', ' + X + ')' + Def + ')');
      'getfloat': Exit(Pe('num') + '(' + Pe('at') + '(' + B + ', ' + X + ')' + Def + ')');
    else
      if Def = '' then Def := ', false';
      Exit('__pe.php.bool(' + Pe('get') + '(' + B + ', ' + X + Def + '))');
    end;
  end;
  case Low of
    'asstr': Exit(Pe('asstr') + '(' + B + ', ' + JsArgs(A, 1) + ')');
    'asint': Exit(Pe('asint') + '(' + B + ', ' + JsArgs(A, 1) + ')');
    'asfloat': Exit(Pe('num') + '(' + B + ', ' + JsArgs(A, 1) + ')');
    'len', 'isnull', 'truthy', 'asbool', 'keys', 'tojson', 'clone': if Length(A.Kids) = 1 then Exit(JsMember(M));
    'push':
      if FSlice or FHandler then
      begin
        if Length(A.Kids) <> 2 then Fail(A.Line, 'Push() takes one value');
        Exit(B + '.push(' + Js(A.Kids[1]) + ')');
      end;
    'del': if FSlice or FHandler then Exit('__pe.php.delKey(' + B + ', ' + JsArgs(A, 1) + ')');
  end;
  if FSlice or not FHandler then
    Fail(A.Line, '.' + M.Op + '() isn''t available in markup, which the server draws too: use a function such as slice(list, 0, 3)');
  Result := B + '?.' + BrowserMember(M.Op) + '?.(' + JsArgs(A, 1, True) + ')';
end;

function TEmitter.JsLambda(A: TAst): AnsiString;
var
  Outer, OuterDecl: TStringArray;
  I: SizeInt;
  Ps, Body, T, F: AnsiString;
  WasNo: Integer;
  WasAwait, KeepRows: Boolean;
  WasFacts: TFacts;
  WasRows: TRowNames;
begin
  Outer := Copy(Locals, 0, Length(Locals));
  OuterDecl := Declared;
  Declared := nil;
  WasFacts := Copy(Facts, 0, Length(Facts));
  WasRows := Copy(RowNames, 0, Length(RowNames));
  // It may run later, when a variable is something else
  for I := 0 to High(Often) do
  begin
    AtAnyTime(Often[I], T, F);
    SetFact(Often[I], T, F);
  end;
  KeepRows := FKeepRows;
  FKeepRows := False;
  WasNo := FNoAwait;
  WasAwait := FAwaits;
  if FLetsWait and FHandler and not FSlice then FNoAwait := 0 else Inc(FNoAwait);
  FLetsWait := False;
  FAwaits := False;
  try
    Ps := '';
    for I := 0 to High(A.Names) do
    begin
      LynAddTo(Locals, LowerCase(A.Names[I]));
      LynAddTo(Declared, LowerCase(A.Names[I]));
      SetFact(LowerCase(A.Names[I]), '', '');
      if not KeepRows then SetRow(LowerCase(A.Names[I]), -1);
      if I > 0 then Ps := Ps + ', ';
      Ps := Ps + '$' + LowerCase(A.Names[I]);
    end;
    if A.Flag then
    begin
      if not FHandler then Fail(A.Line, 'A function in markup gives a value: x => x[''name''], without begin and end');
      Body := '{ ' + JsStatement(A.Kids[0]) + ' }';
    end
    else
    begin
      Body := Js(A.Kids[0]);
      if (Body <> '') and (Body[1] = '{') then Body := '(' + Body + ')';
    end;
    Result := '(' + Ps + ') => ' + Body;
    if FAwaits then Result := 'async ' + Result;
  finally
    Facts := WasFacts;
    RowNames := WasRows;
    FNoAwait := WasNo;
    FAwaits := WasAwait;
    Locals := Outer;
    Declared := OuterDecl;
  end;
end;

function TEmitter.JsCall(A: TAst): AnsiString;
var
  Low, Name, K, Args: AnsiString;
  List, Fn, Callee: TAst;
  F: TProjDecl;
  R: TReactiveVar;
  I: SizeInt;
begin
  if A.Kind = akIdent then Callee := A else Callee := A.Kids[0];
  if (A.Kind = akCall) and ListCall(A, Name, List, Fn) then
  begin
    Inc(FNoAwait);
    try
      Result := Pe(Name) + '(' + Js(List) + ', ' + JsLambda(Fn) + ')';
    finally
      Dec(FNoAwait);
    end;
    Exit;
  end;
  if A.Op = 'new' then
  begin
    Name := SameName(BROWSER_CLASSES, Callee.Op);
    if Name = '' then Fail(A.Line, 'new ' + Callee.Op + '() isn''t available here');
    if FSlice or not FHandler then Fail(A.Line, 'new ' + Name + '() only works in handlers');
    Exit('new ' + Name + '(' + JsArgs(A, 1, True) + ')');
  end;
  if Callee.Kind = akMember then
  begin
    Result := JsMethod(A);
    if (A.Op = 'await') and FHandler and (FNoAwait = 0) then begin FAwaits := True; Result := '(await ' + Result + ')'; end;
    Exit;
  end;
  // props['onPick'](item): the handler of the component that uses this one
  if (Callee.Kind = akIndex) and Callee.Kids[0].IsName('props') and (Callee.Kids[1].Kind = akStr) and IsHandlerName(Callee.Kids[1].Op) then
  begin
    if not FHandler then Fail(A.Line, 'A handler is called in a handler');
    if not FForm then Exit('null');
    Args := JsArgs(A, 1);
    if Args = '' then Args := 'undefined';
    Exit(Pe('call') + '(' + Pe('at') + '(p.props, ' + JsText(Callee.Kids[1].Op) + '), null, s, p, ' + Args + ')');
  end;
  if Callee.Kind <> akIdent then Fail(A.Line, 'Only a function with a name can be called here');
  Low := LowerCase(Callee.Op);
  if LynInList(Locals, Low) then Exit(Pe('call') + '($' + Low + ', null' + IfThen(Length(A.Kids) > 1, ', ', '') + JsArgs(A, 1) + ')');
  F := P.Find(Low);
  if F <> nil then
  begin
    if F.Decl.Kind in [dkComponent, dkPage, dkLayout, dkNotFound] then
      Fail(A.Line, 'Write a component as a tag: <' + F.Decl.Name + ' />');
    if F.Decl.Kind = dkRoute then Fail(A.Line, F.Decl.Name + '() answers a URL: a handler can''t call it');
    if (F.Decl.Kind = dkRpc) then
    begin
      if not FHandler or FSlice then
        Fail(A.Line, F.Decl.Name + '() runs on the server, and what it is given here changes in the browser: call it in a handler and keep what it gives in state');
      if FNoAwait > 0 then
        Fail(A.Line, F.Decl.Name + '() runs on the server and is waited for, which isn''t possible inside this function: use a for loop');
      FAwaits := True;
      Needs.Server := True;
      Need(Needs.Rpcs, F.Decl.Name);
      Args := '';
      if A.Kind = akCall then Args := JsArgs(A, 1);
      Exit('(await __lyn.callServer(' + JsText(F.Decl.Name) + ', [' + Args + ']))');
    end;
    // A function of the project
    if F.Decl.HasAuth or F.Decl.IsPublic or (F.Decl.PermKey <> '') then
      Fail(A.Line, F.Decl.Name + '() has a guard, so it stays on the server: put // @Rpc above it to call it from here');
    if not P.BrowserFunction(F) then
      Fail(A.Line, F.Decl.Name + '() can''t run in the browser: ' + F.FormState + '. Put // @Rpc and who may call it above it, or work out its value before the markup');
    Need(Needs.Assets, 'fn:' + Low);
    Args := '';
    if A.Kind = akCall then Args := JsArgs(A, 1);
    Exit('__lynF[' + JsText(Low) + '](' + Args + ')');
  end;
  if (A.Kind = akCall) and AsLiteralCall(A, K) then
  begin
    if K = 'null' then Exit('null');
    if Length(A.Kids) = 1 then if K = 'arr' then Exit('[]') else Exit('({})');
    if A.Kids[1].Kind <> akArr then Fail(A.Line, Callee.Op + ' takes a list');
    if K = 'arr' then Exit(Js(A.Kids[1]));
    if Odd(Length(A.Kids[1].Kids)) then Fail(A.Line, 'LynObj takes pairs: a key, then its value');
    Result := '__pe.php.object([';
    I := 0;
    while I < Length(A.Kids[1].Kids) do
    begin
      if I > 0 then Result := Result + ', ';
      Result := Result + '[' + Pe('str') + '(' + Js(A.Kids[1].Kids[I]) + '), ' + Js(A.Kids[1].Kids[I + 1]) + ']';
      Inc(I, 2);
    end;
    Exit(Result + '])');
  end;
  if InList(WRAPPERS, Low) and (Length(A.Kids) = 2) then
    case Low of
      'lynstr', 'lynnodetext': Exit(Pe('str') + '(' + Js(A.Kids[1]) + ')');
      'lynint': Exit(Pe('asint') + '(' + Js(A.Kids[1]) + ')');
      'lynfloat': Exit(Pe('num') + '(' + Js(A.Kids[1]) + ')');
      'lynbool': Exit(JsB(A.Kids[1]));
    else
      Exit(Js(A.Kids[1]));
    end;
  if Low = 'navigate' then
  begin
    if not FHandler then Fail(A.Line, 'navigate() only works in handlers; the server uses LynPageRedirect');
    Needs.Nav := True;
    if Length(A.Kids) > 2 then Exit('__lyn.navigate(' + Pe('str') + '(' + Js(A.Kids[1]) + '), ' + Js(A.Kids[2]) + ')');
    Exit('__lyn.navigate(' + Pe('str') + '(' + JsArgs(A, 1) + '))');
  end;
  if (Low = 'refetch') and FHandler and (Length(A.Kids) = 2) and (A.Kids[1].Kind = akIdent) and IsState(LowerCase(A.Kids[1].Op), R) and (R.Kind = 'call') then
  begin
    K := '0';
    I := 0;
    while (I <= High(D.Reactive)) and (D.Reactive[I].Name <> R.Name) do
    begin
      if D.Reactive[I].Kind = 'call' then K := IntToStr(StrToInt(K) + 1);
      Inc(I);
    end;
    Exit('s.__call(' + K + ')');
  end;
  if Low = 'lynurlencode' then Exit(Pe('urlencode') + '(' + JsArgs(A, 1) + ')');
  if InList(ONLY_BROWSER, Low) and not FHandler then Fail(A.Line, Low + '() only works in handlers');
  if BuiltinName(Low) then
  begin
    if (Low = 'formatfloat') and (Length(A.Kids) = 4) then SetLength(A.Kids, 3);
    if InList(LIST_CALLS, Low) and (Low <> 'sort') then Fail(A.Line, Low + '() needs a list and a function: ' + Low + '(items, x => ...)');
    Args := '';
    if A.Kind = akCall then Args := JsArgs(A, 1);
    Exit(Pe(Low) + '(' + Args + ')');
  end;
  Name := SameName(BROWSER_CALLS, Callee.Op);
  if FHandler and not FSlice and (Name <> '') then
  begin
    Result := Name + '(' + JsArgs(A, 1, True) + ')';
    if (A.Op = 'await') and (FNoAwait = 0) then begin FAwaits := True; Result := '(await ' + Result + ')'; end;
    Exit;
  end;
  if InList(['is_allowed', 'isallowed', 'can'], Low) then
    Fail(A.Line, Low + '() is answered by the server: give it a value that doesn''t depend on state');
  if FHandler and not FSlice then
    Fail(A.Line, Callee.Op + '() runs on the server: put // @Rpc and who may call it (// @Public, // @Auth, // @Permission(...)) above it, or take its value before the markup')
  else
    Fail(A.Line, Callee.Op + '() runs on the server, and what it is given here changes in the browser');
end;

function TEmitter.Js(A: TAst): AnsiString;
var
  C, X, Y, B: TAst;
  K: AnsiString;
  I: SizeInt;
  R: TReactiveVar;
  V: Boolean;
  Fn, G: AnsiString;
begin
  if A = nil then Exit('null');
  if not FForm and not Literal(A) and not (A.Kind in [akJsx, akLambda]) and Closed(A) and
     not ((A.Kind = akIndex) and A.Kids[0].IsName('props') and (A.Kids[1].Kind = akStr) and IsHandlerName(A.Kids[1].Op)) then
  begin
    if NodeValue(A) then Fail(A.Line, 'Markup made by Pascal can stand between tags, not here');
    Result := 'p.h' + IntToStr(Hoist(A));
    Exit;
  end;
  if AsCond(A, C, X, Y) then
  begin
    if ConstCond(C, V) then if V then Exit(Js(X)) else Exit(Js(Y));
    G := Guard;
    Result := '(' + JsB(C) + ' ? ';
    Under(MayBe(C, True));
    Result := Result + Js(X) + ' : ';
    Guard := G;
    Under(MayBe(C, False));
    Result := Result + Js(Y) + ')';
    Guard := G;
    Exit;
  end;
  if (A.Kind = akIdent) and not LynInList(Locals, LowerCase(A.Op)) and AsLiteralCall(A, K) then
    if K = 'null' then Exit('null') else if K = 'arr' then Exit('[]') else Exit('({})');
  case A.Kind of
    akNull: Result := 'null';
    akBool: Result := A.Op;
    akNum: Result := A.Op;
    akStr: Result := JsText(A.Op);
    akIdent: Result := JsIdent(A);
    akMember: Result := JsMember(A);
    akIndex:
      begin
        B := A.Kids[0];
        if (B.Kind = akIdent) and not LynInList(Locals, LowerCase(B.Op)) and IsState(LowerCase(B.Op), R) and (R.Kind = 'call') then
        begin
          if (A.Kids[1].Kind <> akStr) or not InList(CALL_FIELDS, A.Kids[1].Op) then
            Fail(A.Line, R.Name + ' has ''data'', ''loading'', ''error'', ''status'', ''code'', ''progress'' and ''errorData''');
          Exit('s[' + JsText(R.Name + '.' + A.Kids[1].Op) + ']');
        end;
        if (B.Kind = akMember) and (LowerCase(B.Op) = 'at') then Exit(Pe('elem') + '(' + Js(B.Kids[0]) + ', ' + Js(A.Kids[1]) + ')');
        if (B.Kind = akMember) and (LowerCase(B.Op) = 'items') then B := B.Kids[0];
        if RowField(B, A.Kids[1], G) then Exit(Pe('at') + '(' + G + ', ' + Js(A.Kids[1]) + ')');
        Result := Pe('at') + '(' + Js(B) + ', ' + Js(A.Kids[1]) + ')';
      end;
    akCall: Result := JsCall(A);
    akBin:
      begin
        case A.Op of
          'and', 'or', 'xor': Exit(JsB(A));
          '??': Exit(Pe('nullor') + '(' + Js(A.Kids[0]) + ', () => ' + Js(A.Kids[1]) + ')');
          '+': Fn := 'add';
          '-': Fn := 'sub';
          '*': Fn := 'mul';
          '/': Fn := 'div';
          'div': Fn := 'idiv';
          'mod': Fn := 'mod';
          '=': Fn := 'eq';
          '<>': Exit('!' + Pe('eq') + '(' + Js(A.Kids[0]) + ', ' + Js(A.Kids[1]) + ')');
          '<': Fn := 'lt';
          '>': Fn := 'gt';
          '<=': Fn := 'le';
          '>=': Fn := 'ge';
        else
          Fn := 'isin';
        end;
        Result := Pe(Fn) + '(' + Js(A.Kids[0]) + ', ' + Js(A.Kids[1]) + ')';
      end;
    akNot: Result := JsB(A);
    akNeg: if A.Kids[0].Kind = akNum then Result := '(-' + A.Kids[0].Op + ')' else Result := Pe('neg') + '(' + Js(A.Kids[0]) + ')';
    akArr:
      begin
        Result := '[';
        for I := 0 to High(A.Kids) do
        begin
          if I > 0 then Result := Result + ', ';
          Result := Result + Js(A.Kids[I]);
        end;
        Result := Result + ']';
      end;
    akObj: Result := JsObj(A);
    akJsx: Result := JsJsx(A.Jsx);
    akLambda: Result := JsLambda(A);
  else
    Fail(A.Line, 'This is a statement, and a value is needed');
  end;
end;

{ A between tags }
function TEmitter.JsNode(A: TAst): AnsiString;
var
  C, X, Y, List, Fn: TAst;
  Name, G, Cond: AnsiString;
  V: Boolean;
  Outer: TStringArray;
  WasFacts: TFacts;
  WasRows: TRowNames;
  I: SizeInt;
  Of_: Integer;
begin
  if A.Kind = akNull then Exit('null');
  if A.Kind = akJsx then Exit(JsJsx(A.Jsx));
  if NodeValue(A) then
  begin
    if FForm then
    begin
      if A.Kind = akIndex then Exit(Pe('at') + '(p.props, "children")');
      Fail(A.Line, 'it shows markup made by Pascal, which only the server has');
    end;
    if not Closed(A) then
      Fail(A.Line, 'This markup is made by Pascal, and what it is made from changes in the browser: write the markup here, or make it a component');
    Exit(Pe('keep') + '(p.$i, ' + IntToStr(Keep(A, nil)) + ')');
  end;
  if AsCond(A, C, X, Y) then
  begin
    if ConstCond(C, V) then if V then Exit(JsNode(X)) else Exit(JsNode(Y));
    G := Guard;
    Cond := JsB(C);
    Under(MayBe(C, True));
    Result := '(' + Cond + ' ? ' + JsNode(X);
    Guard := G;
    Under(MayBe(C, False));
    Result := Result + ' : ' + JsNode(Y) + ')';
    Guard := G;
    Exit;
  end;
  if ListCall(A, Name, List, Fn) and (Name = 'map') then
  begin
    Result := Pe('map') + '(' + JsRows(List, Of_) + ', (';
    Outer := Copy(Locals, 0, Length(Locals));
    WasFacts := Copy(Facts, 0, Length(Facts));
    WasRows := Copy(RowNames, 0, Length(RowNames));
    try
      for I := 0 to High(Fn.Names) do
      begin
        LynAddTo(Locals, LowerCase(Fn.Names[I]));
        SetFact(LowerCase(Fn.Names[I]), '', '');
        if I = 0 then SetRow(LowerCase(Fn.Names[I]), Of_) else SetRow(LowerCase(Fn.Names[I]), -1);
        if I > 0 then Result := Result + ', ';
        Result := Result + '$' + LowerCase(Fn.Names[I]);
      end;
      if Fn.Flag then Fail(Fn.Line, 'The function given to map() here gives markup: x => <li>...</li>, without begin and end');
      Result := Result + ') => ' + JsNode(Fn.Kids[0]) + ')';
    finally
      Locals := Outer;
      Facts := WasFacts;
      RowNames := WasRows;
    end;
    Exit;
  end;
  Result := Js(A);
  if not Literal(A) or (A.Kind = akNum) then Result := Pe('show') + '(' + Result + ')';
end;

function TEmitter.JsChild(N: PJsxNode): AnsiString;
begin
  case N^.Kind of
    jnText: Result := JsText(N^.TextOrExpr);
    jnExpr: Result := JsNode(AstOf(N));
  else
    Result := JsJsx(N);
  end;
end;

{ An attribute's value: a number as the server writes it }
function TEmitter.JsAttr(A: TAst): AnsiString;
begin
  Result := Js(A);
  if not Literal(A) or (A.Kind = akNum) then Result := Pe('show') + '(' + Result + ')';
end;

function TEmitter.JsJsx(N: PJsxNode): AnsiString;
var
  I: SizeInt;
  Obj, V, Gate, Content, G: AnsiString;
begin
  Content := '';
  case N^.Kind of
    jnText, jnExpr: Exit(JsChild(N));
    jnFragment:
      begin
        Result := '[';
        for I := 0 to High(N^.Children) do
        begin
          if I > 0 then Result := Result + ', ';
          Result := Result + JsChild(N^.Children[I]);
        end;
        Exit(Result + ']');
      end;
  end;
  if N^.IsComponent then Exit(JsComponent(N));
  Obj := '';
  Gate := '';
  G := Guard;
  for I := 0 to High(N^.Attrs) do
    if LowerCase(N^.Attrs[I].Name) = 'permission' then
    begin
      if FForm then Fail(N^.Attrs[I].Line, 'its markup asks for a permission, which only the server can answer');
      if N^.Attrs[I].Kind <> jakString then Fail(N^.Attrs[I].Line, 'permission needs its key as a text: permission="posts.edit"');
      Gate := 'p.h' + IntToStr(HoistIndex(Allowed(N^.Attrs[I].Value), False)) + ' ? ';
      UnderPermission(N);
    end;
  for I := 0 to High(N^.Attrs) do
  begin
    if LowerCase(N^.Attrs[I].Name) = 'permission' then Continue;
    case N^.Attrs[I].Kind of
      jakBoolTrue: V := 'true';
      jakString: V := JsText(N^.Attrs[I].Value);
    else
      if IsHandlerName(N^.Attrs[I].Name) then V := JsHandler(AttrAst(N, I), N^.Attrs[I].Line)
      else if NodeValue(AttrAst(N, I)) and (LowerCase(N^.Attrs[I].Name) = 'html') and not FForm then
        V := 'p.h' + IntToStr(HoistIndex('LynStr(LynNodeVal(' + PasV(AttrAst(N, I)) + ').Html)', False))
      else V := JsAttr(AttrAst(N, I));
    end;
    // The server writes it as the content, so that is what the browser has to find there
    if SameText(N^.Tag, 'textarea') and (N^.Attrs[I].Name = 'value') then Content := ', ' + Pe('show') + '(' + V + ')';
    if Obj <> '' then Obj := Obj + ', ';
    Obj := Obj + JsText(N^.Attrs[I].Name) + ': ' + V;
  end;
  Result := '__pe.h(' + JsText(N^.Tag) + ', ' + IfThen(Obj = '', 'null', '{' + Obj + '}');
  if Content <> '' then Result := Result + Content
  else for I := 0 to High(N^.Children) do Result := Result + ', ' + JsChild(N^.Children[I]);
  Result := Result + ')';
  Guard := G;
  if Gate <> '' then Result := '(' + Gate + Result + ' : null)';
end;

function TEmitter.JsComponent(N: PJsxNode): AnsiString;
var
  F: TProjDecl;
  I: SizeInt;
  Obj, V, Kids, Key: AnsiString;
begin
  F := P.Find(N^.Tag);
  if (F = nil) or not P.BrowserForm(F) then
  begin
    if not FForm and not CompInBrowser(N) and not JsxInBrowser(N) then
      Exit(Pe('keep') + '(p.$i, ' + IntToStr(Keep(nil, N)) + ')');
    if F = nil then Fail(N^.Line, '<' + N^.Tag + '> isn''t a component of this project''s .lynpa files, so the browser can''t draw it, and here it would have to');
    Fail(N^.Line, '<' + N^.Tag + '> is drawn again by the browser here, and it can''t be: ' + F.FormState);
  end;
  Needs.Components := True;
  Needs.Blocks := True;
  Need(Needs.Assets, 'comp:' + F.Decl.Name);
  Obj := '';
  Key := '';
  for I := 0 to High(N^.Attrs) do
  begin
    case N^.Attrs[I].Kind of
      jakBoolTrue: V := 'true';
      jakString: V := JsText(N^.Attrs[I].Value);
    else
      if IsHandlerName(N^.Attrs[I].Name) then V := JsHandler(AttrAst(N, I), N^.Attrs[I].Line)
      else V := Js(AttrAst(N, I));
    end;
    if N^.Attrs[I].Name = 'key' then begin Key := V; Continue; end;
    if Obj <> '' then Obj := Obj + ', ';
    Obj := Obj + JsText(N^.Attrs[I].Name) + ': ' + V;
  end;
  Kids := '';
  for I := 0 to High(N^.Children) do
  begin
    if I > 0 then Kids := Kids + ', ';
    Kids := Kids + JsChild(N^.Children[I]);
  end;
  Result := '__pe.c(__lynC[' + JsText(F.Decl.Name) + '], {' + Obj + '}';
  if Length(N^.Children) > 0 then Result := Result + ', [' + Kids + ']' else if Key <> '' then Result := Result + ', undefined';
  if Key <> '' then Result := Result + ', ' + Key;
  Result := Result + ')';
end;

{ ---- statements ---- }

function TEmitter.JsHandler(A: TAst; Line: Integer): AnsiString;
var
  Outer, OuterDecl: TStringArray;
  WasHandler, WasAwait: Boolean;
  WasFacts, WasAnyTime: TFacts;
  WasRows: TRowNames;
  WasLoose, WasOften: TStringArray;
  WasGuard: AnsiString;
  Body, Param, More: AnsiString;
  I: SizeInt;
  E: TAst;
  WasNo: Integer;
begin
  // onClick={props['onPick']}: the handler itself is handed on
  E := A;
  if (E.Kind = akLambda) and (Length(E.Names) = 0) and E.Flag and (E.Op = '') and (Length(E.Kids[0].Kids) = 1) and
     (E.Kids[0].Kids[0].Kind = akExpr) then E := E.Kids[0].Kids[0].Kids[0];
  if E.Kind = akNull then Exit('null');
  if (E.Kind = akIndex) and E.Kids[0].IsName('props') and (E.Kids[1].Kind = akStr) then
  begin
    if not IsHandlerName(E.Kids[1].Op) then Fail(E.Line, 'A handler given as a prop has a name that starts with on: onPick');
    if not FForm then Exit('null'); // it was given none, or the browser would draw this component
    Exit(Pe('at') + '(p.props, ' + JsText(E.Kids[1].Op) + ')');
  end;
  if A.Kind <> akLambda then Fail(Line, 'A handler is a function: onClick={procedure begin ... end} or onClick={e => ...}');
  Outer := Copy(Locals, 0, Length(Locals));
  OuterDecl := Declared;
  WasHandler := FHandler;
  WasAwait := FAwaits;
  WasNo := FNoAwait;
  FHandler := True;
  FAwaits := False;
  FNoAwait := 0;
  Declared := nil;
  WasFacts := Facts;
  WasRows := Copy(RowNames, 0, Length(RowNames));
  WasGuard := Guard;
  WasLoose := Loose;
  WasOften := Often;
  Facts := nil;
  WasAnyTime := AnyTime;
  LynSetOften(A.Kids[0], Loose, Often);
  LearnAnyTime(A);
  try
    Param := '$e';
    More := '';
    for I := 0 to High(A.Names) do
    begin
      LynAddTo(Locals, LowerCase(A.Names[I]));
      LynAddTo(Declared, LowerCase(A.Names[I]));
      SetRow(LowerCase(A.Names[I]), -1);
      if I = 0 then Param := '$' + LowerCase(A.Names[I]) else Fail(A.Line, 'A handler gets one value: the event, or what the component gives it');
    end;
    if A.Flag then Body := JsStatement(A.Kids[0])
    else if A.Kids[0].Kind = akLambda then Fail(A.Line, 'This handler gives a function instead of doing something')
    else Body := Js(A.Kids[0]) + ';';
    if FAwaits then Result := 'async ' else Result := '';
    Result := Result + '(s, p, ' + Param + ') => { ' + Body + More + ' }';
  finally
    Facts := WasFacts;
    RowNames := WasRows;
    Guard := WasGuard;
    Loose := WasLoose;
    Often := WasOften;
    AnyTime := WasAnyTime;
    Locals := Outer;
    Declared := OuterDecl;
    FHandler := WasHandler;
    FAwaits := WasAwait;
    FNoAwait := WasNo;
  end;
end;

function TEmitter.JsBlock(A: TAst): AnsiString;
var
  Outer, OuterDecl: TStringArray;
  WasFacts: TFacts;
  WasRows: TRowNames;
begin
  Outer := Copy(Locals, 0, Length(Locals));
  OuterDecl := Declared;
  Declared := nil;
  WasFacts := Copy(Facts, 0, Length(Facts));
  WasRows := Copy(RowNames, 0, Length(RowNames));
  try
    Result := '{ ' + JsStatement(A) + ' }';
  finally
    // (what it did to the variables outside: Walk)
    Facts := WasFacts;
    RowNames := WasRows;
    Locals := Outer;
    Declared := OuterDecl;
  end;
end;

function TEmitter.JsAssign(Target: TAst; const Op, Value: AnsiString; Line: Integer): AnsiString;
var
  Low, New: AnsiString;
  R: TReactiveVar;
  Root: TAst;

  function Combined(const Now: AnsiString): AnsiString;
  begin
    case Op of
      '+=': Result := Pe('add') + '(' + Now + ', ' + Value + ')';
      '-=': Result := Pe('sub') + '(' + Now + ', ' + Value + ')';
      '*=': Result := Pe('mul') + '(' + Now + ', ' + Value + ')';
      '/=': Result := Pe('div') + '(' + Now + ', ' + Value + ')';
    else
      Result := Value;
    end;
  end;

begin
  Root := Target;
  while Root.Kind in [akIndex, akMember] do Root := Root.Kids[0];
  if Target.Kind = akIdent then
  begin
    Low := LowerCase(Target.Op);
    if LynInList(Locals, Low) then Exit('$' + Low + ' = ' + Combined('$' + Low) + ';');
    if IsState(Low, R) then
    begin
      if R.Kind = 'call' then Fail(Line, R.Name + ' gets its values from its request: use refetch(' + R.Name + ')');
      Exit('s.' + R.Name + ' = ' + Combined('s.' + R.Name) + ';');
    end;
    if IsComputed(Low) then Fail(Line, Target.Op + ' is worked out from state: change the state it comes from');
    if SameName(BROWSER_ROOTS, Target.Op) <> '' then Fail(Line, 'Use navigate() to go to another page');
    Fail(Line, Target.Op + ' isn''t state, so changing it does nothing on the page. Give it its value with state(): ' + Target.Op + ' := state(...), or write let ' + Target.Op + ' := ... for a value of this handler only');
  end;
  if Target.Kind = akMember then
  begin
    if LowerCase(Target.Op) = 'len' then Fail(Line, 'Len can''t be set');
    // The brackets end the ?. chain: JavaScript assigns to a.b, not to a?.b
    New := '(' + Js(Target.Kids[0]) + ').' + BrowserMember(Target.Op);
    Exit(New + ' = ' + Combined(New) + ';');
  end;
  if (Root.Kind = akIdent) and not LynInList(Locals, LowerCase(Root.Op)) and not IsState(LowerCase(Root.Op), R) then
    Fail(Line, Root.Op + ' isn''t state, so changing it does nothing on the page');
  if (Target.Kids[0].Kind = akMember) and (LowerCase(Target.Kids[0].Op) = 'at') then
    New := Js(Target.Kids[0].Kids[0])
  else
    New := Js(Target.Kids[0]);
  if Op = ':=' then Result := Pe('put') + '(' + New + ', ' + Js(Target.Kids[1]) + ', ' + Value + ');'
  else Result := Pe('put') + '(' + New + ', ' + Js(Target.Kids[1]) + ', ' + Combined(Js(Target)) + ');';
end;

function TEmitter.JsStatement(A: TAst): AnsiString;
var
  I: SizeInt;
  Low, V, Lim, Err, G, Before: AnsiString;
  E, Step: TAst;
  Outer: TStringArray;

  function Fresh(X: TAst): AnsiString;
  begin
    Result := Js(X);
    // Changing the new value must not change what the page was given
    if not FForm and (Pos('p.h', Result) = 1) then Result := '__pe.php.copy(' + Result + ')';
  end;

begin
  if A = nil then Exit('');
  // A round of a loop starts with what the one before left
  if A.Kind in [akFor, akForIn, akWhile, akRepeat] then Rounds(A);
  if A.Kind = akTry then Forget(LynAssignsOf(A));
  case A.Kind of
    akBlock:
      begin
        Result := '';
        G := Guard;
        for I := 0 to High(A.Kids) do
        begin
          if A.Kids[I].Kind = akBlock then
          begin
            if A.Kids[I].Op = 'vars' then V := JsStatement(A.Kids[I])
            else
            begin
              V := JsBlock(A.Kids[I]);
              WalkBlock(A.Kids[I]);
            end;
          end
          else V := JsStatement(A.Kids[I]);
          if (Result <> '') and (V <> '') then Result := Result + ' ';
          Result := Result + V;
          // if not admin then exit: what follows is for admins
          if A.Kids[I].Kind = akIf then
            if Leaves(A.Kids[I].Kids[1]) then Under(MayBe(A.Kids[I].Kids[0], False))
            else if Leaves(A.Kids[I].Kid(2)) then Under(MayBe(A.Kids[I].Kids[0], True));
        end;
        Guard := G;
        if A.Op <> 'vars' then Exit; // (each statement in it said what it changed)
      end;
    akVar:
      begin
        Low := LowerCase(A.Names[0]);
        if A.Kids[0] <> nil then V := Fresh(A.Kids[0]) else V := DefaultOf(A.Op);
        Walk(A);
        SetRow(Low, -1);
        if LynInList(Declared, Low) then Exit('$' + Low + ' = ' + V + ';');
        LynAddTo(Declared, Low);
        LynAddTo(Locals, Low);
        Result := 'let $' + Low + ' = ' + V + ';';
      end;
    akAssign: Result := JsAssign(A.Kids[0], A.Op, Fresh(A.Kids[1]), A.Line);
    akIf:
      begin
        Result := 'if (' + JsB(A.Kids[0]) + ') ';
        G := Guard;
        Under(MayBe(A.Kids[0], True));
        Result := Result + JsBlock(A.Kids[1]);
        Guard := G;
        if A.Kid(2) <> nil then
        begin
          Under(MayBe(A.Kids[0], False));
          Result := Result + ' else ' + JsBlock(A.Kids[2]);
          Guard := G;
        end;
      end;
    akFor:
      begin
        Inc(NextId);
        Low := LowerCase(A.Names[0]);
        Lim := '$_n' + IntToStr(NextId);
        V := Pe('asint') + '(' + Js(A.Kids[0]) + ')';
        Outer := Copy(Locals, 0, Length(Locals));
        if FSlice and LynInList(Locals, Low) then
        begin
          // the loop's variable is the function's own
          Result := 'for (let $_i = ' + V + ', ' + Lim + ' = ' + Pe('asint') + '(' + Js(A.Kids[1]) + '); ';
          if A.Flag then Result := Result + '$_i >= ' + Lim + '; $_i--) { $' + Low + ' = $_i; '
          else Result := Result + '$_i <= ' + Lim + '; $_i++) { $' + Low + ' = $_i; ';
          Result := Result + JsBlock(A.Kids[2]) + ' }';
          Exit; // (what the loop leaves: Rounds)
        end;
        Result := 'for (let $' + Low + ' = ' + V + ', ' + Lim + ' = ' + Pe('asint') + '(' + Js(A.Kids[1]) + '); $' + Low;
        LynAddTo(Locals, Low);
        if A.Flag then Result := Result + ' >= ' + Lim + '; $' + Low + '--) ' else Result := Result + ' <= ' + Lim + '; $' + Low + '++) ';
        Result := Result + JsBlock(A.Kids[2]);
        Locals := Outer;
      end;
    akForIn:
      begin
        Low := LowerCase(A.Names[0]);
        V := Pe('values') + '(' + Js(A.Kids[0]) + ')';
        Outer := Copy(Locals, 0, Length(Locals));
        LynAddTo(Locals, Low);
        Result := 'for (const $' + Low + ' of ' + V + ') ' + JsBlock(A.Kids[1]);
        Locals := Outer;
      end;
    akWhile:
      begin
        Result := 'while (' + JsB(A.Kids[0]) + ') ';
        G := Guard;
        Under(MayBe(A.Kids[0], True));
        Result := Result + JsBlock(A.Kids[1]);
        Guard := G;
      end;
    akRepeat: Result := 'do ' + JsBlock(A.Kids[0]) + ' while (!' + JsB(A.Kids[1]) + ');';
    akBreak: Result := 'break;';
    akContinue: Result := 'continue;';
    akExit:
      if A.Kid(0) = nil then Result := IfThen(FSlice, 'return $result;', 'return;')
      else Result := 'return ' + Js(A.Kids[0]) + ';';
    akTry:
      begin
        Result := 'try ' + JsBlock(A.Kids[0]);
        if A.Kid(1) <> nil then
        begin
          Err := 'err';
          if Length(A.Names) > 0 then Err := LowerCase(A.Names[0]);
          Outer := Copy(Locals, 0, Length(Locals));
          LynAddTo(Locals, Err);
          Result := Result + ' catch ($' + Err + ') ' + JsBlock(A.Kids[1]);
          Locals := Outer;
        end;
        if A.Kid(2) <> nil then Result := Result + ' finally ' + JsBlock(A.Kids[2]);
      end;
    akCase:
      begin
        Inc(NextId);
        V := '$_c' + IntToStr(NextId);
        Result := '{ const ' + V + ' = ' + Js(A.Kids[0]) + ';';
        I := 1;
        G := Guard;
        while I < High(A.Kids) + 1 do
        begin
          Before := Guard; // none of the ones above
          if A.Kids[I] <> nil then
          begin
            Lim := 'False';
            for Step in A.Kids[I].Kids do Lim := Either(Lim, MayEqual(A.Kids[0], Step, True));
            Under(Lim);
          end;
          if A.Kids[I] = nil then Result := Result + IfThen(I = 1, ' ', ' else ') + JsBlock(A.Kids[I + 1])
          else
          begin
            Lim := '';
            for Step in A.Kids[I].Kids do
            begin
              if Lim <> '' then Lim := Lim + ' || ';
              Lim := Lim + Pe('eq') + '(' + V + ', ' + Js(Step) + ')';
            end;
            Result := Result + IfThen(I = 1, ' ', ' else ') + 'if (' + Lim + ') ' + JsBlock(A.Kids[I + 1]);
            Guard := Before;
            for Step in A.Kids[I].Kids do Under(MayEqual(A.Kids[0], Step, False));
          end;
          Inc(I, 2);
        end;
        Guard := G;
        Result := Result + ' }';
      end;
    akExpr:
      begin
        E := A.Kids[0];
        if (E.Kind = akCall) and (E.Kids[0].Kind = akIdent) and InList(['inc', 'dec'], LowerCase(E.Kids[0].Op)) and (Length(E.Kids) in [2, 3]) then
        begin
          if Length(E.Kids) = 3 then V := Js(E.Kids[2]) else V := '1';
          Forget(LynAssignsOf(A));
          Exit(JsAssign(E.Kids[1], IfThen(LowerCase(E.Kids[0].Op) = 'inc', '+=', '-='), V, A.Line));
        end;
        if (E.Kind = akCall) and (E.Kids[0].Kind = akIdent) and (LowerCase(E.Kids[0].Op) = 'push') and (P.Find('push') = nil) then
          Fail(A.Line, 'push() gives a new list: items := push(items, x)');
        if not (E.Kind in [akCall, akCond]) and not ((E.Kind = akIdent) and (P.Find(E.Op) <> nil)) then
          Fail(A.Line, 'This does nothing: a statement gives a variable a value (:=) or calls a function');
        Result := Js(E) + ';';
      end;
  else
    Fail(A.Line, 'This isn''t available here');
  end;
  if A.Kind <> akVar then Walk(A);
end;

{ The statements of the body that have to do with a variable, and the variables in them }
function TEmitter.SliceOf(const Low: AnsiString; out Use: TBooleanArray): TStringArray;
var
  Wanted: TStringArray;
  I, J: SizeInt;
  Changed, Mine: Boolean;
  S: TScan;
  R: TReactiveVar;
  St: TBodyStmt;
begin
  Wanted := nil;
  LynAddTo(Wanted, Low);
  Use := nil;
  SetLength(Use, Length(D.Body.Stmts));
  repeat
    Changed := False;
    for I := 0 to High(D.Body.Stmts) do
    begin
      if Use[I] then Continue;
      St := D.Body.Stmts[I];
      Mine := False;
      for J := 0 to High(St.Assigns) do Mine := Mine or LynInList(Wanted, St.Assigns[J]);
      if not Mine then Continue;
      Use[I] := True;
      Changed := True;
      if St.Ast = nil then Fail(St.Line, D.Body.VarName(Low) + ' is worked out from state, and the browser can''t do that here: ' + St.Why);
      if St.HasResult then Fail(St.Line, D.Body.VarName(Low) + ' is worked out from state, in a statement that also leaves the component: take them apart');
      S := ScanOf(St.Ast);
      for J := 0 to High(S.Names) do
        if IsComputed(S.Names[J]) then LynAddTo(Wanted, S.Names[J]);
      for J := 0 to High(St.Assigns) do
        if not IsState(St.Assigns[J], R) then LynAddTo(Wanted, St.Assigns[J]);
    end;
  until not Changed;
  Result := Wanted;
end;

{ The function that works out a variable of the body: every statement that has to do with it, in their order }
function TEmitter.JsSlice(const Low: AnsiString): AnsiString;
var
  Wanted: TStringArray;
  I: SizeInt;
  Use: TBooleanArray;
  Outer, OuterDecl: TStringArray;
  Lines, Vars, G, Any: AnsiString;
  WasHandler: Boolean;
  WasFacts: TFacts;
begin
  Wanted := SliceOf(Low, Use);
  // It is worked out where it is read, so what is in it goes to the page only when one of those places can be shown
  G := Guard;
  WasFacts := Facts;
  if not FForm then
  begin
    Any := 'False';
    for I := 0 to High(Uses_) do
      if Uses_[I].Field = Low then Any := Either(Any, OfGuard(Uses_[I].Guard));
    if Any <> 'False' then Under(Any);
    Facts := nil;
    for I := 0 to High(Wanted) do SetFact(Wanted[I], 'False', '');
  end;
  Outer := Locals;
  OuterDecl := Declared;
  WasHandler := FHandler;
  Locals := nil;
  Declared := nil;
  FSlice := True;
  FHandler := False;
  Inc(FNoAwait);
  try
    for I := 0 to High(Wanted) do LynAddTo(Locals, Wanted[I]);
    Vars := '';
    for I := 0 to High(Wanted) do
      Vars := Vars + IfThen(I > 0, ', ', '') + '$' + Wanted[I] + ' = ' + DefaultOf(D.Body.VarType(Wanted[I]));
    Lines := '';
    for I := 0 to High(Use) do
      if Use[I] then
      begin
        // exit in a loop or an if would leave the component
        if D.Body.Stmts[I].Ast.Kind = akBlock then
        begin
          Lines := Lines + ' ' + JsBlock(D.Body.Stmts[I].Ast);
          WalkBlock(D.Body.Stmts[I].Ast);
        end
        else Lines := Lines + ' ' + JsStatement(D.Body.Stmts[I].Ast);
      end;
    Result := 'const $_' + Low + ' = (s, p) => { let ' + Vars + ';' + Lines + ' return $' + Low + '; };';
  finally
    Dec(FNoAwait);
    FSlice := False;
    FHandler := WasHandler;
    Facts := WasFacts;
    Guard := G;
    Locals := Outer;
    Declared := OuterDecl;
  end;
end;

function TEmitter.ComputedJs: AnsiString;
var
  I: Integer;
begin
  Result := '';
  I := 0;
  while I < Computed.Count do
  begin
    Result := Result + '  ' + JsSlice(Computed[I]) + #10;
    Inc(I);
  end;
end;

{ ---- the page's markup, with its marks for the browser ---- }

function TEmitter.EventName(const Attr: AnsiString): AnsiString;
begin
  Result := LowerCase(Copy(Attr, 3, Length(Attr)));
  if Result = 'doubleclick' then Result := 'dblclick';
end;

function TEmitter.Block(const Pas, JsCode: AnsiString): AnsiString;
begin
  Blocks.Add(JsText(IntToStr(NBlocks)) + ': (s, p) => ' + JsCode);
  Result := 'LynMarkBlock(' + IntToStr(NBlocks) + ', ' + Pas + ')';
  Inc(NBlocks);
  Needs.Blocks := True;
end;

function TEmitter.StaticNode(N: PJsxNode): AnsiString;
var
  I: SizeInt;
  Pas, Code: AnsiString;
begin
  case N^.Kind of
    jnText: Exit('LynNodeText(' + LynPascalText(N^.TextOrExpr) + ')');
    jnExpr: Exit(StaticExpr(N));
    jnFragment:
      begin
        if Length(N^.Children) = 0 then Exit('LynNodeEmpty');
        Result := 'LynFrag([';
        for I := 0 to High(N^.Children) do
        begin
          if I > 0 then Result := Result + ', ';
          Result := Result + StaticNode(N^.Children[I]);
        end;
        Exit(Result + '])');
      end;
  end;
  if N^.IsComponent then
  begin
    if not CompInBrowser(N) then Exit(PasComponent(N));
    FBrowser := True;
    try
      Code := JsComponent(N);
      Pas := PasComponent(N);
    finally
      FBrowser := False;
    end;
    Exit(Block(Pas, Code));
  end;
  Result := StaticElement(N);
end;

function TEmitter.StaticExpr(N: PJsxNode): AnsiString;
var
  A: TAst;
  S: TScan;
  Code, Pas: AnsiString;
begin
  A := AstOf(N);
  if not InBrowser(A) then Exit(PasNode(A));
  S := ScanOf(A);
  FBrowser := True;
  try
    if not S.Jsx and not NodeValue(A) then
    begin
      Code := Js(A);
      Pas := PasV(A);
      Texts.Add(JsText(IntToStr(NTexts)) + ': (s, p) => ' + Pe('show') + '(' + Code + ')');
      Result := 'LynMarkText(' + IntToStr(NTexts) + ', LynNodeVal(' + Pas + '))';
      Inc(NTexts);
    end
    else
    begin
      Code := JsNode(A);
      Pas := PasNode(A);
      Result := Block(Pas, Code);
    end;
  finally
    FBrowser := False;
  end;
end;

function TEmitter.StaticElement(N: PJsxNode): AnsiString;
var
  I: SizeInt;
  Pairs, V, Tag, Code, Kids, El, G: AnsiString;
  Whole, Marked, Dynamic: Boolean;
begin
  Tag := LowerCase(N^.Tag);
  // No comments fit inside these, and a list's value counts once its options are there
  Whole := False;
  if InList(['textarea', 'title', 'style', 'option'], Tag) then
    for I := 0 to High(N^.Children) do Whole := Whole or JsxInBrowser(N^.Children[I]);
  if Tag = 'select' then
  begin
    for I := 0 to High(N^.Children) do Whole := Whole or JsxInBrowser(N^.Children[I]);
    for I := 0 to High(N^.Attrs) do
      Whole := Whole or ((N^.Attrs[I].Kind = jakExpr) and not IsHandlerName(N^.Attrs[I].Name) and InBrowser(AttrAst(N, I)));
  end;
  if Whole then
  begin
    FBrowser := True;
    try
      Code := JsJsx(N);
      V := PasJsx(N);
    finally
      FBrowser := False;
    end;
    Exit(Block(V, Code));
  end;

  G := Guard;
  UnderPermission(N);
  Marked := False;
  El := IntToStr(Els);
  Inc(Els);
  Pairs := '';
  for I := 0 to High(N^.Attrs) do
  begin
    if IsHandlerName(N^.Attrs[I].Name) then
    begin
      if N^.Attrs[I].Kind <> jakExpr then Fail(N^.Attrs[I].Line, N^.Attrs[I].Name + ' takes a function: ' + N^.Attrs[I].Name + '={procedure begin ... end}');
      Code := JsHandler(AttrAst(N, I), N^.Attrs[I].Line);
      if Code = 'null' then Continue;
      Marked := True;
      Events.Add('{ el: ' + El + ', event: ' + JsText(EventName(N^.Attrs[I].Name)) + ', fn: ' + Code + ' }');
      Continue;
    end;
    case N^.Attrs[I].Kind of
      jakBoolTrue: V := 'LynBool(True)';
      jakString: V := 'LynStr(' + LynPascalText(N^.Attrs[I].Value) + ')';
    else
      Dynamic := InBrowser(AttrAst(N, I)) and (N^.Attrs[I].Name <> 'key');
      if Dynamic then
      begin
        if LowerCase(N^.Attrs[I].Name) = 'permission' then Fail(N^.Attrs[I].Line, 'permission needs its key as a text: permission="posts.edit"');
        FBrowser := True;
        try
          Code := JsAttr(AttrAst(N, I));
          V := PasV(AttrAst(N, I));
        finally
          FBrowser := False;
        end;
        Marked := True;
        Attrs.Add('{ el: ' + El + ', attr: ' + JsText(N^.Attrs[I].Name) + ', fn: (s, p) => ' + Code + ' }');
      end
      else
        V := PasV(AttrAst(N, I));
    end;
    if Pairs <> '' then Pairs := Pairs + ', ';
    Pairs := Pairs + PasPair(N^.Attrs[I].Name, V);
  end;
  if Marked then
  begin
    if Pairs <> '' then Pairs := Pairs + ', ';
    Pairs := Pairs + PasPair('data-pe-e', 'LynMarkEl(' + El + ')');
  end
  else
    Dec(Els);
  if Pairs = '' then Pairs := 'LynObj' else Pairs := 'LynObj([' + Pairs + '])';
  Kids := '';
  for I := 0 to High(N^.Children) do
  begin
    if I > 0 then Kids := Kids + ', ';
    Kids := Kids + StaticNode(N^.Children[I]);
  end;
  Guard := G;
  if Kids = '' then Result := 'LynH(''' + N^.Tag + ''', ' + Pairs + ')'
  else Result := 'LynH(''' + N^.Tag + ''', ' + Pairs + ', [' + Kids + '])';
end;

{ ---- a component ---- }

function JoinLines(L: TStringList; const Sep: AnsiString): AnsiString;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to L.Count - 1 do
  begin
    if I > 0 then Result := Result + Sep;
    Result := Result + L[I];
  end;
end;

{ The function that draws the markup: hoisted values first, each only where its branch is }
function MarkupFunction(const Name, Markup, Before, After: AnsiString; const Hoists: array of THoist; Helpers: TStringList): AnsiString;
var
  I, J: SizeInt;
  Vars, Code, G, Picks, Picked: AnsiString;
begin
  Picks := '';
  Picked := '';
  Vars := '';
  Code := '';
  for I := 0 to High(Hoists) do
  begin
    if Hoists[I].Node then Vars := Vars + ' __lk' + IntToStr(I) + ': TLynNode;' else Vars := Vars + ' __lh' + IntToStr(I) + ': TLynVal;';
    if Hoists[I].Node then Code := Code + '    __lk' + IntToStr(I) + ' := LynNodeEmpty;' + #10 else Code := Code + '    __lh' + IntToStr(I) + ' := LynNull;' + #10;
    G := StringReplace(Trim(Hoists[I].Guard), #10, ') and (', [rfReplaceAll]);
    Code := Code + '    ';
    if G <> '' then Code := Code + 'if (' + G + ') then ';
    if Hoists[I].Rows then
    begin
      for J := 0 to High(Hoists[I].Picks) do
        Picks := Picks + '    __lh' + IntToStr(I) + 'f' + IntToStr(J) + ' := ' + IfThen(Hoists[I].Picks[J].Guard = '', 'True', OfGuard(Hoists[I].Picks[J].Guard)) + ';' + #10;
      Picked := Picked + '    __lh' + IntToStr(I) + ' := LynPick(__lh' + IntToStr(I) + ', [';
      for J := 0 to High(Hoists[I].Picks) do
      begin
        Picked := Picked + IfThen(J > 0, ', ', '') + LynPascalText(Hoists[I].Picks[J].Field);
        Vars := Vars + ' __lh' + IntToStr(I) + 'f' + IntToStr(J) + ': Boolean;';
      end;
      Picked := Picked + '], [';
      for J := 0 to High(Hoists[I].Picks) do Picked := Picked + IfThen(J > 0, ', ', '') + '__lh' + IntToStr(I) + 'f' + IntToStr(J);
      Picked := Picked + ']);' + #10;
    end;
    if Hoists[I].Node then Code := Code + '__lk' + IntToStr(I) + ' := ' + Hoists[I].Pas + ';' + #10
    else Code := Code + '__lh' + IntToStr(I) + ' := ' + Hoists[I].Pas + ';' + #10;
  end;
  Result := 'function ' + Name + ': TLynNode;' + #10;
  if Vars <> '' then Result := Result + 'var' + Vars + #10;
  Result := Result + Helpers.Text + 'begin' + #10 + Before + Code + Picks + Picked + '    Result := ' + Markup + ';' + #10 + After + 'end;' + #10;
end;

function LynEmitServerMarkup(P: TLynProject; D: TProjDecl; Root: PJsxNode; const FileName, Name: AnsiString): AnsiString;
var
  E: TEmitter;
  S: TScan;
  Tmp: TProjDecl;
begin
  Tmp := nil;
  if D = nil then
  begin
    Tmp := TProjDecl.Create;
    Tmp.FileName := FileName;
    D := Tmp;
  end;
  E := TEmitter.Create(P, D);
  try
    S := Default(TScan);
    E.ScanJsx(Root, S);
    if S.Handler then E.Fail(Root^.Line, 'Only the markup that a component ends with (Result := ...) can have handlers');
    if E.ReadsState(S) then E.Fail(Root^.Line, 'Only the markup that a component ends with (Result := ...) can show state');
    Result := MarkupFunction(Name, E.PasJsx(Root), '', '', E.Hoists, E.TopHelpers);
  finally
    E.Free;
    Tmp.Free;
  end;
end;

function ContextJs(D: TProjDecl): AnsiString;
var
  I: SizeInt;
begin
  Result := '';
  for I := 0 to High(D.Reactive) do
    if D.Reactive[I].Kind = 'context' then
    begin
      if Result <> '' then Result := Result + ', ';
      Result := Result + JsText(D.Reactive[I].Name) + ': ' + JsText(D.Reactive[I].Key);
    end;
  if Result <> '' then Result := '{ ' + Result + ' }';
end;

function LynEmitClientComponent(P: TLynProject; D: TProjDecl): TClientEmitResult;
var
  E: TEmitter;
  Markup, State, Props, Live, Part, Calls, Field: AnsiString;
  I: SizeInt;
  SM: TLynSourceMap;
  Comp: AnsiString;

  procedure AddPair(var Obj: AnsiString; const Name, Value: AnsiString);
  begin
    if Obj <> '' then Obj := Obj + ', ';
    Obj := Obj + PasPair(Name, Value);
  end;

  function Pairs(const Obj: AnsiString): AnsiString;
  begin
    if Obj = '' then Result := 'LynObj' else Result := 'LynObj([' + Obj + '])';
  end;

  { The parts of call(url, opts) that the browser needs }
  function CallJs(const R: TReactiveVar): AnsiString;
  var
    Opts: TAst;
    J: SizeInt;
    V: AnsiString;
  begin
    if Length(R.Ast.Kids) < 2 then E.Fail(R.Line, 'call() needs a URL');
    E.FBrowser := True;
    Result := '{ url: (s, p) => ' + E.Js(R.Ast.Kids[1]);
    Opts := R.Ast.Kid(2);
    if Opts <> nil then
    begin
      if (Opts.Kind = akCall) and Opts.Kids[0].IsName('lynobj') and (Length(Opts.Kids) = 2) and (Opts.Kids[1].Kind = akArr) then
      begin
        J := 0;
        while J + 1 < Length(Opts.Kids[1].Kids) do
        begin
          V := '';
          if (Opts.Kids[1].Kids[J].Kind = akCall) and (Length(Opts.Kids[1].Kids[J].Kids) = 2) then V := Opts.Kids[1].Kids[J].Kids[1].Op
          else if Opts.Kids[1].Kids[J].Kind = akStr then V := Opts.Kids[1].Kids[J].Op;
          if InList(['method', 'body', 'headers', 'credentials', 'lazy'], V) then
            Result := Result + ', ' + V + ': (s, p) => ' + E.Js(Opts.Kids[1].Kids[J + 1])
          else if V <> 'initial' then
            E.Fail(R.Line, 'call() has the options method, body, headers, credentials, lazy and initial, not "' + V + '"');
          Inc(J, 2);
        end;
      end
      else
        E.Fail(R.Line, 'The options of call() stand there as they are: call(url, LynObj([LynStr(''method''), LynStr(''POST'')]))');
    end;
    E.FBrowser := False;
    Result := Result + ', vars: { ';
    for J := 0 to High(CALL_FIELDS) - 1 do
      Result := Result + IfThen(J > 0, ', ', '') + CALL_FIELDS[J] + ': ' + JsText(R.Name + '.' + CALL_FIELDS[J]);
    Result := Result + ' } }';
  end;

begin
  Result := Default(TClientEmitResult);
  P.Analyse(D);
  if D.Root = nil then Exit;
  Result.IsInteractive := D.Interactive;
  Result.ReactiveVars := D.Reactive;
  E := TEmitter.Create(P, D);
  try
    if not D.Interactive then
    begin
      Result.Markup := MarkupFunction('__lyn_markup', E.PasJsx(D.Root), '', '', E.Hoists, E.TopHelpers);
      Exit;
    end;
    Markup := E.StaticNode(D.Root);
    Calls := '';
    State := '';
    Live := '';
    for I := 0 to High(D.Reactive) do
    begin
      if D.Reactive[I].Kind = 'call' then
      begin
        for Field in CALL_FIELDS do
          if Field <> 'url' then
            AddPair(State, D.Reactive[I].Name + '.' + Field, D.Reactive[I].Name + '[' + LynPascalText(Field) + ']');
        if Calls <> '' then Calls := Calls + ', ';
        Calls := Calls + CallJs(D.Reactive[I]);
        E.Needs.Call := True;
        Continue;
      end;
      AddPair(State, D.Reactive[I].Name, D.Reactive[I].Name);
      if D.Reactive[I].Kind = 'context' then E.Needs.Context := True;
      if D.Reactive[I].Kind = 'live' then
      begin
        E.Needs.Live := True;
        if Length(D.Reactive[I].Ast.Kids) < 3 then E.Fail(D.Reactive[I].Line, 'live() needs its channel and its first value: live(''chat'', LynArr)');
        E.FBrowser := False;
        AddPair(Live, D.Reactive[I].Name, E.PasV(D.Reactive[I].Ast.Kids[1]));
      end;
    end;
    Comp := E.ComputedJs;

    Props := '';
    Part := '';
    for I := 0 to High(E.Hoists) do
      if E.Hoists[I].Mine then Continue
      else if not E.Hoists[I].Node then AddPair(Props, 'h' + IntToStr(I), '__lh' + IntToStr(I))
      else Part := Part + '    LynKeepRest(' + IntToStr(I) + ', __lk' + IntToStr(I) + ');' + #10;
    Result.Markup := MarkupFunction('__lyn_markup', Markup,
      '  LynIslandOpen;' + #10 + '  try' + #10,
      Part + '    Result := LynIslandClose(' + LynPascalText(D.Decl.Name) + ', Result, ' + Pairs(State) + ', ' + Pairs(Props) + ', ' + Pairs(Live) + ');' + #10 +
      '  except LynIslandAbort; raise; end;' + #10, E.Hoists, E.TopHelpers);

    SM := TLynSourceMap.Create(D.Decl.Name + '.js', D.FileName, D.Source);
    try
      SM.AddMapping(1, 0, D.Decl.Line - 1, 0);
      Result.JsCode := '__lyn.guard(' + JsText(D.Decl.Name) + ', () => {' + #10 + Comp +
        '  __lyn.register(' + JsText(D.Decl.Name) + ', {' + #10;
      if E.Texts.Count > 0 then Result.JsCode := Result.JsCode + '    texts: { ' + JoinLines(E.Texts, ', ') + ' },' + #10;
      if E.Attrs.Count > 0 then Result.JsCode := Result.JsCode + '    attrs: [' + JoinLines(E.Attrs, ', ') + '],' + #10;
      if E.Events.Count > 0 then Result.JsCode := Result.JsCode + '    events: [' + JoinLines(E.Events, ', ') + '],' + #10;
      if E.Blocks.Count > 0 then Result.JsCode := Result.JsCode + '    blocks: { ' + JoinLines(E.Blocks, ', ') + ' },' + #10;
      Part := ContextJs(D);
      if Part <> '' then Result.JsCode := Result.JsCode + '    context: ' + Part + ',' + #10;
      if Calls <> '' then Result.JsCode := Result.JsCode + '    calls: [' + Calls + '],' + #10;
      Result.JsCode := Result.JsCode + '  });' + #10 + '});' + #10;
      Result.SourceMapJson := SM.ToJson;
    finally
      SM.Free;
    end;
    Result.Needs := E.Needs;
  finally
    E.Free;
  end;
end;

{ ---- what the browser draws or runs by itself ---- }

function TLynProject.BrowserForm(D: TProjDecl): Boolean;
var
  E: TEmitter;
  Init, Render, Comp, V, Ctx: AnsiString;
  I: SizeInt;
  A: TAst;
begin
  if (D = nil) or D.Known then Exit(False);
  if (D.FormState = 'busy') or (D.FormState = 'ok') then Exit(True); // a component can hold itself
  if D.FormState <> '' then Exit(False);
  D.FormState := 'busy';
  try
    Analyse(D);
    if not (D.Decl.Kind in [dkComponent, dkPage]) then
      raise ELynCompileError.Create('LYN21', D.FileName, D.Decl.Line, 1, 'it isn''t a component');
    if D.Root = nil then
      raise ELynCompileError.Create('LYN21', D.FileName, D.Decl.Line, 1, 'it doesn''t end with its markup (Result := <...>)');
    if (Length(D.Decl.Params) > 1) or ((Length(D.Decl.Params) = 1) and not (SameText(D.Decl.Params[0].Name, 'props') and SameText(D.Decl.Params[0].TypeName, 'TLynVal'))) then
      raise ELynCompileError.Create('LYN21', D.FileName, D.Decl.Line, 1, 'its parameter has to be props: TLynVal');
    for I := 0 to High(D.Body.Stmts) do
    begin
      A := D.Body.Stmts[I].Ast;
      if D.Body.Stmts[I].HasResult and not ((A <> nil) and (A.Kind = akAssign) and (A.Kids[1].Kind = akJsx) and (A.Kids[1].Jsx = D.Root)) then
        raise ELynCompileError.Create('LYN21', D.FileName, D.Body.Stmts[I].Line, 1, 'it gives other markup in some cases (exit or a second Result)');
    end;
    E := TEmitter.Create(Self, D);
    try
      E.FForm := True;
      E.FBrowser := True;
      E.Needs.Blocks := True;
      Render := E.JsJsx(D.Root);
      Init := '';
      for I := 0 to High(D.Reactive) do
      begin
        if (D.Reactive[I].Kind = 'live') or (D.Reactive[I].Kind = 'call') then
          raise ELynCompileError.Create('LYN21', D.FileName, D.Reactive[I].Line, 1, D.Reactive[I].Kind + '() works only in a component that the server draws');
        if D.Reactive[I].Kind = 'context' then
        begin
          E.Needs.Context := True;
          V := E.Js(D.Reactive[I].Ast.Kid(2));
        end
        else
        begin
          if Length(D.Reactive[I].Ast.Kids) <> 2 then E.Fail(D.Reactive[I].Line, 'state() takes one value');
          V := E.Js(D.Reactive[I].Ast.Kids[1]);
        end;
        Init := Init + ' s.' + D.Reactive[I].Name + ' = __pe.php.copy(' + V + ');';
      end;
      Comp := E.ComputedJs;
      D.FormJs := '__lyn.guard(' + JsText(D.Decl.Name) + ', () => {' + #10 + Comp +
        '  (window.__lynC = window.__lynC || {})[' + JsText(D.Decl.Name) + '] = { name: ' + JsText(D.Decl.Name) + ', all: 1';
      if Init <> '' then D.FormJs := D.FormJs + ', init: (p) => { const s = {};' + Init + ' return s; }';
      Ctx := ContextJs(D);
      if Ctx <> '' then D.FormJs := D.FormJs + ', context: ' + Ctx;
      D.FormJs := D.FormJs + ', render: (s, p) => ' + Render + ' };' + #10 + '});' + #10;
      D.FormNeeds := E.Needs;
    finally
      E.Free;
    end;
    D.FormState := 'ok';
    Result := True;
  except
    on X: ELynCompileError do
    begin
      D.FormState := X.Message + ' (' + ExtractFileName(X.FileName) + ', line ' + IntToStr(X.Line) + ')';
      Result := False;
    end;
  end;
end;

function TLynProject.BrowserFunction(D: TProjDecl): Boolean;
var
  E: TEmitter;
  I: SizeInt;
  Body, Ps: AnsiString;
begin
  if (D = nil) or D.Known then Exit(False);
  if (D.FormState = 'busy') or (D.FormState = 'ok') then Exit(True);
  if D.FormState <> '' then Exit(False);
  D.FormState := 'busy';
  try
    Analyse(D);
    if SameText(D.Decl.ReturnType, 'TLynNode') then
      raise ELynCompileError.Create('LYN21', D.FileName, D.Decl.Line, 1, 'it makes markup: give it a name with a capital and use it as a tag');
    E := TEmitter.Create(Self, D);
    try
      E.FForm := True;
      E.FSlice := True;
      E.FNoAwait := 1;
      Ps := '';
      for I := 0 to High(D.Decl.Params) do
      begin
        LynAddTo(E.Locals, LowerCase(D.Decl.Params[I].Name));
        Ps := Ps + IfThen(I > 0, ', ', '') + '$' + LowerCase(D.Decl.Params[I].Name);
        if D.Decl.Params[I].DefaultVal <> '' then
          raise ELynCompileError.Create('LYN21', D.FileName, D.Decl.Line, 1, 'its parameter ' + D.Decl.Params[I].Name + ' has a default value');
      end;
      LynAddTo(E.Locals, 'result');
      Body := 'let $result = ' + DefaultOf(D.Decl.ReturnType) + ';';
      for I := 0 to High(D.Body.Vars) do
        if not LynInList(E.Locals, LowerCase(D.Body.Vars[I].Name)) then
        begin
          LynAddTo(E.Locals, LowerCase(D.Body.Vars[I].Name));
          Body := Body + ' let $' + LowerCase(D.Body.Vars[I].Name) + ' = ' + DefaultOf(D.Body.Vars[I].TypeName) + ';';
        end;
      for I := 0 to High(D.Body.Stmts) do
      begin
        if D.Body.Stmts[I].Ast = nil then E.Fail(D.Body.Stmts[I].Line, D.Body.Stmts[I].Why);
        if D.Body.Stmts[I].Ast.Kind = akBlock then Body := Body + ' ' + E.JsBlock(D.Body.Stmts[I].Ast)
        else Body := Body + ' ' + E.JsStatement(D.Body.Stmts[I].Ast);
      end;
      D.FormJs := '__lyn.guard(' + JsText(D.Decl.Name) + ', () => { (window.__lynF = window.__lynF || {})[' + JsText(LowerCase(D.Decl.Name)) + '] = (' + Ps + ') => { ' +
        Body + ' return $result; }; });' + #10;
      D.FormNeeds := E.Needs;
    finally
      E.Free;
    end;
    D.FormState := 'ok';
    Result := True;
  except
    on X: ELynCompileError do
    begin
      D.FormState := X.Message + ' (' + ExtractFileName(X.FileName) + ', line ' + IntToStr(X.Line) + ')';
      Result := False;
    end;
  end;
end;

end.
