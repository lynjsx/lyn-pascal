unit lyn_lsp;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, StrUtils, BaseUnix, lyn_types, lyn_config, lyn_http, lyn_jsx_parser, lyn_file_compiler, lyn_project;

function LynLspHandleMessage(const Msg: TLynVal; var Docs: TLynVal; out OutMsg: TLynVal; out ShouldExit: Boolean): Boolean;
function LynLspDiagnosticsFor(const Uri, Text: AnsiString): TLynVal;
function LynLspDocumentSymbols(const Text: AnsiString): TLynVal;
function LynLspCompletions: TLynVal;
function LynLspHoverDoc(const Word: AnsiString): AnsiString;
procedure LynLspRunStdio;

implementation

function UriToPath(const Uri: AnsiString): AnsiString;
begin
  if Pos('file://', Uri) = 1 then Result := LynUrlDecode(StringReplace(Copy(Uri, 8, Length(Uri)), '+', '%2B', [rfReplaceAll]))
  else Result := Uri;
end;

function LynLspDiagnosticsFor(const Uri, Text: AnsiString): TLynVal;
var
  L0, C0: Integer;
begin
  Result := LynArr;
  try
    LynCheckOneFile(UriToPath(Uri), Text);
  except
    on E: ELynCompileError do
    begin
      L0 := E.Line - 1; if L0 < 0 then L0 := 0;
      C0 := E.Col - 1; if C0 < 0 then C0 := 0;
      Result.Push(LynObj([
        LynStr('range'), LynObj([
          LynStr('start'), LynObj([LynStr('line'), LynInt(L0), LynStr('character'), LynInt(C0)]),
          LynStr('end'), LynObj([LynStr('line'), LynInt(L0), LynStr('character'), LynInt(C0 + 10)])
        ]),
        LynStr('severity'), LynInt(1),
        LynStr('code'), LynStr(E.Code),
        LynStr('source'), LynStr('lyn-pascal'),
        LynStr('message'), LynStr(E.Message)
      ]));
    end;
    on E: Exception do
      Result.Push(LynObj([
        LynStr('range'), LynObj([
          LynStr('start'), LynObj([LynStr('line'), LynInt(0), LynStr('character'), LynInt(0)]),
          LynStr('end'), LynObj([LynStr('line'), LynInt(0), LynStr('character'), LynInt(1)])
        ]),
        LynStr('severity'), LynInt(1),
        LynStr('source'), LynStr('lyn-pascal'),
        LynStr('message'), LynStr(E.Message)
      ]));
  end;
end;

function LynLspDocumentSymbols(const Text: AnsiString): TLynVal;
var
  UnitName: AnsiString;
  ExtraUses: TStringArray;
  Decls: TLynDeclArray;
  I: SizeInt;
  KindInt, L0: Integer;
  RangeObj: TLynVal;
begin
  Result := LynArr;
  try
    Decls := LynParseDeclarations(Text, '<lsp>', UnitName, ExtraUses);
  except
    on E: ELynCompileError do Exit; // (a file that is being written: the problem is shown on its line)
  end;
  for I := 0 to High(Decls) do
  begin
    L0 := Decls[I].Line - 1;
    if L0 < 0 then L0 := 0;
    if Decls[I].Kind in [dkComponent, dkPage, dkLayout, dkNotFound] then KindInt := 5 // Class/Component
    else KindInt := 12; // Function
    RangeObj := LynObj([
      LynStr('start'), LynObj([LynStr('line'), LynInt(L0), LynStr('character'), LynInt(0)]),
      LynStr('end'), LynObj([LynStr('line'), LynInt(L0), LynStr('character'), LynInt(Length(Decls[I].Name))])
    ]);
    Result.Push(LynObj([
      LynStr('name'), LynStr(Decls[I].Name),
      LynStr('kind'), LynInt(KindInt),
      LynStr('range'), RangeObj,
      LynStr('selectionRange'), RangeObj
    ]));
  end;
end;

function LynLspCompletions: TLynVal;
  procedure AddItem(const Lab, Detail: AnsiString; Kind: Integer);
  begin
    Result.Push(LynObj([LynStr('label'), LynStr(Lab), LynStr('kind'), LynInt(Kind), LynStr('detail'), LynStr(Detail)]));
  end;
