unit lyn_jsx_parser;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, StrUtils, lyn_types, lyn_html;

type
  TJsxAttrKind = (jakString, jakExpr, jakBoolTrue);

  TJsxAttr = record
    Name: AnsiString;
    Kind: TJsxAttrKind;
    Value: AnsiString;
    Line: Integer;
    Col: Integer;
    Ast: TObject; // Value, once it is read (TAst, see lyn_script)
  end;
  TJsxAttrArray = array of TJsxAttr;

  TJsxNodeKind = (jnElement, jnFragment, jnText, jnExpr);

  PJsxNode = ^TJsxNode;
  TJsxNode = record
    Kind: TJsxNodeKind;
    Tag: AnsiString;
    IsComponent: Boolean;
    SelfClosing: Boolean;
    Attrs: TJsxAttrArray;
    TextOrExpr: AnsiString;
    Children: array of PJsxNode;
    Line: Integer;
    Col: Integer;
    Ast: TObject; // TextOrExpr of a jnExpr, once it is read
  end;

  TJsxSpan = record
    StartPos: SizeInt;
    EndPos: SizeInt;
    Line: Integer;
    Col: Integer;
    Root: PJsxNode;
  end;
  TJsxSpanArray = array of TJsxSpan;

  TLynDirective = record
    Name: AnsiString;
    RawArgs: AnsiString;
    Line: Integer;
  end;
  TLynDirectiveArray = array of TLynDirective;

  TLynParamDecl = record
    Name: AnsiString;
    TypeName: AnsiString;
    DefaultVal: AnsiString;
  end;
  TLynParamDeclArray = array of TLynParamDecl;

  TLynDeclKind = (dkComponent, dkPage, dkLayout, dkNotFound, dkRoute, dkRpc, dkHelper);

  TLynDecl = record
    Kind: TLynDeclKind;
    Name: AnsiString;
    HeaderText: AnsiString;
    Params: TLynParamDeclArray;
    ReturnType: AnsiString;
    Directives: TLynDirectiveArray;
    RoutePath: AnsiString;
    RouteMethod: AnsiString;
    AuthRole: AnsiString;
    HasAuth: Boolean;
    IsPublic: Boolean;
    AdminArgs: AnsiString;
    HasAdmin: Boolean;
    PermKey: AnsiString;
    PermLabel: AnsiString;
    PermGroup: AnsiString;
    RateLimitMax: Integer;
    RateLimitPer: Integer;
    MiddlewareName: AnsiString;
    ServiceName: AnsiString;
    ScheduleExpr: AnsiString;
    StartPos: SizeInt;
    BodyStartPos: SizeInt;
    EndPos: SizeInt;
    Line: Integer;
    RawBody: AnsiString;
  end;
  TLynDeclArray = array of TLynDecl;

function JsxNewNode(Kind: TJsxNodeKind; Line, Col: Integer): PJsxNode;
procedure JsxFreeNode(N: PJsxNode);
function JsxParseElement(const Src, FileName: AnsiString; var PosIdx: SizeInt; var Line, Col: Integer): PJsxNode;
function JsxExtractSpans(const Src, FileName: AnsiString; out Permissions: TStringArray): TJsxSpanArray;
procedure JsxFreeSpans(var Spans: TJsxSpanArray);
function LynTakeUses(var Src: AnsiString; const FileName: AnsiString): TStringArray;
function LynParseDeclarations(const Src, FileName: AnsiString; out UnitName: AnsiString; out ExtraUses: TStringArray): TLynDeclArray;
function LynExtractDirectiveArg(const RawArgs, Key: AnsiString; const Def: AnsiString = ''): AnsiString;
function LynExtractPositionalArg(const RawArgs: AnsiString; Index: Integer; const Def: AnsiString = ''): AnsiString;

implementation

function JsxNewNode(Kind: TJsxNodeKind; Line, Col: Integer): PJsxNode;
begin
  New(Result);
  Result^ := Default(TJsxNode);
  Result^.Kind := Kind;
  Result^.Line := Line;
  Result^.Col := Col;
end;

procedure JsxFreeNode(N: PJsxNode);
var
  I: SizeInt;
begin
  if N = nil then Exit;
  for I := 0 to High(N^.Children) do
    JsxFreeNode(N^.Children[I]);
  Dispose(N);
end;

procedure JsxFreeSpans(var Spans: TJsxSpanArray);
var
  I: SizeInt;
begin
  for I := 0 to High(Spans) do
    JsxFreeNode(Spans[I].Root);
  SetLength(Spans, 0);
end;

procedure AdvanceChar(const Src: AnsiString; var PosIdx: SizeInt; var Line, Col: Integer); inline;
begin
  if PosIdx <= Length(Src) then
  begin
    if Src[PosIdx] = #10 then
    begin
      Inc(Line);
      Col := 1;
    end
    else
      Inc(Col);
    Inc(PosIdx);
  end;
end;

