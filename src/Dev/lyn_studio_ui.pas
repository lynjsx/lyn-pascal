unit lyn_studio_ui;

{$mode objfpc}{$H+}

{ Lyn Studio's UI Kit: components to add, a page for a table, bundles, and components from a repository on GitHub.
  Each function gives the answer or raises an ELynRpcError with its status. }

interface

uses
  SysUtils, Classes, StrUtils, DateUtils, Math,
  lyn_types, lyn_config, lyn_crypto, lyn_db, lyn_fetch, lyn_runtime, lyn_jsx_parser, lyn_file_compiler, lyn_project, lyn_port;

function LynUiCatalog(const Cfg: TLynConfig): TLynVal;
function LynUiAdd(const Cfg: TLynConfig; const Name: AnsiString; Force: Boolean): TLynVal;
{ A page that shows a table, adds rows to it and deletes them. Fields: 'name:string, price:float', '' for the table's own }
type
  { Who may open the page of a table and call its functions }
  TLynCrudAccess = (caEverybody, caSignedIn, caAdmin);
{ The accounts are for administrators, unless somebody says that everybody may see them }
function LynCrudAccess(const Table: AnsiString; Auth, Public_: Boolean): TLynCrudAccess;
{ Migration: the file that makes the table, when it is a new one }
function LynUiCrud(const Cfg: TLynConfig; const Model, Fields: AnsiString; Virtual_, Auth, Public_, Force: Boolean; out Migration: AnsiString; const Overwrite: AnsiString = 'tick Overwrite'): TLynVal;
function LynUiExport(const Cfg: TLynConfig; const FileName, Name, Version, Author, Description: AnsiString): TLynVal;
function LynUiInstall(const Cfg: TLynConfig; const Bundle: AnsiString; Force: Boolean): TLynVal;
function LynUiRemote(const Cfg: TLynConfig; const Repo, Branch: AnsiString; Refresh: Boolean): TLynVal;
function LynUiRemotePreview(const FileName, Repo, Branch: AnsiString): TLynVal;
function LynUiRemoteInstall(const Cfg: TLynConfig; const FileName, Repo, Branch, Commit: AnsiString; Force: Boolean): TLynVal;

type
  TLynUiFetch = function(const Url: AnsiString; out Body: AnsiString): Integer;

var
  { The status and the text of an address of GitHub; a test of this unit gives its own }
  LynUiFetch: TLynUiFetch = nil;

implementation

const
  LOCK_FILE = 'lyn-components.lock.json';
  LIST_TTL = 600;
  MAX_FILE = 1048576;
  BUNDLE_END = '.lyn-ui.json';

procedure Refuse(Status: Integer; const Msg: AnsiString);
begin
  raise ELynRpcError.Create(Status, Msg);
end;

function Below(const Cfg: TLynConfig; const Path: AnsiString): AnsiString;
begin
  Result := Path;
  if Copy(Path, 1, Length(Cfg.RootDir) + 1) = Cfg.RootDir + '/' then Result := Copy(Path, Length(Cfg.RootDir) + 2, Length(Path));
end;

function InFolder(const Cfg: TLynConfig; const Dir: AnsiString): AnsiString;
begin
  if Copy(Dir, 1, 1) = '/' then Result := Dir else Result := LynJoinPath(Cfg.RootDir, Dir);
end;

function SafeName(const S: AnsiString): Boolean;
var
  C: Char;
begin
  Result := (S <> '') and (Length(S) <= 64) and (S[1] in ['a'..'z', 'A'..'Z', '_']);
  for C in S do
    if not (C in ['a'..'z', 'A'..'Z', '0'..'9', '_', '-']) then Exit(False);
end;

{ The file of this name in Dir, whichever extension it has; a new one gets the extension of lyn.json }
function SourceTarget(const Cfg: TLynConfig; const Dir, Name: AnsiString): AnsiString;
var
  Ext: AnsiString;
begin
  for Ext in TStringArray.Create('.lynpa', '.lpas') do
  begin
    Result := LynJoinPath(Dir, Name + Ext);
    if FileExists(Result) then Exit;
  end;
  Result := LynJoinPath(Dir, Name + '.' + Cfg.Extension);
end;

{ Writes a source file that fits into the project; its path }
function WriteSource(const Cfg: TLynConfig; const Dir, Name, Source: AnsiString; const Requires: TLynVal; Force: Boolean; const Overwrite: AnsiString = 'tick Overwrite'): AnsiString;
var
  Missing, Msg: AnsiString;
  I: SizeInt;
  SL: TStringList;
begin
  if not SafeName(Name) then Refuse(422, '"' + Copy(Name, 1, 100) + '" isn''t a component name: letters, digits, _ and -');
  Result := SourceTarget(Cfg, Dir, Name);
  if not Force and FileExists(Result) then Refuse(409, Name + ' is already there: ' + Overwrite + ' to replace it');
  try
    LynCheckOneFile(Result, Source);
  except
    on E: ELynCompileError do
    begin
      Missing := '';
      if Requires.Kind = lvArr then
      begin
        SL := TStringList.Create;
        try
          for Msg in LynSourceFiles(Cfg) do SL.Add(LowerCase(LynSourceStem(Msg)));
          for I := 0 to Requires.Len - 1 do
            if SL.IndexOf(LowerCase(Requires.At[I].AsStr)) < 0 then Missing := Missing + StrUtils.IfThen(Missing <> '', ', ') + Copy(Requires.At[I].AsStr, 1, 60);
        finally
          SL.Free;
        end;
      end;
      Msg := Name + ', line ' + IntToStr(E.Line) + ': ' + E.Message;
      if Missing <> '' then Msg := Name + ' needs ' + Missing + ', which this project doesn''t have: install that first (' + Msg + ')';
      Refuse(422, Msg);
    end;
  end;
  if not LynEnsureDir(Dir) then Refuse(500, Below(Cfg, Dir) + ' can''t be made');
  try
    LynWriteFileText(Result, Source);
  except
    on E: Exception do Refuse(500, Below(Cfg, Result) + ' can''t be written: ' + E.Message);
  end;
end;

function ComponentsDir(const Cfg: TLynConfig): AnsiString;
begin
  if Cfg.ComponentsDir = '' then Refuse(422, 'This project has no folder for components (lyn.json: "components")');
  Result := InFolder(Cfg, Cfg.ComponentsDir);
end;

function Written(const Cfg: TLynConfig; const Path: AnsiString): TLynVal;
var
  UnitName: AnsiString;
  Uses_: TStringArray;
begin
  // (the name for uses in other files)
  LynParseDeclarations(LynNormalSource(LynReadFileText(Path)), Path, UnitName, Uses_);
  Result := LynObj([LynStr('ok'), LynBool(True), LynStr('path'), LynStr(Below(Cfg, Path)), LynStr('namespace'), LynStr(StrUtils.IfThen(UnitName <> '', 'uses ' + UnitName + ';'))]);
end;

{ ---- the kit ---- }

function Kit: TLynVal;
begin
  Result := LynJsonDecode(LynLoadRuntimeAsset('kit.json'));
  if Result.Kind <> lvArr then Result := LynArr;
end;

function LynUiCatalog(const Cfg: TLynConfig): TLynVal;
var
  Cat, Tables, Files, All, One: TLynVal;
  I: SizeInt;
  Name, Why: AnsiString;
begin
  Cat := LynArr;
  All := Kit;
  for I := 0 to All.Len - 1 do
  begin
    One := All.At[I].Clone;
    One.Del('source');
    One['installed'] := LynBool((Cfg.ComponentsDir <> '') and FileExists(SourceTarget(Cfg, InFolder(Cfg, Cfg.ComponentsDir), One.GetStr('name'))));
    Cat.Push(One);
  end;
  Tables := LynArr;
  if LynDbInstance.IsOpen and LynDbInstance.Reachable(Why) then
    for Name in LynDbInstance.TableNames do
      if Copy(LowerCase(Name), 1, 5) <> '_lyn_' then Tables.Push(LynStr(Name));
  Files := LynArr;
  for Name in LynSourceFiles(Cfg) do Files.Push(LynStr(Below(Cfg, Name)));
  Result := LynObj([LynStr('catalog'), Cat, LynStr('componentsDir'), LynStr(Cfg.ComponentsDir), LynStr('componentsNamespace'), LynStr(''),
    LynStr('tables'), Tables, LynStr('files'), Files]);
end;

function LynUiAdd(const Cfg: TLynConfig; const Name: AnsiString; Force: Boolean): TLynVal;
var
  All: TLynVal;
  I: SizeInt;
  Names: AnsiString;
begin
  if Name = '' then Refuse(400, 'Component name is required');
  All := Kit;
  Names := '';
  for I := 0 to All.Len - 1 do
  begin
    if SameText(All.At[I].GetStr('name'), Name) then
      Exit(Written(Cfg, WriteSource(Cfg, ComponentsDir(Cfg), All.At[I].GetStr('name'), All.At[I].GetStr('source'), LynNull, Force)));
    Names := Names + StrUtils.IfThen(Names <> '', ', ') + All.At[I].GetStr('name');
  end;
  Refuse(404, 'Unknown UI component ''' + Copy(Name, 1, 100) + '''. Available: ' + Names);
end;

{ ---- a page for a table ---- }

type
  TCrudField = record
    Name, Kind: AnsiString;   // Kind: string, int, float or bool
    Optional_: Boolean;       // may be left empty: it can be NULL, or the table has a value for it
  end;
  TCrudFields = array of TCrudField;

function PasText(const S: AnsiString): AnsiString;
begin
  Result := '''' + StringReplace(S, '''', '''''', [rfReplaceAll]) + '''';
end;

function IsIdent(const S: AnsiString): Boolean;
begin
  Result := SafeName(S) and (Pos('-', S) = 0);
end;

{ "OrderItems", "order_items" -> "order_items" }
function Snake(const S: AnsiString): AnsiString;
var
  I: SizeInt;
begin
  Result := '';
  for I := 1 to Length(S) do
  begin
    if (S[I] in ['A'..'Z']) and (I > 1) and ((S[I - 1] in ['a'..'z', '0'..'9']) or (I < Length(S)) and (S[I + 1] in ['a'..'z'])) and (Copy(Result, Length(Result), 1) <> '_') then Result := Result + '_';
    if S[I] in ['a'..'z', 'A'..'Z', '0'..'9'] then Result := Result + LowerCase(S[I])
    else if (Result <> '') and (Result[Length(Result)] <> '_') then Result := Result + '_';
  end;
  Result := TrimSet(Result, ['_']);
  if (Result = '') or not (Result[1] in ['a'..'z']) then Result := 'table_' + Result;
end;

function Studly(const S: AnsiString): AnsiString;
var
  Part: AnsiString;
begin
  Result := '';
  for Part in SplitString(S, '_') do
    if Part <> '' then Result := Result + UpCase(Part[1]) + Copy(Part, 2, Length(Part));
end;

function LabelOf(const S: AnsiString): AnsiString;
begin
  Result := StringReplace(S, '_', ' ', [rfReplaceAll]);
  Result[1] := UpCase(Result[1]);
end;

{ "Product" -> "products", "Category" -> "categories", "Box" -> "boxes" }
function TableOf(const Model: AnsiString): AnsiString;
begin
  Result := Snake(Model);
  if Result[Length(Result)] = 's' then Exit;
  if (Result[Length(Result)] = 'y') and (Length(Result) > 1) and not (Result[Length(Result) - 1] in ['a', 'e', 'i', 'o', 'u']) then
    Exit(Copy(Result, 1, Length(Result) - 1) + 'ies');
  if (Result[Length(Result)] in ['x', 'z']) or EndsStr('ch', Result) or EndsStr('sh', Result) then Result := Result + 'es' else Result := Result + 's';
end;

{ A column that says who may do what: whoever adds a row could make an administrator of it }
function GivesRights(const Name: AnsiString): Boolean;
begin
  Result := IndexText(Name, ['role', 'roles', 'is_admin', 'is_staff', 'is_superuser', 'admin', 'permissions']) >= 0;
end;

function ParseFields(const Spec: AnsiString): TCrudFields;
var
  Part, Name, Kind: AnsiString;
  I, N: SizeInt;
begin
  Result := nil;
  for Part in SplitString(Spec, ',') do
  begin
    N := Pos(':', Part + ':');
    Name := Trim(Copy(Part, 1, N - 1));
    Kind := LowerCase(Trim(Copy(Part, N + 1, Length(Part))));
    if (Name = '') or SameText(Name, 'id') then Continue;
    if not IsIdent(Name) then Refuse(422, '"' + Copy(Name, 1, 80) + '" isn''t a column name: letters, digits and _');
    for I := 0 to High(Result) do
      if SameText(Result[I].Name, Name) then Refuse(422, 'The field "' + Name + '" is here twice');
    if Length(Result) >= 32 then Refuse(422, 'At most 32 fields');
    case Kind of
      'int', 'integer', 'bigint': Kind := 'int';
      'float', 'real', 'double', 'decimal', 'number', 'numeric': Kind := 'float';
      'bool', 'boolean': Kind := 'bool';
      '', 'string', 'text', 'date', 'datetime', 'email': Kind := 'string';
    else
      Refuse(422, '"' + Copy(Kind, 1, 40) + '" isn''t a type: string, int, float or bool');
    end;
    N := Length(Result);
    SetLength(Result, N + 1);
    Result[N].Name := Name;
    Result[N].Kind := Kind;
    Result[N].Optional_ := False;
  end;
end;

{ The columns of a table that is there, as fields of a form. Key: how a row is found again, in SQL; KeyAs: what the page
  calls it. LeftOut: a comment for each column that every row must have and the page doesn't.
  All: also secrets and what gives rights, for a developer who names the fields }
function TableFields(const Table: AnsiString; All: Boolean; out Key, KeyAs, LeftOut: AnsiString): TCrudFields;
var
  Cols, C: TLynVal;
  I, N, Pks: SizeInt;
  Name, Low, Pk, PkType, T, Why: AnsiString;
  Whole, Secret, HasDefault, NotNull: Boolean;

  function Free_(const Names: array of AnsiString): AnsiString;
  var
    J: SizeInt;
    Taken: Boolean;
    One: AnsiString;
  begin
    Result := '';
    for One in Names do
    begin
      Taken := False;
      for J := 0 to Cols.Len - 1 do Taken := Taken or SameText(Cols.At[J].GetStr('name'), One);
      if not Taken then Exit(One);
    end;
  end;

begin
  Result := nil;
  LeftOut := '';
  Cols := LynDbInstance.StudioReadOnlyQuery('SELECT name, type, "notnull" AS nn, dflt_value AS preset, pk FROM pragma_table_info(?)', [LynStr(Table)], 2000)['rows'];
  Pks := 0;
  Pk := '';
  PkType := '';
  for I := 0 to Cols.Len - 1 do
    if Cols.At[I].GetInt('pk') > 0 then
    begin
      Inc(Pks);
      Pk := Cols.At[I].GetStr('name');
      PkType := UpperCase(Cols.At[I].GetStr('type'));
    end;
  if Pks <> 1 then Pk := '';
  KeyAs := 'id';
  if (Pk <> '') and SameText(Pk, 'id') and (Pos('INT', PkType) > 0) then Key := Pk
  else
  begin
    KeyAs := Free_(['id', 'row_id', 'lyn_row_id']);
    // The number SQLite gives each row; a table WITHOUT ROWID, and a view, have none
    Key := Free_(['rowid', '_rowid_', 'oid']);
    if Key <> '' then
    try
      LynDbInstance.StudioReadOnlyQuery('SELECT ' + Key + ' FROM ' + LynQuoteName(Table) + ' LIMIT 1', 1);
    except
      Key := '';
    end;
    if (Key = '') and (Pk <> '') and not LynIsSecretColumn(Pk) then Key := Pk;
    if (Key = '') or (KeyAs = '') then
      Refuse(422, 'The rows of ' + Copy(Table, 1, 200) + ' have no key of one column that a page may show, so it can''t say which one to delete');
  end;
  for I := 0 to Cols.Len - 1 do
  begin
    C := Cols.At[I];
    Name := C.GetStr('name');
    Low := LowerCase(Name);
    T := UpperCase(C.GetStr('type'));
    Whole := Pos('INT', T) > 0;
    Secret := LynIsSecretColumn(Name);
    HasDefault := not C['preset'].IsNull;
    NotNull := (C.GetInt('nn') <> 0) or (C.GetInt('pk') > 0);
    if (KeyAs = 'id') and SameText(Name, Key) and Whole then Continue;
    if IsIdent(Name) and (Length(Result) < 32) and (All or not Secret and not GivesRights(Name) and (Low <> 'created_at') and (Low <> 'updated_at')) then
    begin
      N := Length(Result);
      SetLength(Result, N + 1);
      Result[N].Name := Name;
      Result[N].Optional_ := not NotNull or HasDefault or (C.GetInt('pk') > 0) and Whole;
      if Pos('BOOL', T) = 1 then Result[N].Kind := 'bool'
      else if Whole then Result[N].Kind := 'int'
      else if (Pos('REAL', T) = 1) or (Pos('FLO', T) = 1) or (Pos('DOU', T) = 1) or (Pos('NUM', T) = 1) or (Pos('DEC', T) = 1) then Result[N].Kind := 'float'
      else Result[N].Kind := 'string';
      Continue;
    end;
    if not NotNull then Continue;
    Why := '';
    if Secret then Why := ', a secret' else if GivesRights(Name) then Why := ', which says who may do what';
    for N := 1 to Length(Name) do
      if (Name[N] < ' ') or (Name[N] = #127) then Name[N] := '?';
    if HasDefault then LeftOut := LeftOut + '// Not on this page: ' + Name + Why + '. It is NOT NULL: a new row gets the default of the column.'#10
    else LeftOut := LeftOut + '// Not on this page: ' + Name + Why + '. It is NOT NULL: adding a row fails until the function below that adds one gives it a value.'#10;
  end;
end;

{ The source of the page. Slug: what its address, file and functions are called; only this and PasText get into it }
function CrudSource(const Comp, Slug, Table, Key, KeyAs, LeftOut, Route: AnsiString; const Fields: TCrudFields; Virtual_: Boolean; Access: TLynCrudAccess): AnsiString;
var
  B: TStringBuilder;
  I: SizeInt;
  Guard, Cols, Title, Head, Cells, Args, F, From: AnsiString;

  procedure P(const Line: AnsiString);
  begin
    B.Append(Line + #10);
  end;

begin
  Title := LabelOf(Slug);
  case Access of
    caAdmin: Guard := '// @Auth(''admin'')';
    caSignedIn: Guard := '// @Auth';
  else
    Guard := '// @Public';
  end;
  From := LynQuoteName(Table);
  Cols := LynQuoteName(Key);
  if (Key = 'rowid') or (Key = '_rowid_') or (Key = 'oid') then Cols := Key;
  F := Cols;
  if Key <> KeyAs then Cols := Cols + ' AS ' + KeyAs;
  Head := '<th>' + StrUtils.IfThen(KeyAs = 'id', 'Id', 'Row') + '</th>';
  Cells := '<td>{r[''' + KeyAs + ''']}</td>';
  Args := '';
  for I := 0 to High(Fields) do
  begin
    Cols := Cols + ', ' + LynQuoteName(Fields[I].Name);
    Head := Head + '<th>' + LabelOf(Fields[I].Name) + '</th>';
    if Fields[I].Kind = 'bool' then Cells := Cells + '<td>{if r[''' + Fields[I].Name + '''] then ''yes'' else ''no''}</td>'
    else Cells := Cells + '<td>{r[''' + Fields[I].Name + ''']}</td>';
    Args := Args + StrUtils.IfThen(I > 0, ', ') + 'f_' + Fields[I].Name;
  end;
  B := TStringBuilder.Create;
  try
    P('// The rows of the table ' + Slug + ', a form that adds one and Delete on each row.');
    P('// Made by the CRUD generator of Lyn: it is the app''s own file now, change it as you like.');
    B.Append(LeftOut);
    P('');
    P('// (LynBrowserRows: a whole number past 2^53 goes to the browser as text. As a number it would be rounded there)');
    if Virtual_ then
    begin
      P('function ' + Slug + '_data: TLynVal;');
      P('begin');
      P('  Result := LynObj([');
      P('    LynStr(''total''), DbScalar(' + PasText('SELECT COUNT(*) FROM ' + From) + '),');
      P('    LynStr(''rows''), LynBrowserRows(DbQuery(' + PasText('SELECT ' + Cols + ' FROM ' + From + ' ORDER BY ' + F + ' DESC LIMIT 5000') + '))');
      P('  ]);');
      P('end;');
    end
    else
    begin
      P('function ' + Slug + '_data(page: Int64): TLynVal;');
      P('var');
      P('  total, last: Int64;');
      P('begin');
      P('  total := DbScalar(' + PasText('SELECT COUNT(*) FROM ' + From) + ').AsInt;');
      P('  last := (total + 24) div 25;');
      P('  if page > last then page := last;');
      P('  if page < 1 then page := 1;');
      P('  if last < 1 then last := 1;');
      P('  Result := LynObj([');
      P('    LynStr(''total''), LynInt(total), LynStr(''page''), LynInt(page), LynStr(''last''), LynInt(last),');
      P('    LynStr(''rows''), LynBrowserRows(DbQuery(' + PasText('SELECT ' + Cols + ' FROM ' + From + ' ORDER BY ' + F + ' DESC LIMIT 25 OFFSET ?') + ', [LynInt((page - 1) * 25)]))');
      P('  ]);');
      P('end;');
    end;
    P('');
    P('// @Rpc');
    P(Guard);
    P('// @RateLimit(60, 60)');
    B.Append('function ' + Slug + '_create(');
    for I := 0 to High(Fields) do
      B.Append(StrUtils.IfThen(I > 0, '; ') + StrUtils.IfThen(Fields[I].Kind = 'bool', 'f_' + Fields[I].Name + ': Boolean', 'const f_' + Fields[I].Name + ': AnsiString'));
    P('): TLynVal;');
    P('var');
    P('  row: TLynVal;');
    P('begin');
    P('  row := LynObj;');
    P('  // What was typed for each column; a 422 says which one isn''t right');
    for I := 0 to High(Fields) do
      if Fields[I].Kind = 'bool' then P('  row[' + PasText(Fields[I].Name) + '] := LynBool(f_' + Fields[I].Name + ');')
      else P('  LynFormColumn(row, ' + PasText(Fields[I].Name) + ', f_' + Fields[I].Name + ', ' + PasText(Fields[I].Kind) + ', ' + PasText(LabelOf(Fields[I].Name)) + ', ' + StrUtils.IfThen(Fields[I].Optional_, 'False', 'True') + ');');
    P('  if LynInsertRow(' + PasText(Table) + ', row) <> 1 then LynThrow(422, ''The row wasn''''t added'');');
    P('  Result := ' + Slug + '_data' + StrUtils.IfThen(Virtual_, '', '(1)') + ';');
    P('end;');
    P('');
    P('// @Rpc');
    P(Guard);
    P('// @RateLimit(60, 60)');
    P('function ' + Slug + '_delete(const id: AnsiString' + StrUtils.IfThen(Virtual_, '', '; page: Int64') + '): TLynVal;');
    P('begin');
    P('  if DbExec(' + PasText('DELETE FROM ' + From + ' WHERE ' + F + ' = ?') + ', [LynStr(id)]) <> 1 then');
    P('    LynThrow(409, ''Nothing was deleted: the row isn''''t there any more, or the database keeps it'');');
    P('  Result := ' + Slug + '_data' + StrUtils.IfThen(Virtual_, '', '(page)') + ';');
    P('end;');
    P('');
    P('// @Page(' + PasText(Route) + ')');
    if Access <> caEverybody then P(Guard);
    P('function ' + Comp + '(props: TLynVal): TLynNode;');
    P('var');
    P('  list, problem' + StrUtils.IfThen(Virtual_, ', top') + ': TLynVal;');
    P('  ' + Args + ': TLynVal;');
    P('begin');
    P('  LynPageTitle(' + PasText(Title) + ');');
    P('  list := state(' + Slug + '_data' + StrUtils.IfThen(Virtual_, '', '(props.GetInt(''page'', 1))') + ');');
    if Virtual_ then P('  top := state(0);');
    P('  problem := state('''');');
    for I := 0 to High(Fields) do P('  f_' + Fields[I].Name + ' := state(' + StrUtils.IfThen(Fields[I].Kind = 'bool', 'False', '''''') + ');');
    P('  Result := (');
    P('    <section class="crud">');
    P('      <h1>' + Title + ' <small>({list[''total'']})</small></h1>');
    P('      <form class="crud-form" onSubmit={procedure(e) begin');
    P('        e.preventDefault();');
    P('        try');
    P('          list := ' + Slug + '_create(' + Args + ');');
    for I := 0 to High(Fields) do P('          f_' + Fields[I].Name + ' := ' + StrUtils.IfThen(Fields[I].Kind = 'bool', 'False', '''''') + ';');
    P('          problem := '''';');
    P('        except');
    P('          on E: Exception do problem := E.Message;');
    P('        end;');
    P('      end}>');
    for I := 0 to High(Fields) do
      if Fields[I].Kind = 'bool' then
        P('        <label><input type="checkbox" name="' + Fields[I].Name + '" checked={f_' + Fields[I].Name + '} onChange={procedure(e) begin f_' + Fields[I].Name + ' := e.target.checked; end} />{'' ''}' + LabelOf(Fields[I].Name) + '</label>')
      else
        P('        <label>' + LabelOf(Fields[I].Name) + '{'' ''}<input type="text"' + StrUtils.IfThen(Fields[I].Kind = 'int', ' inputmode="numeric"', StrUtils.IfThen(Fields[I].Kind = 'float', ' inputmode="decimal"')) +
          ' name="' + Fields[I].Name + '"' + StrUtils.IfThen(not Fields[I].Optional_ and ((I = 0) or (Fields[I].Kind <> 'string')), ' required={true}') + ' value={f_' + Fields[I].Name + '} onInput={procedure(e) begin f_' + Fields[I].Name + ' := e.target.value; end} /></label>');
    P('        <button type="submit">Add</button>');
    P('      </form>');
    P('      {if problem <> '''' then <p class="error" role="alert">{problem}</p> else null}');
    F := '<td><button type="button" onClick={procedure begin try list := ' + Slug + '_delete(str(r[''' + KeyAs + '''])' + StrUtils.IfThen(Virtual_, '', ', list[''page'']') + '); problem := ''''; except on E: Exception do problem := E.Message; end; end}>Delete</button></td>';
    if Virtual_ then
    begin
      P('      {/* Every row is 36px high, so the page knows which ones are in view and draws only those */}');
      P('      <div class="crud-rows" style="height:70vh;overflow:auto" onScroll={procedure(e) begin top := floor(e.target.scrollTop / 36); end}>');
      P('        <table>');
      P('          <thead><tr>' + Head + '<th></th></tr></thead>');
      P('          <tbody>');
      P('            <tr style={''height:'' + str(max(0, top - 10) * 36) + ''px''}></tr>');
      P('            {map(slice(list[''rows''], max(0, top - 10), top + 50), r =>');
      P('              <tr key={r[''' + KeyAs + ''']} style="height:36px">' + Cells + F + '</tr>');
      P('            )}');
      P('            <tr style={''height:'' + str(max(0, count(list[''rows'']) - top - 50) * 36) + ''px''}></tr>');
      P('          </tbody>');
      P('        </table>');
      P('      </div>');
    end
    else
    begin
      P('      <table>');
      P('        <thead><tr>' + Head + '<th></th></tr></thead>');
      P('        <tbody>');
      P('          {map(list[''rows''], r =>');
      P('            <tr key={r[''' + KeyAs + ''']}>' + Cells + F + '</tr>');
      P('          )}');
      P('        </tbody>');
      P('      </table>');
      P('      <nav class="pager">');
      P('        {if list[''page''] > 1 then <a href={''?page='' + str(list[''page''] - 1)}>Previous</a> else null}');
      P('        <span>{'' ''}Page {list[''page'']} of {list[''last'']}{'' ''}</span>');
      P('        {if list[''page''] < list[''last''] then <a href={''?page='' + str(list[''page''] + 1)}>Next</a> else null}');
      P('      </nav>');
    end;
    P('    </section>');
    P('  );');
    P('end;');
    Result := B.ToString;
  finally
    B.Free;
  end;
end;

{ A migration that makes the table; its path }
function CrudMigration(const Cfg: TLynConfig; const Table: AnsiString; const Fields: TCrudFields): AnsiString;
var
  Sql: AnsiString;
  I: SizeInt;
  Dated: Boolean;
begin
  Sql := '-- up'#10'CREATE TABLE ' + LynQuoteName(Table) + ' ('#10'  id INTEGER PRIMARY KEY AUTOINCREMENT';
  Dated := False;
  for I := 0 to High(Fields) do
  begin
    Sql := Sql + ','#10'  ' + LynQuoteName(Fields[I].Name) + ' ';
    case Fields[I].Kind of
      'int': Sql := Sql + 'INTEGER NOT NULL DEFAULT 0';
      'bool': Sql := Sql + 'BOOLEAN NOT NULL DEFAULT 0';
      'float': Sql := Sql + 'REAL NOT NULL DEFAULT 0';
    else
      Sql := Sql + 'TEXT NOT NULL DEFAULT ''''';
    end;
    Dated := Dated or SameText(Fields[I].Name, 'created_at');
  end;
  if not Dated then Sql := Sql + ','#10'  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP';
  Sql := Sql + #10');'#10#10'-- down'#10'DROP TABLE ' + LynQuoteName(Table) + ';'#10;
  LynEnsureDir(InFolder(Cfg, Cfg.MigrationsDir));
  Result := LynMigrationPath(InFolder(Cfg, Cfg.MigrationsDir), 'create_' + Snake(Table));
  LynWriteFileText(Result, Sql);
end;

function LynCrudAccess(const Table: AnsiString; Auth, Public_: Boolean): TLynCrudAccess;
begin
  if Public_ then Result := caEverybody
  else if SameText(Table, 'users') then Result := caAdmin
  else if Auth then Result := caSignedIn
  else Result := caEverybody;
end;

function LynUiCrud(const Cfg: TLynConfig; const Model, Fields: AnsiString; Virtual_, Auth, Public_, Force: Boolean; out Migration: AnsiString; const Overwrite: AnsiString): TLynVal;
var
  Table, Slug, Comp, Route, Key, KeyAs, LeftOut, One, Try_, Path, Source, Why: AnsiString;
  F, Given: TCrudFields;
  I, J: SizeInt;
  Status: TLynVal;
  Exists: Boolean;
begin
  Migration := '';
  if Trim(Model) = '' then Refuse(400, 'Model or table name is required');
  if Cfg.PagesDir = '' then Refuse(422, 'This project has no pages folder (lyn.json: "pages": false)');
  if not LynDbInstance.IsOpen then Refuse(422, 'This project has no database (lyn.json: "database")');
  if not LynDbInstance.Reachable(Why) then raise ELynDbError.Create(Why);
  Table := '';
  // The name itself, else what the model's table would be called, in the singular or the plural
  if IsIdent(Trim(Model)) then One := Snake(Trim(Model)) else One := Trim(Model);
  for Try_ in TStringArray.Create(Trim(Model), One, StrUtils.IfThen(IsIdent(One), TableOf(One), One), One + 's') do
    for Source in LynDbInstance.TableNames do
      if (Table = '') and SameText(Source, Try_) then Table := Source;
  Exists := Table <> '';
  if not Exists then
  begin
    if not IsIdent(Trim(Model)) then Refuse(422, 'There is no table of this name, and the name of a new model or table takes letters, digits and _');
    Table := TableOf(Trim(Model));
  end;
  if (Copy(LowerCase(Table), 1, 5) = '_lyn_') or (Copy(LowerCase(Table), 1, 4) = 'lyn_') then Refuse(422, 'The tables whose names start with lyn_ belong to Lyn');
  for I := 1 to Length(Table) do
    if Table[I] < ' ' then Refuse(422, 'The table has a line break or another control character in its name: rename it first');
  Key := 'id';
  KeyAs := 'id';
  LeftOut := '';
  F := nil;
  if Exists then F := TableFields(Table, Trim(Fields) <> '', Key, KeyAs, LeftOut);
  if Trim(Fields) <> '' then
  begin
    Given := ParseFields(Fields);
    if Exists then
      for I := 0 to High(Given) do
      begin
        Try_ := '';
        for J := 0 to High(F) do
          if SameText(F[J].Name, Given[I].Name) then
          begin
            Try_ := F[J].Name;
            Given[I].Optional_ := F[J].Optional_;
          end;
        if Try_ = '' then Refuse(422, 'The table ' + Copy(Table, 1, 200) + ' has no column ' + Given[I].Name + ' to edit');
        Given[I].Name := Try_;
      end;
    F := Given;
  end;
  if Length(F) = 0 then
    Refuse(422, StrUtils.IfThen(Exists, 'The table has no columns to edit', 'There is no such table: give its fields, e.g. name:string, price:float (or start the app once, if app/boot.pas makes it)'));
  if not Exists then
  begin
    Status := LynMigrateStatus;
    for I := 0 to Status.Len - 1 do
      if EndsStr('_create_' + Snake(Table), ChangeFileExt(Status.At[I].GetStr('version'), '')) and not Status.At[I]['applied'].AsBool then
        Refuse(409, 'The migration ' + Status.At[I].GetStr('version') + ' makes the table ' + Table + ' and hasn''t run yet: run it first (lynpa migrate, or Database & Migrations in Studio), or delete the file');
  end;

  Slug := Snake(Table);
  Comp := Studly(Slug) + 'Page';
  Route := '/' + Slug;
  Path := SourceTarget(Cfg, InFolder(Cfg, Cfg.PagesDir), Slug);
  Source := CrudSource(Comp, Slug, Table, Key, KeyAs, LeftOut, Route, F, Virtual_, LynCrudAccess(Table, Auth, Public_));
  for I := 0 to High(GLynApp.Pages) do
  begin
    One := LynMetaOf('page', GLynApp.Pages[I].CompName).GetStr('file');
    if (GLynApp.Pages[I].Pattern = Route) and (One <> Below(Cfg, Path)) then
      Refuse(409, One + ' already answers at ' + Route + ', the address of this page');
  end;
  Path := WriteSource(Cfg, InFolder(Cfg, Cfg.PagesDir), Slug, Source, LynNull, Force, Overwrite);
  Result := LynObj([LynStr('ok'), LynBool(True), LynStr('path'), LynStr(Below(Cfg, Path)), LynStr('component'), LynStr(Comp), LynStr('table'), LynStr(Table),
    LynStr('route'), LynStr(Route), LynStr('mode'), LynStr(StrUtils.IfThen(Virtual_, 'Virtual list (up to 5000 rows, only those in view are drawn)', 'Paginated table (25 rows a page)'))]);
  if Exists then Exit;
  Migration := Below(Cfg, CrudMigration(Cfg, Table, F));
end;

{ ---- bundles ---- }

{ The components a source declares }
function ComponentsIn(const Source, Path: AnsiString): TLynVal;
var
  Decls: TLynDeclArray;
  UnitName: AnsiString;
  Uses_: TStringArray;
  I: SizeInt;
begin
  Result := LynArr;
  Decls := LynParseDeclarations(LynNormalSource(Source), Path, UnitName, Uses_);
  for I := 0 to High(Decls) do
    if Decls[I].Kind in [dkComponent, dkPage, dkLayout, dkNotFound] then Result.Push(LynStr(Decls[I].Name));
end;

{ The components of other files that a source uses }
function RequiredBy(const Source: AnsiString; const Own: TLynVal): TLynVal;
var
  I, J, K: SizeInt;
  Name: AnsiString;
  Known: Boolean;
begin
  Result := LynArr;
  for I := 1 to Length(Source) - 1 do
  begin
    if (Source[I] <> '<') or not (Source[I + 1] in ['A'..'Z']) then Continue;
    J := I + 1;
    while (J <= Length(Source)) and (Source[J] in ['a'..'z', 'A'..'Z', '0'..'9', '_']) do Inc(J);
    Name := Copy(Source, I + 1, J - I - 1);
    Known := False;
    for K := 0 to Own.Len - 1 do Known := Known or SameText(Own.At[K].AsStr, Name);
    for K := 0 to Result.Len - 1 do Known := Known or SameText(Result.At[K].AsStr, Name);
    if not Known then Result.Push(LynStr(Name));
  end;
end;

function LynUiExport(const Cfg: TLynConfig; const FileName, Name, Version, Author, Description: AnsiString): TLynVal;
var
  Rel, Full, One, Source, Title: AnsiString;
  Comps, Needs, Bundle: TLynVal;
begin
  Rel := FileName;
  while Copy(Rel, 1, 1) = '/' do Delete(Rel, 1, 1);
  if Rel = '' then Refuse(400, 'Component path is required');
  if Pos('..', Rel) > 0 then Refuse(400, 'A path inside the project is needed, without ..');
  Full := '';
  for One in LynSourceFiles(Cfg) do
    if Below(Cfg, One) = Rel then Full := One;
  if Full = '' then Refuse(404, 'Only .lynpa and .lpas files inside the project''s source folders can be exported');
  Source := LynReadFileText(Full);
  Comps := LynArr;
  try
    Comps := ComponentsIn(Source, Full);
  except
    on E: ELynCompileError do Refuse(422, Rel + ', line ' + IntToStr(E.Line) + ': ' + E.Message);
  end;
  Title := StrUtils.IfThen(Name <> '', Name, LynSourceStem(Full));
  Bundle := LynObj([LynStr('schema'), LynStr('lyn-ui/v1'), LynStr('name'), LynStr(Title), LynStr('version'), LynStr(StrUtils.IfThen(Version <> '', Version, '1.0.0')),
    LynStr('description'), LynStr(StrUtils.IfThen(Description <> '', Description, 'Shareable Lyn UI component (' + Title + ')')), LynStr('author'), LynStr(Author),
    LynStr('license'), LynStr('MIT'), LynStr('tags'), LynArr([LynStr('lyn-ui')]), LynStr('components'), Comps, LynStr('source'), LynStr(Source)]);
  Needs := RequiredBy(Source, Comps);
  if Needs.Len > 0 then Bundle['requires'] := Needs;
  Result := LynObj([LynStr('ok'), LynBool(True), LynStr('bundle'), Bundle]);
end;

function InstallBundle(const Cfg: TLynConfig; const Bundle: TLynVal; Force: Boolean): AnsiString;
begin
  if Bundle.Kind <> lvObj then Refuse(422, 'Invalid .lyn-ui.json bundle: it isn''t a JSON object');
  if (Bundle['schema'].Kind <> lvStr) or (Bundle.GetStr('schema') <> 'lyn-ui/v1') then Refuse(422, 'Unsupported UI bundle schema (expected lyn-ui/v1)');
  if (Bundle['source'].Kind <> lvStr) or (Trim(Bundle.GetStr('source')) = '') then Refuse(422, 'UI bundle is missing component source');
  Result := WriteSource(Cfg, ComponentsDir(Cfg), Bundle.GetStr('name'), Bundle.GetStr('source'), Bundle['requires'], Force);
end;

function LynUiInstall(const Cfg: TLynConfig; const Bundle: AnsiString; Force: Boolean): TLynVal;
var
  Ok: Boolean;
  V: TLynVal;
begin
  if Trim(Bundle) = '' then Refuse(400, 'Paste a .lyn-ui.json bundle to install');
  V := LynJsonDecode(Bundle, Ok);
  if not Ok then V := LynNull;
  Result := Written(Cfg, InstallBundle(Cfg, V, Force));
end;

{ ---- components on GitHub ---- }

{ Only GitHub itself, https and no redirects: a file and its commit come from there or not at all }
function Fetch(const Url: AnsiString; out Body: AnsiString): Integer;
var
  Res: TLynVal;
  Attempt: Integer;
begin
  Result := 0;
  Body := '';
  for Attempt := 1 to 3 do
  begin
    try
      if Assigned(LynUiFetch) then Exit(LynUiFetch(Url, Body));
      Res := LynFetch('GET', Url, LynObj([LynStr('User-Agent'), LynStr('lyn-studio'), LynStr('Accept'), LynStr('application/vnd.github+json')]), '', 8000, 16 * MAX_FILE);
      Result := Res.GetInt('status');
      Body := Res.GetStr('body');
    except
      on E: ELynFetchError do Result := 0;
    end;
    if (Result <> 0) and (Result <> 502) and (Result <> 503) and (Result <> 504) then Exit;
    if Attempt < 3 then Sleep(150 * Attempt);
  end;
end;

function OnlyOf(const S: AnsiString; const Allowed: TSysCharSet): Boolean;
var
  C: Char;
begin
  Result := S <> '';
  for C in S do
    if not (C in Allowed) then Exit(False);
end;

procedure CheckRepo(var Repo, Branch: AnsiString);
var
  P: SizeInt;
begin
  if Repo = '' then Repo := LynFramework.GetStr('componentsRepo');
  if Branch = '' then Branch := 'main';
  P := Pos('/', Repo);
  if (P < 2) or (P = Length(Repo)) or (PosEx('/', Repo, P + 1) > 0) or (Length(Repo) > 200) or not OnlyOf(Repo, ['a'..'z', 'A'..'Z', '0'..'9', '_', '.', '-', '/']) or
    (IndexStr(Copy(Repo, 1, P - 1), ['.', '..']) >= 0) or (IndexStr(Copy(Repo, P + 1, 200), ['.', '..']) >= 0) then
    Refuse(422, 'Invalid GitHub repository format ''' + Copy(Repo, 1, 300) + ''' (expected owner/repo)');
  if (Length(Branch) > 200) or (Pos('..', Branch) > 0) or not OnlyOf(Branch, ['a'..'z', 'A'..'Z', '0'..'9', '_', '.', '-', '/']) then
    Refuse(422, 'Invalid branch name: ''' + Copy(Branch, 1, 300) + '''');
end;

function IsSha(const S: AnsiString): Boolean;
begin
  Result := ((Length(S) = 40) or (Length(S) = 64)) and OnlyOf(S, ['0'..'9', 'a'..'f', 'A'..'F']);
end;

function PlainPath(const F: AnsiString): Boolean;
var
  C: Char;
begin
  Result := (F <> '') and (F[1] <> '/') and (Pos('..', F) = 0) and (Pos('\', F) = 0) and (Length(F) < 400);
  for C in F do
    if (C < ' ') or (C = #127) then Exit(False);
end;

function ComponentFile(const F: AnsiString): Boolean;
begin
  Result := PlainPath(F) and (LynIsSourceFile(F) or EndsStr(BUNDLE_END, F));
end;

function AssetFile(const F: AnsiString): Boolean;
begin
  Result := ComponentFile(F) or PlainPath(F) and EndsStr('.md', F);
end;

function ImageFile(const F: AnsiString): Boolean;
begin
  Result := PlainPath(F) and (IndexStr(LowerCase(ExtractFileExt(F)), ['.svg', '.png', '.jpg', '.jpeg', '.webp']) >= 0);
end;

function StemOf(const F: AnsiString): AnsiString;
begin
  if EndsStr(BUNDLE_END, F) then Result := Copy(ExtractFileName(F), 1, Length(ExtractFileName(F)) - Length(BUNDLE_END)) else Result := LynSourceStem(F);
end;

function RawUrl(const Repo, Ref, F: AnsiString): AnsiString;
var
  C: Char;
begin
  Result := 'https://raw.githubusercontent.com/' + Repo + '/' + Ref + '/';
  for C in F do
    if C in ['a'..'z', 'A'..'Z', '0'..'9', '-', '_', '.', '~', '/'] then Result := Result + C else Result := Result + '%' + IntToHex(Ord(C), 2);
end;

{ The commit a branch points at; '' when there is no such repository or branch }
function ResolveCommit(const Repo, Branch: AnsiString): AnsiString;
var
  Body: AnsiString;
  Code: Integer;
begin
  if IsSha(Branch) then Exit(LowerCase(Branch));
  Code := Fetch('https://api.github.com/repos/' + Repo + '/commits/' + Branch, Body);
  if (Code = 404) or (Code = 409) or (Code = 422) then Exit('');
  if (Code >= 300) and (Code < 400) then Refuse(502, Repo + ' has moved on GitHub: use its current owner/name');
  if Code = 200 then Result := LowerCase(LynJsonDecode(Body).GetStr('sha')) else Result := '';
  if not IsSha(Result) then Refuse(502, 'Could not resolve ' + Repo + '@' + Branch + ' to a commit (' + StrUtils.IfThen(Code = 0, 'no answer', 'HTTP ' + IntToStr(Code)) + ')');
end;

{ A text of a list that anyone may have written: a number is text, anything else as if it weren't there }
function TextIn(const V: TLynVal; const Key: AnsiString; const Def: AnsiString = ''): AnsiString;
var
  X: TLynVal;
begin
  Result := Def;
  if V.Kind <> lvObj then Exit;
  X := V[Key];
  if (X.Kind in [lvStr, lvInt, lvFloat]) and (X.AsStr <> '') then Result := X.AsStr;
end;

function TextOrNull(const S: AnsiString): TLynVal;
begin
  if S = '' then Result := LynNull else Result := LynStr(S);
end;

function HttpUrl(const S: AnsiString): AnsiString;
var
  C: Char;
begin
  Result := '';
  if (Pos('https://', S) <> 1) and (Pos('http://', S) <> 1) then Exit;
  for C in S do
    if (C <= ' ') or (C in ['"', '''', '<', '>', #127]) then Exit;
  Result := S;
end;

{ Its demo isn't named: Lyn Pascal doesn't run one, because a compiled program can't be kept from what it may not do }
function Item(const Repo, Commit, Name, Version, Desc, Category, Author, Website, Date, F, Docs, Faq, Image: AnsiString; const Tags: TLynVal): TLynVal;
begin
  Result := LynObj([LynStr('name'), LynStr(Name), LynStr('version'), LynStr(Version), LynStr('description'), LynStr(Desc), LynStr('category'), LynStr(Category),
    LynStr('author'), LynStr(Author), LynStr('website'), TextOrNull(HttpUrl(Website)), LynStr('contributedAt'), LynStr(Date), LynStr('tags'), Tags, LynStr('file'), LynStr(F),
    LynStr('demo'), LynNull, LynStr('docs'), TextOrNull(Docs), LynStr('faq'), TextOrNull(Faq), LynStr('image'), TextOrNull(Image),
    LynStr('imageUrl'), TextOrNull(StrUtils.IfThen(Image <> '', RawUrl(Repo, Commit, Image))), LynStr('kind'), LynStr(StrUtils.IfThen(EndsStr(BUNDLE_END, F), 'bundle', 'lyn'))]);
end;

function FromRegistry(const Data: TLynVal; const Repo, Commit: AnsiString): TLynVal;
var
  Raw, E, Who, Tags, T: TLynVal;
  I, J: SizeInt;
  F, Owner: AnsiString;

  function PathOf(const Key: AnsiString; Image: Boolean): AnsiString;
  begin
    Result := TrimLeftSet(TextIn(E, Key), ['/']);
    if Image and not ImageFile(Result) or not Image and not AssetFile(Result) then Result := '';
  end;

begin
  Result := LynArr;
  Raw := Data;
  if Data.Kind = lvObj then Raw := Data['components'];
  if Raw.Kind <> lvArr then Exit;
  Owner := Copy(Repo, 1, Pos('/', Repo) - 1);
  for I := 0 to Raw.Len - 1 do
  begin
    E := Raw.At[I];
    F := TrimLeftSet(TextIn(E, 'file'), ['/']);
    if not ComponentFile(F) then Continue;
    Who := E['contributor'];
    Tags := LynArr;
    T := E['tags'];
    if T.Kind = lvArr then
      for J := 0 to T.Len - 1 do
        if (T.At[J].Kind in [lvStr, lvInt, lvFloat]) and (T.At[J].AsStr <> '') then Tags.Push(LynStr(T.At[J].AsStr));
    Result.Push(Item(Repo, Commit, TextIn(E, 'name', StemOf(F)), TextIn(E, 'version', '1.0.0'), TextIn(E, 'description'), TextIn(E, 'category', 'General'),
      TextIn(Who, 'name', TextIn(E, 'author', Owner)), TextIn(Who, 'website', TextIn(E, 'website')), TextIn(Who, 'date', TextIn(E, 'contributedAt', TextIn(E, 'date'))),
      F, PathOf('docs', False), PathOf('faq', False), PathOf('image', True), Tags));
  end;
end;

{ components/<Category>/<Name>/<part>/..., [components/]<Name>/<part>/..., or a file by itself; part: component docs faq preview }
function FromTree(const Tree: TLynVal; const Repo, Commit: AnsiString): TLynVal;
var
  Groups, G, Tags: TLynVal;
  I, At: SizeInt;
  Path, Part, Key, Cat, Owner, F: AnsiString;
  Seg: TStringArray;
begin
  Result := LynArr;
  Groups := LynObj;
  Owner := Copy(Repo, 1, Pos('/', Repo) - 1);
  if Tree.Kind = lvArr then
    for I := 0 to Tree.Len - 1 do
    begin
      if TextIn(Tree.At[I], 'type') <> 'blob' then Continue;
      Path := TextIn(Tree.At[I], 'path');
      Seg := SplitString(Path, '/');
      At := -1;
      Cat := 'Components';
      if (Length(Seg) >= 5) and (Seg[0] = 'components') and (IndexStr(Seg[3], ['component', 'demo', 'docs', 'faq', 'preview']) >= 0) then
      begin
        At := 2;
        Cat := Studly(StringReplace(Seg[1], '-', '_', [rfReplaceAll]));
      end
      else if (Length(Seg) >= 4) and (Seg[0] = 'components') and (IndexStr(Seg[2], ['component', 'demo', 'docs', 'faq', 'preview']) >= 0) then At := 1
      else if (Length(Seg) >= 3) and (IndexStr(Seg[1], ['component', 'demo', 'docs', 'faq', 'preview']) >= 0) then At := 0;
      if (At >= 0) and SafeName(Seg[At]) then
      begin
        Part := Seg[At + 1];
        Key := Cat + '/' + Seg[At];
        if not Groups.Has(Key) then Groups[Key] := LynObj([LynStr('name'), LynStr(Seg[At]), LynStr('category'), LynStr(Cat)]);
        G := Groups[Key];
        if (Part = 'component') and ComponentFile(Path) or (Part = 'preview') and ImageFile(Path) or ((Part = 'docs') or (Part = 'faq')) and AssetFile(Path) then
          if not G.Has(Part) then G[Part] := LynStr(Path);
      end
      else if ComponentFile(Path) then
        Groups['file/' + Path] := LynObj([LynStr('name'), LynStr(StemOf(Path)), LynStr('category'), LynStr(StrUtils.IfThen(Length(Seg) > 1, Studly(StringReplace(Seg[Max(0, High(Seg) - 1)], '-', '_', [rfReplaceAll])), 'General')), LynStr('component'), LynStr(Path)]);
    end;
  for I := 0 to Groups.Len - 1 do
  begin
    G := LynPairAt(Groups, I).Val;
    F := G.GetStr('component');
    if F = '' then Continue;
    Tags := LynArr([LynStr(LowerCase(G.GetStr('category'))), LynStr(StrUtils.IfThen(EndsStr(BUNDLE_END, F), 'bundle', 'lyn'))]);
    Result.Push(Item(Repo, Commit, G.GetStr('name'), '1.0.0', 'Component package from ' + Repo, G.GetStr('category'), Owner, 'https://github.com/' + Owner, '', F,
      G.GetStr('docs'), G.GetStr('faq'), G.GetStr('preview'), Tags));
  end;
end;

function Finalize_(const Repo, Branch, Source, Commit: AnsiString; const Items: TLynVal): TLynVal;
var
  Cats, Tags: TStringList;
  I, J: SizeInt;
begin
  Cats := TStringList.Create;
  Tags := TStringList.Create;
  try
    Cats.Sorted := True;
    Cats.Duplicates := dupIgnore;
    Tags.Sorted := True;
    Tags.Duplicates := dupIgnore;
    for I := 0 to Items.Len - 1 do
    begin
      if Items.At[I].GetStr('category') <> '' then Cats.Add(Items.At[I].GetStr('category'));
      for J := 0 to Items.At[I]['tags'].Len - 1 do
        if Trim(Items.At[I]['tags'].At[J].AsStr) <> '' then Tags.Add(LowerCase(Trim(Items.At[I]['tags'].At[J].AsStr)));
    end;
    Result := LynObj([LynStr('repo'), LynStr(Repo), LynStr('branch'), LynStr(Branch), LynStr('commit'), TextOrNull(Commit), LynStr('source'), LynStr(Source),
      LynStr('empty'), LynBool(Items.Len = 0), LynStr('cached'), LynBool(False), LynStr('categories'), LynVal(Cats.ToStringArray), LynStr('tags'), LynVal(Tags.ToStringArray), LynStr('items'), Items]);
  finally
    Cats.Free;
    Tags.Free;
  end;
end;

function LynUiRemote(const Cfg: TLynConfig; const Repo, Branch: AnsiString; Refresh: Boolean): TLynVal;
var
  R, B, Commit, CacheFile, Body: AnsiString;
  Kept: TLynVal;
  Code: Integer;
  I: SizeInt;
  Age: Int64;
  Ok: Boolean;
begin
  R := Repo;
  B := Branch;
  CheckRepo(R, B);
  CacheFile := LynJoinPath(InFolder(Cfg, Cfg.CacheDir), 'remote-ui-' + LynSha256Hex(R + '@' + B) + '.json');
  Result := LynNull;
  if not Refresh and FileExists(CacheFile) then
  begin
    Kept := LynJsonDecode(LynReadFileText(CacheFile), Ok);
    Age := DateTimeToUnix(Now, False) - Kept.GetInt('at');
    if Ok and (Kept['list']['items'].Kind = lvArr) and (Age >= 0) and (Age < LIST_TTL) then
    begin
      Result := Kept['list'];
      Result['cached'] := LynBool(True);
    end;
  end;
  if Result.IsNull then
  begin
    Commit := ResolveCommit(R, B);
    if Commit = '' then Result := Finalize_(R, B, 'github', '', LynArr)
    else
    begin
      Code := Fetch(RawUrl(R, Commit, 'registry.json'), Body);
      Kept := LynNull;
      if Code = 200 then Kept := LynJsonDecode(Body);
      if Kept.Kind in [lvObj, lvArr] then Result := Finalize_(R, B, 'registry.json', Commit, FromRegistry(Kept, R, Commit))
      else
      begin
        Code := Fetch('https://api.github.com/repos/' + R + '/git/trees/' + Commit + '?recursive=1', Body);
        if (Code <> 200) and (Code <> 404) and (Code <> 409) then Refuse(502, 'Could not query GitHub repository ' + R + ' (HTTP ' + IntToStr(Code) + ')');
        if Code = 200 then Kept := LynJsonDecode(Body)['tree'] else Kept := LynNull;
        Result := Finalize_(R, B, StrUtils.IfThen(Code = 200, 'github-tree', 'github'), Commit, FromTree(Kept, R, Commit));
      end;
    end;
    try
      LynEnsureDir(ExtractFileDir(CacheFile));
      LynWriteFileText(CacheFile, LynObj([LynStr('at'), LynInt(DateTimeToUnix(Now, False)), LynStr('list'), Result]).ToJson);
    except
      on E: Exception do ; // (then it is asked for again)
    end;
  end;
  for I := 0 to Result['items'].Len - 1 do
    Result['items'].At[I]['installed'] := LynBool((Cfg.ComponentsDir <> '') and SafeName(StemOf(Result['items'].At[I].GetStr('file'))) and
      FileExists(SourceTarget(Cfg, InFolder(Cfg, Cfg.ComponentsDir), StemOf(Result['items'].At[I].GetStr('file')))));
  Result['componentsDir'] := LynStr(Cfg.ComponentsDir);
  Result['componentsNamespace'] := LynStr('');
end;

function LynUiRemotePreview(const FileName, Repo, Branch: AnsiString): TLynVal;
var
  R, B, F, Commit, Body, Kind, Source: AnsiString;
  Bundle: TLynVal;
  Code: Integer;
begin
  R := Repo;
  B := Branch;
  F := TrimLeftSet(FileName, ['/']);
  if F = '' then Refuse(400, 'File parameter is required');
  CheckRepo(R, B);
  if not AssetFile(F) then Refuse(422, 'Invalid remote component file path: ''' + Copy(F, 1, 300) + '''');
  Commit := ResolveCommit(R, B);
  if Commit = '' then Refuse(502, R + ' has no branch or commit ''' + B + '''');
  Code := Fetch(RawUrl(R, Commit, F), Body);
  if Code <> 200 then Refuse(502, 'Could not fetch ' + F + ' from ' + R + ' (HTTP ' + IntToStr(Code) + ')');
  if Length(Body) > MAX_FILE then Refuse(502, F + ' is larger than 1 MiB');
  Kind := StrUtils.IfThen(EndsStr(BUNDLE_END, F), 'bundle', StrUtils.IfThen(EndsStr('.md', F), 'markdown', 'lyn'));
  Source := Body;
  Bundle := LynNull;
  if Kind = 'bundle' then
  begin
    Bundle := LynJsonDecode(Body);
    if Bundle.Kind <> lvObj then Bundle := LynNull
    else if Bundle['source'].Kind = lvStr then Source := Bundle.GetStr('source');
  end;
  Result := LynObj([LynStr('file'), LynStr(F), LynStr('kind'), LynStr(Kind), LynStr('source'), LynStr(LynValidUtf8(Source)), LynStr('bundle'), Bundle, LynStr('repo'), LynStr(R),
    LynStr('branch'), LynStr(B), LynStr('commit'), LynStr(Commit), LynStr('url'), LynStr(RawUrl(R, Commit, F)), LynStr('sha256'), LynStr(LynSha256Hex(Body))]);
end;

function LynUiRemoteInstall(const Cfg: TLynConfig; const FileName, Repo, Branch, Commit: AnsiString; Force: Boolean): TLynVal;
var
  P, Lock, List, E: TLynVal;
  F, LockPath, Path: AnsiString;
  I: SizeInt;
begin
  F := TrimLeftSet(FileName, ['/']);
  if F = '' then Refuse(400, 'Component file is required');
  // (not: then what the branch points at now, which nobody has looked at)
  if (Commit <> '') and not IsSha(Commit) then Refuse(422, '"commit" has to be a whole commit SHA (40 or 64 hex digits)');
  if not ComponentFile(F) then Refuse(422, 'Only .lynpa, .lpas or .lyn-ui.json component files can be installed: ''' + Copy(F, 1, 300) + '''');
  P := LynUiRemotePreview(F, Repo, StrUtils.IfThen(Commit <> '', Commit, Branch));
  LockPath := LynJoinPath(Cfg.RootDir, LOCK_FILE);
  Lock := LynObj;
  if FileExists(LockPath) then Lock := LynJsonDecode(LynReadFileText(LockPath));
  if Lock.Kind <> lvObj then Lock := LynObj;
  List := Lock['components'];
  if List.Kind <> lvObj then List := LynObj;
  for I := 0 to List.Len - 1 do
  begin
    E := LynPairAt(List, I).Val;
    if (E.Kind = lvObj) and (E.GetStr('repo') = P.GetStr('repo')) and (E.GetStr('file') = F) and (E.GetStr('commit') = P.GetStr('commit')) and (E.GetStr('sourceSha256') <> P.GetStr('sha256')) then
      Refuse(409, F + ' from ' + P.GetStr('repo') + '@' + P.GetStr('commit') + ' doesn''t match the sha256 in ' + LOCK_FILE + ': the download was changed on the way, nothing was installed');
  end;
  if P.GetStr('kind') = 'bundle' then Path := InstallBundle(Cfg, P['bundle'], Force)
  else Path := WriteSource(Cfg, ComponentsDir(Cfg), StemOf(F), P.GetStr('source'), LynNull, Force);
  Result := Written(Cfg, Path);
  Result['commit'] := P['commit'];
  Result['sha256'] := LynStr(LynSha256Hex(LynReadFileText(Path)));
  List[Below(Cfg, Path)] := LynObj([LynStr('repo'), P['repo'], LynStr('branch'), LynStr(StrUtils.IfThen(Branch <> '', Branch, 'main')), LynStr('commit'), P['commit'], LynStr('file'), LynStr(F),
    LynStr('url'), P['url'], LynStr('sourceSha256'), P['sha256'], LynStr('sha256'), Result['sha256'],
    LynStr('installedAt'), LynStr(FormatDateTime('yyyy-mm-dd"T"hh:nn:ss"Z"', LocalTimeToUniversal(Now)))]);
  Lock['components'] := List;
  LynWriteFileText(LockPath, Lock.ToJson + #10);
end;

end.
