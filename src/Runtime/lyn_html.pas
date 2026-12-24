unit lyn_html;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, StrUtils, lyn_types;

type
  TLynPermissionCheckFunc = function(const PermKey: AnsiString): Boolean;

var
  GLynPermissionChecker: TLynPermissionCheckFunc = nil;

{ Url, or about:blank when its scheme could run script on the page (javascript:) or open a page of its own
  (data:text/html). Only known schemes and relative addresses are kept. The browser does the same: runtime/lyn.js. }
function LynSafeUrl(const Url, Attr: AnsiString): AnsiString;
function LynIsSafeUrl(const Url: AnsiString): Boolean;
function LynIsVoidTag(const Tag: AnsiString): Boolean;
function LynAttrNameValid(const Name: AnsiString): Boolean;

function LynH(const Tag: AnsiString; const Attrs: TLynVal; const Children: array of TLynNode): TLynNode; overload;
function LynH(const Tag: AnsiString; const Attrs: TLynVal): TLynNode; overload;
function LynFrag(const Children: array of TLynNode): TLynNode;
function LynClasses(const Parts: array of TLynVal): TLynVal;
function LynStyleStr(const Obj: TLynVal): AnsiString;
function LynStripCrLf(const S: AnsiString): AnsiString;
function LynSafeCsvCell(const S: AnsiString): AnsiString;

