{ SPDX-License-Identifier: GPL-3.0-or-later }
unit lua_value;
{ Lua 5.4 values: nil, boolean, integer (Int64), float (Double), string, table, function, cell (a boxed local).
  Heap objects (strings, tables, functions, cells) are owned by a TLuaHeap and freed together when the session ends:
  there is no collector yet (see CLAUDE.md); a memory limit bounds what a script can allocate. }
{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, Math, lua_fmt;

type
  TKind = (vkNil, vkBool, vkInt, vkFloat, vkStr, vkTable, vkFunc, vkCell, vkThread);

  TValue = record
    K: TKind;
    case Integer of
      0: (I: Int64);
      1: (N: Double);
      2: (P: Pointer);
  end;
  PValue = ^TValue;
  TValArr = array of TValue;

  TLuaHeap = class;

  { Every heap object can say how big it is, mark the objects it refers to, and prepare for being freed. }
  TLObj = class
  public
    Marked: Boolean;
    Pinned: Boolean;          // a root of its own (library tables, constants of the compiled code)
    function ByteSize: Integer; virtual;
    procedure MarkChildren(H: TLuaHeap); virtual;
    procedure Release; virtual;     // called before the object is freed by the collector
    procedure Poison; virtual;      // GC stress mode: make a freed object visibly useless instead of freeing it
  end;

  TLStr = class(TLObj)
  public
    S: RawByteString;
    H: Cardinal;          // hash, 0 = not computed
    function Hash: Cardinal;
    function ByteSize: Integer; override;
    procedure Poison; override;
  end;

  TLCell = class(TLObj)
  public
    V: TValue;
    function ByteSize: Integer; override;
    procedure MarkChildren(H: TLuaHeap); override;
    procedure Poison; override;
  end;

  TLTable = class;

  TLTable = class(TLObj)
  private
    FArr: TValArr;        // values for keys 1..FCount
    FCount: Integer;
    FKeys: TValArr;       // hash part: open addressing, linear probing; nil key = free
    FVals: TValArr;
    FUsed: Integer;       // occupied slots (including those whose value is nil)
    function HashOf(const K: TValue): Cardinal;
    function FindSlot(const K: TValue): Integer;
    procedure Rehash(NewSize: Integer);
    procedure GrowArr;
    procedure Charge(Delta: Int64);
    procedure MigrateFromHash;
  public
    Meta: TLTable;
    Heap: TLuaHeap;       // charged for the memory the table grows by
    FinFlag: Boolean;     // registered for finalization (its metatable had __gc when it was set)
    IsUD: Boolean;        // a userdata: a table that scripts cannot index directly (type() says 'userdata')
    UData: TObject;       // owned by the host side (freed with the table)
    procedure Reset;          // back to an empty plain table (for reuse)
    procedure ClearWeak(WK, WV: Boolean);
    destructor Destroy; override;
    function ByteSize: Integer; override;
    procedure MarkChildren(H: TLuaHeap); override;
    procedure Poison; override;
    function Get(const K: TValue): TValue;
    function GetInt(I: Int64): TValue;
    function GetStr(const S: RawByteString): TValue;
    procedure SetV(const K, V: TValue);   // K must not be nil or NaN (the caller checks)
    procedure SetInt(I: Int64; const V: TValue);
    function Length: Int64;               // a border
    { iteration: Index 0 starts; returns False at the end }
    function Next(var Index: Integer; out K, V: TValue): Boolean;
    function NextAfter(const K: TValue; out NK, NV: TValue; out Found: Boolean): Boolean;
    procedure Insert(Pos: Int64; const V: TValue);
    function Remove(Pos: Int64): TValue;
  end;

  TLuaState = class;
  TLNative = function(L: TLuaState; const Args: TValArr): TValArr;

  TLFunc = class(TLObj)
  public
    Name: string;
    Native: TLNative;     // nil for a Lua closure (TLClosure in lua_interp)
    Vals: TValArr;        // for natives: values bound to this function object (iterators' captured arguments)
    State: TObject;       // for natives: data of this function object (gmatch iterators ...), owned by the function
    destructor Destroy; override;
    function ByteSize: Integer; override;
    procedure MarkChildren(H: TLuaHeap); override;
    procedure Poison; override;
  end;

  { All objects of a session.  Collection is a stop-the-world mark and sweep: the interpreter marks its roots with
    MarkValue/MarkObj, Propagate follows the references, Sweep frees (or, in stress mode, poisons) what is left. }
  TLuaHeap = class
  private
    FObjs: TList;
    FPinned: TList;
    FMarkStack: TList;
    FGraveyard: TList;
    FTabPool, FStrPool: TList;
    FWeak: TList;                  // marked tables with weak parts, cleared after marking
    FFin: TList;                   // tables with a __gc metamethod that have not been finalized yet     // dead tables and strings kept for reuse: the FPC heap is slow for many small objects
  public
    Bytes: Int64;
    MaxBytes: Int64;      // 0 = no limit
    NextGC: Int64;        // collect when Bytes reaches this
    Pinning: Boolean;     // objects added now are pinned
    Stress: Boolean;      // poison instead of free, and keep the dead objects until the end
    Collections: Integer;
    KeyMode, KeyGc: TValue;   // the strings '__mode' and '__gc' (set by the interpreter, pinned)
    ToFinalize: TList;        // unreachable tables found by the last collection whose __gc must be called
    constructor Create;
    destructor Destroy; override;
    procedure Add(O: TLObj; Size: Integer);
    function NewTableObj: TLTable;
    function NewStrObj: TLStr;
    procedure Pin(O: TLObj);
    procedure MarkObj(O: TLObj); inline;
    procedure MarkValue(const V: TValue); inline;
    procedure MarkPinned;
    procedure Propagate;
    procedure Sweep;
    procedure RegisterFinalizer(T: TLTable);
    procedure Resurrect;
    procedure ClearWeak;
    function FinalizerCount: Integer;
    function FinalizerAt(I: Integer): TLTable;
    procedure ForgetAllFinalizers;
  end;

  { the interpreter state a native function sees; implemented in lua_interp }
  TLuaState = class
  public
    Heap: TLuaHeap;
    StringMeta: TLTable;
    function NewStr(const S: RawByteString): TValue; virtual; abstract;
    function NewTable: TLTable; virtual; abstract;
    function Call(const F: TValue; const Args: TValArr): TValArr; virtual; abstract;
    procedure RuntimeError(const Msg: string); virtual; abstract;
    function MetaOf(const V: TValue): TLTable; virtual; abstract;
    function ToStringMeta(const V: TValue): RawByteString; virtual; abstract;
    function FuncLabel(const Fn: string): string; virtual;     // name used in 'bad argument' messages
  end;

const
  NilValue: TValue = (K: vkNil; I: 0);

function MkBool(B: Boolean): TValue; inline;
function MkInt(I: Int64): TValue; inline;
function MkFloat(N: Double): TValue; inline;
function MkTable(T: TLTable): TValue; inline;
function MkFunc(F: TLFunc): TValue; inline;
function MkStrObj(S: TLStr): TValue; inline;
function IsNil(const V: TValue): Boolean; inline;
function Truthy(const V: TValue): Boolean; inline;
function StrOf(const V: TValue): RawByteString; inline;
function TableOf(const V: TValue): TLTable; inline;
function FuncOf(const V: TValue): TLFunc; inline;
function CellOf(const V: TValue): TLCell; inline;
function IsNumber(const V: TValue): Boolean; inline;

function TypeName(const V: TValue): string;
function RawEquals(const A, B: TValue): Boolean;
function FloatToInt(N: Double; out I: Int64): Boolean;       // only when N has an exact integer value
function StrToNumber(const S: RawByteString; out V: TValue): Boolean;
function ToNumber(const V: TValue; out R: TValue): Boolean;   // numbers and numeric strings
function ToInteger(const V: TValue; out I: Int64): Boolean;   // numbers with an integral value, numeric strings too
function ToFloat(const V: TValue; out N: Double): Boolean;
function FormatFloat14(N: Double): string;                    // %.14g
function NumberToStr(const V: TValue): RawByteString;
function FloorD(X: Double): Double;
function CeilD(X: Double): Double;
function LessThanNum(const A, B: TValue): Boolean;            // both numbers
function LessEqNum(const A, B: TValue): Boolean;

implementation

function FloorD(X: Double): Double;
begin
  if IsNan(X) or IsInfinite(X) or (Abs(X) >= 4503599627370496.0) then begin Result := X; Exit; end;
  Result := Int(X);
  if (X < 0) and (Result <> X) then Result := Result - 1;
end;

function CeilD(X: Double): Double;
begin
  if IsNan(X) or IsInfinite(X) or (Abs(X) >= 4503599627370496.0) then begin Result := X; Exit; end;
  Result := Int(X);
  if (X > 0) and (Result <> X) then Result := Result + 1;
end;

function TLuaState.FuncLabel(const Fn: string): string;
begin
  Result := Fn;
end;

{ ---------------- constructors ---------------- }

function MkBool(B: Boolean): TValue;
begin
  Result.K := vkBool;
  Result.I := Ord(B);
end;

function MkInt(I: Int64): TValue;
begin
  Result.K := vkInt;
  Result.I := I;
end;

function MkFloat(N: Double): TValue;
begin
  Result.K := vkFloat;
  Result.N := N;
end;

function MkTable(T: TLTable): TValue;
begin
  Result.K := vkTable;
  Result.P := T;
end;

function MkFunc(F: TLFunc): TValue;
begin
  Result.K := vkFunc;
  Result.P := F;
end;

function MkStrObj(S: TLStr): TValue;
begin
  Result.K := vkStr;
  Result.P := S;
end;

function IsNil(const V: TValue): Boolean;
begin
  Result := V.K = vkNil;
end;

function Truthy(const V: TValue): Boolean;
begin
  Result := not ((V.K = vkNil) or ((V.K = vkBool) and (V.I = 0)));
end;

function StrOf(const V: TValue): RawByteString;
begin
  Result := TLStr(V.P).S;
end;

function TableOf(const V: TValue): TLTable;
begin
  Result := TLTable(V.P);
end;

function FuncOf(const V: TValue): TLFunc;
begin
  Result := TLFunc(V.P);
end;

function CellOf(const V: TValue): TLCell;
begin
  Result := TLCell(V.P);
end;

function IsNumber(const V: TValue): Boolean;
begin
  Result := (V.K = vkInt) or (V.K = vkFloat);
end;

function TypeName(const V: TValue): string;
begin
  case V.K of
    vkNil: Result := 'nil';
    vkBool: Result := 'boolean';
    vkInt, vkFloat: Result := 'number';
    vkStr: Result := 'string';
    vkTable: if TLTable(V.P).IsUD then Result := 'userdata' else Result := 'table';
    vkFunc: Result := 'function';
    vkThread: Result := 'thread';
  else
    Result := 'userdata';
  end;
end;

{ ---------------- numbers ---------------- }

function FloatToInt(N: Double; out I: Int64): Boolean;
begin
  Result := False;
  if IsNan(N) or IsInfinite(N) then Exit;
  if (N >= -9223372036854775808.0) and (N < 9223372036854775808.0) and (Frac(N) = 0) then
  begin
    I := Trunc(N);
    Result := True;
  end;
end;

function IsSpaceCh(C: Char): Boolean; inline;
begin
  Result := C in [' ', #9, #10, #11, #12, #13];
end;

function HexVal(C: Char): Integer;
begin
  case C of
    '0'..'9': Result := Ord(C) - 48;
    'a'..'f': Result := Ord(C) - 87;
    'A'..'F': Result := Ord(C) - 55;
  else
    Result := -1;
  end;
end;

function StrToNumber(const S: RawByteString; out V: TValue): Boolean;
var
  T: string;
  P, L, D: Integer;
  Neg, Any, HasFrac, HasExp: Boolean;
  M: Int64;
  F: Double;
  Code: Integer;
  X: Double;
  E: Integer;
begin
  Result := False;
  L := Length(S);
  P := 1;
  while (P <= L) and IsSpaceCh(S[P]) do Inc(P);
  while (L >= P) and IsSpaceCh(S[L]) do Dec(L);
  if P > L then Exit;
  Neg := False;
  if S[P] = '-' then begin Neg := True; Inc(P); end
  else if S[P] = '+' then Inc(P);
  if P > L then Exit;
  if (S[P] = '0') and (P < L) and (S[P + 1] in ['x', 'X']) then
  begin
    { hexadecimal: integer wraps around; with a point or p-exponent it is a float }
    Inc(P, 2);
    M := 0; F := 0; Any := False; HasFrac := False; HasExp := False; E := 0;
    while (P <= L) and (HexVal(S[P]) >= 0) do
    begin
      M := (M shl 4) or HexVal(S[P]);
      F := F * 16 + HexVal(S[P]);
      Any := True; Inc(P);
    end;
    if (P <= L) and (S[P] = '.') then
    begin
      HasFrac := True; Inc(P);
      while (P <= L) and (HexVal(S[P]) >= 0) do
      begin
        F := F * 16 + HexVal(S[P]); Dec(E, 4);
        Any := True; Inc(P);
      end;
    end;
    if not Any then Exit;
    if (P <= L) and (S[P] in ['p', 'P']) then
    begin
      HasExp := True; Inc(P);
      D := 1;
      if (P <= L) and (S[P] in ['+', '-']) then begin if S[P] = '-' then D := -1; Inc(P); end;
      if (P > L) or not (S[P] in ['0'..'9']) then Exit;
      Code := 0;
      while (P <= L) and (S[P] in ['0'..'9']) do begin Code := Code * 10 + Ord(S[P]) - 48; if Code > 100000 then Code := 100000; Inc(P); end;
      Inc(E, D * Code);
    end;
    if P <= L then Exit;
    if HasFrac or HasExp then
    begin
      X := F * Power(2, E);
      if Neg then X := -X;
      V := MkFloat(X);
    end
    else
    begin
      if Neg then M := -M;
      V := MkInt(M);
    end;
    Result := True;
    Exit;
  end;
  { decimal }
  T := Copy(S, P, L - P + 1);
  if (T = '') or not (T[1] in ['0'..'9', '.']) then Exit;
  Any := False; HasFrac := False; HasExp := False;
  D := 1;
  while (D <= Length(T)) and (T[D] in ['0'..'9']) do begin Any := True; Inc(D); end;
  if (D <= Length(T)) and (T[D] = '.') then
  begin
    HasFrac := True; Inc(D);
    while (D <= Length(T)) and (T[D] in ['0'..'9']) do begin Any := True; Inc(D); end;
  end;
  if not Any then Exit;
  if (D <= Length(T)) and (T[D] in ['e', 'E']) then
  begin
    HasExp := True; Inc(D);
    if (D <= Length(T)) and (T[D] in ['+', '-']) then Inc(D);
    if (D > Length(T)) or not (T[D] in ['0'..'9']) then Exit;
    while (D <= Length(T)) and (T[D] in ['0'..'9']) do Inc(D);
  end;
  if D <= Length(T) then Exit;
  if not (HasFrac or HasExp) then
  begin
    { integer if it fits, otherwise a float }
    Val(T, M, Code);
    if (Code = 0) and ((Length(T) < 19) or (M > 0)) then
    begin
      if Neg then M := -M;
      V := MkInt(M);
      Result := True;
      Exit;
    end;
    if (Code = 0) and Neg and (T = '9223372036854775808') then
    begin
      V := MkInt(Low(Int64));
      Result := True;
      Exit;
    end;
  end;
  Val(T, X, Code);
  if Code <> 0 then Exit;
  if Neg then X := -X;
  V := MkFloat(X);
  Result := True;
end;

function ToNumber(const V: TValue; out R: TValue): Boolean;
begin
  case V.K of
    vkInt, vkFloat: begin R := V; Result := True; end;
    vkStr: Result := StrToNumber(StrOf(V), R);
  else
    Result := False;
  end;
end;

function ToInteger(const V: TValue; out I: Int64): Boolean;
var
  R: TValue;
begin
  Result := False;
  if not ToNumber(V, R) then Exit;
  if R.K = vkInt then begin I := R.I; Result := True; end
  else Result := FloatToInt(R.N, I);
end;

function ToFloat(const V: TValue; out N: Double): Boolean;
var
  R: TValue;
begin
  Result := False;
  if not ToNumber(V, R) then Exit;
  if R.K = vkInt then N := R.I else N := R.N;
  Result := True;
end;

function FormatFloat14(N: Double): string;
begin
  if IsNan(N) then begin if (PInt64(@N)^ < 0) then Result := '-nan' else Result := 'nan'; Exit; end;
  if IsInfinite(N) then begin if N < 0 then Result := '-inf' else Result := 'inf'; Exit; end;
  if PInt64(@N)^ < 0 then Result := '-' + FmtGen(-N, 14, False, False)
  else Result := FmtGen(N, 14, False, False);
end;

function NumberToStr(const V: TValue): RawByteString;
var
  S: string;
  I: Integer;
begin
  if V.K = vkInt then
    Result := IntToStr(V.I)
  else
  begin
    S := FormatFloat14(V.N);
    for I := 1 to Length(S) do
      if not (S[I] in ['0'..'9', '-']) then begin Result := S; Exit; end;
    Result := S + '.0';
  end;
end;

function LessThanNum(const A, B: TValue): Boolean;
begin
  if A.K = vkInt then
  begin
    if B.K = vkInt then Result := A.I < B.I
    else if IsNan(B.N) then Result := False
    else if B.N >= 9223372036854775808.0 then Result := True
    else if B.N > -9223372036854775808.0 then Result := A.I < Trunc(CeilD(B.N)) // A < B  <=>  A < ceil(B)
    else Result := False;
  end
  else
  begin
    if B.K = vkFloat then Result := A.N < B.N
    else if IsNan(A.N) then Result := False
    else if A.N >= 9223372036854775808.0 then Result := False
    else if A.N >= -9223372036854775808.0 then Result := Trunc(FloorD(A.N)) < B.I
    else Result := True;
  end;
end;

function LessEqNum(const A, B: TValue): Boolean;
begin
  if A.K = vkInt then
  begin
    if B.K = vkInt then Result := A.I <= B.I
    else if IsNan(B.N) then Result := False
    else if B.N >= 9223372036854775808.0 then Result := True
    else if B.N >= -9223372036854775808.0 then Result := A.I <= Trunc(FloorD(B.N))
    else Result := False;
  end
  else
  begin
    if B.K = vkFloat then Result := A.N <= B.N
    else if IsNan(A.N) then Result := False
    else if A.N >= 9223372036854775808.0 then Result := False
    else if A.N > -9223372036854775808.0 then Result := Trunc(CeilD(A.N)) <= B.I
    else Result := True;
  end;
end;

function RawEquals(const A, B: TValue): Boolean;
begin
  if A.K <> B.K then
  begin
    if (A.K = vkInt) and (B.K = vkFloat) then Result := A.I = B.N
    else if (A.K = vkFloat) and (B.K = vkInt) then Result := A.N = B.I
    else Result := False;
    Exit;
  end;
  case A.K of
    vkNil: Result := True;
    vkBool, vkInt: Result := A.I = B.I;
    vkFloat: Result := A.N = B.N;
    vkStr: Result := (A.P = B.P) or (TLStr(A.P).S = TLStr(B.P).S);
  else
    Result := A.P = B.P;
  end;
end;

{ ---------------- strings ---------------- }

{ FNV-1a: the multiplication wraps on purpose, so range and overflow checks are off here }
{$PUSH}{$R-}{$Q-}
function TLStr.Hash: Cardinal;
var
  I: Integer;
  X: Cardinal;
begin
  if H = 0 then
  begin
    X := 2166136261;
    for I := 1 to Length(S) do X := (X xor Ord(S[I])) * 16777619;
    if X = 0 then X := 1;
    H := X;
  end;
  Result := H;
end;
{$POP}

{ ---------------- collector support ---------------- }

function TLObj.ByteSize: Integer;
begin
  Result := 32;
end;

procedure TLObj.MarkChildren(H: TLuaHeap);
begin
end;

procedure TLObj.Release;
begin
end;

procedure TLObj.Poison;
begin
end;

function TLStr.ByteSize: Integer;
begin
  Result := 40 + Length(S);
end;

procedure TLStr.Poison;
begin
  S := '<<freed string>>';
  H := 0;
end;

function TLCell.ByteSize: Integer;
begin
  Result := 32;
end;

procedure TLCell.MarkChildren(H: TLuaHeap);
begin
  H.MarkValue(V);
end;

procedure TLCell.Poison;
begin
  V.K := vkNil;
end;

function TLTable.ByteSize: Integer;
begin
  Result := 96 + 16 * System.Length(FArr) + 32 * System.Length(FKeys);
end;

procedure TLTable.MarkChildren(H: TLuaHeap);
var
  I: Integer;
  M: TValue;
  WK, WV: Boolean;
begin
  WK := False; WV := False;
  if Meta <> nil then
  begin
    H.MarkObj(Meta);
    M := Meta.Get(H.KeyMode);
    if M.K = vkStr then
    begin
      WK := Pos('k', TLStr(M.P).S) > 0;
      WV := Pos('v', TLStr(M.P).S) > 0;
    end;
  end;
  if WK or WV then H.FWeak.Add(Self);
  { a weak reference does not keep a collectable value alive; strings are values and are always kept }
  for I := 0 to FCount - 1 do
    if not WV or (FArr[I].K = vkStr) then H.MarkValue(FArr[I]);
  { keys of emptied slots stay in the table as tombstones and are still compared, so they must stay alive too }
  for I := 0 to System.Length(FKeys) - 1 do
    if FKeys[I].K <> vkNil then
    begin
      if not WK or (FKeys[I].K = vkStr) then H.MarkValue(FKeys[I]);
      if not WV or (FVals[I].K = vkStr) then H.MarkValue(FVals[I]);
    end;
end;

function IsDead(const V: TValue): Boolean;
begin
  Result := (V.K in [vkTable, vkFunc, vkCell, vkThread]) and (V.P <> nil) and not TLObj(V.P).Marked;
end;

procedure TLTable.ClearWeak(WK, WV: Boolean);
var
  I: Integer;
begin
  if WV then
    for I := FCount downto 1 do
      if I <= FCount then
        if IsDead(FArr[I - 1]) then SetInt(I, NilValue);
  for I := 0 to System.Length(FKeys) - 1 do
    if (FKeys[I].K <> vkNil) and (FVals[I].K <> vkNil) then
    begin
      if WK and IsDead(FKeys[I]) then
      begin
        FVals[I] := NilValue;
        FKeys[I] := MkBool(True);        // a dead key must not be dereferenced again: an empty slot with a harmless key
      end
      else if WV and IsDead(FVals[I]) then FVals[I] := NilValue;
    end;
end;

procedure TLTable.Poison;
begin
  SetLength(FArr, 0);
  SetLength(FKeys, 0);
  SetLength(FVals, 0);
  FCount := 0;
  FUsed := 0;
  Meta := nil;
end;

function TLFunc.ByteSize: Integer;
begin
  Result := 64 + 16 * System.Length(Vals);
end;

procedure TLFunc.MarkChildren(H: TLuaHeap);
var
  I: Integer;
begin
  for I := 0 to System.Length(Vals) - 1 do H.MarkValue(Vals[I]);
end;

procedure TLFunc.Poison;
begin
  SetLength(Vals, 0);
end;

{ ---------------- tables ---------------- }

destructor TLTable.Destroy;
begin
  UData.Free;
  inherited Destroy;
end;

destructor TLFunc.Destroy;
begin
  State.Free;
  inherited Destroy;
end;

function TLTable.HashOf(const K: TValue): Cardinal;
var
  X: QWord;
begin
  case K.K of
    vkStr: Result := TLStr(K.P).Hash;
    vkBool, vkInt:
      begin
        X := QWord(K.I) * QWord($9E3779B97F4A7C15);
        Result := Cardinal(X shr 32);
      end;
    vkFloat:
      begin
        X := QWord(PInt64(@K.N)^) * QWord($9E3779B97F4A7C15);
        Result := Cardinal(X shr 32);
      end;
  else
    X := QWord(PtrUInt(K.P)) * QWord($9E3779B97F4A7C15);
    Result := Cardinal(X shr 32);
  end;
end;

function TLTable.FindSlot(const K: TValue): Integer;
var
  M: Cardinal;
  I: Cardinal;
begin
  Result := -1;
  if System.Length(FKeys) = 0 then Exit;
  M := System.Length(FKeys) - 1;
  I := HashOf(K) and M;
  while FKeys[I].K <> vkNil do
  begin
    if RawEquals(FKeys[I], K) and ((FKeys[I].K = K.K) or (K.K <> vkFloat)) then
    begin
      Result := I;
      Exit;
    end;
    I := (I + 1) and M;
  end;
end;

procedure TLTable.Charge(Delta: Int64);
begin
  if Heap <> nil then Inc(Heap.Bytes, Delta);
end;

procedure TLTable.GrowArr;
begin
  Charge(16 * (FCount + 4));
  SetLength(FArr, FCount * 2 + 4);
end;

procedure TLTable.Rehash(NewSize: Integer);
var
  OK, OV: TValArr;
  I: Integer;
  M, J: Cardinal;
begin
  Charge(32 * (Int64(NewSize) - System.Length(FKeys)));
  OK := FKeys; OV := FVals;
  SetLength(FKeys, 0); SetLength(FVals, 0);
  SetLength(FKeys, NewSize); SetLength(FVals, NewSize);
  FUsed := 0;
  M := NewSize - 1;
  for I := 0 to System.Length(OK) - 1 do
    if (OK[I].K <> vkNil) and (OV[I].K <> vkNil) then
    begin
      J := HashOf(OK[I]) and M;
      while FKeys[J].K <> vkNil do J := (J + 1) and M;
      FKeys[J] := OK[I];
      FVals[J] := OV[I];
      Inc(FUsed);
    end;
end;

function TLTable.GetInt(I: Int64): TValue;
var
  K: TValue;
  S: Integer;
begin
  if (I >= 1) and (I <= FCount) then begin Result := FArr[I - 1]; Exit; end;
  if FUsed = 0 then begin Result := NilValue; Exit; end;
  K := MkInt(I);
  S := FindSlot(K);
  if S >= 0 then Result := FVals[S] else Result := NilValue;
end;

function TLTable.Get(const K: TValue): TValue;
var
  S: Integer;
  I: Int64;
begin
  case K.K of
    vkNil: begin Result := NilValue; Exit; end;
    vkInt: begin Result := GetInt(K.I); Exit; end;
    vkFloat:
      if FloatToInt(K.N, I) then begin Result := GetInt(I); Exit; end;
  end;
  S := FindSlot(K);
  if S >= 0 then Result := FVals[S] else Result := NilValue;
end;

function TLTable.GetStr(const S: RawByteString): TValue;
var
  T: TLStr;
  K: TValue;
begin
  T := TLStr.Create;
  try
    T.S := S;
    K := MkStrObj(T);
    Result := Get(K);
  finally
    T.Free;
  end;
end;

procedure TLTable.MigrateFromHash;
var
  S: Integer;
  K: TValue;
begin
  { after the array part grew, pull following integer keys out of the hash part }
  while FUsed > 0 do
  begin
    K := MkInt(FCount + 1);
    S := FindSlot(K);
    if (S < 0) or (FVals[S].K = vkNil) then Break;
    if FCount = System.Length(FArr) then GrowArr;
    FArr[FCount] := FVals[S];
    Inc(FCount);
    FVals[S] := NilValue;     // leave the key as a tombstone
  end;
end;

procedure TLTable.SetInt(I: Int64; const V: TValue);
var
  K: TValue;
  S: Integer;
begin
  if (I >= 1) and (I <= FCount) then
  begin
    FArr[I - 1] := V;
    if (V.K = vkNil) and (I = FCount) then
    begin
      Dec(FCount);
      while (FCount > 0) and (FArr[FCount - 1].K = vkNil) do Dec(FCount);
    end;
    Exit;
  end;
  if (I = FCount + 1) and (V.K <> vkNil) then
  begin
    if FCount = System.Length(FArr) then GrowArr;
    FArr[FCount] := V;
    Inc(FCount);
    if FUsed > 0 then
    begin
      { a stale hash entry for this key must not shadow the array slot }
      S := FindSlot(MkInt(I));
      if S >= 0 then FVals[S] := NilValue;
      MigrateFromHash;
    end;
    Exit;
  end;
  K := MkInt(I);
  SetV(K, V);
end;

procedure TLTable.SetV(const K, V: TValue);
var
  S: Integer;
  I: Int64;
  KK: TValue;
  M, J: Cardinal;
begin
  KK := K;
  if K.K = vkFloat then
  begin
    if FloatToInt(K.N, I) then KK := MkInt(I);
  end;
  if KK.K = vkInt then
  begin
    if (KK.I >= 1) and ((KK.I <= FCount) or ((KK.I = FCount + 1) and (V.K <> vkNil))) then begin SetInt(KK.I, V); Exit; end;
  end;
  S := FindSlot(KK);
  if S >= 0 then begin FVals[S] := V; Exit; end;
  if V.K = vkNil then Exit;
  if (System.Length(FKeys) = 0) or ((FUsed + 1) * 4 > System.Length(FKeys) * 3) then
  begin
    { grow (live entries only) }
    J := 0;
    for S := 0 to System.Length(FKeys) - 1 do
      if (FKeys[S].K <> vkNil) and (FVals[S].K <> vkNil) then Inc(J);
    if System.Length(FKeys) = 0 then Rehash(4)
    else if (J + 1) * 2 > System.Length(FKeys) then Rehash(System.Length(FKeys) * 2)
    else Rehash(System.Length(FKeys));
  end;
  M := System.Length(FKeys) - 1;
  J := HashOf(KK) and M;
  while FKeys[J].K <> vkNil do J := (J + 1) and M;
  FKeys[J] := KK;
  FVals[J] := V;
  Inc(FUsed);
end;

function TLTable.Length: Int64;
var
  N: Int64;
begin
  if FCount > 0 then begin Result := FCount; Exit; end;
  if FUsed = 0 then begin Result := 0; Exit; end;
  N := 0;
  while GetInt(N + 1).K <> vkNil do Inc(N);
  Result := N;
end;

function TLTable.Next(var Index: Integer; out K, V: TValue): Boolean;
var
  I: Integer;
begin
  { Index: 0..FCount-1 is the array part, then FCount+j the hash slot j }
  I := Index;
  while I < FCount do
  begin
    if FArr[I].K <> vkNil then
    begin
      K := MkInt(I + 1); V := FArr[I]; Index := I + 1; Result := True; Exit;
    end;
    Inc(I);
  end;
  I := I - FCount;
  while I < System.Length(FKeys) do
  begin
    if (FKeys[I].K <> vkNil) and (FVals[I].K <> vkNil) then
    begin
      K := FKeys[I]; V := FVals[I]; Index := FCount + I + 1; Result := True; Exit;
    end;
    Inc(I);
  end;
  Index := FCount + I;
  Result := False;
end;

function TLTable.NextAfter(const K: TValue; out NK, NV: TValue; out Found: Boolean): Boolean;
var
  Idx: Integer;
  I: Int64;
  S: Integer;
begin
  { the key after K in traversal order; Found is False when K is not a key of the table }
  Found := True;
  if K.K = vkNil then Idx := 0
  else
  begin
    I := 0;
    if (K.K = vkInt) then I := K.I
    else if (K.K = vkFloat) and not FloatToInt(K.N, I) then I := 0;
    if (I >= 1) and (I <= FCount) then Idx := I
    else
    begin
      S := FindSlot(K);
      if S < 0 then begin Found := False; Result := False; Exit; end;
      Idx := FCount + S + 1;
    end;
  end;
  Result := Next(Idx, NK, NV);
end;

procedure TLTable.Insert(Pos: Int64; const V: TValue);
var
  N, I: Int64;
begin
  N := Length;
  if N = FCount then
  begin
    { fast path: everything is in the array part }
    if FCount = System.Length(FArr) then GrowArr;
    for I := FCount downto Pos do FArr[I] := FArr[I - 1];
    FArr[Pos - 1] := V;
    Inc(FCount);
    Exit;
  end;
  for I := N downto Pos do SetInt(I + 1, GetInt(I));
  SetInt(Pos, V);
end;

function TLTable.Remove(Pos: Int64): TValue;
var
  N, I: Int64;
begin
  N := Length;
  Result := GetInt(Pos);
  if N = FCount then
  begin
    for I := Pos to N - 1 do FArr[I - 1] := FArr[I];
    FArr[N - 1] := NilValue;
    Dec(FCount);
    Exit;
  end;
  for I := Pos to N - 1 do SetInt(I, GetInt(I + 1));
  SetInt(N, NilValue);
end;

{ ---------------- heap ---------------- }

constructor TLuaHeap.Create;
begin
  inherited Create;
  FObjs := TList.Create;
  FPinned := TList.Create;
  FMarkStack := TList.Create;
  FGraveyard := TList.Create;
  FTabPool := TList.Create;
  FWeak := TList.Create;
  FFin := TList.Create;
  ToFinalize := TList.Create;
  FStrPool := TList.Create;
  NextGC := 4 * 1024 * 1024;
end;

destructor TLuaHeap.Destroy;
var
  I: Integer;
begin
  for I := 0 to FObjs.Count - 1 do TLObj(FObjs[I]).Release;
  for I := 0 to FObjs.Count - 1 do TObject(FObjs[I]).Free;
  for I := 0 to FGraveyard.Count - 1 do TObject(FGraveyard[I]).Free;
  for I := 0 to FTabPool.Count - 1 do TObject(FTabPool[I]).Free;
  for I := 0 to FStrPool.Count - 1 do TObject(FStrPool[I]).Free;
  FTabPool.Free;
  FWeak.Free;
  FFin.Free;
  ToFinalize.Free;
  FStrPool.Free;
  FObjs.Free;
  FPinned.Free;
  FMarkStack.Free;
  FGraveyard.Free;
  inherited Destroy;
end;

procedure TLuaHeap.Add(O: TLObj; Size: Integer);
begin
  FObjs.Add(O);
  Inc(Bytes, Size);
  if Pinning then Pin(O);
end;

function TLuaHeap.NewTableObj: TLTable;
begin
  if FTabPool.Count > 0 then
  begin
    Result := TLTable(FTabPool[FTabPool.Count - 1]);
    FTabPool.Count := FTabPool.Count - 1;
  end
  else Result := TLTable.Create;
  Result.Heap := Self;
end;

function TLuaHeap.NewStrObj: TLStr;
begin
  if FStrPool.Count > 0 then
  begin
    Result := TLStr(FStrPool[FStrPool.Count - 1]);
    FStrPool.Count := FStrPool.Count - 1;
  end
  else Result := TLStr.Create;
end;

procedure TLTable.Reset;
begin
  Meta := nil;
  UData := nil;
  IsUD := False;
  FinFlag := False;
  FCount := 0;
  FUsed := 0;
  if System.Length(FArr) > 64 then SetLength(FArr, 0);
  if System.Length(FKeys) > 64 then begin SetLength(FKeys, 0); SetLength(FVals, 0); end
  else if System.Length(FKeys) > 0 then
  begin
    FillChar(FKeys[0], System.Length(FKeys) * SizeOf(TValue), 0);     // vkNil = 0
    FillChar(FVals[0], System.Length(FVals) * SizeOf(TValue), 0);
  end;
end;

procedure TLuaHeap.RegisterFinalizer(T: TLTable);
begin
  if not T.FinFlag then
  begin
    T.FinFlag := True;
    FFin.Add(T);
  end;
end;

function TLuaHeap.FinalizerCount: Integer;
begin
  Result := FFin.Count;
end;

function TLuaHeap.FinalizerAt(I: Integer): TLTable;
begin
  Result := TLTable(FFin[I]);
end;

procedure TLuaHeap.ForgetAllFinalizers;
begin
  FFin.Clear;
end;

{ Unreachable tables that still have to be finalized are brought back to life (with everything they refer to) for the call. }
procedure TLuaHeap.Resurrect;
var
  I, N: Integer;
  T: TLTable;
begin
  Propagate;
  N := 0;
  for I := 0 to FFin.Count - 1 do
  begin
    T := TLTable(FFin[I]);
    if T.Marked then begin FFin[N] := T; Inc(N); end
    else
    begin
      T.FinFlag := False;
      ToFinalize.Add(T);
      MarkObj(T);
    end;
  end;
  FFin.Count := N;
  Propagate;
end;

procedure TLuaHeap.ClearWeak;
var
  I: Integer;
  T: TLTable;
  M: TValue;
  WK, WV: Boolean;
begin
  for I := 0 to FWeak.Count - 1 do
  begin
    T := TLTable(FWeak[I]);
    WK := False; WV := False;
    if T.Meta <> nil then
    begin
      M := T.Meta.Get(KeyMode);
      if M.K = vkStr then begin WK := Pos('k', TLStr(M.P).S) > 0; WV := Pos('v', TLStr(M.P).S) > 0; end;
    end;
    T.ClearWeak(WK, WV);
  end;
  FWeak.Clear;
end;

procedure TLuaHeap.Pin(O: TLObj);
begin
  if not O.Pinned then
  begin
    O.Pinned := True;
    FPinned.Add(O);
  end;
end;

procedure TLuaHeap.MarkObj(O: TLObj);
begin
  if not O.Marked then
  begin
    O.Marked := True;
    FMarkStack.Add(O);
  end;
end;

procedure TLuaHeap.MarkValue(const V: TValue);
begin
  if V.K >= vkStr then
    if V.P <> nil then MarkObj(TLObj(V.P));
end;

procedure TLuaHeap.MarkPinned;
var
  I: Integer;
begin
  for I := 0 to FPinned.Count - 1 do MarkObj(TLObj(FPinned[I]));
end;

procedure TLuaHeap.Propagate;
var
  O: TLObj;
begin
  while FMarkStack.Count > 0 do
  begin
    O := TLObj(FMarkStack[FMarkStack.Count - 1]);
    FMarkStack.Delete(FMarkStack.Count - 1);
    O.MarkChildren(Self);
  end;
end;

procedure TLuaHeap.Sweep;
var
  I, N: Integer;
  O: TLObj;
  Live: Int64;
begin
  N := 0;
  Live := 0;
  for I := 0 to FObjs.Count - 1 do
  begin
    O := TLObj(FObjs[I]);
    if O.Marked then
    begin
      O.Marked := False;
      Inc(Live, O.ByteSize);
      FObjs[N] := O;
      Inc(N);
    end
    else
    begin
      O.Release;
      if Stress then begin O.Poison; FGraveyard.Add(O); end
      else if (O.ClassType = TLTable) and not TLTable(O).IsUD and (FTabPool.Count < 16384) then
      begin
        TLTable(O).Reset;
        O.Pinned := False;
        FTabPool.Add(O);
      end
      else if (O.ClassType = TLStr) and (FStrPool.Count < 16384) then
      begin
        TLStr(O).S := '';
        TLStr(O).H := 0;
        O.Pinned := False;
        FStrPool.Add(O);
      end
      else O.Free;
    end;
  end;
  FObjs.Count := N;
  Bytes := Live;
  Inc(Collections);
end;

end.
