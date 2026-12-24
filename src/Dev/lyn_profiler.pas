unit lyn_profiler;

{$mode objfpc}{$H+}

{ The last requests of an app while it is developed, for Studio: what came, what went back, and the statements it ran.
  Secrets are taken out before anything is kept: by the name of the header, field, argument or column. In production
  nothing of this runs. }

interface

uses
  SysUtils, StrUtils, DateUtils, Math, lyn_types, lyn_config, lyn_visitor, lyn_http, lyn_db, lyn_auth, lyn_mask;

{ From now on requests are kept; call it once when the app starts }
procedure LynProfilerOn;
procedure LynProfilerBegin;
{ Route: kind, pattern, handler, params; Rpc: fn and args as the browser sent them, ArgNames what they are called }
procedure LynProfilerRoute(const Kind, Pattern, Handler: AnsiString; const Params: TLynVal);
procedure LynProfilerRpc(const Name: AnsiString; const Args: TLynVal; const ArgNames: TStringArray);
procedure LynProfilerError(const Msg: AnsiString);
procedure LynProfilerEnd(const Req: TLynRequest; const Res: TLynResponse; DurationMs: Double);
{ This request isn't kept: one of Studio's own }
procedure LynProfilerSkip;
procedure LynProfilerClear;
{ Newest first }
function LynProfilerEntries: TLynVal;
{ How many requests, and how many of them were a 5xx }
procedure LynProfilerCounts(out All, Errors: Integer);
{ The values of a statement's placeholders as Studio may show them }
function LynShownBindings(const Sql: AnsiString; const Params: array of TLynVal): TLynVal;
{ A statement without the texts that stand beside a secret column }
function LynShownSql(const Sql: AnsiString): AnsiString;

implementation

const
  KEEP = 100;
  MAX_QUERIES = 50;
  MAX_SQL = 100000;
  LONGEST = 2 * 1024 * 1024;

type
  TTokenKind = (tkName, tkText, tkPlace, tkSign, tkNumber);
  TToken = record
    Kind: TTokenKind;
    Text: AnsiString;      // names in small letters; of a place its name or number
    From, Upto: SizeInt;
  end;
  TTokens = array of TToken;
  TBooleanArray = array of Boolean;

  TCurrent = record
    Active: Boolean;
    Queries: TLynVal;
    Count: Integer;
    SqlMs: Double;
    Route, Rpc: TLynVal;
    Error: AnsiString;
  end;

threadvar
  GNow: TCurrent;

var
  GOn: Boolean = False;
  GLock: TRTLCriticalSection;
  GKept: array of TLynVal;
  GNumber: Int64 = 0;

{ False when a quote or a comment isn't closed: what the statement says can't be told then }
function ReadSql(const S: AnsiString; out Tokens: TTokens): Boolean;
var
  I, From, N: SizeInt;

  procedure Add(Kind: TTokenKind; const Text: AnsiString);
  begin
    if N = Length(Tokens) then SetLength(Tokens, N * 2 + 32);
    Tokens[N].Kind := Kind;
    Tokens[N].Text := Text;
    Tokens[N].From := From;
    Tokens[N].Upto := I;
    Inc(N);
  end;

  { I is on the opening quote; afterwards behind the closing one }
  function Quoted(Ending: Char): Boolean;
  begin
    Inc(I);
    while I <= Length(S) do
    begin
      if S[I] = Ending then
        if (I < Length(S)) and (S[I + 1] = Ending) and (Ending <> ']') then Inc(I)
        else
        begin
          Inc(I);
          Exit(True);
        end;
      Inc(I);
    end;
    Result := False;
  end;

begin
  Tokens := nil;
  N := 0;
  I := 1;
  Result := False;
  while I <= Length(S) do
  begin
    From := I;
    case S[I] of
      #0..' ': Inc(I);
      '''':
        begin
          if not Quoted('''') then Exit;
          Add(tkText, '');
        end;
      '"', '`', '[':
        begin
          if S[I] = '[' then begin if not Quoted(']') then Exit; end
          else if not Quoted(S[I]) then Exit;
          Add(tkName, LowerCase(Copy(S, From + 1, I - From - 2)));
        end;
      '-':
        if Copy(S, I, 2) = '--' then
          while (I <= Length(S)) and (S[I] <> #10) do Inc(I)
        else begin Inc(I); Add(tkSign, '-'); end;
      '/':
        if Copy(S, I, 2) = '/*' then
        begin
          I := PosEx('*/', S, I + 2);
          if I = 0 then Exit;
          Inc(I, 2);
        end
        else begin Inc(I); Add(tkSign, '/'); end;
      'a'..'z', 'A'..'Z', '_', #128..#255:
        begin
          while (I <= Length(S)) and (S[I] in ['a'..'z', 'A'..'Z', '0'..'9', '_', '$', #128..#255]) do Inc(I);
          Add(tkName, LowerCase(Copy(S, From, I - From)));
        end;
      '0'..'9':
        begin
          while (I <= Length(S)) and (S[I] in ['0'..'9', 'a'..'z', 'A'..'Z', '.']) do Inc(I);
          Add(tkNumber, '');
        end;
      '?', ':', '@', '$':
        begin
          Inc(I);
          while (I <= Length(S)) and (S[I] in ['a'..'z', 'A'..'Z', '0'..'9', '_']) do Inc(I);
          Add(tkPlace, Copy(S, From, I - From));
        end;
    else
      Inc(I);
      Add(tkSign, S[From]);
    end;
  end;
  SetLength(Tokens, N);
  Result := True;
end;

{ Which of the statement's values are hidden. False: all of them, because it can't be told }
function Hidden(const Sql: AnsiString; Count: SizeInt; out Hide: TBooleanArray): Boolean;
var
  T: TTokens;
  I, Depth, Highest, Column, At: SizeInt;
  Secret, Insert, SecretColumns: Boolean;
  Number: array of SizeInt;      // of each place token
  Names: TLynVal;
  Columns: TStringArray;

  function Word_(Idx: SizeInt; const S: AnsiString): Boolean;
  begin
    Result := (Idx >= 0) and (Idx <= High(T)) and (T[Idx].Kind = tkName) and (T[Idx].Text = S);
  end;

  function Sign(Idx: SizeInt; const S: AnsiString): Boolean;
  begin
    Result := (Idx >= 0) and (Idx <= High(T)) and (T[Idx].Kind = tkSign) and (T[Idx].Text = S);
  end;

  procedure HidePlace(Idx: SizeInt);
  begin
    if (Number[Idx] >= 1) and (Number[Idx] <= Count) then Hide[Number[Idx] - 1] := True;
  end;

begin
  Result := False;
  Hide := nil;
  SetLength(Hide, Count);
  if (Length(Sql) > LONGEST) or not ReadSql(Sql, T) then Exit;
  Number := nil;
  SetLength(Number, Length(T));
  Names := LynObj;
  Highest := 0;
  Secret := False;
  Insert := False;
  Depth := 0;
  for I := 0 to High(T) do
    case T[I].Kind of
      tkPlace:
        begin
          // As SQLite counts: ? is one more than the highest number before it, a name keeps the number it got first
          if T[I].Text = '?' then Number[I] := Highest + 1
          else if T[I].Text[1] = '?' then Number[I] := StrToIntDef(Copy(T[I].Text, 2, 9), 0)
          else if Names.Has(T[I].Text) then Number[I] := Names.GetInt(T[I].Text)
          else
          begin
            Number[I] := Highest + 1;
            Names[T[I].Text] := LynInt(Number[I]);
          end;
          Highest := Max(Highest, Number[I]);
          if (T[I].Text[1] <> '?') and LynIsSecretName(Copy(T[I].Text, 2, 200)) then HidePlace(I);
        end;
      tkName:
        begin
          Secret := Secret or LynIsSecretName(T[I].Text);
          Insert := Insert or (T[I].Text = 'insert') or (T[I].Text = 'replace') and Word_(I + 1, 'into');
        end;
      tkSign:
        if T[I].Text = '(' then Inc(Depth)
        else if T[I].Text = ')' then Dec(Depth)
        // Columns that aren't named: SELECT * and t.* in brackets, or put into another table
        else if (T[I].Text = '*') and ((Depth > 0) or Insert) and (Word_(I - 1, 'select') or Word_(I - 1, 'distinct') or Word_(I - 1, 'all') or Sign(I - 1, '.') or Sign(I - 1, ',')) then Exit;
    end;
  if not Insert then Exit(not Secret);

  // INSERT INTO t (columns) VALUES (...), (...): each value by its column
  I := 0;
  while (I <= High(T)) and not Word_(I, 'into') do Inc(I);
  Inc(I, 2);
  if Sign(I, '.') then Inc(I, 2);
  if Word_(I, 'as') then Inc(I, 2);
  if not Sign(I, '(') then Exit;
  Inc(I);
  Columns := nil;
  SecretColumns := False;
  while (I <= High(T)) and not Sign(I, ')') do
  begin
    if T[I].Kind = tkName then
    begin
      SetLength(Columns, Length(Columns) + 1);
      Columns[High(Columns)] := T[I].Text;
      SecretColumns := SecretColumns or LynIsSecretName(T[I].Text);
    end;
    Inc(I);
  end;
  Inc(I);
  if not Word_(I, 'values') then Exit(not Secret);
  Inc(I);
  while Sign(I, '(') do
  begin
    Depth := 1;
    Column := 0;
    Inc(I);
    while (I <= High(T)) and (Depth > 0) do
    begin
      if Sign(I, '(') then Inc(Depth)
      else if Sign(I, ')') then Dec(Depth)
      else if Sign(I, ',') and (Depth = 1) then Inc(Column)
      else if (T[I].Kind = tkPlace) and ((Column > High(Columns)) or LynIsSecretName(Columns[Column])) then HidePlace(I);
      Inc(I);
    end;
    if Sign(I, ',') then Inc(I);
  end;
  // What follows (ON CONFLICT ... SET) by the names in it
  At := I;
  Secret := False;
  for I := At to High(T) do Secret := Secret or ((T[I].Kind = tkName) and LynIsSecretName(T[I].Text));
  if Secret then
    for I := At to High(T) do
      if T[I].Kind = tkPlace then HidePlace(I);
  Result := True;
end;

function Shown(const V: TLynVal): TLynVal;
begin
  case V.Kind of
    lvNull, lvBool, lvFloat: Result := V;
    lvInt: if Abs(V.IVal) > 9007199254740991 then Result := LynStr(IntToStr(V.IVal)) else Result := V;
  else
    Result := LynStr(LynCutText(LynMaskSecrets(Copy(LynMaskUrl(Copy(V.AsStr, 1, 2000)), 1, 4000)), 500));
  end;
end;

function LynShownBindings(const Sql: AnsiString; const Params: array of TLynVal): TLynVal;
var
  Hide: TBooleanArray;
  Known: Boolean;
  I: SizeInt;
begin
  Result := LynArr;
  if Length(Params) = 0 then Exit;
  Known := Hidden(Sql, Length(Params), Hide);
  for I := 0 to High(Params) do
  begin
    if I >= 200 then Break;
    if not Known or Hide[I] then Result.Push(LynStr(LYN_MASKED)) else Result.Push(Shown(Params[I]));
  end;
end;

function LynShownSql(const Sql: AnsiString): AnsiString;
var
  T: TTokens;
  I, From: SizeInt;
  Secret: Boolean;
begin
  if (Length(Sql) > LONGEST) or not ReadSql(Sql, T) then Exit(LYN_MASKED + ' (a statement that can''t be read to its end)');
  Secret := False;
  for I := 0 to High(T) do Secret := Secret or ((T[I].Kind = tkName) and LynIsSecretName(T[I].Text));
  Result := '';
  From := 1;
  if Secret then
    for I := 0 to High(T) do
      if T[I].Kind = tkText then
      begin
        Result := Result + Copy(Sql, From, T[I].From - From) + '''' + LYN_MASKED + '''';
        From := T[I].Upto;
      end;
  Result := LynMaskSecrets(Result + Copy(Sql, From, Length(Sql)));
  if LynCountChars(Result) > MAX_SQL then
  begin
    Result := LynCutText(Result, MAX_SQL);
    Result := Result + ' (cut at 100,000 characters)';
  end;
end;

procedure OnQuery(const Sql: AnsiString; const Params: array of TLynVal; DurationMs: Double; Rows: Int64);
begin
  if not GNow.Active then Exit;
  Inc(GNow.Count);
  GNow.SqlMs := GNow.SqlMs + DurationMs;
  if GNow.Queries.Len >= MAX_QUERIES then Exit;
  GNow.Queries.Push(LynObj([LynStr('connection'), LynStr('default'), LynStr('sql'), LynStr(LynShownSql(Sql)), LynStr('bindings'), LynShownBindings(Sql, Params),
    LynStr('durationMs'), LynFloat(Round(DurationMs * 100) / 100), LynStr('rows'), LynInt(Rows), LynStr('time'), LynInt(DateTimeToUnix(Now, False))]));
end;

procedure LynProfilerOn;
begin
  GOn := True;
  LynDbOnQuery := @OnQuery;
end;

procedure LynProfilerBegin;
begin
  if not GOn then Exit;
  GNow := Default(TCurrent);
  GNow.Active := True;
  GNow.Queries := LynArr;
  GNow.Route := LynNull;
  GNow.Rpc := LynNull;
end;

procedure LynProfilerSkip;
begin
  GNow := Default(TCurrent); // (what a thread holds isn't freed by itself)
end;

procedure LynProfilerRoute(const Kind, Pattern, Handler: AnsiString; const Params: TLynVal);
begin
  if not GNow.Active then Exit;
  GNow.Route := LynObj([LynStr('kind'), LynStr(Kind), LynStr('pattern'), LynStr(Pattern), LynStr('handler'), LynStr(Handler), LynStr('params'), LynMaskValue(Params)]);
end;

procedure LynProfilerRpc(const Name: AnsiString; const Args: TLynVal; const ArgNames: TStringArray);
var
  Shown_: TLynVal;
  I: SizeInt;
begin
  if not GNow.Active then Exit;
  if GNow.Route.IsNull then LynProfilerRoute('rpc', '/_lyn/rpc', Name, LynObj);
  Shown_ := LynArr;
  for I := 0 to Min(Args.Len, 50) - 1 do
    if (I <= High(ArgNames)) and LynIsSecretName(ArgNames[I]) then Shown_.Push(LynStr(LYN_MASKED)) else Shown_.Push(LynMaskValue(Args.At[I]));
  Shown_ := LynObj([LynStr('fn'), LynStr(Name), LynStr('args'), Shown_]);
  if GNow.Rpc.IsNull then GNow.Rpc := Shown_
  else if GNow.Rpc.Kind = lvArr then begin if GNow.Rpc.Len < 100 then GNow.Rpc.Push(Shown_); end
  else GNow.Rpc := LynArr([GNow.Rpc, Shown_]);
end;

procedure LynProfilerError(const Msg: AnsiString);
begin
  if GNow.Active then GNow.Error := LynMaskMessage(Msg);
end;

function ShownHeaders(const H: TLynVal): TLynVal;
var
  I: SizeInt;
  P: TLynPair;
begin
  Result := LynObj;
  for I := 0 to H.Len - 1 do
  begin
    P := LynPairAt(H, I);
    if LynIsSecretName(P.Key) then Result[P.Key] := LynStr(LYN_MASKED)
    else Result[P.Key] := LynStr(LynCutText(LynMaskSecrets(LynMaskUrl(Copy(P.Val.AsStr, 1, 4000))), 1000));
  end;
end;

function Preview(const Res: TLynResponse): TLynVal;
var
  Kind: AnsiString;
  Ok: Boolean;
begin
  Result := LynNull;
  if (Res.Headers.Kind <> lvObj) or (Length(Res.Body) = 0) or (Length(Res.Body) > 65536) then Exit;
  Kind := Res.Headers.GetStr('Content-Type');
  if Pos('application/json', Kind) = 1 then
  begin
    Result := LynJsonDecode(Res.Body, Ok);
    if Ok then Result := LynMaskValue(Result) else Result := LynNull;
  end;
end;

procedure LynProfilerEnd(const Req: TLynRequest; const Res: TLynResponse; DurationMs: Double);
var
  Entry, User, Body, Headers, Error_, Rpc: TLynVal;
  I: SizeInt;
begin
  if not GNow.Active then Exit;
  GNow.Active := False;
  User := LynAuthUser;
  if not User.IsNull then User := LynMaskValue(User);
  Rpc := GNow.Rpc;
  Body := LynNull;
  if not Rpc.IsNull then
  else if Req.BodyJson.Kind in [lvObj, lvArr] then Body := LynMaskValue(Req.BodyJson)
  else if Req.Form.Len > 0 then Body := LynMaskValue(Req.Form)
  else if Length(Req.BodyRaw) > 0 then Body := LynStr('(' + IntToStr(Length(Req.BodyRaw)) + ' bytes that aren''t shown)');
  Headers := LynObj;
  if Res.Headers.Kind = lvObj then Headers := ShownHeaders(Res.Headers);
  if GNow.Error = '' then Error_ := LynNull else Error_ := LynStr(GNow.Error);
  Entry := LynObj([
    LynStr('id'), LynStr(''),
    LynStr('time'), LynStr(FormatDateTime('hh:nn:ss', Now)), LynStr('timestamp'), LynInt(DateTimeToUnix(Now, False)),
    LynStr('method'), LynStr(LynCutText(LynValidUtf8(Req.Method), 20)),
    LynStr('uri'), LynStr(LynCutText(LynMaskSecrets(LynMaskUrl(Copy(Req.RawTarget, 1, 8192))), 2000)),
    LynStr('path'), LynStr(LynCutText(LynValidUtf8(Req.Path), 1000)),
    LynStr('ip'), LynStr(Req.RemoteIp), LynStr('status'), LynInt(Res.StatusCode),
    LynStr('durationMs'), LynFloat(Round(DurationMs * 100) / 100),
    LynStr('memoryMb'), LynFloat(Round(GetFPCHeapStatus.CurrHeapUsed / 1048576 * 100) / 100),
    LynStr('route'), GNow.Route,
    LynStr('params'), LynObj([LynStr('query'), LynMaskValue(Req.Query), LynStr('route'), LynMaskValue(Req.Params), LynStr('body'), Body, LynStr('rpc'), Rpc]),
    LynStr('headers'), ShownHeaders(Req.Headers),
    LynStr('context'), LynObj([LynStr('user'), User, LynStr('isImpersonating'), LynBool(LynAuthIsImpersonating), LynStr('values'), LynObj]),
    LynStr('response'), LynObj([LynStr('status'), LynInt(Res.StatusCode), LynStr('size'), LynInt(Length(Res.Body)), LynStr('headers'), Headers, LynStr('preview'), Preview(Res)]),
    LynStr('queryCount'), LynInt(GNow.Count), LynStr('totalSqlMs'), LynFloat(Round(GNow.SqlMs * 100) / 100), LynStr('queries'), GNow.Queries,
    LynStr('error'), Error_]);
  if Entry['params']['query'].Kind <> lvObj then Entry['params']['query'] := LynObj;
  if Entry['params']['route'].Kind <> lvObj then Entry['params']['route'] := LynObj;
  GNow := Default(TCurrent);
  EnterCriticalSection(GLock);
  try
    Inc(GNumber);
    Entry['id'] := LynStr(IntToStr(GNumber));
    if Length(GKept) >= KEEP then
    begin
      for I := 1 to High(GKept) do GKept[I - 1] := GKept[I];
      SetLength(GKept, High(GKept));
    end;
    SetLength(GKept, Length(GKept) + 1);
    GKept[High(GKept)] := Entry;
  finally
    LeaveCriticalSection(GLock);
  end;
end;

procedure LynProfilerClear;
begin
  EnterCriticalSection(GLock);
  try
    GKept := nil;
  finally
    LeaveCriticalSection(GLock);
  end;
end;

function LynProfilerEntries: TLynVal;
var
  I: SizeInt;
begin
  Result := LynArr;
  EnterCriticalSection(GLock);
  try
    for I := High(GKept) downto 0 do Result.Push(GKept[I]);
  finally
    LeaveCriticalSection(GLock);
  end;
end;

procedure LynProfilerCounts(out All, Errors: Integer);
var
  I: SizeInt;
begin
  Errors := 0;
  EnterCriticalSection(GLock);
  try
    All := Length(GKept);
    for I := 0 to High(GKept) do
      if GKept[I].GetInt('status') >= 500 then Inc(Errors);
  finally
    LeaveCriticalSection(GLock);
  end;
end;

initialization
  InitCriticalSection(GLock);

finalization
  DoneCriticalSection(GLock);

end.