{ One line for the log: control characters can't start another line or colour the terminal }
function LynLogText(const S: AnsiString; MaxLen: Integer = 500): AnsiString;

implementation

{ The scheme of Url as a browser finds it: leading blanks and control characters don't count, nor do tabs and line
  breaks inside it. '' for a relative address. }
function UrlScheme(const Url: AnsiString; out Bare: AnsiString): AnsiString;
var
  I, From: SizeInt;
  C: Char;
begin
  Result := '';
  Bare := '';
  From := 1;
  while (From <= Length(Url)) and (Url[From] <= ' ') do Inc(From);
  for I := From to Length(Url) do
    if not (Url[I] in [#9, #10, #13]) then
    begin
      Bare := Bare + Url[I];
      if Length(Bare) >= 40 then Break; // enough for any scheme and for data:image/
    end;
  if (Bare = '') or not (Bare[1] in ['a'..'z', 'A'..'Z']) then Exit;
  for I := 2 to Length(Bare) do
  begin
    C := Bare[I];
    if C = ':' then Exit(LowerCase(Copy(Bare, 1, I - 1)));
    if not (C in ['a'..'z', 'A'..'Z', '0'..'9', '+', '-', '.']) then Exit;
  end;
  if Length(Bare) >= 40 then Result := LowerCase(Bare); // no scheme is that long, so none that is known
end;

function LynSafeUrl(const Url, Attr: AnsiString): AnsiString;
var
  Scheme, Bare, One: AnsiString;
  Parts: TStringArray;
  I, P: SizeInt;
begin
  Result := Url;
  if Attr = 'srcset' then
  begin
    // Each candidate is "URL [descriptor]"; one unsafe URL blanks the whole list
    Parts := SplitString(Url, ',');
    for I := 0 to High(Parts) do
    begin
      One := Trim(Parts[I]);
      P := 1;
      while (P <= Length(One)) and (One[P] > ' ') do Inc(P);
      SetLength(One, P - 1);
      if LynSafeUrl(One, 'src') <> One then Exit('about:blank');
    end;
    Exit;
  end;
  Scheme := UrlScheme(Url, Bare);
  if (Scheme = '') or (Scheme = 'http') or (Scheme = 'https') or (Scheme = 'mailto') or (Scheme = 'tel') or
     (Scheme = 'sms') or (Scheme = 'blob') then Exit;
  if (Scheme = 'data') and ((Attr = 'src') or (Attr = 'poster')) and (Pos('data:image/', LowerCase(Bare)) = 1) then Exit;
  Result := 'about:blank';
end;

function LynIsSafeUrl(const Url: AnsiString): Boolean;
begin
  Result := LynSafeUrl(Url, 'href') = Url;
end;

function LynIsVoidTag(const Tag: AnsiString): Boolean;
var
  L: AnsiString;
begin
  L := LowerCase(Tag);
  Result := (L = 'area') or (L = 'base') or (L = 'br') or (L = 'col') or
            (L = 'embed') or (L = 'hr') or (L = 'img') or (L = 'input') or
            (L = 'link') or (L = 'meta') or (L = 'param') or (L = 'source') or
            (L = 'track') or (L = 'wbr');
end;

function LynAttrNameValid(const Name: AnsiString): Boolean;
var
  I: SizeInt;
  C: Char;
begin
  if Name = '' then Exit(False);
  for I := 1 to Length(Name) do
  begin
    C := Name[I];
    if not (C in ['a'..'z', 'A'..'Z', '0'..'9', '-', '_', ':', '.']) then
      Exit(False);
  end;
  Result := True;
end;

{ A semicolon or brace in a style value stays part of it }
function CssEscape(const S: AnsiString): AnsiString;
var
  I: SizeInt;
begin
  Result := '';
  I := 1;
  while I <= Length(S) do
  begin
    if (S[I] = '\') and (I < Length(S)) then
    begin
      Result := Result + S[I] + S[I + 1];
      Inc(I, 2);
      Continue;
    end;
    if S[I] in [';', '{', '}', '\'] then Result := Result + '\';
    Result := Result + S[I];
    Inc(I);
  end;
end;

function LynStyleStr(const Obj: TLynVal): AnsiString;
var
  I: SizeInt;
  P: TLynPair;
begin
  if Obj.Kind in [lvStr, lvRawHtml] then Exit(Obj.SVal);
  Result := '';
  if Obj.Kind <> lvObj then Exit;
  for I := 0 to Obj.Len - 1 do
  begin
    P := LynPairAt(Obj, I);
    if P.Val.IsNull or ((P.Val.Kind = lvBool) and not P.Val.BVal) then Continue;
    if Result <> '' then Result := Result + ';';
    Result := Result + CssEscape(P.Key) + ':' + CssEscape(P.Val.AsStr);
  end;
end;

{ A list of class names, or a map whose values say which of its keys count }
function TokenList(const V: TLynVal): AnsiString;
var
  I: SizeInt;
  P: TLynPair;
  T: AnsiString;
begin
  Result := '';
  for I := 0 to V.Len - 1 do
  begin
    if V.Kind = lvArr then
    begin
      if not V.At[I].Truthy then Continue;
      T := V.At[I].AsStr;
    end
    else
    begin
      P := LynPairAt(V, I);
      if not P.Val.Truthy then Continue;
      T := P.Key;
    end;
    if Result <> '' then Result := Result + ' ';
    Result := Result + T;
  end;
end;

{ These lists and the rules below are those of applyAttr() in runtime/lyn.js: what the server draws, the browser
  draws again in the same way }
function IsUrlAttr(const LowName: AnsiString): Boolean;
begin
  Result := (LowName = 'href') or (LowName = 'xlink:href') or (LowName = 'src') or (LowName = 'action') or
            (LowName = 'formaction') or (LowName = 'poster') or (LowName = 'cite') or (LowName = 'srcset') or
            (LowName = 'data') or (LowName = 'background') or (LowName = 'ping') or (LowName = 'manifest');
end;

function IsBoolAttr(const LowName: AnsiString): Boolean;
begin
  Result := (LowName = 'disabled') or (LowName = 'checked') or (LowName = 'selected') or
            (LowName = 'readonly') or (LowName = 'required') or (LowName = 'multiple') or
            (LowName = 'autofocus') or (LowName = 'hidden') or (LowName = 'open') or (LowName = 'novalidate');
end;

{ A tag's name comes from the source; one from data (LynH(x['tag'], ...)) can't be a script or break out of its tag }
function TagAllowed(const Tag: AnsiString): Boolean;
var
  I: SizeInt;
  L: AnsiString;
begin
  Result := False;
  if (Tag = '') or not (Tag[1] in ['a'..'z', 'A'..'Z']) then Exit;
  for I := 2 to Length(Tag) do
    if not (Tag[I] in ['a'..'z', 'A'..'Z', '0'..'9', '-', '_', ':', '.']) then Exit;
  L := LowerCase(Tag);
  while Pos(':', L) > 0 do Delete(L, 1, Pos(':', L));
  Result := (L <> 'base') and (L <> 'script');
end;

{ <select value> says which option is chosen, as in the browser's own drawing. Html: options that LynH has made }
function ChooseOption(const Html, Value: AnsiString): AnsiString;
var
  P, E, V: SizeInt;
  Rest, Head, Mine: AnsiString;
  Found: Boolean;
begin
  Result := '';
  Rest := Html;
  Found := False;
  repeat
    P := Pos('<option', Rest);
    if P = 0 then Break;
    E := PosEx('>', Rest, P);
    if E = 0 then Break;
    Result := Result + Copy(Rest, 1, P - 1);
    Head := StringReplace(Copy(Rest, P, E - P), ' selected=""', '', []);
    Delete(Rest, 1, E);
    V := Pos(' value="', Head);
    if V > 0 then Mine := Copy(Head, V + 8, PosEx('"', Head, V + 8) - V - 8)
    else Mine := Trim(Copy(Rest, 1, Pos('</option>', Rest) - 1));
    if not Found and (Mine = Value) then
    begin
      Head := Head + ' selected=""';
      Found := True;
    end;
    Result := Result + Head + '>';
  until False;
  Result := Result + Rest;
end;

{ The value of a field, as the browser's runtime has it: true is 1, false and null are empty }
function FieldText(const V: TLynVal): AnsiString;
begin
  if V.IsNull then Exit('');
  if V.Kind = lvBool then begin if V.BVal then Exit('1') else Exit(''); end;
  Result := V.AsStr;
end;

function LynH(const Tag: AnsiString; const Attrs: TLynVal; const Children: array of TLynNode): TLynNode;
var
  SB: TStringBuilder;
  I: SizeInt;
  P: TLynPair;
  K, LowK, LowTag, SVal, RawHtmlVal, Chosen, Inner: AnsiString;
  HasRawHtml, HasChosen: Boolean;
begin
  if not TagAllowed(Tag) then
    raise Exception.Create('<' + LynEscapeHtml(Copy(Tag, 1, 40)) + '> can''t be made in markup: ' +
      'scripts belong in a file in public/, brought in with LynPageHead');
  if (Attrs.Kind = lvObj) and Attrs.Has('permission') then
  begin
    // Nobody to ask means no: an app without permissions hides it
    SVal := Trim(Attrs.GetStr('permission', ''));
    if (SVal <> '') and not (Assigned(GLynPermissionChecker) and GLynPermissionChecker(SVal)) then
      Exit(LynNodeRaw(''));
  end;

  SB := TStringBuilder.Create(128);
  HasRawHtml := False;
  HasChosen := False;
  Chosen := '';
  LowTag := LowerCase(Tag);
  RawHtmlVal := '';
  try
    SB.Append('<');
    SB.Append(Tag);
    if Attrs.Kind = lvObj then
      for I := 0 to Attrs.Len - 1 do
      begin
        P := LynPairAt(Attrs, I);
        K := P.Key;
        if K = 'className' then K := 'class'
        else if K = 'htmlFor' then K := 'for';
        LowK := LowerCase(K);
        if (K = 'key') or (K = 'ref') or (LowK = 'permission') then Continue;
        if LowK = 'html' then
        begin
          HasRawHtml := True;
          if (P.Val.Kind <> lvBool) then RawHtmlVal := P.Val.AsStr;
          SB.Append(' data-pe-html=""');
          Continue;
        end;
        // Handlers are attached in the browser; one given as text would run whatever is in the data
        if (Pos('on', LowK) = 1) or (LowK = 'srcdoc') or not LynAttrNameValid(K) then Continue;
        if (LowK = 'value') and ((LowTag = 'select') or (LowTag = 'textarea')) then
        begin
          HasChosen := not P.Val.IsNull;
          Chosen := LynEscapeHtml(FieldText(P.Val));
          Continue;
        end;
        // (an option without a value has its text as its value)
        if (LowK = 'value') and ((P.Val.Kind = lvBool) and P.Val.BVal or (LowTag = 'option') and (FieldText(P.Val) = '')) then
        begin
          SB.Append(' ' + K + '="' + FieldText(P.Val) + '"');
          Continue;
        end;
        if IsBoolAttr(LowK) then
        begin
          if P.Val.Truthy then SB.Append(' ' + K + '=""');
          Continue;
        end;
        if (P.Val.Kind = lvBool) and ((LowK = 'draggable') or (LowK = 'spellcheck') or (LowK = 'contenteditable') or (Pos('aria-', LowK) = 1)) then
          SVal := P.Val.AsStr
        else if P.Val.IsNull or ((P.Val.Kind = lvBool) and not P.Val.BVal) then
          Continue
        else if P.Val.Kind = lvBool then
          SVal := ''
        else if LowK = 'style' then
          SVal := LynStyleStr(P.Val)
        else if P.Val.Kind in [lvArr, lvObj] then
          SVal := TokenList(P.Val)
        else
          SVal := P.Val.AsStr;
        if (LowK = 'class') and (SVal = '') then Continue;
        if IsUrlAttr(LowK) then SVal := LynSafeUrl(SVal, LowK);
        SB.Append(' ' + K + '="' + LynEscapeHtml(SVal) + '"');
      end;
    SB.Append('>');

    if not LynIsVoidTag(Tag) then
    begin
      if HasRawHtml then
        SB.Append(RawHtmlVal)
      else
      begin
        Inner := '';
        for I := 0 to High(Children) do Inner := Inner + Children[I].Html;
        if HasChosen and (LowTag = 'textarea') then Inner := Chosen
        else if HasChosen then Inner := ChooseOption(Inner, Chosen);
        // HTML leaves out a line break right after these tags
        if ((LowTag = 'textarea') or (LowTag = 'pre')) and (Inner <> '') and (Inner[1] = #10) then Inner := #10 + Inner;
        SB.Append(Inner);
      end;
      SB.Append('</' + Tag + '>');
    end;
    Result.Html := SB.ToString;
  finally
    SB.Free;
  end;
end;

function LynH(const Tag: AnsiString; const Attrs: TLynVal): TLynNode;
begin
  Result := LynH(Tag, Attrs, []);
end;

function LynFrag(const Children: array of TLynNode): TLynNode;
var
  SB: TStringBuilder;
  I: SizeInt;
begin
  SB := TStringBuilder.Create(128);
  try
    for I := 0 to High(Children) do
      SB.Append(Children[I].Html);
    Result.Html := SB.ToString;
  finally
    SB.Free;
  end;
end;

{ Texts, lists, maps of name and condition, and pairs: ['is-open', Open]. runtime/pascal.js does the same }
function LynClasses(const Parts: array of TLynVal): TLynVal;
var
  Names: AnsiString;

  procedure Add(const V: TLynVal);
  var
    J: SizeInt;
    P: TLynPair;
  begin
    if not V.Truthy then Exit;
    case V.Kind of
      lvArr:
        if (V.Len = 2) and (V.At[0].Kind = lvStr) and (V.At[1].Kind in [lvNull, lvBool, lvInt, lvFloat]) then
        begin
          if V.At[1].Truthy then Add(V.At[0]);
        end
        else
          for J := 0 to V.Len - 1 do Add(V.At[J]);
      lvObj:
        for J := 0 to V.Len - 1 do
        begin
          P := LynPairAt(V, J);
          if P.Val.Truthy then Add(LynStr(P.Key));
        end;
      lvBool: ;
    else
      if Trim(V.AsStr) = '' then Exit;
      if Names <> '' then Names := Names + ' ';
      Names := Names + Trim(V.AsStr);
    end;
  end;

var
  I: SizeInt;
begin
  Names := '';
  for I := 0 to High(Parts) do Add(Parts[I]);
  Result := LynStr(Names);
end;

function LynStripCrLf(const S: AnsiString): AnsiString;
begin
  Result := StringReplace(S, #13, '', [rfReplaceAll]);
  Result := StringReplace(Result, #10, '', [rfReplaceAll]);
  Result := StringReplace(Result, #0, '', [rfReplaceAll]);
end;

function LynSafeCsvCell(const S: AnsiString): AnsiString;
var
  T: AnsiString;
  I: SizeInt;
  D: Double;
begin
  T := S;
  // A spreadsheet runs a cell that starts like a formula, also after blanks. A number like -5 stays one
  I := 1;
  while (I <= Length(T)) and (T[I] in [' ', #9, #13, #10, #0]) do Inc(I);
  if (I <= Length(T)) and ((T[I] in ['=', '+', '-', '@']) or (Copy(T, I, 3) = #$EF#$BC#$9D)) and not ((I = 1) and LynTryStrToFloat(T, D)) or ((Length(T) > 0) and (T[1] in [#9, #13])) then
    T := '''' + T;
  if (Pos(',', T) > 0) or (Pos('"', T) > 0) or (Pos(#10, T) > 0) or (Pos(#13, T) > 0) then
    Result := '"' + StringReplace(T, '"', '""', [rfReplaceAll]) + '"'
  else
    Result := T;
end;

function LynLogText(const S: AnsiString; MaxLen: Integer): AnsiString;
var
  I: SizeInt;
begin
  Result := Copy(S, 1, MaxLen);
  for I := 1 to Length(Result) do
    if Result[I] in [#0..#31, #127] then Result[I] := ' ';
end;

end.
