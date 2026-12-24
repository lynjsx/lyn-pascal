unit lyn_graph;

{$mode objfpc}{$H+}

{ Which component draws which others, with which props and which shared state: for Studio's Component Graph. And where a
  permission is asked for: for the Admin Console's Access Control. }

interface

uses
  SysUtils, StrUtils, lyn_types, lyn_jsx_parser, lyn_file_compiler;

{ components, contexts, problems. Files: whole paths below Root }
function LynComponentGraph(const Root: AnsiString; const Files: TStringArray): TLynVal;
{ key -> sources (kind, tag or component, file, line) of one file }
procedure LynAddPermissionSources(const Found: TLynVal; const Source, FileName: AnsiString; const Decls: TLynDeclArray);

implementation

function LineAt(const S: AnsiString; At: SizeInt): Integer;
var
  I: SizeInt;
begin
  Result := 1;
  for I := 1 to At - 1 do
    if S[I] = #10 then Inc(Result);
end;

{ The text in quotes that starts at At; '' when there is none }
function Quoted(const S: AnsiString; At: SizeInt): AnsiString;
var
  E: SizeInt;
begin
  Result := '';
  while (At <= Length(S)) and (S[At] = ' ') do Inc(At);
  if (At > Length(S)) or not (S[At] in ['''', '"']) then Exit;
  E := PosEx(S[At], S, At + 1);
  if E > 0 then Result := Copy(S, At + 1, E - At - 1);
end;

function IsWord(C: Char): Boolean;
begin
  Result := C in ['a'..'z', 'A'..'Z', '0'..'9', '_'];
end;

{ Where the word stands in Low from From on, as a whole word; 0: nowhere }
function FindWord(const Low, Word_: AnsiString; From: SizeInt): SizeInt;
begin
  Result := From - 1;
  repeat
    Result := PosEx(Word_, Low, Result + 1);
    if Result = 0 then Exit;
  until ((Result = 1) or not IsWord(Low[Result - 1])) and ((Result + Length(Word_) > Length(Low)) or not IsWord(Low[Result + Length(Word_)]) or not IsWord(Word_[Length(Word_)]));
end;

function InComment(const S: AnsiString; At: SizeInt): Boolean;
var
  I: SizeInt;
begin
  I := At;
  while (I > 1) and (S[I - 1] <> #10) do Dec(I);
  while (I < At) and (S[I] in [' ', #9]) do Inc(I);
  Result := Copy(S, I, 2) = '//';
end;

{ The expression from At to the comma or bracket that ends it }
function ExprAt(const S: AnsiString; At: SizeInt; out After: SizeInt): AnsiString;
var
  I, Depth: SizeInt;
begin
  I := At;
  Depth := 0;
  while I <= Length(S) do
  begin
    case S[I] of
      '''': begin
        I := PosEx('''', S, I + 1);
        if I = 0 then I := Length(S);
      end;
      '(', '[': Inc(Depth);
      ')', ']': if Depth = 0 then Break else Dec(Depth);
      ',': if Depth = 0 then Break;
    end;
    Inc(I);
  end;
  After := I;
  Result := Trim(Copy(S, At, I - At));
end;

procedure PropsOf(const Body: AnsiString; const Into: TLynVal);
const
  GETS: array[0..5, 0..1] of AnsiString = (('getstr', 'string'), ('getint', 'integer'), ('getbool', 'boolean'), ('getfloat', 'number'), ('get', 'TLynVal'), ('has', 'TLynVal'));
var
  Low, Name, Kind, Def: AnsiString;
  At, P, After: SizeInt;
  I: Integer;
  Known: Boolean;
  Preset: TLynVal;
begin
  Low := LowerCase(Body);
  At := FindWord(Low, 'props', 1);
  while At > 0 do
  begin
    P := At + 5;
    Name := '';
    Kind := 'TLynVal';
    Preset := LynNull;
    if Copy(Low, P, 1) = '[' then Name := Quoted(Body, P + 1)
    else if Copy(Low, P, 1) = '.' then
      for I := 0 to High(GETS) do
        if (Name = '') and (Copy(Low, P + 1, Length(GETS[I, 0]) + 1) = GETS[I, 0] + '(') then
        begin
          P := P + Length(GETS[I, 0]) + 2;
          Name := Quoted(Body, P);
          Kind := GETS[I, 1];
          ExprAt(Body, P, After);
          if Copy(Body, After, 1) = ',' then
          begin
            Def := ExprAt(Body, After + 1, After);
            if Def <> '' then Preset := LynStr(Def);
          end;
        end;
    if (Name <> '') and (Name <> 'children') then
    begin
      Known := False;
      for I := 0 to Into.Len - 1 do
        if Into.At[I].GetStr('name') = Name then
        begin
          Known := True;
          if Into.At[I].GetStr('type') = 'TLynVal' then Into.At[I]['type'] := LynStr(Kind);
          if Into.At[I]['default'].IsNull then Into.At[I]['default'] := Preset;
        end;
      // (a prop that nobody gives is null: none is ever required)
      if not Known then Into.Push(LynObj([LynStr('name'), LynStr(Name), LynStr('type'), LynStr(Kind), LynStr('required'), LynBool(False), LynStr('default'), Preset]));
    end;
    At := FindWord(Low, 'props', At + 5);
  end;
end;

procedure ContextsOf(const Source: AnsiString; const D: TLynDecl; const Into, All: TLynVal);
var
  Low, Key, Name, Def, Access, Body: AnsiString;
  At, P, After: SizeInt;
  I: Integer;
  One: TLynVal;
begin
  Body := Copy(Source, D.BodyStartPos, D.EndPos - D.BodyStartPos + 1);
  Low := LowerCase(Body);
  At := FindWord(Low, 'context', 1);
  while At > 0 do
  begin
    P := At + 7;
    if (Copy(Body, P, 1) = '(') and not InComment(Body, At) then
    begin
      Key := Quoted(Body, P + 1);
      ExprAt(Body, P + 1, After);
      Def := '';
      if Copy(Body, After, 1) = ',' then Def := ExprAt(Body, After + 1, After);
      // name := context(
      P := At - 1;
      while (P > 0) and (Body[P] in [' ', '=', ':', #10]) do Dec(P);
      Name := '';
      while (P > 0) and IsWord(Body[P]) do
      begin
        Name := Body[P] + Name;
        Dec(P);
      end;
      if (Key <> '') and (Name <> '') then
      begin
        Access := 'read';
        P := FindWord(Low, LowerCase(Name), 1);
        while P > 0 do
        begin
          After := P + Length(Name);
          while Copy(Low, After, 1) = ' ' do Inc(After);
          if (Copy(Low, After, 2) = ':=') and (P + Length(Name) < At - 4) or (Copy(Low, After, 2) = ':=') and (P > At) then Access := 'write';
          P := FindWord(Low, LowerCase(Name), P + 1);
        end;
        Into.Push(LynObj([LynStr('id'), LynStr('client:' + Key), LynStr('key'), LynStr(Key), LynStr('kind'), LynStr('client'), LynStr('access'), LynStr(Access), LynStr('variable'), LynStr(Name)]));
        One := LynNull;
        for I := 0 to All.Len - 1 do
          if All.At[I].GetStr('key') = Key then One := All.At[I];
        if One.IsNull then
        begin
          One := LynObj([LynStr('id'), LynStr('client:' + Key), LynStr('key'), LynStr(Key), LynStr('kind'), LynStr('client'), LynStr('default'), LynNull, LynStr('readers'), LynArr, LynStr('writers'), LynArr]);
          All.Push(One);
        end;
        if (Def <> '') and One['default'].IsNull then One['default'] := LynStr(Def);
        One['readers'].Push(LynStr(D.Name));
        if Access = 'write' then One['writers'].Push(LynStr(D.Name));
      end;
    end;
    At := FindWord(Low, 'context', At + 7);
  end;
end;

procedure RendersOf(const Source: AnsiString; const D: TLynDecl; const Known, Into: TLynVal);
var
  I, E, P: SizeInt;
  Name: AnsiString;
  Line, Col, J: Integer;
  Node: PJsxNode;
  Attrs: TLynVal;
begin
  I := D.BodyStartPos;
  while I < D.EndPos do
  begin
    if (Source[I] <> '<') or not (Source[I + 1] in ['A'..'Z']) then
    begin
      Inc(I);
      Continue;
    end;
    E := I + 1;
    while IsWord(Source[E]) do Inc(E);
    Name := LowerCase(Copy(Source, I + 1, E - I - 1));
    if Known.Has(Name) and not InComment(Source, I) then
    begin
      Attrs := LynArr;
      P := I;
      Line := LineAt(Source, I);
      Col := 1;
      Node := nil;
      try
        Node := JsxParseElement(Source, '', P, Line, Col);
        for J := 0 to High(Node^.Attrs) do Attrs.Push(LynStr(Node^.Attrs[J].Name));
        if Length(Node^.Children) > 0 then Attrs.Push(LynStr('children'));
      except
        on Err: Exception do ; // (the compiler says what is wrong with it)
      end;
      if Node <> nil then JsxFreeNode(Node);
      Into.Push(LynObj([LynStr('component'), Known[Name], LynStr('tag'), Known[Name], LynStr('props'), Attrs, LynStr('line'), LynInt(LineAt(Source, I))]));
    end;
    I := E;
  end;
end;

function Below(const Root, Path: AnsiString): AnsiString;
begin
  Result := Path;
  if Copy(Path, 1, Length(Root) + 1) = Root + '/' then Result := Copy(Path, Length(Root) + 2, Length(Path));
end;

function LynComponentGraph(const Root: AnsiString; const Files: TStringArray): TLynVal;
var
  Comps, Contexts, Problems, Known, One, Props, Uses_, Renders: TLynVal;
  Sources: TStringArray;
  Decls: array of TLynDeclArray;
  UnitName, Kind: AnsiString;
  Used: TStringArray;
  I, J: SizeInt;
begin
  Comps := LynArr;
  Contexts := LynArr;
  Problems := LynArr;
  Known := LynObj;
  Sources := nil;
  Decls := nil;
  SetLength(Sources, Length(Files));
  SetLength(Decls, Length(Files));
  for I := 0 to High(Files) do
  try
    Sources[I] := LynNormalSource(LynReadFileText(Files[I]));
    Decls[I] := LynParseDeclarations(Sources[I], Files[I], UnitName, Used);
    for J := 0 to High(Decls[I]) do
      if Decls[I][J].Kind in [dkComponent, dkPage, dkLayout, dkNotFound] then Known[LowerCase(Decls[I][J].Name)] := LynStr(Decls[I][J].Name);
  except
    on E: ELynCompileError do
      Problems.Push(LynObj([LynStr('file'), LynStr(Below(Root, Files[I])), LynStr('line'), LynInt(E.Line), LynStr('message'), LynStr(E.Message)]));
    on E: Exception do
      Problems.Push(LynObj([LynStr('file'), LynStr(Below(Root, Files[I])), LynStr('line'), LynInt(1), LynStr('message'), LynStr(E.Message)]));
  end;
  for I := 0 to High(Files) do
    for J := 0 to High(Decls[I]) do
    begin
      if not (Decls[I][J].Kind in [dkComponent, dkPage, dkLayout, dkNotFound]) then Continue;
      Props := LynArr;
      Uses_ := LynArr;
      Renders := LynArr;
      PropsOf(Copy(Sources[I], Decls[I][J].BodyStartPos, Decls[I][J].EndPos - Decls[I][J].BodyStartPos + 1), Props);
      ContextsOf(Sources[I], Decls[I][J], Uses_, Contexts);
      RendersOf(Sources[I], Decls[I][J], Known, Renders);
      Kind := 'component';
      if Decls[I][J].Kind in [dkPage, dkNotFound] then Kind := 'page' else if Decls[I][J].Kind = dkLayout then Kind := 'layout';
      One := LynObj([LynStr('id'), LynStr(Decls[I][J].Name), LynStr('name'), LynStr(Decls[I][J].Name), LynStr('file'), LynStr(Below(Root, Files[I])), LynStr('line'), LynInt(Decls[I][J].Line),
        LynStr('kind'), LynStr(Kind), LynStr('route'), LynNull, LynStr('layouts'), LynArr, LynStr('props'), Props, LynStr('renders'), Renders, LynStr('contexts'), Uses_]);
      Comps.Push(One);
    end;
  Result := LynObj([LynStr('components'), Comps, LynStr('contexts'), Contexts, LynStr('problems'), Problems]);
end;

procedure LynAddPermissionSources(const Found: TLynVal; const Source, FileName: AnsiString; const Decls: TLynDeclArray);

  procedure Add(const Key: AnsiString; const Where: TLynVal);
  begin
    if Key = '' then Exit;
    Where['file'] := LynStr(FileName);
    if not Found.Has(Key) then Found[Key] := LynArr;
    if Found[Key].Len < 50 then Found[Key].Push(Where);
  end;

  function Inside(At: SizeInt): AnsiString;
  var
    N: SizeInt;
  begin
    Result := '';
    for N := 0 to High(Decls) do
      if (At >= Decls[N].StartPos) and (At <= Decls[N].EndPos) then Result := Decls[N].Name;
  end;

const
  ASKS: array[0..2] of AnsiString = ('is_allowed', 'isallowed', 'can');
var
  Low, Tag, Word_: AnsiString;
  At, P, E: SizeInt;
  I: SizeInt;
begin
  Low := LowerCase(Source);
  At := FindWord(Low, 'permission', 1);
  while At > 0 do
  begin
    P := At + 10;
    if (Copy(Low, P, 1) = '=') and (Copy(Low, P + 1, 1) = '"') and not InComment(Source, At) then
    begin
      E := At;
      while (E > 1) and not ((Source[E] = '<') and (Source[E + 1] in ['a'..'z', 'A'..'Z'])) do Dec(E);
      I := E + 1;
      while (I < At) and (IsWord(Source[I]) or (Source[I] = '-')) do Inc(I);
      Tag := Copy(Source, E + 1, I - E - 1);
      if (Tag <> '') and (Tag[1] in ['A'..'Z']) then Add(Quoted(Source, P + 1), LynObj([LynStr('kind'), LynStr('jsx_component'), LynStr('component'), LynStr(Tag), LynStr('line'), LynInt(LineAt(Source, At))]))
      else Add(Quoted(Source, P + 1), LynObj([LynStr('kind'), LynStr('jsx_tag'), LynStr('tag'), LynStr(Tag), LynStr('component'), LynStr(Inside(At)), LynStr('line'), LynInt(LineAt(Source, At))]));
    end;
    At := FindWord(Low, 'permission', At + 10);
  end;
  for Word_ in ASKS do
  begin
    At := FindWord(Low, Word_ + '(', 1);
    while At > 0 do
    begin
      if not InComment(Source, At) and (Copy(Low, At - 1, 1) <> '.') then
        Add(Quoted(Source, At + Length(Word_) + 1), LynObj([LynStr('kind'), LynStr('component_body'), LynStr('component'), LynStr(Inside(At)), LynStr('line'), LynInt(LineAt(Source, At))]));
      At := FindWord(Low, Word_ + '(', At + 1);
    end;
  end;
  for I := 0 to High(Decls) do
    if Decls[I].PermKey <> '' then
      Add(Decls[I].PermKey, LynObj([LynStr('kind'), LynStr('component_attr'), LynStr('component'), LynStr(Decls[I].Name), LynStr('line'), LynInt(Decls[I].Line)]));
end;

end.
