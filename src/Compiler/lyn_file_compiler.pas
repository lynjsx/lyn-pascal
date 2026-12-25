unit lyn_file_compiler;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, StrUtils, Math, lyn_types, lyn_jsx_parser, lyn_script, lyn_client_emitter, lyn_value_params;

type
  TLynCompiledComponent = record
    Name: AnsiString;
    Kind: TLynDeclKind;
    RoutePath: AnsiString;
    RouteMethod: AnsiString;
    IsInteractive: Boolean;
    HasAuth: Boolean;
    AuthRole: AnsiString;
    IsPublic: Boolean;
    HasAdmin: Boolean;
    AdminArgs: AnsiString;
    PermKey: AnsiString;
    PermLabel: AnsiString;
    PermGroup: AnsiString;
    RateLimitMax: Integer;
    RateLimitPer: Integer;
    MiddlewareName: AnsiString;
    ServiceName: AnsiString;
    ScheduleExpr: AnsiString;
    ParamCount: Integer;
    ParamNames: TStringArray;
    ParamTypes: TStringArray;
    JsCode: AnsiString;
    SourceMapJson: AnsiString;
    Needs: TLynNeeds;
    FormJs: AnsiString;       // its browser form, or a function's browser version; '' when nothing uses it
    FormNeeds: TLynNeeds;
    HasGuard: Boolean;        // it says who may call it
    Directives: TLynDirectiveArray;
    ParamDefaults: TStringArray;
    HeaderText, ReturnType: AnsiString;
    Line: Integer;
  end;
  TLynCompiledComponentArray = array of TLynCompiledComponent;

  TLynCompiledFile = record
    SourceFile: AnsiString;
    UnitName: AnsiString;
    PascalCode: AnsiString;
    JsCode: AnsiString;
    SourceMapJson: AnsiString;
    LineMap: array of Integer; // of each line of PascalCode (from 1) the line in the file it comes from, 0 when from none
    Components: TLynCompiledComponentArray;
    Permissions: TStringArray;
    Needs: TLynNeeds;         // of all its components
    ByValue: TLynValueParamArray; // what lyn_value_params left as it is; At: the line in the file
  end;

