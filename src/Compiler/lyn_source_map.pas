unit lyn_source_map;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, lyn_types;

type
  TSrcMapEntry = record
    GenLine: Integer;
    GenCol: Integer;
    SrcLine: Integer;
    SrcCol: Integer;
  end;

  TLynSourceMap = class
  private
    FFileName: AnsiString;
    FSourceName: AnsiString;
    FSourceContent: AnsiString;
    FEntries: array of TSrcMapEntry;
  public
    constructor Create(const AFileName, ASourceName, ASourceContent: AnsiString);
    procedure AddMapping(GenLine, GenCol, SrcLine, SrcCol: Integer);
    function ToJson: AnsiString;
  end;

function LynEncodeVlq(Value: Integer): AnsiString;

implementation

const
  B64_CHARS = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';

function LynEncodeVlq(Value: Integer): AnsiString;
var
  V, Digit: Cardinal;
begin
  if Value < 0 then
    V := (Cardinal(-Value) shl 1) or 1
  else
    V := Cardinal(Value) shl 1;
  Result := '';
  repeat
    Digit := V and 31;
    V := V shr 5;
    if V > 0 then Digit := Digit or 32;
    Result := Result + B64_CHARS[Digit + 1];
  until V = 0;
end;

constructor TLynSourceMap.Create(const AFileName, ASourceName, ASourceContent: AnsiString);
begin
  inherited Create;
  FFileName := AFileName;
  FSourceName := ASourceName;
  FSourceContent := ASourceContent;
end;

procedure TLynSourceMap.AddMapping(GenLine, GenCol, SrcLine, SrcCol: Integer);
var
  N: SizeInt;
begin
  N := Length(FEntries);
  SetLength(FEntries, N + 1);
  FEntries[N].GenLine := GenLine;
  FEntries[N].GenCol := GenCol;
  FEntries[N].SrcLine := SrcLine;
  FEntries[N].SrcCol := SrcCol;
end;

function TLynSourceMap.ToJson: AnsiString;
var
  SB: TStringBuilder;
  I, CurGenLine, PrevGenCol, PrevSrcLine, PrevSrcCol: Integer;
  FirstInLine: Boolean;
  Obj: TLynVal;
begin
  SB := TStringBuilder.Create(128);
  try
    CurGenLine := 0;
    PrevGenCol := 0;
    PrevSrcLine := 0;
    PrevSrcCol := 0;
    FirstInLine := True;
    for I := 0 to High(FEntries) do
    begin
      while CurGenLine < FEntries[I].GenLine do
      begin
        SB.Append(';');
        Inc(CurGenLine);
        PrevGenCol := 0;
        FirstInLine := True;
      end;
      if not FirstInLine then SB.Append(',');
      FirstInLine := False;
      SB.Append(LynEncodeVlq(FEntries[I].GenCol - PrevGenCol));
      SB.Append(LynEncodeVlq(0)); // source index 0
      SB.Append(LynEncodeVlq(FEntries[I].SrcLine - PrevSrcLine));
      SB.Append(LynEncodeVlq(FEntries[I].SrcCol - PrevSrcCol));
      PrevGenCol := FEntries[I].GenCol;
      PrevSrcLine := FEntries[I].SrcLine;
      PrevSrcCol := FEntries[I].SrcCol;
    end;
    Obj := LynObj([
      LynStr('version'), LynInt(3),
      LynStr('file'), LynStr(FFileName),
      LynStr('sources'), LynArr([LynStr(FSourceName)]),
      LynStr('sourcesContent'), LynArr([LynStr(FSourceContent)]),
      LynStr('names'), LynArr,
      LynStr('mappings'), LynStr(SB.ToString)
    ]);
    Result := Obj.ToJson;
  finally
    SB.Free;
  end;
end;

end.
