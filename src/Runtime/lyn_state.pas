unit lyn_state;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, DateUtils, lyn_types, lyn_html;

type
  { A component with state, while its markup is drawn (see LynIslandOpen in lyn_runtime) }
  TLynIsland = record
    Id: AnsiString;
    Rest: AnsiString;           // markup kept for later, in <template>s
    Shown: array of Boolean;
  end;

  TLynPageState = record
    Title: AnsiString;
    HasTitle: Boolean;
    StatusCode: Integer;
    CurrentPath: AnsiString;
    StartedAt: Int64;
    LiveCursor: TLynVal;      // where the page's live values start, once one of them asked             // seconds since 1970: what live() tells again
    HeadTags: TStringArray;
    MetaTags: TLynVal;
    ContextValues: TLynVal;
    StateSlots: TLynVal;
    LiveChannels: TStringArray;
    IslandCounter: Integer;
    IslandPrefix: AnsiString;     // of their ids
    Layouts: AnsiString;          // around the page, the outermost first: a,b
    Islands: array of TLynIsland; // the ones being drawn, outermost first
    Plain: Integer;               // > 0: inside markup that the browser draws again
    UsedComponents: TStringArray;
    ZLayers: TLynVal;
  end;

threadvar
  GPageState: TLynPageState;

procedure LynPageReset(const CurrentPath: AnsiString = '/');
procedure LynPageTitle(const T: AnsiString);
function LynPageGetTitle: AnsiString;
procedure LynPageHead(const RawHtml: AnsiString);
procedure LynPageMeta(const Name, Content: AnsiString);
procedure LynPageStatus(Code: Integer);
procedure LynPageRedirect(const Loc: AnsiString; Code: Integer = 302);
procedure LynPageNotFound(const Msg: AnsiString = 'Not Found');
function LynPagePath: AnsiString;
function LynPageRenderHead: AnsiString;

// Reactive primitives (SSR execution — browser JS takes over after hydration)
function state(const Initial: TLynVal): TLynVal;
function context(const Key: AnsiString; const DefaultVal: TLynVal): TLynVal;
function live(const Initial: TLynVal): TLynVal; overload;
function live(const Channel: AnsiString; const Initial: TLynVal): TLynVal; overload;
function call(const Url: AnsiString; const Opts: TLynVal): TLynVal; overload;
function call(const Url: AnsiString): TLynVal; overload;

// Z-Index registry
function z_index(const Layer: AnsiString = 'modal'): Integer;
function z_index_next(const Layer: AnsiString = 'modal'): Integer;
function z_index_current(const Layer: AnsiString = 'modal'): Integer;
function z_index_release(const Layer: AnsiString = 'modal'): Integer;
procedure z_index_configure(const Overrides: TLynVal);
function z_index_css_vars: AnsiString;

// Built-in UI Kit helpers
function LynUiBadge(const Text: AnsiString; const Tone: AnsiString = 'neutral'): TLynNode;
function LynUiPagination(Page, LastPage: Integer; const BaseUrl: AnsiString): TLynNode;

implementation

procedure LynPageReset(const CurrentPath: AnsiString);
begin
  GPageState := Default(TLynPageState);
  GPageState.StatusCode := 200;
  GPageState.CurrentPath := CurrentPath;
  GPageState.StartedAt := DateTimeToUnix(Now, False);
  GPageState.MetaTags := LynObj;
  GPageState.ContextValues := LynObj;
  GPageState.StateSlots := LynArr;
  GPageState.ZLayers := LynObj([
    LynStr('base'), LynInt(0),
    LynStr('dropdown'), LynInt(100),
    LynStr('sticky'), LynInt(200),
    LynStr('drawer'), LynInt(300),
    LynStr('modal'), LynInt(400),
    LynStr('popover'), LynInt(500),
    LynStr('toast'), LynInt(600),
    LynStr('tooltip'), LynInt(700)
  ]);
end;

procedure LynPageTitle(const T: AnsiString);
begin
  GPageState.Title := T;
  GPageState.HasTitle := True;
end;

function LynPageGetTitle: AnsiString;
begin
  Result := GPageState.Title;
end;

procedure LynPageHead(const RawHtml: AnsiString);
var
  N, I: SizeInt;
begin
  for I := 0 to High(GPageState.HeadTags) do
    if GPageState.HeadTags[I] = RawHtml then Exit;
  N := Length(GPageState.HeadTags);
  SetLength(GPageState.HeadTags, N + 1);
  GPageState.HeadTags[N] := RawHtml;
end;

procedure LynPageMeta(const Name, Content: AnsiString);
begin
  if GPageState.MetaTags.Kind <> lvObj then GPageState.MetaTags := LynObj;
  GPageState.MetaTags[Name] := LynStr(Content);
end;

procedure LynPageStatus(Code: Integer);
begin
  GPageState.StatusCode := Code;
end;

procedure LynPageRedirect(const Loc: AnsiString; Code: Integer);
begin
  raise ELynRedirect.Create(Loc, Code);
end;

procedure LynPageNotFound(const Msg: AnsiString);
begin
  GPageState.StatusCode := 404;
  raise ELynNotFound.Create(Msg);
end;

function LynPagePath: AnsiString;
begin
  if GPageState.CurrentPath = '' then Result := '/'
  else Result := GPageState.CurrentPath;
end;

function LynPageRenderHead: AnsiString;
var
  SB: TStringBuilder;
  I: SizeInt;
  P: TLynPair;