begin
  Result := LynArr;
  AddItem('state', 'Reactive component state: qty := state(0);', 3);
  AddItem('context', 'Shared page context: theme := context(''theme'', ''light'');', 3);
  AddItem('live', 'State that a server event reads again: items := live(''channel'', load_items());', 3);
  AddItem('call', 'Reactive fetch/upload wrapper: res := call(''/api/items'');', 3);
  AddItem('navigate', 'SPA navigation: navigate(''/path'');', 3);
  AddItem('is_allowed', 'Granular RBAC permission check: is_allowed(''items.manage'')', 3);
  AddItem('isAllowed', 'Granular RBAC permission check: isAllowed(''items.manage'')', 3);
  AddItem('LynPageTitle', 'Set HTML <title> during SSR', 3);
  AddItem('LynPageHead', 'Append raw HTML tag to <head>', 3);
  AddItem('LynPageRedirect', 'HTTP redirect during SSR', 3);
  AddItem('LynClasses', 'Compose conditional CSS class list', 3);
  AddItem('z_index', 'Retrieve semantic z-index layer', 3);
  AddItem('z_index_next', 'Allocate next z-index value on layer', 3);
  AddItem('@Page', '// @Page(''/'') — Page route directive', 14);
  AddItem('@Layout', '// @Layout — Shared page layout directive', 14);
  AddItem('@NotFound', '// @NotFound — Custom 404 page directive', 14);
  AddItem('@Route', '// @Route(''GET'', ''/api/items'') — REST endpoint directive', 14);
  AddItem('@Rpc', '// @Rpc — Server RPC action directive', 14);
  AddItem('@Auth', '// @Auth(''admin'') — Authentication/role guard', 14);
  AddItem('@Permission', '// @Permission(''key'', ''Label'', ''Group'') — RBAC permission', 14);
  AddItem('@Admin', '// @Admin(group=''Dashboard'', type=''table'', title=''Items'') — Admin panel', 14);
  AddItem('@RateLimit', '// @RateLimit(max=60, per=60) — Requests per address in a window of seconds', 14);
  AddItem('@Service', '// @Service(''billing'') — Microservice assignment', 14);
  AddItem('@Schedule', '// @Schedule(''*/5 * * * *'') — Vixie cron schedule', 14);
end;

function LynLspHoverDoc(const Word: AnsiString): AnsiString;
var
  L: AnsiString;
begin
  L := LowerCase(Word);
  if L = 'state' then Result := '**Lyn Pascal** `state(initial)` — Declares reactive component state rendered on the server and hydrated in the browser.'
  else if L = 'context' then Result := '**Lyn Pascal** `context(key, default)` — Shared page-wide reactive context synchronized across islands.'
  else if L = 'live' then Result := '**Lyn Pascal** `live(channel, initial)` — State that is loaded again when the server sends an event on the channel.'
  else if L = 'call' then Result := '**Lyn Pascal** `call(url, opts)` — Reactive HTTP fetch/upload wrapper with loading, status, error, and progress.'
  else if L = 'navigate' then Result := '**Lyn Pascal** `navigate(href)` — SPA navigation without full page reload.'
  else if (L = 'is_allowed') or (L = 'isallowed') or (L = 'can') then Result := '**Lyn Pascal** `is_allowed(permKey)` — Checks granular RBAC permissions during SSR and hydration.'
  else if L = 'lynclasses' then Result := '**Lyn Pascal** `LynClasses([...])` — Builds space-separated CSS class strings from strings, tuples, and objects.'
  else Result := '';
end;

function WordAtPos(const Text: AnsiString; LineNo, CharIdx: Integer): AnsiString;
var
  Lines: TStringList;
  Line: AnsiString;
  S, E: Integer;