function LynSanitizeUnitName(const FilePath: AnsiString): AnsiString;
{ Line breaks as #10 alone, and no byte order mark: every position in the source counts from this text }
function LynNormalSource(const S: AnsiString): AnsiString;
{ Compiles one file of a project whose declarations are all known (TLynProject.AddSource) }
function LynCompileInProject(P: TLynProject; const Source, FileName: AnsiString; const Decls: TLynDeclArray; const UnitName: AnsiString; const ExtraUses: TStringArray): TLynCompiledFile;
{ The browser forms of what F declares, once every file of the project is compiled and it is known which are used }
procedure LynAddForms(P: TLynProject; var F: TLynCompiledFile);
{ A file by itself; KnownRpcs are server functions declared elsewhere }
function LynCompileSource(const Source, FileName: AnsiString; const KnownRpcs: TStringArray): TLynCompiledFile;

implementation

type
  TSourceEdit = record
    StartPos: SizeInt;
    EndPos: SizeInt;
    Text: AnsiString;
    About: SizeInt;           // the place in the file that Text is made of
  end;

procedure AddUniqueStr(var Arr: TStringArray; const S: AnsiString);
var
  I, N: SizeInt;
begin
  if S = '' then Exit;
  for I := 0 to High(Arr) do
    if Arr[I] = S then Exit;
  N := Length(Arr);
  SetLength(Arr, N + 1);
  Arr[N] := S;
end;

function LynSanitizeUnitName(const FilePath: AnsiString): AnsiString;
var
  Base: AnsiString;
  I: SizeInt;
  SB: TStringBuilder;
begin
  Base := ChangeFileExt(ExtractFileName(FilePath), '');
  SB := TStringBuilder.Create(Length(Base) + 8);
  try
    SB.Append('lyn_u_');
    for I := 1 to Length(Base) do
      if Base[I] in ['a'..'z', 'A'..'Z', '0'..'9', '_'] then
        SB.Append(LowerCase(Base[I]))
      else
        SB.Append('_');
    Result := SB.ToString;
  finally
    SB.Free;
  end;
end;

function LynNormalSource(const S: AnsiString): AnsiString;
begin
  Result := StringReplace(StringReplace(S, #13#10, #10, [rfReplaceAll]), #13, #10, [rfReplaceAll]);
  if Copy(Result, 1, 3) = #$EF#$BB#$BF then Delete(Result, 1, 3);
end;

{ Pascal that reads parameter D from X (its props or arguments) as the type it is declared with }
function ReadParam(const D: TLynParamDecl; const X: AnsiString; const FileName: AnsiString; Line: Integer): AnsiString;
begin
  case LowerCase(D.TypeName) of
    'integer', 'longint': Result := 'LynToInteger(' + X + ', ' + LynPascalText(D.Name) + ')';
    'int64', 'sizeint': Result := X + '.AsInt(0)';
    'double', 'float', 'extended', 'single': Result := X + '.AsFloat(0)';
    'string', 'ansistring', 'utf8string': Result := X + '.AsStr('''')';
    'boolean': Result := X + '.AsBool(False)';
    'tlynval', '': Result := X;
  else
    raise ELynCompileError.Create('LYN22', FileName, Line, 1, 'Parameter ' + D.Name + ' can be a string, Integer, Int64, Double, Boolean or TLynVal, not ' + D.TypeName);
  end;
end;

{ The same for an argument from the browser, which is checked (LynArgInt64 ... in lyn_types) }
function ReadArg(const D: TLynParamDecl; const X: AnsiString; const FileName: AnsiString; Line: Integer): AnsiString;
var
  Fn: AnsiString;
begin
  Fn := ReadParam(D, X, FileName, Line); // (refuses a type that can't come from the browser)
  case LowerCase(D.TypeName) of
    'integer', 'longint': Fn := 'LynArgInteger';
    'int64', 'sizeint': Fn := 'LynArgInt64';
    'double', 'float', 'extended', 'single': Fn := 'LynArgFloat';
    'string', 'ansistring', 'utf8string': Fn := 'LynArgStr';
    'boolean': Fn := 'LynArgBool';
  else
    Exit(X);
  end;
  Result := Fn + '(' + X + ', ' + LynPascalText(D.Name) + ')';
end;

function LynCompileInProject(P: TLynProject; const Source, FileName: AnsiString; const Decls: TLynDeclArray; const UnitName: AnsiString; const ExtraUses: TStringArray): TLynCompiledFile;
var
  Perms: TStringArray;
  Code: AnsiString;
  Spans: TJsxSpanArray;
  I, J, K, Cursor, Count: SizeInt;
  Emit: TClientEmitResult;
  Helpers: TStringArray;      // Pascal to stand before the begin of each declaration
  Edits: array of TSourceEdit;
  Tmp: TSourceEdit;
  Comp: TLynCompiledComponent;
  D: TProjDecl;
  Args, UsesLine, Name, Own: AnsiString;
  Headers: TStringArray;
  PasSB, IntfSB, WrapSB: TStringBuilder;
  IsProps, Primary: Boolean;
  Counted: SizeInt = 1;
  CountedLine: Integer = 1;
  Lines: array of Integer;    // what LineMap will be, for the part that comes from the file

  { Adds to PasSB; Line: in the file. A piece of ours counts as the line it stands in }
  procedure Put(const Text: AnsiString; Line: Integer; Ours: Boolean);
  var
    N: SizeInt;
  begin
    PasSB.Append(Text);
    if Length(Lines) = 0 then
    begin
      SetLength(Lines, 1);
      Lines[0] := Line;
    end;
    for N := 1 to Length(Text) do
      if Text[N] = #10 then
      begin
        if not Ours then Inc(Line);
        SetLength(Lines, Length(Lines) + 1);
        Lines[High(Lines)] := Line;
      end;
  end;

  { From where it counted last: the next place is nearby }
  function LineAt(Position: SizeInt): Integer;
  begin
    if Position > Length(Source) + 1 then Position := Length(Source) + 1;
    while Counted < Position do
    begin
      if Source[Counted] = #10 then Inc(CountedLine);
      Inc(Counted);
    end;
    while Counted > Position do
    begin
      Dec(Counted);
      if Source[Counted] = #10 then Dec(CountedLine);
    end;
    Result := CountedLine;
  end;

  procedure AddEdit(From, Upto: SizeInt; const Text: AnsiString; About: SizeInt = 0);
  begin
    SetLength(Edits, Length(Edits) + 1);
    Edits[High(Edits)].StartPos := From;
    Edits[High(Edits)].EndPos := Upto;
    Edits[High(Edits)].Text := Text;
    if About > 0 then Edits[High(Edits)].About := About else Edits[High(Edits)].About := From;
  end;

  { The file with its folder: two may have one name }
  function Short(const Path: AnsiString): AnsiString;
  begin
    Result := ExtractFileName(ExtractFileDir(Path)) + '/' + ExtractFileName(Path);
  end;

  { The declaration of the project that Decls[Idx] is: another file may have one with the same name }
  function OwnDecl(Idx: SizeInt): TProjDecl;
  begin
    Result := P.Find(Decls[Idx].Name);
    if (Result = nil) or (Result.FileName <> FileName) or (Result.Decl.StartPos <> Decls[Idx].StartPos) then
      raise ELynCompileError.Create('LYN22', FileName, Decls[Idx].Line, 1, Decls[Idx].Name + ' is declared twice in this project: in ' + Short(FileName) +
        IfThen((Result <> nil) and (Result.FileName <> ''), ' and in ' + Short(Result.FileName) + ', line ' + IntToStr(Result.Decl.Line), ''));
  end;

begin
  Result := Default(TLynCompiledFile);
  Result.SourceFile := FileName;
  Result.UnitName := UnitName;
  Edits := nil;
  Lines := nil;
  Helpers := nil;
  SetLength(Helpers, Length(Decls));

  Spans := JsxExtractSpans(Source, FileName, Perms);
  Result.Permissions := Perms;
  PasSB := TStringBuilder.Create(Length(Source) * 2);
  IntfSB := TStringBuilder.Create(512);
  WrapSB := TStringBuilder.Create(512);
  try
    for I := 0 to High(Decls) do
    begin
      D := OwnDecl(I);
      Comp := Default(TLynCompiledComponent);
      Comp.Name := Decls[I].Name;
      Comp.Kind := Decls[I].Kind;
      Comp.RoutePath := Decls[I].RoutePath;
      Comp.RouteMethod := Decls[I].RouteMethod;
      Comp.HasAuth := Decls[I].HasAuth;
      Comp.AuthRole := Decls[I].AuthRole;
      Comp.IsPublic := Decls[I].IsPublic;
      Comp.HasAdmin := Decls[I].HasAdmin;
      Comp.AdminArgs := Decls[I].AdminArgs;
      Comp.PermKey := Decls[I].PermKey;
      Comp.PermLabel := Decls[I].PermLabel;
      Comp.PermGroup := Decls[I].PermGroup;
      Comp.RateLimitMax := Decls[I].RateLimitMax;
      Comp.RateLimitPer := Decls[I].RateLimitPer;
      Comp.MiddlewareName := Decls[I].MiddlewareName;
      Comp.ServiceName := Decls[I].ServiceName;
      Comp.ScheduleExpr := Decls[I].ScheduleExpr;
      Comp.Line := Decls[I].Line;
      Comp.ParamCount := Length(Decls[I].Params);
      SetLength(Comp.ParamNames, Comp.ParamCount);
      SetLength(Comp.ParamTypes, Comp.ParamCount);
      SetLength(Comp.ParamDefaults, Comp.ParamCount);
      Comp.Directives := Decls[I].Directives;
      Comp.HeaderText := Decls[I].HeaderText;
      Comp.ReturnType := Decls[I].ReturnType;
      for K := 0 to High(Decls[I].Params) do
      begin
        Comp.ParamNames[K] := Decls[I].Params[K].Name;
        Comp.ParamTypes[K] := Decls[I].Params[K].TypeName;
        Comp.ParamDefaults[K] := Decls[I].Params[K].DefaultVal;
      end;
      if Decls[I].PermKey <> '' then AddUniqueStr(Result.Permissions, Decls[I].PermKey);
      Comp.HasGuard := Comp.IsPublic or Comp.HasAuth or Comp.HasAdmin or (Comp.PermKey <> '');
      if (Comp.Kind = dkRpc) and not Comp.HasGuard then
        raise ELynCompileError.Create('LYN22', FileName, Decls[I].Line, 1, Comp.Name + ' can be called from the browser, so it has to say by whom: ' +
          'put // @Public (anyone), // @Auth (signed in), // @Auth(''role'') or // @Permission(''key'') above it');

      if Comp.Kind in [dkComponent, dkPage, dkLayout, dkNotFound] then
      begin
        Emit := LynEmitClientComponent(P, D);
        Helpers[I] := Emit.Markup;
        Comp.IsInteractive := Emit.IsInteractive;
        Comp.JsCode := Emit.JsCode;
        Comp.SourceMapJson := Emit.SourceMapJson;
        Comp.Needs := Emit.Needs;
        Result.JsCode := Result.JsCode + Emit.JsCode;
        if Result.SourceMapJson = '' then Result.SourceMapJson := Emit.SourceMapJson;
        LynMergeNeeds(Result.Needs, Emit.Needs);
        if D.Root <> nil then AddEdit(D.RootFrom, D.RootTo, '__lyn_markup()');
      end;
      SetLength(Result.Components, Length(Result.Components) + 1);
      Result.Components[High(Result.Components)] := Comp;
    end;

    // Markup elsewhere in the bodies: the server draws it, the browser never sees it again
    Count := 0;
    for I := 0 to High(Spans) do
    begin
      J := 0;
      while (J < Length(Decls)) and not ((Spans[I].StartPos >= Decls[J].StartPos) and (Spans[I].StartPos <= Decls[J].EndPos)) do Inc(J);
      if J = Length(Decls) then
        raise ELynCompileError.Create('LYN22', FileName, Spans[I].Line, 1, 'Markup stands inside a function');
      D := OwnDecl(J);
      Primary := False;
      for K := 0 to High(Edits) do Primary := Primary or ((Spans[I].StartPos >= Edits[K].StartPos) and (Spans[I].StartPos < Edits[K].EndPos));
      if Primary then Continue;
      P.Analyse(D);
      Inc(Count);
      Name := '__lyn_markup_' + IntToStr(Count);
      Helpers[J] := Helpers[J] + LynEmitServerMarkup(P, D, Spans[I].Root, FileName, Name);
      AddEdit(Spans[I].StartPos, Spans[I].EndPos, Name + '()');
    end;
    for J := 0 to High(Decls) do
      if Helpers[J] <> '' then
      begin
        D := OwnDecl(J);
        K := D.Decl.StartPos + D.Body.BeginPos - 1;
        if D.Root <> nil then AddEdit(K, K, Helpers[J], D.RootFrom) else AddEdit(K, K, Helpers[J]);
      end;

    for I := 1 to High(Edits) do
    begin
      Tmp := Edits[I];
      J := I - 1;
      while (J >= 0) and (Edits[J].StartPos > Tmp.StartPos) do begin Edits[J + 1] := Edits[J]; Dec(J); end;
      Edits[J + 1] := Tmp;
    end;
    Cursor := 1;
    for I := 0 to High(Edits) do
    begin
      if Edits[I].StartPos < Cursor then Continue;
      Put(Copy(Source, Cursor, Edits[I].StartPos - Cursor), LineAt(Cursor), False);
      Put(Edits[I].Text, LineAt(Edits[I].About), True);
      Cursor := Edits[I].EndPos;
    end;
    Put(Copy(Source, Cursor, Length(Source) - Cursor + 1), LineAt(Cursor), False);

    Headers := nil;
    SetLength(Headers, Length(Decls));
    for I := 0 to High(Decls) do Headers[I] := Decls[I].HeaderText;
    LynCopyValueHeaders(Headers, PasSB.ToString, P.Params);
    for I := 0 to High(Decls) do
    begin
      IntfSB.Append(Headers[I] + #10);
      IsProps := (Length(Decls[I].Params) = 1) and SameText(Decls[I].Params[0].TypeName, 'TLynVal') and SameText(Decls[I].Params[0].Name, 'props');
      if Decls[I].Kind in [dkPage, dkLayout, dkNotFound, dkComponent] then Own := '__lyn_render_'
      else if Decls[I].Kind = dkRpc then Own := '__lyn_rpc_'
      else Continue;
      Args := '';
      for J := 0 to High(Decls[I].Params) do
      begin
        if J > 0 then Args := Args + ', ';
        if Own = '__lyn_rpc_' then
        begin
          Name := 'Args.At[' + IntToStr(J) + ']';
          if Decls[I].Params[J].DefaultVal <> '' then Name := 'LynArgOr(Args, ' + IntToStr(J) + ', LynVal(' + Decls[I].Params[J].DefaultVal + '))';
          Args := Args + ReadArg(Decls[I].Params[J], Name, FileName, Decls[I].Line);
        end
        else if IsProps then Args := 'Props'
        else
        begin
          Name := 'Props[' + LynPascalText(Decls[I].Params[J].Name) + ']';
          if Decls[I].Params[J].DefaultVal <> '' then
            Name := 'LynPropOr(Props, ' + LynPascalText(Decls[I].Params[J].Name) + ', LynVal(' + Decls[I].Params[J].DefaultVal + '))';
          Args := Args + ReadParam(Decls[I].Params[J], Name, FileName, Decls[I].Line);
        end;
      end;
      if Own = '__lyn_rpc_' then Name := 'function ' + Own + Decls[I].Name + '(const Args: TLynVal): TLynVal;'
      else Name := 'function ' + Own + Decls[I].Name + '(const Props: TLynVal): TLynNode;';
      IntfSB.Append(Name + #10);
      WrapSB.Append(Name + #10 + 'begin' + #10);
      if Own = '__lyn_rpc_' then
      begin
        if Decls[I].ReturnType = '' then WrapSB.Append('  ' + Decls[I].Name + '(' + Args + ');' + #10 + '  Result := LynBool(True);' + #10)
        else WrapSB.Append('  Result := LynVal(' + Decls[I].Name + '(' + Args + '));' + #10);
      end
      else
        WrapSB.Append('  Result := ' + Decls[I].Name + '(' + Args + ');' + #10);
      WrapSB.Append('end;' + #10#10);
    end;

    UsesLine := 'SysUtils, Classes, Math, StrUtils, DateUtils, lyn_types, lyn_html, lyn_state, lyn_db, lyn_auth, lyn_http, lyn_batteries, lyn_crypto, lyn_config, lyn_builtins, lyn_runtime';
    // (every file has these; naming one again is no mistake)
    for I := 0 to High(ExtraUses) do
      if not AnsiContainsText(', ' + UsesLine + ',', ', ' + Trim(ExtraUses[I]) + ',') then UsesLine := UsesLine + ', ' + ExtraUses[I];

    Name :=
      'unit ' + UnitName + ';' + #10#10 +
      '{$mode objfpc}{$H+}' + #10#10 +
      'interface' + #10#10 +
      'uses' + #10 +
      '  ' + UsesLine + ';' + #10#10 +
      IntfSB.ToString + #10 +
      'implementation' + #10#10;
    K := 0;
    for I := 1 to Length(Name) do if Name[I] = #10 then Inc(K);
    SetLength(Result.LineMap, K + 1 + Length(Lines));
    for I := 0 to High(Lines) do Result.LineMap[K + 1 + I] := Lines[I];
    Code := PasSB.ToString;
    LynTakeUses(Code, FileName);
    Result.ByValue := LynLeftValueParams(Code, P.Params);
    for I := 0 to High(Result.ByValue) do
    begin
      K := 0;
      for J := 1 to Result.ByValue[I].At - 1 do if Code[J] = #10 then Inc(K);
      if K <= High(Lines) then Result.ByValue[I].At := Lines[K] else Result.ByValue[I].At := 1;
    end;
    Code := LynCopyValueParams(Code, P.Params);
    Result.PascalCode := Name + Code + #10 +
      WrapSB.ToString +
      'end.' + #10;
  finally
    PasSB.Free;
    IntfSB.Free;
    WrapSB.Free;
    JsxFreeSpans(Spans);
  end;
end;

procedure LynAddForms(P: TLynProject; var F: TLynCompiledFile);
var
  I: SizeInt;
  D: TProjDecl;
begin
  for I := 0 to High(F.Components) do
  begin
    D := P.Find(F.Components[I].Name);
    if (D = nil) or (D.FormState <> 'ok') then Continue;
    F.Components[I].FormJs := D.FormJs;
    F.Components[I].FormNeeds := D.FormNeeds;
  end;
end;

function LynCompileSource(const Source, FileName: AnsiString; const KnownRpcs: TStringArray): TLynCompiledFile;
var
  P: TLynProject;
  Decls: TLynDeclArray;
  UnitName, Text: AnsiString;
  ExtraUses: TStringArray;
  I: SizeInt;
begin
  Text := LynNormalSource(Source);
  Decls := LynParseDeclarations(Text, FileName, UnitName, ExtraUses);
  if UnitName = '' then UnitName := LynSanitizeUnitName(FileName);
  P := TLynProject.Create;
  try
    P.AddSource(Text, FileName, Decls);
    for I := 0 to High(KnownRpcs) do P.AddRpcName(KnownRpcs[I]);
    Result := LynCompileInProject(P, Text, FileName, Decls, UnitName, ExtraUses);
    LynAddForms(P, Result);
  finally
    P.Free;
  end;
end;

end.
