unit lyn_bdd;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes;

const
  BDD_FALSE = 0;
  BDD_TRUE  = 1;

type
  TBddId = Integer;

  TBddNode = record
    VarId: Integer;
    Low: TBddId;
    High: TBddId;
  end;

  TLynBdd = class
  private
    FNodes: array of TBddNode;
    FVarNames: TStringList;
    function MkNode(VarId: Integer; Low, High: TBddId): TBddId;
  public
    constructor Create;
    destructor Destroy; override;
    procedure Reset;
    function InternVar(const Name: AnsiString): Integer;
    function BddVar(VarId: Integer): TBddId;
    function BddVarByName(const Name: AnsiString): TBddId;
    function BddNot(U: TBddId): TBddId;
    function BddAnd(A, B: TBddId): TBddId;
    function BddOr(A, B: TBddId): TBddId;
    function BddXor(A, B: TBddId): TBddId;
    function BddIte(C, T, E: TBddId): TBddId;
    function BddRestrict(U: TBddId; VarId: Integer; Val: Boolean): TBddId;
    function IsFalse(U: TBddId): Boolean;
    function IsTrue(U: TBddId): Boolean;
  end;

implementation

constructor TLynBdd.Create;
begin
  inherited Create;
  FVarNames := TStringList.Create;
  Reset;
end;

destructor TLynBdd.Destroy;
begin
  FVarNames.Free;
  inherited Destroy;
end;

procedure TLynBdd.Reset;
begin
  FVarNames.Clear;
  SetLength(FNodes, 2);
  FNodes[BDD_FALSE].VarId := MaxInt;
  FNodes[BDD_FALSE].Low := BDD_FALSE;
  FNodes[BDD_FALSE].High := BDD_FALSE;
  FNodes[BDD_TRUE].VarId := MaxInt;
  FNodes[BDD_TRUE].Low := BDD_TRUE;
  FNodes[BDD_TRUE].High := BDD_TRUE;
end;

function TLynBdd.InternVar(const Name: AnsiString): Integer;
var
  Idx: Integer;
begin
  Idx := FVarNames.IndexOf(Name);
  if Idx >= 0 then Exit(Idx + 1);
  Result := FVarNames.Add(Name) + 1;
end;

function TLynBdd.MkNode(VarId: Integer; Low, High: TBddId): TBddId;
var
  I, N: Integer;
begin
  if Low = High then Exit(Low);
  for I := 2 to System.High(FNodes) do
    if (FNodes[I].VarId = VarId) and (FNodes[I].Low = Low) and (FNodes[I].High = High) then
      Exit(I);
  N := Length(FNodes);
  SetLength(FNodes, N + 1);
  FNodes[N].VarId := VarId;
  FNodes[N].Low := Low;
  FNodes[N].High := High;
  Result := N;
end;

function TLynBdd.BddVar(VarId: Integer): TBddId;
begin
  Result := MkNode(VarId, BDD_FALSE, BDD_TRUE);
end;

function TLynBdd.BddVarByName(const Name: AnsiString): TBddId;
begin
  Result := BddVar(InternVar(Name));
end;

function TLynBdd.BddNot(U: TBddId): TBddId;
begin
  if U = BDD_FALSE then Exit(BDD_TRUE);
  if U = BDD_TRUE then Exit(BDD_FALSE);
  Result := MkNode(FNodes[U].VarId, BddNot(FNodes[U].Low), BddNot(FNodes[U].High));
end;

function TLynBdd.BddIte(C, T, E: TBddId): TBddId;
var
  TopVar: Integer;
  CL, CH, TL, TH, EL, EH: TBddId;
begin
  if C = BDD_TRUE then Exit(T);
  if C = BDD_FALSE then Exit(E);
  if T = E then Exit(T);
  if (T = BDD_TRUE) and (E = BDD_FALSE) then Exit(C);

  TopVar := FNodes[C].VarId;
  if FNodes[T].VarId < TopVar then TopVar := FNodes[T].VarId;
  if FNodes[E].VarId < TopVar then TopVar := FNodes[E].VarId;

  if FNodes[C].VarId = TopVar then begin CL := FNodes[C].Low; CH := FNodes[C].High; end
  else begin CL := C; CH := C; end;

  if FNodes[T].VarId = TopVar then begin TL := FNodes[T].Low; TH := FNodes[T].High; end
  else begin TL := T; TH := T; end;

  if FNodes[E].VarId = TopVar then begin EL := FNodes[E].Low; EH := FNodes[E].High; end
  else begin EL := E; EH := E; end;

  Result := MkNode(TopVar, BddIte(CL, TL, EL), BddIte(CH, TH, EH));
end;

function TLynBdd.BddAnd(A, B: TBddId): TBddId;
begin
  Result := BddIte(A, B, BDD_FALSE);
end;

function TLynBdd.BddOr(A, B: TBddId): TBddId;
begin
  Result := BddIte(A, BDD_TRUE, B);
end;

function TLynBdd.BddXor(A, B: TBddId): TBddId;
begin
  Result := BddIte(A, BddNot(B), B);
end;

function TLynBdd.BddRestrict(U: TBddId; VarId: Integer; Val: Boolean): TBddId;
begin
  if (U = BDD_FALSE) or (U = BDD_TRUE) then Exit(U);
  if FNodes[U].VarId > VarId then Exit(U);
  if FNodes[U].VarId = VarId then
  begin
    if Val then Exit(BddRestrict(FNodes[U].High, VarId, Val))
    else Exit(BddRestrict(FNodes[U].Low, VarId, Val));
  end;
  Result := MkNode(FNodes[U].VarId, BddRestrict(FNodes[U].Low, VarId, Val), BddRestrict(FNodes[U].High, VarId, Val));
end;

function TLynBdd.IsFalse(U: TBddId): Boolean;
begin
  Result := U = BDD_FALSE;
end;

function TLynBdd.IsTrue(U: TBddId): Boolean;
begin
  Result := U = BDD_TRUE;
end;

end.