begin
  SB := TStringBuilder.Create(256);
  try
    if GPageState.MetaTags.Kind = lvObj then
      for I := 0 to GPageState.MetaTags.Len - 1 do
      begin
        P := LynPairAt(GPageState.MetaTags, I);
        SB.Append('<meta name="');
        SB.Append(LynEscapeHtml(P.Key));
        SB.Append('" content="');
        SB.Append(LynEscapeHtml(P.Val.AsStr));
        SB.Append('">');
      end;
    for I := 0 to High(GPageState.HeadTags) do
      SB.Append(GPageState.HeadTags[I]);
    Result := SB.ToString;
  finally
    SB.Free;
  end;
end;

function state(const Initial: TLynVal): TLynVal;
begin
  if GPageState.StateSlots.Kind <> lvArr then GPageState.StateSlots := LynArr;
  GPageState.StateSlots.Push(Initial);
  Result := Initial;
end;

function context(const Key: AnsiString; const DefaultVal: TLynVal): TLynVal;
begin
  if GPageState.ContextValues.Kind <> lvObj then GPageState.ContextValues := LynObj;
  if not GPageState.ContextValues.Has(Key) then
    GPageState.ContextValues[Key] := DefaultVal;
  Result := GPageState.ContextValues[Key];
end;

function live(const Initial: TLynVal): TLynVal;
begin
  Result := state(Initial);
end;

function live(const Channel: AnsiString; const Initial: TLynVal): TLynVal;
var
  N: SizeInt;
begin
  N := Length(GPageState.LiveChannels);
  SetLength(GPageState.LiveChannels, N + 1);
  GPageState.LiveChannels[N] := Channel;
  Result := state(Initial);
end;

function call(const Url: AnsiString; const Opts: TLynVal): TLynVal;
var
  Initial: TLynVal;
begin
  if (Opts.Kind = lvObj) and Opts.Has('initial') then Initial := Opts['initial']
  else Initial := LynNull;
  Result := LynObj([
    LynStr('url'), LynStr(Url),
    LynStr('data'), Initial,
    LynStr('status'), LynStr('idle'),
    LynStr('error'), LynNull,
    LynStr('loading'), LynBool(False),
    LynStr('progress'), LynInt(0),
    LynStr('code'), LynInt(0)
  ]);
end;

function call(const Url: AnsiString): TLynVal;
begin
  Result := call(Url, LynObj);
end;

function z_index(const Layer: AnsiString): Integer;
begin
  if GPageState.ZLayers.Kind <> lvObj then LynPageReset;
  Result := GPageState.ZLayers.GetInt(Layer, 400);
end;

function z_index_next(const Layer: AnsiString): Integer;
var
  Cur: Integer;
begin
  Cur := z_index_current(Layer) + 1;
  GPageState.ZLayers[Layer + '_cur'] := LynInt(Cur);
  Result := Cur;
end;

function z_index_current(const Layer: AnsiString): Integer;
begin
  if GPageState.ZLayers.Kind <> lvObj then LynPageReset;
  if GPageState.ZLayers.Has(Layer + '_cur') then
    Result := GPageState.ZLayers.GetInt(Layer + '_cur', z_index(Layer))
  else
    Result := z_index(Layer);
end;

function z_index_release(const Layer: AnsiString): Integer;
var
  Base, Cur: Integer;
begin
  Base := z_index(Layer);
  Cur := z_index_current(Layer);
  if Cur > Base then Dec(Cur);
  GPageState.ZLayers[Layer + '_cur'] := LynInt(Cur);
  Result := Cur;
end;

procedure z_index_configure(const Overrides: TLynVal);
var
  I: SizeInt;
  P: TLynPair;
begin
  if GPageState.ZLayers.Kind <> lvObj then LynPageReset;
  if Overrides.Kind <> lvObj then Exit;
  for I := 0 to Overrides.Len - 1 do
  begin
    P := LynPairAt(Overrides, I);
    GPageState.ZLayers[P.Key] := LynInt(P.Val.AsInt(400));
  end;
end;

function z_index_css_vars: AnsiString;
begin
  Result := Format(':root{--z-base:%d;--z-dropdown:%d;--z-sticky:%d;--z-drawer:%d;--z-modal:%d;--z-popover:%d;--z-toast:%d;--z-tooltip:%d;}',
    [z_index('base'), z_index('dropdown'), z_index('sticky'), z_index('drawer'),
     z_index('modal'), z_index('popover'), z_index('toast'), z_index('tooltip')]);
end;

function LynUiBadge(const Text: AnsiString; const Tone: AnsiString): TLynNode;
begin
  Result := LynH('span', LynObj([LynStr('class'), LynStr('lyn-badge lyn-badge-' + Tone)]), [LynNodeText(Text)]);
end;

function LynUiPagination(Page, LastPage: Integer; const BaseUrl: AnsiString): TLynNode;
var
  SB: TStringBuilder;
  Sep: AnsiString;
begin
  if LastPage <= 1 then Exit(LynNodeRaw(''));
  if Pos('?', BaseUrl) > 0 then Sep := '&' else Sep := '?';
  SB := TStringBuilder.Create(256);
  try
    SB.Append('<nav class="lyn-pagination" aria-label="Pagination">');
    if Page > 1 then
      SB.Append('<a class="lyn-page-btn" href="' + LynEscapeHtml(BaseUrl + Sep + 'page=' + IntToStr(Page - 1)) + '">Prev</a>');
    SB.Append('<span class="lyn-page-info">Page ' + IntToStr(Page) + ' of ' + IntToStr(LastPage) + '</span>');
    if Page < LastPage then
      SB.Append('<a class="lyn-page-btn" href="' + LynEscapeHtml(BaseUrl + Sep + 'page=' + IntToStr(Page + 1)) + '">Next</a>');
    SB.Append('</nav>');
    Result := LynNodeRaw(SB.ToString);
  finally
    SB.Free;
  end;
end;

end.
