unit lyn_where;

{$mode objfpc}{$H+}

{ Where in the app's files an exception came from, while developing. Free Pascal knows the addresses; the line in the
  generated unit comes from the debug information (on macOS atos reads it), and the compiler has noted which line of
  the .lynpa file each of those was made from. }

interface

uses
  SysUtils, Classes, Process, StrUtils, Math, lyn_types, lyn_config;

type
  TLynPlace = record
    FileName: AnsiString; // below the app's folder; '' when nobody knows
    Line: Integer;
    Source: AnsiString;   // the lines around it, with their numbers
  end;

{ Only inside an except block. Never raises }
function LynErrorPlace(const Cfg: TLynConfig): TLynPlace;
{ What the compiler notes: Map[line of the unit] = line of the source }
procedure LynKeepLines(const FileName, SourceFile: AnsiString; const Map: array of Integer);

implementation

{$IFDEF DARWIN}
function _NSGetMachExecuteHeader: Pointer; cdecl; external 'c';
{$ENDIF}

procedure LynKeepLines(const FileName, SourceFile: AnsiString; const Map: array of Integer);
var
  SL: TStringList;
  I: SizeInt;
begin
  SL := TStringList.Create;
  try
    SL.Add(SourceFile);
    for I := 0 to High(Map) do SL.Add(IntToStr(Map[I]));
    SL.SaveToFile(FileName);
  finally
    SL.Free;
  end;
end;

{ 'unit.pas:12' for each address, in their order; '' for what isn't of the app }
function LinesOf(const Addresses: array of Pointer): TStringArray;
var
  I: SizeInt;
{$IFDEF DARWIN}
  P: TProcess;
  SL: TStringList;
{$ENDIF}
  S: AnsiString;
  A, B: SizeInt;
begin
  Result := nil;
  SetLength(Result, Length(Addresses));
{$IFDEF DARWIN}
  P := TProcess.Create(nil);
  SL := TStringList.Create;
  try
    P.Executable := '/usr/bin/atos';
    if not FileExists(P.Executable) then Exit;
    P.Parameters.Add('-o');
    P.Parameters.Add(ParamStr(0));
    P.Parameters.Add('-l');
    P.Parameters.Add('0x' + HexStr(_NSGetMachExecuteHeader));
    for I := 0 to High(Addresses) do P.Parameters.Add('0x' + HexStr(Addresses[I]));
    P.Options := [poUsePipes, poWaitOnExit, poNoConsole];
    P.Execute;
    SL.LoadFromStream(P.Output);
    // NAME (in program) (unit.pas:12)
    for I := 0 to Min(SL.Count, Length(Result)) - 1 do
    begin
      S := SL[I];
      A := RPos('(', S);
      B := RPos(')', S);
      if (A > 0) and (B > A) and (Pos('.pas:', S) > A) then Result[I] := Copy(S, A + 1, B - A - 1);
    end;
  finally
    SL.Free;
    P.Free;
  end;
{$ELSE}
  //   $0000000000401234  NAME,  line 12 of unit.pas
  for I := 0 to High(Addresses) do
  begin
    // (the first one is where the statement begins, and one byte before it is the line above)
    S := BackTraceStrFunc(Addresses[I] + Ord(I = 0));
    A := Pos('line ', S);
    B := Pos(' of ', S);
    if (A > 0) and (B > A) then Result[I] := ExtractFileName(Trim(Copy(S, B + 4, Length(S)))) + ':' + Trim(Copy(S, A + 5, B - A - 5));
  end;
{$ENDIF}
end;

function Around(const Path: AnsiString; Line: Integer): AnsiString;
var
  SL: TStringList;
  I: Integer;
begin
  Result := '';
  SL := TStringList.Create;
  try
    SL.LoadFromFile(Path);
    for I := Max(1, Line - 3) to Min(SL.Count, Line + 3) do
      Result := Result + IfThen(I = Line, '> ', '  ') + PadLeft(IntToStr(I), 4) + '  ' + LynValidUtf8(SL[I - 1]) + #10;
  finally
    SL.Free;
  end;
end;

function LynErrorPlace(const Cfg: TLynConfig): TLynPlace;
var
  All: array of Pointer;
  Found: TStringArray;
  I, At: SizeInt;
  Gen, Name, Dir: AnsiString;
  SL: TStringList;
begin
  Result := Default(TLynPlace);
  try
    All := nil;
    SetLength(All, ExceptFrameCount + 1);
    All[0] := ExceptAddr;
    for I := 1 to High(All) do All[I] := ExceptFrames[I - 1];
    Found := LinesOf(All);
    Gen := LynJoinPath(LynJoinPath(Cfg.RootDir, Cfg.CacheDir), 'gen');
    for I := 0 to High(Found) do
    begin
      if Found[I] = '' then Continue;
      Name := Copy(Found[I], 1, Pos(':', Found[I]) - 1);
      At := StrToIntDef(Copy(Found[I], Length(Name) + 2, 10), 0);
      if FileExists(LynJoinPath(Gen, ChangeFileExt(Name, '.lines'))) then
      begin
        SL := TStringList.Create;
        try
          SL.LoadFromFile(LynJoinPath(Gen, ChangeFileExt(Name, '.lines')));
          if (At < 1) or (At + 1 >= SL.Count) then Continue;
          Result.FileName := SL[0];
          Result.Line := StrToIntDef(SL[At + 1], 0);
        finally
          SL.Free;
        end;
      end
      else
        for Dir in TStringArray.Create('app', 'app/Models', 'src', 'database/migrations', '.') do
          if (Result.FileName = '') and FileExists(LynJoinPath(LynJoinPath(Cfg.RootDir, Dir), Name)) then
          begin
            Result.FileName := IfThen(Dir <> '.', Dir + '/') + Name;
            Result.Line := At;
          end;
      if (Result.FileName <> '') and (Result.Line > 0) then
      begin
        Result.Source := Around(LynJoinPath(Cfg.RootDir, Result.FileName), Result.Line);
        Exit;
      end;
      Result := Default(TLynPlace);
    end;
  except
    on E: Exception do Result := Default(TLynPlace); // (the error itself is what matters)
  end;
end;

end.