begin
  Result := '';
  Lines := TStringList.Create;
  try
    Lines.Text := StringReplace(Text, #13#10, #10, [rfReplaceAll]);
    if (LineNo < 0) or (LineNo >= Lines.Count) then Exit;
    Line := Lines[LineNo];
    if CharIdx < 0 then CharIdx := 0;
    if CharIdx >= Length(Line) then CharIdx := Length(Line) - 1;
    if CharIdx < 0 then Exit;
    S := CharIdx + 1;
    while (S > 1) and (Line[S - 1] in ['a'..'z', 'A'..'Z', '0'..'9', '_']) do Dec(S);
    E := CharIdx + 1;
    while (E <= Length(Line)) and (Line[E] in ['a'..'z', 'A'..'Z', '0'..'9', '_']) do Inc(E);
    Result := Copy(Line, S, E - S);
  finally
    Lines.Free;
  end;
end;

function LynLspHandleMessage(const Msg: TLynVal; var Docs: TLynVal; out OutMsg: TLynVal; out ShouldExit: Boolean): Boolean;
var
  Method, Uri, Text, Word, DocText: AnsiString;
  IdVal, Params, Changes: TLynVal;
  LineNo, CharNo: Integer;
begin
  Result := False;
  OutMsg := LynNull;
  ShouldExit := False;
  if Msg.Kind <> lvObj then Exit;
  Method := Msg.GetStr('method', '');
  IdVal := Msg.Get('id', LynNull);
  Params := Msg.Get('params', LynObj);

  if Method = 'initialize' then
  begin
    OutMsg := LynObj([
      LynStr('jsonrpc'), LynStr('2.0'),
      LynStr('id'), IdVal,
      LynStr('result'), LynObj([
        LynStr('capabilities'), LynObj([
          LynStr('textDocumentSync'), LynInt(1),
          LynStr('hoverProvider'), LynBool(True),
          LynStr('documentSymbolProvider'), LynBool(True),
          LynStr('completionProvider'), LynObj([
            LynStr('triggerCharacters'), LynArr([LynStr('@'), LynStr('<'), LynStr('.'), LynStr(' ')])
          ])
        ]),
        LynStr('serverInfo'), LynObj([LynStr('name'), LynStr('lyn-pascal-lsp'), LynStr('version'), LynStr(LYN_VERSION)])
      ])
    ]);
    Exit(True);
  end;

  if Method = 'shutdown' then
  begin
    OutMsg := LynObj([LynStr('jsonrpc'), LynStr('2.0'), LynStr('id'), IdVal, LynStr('result'), LynNull]);
    Exit(True);
  end;

  if Method = 'exit' then
  begin
    ShouldExit := True;
    Exit(False);
  end;

  if Method = 'textDocument/didOpen' then
  begin
    Uri := Params['textDocument'].GetStr('uri', '');
    Text := Params['textDocument'].GetStr('text', '');
    Docs[Uri] := LynStr(Text);
    OutMsg := LynObj([
      LynStr('jsonrpc'), LynStr('2.0'),
      LynStr('method'), LynStr('textDocument/publishDiagnostics'),
      LynStr('params'), LynObj([LynStr('uri'), LynStr(Uri), LynStr('diagnostics'), LynLspDiagnosticsFor(Uri, Text)])
    ]);
    Exit(True);
  end;

  if Method = 'textDocument/didChange' then
  begin
    Uri := Params['textDocument'].GetStr('uri', '');
    Changes := Params.Get('contentChanges', LynArr);
    if Changes.Len > 0 then
    begin
      Text := Changes.At[Changes.Len - 1].GetStr('text', '');
      Docs[Uri] := LynStr(Text);
      OutMsg := LynObj([
        LynStr('jsonrpc'), LynStr('2.0'),
        LynStr('method'), LynStr('textDocument/publishDiagnostics'),
        LynStr('params'), LynObj([LynStr('uri'), LynStr(Uri), LynStr('diagnostics'), LynLspDiagnosticsFor(Uri, Text)])
      ]);
      Exit(True);
    end;
    Exit(False);
  end;

  if Method = 'textDocument/documentSymbol' then
  begin
    Uri := Params['textDocument'].GetStr('uri', '');
    Text := Docs.GetStr(Uri, '');
    OutMsg := LynObj([LynStr('jsonrpc'), LynStr('2.0'), LynStr('id'), IdVal, LynStr('result'), LynLspDocumentSymbols(Text)]);
    Exit(True);
  end;

  if Method = 'textDocument/completion' then
  begin
    OutMsg := LynObj([LynStr('jsonrpc'), LynStr('2.0'), LynStr('id'), IdVal, LynStr('result'), LynLspCompletions]);
    Exit(True);
  end;

  if Method = 'textDocument/hover' then
  begin
    Uri := Params['textDocument'].GetStr('uri', '');
    Text := Docs.GetStr(Uri, '');
    LineNo := Integer(Params['position'].GetInt('line', 0));
    CharNo := Integer(Params['position'].GetInt('character', 0));
    Word := WordAtPos(Text, LineNo, CharNo);
    DocText := LynLspHoverDoc(Word);
    if DocText <> '' then
      OutMsg := LynObj([
        LynStr('jsonrpc'), LynStr('2.0'), LynStr('id'), IdVal,
        LynStr('result'), LynObj([LynStr('contents'), LynObj([LynStr('kind'), LynStr('markdown'), LynStr('value'), LynStr(DocText)])])
      ])
    else
      OutMsg := LynObj([LynStr('jsonrpc'), LynStr('2.0'), LynStr('id'), IdVal, LynStr('result'), LynNull]);
    Exit(True);
  end;
end;

function ReadStdinExact(Count: SizeInt; out Data: RawByteString): Boolean;
var
  Got, R: ssize_t;
begin
  SetLength(Data, Count);
  Got := 0;
  while Got < Count do
  begin
    R := fpRead(0, Data[Got + 1], Count - Got);
    if R <= 0 then Exit(False);
    Inc(Got, R);
  end;
  Result := True;
end;

function ReadLspFrame(out Body: RawByteString): Boolean;
var
  Ch: Char;
  Line: AnsiString;
  R: ssize_t;
  ContentLen, Col: SizeInt;
  K, V: AnsiString;
begin
  Result := False;
  Body := '';
  ContentLen := 0;
  while True do
  begin
    Line := '';
    while True do
    begin
      R := fpRead(0, Ch, 1);
      if R <= 0 then Exit(False);
      if Ch = #10 then Break;
      if Ch <> #13 then Line := Line + Ch;
    end;
    if Line = '' then
    begin
      if ContentLen > 0 then Break;
      Continue;
    end;
    Col := Pos(':', Line);
    if Col > 1 then
    begin
      K := LowerCase(Trim(Copy(Line, 1, Col - 1)));
      V := Trim(Copy(Line, Col + 1, Length(Line)));
      if K = 'content-length' then ContentLen := StrToIntDef(V, 0);
    end;
  end;
  if ContentLen <= 0 then Exit(False);
  Result := ReadStdinExact(ContentLen, Body);
end;

procedure WriteLspFrame(const JsonBody: RawByteString);
var
  Frame: RawByteString;
  Sent, R: ssize_t;
begin
  Frame := 'Content-Length: ' + IntToStr(Length(JsonBody)) + #13#10#13#10 + JsonBody;
  Sent := 0;
  while Sent < Length(Frame) do
  begin
    R := fpWrite(1, Frame[Sent + 1], Length(Frame) - Sent);
    if R <= 0 then Break;
    Inc(Sent, R);
  end;
end;

procedure LynLspRunStdio;
var
  Body: RawByteString;
  Msg, Docs, OutMsg: TLynVal;
  Ok, ShouldExit: Boolean;
begin
  Docs := LynObj;
  while ReadLspFrame(Body) do
  begin
    Msg := LynJsonDecode(Body, Ok);
    if not Ok then Continue;
    ShouldExit := False;
    // One message that goes wrong doesn't end the server
    try
      if LynLspHandleMessage(Msg, Docs, OutMsg, ShouldExit) then WriteLspFrame(OutMsg.ToJson)
      else if not ShouldExit and not Msg['id'].IsNull and (Msg.GetStr('method') <> '') then
        WriteLspFrame(LynObj([LynStr('jsonrpc'), LynStr('2.0'), LynStr('id'), Msg['id'],
          LynStr('error'), LynObj([LynStr('code'), LynInt(-32601), LynStr('message'), LynStr('Not available here: ' + Msg.GetStr('method'))])]).ToJson);
    except
      on E: Exception do
        if not Msg['id'].IsNull then
          WriteLspFrame(LynObj([LynStr('jsonrpc'), LynStr('2.0'), LynStr('id'), Msg['id'],
            LynStr('error'), LynObj([LynStr('code'), LynInt(-32603), LynStr('message'), LynStr(E.Message)])]).ToJson);
    end;
    if ShouldExit then Break;
  end;
end;

end.