procedure SkipWhitespace(const Src: AnsiString; var PosIdx: SizeInt; var Line, Col: Integer);
begin
  while (PosIdx <= Length(Src)) and (Src[PosIdx] in [' ', #9, #13, #10]) do
    AdvanceChar(Src, PosIdx, Line, Col);
end;

function CanStartJsxAt(const Src: AnsiString; PosIdx: SizeInt): Boolean; forward;
function CanStartFragmentAt(const Src: AnsiString; PosIdx: SizeInt): Boolean; forward;

function ReadBalancedBraces(const Src, FileName: AnsiString; var PosIdx: SizeInt; var Line, Col: Integer): AnsiString;
var
  StartIdx, Depth: SizeInt;
  OpenLine, OpenCol: Integer;
  InStr: Char;
begin
  OpenLine := Line;
  OpenCol := Col;
  AdvanceChar(Src, PosIdx, Line, Col); // consume '{'
  StartIdx := PosIdx;
  Depth := 1;
  InStr := #0;
  while (PosIdx <= Length(Src)) and (Depth > 0) do
  begin
    if InStr <> #0 then
    begin
      if (Src[PosIdx] = '\') and (InStr = '"') and (PosIdx + 1 <= Length(Src)) then
      begin
        AdvanceChar(Src, PosIdx, Line, Col);
        AdvanceChar(Src, PosIdx, Line, Col);
        Continue;
      end;
      if (Src[PosIdx] = InStr) then
      begin
        if (InStr = '''') and (PosIdx + 1 <= Length(Src)) and (Src[PosIdx + 1] = '''') then
        begin
          AdvanceChar(Src, PosIdx, Line, Col);
          AdvanceChar(Src, PosIdx, Line, Col);
          Continue;
        end;
        InStr := #0;
      end;
      AdvanceChar(Src, PosIdx, Line, Col);
      Continue;
    end;

    // Markup in the expression: its text may have quotes, braces in quotes and //
    if (Src[PosIdx] = '<') and (CanStartJsxAt(Src, PosIdx) or CanStartFragmentAt(Src, PosIdx)) then
    begin
      JsxFreeNode(JsxParseElement(Src, FileName, PosIdx, Line, Col));
      Continue;
    end;

    // Skip // comments inside expression
    if (Src[PosIdx] = '/') and (PosIdx + 1 <= Length(Src)) and (Src[PosIdx + 1] = '/') then
    begin
      while (PosIdx <= Length(Src)) and (Src[PosIdx] <> #10) do
        AdvanceChar(Src, PosIdx, Line, Col);
      Continue;
    end;
    // Skip (* ... *) comments
    if (Src[PosIdx] = '(') and (PosIdx + 1 <= Length(Src)) and (Src[PosIdx + 1] = '*') then
    begin
      AdvanceChar(Src, PosIdx, Line, Col);
      AdvanceChar(Src, PosIdx, Line, Col);
      while (PosIdx + 1 <= Length(Src)) and not ((Src[PosIdx] = '*') and (Src[PosIdx + 1] = ')')) do
        AdvanceChar(Src, PosIdx, Line, Col);
      if PosIdx + 1 <= Length(Src) then
      begin
        AdvanceChar(Src, PosIdx, Line, Col);
        AdvanceChar(Src, PosIdx, Line, Col);
      end;
      Continue;
    end;

    if Copy(Src, PosIdx, 2) = '/*' then
    begin
      AdvanceChar(Src, PosIdx, Line, Col);
      AdvanceChar(Src, PosIdx, Line, Col);
      while (PosIdx <= Length(Src)) and (Copy(Src, PosIdx, 2) <> '*/') do AdvanceChar(Src, PosIdx, Line, Col);
      AdvanceChar(Src, PosIdx, Line, Col);
      AdvanceChar(Src, PosIdx, Line, Col);
      Continue;
    end;

    if (Src[PosIdx] = '''') or (Src[PosIdx] = '"') or (Src[PosIdx] = '`') then
    begin
      InStr := Src[PosIdx];
      AdvanceChar(Src, PosIdx, Line, Col);
      Continue;
    end;
    if Src[PosIdx] = '{' then Inc(Depth)
    else if Src[PosIdx] = '}' then
    begin
      Dec(Depth);
      if Depth = 0 then
      begin
        Result := Copy(Src, StartIdx, PosIdx - StartIdx);
        AdvanceChar(Src, PosIdx, Line, Col); // consume '}'
        Exit;
      end;
    end;
    AdvanceChar(Src, PosIdx, Line, Col);
  end;
  raise ELynCompileError.Create('LYN001', FileName, OpenLine, OpenCol, 'Unclosed JSX expression "{"');
end;

{ &copy; and the like as the character they stand for: what markup holds is text, and it is escaped when it is drawn }
function DecodeEntities(const S, FileName: AnsiString; Line, Col: Integer): AnsiString;
const
  NAMES: array[0..67, 0..1] of AnsiString = (
    ('amp', '&'),
    ('lt', '<'),
    ('gt', '>'),
    ('quot', '"'),
    ('apos', ''''),
    ('nbsp', #$C2#$A0),
    ('copy', #$C2#$A9),
    ('reg', #$C2#$AE),
    ('trade', #$E2#$84#$A2),
    ('hellip', #$E2#$80#$A6),
    ('mdash', #$E2#$80#$94),
    ('ndash', #$E2#$80#$93),
    ('lsquo', #$E2#$80#$98),
    ('rsquo', #$E2#$80#$99),
    ('ldquo', #$E2#$80#$9C),
    ('rdquo', #$E2#$80#$9D),
    ('laquo', #$C2#$AB),
    ('raquo', #$C2#$BB),
    ('middot', #$C2#$B7),
    ('bull', #$E2#$80#$A2),
    ('times', #$C3#$97),
    ('divide', #$C3#$B7),
    ('minus', #$E2#$88#$92),
    ('plusmn', #$C2#$B1),
    ('deg', #$C2#$B0),
    ('euro', #$E2#$82#$AC),
    ('pound', #$C2#$A3),
    ('yen', #$C2#$A5),
    ('cent', #$C2#$A2),
    ('sect', #$C2#$A7),
    ('para', #$C2#$B6),
    ('larr', #$E2#$86#$90),
    ('rarr', #$E2#$86#$92),
    ('uarr', #$E2#$86#$91),
    ('darr', #$E2#$86#$93),
    ('harr', #$E2#$86#$94),
    ('check', #$E2#$9C#$93),
    ('cross', #$E2#$9C#$97),
    ('star', #$E2#$98#$86),
    ('starf', #$E2#$98#$85),
    ('ensp', #$E2#$80#$82),
    ('emsp', #$E2#$80#$83),
    ('thinsp', #$E2#$80#$89),
    ('zwj', #$E2#$80#$8D),
    ('zwnj', #$E2#$80#$8C),
    ('shy', #$C2#$AD),
    ('eacute', #$C3#$A9),
    ('egrave', #$C3#$A8),
    ('uuml', #$C3#$BC),
    ('ouml', #$C3#$B6),
    ('auml', #$C3#$A4),
    ('szlig', #$C3#$9F),
    ('ntilde', #$C3#$B1),
    ('ccedil', #$C3#$A7),
    ('micro', #$C2#$B5),
    ('half', #$C2#$BD),
    ('frac12', #$C2#$BD),
    ('frac14', #$C2#$BC),
    ('infin', #$E2#$88#$9E),
    ('ne', #$E2#$89#$A0),
    ('le', #$E2#$89#$A4),
    ('ge', #$E2#$89#$A5),
    ('asymp', #$E2#$89#$88),
    ('hearts', #$E2#$99#$A5),
    ('lbrace', '{'),
    ('rbrace', '}'),
    ('lcub', '{'),
    ('rcub', '}'));
var
  I, J, N: SizeInt;
  Name: AnsiString;
  Code: Integer;
begin
  if Pos('&', S) = 0 then Exit(S);
  Result := '';
  I := 1;
  while I <= Length(S) do
  begin
    J := I + 1;
    if S[I] = '&' then
      while (J <= Length(S)) and (S[J] in ['a'..'z', 'A'..'Z', '0'..'9', '#']) do Inc(J);
    if (S[I] <> '&') or (J > Length(S)) or (S[J] <> ';') or (J = I + 1) then
    begin
      Result := Result + S[I];
      Inc(I);
      Continue;
    end;
    Name := Copy(S, I + 1, J - I - 1);
    if Name[1] = '#' then
    begin
      Delete(Name, 1, 1);
      if (Name <> '') and (Name[1] in ['x', 'X']) then Name[1] := '$';
      if not TryStrToInt(Name, Code) or (Code < 32) or (Code > $10FFFF) or ((Code >= $D800) and (Code <= $DFFF)) then
        raise ELynCompileError.Create('LYN004', FileName, Line, Col, '&#' + Name + '; is no character');
      Result := Result + LynUtf8Char(Code);
    end
    else
    begin
      N := High(NAMES);
      while (N >= 0) and (NAMES[N][0] <> Name) do Dec(N);
      if N < 0 then raise ELynCompileError.Create('LYN004', FileName, Line, Col, '&' + Name + '; isn''t known here: write the character itself, or its number');
      Result := Result + NAMES[N][1];
    end;
    I := J + 1;
  end;
end;

function ReadAttrString(const Src, FileName: AnsiString; var PosIdx: SizeInt; var Line, Col: Integer): AnsiString;
var
  Quote: Char;
  OpenLine, OpenCol: Integer;
  SB: TStringBuilder;
begin
  Quote := Src[PosIdx];
  OpenLine := Line;
  OpenCol := Col;
  AdvanceChar(Src, PosIdx, Line, Col);
  SB := TStringBuilder.Create(32);
  try
    // (a backslash is a sign like any other, as in HTML: pattern="\d+")
    while PosIdx <= Length(Src) do
    begin
      if Src[PosIdx] = Quote then
      begin
        if (Quote = '''') and (PosIdx + 1 <= Length(Src)) and (Src[PosIdx + 1] = '''') then
        begin
          SB.Append('''');
          AdvanceChar(Src, PosIdx, Line, Col);
          AdvanceChar(Src, PosIdx, Line, Col);
          Continue;
        end;
        AdvanceChar(Src, PosIdx, Line, Col);
        Exit(DecodeEntities(SB.ToString, FileName, OpenLine, OpenCol));
      end;
      SB.Append(Src[PosIdx]);
      AdvanceChar(Src, PosIdx, Line, Col);
    end;
    raise ELynCompileError.Create('LYN002', FileName, OpenLine, OpenCol, 'Unterminated string literal in JSX attribute');
  finally
    SB.Free;
  end;
end;

procedure AddChild(Parent, Child: PJsxNode);
var
  N: SizeInt;
begin
  N := Length(Parent^.Children);
  SetLength(Parent^.Children, N + 1);
  Parent^.Children[N] := Child;
end;

function JsxParseElement(const Src, FileName: AnsiString; var PosIdx: SizeInt; var Line, Col: Integer): PJsxNode;
var
  OpenLine, OpenCol: Integer;
  TagStart, NameStart, AttrIdx, CloseStart: SizeInt;
  TagName, CloseTag, AttrName, LowTag, LowAttr, AttrVal: AnsiString;
  Attr: TJsxAttr;
  Child: PJsxNode;
  TextBuf: TStringBuilder;
  procedure FlushText;
  var
    Txt: AnsiString;
    TN: PJsxNode;
  begin
    if TextBuf.Length = 0 then Exit;
    Txt := TextBuf.ToString;
    TextBuf.Clear;
    // Drop pure newline+indent whitespace between tags
    if (Trim(Txt) = '') and ((Pos(#10, Txt) > 0) or (Pos(#13, Txt) > 0)) then Exit;
    TN := JsxNewNode(jnText, Line, Col);
    TN^.TextOrExpr := DecodeEntities(Txt, FileName, Line, Col);
    AddChild(Result, TN);
  end;
begin
  OpenLine := Line;
  OpenCol := Col;
  if (PosIdx > Length(Src)) or (Src[PosIdx] <> '<') then
    raise ELynCompileError.Create('LYN001', FileName, Line, Col, 'Expected "<" to start JSX element');
  AdvanceChar(Src, PosIdx, Line, Col); // '<'

  // Fragment <> ... </>
  if (PosIdx <= Length(Src)) and (Src[PosIdx] = '>') then
  begin
    AdvanceChar(Src, PosIdx, Line, Col);
    Result := JsxNewNode(jnFragment, OpenLine, OpenCol);
    Result^.Tag := '';
    TextBuf := TStringBuilder.Create(64);
    try
      while PosIdx <= Length(Src) do
      begin
        if (Src[PosIdx] = '<') and (PosIdx + 2 <= Length(Src)) and (Copy(Src, PosIdx, 3) = '</>') then
        begin
          FlushText;
          AdvanceChar(Src, PosIdx, Line, Col);
          AdvanceChar(Src, PosIdx, Line, Col);
          AdvanceChar(Src, PosIdx, Line, Col);
          Exit;
        end;
        if Src[PosIdx] = '{' then
        begin
          FlushText;
          Child := JsxNewNode(jnExpr, Line, Col);
          Child^.TextOrExpr := Trim(ReadBalancedBraces(Src, FileName, PosIdx, Line, Col));
          if Child^.TextOrExpr <> '' then AddChild(Result, Child) else JsxFreeNode(Child);
          Continue;
        end;
        if (Src[PosIdx] = '<') and (PosIdx + 1 <= Length(Src)) and (Src[PosIdx + 1] in ['A'..'Z', 'a'..'z', '>']) then
        begin
          FlushText;
          AddChild(Result, JsxParseElement(Src, FileName, PosIdx, Line, Col));
          Continue;
        end;
        TextBuf.Append(Src[PosIdx]);
        AdvanceChar(Src, PosIdx, Line, Col);
      end;
      JsxFreeNode(Result);
      raise ELynCompileError.Create('LYN003', FileName, OpenLine, OpenCol, 'Unclosed JSX fragment "<>"');
    finally
      TextBuf.Free;
    end;
  end;

  TagStart := PosIdx;
  while (PosIdx <= Length(Src)) and (Src[PosIdx] in ['a'..'z', 'A'..'Z', '0'..'9', '_', '-', ':', '.']) do
    AdvanceChar(Src, PosIdx, Line, Col);
  TagName := Copy(Src, TagStart, PosIdx - TagStart);
  if TagName = '' then
    raise ELynCompileError.Create('LYN001', FileName, OpenLine, OpenCol, 'Invalid JSX tag name');

  LowTag := LowerCase(TagName);
  // Security H-25: forbid <script> and <base> in JSX
  if (LowTag = 'script') or (LowTag = 'base') then
    raise ELynCompileError.Create('LYN025', FileName, OpenLine, OpenCol, 'SECURITY(H-25): <' + TagName + '> elements are forbidden in JSX');

  Result := JsxNewNode(jnElement, OpenLine, OpenCol);
  Result^.Tag := TagName;
  Result^.IsComponent := TagName[1] in ['A'..'Z'];

  // Parse attributes
  try
    while PosIdx <= Length(Src) do
    begin
      SkipWhitespace(Src, PosIdx, Line, Col);
      if PosIdx > Length(Src) then
        raise ELynCompileError.Create('LYN003', FileName, OpenLine, OpenCol, 'Unclosed JSX opening tag <' + TagName + '>');
      if (Src[PosIdx] = '/') and (PosIdx + 1 <= Length(Src)) and (Src[PosIdx + 1] = '>') then
      begin
        AdvanceChar(Src, PosIdx, Line, Col);
        AdvanceChar(Src, PosIdx, Line, Col);
        Result^.SelfClosing := True;
        Exit;
      end;
      if Src[PosIdx] = '>' then
      begin
        AdvanceChar(Src, PosIdx, Line, Col);
        Break;
      end;

      Attr := Default(TJsxAttr);
      Attr.Line := Line;
      Attr.Col := Col;
      NameStart := PosIdx;
      while (PosIdx <= Length(Src)) and (Src[PosIdx] in ['a'..'z', 'A'..'Z', '0'..'9', '_', '-', ':', '.']) do
        AdvanceChar(Src, PosIdx, Line, Col);
      AttrName := Copy(Src, NameStart, PosIdx - NameStart);
      if AttrName = '' then
        raise ELynCompileError.Create('LYN002', FileName, Line, Col, 'Unexpected character "' + Src[PosIdx] + '" in <' + TagName + '> attributes');
      Attr.Name := AttrName;
      SkipWhitespace(Src, PosIdx, Line, Col);

      if (PosIdx <= Length(Src)) and (Src[PosIdx] = '=') then
      begin
        AdvanceChar(Src, PosIdx, Line, Col);
        SkipWhitespace(Src, PosIdx, Line, Col);
        if PosIdx > Length(Src) then
          raise ELynCompileError.Create('LYN002', FileName, Line, Col, 'Expected value for attribute "' + AttrName + '"');
        if (Src[PosIdx] = '"') or (Src[PosIdx] = '''') then
        begin
          Attr.Kind := jakString;
          Attr.Value := ReadAttrString(Src, FileName, PosIdx, Line, Col);
          // Security H-25: reject javascript:/vbscript:/data: in URL attributes
          LowAttr := LowerCase(AttrName);
          if (LowAttr = 'href') or (LowAttr = 'src') or (LowAttr = 'action') or (LowAttr = 'formaction') then
            if not LynIsSafeUrl(Attr.Value) then
              raise ELynCompileError.Create('LYN025', FileName, Attr.Line, Attr.Col, 'SECURITY(H-25): Unsafe URL scheme in ' + AttrName + ' attribute');
        end
        else if Src[PosIdx] = '{' then
        begin
          Attr.Kind := jakExpr;
          Attr.Value := Trim(ReadBalancedBraces(Src, FileName, PosIdx, Line, Col));
        end
        else
          raise ELynCompileError.Create('LYN002', FileName, Line, Col, 'Attribute "' + AttrName + '" value must be quoted string or {expression}');
      end
      else
      begin
        Attr.Kind := jakBoolTrue;
        Attr.Value := 'true';
      end;

      AttrVal := Attr.Value;
      AttrIdx := Length(Result^.Attrs);
      SetLength(Result^.Attrs, AttrIdx + 1);
      Result^.Attrs[AttrIdx] := Attr;
      if AttrVal = '' then ; // silence unused hint
    end;

    if LynIsVoidTag(LowTag) then
    begin
      Result^.SelfClosing := True;
      Exit;
    end;

    // Parse children until </TagName>
    TextBuf := TStringBuilder.Create(64);
    try
      while PosIdx <= Length(Src) do
      begin
        if (Src[PosIdx] = '<') and (PosIdx + 1 <= Length(Src)) and (Src[PosIdx + 1] = '/') then
        begin
          FlushText;
          AdvanceChar(Src, PosIdx, Line, Col);
          AdvanceChar(Src, PosIdx, Line, Col);
          CloseStart := PosIdx;
          while (PosIdx <= Length(Src)) and (Src[PosIdx] in ['a'..'z', 'A'..'Z', '0'..'9', '_', '-', ':', '.']) do
            AdvanceChar(Src, PosIdx, Line, Col);
          CloseTag := Copy(Src, CloseStart, PosIdx - CloseStart);
          SkipWhitespace(Src, PosIdx, Line, Col);
          if (PosIdx > Length(Src)) or (Src[PosIdx] <> '>') then
            raise ELynCompileError.Create('LYN003', FileName, Line, Col, 'Expected ">" in closing tag </' + CloseTag + '>');
          AdvanceChar(Src, PosIdx, Line, Col);
          if CloseTag <> TagName then
            raise ELynCompileError.Create('LYN003', FileName, OpenLine, OpenCol, 'Mismatched JSX closing tag: expected </' + TagName + '>, found </' + CloseTag + '>');
          Exit;
        end;
        // Skip HTML comments <!-- ... -->
        if Copy(Src, PosIdx, 4) = '<!--' then
        begin
          FlushText;
          while (PosIdx <= Length(Src)) and (Copy(Src, PosIdx, 3) <> '-->') do
            AdvanceChar(Src, PosIdx, Line, Col);
          if Copy(Src, PosIdx, 3) = '-->' then
          begin
            AdvanceChar(Src, PosIdx, Line, Col);
            AdvanceChar(Src, PosIdx, Line, Col);
            AdvanceChar(Src, PosIdx, Line, Col);
          end;
          Continue;
        end;
        if Src[PosIdx] = '{' then
        begin
          FlushText;
          Child := JsxNewNode(jnExpr, Line, Col);
          Child^.TextOrExpr := Trim(ReadBalancedBraces(Src, FileName, PosIdx, Line, Col));
          if Child^.TextOrExpr <> '' then AddChild(Result, Child) else JsxFreeNode(Child);
          Continue;
        end;
        if (Src[PosIdx] = '<') and (PosIdx + 1 <= Length(Src)) and (Src[PosIdx + 1] in ['A'..'Z', 'a'..'z', '>']) then
        begin
          FlushText;
          AddChild(Result, JsxParseElement(Src, FileName, PosIdx, Line, Col));
          Continue;
        end;
        TextBuf.Append(Src[PosIdx]);
        AdvanceChar(Src, PosIdx, Line, Col);
      end;
      raise ELynCompileError.Create('LYN003', FileName, OpenLine, OpenCol, 'Unclosed JSX tag <' + TagName + '>');
    finally
      TextBuf.Free;
    end;
  except
    JsxFreeNode(Result);
    raise;
  end;
end;

procedure CollectPermissions(N: PJsxNode; var Perms: TStringArray);
var
  I, J, K: SizeInt;
  Found: Boolean;
begin
  if N = nil then Exit;
  for I := 0 to High(N^.Attrs) do
    if (LowerCase(N^.Attrs[I].Name) = 'permission') and (N^.Attrs[I].Kind = jakString) and (Trim(N^.Attrs[I].Value) <> '') then
    begin
      Found := False;
      for J := 0 to High(Perms) do
        if Perms[J] = Trim(N^.Attrs[I].Value) then begin Found := True; Break; end;
      if not Found then
      begin
        K := Length(Perms);
        SetLength(Perms, K + 1);
        Perms[K] := Trim(N^.Attrs[I].Value);
      end;
    end;
  for I := 0 to High(N^.Children) do
    CollectPermissions(N^.Children[I], Perms);
end;

function CanStartJsxAt(const Src: AnsiString; PosIdx: SizeInt): Boolean;
var
  J: SizeInt;
  PrevTok: AnsiString;
  NextCh: Char;
begin
  Result := False;
  if (PosIdx + 1 > Length(Src)) or (Src[PosIdx] <> '<') then Exit;
  NextCh := Src[PosIdx + 1];
  if not (NextCh in ['A'..'Z', 'a'..'z']) then Exit; // <> is CanStartFragmentAt's
  // Check preceding non-whitespace character
  J := PosIdx - 1;
  while (J >= 1) and (Src[J] in [' ', #9, #13, #10]) do Dec(J);
  if J < 1 then Exit(True);
  // After '(' or '[' or ',' or '=' (from ':=' or '=>') or '?' or ':' or ';' -> JSX start!
  if Src[J] in ['(', '[', ',', '=', '?', ':', ';', '{'] then Exit(True);
  // After keywords: return, then, else, begin, do
  if Src[J] in ['a'..'z', 'A'..'Z', '_'] then
  begin
    PrevTok := '';
    while (J >= 1) and (Src[J] in ['a'..'z', 'A'..'Z', '0'..'9', '_']) do
    begin
      PrevTok := Src[J] + PrevTok;
      Dec(J);
    end;
    PrevTok := LowerCase(PrevTok);
    if (PrevTok = 'return') or (PrevTok = 'then') or (PrevTok = 'else') or
       (PrevTok = 'begin') or (PrevTok = 'do') or (PrevTok = 'of') or (PrevTok = 'and') or (PrevTok = 'or') then
      Exit(True);
  end;
end;

function CanStartFragmentAt(const Src: AnsiString; PosIdx: SizeInt): Boolean;
var
  J: SizeInt;
  PrevTok: AnsiString;
begin
  Result := False;
  if Copy(Src, PosIdx, 2) <> '<>' then Exit;
  // Distinguish JSX fragment <> from Pascal not-equal operator a <> b!
  J := PosIdx - 1;
  while (J >= 1) and (Src[J] in [' ', #9, #13, #10]) do Dec(J);
  if J < 1 then Exit(True);
  if Src[J] in ['(', '[', ',', '=', '?', ':', ';', '{'] then Exit(True);
  if Src[J] in ['a'..'z', 'A'..'Z', '_'] then
  begin
    PrevTok := '';
    while (J >= 1) and (Src[J] in ['a'..'z', 'A'..'Z', '0'..'9', '_']) do
    begin
      PrevTok := Src[J] + PrevTok;
      Dec(J);
    end;
    PrevTok := LowerCase(PrevTok);
    if (PrevTok = 'return') or (PrevTok = 'then') or (PrevTok = 'else') or (PrevTok = 'begin') then
      Exit(True);
  end;
end;

function JsxExtractSpans(const Src, FileName: AnsiString; out Permissions: TStringArray): TJsxSpanArray;
var
  I, StartP, N: SizeInt;
  Line, Col, StartL, StartC: Integer;
  Node: PJsxNode;
begin
  Result := nil;
  Permissions := nil;
  I := 1;
  Line := 1;
  Col := 1;
  while I <= Length(Src) do
  begin
    // Line comment //
    if (Src[I] = '/') and (I + 1 <= Length(Src)) and (Src[I + 1] = '/') then
    begin
      while (I <= Length(Src)) and (Src[I] <> #10) do AdvanceChar(Src, I, Line, Col);
      Continue;
    end;
    // Block comment (* ... *)
    if (Src[I] = '(') and (I + 1 <= Length(Src)) and (Src[I + 1] = '*') then
    begin
      AdvanceChar(Src, I, Line, Col);
      AdvanceChar(Src, I, Line, Col);
      while (I + 1 <= Length(Src)) and not ((Src[I] = '*') and (Src[I + 1] = ')')) do
        AdvanceChar(Src, I, Line, Col);
      if I + 1 <= Length(Src) then begin AdvanceChar(Src, I, Line, Col); AdvanceChar(Src, I, Line, Col); end;
      Continue;
    end;
    // Pascal curly comment { ... } outside JSX
    if Src[I] = '{' then
    begin
      while (I <= Length(Src)) and (Src[I] <> '}') do AdvanceChar(Src, I, Line, Col);
      if I <= Length(Src) then AdvanceChar(Src, I, Line, Col);
      Continue;
    end;
    // Pascal single-quoted string
    if Src[I] = '''' then
    begin
      AdvanceChar(Src, I, Line, Col);
      while I <= Length(Src) do
      begin
        if Src[I] = '''' then
        begin
          AdvanceChar(Src, I, Line, Col);
          if (I <= Length(Src)) and (Src[I] = '''') then AdvanceChar(Src, I, Line, Col)
          else Break;
        end
        else
          AdvanceChar(Src, I, Line, Col);
      end;
      Continue;
    end;
    // Double-quoted string
    if Src[I] = '"' then
    begin
      AdvanceChar(Src, I, Line, Col);
      while I <= Length(Src) do
      begin
        if (Src[I] = '\') and (I + 1 <= Length(Src)) then
        begin
          AdvanceChar(Src, I, Line, Col);
          AdvanceChar(Src, I, Line, Col);
        end
        else if Src[I] = '"' then
        begin
          AdvanceChar(Src, I, Line, Col);
          Break;
        end
        else
          AdvanceChar(Src, I, Line, Col);
      end;
      Continue;
    end;

    // JSX start check
    if (Src[I] = '<') and (((Copy(Src, I, 2) = '<>') and CanStartFragmentAt(Src, I)) or
       ((Copy(Src, I, 2) <> '<>') and CanStartJsxAt(Src, I))) then
    begin
      StartP := I;
      StartL := Line;
      StartC := Col;
      Node := JsxParseElement(Src, FileName, I, Line, Col);
      CollectPermissions(Node, Permissions);
      N := Length(Result);
      SetLength(Result, N + 1);
      Result[N].StartPos := StartP;
      Result[N].EndPos := I;
      Result[N].Line := StartL;
      Result[N].Col := StartC;
      Result[N].Root := Node;
      Continue;
    end;

    AdvanceChar(Src, I, Line, Col);
  end;
end;

{ Directive & Declaration Parser }

function StripQuotes(const S: AnsiString): AnsiString;
var
  T: AnsiString;
begin
  T := Trim(S);
  if (Length(T) >= 2) and (((T[1] = '''') and (T[Length(T)] = '''')) or ((T[1] = '"') and (T[Length(T)] = '"'))) then
    Result := Copy(T, 2, Length(T) - 2)
  else
    Result := T;
end;

function SplitDirectiveArgs(const RawArgs: AnsiString): TStringArray;
var
  I, Start: SizeInt;
  InQ: Char;
  Depth, N: SizeInt;
  Part: AnsiString;
begin
  Result := nil;
  if Trim(RawArgs) = '' then Exit;
  Start := 1;
  InQ := #0;
  Depth := 0;
  for I := 1 to Length(RawArgs) + 1 do
  begin
    if I <= Length(RawArgs) then
    begin
      if InQ <> #0 then
      begin
        if RawArgs[I] = InQ then InQ := #0;
        Continue;
      end;
      if RawArgs[I] in ['''', '"'] then begin InQ := RawArgs[I]; Continue; end;
      if RawArgs[I] in ['(', '[', '{'] then begin Inc(Depth); Continue; end;
      if RawArgs[I] in [')', ']', '}'] then begin Dec(Depth); Continue; end;
      if (RawArgs[I] <> ',') or (Depth > 0) then Continue;
    end;
    Part := Trim(Copy(RawArgs, Start, I - Start));
    if Part <> '' then
    begin
      N := Length(Result);
      SetLength(Result, N + 1);
      Result[N] := Part;
    end;
    Start := I + 1;
  end;
end;

function LynExtractDirectiveArg(const RawArgs, Key: AnsiString; const Def: AnsiString): AnsiString;
var
  Parts: TStringArray;
  I, Eq: SizeInt;
  K, V: AnsiString;
begin
  Result := Def;
  Parts := SplitDirectiveArgs(RawArgs);
  for I := 0 to High(Parts) do
  begin
    Eq := Pos('=', Parts[I]);
    if Eq > 0 then
    begin
      K := LowerCase(Trim(Copy(Parts[I], 1, Eq - 1)));
      V := StripQuotes(Copy(Parts[I], Eq + 1, Length(Parts[I])));
      if K = LowerCase(Key) then Exit(V);
    end;
  end;
end;

function LynExtractPositionalArg(const RawArgs: AnsiString; Index: Integer; const Def: AnsiString): AnsiString;
var
  Parts: TStringArray;
  I, PosCount: SizeInt;
begin
  Result := Def;
  Parts := SplitDirectiveArgs(RawArgs);
  PosCount := 0;
  for I := 0 to High(Parts) do
  begin
    if Pos('=', Parts[I]) > 0 then Continue;
    if PosCount = Index then Exit(StripQuotes(Parts[I]));
    Inc(PosCount);
  end;
end;

{ S with spaces instead of Pascal's comments, each line and column where it was }
function WithoutComments(const S: AnsiString): AnsiString;
var
  I: SizeInt;
  Close: AnsiString;
begin
  Result := S;
  I := 1;
  while I <= Length(S) do
  begin
    Close := '';
    if S[I] = '{' then Close := '}'
    else if Copy(S, I, 2) = '(*' then Close := '*)'
    else if Copy(S, I, 2) = '//' then Close := #10
    else if S[I] = '''' then
    begin
      repeat Inc(I) until (I > Length(S)) or (S[I] in ['''', #10]);
    end;
    if Close <> '' then
      while (I <= Length(S)) and (Copy(S, I, Length(Close)) <> Close) do
      begin
        if S[I] <> #10 then Result[I] := ' ';
        Inc(I);
      end;
    if (Close <> '') and (Close <> #10) and (I <= Length(S)) then
    begin
      Result[I] := ' ';
      if Length(Close) = 2 then begin Inc(I); Result[I] := ' '; end;
    end;
    Inc(I);
  end;
end;

{ The names of the uses clause, which stands above all else. Src keeps its lines, with spaces where the clause was }
function LynTakeUses(var Src: AnsiString; const FileName: AnsiString): TStringArray;
var
  Plain: AnsiString;
  At, Ends, I: SizeInt;
  Line, N: Integer;
  Item: AnsiString;
begin
  Result := nil;
  Plain := WithoutComments(Src);
  At := 1;
  Line := 1;
  while (At <= Length(Plain)) and (Plain[At] in [' ', #9, #13, #10]) do
  begin
    if Plain[At] = #10 then Inc(Line);
    Inc(At);
  end;
  if (LowerCase(Copy(Plain, At, 4)) <> 'uses') or (At + 4 > Length(Plain)) or not (Plain[At + 4] in [' ', #9, #13, #10]) then Exit;
  Ends := PosEx(';', Plain, At);
  if Ends = 0 then raise ELynCompileError.Create('LYN22', FileName, Line, 1, 'The names after uses end with ;');
  for Item in SplitString(Copy(Plain, At + 4, Ends - At - 4), ',') do
    if Trim(Item) <> '' then
    begin
      N := Length(Result);
      SetLength(Result, N + 1);
      Result[N] := Trim(Item);
    end;
  for I := At to Ends do
    if Src[I] <> #10 then Src[I] := ' ';
end;

{ A function's head ends with the ; that isn't between its parameters }
function HeadIsWhole(const S: AnsiString): Boolean;
var
  I: SizeInt;
  Depth: Integer;
  Quoted: Boolean;
begin
  Depth := 0;
  Quoted := False;
  for I := 1 to Length(S) do
    if S[I] = '''' then Quoted := not Quoted
    else if Quoted then Continue
    else if S[I] = '(' then Inc(Depth)
    else if S[I] = ')' then Dec(Depth)
    else if (S[I] = ';') and (Depth <= 0) then Exit(True);
  Result := False;
end;

function ParseParamList(const ParamText: AnsiString): TLynParamDeclArray;
var
  Groups: TStringArray;
  I, J, Colon, Eq, N: SizeInt;
  G, NamesPart, TypePart, DefPart: AnsiString;
  Names: TStringArray;
  PName: AnsiString;
begin
  Result := nil;
  if Trim(ParamText) = '' then Exit;
  Groups := SplitString(ParamText, ';');
  for I := 0 to High(Groups) do
  begin
    G := Trim(Groups[I]);
    if G = '' then Continue;
    if Pos('const ', LowerCase(G)) = 1 then G := Trim(Copy(G, 7, Length(G)))
    else if Pos('var ', LowerCase(G)) = 1 then G := Trim(Copy(G, 5, Length(G)));
    DefPart := '';
    Eq := Pos('=', G);
    if Eq > 0 then
    begin
      DefPart := Trim(Copy(G, Eq + 1, Length(G)));
      G := Trim(Copy(G, 1, Eq - 1));
    end;
    Colon := Pos(':', G);
    if Colon > 0 then
    begin
      NamesPart := Trim(Copy(G, 1, Colon - 1));
      TypePart := Trim(Copy(G, Colon + 1, Length(G)));
    end
    else
    begin
      NamesPart := G;
      TypePart := 'TLynVal';
    end;
    Names := SplitString(NamesPart, ',');
    for J := 0 to High(Names) do
    begin
      PName := Trim(Names[J]);
      if PName = '' then Continue;
      N := Length(Result);
      SetLength(Result, N + 1);
      Result[N].Name := PName;
      Result[N].TypeName := TypePart;
      Result[N].DefaultVal := DefPart;
    end;
  end;
end;

function LynParseDeclarations(const Src, FileName: AnsiString; out UnitName: AnsiString; out ExtraUses: TStringArray): TLynDeclArray;
const
  DIRECTIVES: array[0..16] of AnsiString = ('page', 'field', 'layout', 'notfound', 'component', 'route', 'rpc', 'server',
    'public', 'auth', 'permission', 'admin', 'ratelimit', 'middleware', 'service', 'schedule', 'unit');
var
  Lines: TStringList;
  LineOffsets: array of SizeInt;
  I, LineNo, P, Q, BodyStart, BodyEnd, Depth, DeclIdx, N: SizeInt;
  TrimLine, LowLine, DirName, DirArgs, Hdr, FnName, ParamsStr, RetType, Text: AnsiString;
  PendingDirs: TLynDirectiveArray;
  Decl: TLynDecl;
  J: SizeInt;
  Tok: AnsiString;
  { A guard that no function follows guards nothing }
  procedure Orphans;
  begin
    if Length(PendingDirs) > 0 then
      raise ELynCompileError.Create('LYN22', FileName, PendingDirs[0].Line, 1, '@' + PendingDirs[0].Name + ' stands right above the function it is about');
  end;

  function NextIdentAt(const S: AnsiString; var Idx: SizeInt): AnsiString;
  var
    St: SizeInt;
  begin
    while (Idx <= Length(S)) and (not (S[Idx] in ['a'..'z', 'A'..'Z', '_'])) do Inc(Idx);
    St := Idx;
    while (Idx <= Length(S)) and (S[Idx] in ['a'..'z', 'A'..'Z', '0'..'9', '_']) do Inc(Idx);
    Result := Copy(S, St, Idx - St);
  end;
begin
  Result := nil;
  UnitName := '';
  Text := StringReplace(Src, #13#10, #10, [rfReplaceAll]);
  ExtraUses := LynTakeUses(Text, FileName);
  PendingDirs := nil;
  Lines := TStringList.Create;
  try
    Lines.Text := Text;
    SetLength(LineOffsets, Lines.Count + 1);
    P := 1;
    for I := 0 to Lines.Count - 1 do
    begin
      LineOffsets[I] := P;
      P := P + Length(Lines[I]) + 1;
    end;
    LineOffsets[Lines.Count] := Length(Src) + 1;

    I := 0;
    while I < Lines.Count do
    begin
      TrimLine := Trim(Lines[I]);
      LowLine := LowerCase(TrimLine);

      // Directives: // @Name(...)
      if (Pos('// @', TrimLine) = 1) or (Pos('//@', TrimLine) = 1) then
      begin
        P := Pos('@', TrimLine) + 1;
        Q := P;
        while (Q <= Length(TrimLine)) and (TrimLine[Q] in ['a'..'z', 'A'..'Z', '0'..'9', '_']) do Inc(Q);
        DirName := LowerCase(Copy(TrimLine, P, Q - P));
        DirArgs := '';
        if (Q <= Length(TrimLine)) and (TrimLine[Q] = '(') then
        begin
          DirArgs := Trim(Copy(TrimLine, Q + 1, Length(TrimLine)));
          if (Length(DirArgs) > 0) and (DirArgs[Length(DirArgs)] = ')') then
            SetLength(DirArgs, Length(DirArgs) - 1)
          else
            raise ELynCompileError.Create('LYN22', FileName, I + 1, 1, '@' + DirName + '(... needs its ) on the same line, and nothing behind it');
        end
        else if Trim(Copy(TrimLine, Q, Length(TrimLine))) <> '' then
          raise ELynCompileError.Create('LYN22', FileName, I + 1, 1, 'Nothing may stand behind @' + DirName + ' on its line');
        // A guard that is misspelled would otherwise be no guard at all
        for J := 0 to High(DIRECTIVES) do
          if DIRECTIVES[J] = DirName then Break
          else if J = High(DIRECTIVES) then
            raise ELynCompileError.Create('LYN22', FileName, I + 1, 1, 'There is no // @' + Copy(TrimLine, P, Q - P) +
              '. There are: Page, Layout, NotFound, Component, Route, Rpc, Public, Auth, Permission, Admin, RateLimit, Middleware, Service, Schedule and Unit');
        if DirName = 'unit' then
          UnitName := LynExtractPositionalArg(DirArgs, 0, UnitName)
        else
        begin
          N := Length(PendingDirs);
          SetLength(PendingDirs, N + 1);
          PendingDirs[N].Name := DirName;
          PendingDirs[N].RawArgs := DirArgs;
          PendingDirs[N].Line := I + 1;
        end;
        Inc(I);
        Continue;
      end;

      // Top-level function/procedure declaration (column 0 / unindented)
      if ((Pos('function ', LowLine) = 1) or (Pos('procedure ', LowLine) = 1)) and
         (Length(Lines[I]) > 0) and (not (Lines[I][1] in [' ', #9])) then
      begin
        Decl := Default(TLynDecl);
        Decl.Line := I + 1;
        Decl.StartPos := LineOffsets[I];
        Decl.Directives := PendingDirs;
        PendingDirs := nil;

        Hdr := TrimLine;
        LineNo := I;
        while not HeadIsWhole(WithoutComments(Hdr)) and (LineNo + 1 < Lines.Count) do
        begin
          Inc(LineNo);
          Hdr := Hdr + #10 + Trim(Lines[LineNo]);
        end;
        Hdr := Trim(StringReplace(WithoutComments(Hdr), #10, ' ', [rfReplaceAll]));
        Decl.HeaderText := Hdr;

        // Parse name, params, return type
        P := Pos(' ', Hdr) + 1;
        FnName := NextIdentAt(Hdr, P);
        Decl.Name := FnName;
        ParamsStr := '';
        RetType := '';
        Q := Pos('(', Hdr);
        if Q > 0 then
        begin
          BodyStart := Pos(')', Hdr);
          if BodyStart > Q then
          begin
            ParamsStr := Copy(Hdr, Q + 1, BodyStart - Q - 1);
            Q := PosEx(':', Hdr, BodyStart);
            if Q > 0 then
            begin
              BodyEnd := PosEx(';', Hdr, Q);
              if BodyEnd > Q then RetType := Trim(Copy(Hdr, Q + 1, BodyEnd - Q - 1));
            end;
          end;
        end
        else
        begin
          Q := Pos(':', Hdr);
          if Q > 0 then
          begin
            BodyEnd := PosEx(';', Hdr, Q);
            if BodyEnd > Q then RetType := Trim(Copy(Hdr, Q + 1, BodyEnd - Q - 1));
          end;
        end;
        Decl.Params := ParseParamList(ParamsStr);
        Decl.ReturnType := RetType;

        // Apply directives
        for J := 0 to High(Decl.Directives) do
        begin
          if Decl.Directives[J].Name = 'page' then
          begin
            Decl.Kind := dkPage;
            Decl.RoutePath := LynExtractPositionalArg(Decl.Directives[J].RawArgs, 0, '/');
            Decl.RouteMethod := 'GET';
          end
          else if Decl.Directives[J].Name = 'layout' then
            Decl.Kind := dkLayout
          else if Decl.Directives[J].Name = 'notfound' then
            Decl.Kind := dkNotFound
          else if Decl.Directives[J].Name = 'component' then
            Decl.Kind := dkComponent
          else if Decl.Directives[J].Name = 'route' then
          begin
            if (UpperCase(RetType) = 'TLYNNODE') then
            begin
              Decl.Kind := dkPage;
              Decl.RoutePath := LynExtractPositionalArg(Decl.Directives[J].RawArgs, 0, '/');
              Decl.RouteMethod := 'GET';
            end
            else
            begin
              Decl.Kind := dkRoute;
              Tok := UpperCase(LynExtractPositionalArg(Decl.Directives[J].RawArgs, 0, 'GET'));
              if (Tok = 'GET') or (Tok = 'POST') or (Tok = 'PUT') or (Tok = 'PATCH') or (Tok = 'DELETE') then
              begin
                Decl.RouteMethod := Tok;
                Decl.RoutePath := LynExtractPositionalArg(Decl.Directives[J].RawArgs, 1, '/');
              end
              else
              begin
                Decl.RoutePath := LynExtractPositionalArg(Decl.Directives[J].RawArgs, 0, '/');
                Decl.RouteMethod := UpperCase(LynExtractDirectiveArg(Decl.Directives[J].RawArgs, 'method', 'GET'));
              end;
            end;
          end
          else if (Decl.Directives[J].Name = 'rpc') or (Decl.Directives[J].Name = 'server') then
            Decl.Kind := dkRpc
          else if Decl.Directives[J].Name = 'public' then
            Decl.IsPublic := True
          else if Decl.Directives[J].Name = 'auth' then
          begin
            Decl.HasAuth := True;
            Decl.AuthRole := LynExtractDirectiveArg(Decl.Directives[J].RawArgs, 'role', LynExtractPositionalArg(Decl.Directives[J].RawArgs, 0, ''));
          end
          else if Decl.Directives[J].Name = 'admin' then
          begin
            Decl.HasAdmin := True;
            Decl.AdminArgs := Decl.Directives[J].RawArgs;
          end
          else if (Decl.Directives[J].Name = 'field') and (LynExtractPositionalArg(Decl.Directives[J].RawArgs, 0) = '') then
            raise ELynCompileError.Create('LYN22', FileName, Decl.Directives[J].Line, 1, '@Field needs the name of the parameter it is about: // @Field(''reason'', label=''Why'')')
          else if Decl.Directives[J].Name = 'permission' then
          begin
            Decl.PermKey := LynExtractPositionalArg(Decl.Directives[J].RawArgs, 0, LynExtractDirectiveArg(Decl.Directives[J].RawArgs, 'key', ''));
            Decl.PermLabel := LynExtractDirectiveArg(Decl.Directives[J].RawArgs, 'label', LynExtractPositionalArg(Decl.Directives[J].RawArgs, 1, Decl.PermKey));
            Decl.PermGroup := LynExtractDirectiveArg(Decl.Directives[J].RawArgs, 'group', LynExtractPositionalArg(Decl.Directives[J].RawArgs, 2, 'General'));
          end
          else if Decl.Directives[J].Name = 'ratelimit' then
          begin
            Decl.RateLimitMax := StrToIntDef(LynExtractDirectiveArg(Decl.Directives[J].RawArgs, 'max', LynExtractPositionalArg(Decl.Directives[J].RawArgs, 0, '60')), 0);
            Decl.RateLimitPer := StrToIntDef(LynExtractDirectiveArg(Decl.Directives[J].RawArgs, 'per', LynExtractPositionalArg(Decl.Directives[J].RawArgs, 1, '60')), 0);
            if (Decl.RateLimitMax < 1) or (Decl.RateLimitPer < 1) then
              raise ELynCompileError.Create('LYN22', FileName, Decl.Directives[J].Line, 1, '@RateLimit(10, 60) means 10 calls in 60 seconds: both are whole numbers above 0');
          end
          else if Decl.Directives[J].Name = 'middleware' then
            Decl.MiddlewareName := LynExtractPositionalArg(Decl.Directives[J].RawArgs, 0, '')
          else if Decl.Directives[J].Name = 'service' then
            Decl.ServiceName := LynExtractPositionalArg(Decl.Directives[J].RawArgs, 0, '')
          else if Decl.Directives[J].Name = 'schedule' then
            Decl.ScheduleExpr := LynExtractPositionalArg(Decl.Directives[J].RawArgs, 0, '');
        end;

        // Default classification when no explicit @Page/@Route/@Rpc/@Layout/@NotFound directive
        if (Decl.Kind = dkComponent) and (Length(Decl.Directives) = 0) then
        begin
          if (UpperCase(RetType) = 'TLYNNODE') and (Length(FnName) > 0) and (FnName[1] in ['A'..'Z']) then
            Decl.Kind := dkComponent
          else
            Decl.Kind := dkHelper;
        end;

        // A guard alone says that the browser may call it (@Rpc can be left out), unless it draws markup
        if (Decl.Kind = dkComponent) and (UpperCase(RetType) <> 'TLYNNODE') then
        begin
          Decl.Kind := dkHelper;
          for J := 0 to High(Decl.Directives) do
            if (Decl.Directives[J].Name = 'public') or (Decl.Directives[J].Name = 'auth') or (Decl.Directives[J].Name = 'permission') or
               (Decl.Directives[J].Name = 'admin') or (Decl.Directives[J].Name = 'ratelimit') then Decl.Kind := dkRpc;
        end;

        // Find body end: top-level `end;` at column 0
        BodyStart := LineOffsets[LineNo + 1];
        Decl.BodyStartPos := BodyStart;
        Inc(LineNo);
        Depth := 0;
        while LineNo < Lines.Count do
        begin
          if (Lines[LineNo] = 'end;') or (Pos('end;', Trim(Lines[LineNo])) = 1) and (Length(Lines[LineNo]) > 0) and (not (Lines[LineNo][1] in [' ', #9])) then
          begin
            Decl.EndPos := LineOffsets[LineNo] + Length(Lines[LineNo]);
            Break;
          end;
          Inc(LineNo);
        end;
        if Decl.EndPos = 0 then Decl.EndPos := Length(Src);
        Decl.RawBody := Copy(Src, Decl.StartPos, Decl.EndPos - Decl.StartPos + 1);

        DeclIdx := Length(Result);
        SetLength(Result, DeclIdx + 1);
        Result[DeclIdx] := Decl;
        I := LineNo + 1;
        Continue;
      end;

      if (TrimLine <> '') and (Pos('//', TrimLine) <> 1) then Orphans;
      Inc(I);
    end;
    Orphans;
  finally
    Lines.Free;
  end;
end;

end.
