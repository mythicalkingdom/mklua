{ SPDX-License-Identifier: GPL-3.0-or-later }
unit lua_interp;
{ The executable tree and the interpreter state.

  The parser (lua_parser) builds TExpr/TStmt nodes directly, resolving names to local slots, upvalue indexes or globals.
  A call creates a TFrame (slots + varargs); locals that an inner function captures are boxed in a TLCell (decided at
  parse time through TVarInfo.Captured, so a fresh cell is made every time the declaration runs, as in Lua).

  Everything that can fail raises ELuaError (catchable by pcall) or one of the harness exceptions EMKLimit / EMKBreak /
  EMKHalt (never caught by pcall). }
{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, Math, lua_value, lua_defs, lua_harness, MKPlat;

type
  ELuaError = class(Exception)
  public
    Value: TValue;
    Traceback: string;
  end;

  TLuaLimits = record
    MaxSteps: Int64;        // statements/calls/loop iterations ticked; 0 = no limit
    MaxTimeMs: Int64;       // run time not counting the wait for input; 0 = no limit
    MaxOutput: Int64;       // characters written; 0 = no limit
    MaxDepth: Integer;      // nested calls (a Lua error "stack overflow", catchable)
    MaxBytes: Int64;        // heap allocated by the script; 0 = no limit
    MaxCoDepth: Integer;    // nested calls inside one coroutine (its thread has a small stack); 0 = default 400
    MaxFileBytes: Int64;    // size of a file a script writes (io), also the largest it may open; 0 = no limit
    MaxOpenFiles: Integer;  // files open at once (io.open, io.lines); 0 = no limit
  end;

  TLuaInterp = class;
  TFrame = class;
  TFuncProto = class;

  TSig = (sgNone, sgBreak, sgReturn, sgGoto);

  TVarInfo = class
  public
    Name: string;
    Slot: Integer;
    Captured: Boolean;
    IsConst: Boolean;
    IsClose: Boolean;
    constructor Create;
  end;

  TExpr = class
  public
    Line: Integer;
    constructor Create;
    function Eval(F: TFrame): TValue; virtual; abstract;
    function IsMulti: Boolean; virtual;
    function EvalMulti(F: TFrame): TValArr; virtual;
    function Describe: string; virtual;       // "local 'x'", "global 'f'", ... for error messages
  end;
  TExprList = array of TExpr;

  TStmt = class
  public
    Line: Integer;
    constructor Create;
    function Exec(F: TFrame): TSig; virtual; abstract;
  end;
  TStmtList = array of TStmt;

  TUpDesc = record
    FromParentLocal: Boolean;
    Idx: Integer;           // slot in the parent frame or index in the parent's upvalues
    Name: string;
  end;

  TFuncProto = class
  public
    Name: string;
    Chunk: string;
    Line: Integer;
    Params: array of TVarInfo;
    IsVararg: Boolean;
    NSlots: Integer;
    Body: TStmt;
    Ups: array of TUpDesc;
    constructor Create;
  end;

  TLClosure = class(TLFunc)
  public
    Proto: TFuncProto;
    Ups: array of TLCell;
    function ByteSize: Integer; override;
    procedure MarkChildren(H: TLuaHeap); override;
    procedure Poison; override;
  end;

  TFrame = class
  public
    I: TLuaInterp;
    Slots: TValArr;
    NSlots: Integer;          // the slots in use (Slots may be longer when the frame is reused)
    Varargs: TValArr;
    Cl: TLClosure;
    Ret: TValArr;
    RetSingle: Boolean;       // the function returned exactly one value, kept in RetV (no array)
    RetV: TValue;
    RootMark: Integer;        // RootTop when the frame was entered
    Prev: TFrame;             // the frame of the caller: the frames of a flow of control form a chain the collector walks
  end;

  TCallInfo = record
    Proto: TFuncProto;      // the function running at this level (Proto.Chunk, Proto.Name)
    CallLine: Integer;      // line in the caller where this call was made
  end;

  TLuaInterp = class(TLuaState)
  public
    Term: TMKTerm;
    Files: TMKFiles;
    Limits: TLuaLimits;
    Globals: TLTable;
    Ticks: Int64;
    CurLine: Integer;
    CurProto: TFuncProto;       // the function running now (unmanaged pointer: cheap to save and restore per call)
    FramePool: array of TFrame; // finished frames, reused by CallClosure
    PoolTop: Integer;
    Depth: Integer;
    DepthLimit: Integer;        // MaxDepth for the main thread, the coroutine limit inside a coroutine
    CallStack: array of TCallInfo;
    GotoLabel: string;
    BreakFlag: Integer;         // set from another thread by RequestBreak
    StartMs: Int64;
    WaitMs: Int64;              // time spent waiting for input
    OutChars: Int64;
    OutCol: Integer;
    CurNative: TLFunc;          // the native function being entered (its State)
    NextFn: TLFunc;             // the 'next' function, recognised by generic for
    Params: TStringList;
    Pool: TList;                // syntax tree objects, freed with the interpreter
    Interned: TStringList;      // string constants of compiled code, one object per distinct text (pointer-equal keys hit fast)
    CurFrame: TFrame;           // innermost active frame of the running flow of control (main flow or coroutine)
    Roots: TValArr;             // values the native Pascal code holds while it evaluates (see PushRoot)
    RootTop: Integer;
    GCHook: procedure(L: TLuaInterp);   // marks the roots that belong to other flows (coroutines)
    GCCount: Integer;
    Finalizing: Boolean;
    OnYield: TThreadMethod;     // called every few thousand steps (and while a script waits), on the thread that runs the script
    IoErrno: Integer;           // the errno of the last failed file write (9 bad descriptor, 27 file too large)
    ScreenW, ScreenH: Integer;  // reported by term.size (the harness has no way to ask)
    CoState: TObject;           // coroutine bookkeeping of lua_co (the running coroutine, all coroutines)
    OnShutdown: procedure(L: TLuaInterp);
    FileMeta: TLTable;          // metatable of file handles (io library)
    OpenFiles: TList;           // the TLFile objects of open handles (io library)
    RandState: array[0..3] of QWord;
    constructor Create(ATerm: TMKTerm; AFiles: TMKFiles);
    destructor Destroy; override;
    function NewStr(const S: RawByteString): TValue; override;
    function NewTable: TLTable; override;
    function NewNative(const Name: string; Fn: TLNative): TLFunc;
    procedure SetField(T: TLTable; const Name: string; const V: TValue);
    function GetField(T: TLTable; const Name: string): TValue;
    procedure Reg(T: TLTable; const Name: string; Fn: TLNative);
    function Call(const F: TValue; const Args: TValArr): TValArr; override;
    procedure RuntimeError(const Msg: string); override;
    procedure ThrowValue(const V: TValue);
    function MetaOf(const V: TValue): TLTable; override;
    function MetaField(const V: TValue; const Name: string): TValue;
    function ToStringMeta(const V: TValue): RawByteString; override;
    function FuncLabel(const Fn: string): string; override;
    function Where(Level: Integer): string;
    function HardLimit: Int64;
    { operations }
    function Index(const O, K: TValue; Node: TExpr = nil): TValue;
    procedure SetIndex(const O, K, V: TValue; Node: TExpr = nil);
    function Arith(Op: Integer; const A, B: TValue; NA: TExpr = nil; NB: TExpr = nil): TValue;
    function Concat(const A, B: TValue; NA: TExpr = nil; NB: TExpr = nil): TValue;
    function ValuesEqual(const A, B: TValue): Boolean;
    function LessThan(const A, B: TValue): Boolean;
    function LessEqual(const A, B: TValue): Boolean;
    function Len(const V: TValue; Node: TExpr = nil): TValue;
    function GetCurChunk: string;
    property CurChunk: string read GetCurChunk;
    procedure Unwind(SaveFrame: TFrame; SaveDepth, SaveRoot: Integer; SaveProto: TFuncProto);
    procedure ReleaseFrame(F: TFrame);
    function AcquireFrame(Cl: TLClosure): TFrame;
    function RunFrame(F: TFrame): TSig;
    procedure Tick; inline;
    procedure PushRoot(const V: TValue); inline;
    procedure PushRoots(const A: TValArr);
    procedure CollectGarbage;
    procedure RunFinalizers;
    procedure CloseState;
    procedure NoteMetatable(T: TLTable);
    procedure MarkFlow(AFrame: TFrame; const ARoots: TValArr; ATop: Integer);
    procedure SetGCStress(On: Boolean);
    procedure CheckLimits;
    procedure Out(const S: RawByteString);
    function ReadLine(out Line: RawByteString): Boolean;
    procedure RequestBreak;
    { loading }
    function CallClosure(Cl: TLClosure; const Args: TValArr): TValArr;
    function Describe(const V: TValue; Node: TExpr): string;
  end;

const
  OpAdd = 0; OpSub = 1; OpMul = 2; OpDiv = 3; OpIDiv = 4; OpMod = 5; OpPow = 6;
  OpBand = 7; OpBor = 8; OpBxor = 9; OpShl = 10; OpShr = 11;
  OpConcat = 12; OpEq = 13; OpNe = 14; OpLt = 15; OpLe = 16; OpGt = 17; OpGe = 18;
  OpNeg = 19; OpNot = 20; OpLen = 21; OpBnot = 22;
  OpAnd = 23; OpOr = 24;

type
  { ---- expression nodes ---- }
  TConstExpr = class(TExpr)
  public
    V: TValue;
    function Eval(F: TFrame): TValue; override;
  end;

  TLocalExpr = class(TExpr)
  public
    Info: TVarInfo;
    function Eval(F: TFrame): TValue; override;
    function Describe: string; override;
  end;

  TUpExpr = class(TExpr)
  public
    Idx: Integer;
    Name: string;
    function Eval(F: TFrame): TValue; override;
    function Describe: string; override;
  end;

  TGlobalExpr = class(TExpr)
  public
    Key: TValue;           // a string value owned by the heap
    Name: string;
    function Eval(F: TFrame): TValue; override;
    function Describe: string; override;
  end;

  TIndexExpr = class(TExpr)
  public
    Obj, Key: TExpr;
    IsEnvField: Boolean;      // a global name read through a visible _ENV
    function Eval(F: TFrame): TValue; override;
    function Describe: string; override;
  end;

  TVarargExpr = class(TExpr)
  public
    function Eval(F: TFrame): TValue; override;
    function IsMulti: Boolean; override;
    function EvalMulti(F: TFrame): TValArr; override;
  end;

  TParenExpr = class(TExpr)
  public
    E: TExpr;
    function Eval(F: TFrame): TValue; override;
  end;

  TCallExpr = class(TExpr)
  public
    Fn: TExpr;
    Args: TExprList;
    MethName: TValue;      // for obj:name(...) the name, Fn is the object
    IsMethod: Boolean;
    FastState: Byte;       // 0 unknown, 1 the fast path may apply, 2 never
    function Eval(F: TFrame): TValue; override;
    function EvalFast(F: TFrame; Cl: TLClosure; HasSelf: Boolean; const SelfV: TValue): TValue;
    function EvalMultiWith(F: TFrame; const FV0, O0: TValue; Have: Boolean): TValArr;
    function IsMulti: Boolean; override;
    function EvalMulti(F: TFrame): TValArr; override;
    function Describe: string; override;
  end;

  { the bare name _ENV when no local of that name is visible: the table of globals }
  TGlobalsExpr = class(TExpr)
  public
    function Eval(F: TFrame): TValue; override;
  end;

  TFuncExpr = class(TExpr)
  public
    Proto: TFuncProto;
    function Eval(F: TFrame): TValue; override;
  end;

  TBinExpr = class(TExpr)
  public
    Op: Integer;
    L, R: TExpr;
    function Eval(F: TFrame): TValue; override;
  end;

  TLogicExpr = class(TExpr)
  public
    IsAnd: Boolean;
    L, R: TExpr;
    function Eval(F: TFrame): TValue; override;
  end;

  TUnExpr = class(TExpr)
  public
    Op: Integer;
    E: TExpr;
    function Eval(F: TFrame): TValue; override;
  end;

  TTableItem = record
    Key, Val: TExpr;      // Key = nil for positional
  end;

  TTableExpr = class(TExpr)
  public
    Items: array of TTableItem;
    function Eval(F: TFrame): TValue; override;
  end;

  { ---- statements ---- }
  TBlockStmt = class(TStmt)
  public
    Stmts: TStmtList;
    LabelNames: array of string;
    LabelPos: array of Integer;
    ClearLo, ClearHi: Integer;     // slots of the locals of a do-block: cleared on exit so the collector does not see dead locals
    function Exec(F: TFrame): TSig; override;
    function ExecBody(F: TFrame): TSig;
  end;

  TExprStmt = class(TStmt)
  public
    E: TExpr;
    function Exec(F: TFrame): TSig; override;
  end;

  TLocalStmt = class(TStmt)
  public
    Vars: array of TVarInfo;
    Exprs: TExprList;
    CloseVar: TVarInfo;       // the <close> variable, if any
    function Exec(F: TFrame): TSig; override;
    function ExecGeneral(F: TFrame): TSig;
  end;

  { local x <close> = ...; the rest of the block runs inside, then x's __close metamethod }
  TCloseStmt = class(TStmt)
  public
    Decl: TLocalStmt;
    Rest: TBlockStmt;
    function Exec(F: TFrame): TSig; override;
  end;

  TLocalFuncStmt = class(TStmt)
  public
    Info: TVarInfo;
    Fn: TFuncExpr;
    function Exec(F: TFrame): TSig; override;
  end;

  TAssignStmt = class(TStmt)
  public
    Targets: TExprList;
    Exprs: TExprList;
    Mode: Byte;            // 0 unknown, 1 one local, 2 one upvalue, 3 anything else, 4 one table element
    procedure Store(F: TFrame; T: TExpr; const V: TValue; const O, K: TValue);
    function Exec(F: TFrame): TSig; override;
    function ExecGeneral(F: TFrame): TSig;
    function ExecIndex(F: TFrame): TSig;
  end;

  TIfStmt = class(TStmt)
  public
    Conds: TExprList;
    Blocks: TStmtList;
    ElseBlock: TStmt;
    function Exec(F: TFrame): TSig; override;
  end;

  TWhileStmt = class(TStmt)
  public
    Cond: TExpr;
    Body: TStmt;
    function Exec(F: TFrame): TSig; override;
  end;

  TRepeatStmt = class(TStmt)
  public
    Cond: TExpr;
    Body: TStmt;
    function Exec(F: TFrame): TSig; override;
  end;

  TNumForStmt = class(TStmt)
  public
    Var_: TVarInfo;
    Start, Stop, Step: TExpr;
    Body: TStmt;
    function Exec(F: TFrame): TSig; override;
  end;

  TGenForStmt = class(TStmt)
  public
    Vars: array of TVarInfo;
    Exprs: TExprList;
    Body: TStmt;
    function Exec(F: TFrame): TSig; override;
  end;

  TReturnStmt = class(TStmt)
  public
    Exprs: TExprList;
    function Exec(F: TFrame): TSig; override;
  end;

  TBreakStmt = class(TStmt)
  public
    function Exec(F: TFrame): TSig; override;
  end;

  TGotoStmt = class(TStmt)
  public
    LabelName: string;
    function Exec(F: TFrame): TSig; override;
  end;

threadvar
  CurPool: TList;           // where the constructors of tree objects register themselves while compiling

function EvalList(F: TFrame; const Exprs: TExprList): TValArr;
procedure SetVar(F: TFrame; Info: TVarInfo; const V: TValue); inline;
function StrCompare(const A, B: RawByteString): Integer;

implementation

{$IFDEF UNIX}{$linklib m}{$ENDIF}
function c_fmod(X, Y: Double): Double; cdecl; external {$IFDEF UNIX}'m'{$ELSE}'msvcrt'{$ENDIF} name 'fmod';

function StrCompare(const A, B: RawByteString): Integer;
var
  N: Integer;
begin
  N := Length(A);
  if Length(B) < N then N := Length(B);
  Result := 0;
  if N > 0 then Result := CompareByte(A[1], B[1], N);
  if Result = 0 then Result := Length(A) - Length(B);
end;

constructor TVarInfo.Create;
begin
  inherited Create;
  if CurPool <> nil then CurPool.Add(Self);
end;

constructor TExpr.Create;
begin
  inherited Create;
  if CurPool <> nil then CurPool.Add(Self);
end;

constructor TStmt.Create;
begin
  inherited Create;
  if CurPool <> nil then CurPool.Add(Self);
end;

constructor TFuncProto.Create;
begin
  inherited Create;
  if CurPool <> nil then CurPool.Add(Self);
end;

function TLClosure.ByteSize: Integer;
begin
  Result := 72 + 8 * Length(Ups);
end;

procedure TLClosure.MarkChildren(H: TLuaHeap);
var
  I: Integer;
begin
  for I := 0 to High(Ups) do
    if Ups[I] <> nil then H.MarkObj(Ups[I]);
end;

procedure TLClosure.Poison;
begin
  SetLength(Ups, 0);
  Proto := nil;
end;

{ ---------------- interpreter state ---------------- }

constructor TLuaInterp.Create(ATerm: TMKTerm; AFiles: TMKFiles);
begin
  inherited Create;
  Term := ATerm;
  Files := AFiles;
  ScreenW := 80;
  ScreenH := 25;
  Heap := TLuaHeap.Create;
  Heap.Pinning := True;
  Heap.KeyMode := NewStr('__mode');
  Heap.KeyGc := NewStr('__gc');
  Heap.Pinning := False;
  Globals := NewTable;
  StringMeta := nil;
  Limits.MaxDepth := 200;
  DepthLimit := 200;
  Params := TStringList.Create;
  Pool := TList.Create;
  CurProto := nil;
  RandState[0] := 88172645463325252; RandState[1] := 1234567891011; RandState[2] := 362436069; RandState[3] := 521288629;
  SetLength(CallStack, 0);
end;

destructor TLuaInterp.Destroy;
var
  I: Integer;
begin
  if Assigned(OnShutdown) then OnShutdown(Self);
  for I := 0 to PoolTop - 1 do FramePool[I].Free;
  Interned.Free;
  OpenFiles.Free;
  for I := 0 to Pool.Count - 1 do TObject(Pool[I]).Free;
  Pool.Free;
  Params.Free;
  Heap.Free;
  inherited Destroy;
end;

function TLuaInterp.NewStr(const S: RawByteString): TValue;
var
  O: TLStr;
begin
  O := Heap.NewStrObj;
  O.S := S;
  Heap.Add(O, O.ByteSize);
  if (Heap.MaxBytes > 0) and (Heap.Bytes > HardLimit) then raise EMKLimit.Create('memory limit');
  Result := MkStrObj(O);
end;

function TLuaInterp.NewTable: TLTable;
begin
  Result := Heap.NewTableObj;
  Heap.Add(Result, 96);
  if (Heap.MaxBytes > 0) and (Heap.Bytes > HardLimit) then raise EMKLimit.Create('memory limit');
end;

function TLuaInterp.NewNative(const Name: string; Fn: TLNative): TLFunc;
begin
  Result := TLFunc.Create;
  Result.Name := Name;
  Result.Native := Fn;
  Heap.Add(Result, 48);
end;

procedure TLuaInterp.SetField(T: TLTable; const Name: string; const V: TValue);
begin
  T.SetV(NewStr(Name), V);
end;

function TLuaInterp.GetField(T: TLTable; const Name: string): TValue;
begin
  Result := T.GetStr(Name);
end;

procedure TLuaInterp.Reg(T: TLTable; const Name: string; Fn: TLNative);
begin
  SetField(T, Name, MkFunc(NewNative(Name, Fn)));
end;

procedure TLuaInterp.RequestBreak;
begin
  InterlockedExchange(BreakFlag, 1);
end;

procedure TLuaInterp.CheckLimits;
begin
  if InterlockedExchange(BreakFlag, 0) <> 0 then raise EMKBreak.Create('interrupted');
  if (Limits.MaxSteps > 0) and (Ticks > Limits.MaxSteps) then raise EMKLimit.Create('step limit');
  if (Limits.MaxTimeMs > 0) and (MKTicks - StartMs - WaitMs > Limits.MaxTimeMs) then raise EMKLimit.Create('time limit');
  if Assigned(OnYield) then OnYield();
end;

function TLuaInterp.HardLimit: Int64;
begin
  { the collector only runs at safe points, so a native function can overshoot MaxBytes a little; far beyond it is an error at once }
  Result := Heap.MaxBytes * 2 + 4 * 1024 * 1024;
end;

procedure TLuaInterp.Tick;
begin
  Inc(Ticks);
  if Heap.Bytes >= Heap.NextGC then CollectGarbage;
  if (Ticks and 2047) = 0 then CheckLimits;
end;

procedure TLuaInterp.PushRoot(const V: TValue);
begin
  if RootTop >= Length(Roots) then SetLength(Roots, RootTop * 2 + 64);
  Roots[RootTop] := V;
  Inc(RootTop);
end;

procedure TLuaInterp.PushRoots(const A: TValArr);
var
  I: Integer;
begin
  for I := 0 to High(A) do PushRoot(A[I]);
end;

procedure TLuaInterp.MarkFlow(AFrame: TFrame; const ARoots: TValArr; ATop: Integer);
var
  F: TFrame;
  I: Integer;
begin
  for I := 0 to ATop - 1 do Heap.MarkValue(ARoots[I]);
  F := AFrame;
  while F <> nil do
  begin
    for I := 0 to F.NSlots - 1 do Heap.MarkValue(F.Slots[I]);
    for I := 0 to High(F.Varargs) do Heap.MarkValue(F.Varargs[I]);
    for I := 0 to High(F.Ret) do Heap.MarkValue(F.Ret[I]);
    if F.RetSingle then Heap.MarkValue(F.RetV);
    if F.Cl <> nil then Heap.MarkObj(F.Cl);
    F := F.Prev;
  end;
end;

procedure TLuaInterp.SetGCStress(On: Boolean);
begin
  Heap.Stress := On;
  if On then Heap.NextGC := 0 else Heap.NextGC := 4 * 1024 * 1024;
end;

procedure TLuaInterp.CollectGarbage;
var
  Live: Int64;
begin
  Heap.MarkPinned;
  Heap.MarkObj(Globals);
  if StringMeta <> nil then Heap.MarkObj(StringMeta);
  if FileMeta <> nil then Heap.MarkObj(FileMeta);
  MarkFlow(CurFrame, Roots, RootTop);
  if Assigned(GCHook) then GCHook(Self);        // the other flows of control: coroutines
  Heap.Propagate;
  Heap.Resurrect;
  Heap.ClearWeak;
  Heap.Sweep;
  Inc(GCCount);
  Live := Heap.Bytes;
  if Heap.Stress then Heap.NextGC := 0
  else
  begin
    Heap.NextGC := Live * 2;
    if Heap.NextGC < 4 * 1024 * 1024 then Heap.NextGC := 4 * 1024 * 1024;
    if (Heap.MaxBytes > 0) and (Heap.NextGC > Heap.MaxBytes) then Heap.NextGC := Heap.MaxBytes + 1;
  end;
  RunFinalizers;
  if (Heap.MaxBytes > 0) and (Live > Heap.MaxBytes) then raise EMKLimit.Create('memory limit');
end;

procedure TLuaInterp.NoteMetatable(T: TLTable);
begin
  if (T.Meta <> nil) and (T.Meta.Get(Heap.KeyGc).K <> vkNil) then Heap.RegisterFinalizer(T);
end;

{ Call the __gc metamethods of the tables the last collection found unreachable.  Errors in a finalizer are ignored. }
procedure TLuaInterp.RunFinalizers;
var
  I, Mark, SDepth, RM: Integer;
  T: TLTable;
  H: TValue;
  SFrame: TFrame;
  SProto: TFuncProto;
  SLine: Integer;
  List: array of TLTable;
begin
  if (Heap.ToFinalize.Count = 0) or Finalizing then Exit;
  SetLength(List, Heap.ToFinalize.Count);
  for I := 0 to High(List) do List[I] := TLTable(Heap.ToFinalize[I]);
  Heap.ToFinalize.Clear;
  Finalizing := True;
  Mark := RootTop;
  SDepth := Depth; SFrame := CurFrame; SProto := CurProto; SLine := CurLine;
  try
    for I := 0 to High(List) do PushRoot(MkTable(List[I]));
    RM := RootTop;
    for I := High(List) downto 0 do       // like Lua: in the reverse order of marking for finalization
    begin
      T := List[I];
      if T.Meta = nil then Continue;
      H := T.Meta.Get(Heap.KeyGc);
      if H.K <> vkFunc then Continue;
      try
        Call(H, [MkTable(T)]);
      except
        on E: ELuaError do Unwind(SFrame, SDepth, RM, SProto);
      end;
    end;
  finally
    Finalizing := False;
    CurLine := SLine;
    RootTop := Mark;
  end;
end;

{ At the end of a run: finalize everything that is still registered, newest first. }
procedure TLuaInterp.CloseState;
var
  I: Integer;
begin
  for I := 0 to Heap.FinalizerCount - 1 do
  begin
    Heap.ToFinalize.Add(Heap.FinalizerAt(I));
    Heap.FinalizerAt(I).FinFlag := False;
  end;
  Heap.ForgetAllFinalizers;
  RunFinalizers;          // walks its list backwards: the newest object first
end;

procedure TLuaInterp.Out(const S: RawByteString);
var
  T: RawByteString;
  I: Integer;
begin
  if S = '' then Exit;
  Inc(OutChars, Length(S));
  if (Limits.MaxOutput > 0) and (OutChars > Limits.MaxOutput) then raise EMKLimit.Create('output limit');
  { the terminal wants CR LF at the end of a line }
  T := '';
  if Pos(#10, S) = 0 then T := S
  else
  begin
    SetLength(T, 0);
    for I := 1 to Length(S) do
      if (S[I] = #10) and ((I = 1) or (S[I - 1] <> #13)) then T := T + #13#10
      else T := T + S[I];
  end;
  I := LastDelimiter(#10, T);
  if I > 0 then OutCol := Length(T) - I else Inc(OutCol, Length(T));
  Term.Write(T);
end;

function TLuaInterp.ReadLine(out Line: RawByteString): Boolean;
var
  T0: Int64;
begin
  T0 := MKTicks;
  Result := Term.ReadLine(Line);
  Inc(WaitMs, MKTicks - T0);
  if Result and not Term.LineEndEchoed then Term.Write(#13#10);
end;

{ ---------------- errors ---------------- }

function TLuaInterp.FuncLabel(const Fn: string): string;
const
  Libs: array[0..7] of string = ('string', 'table', 'math', 'os', 'io', 'utf8', 'coroutine', 'term');
var
  I: Integer;
  T: TValue;
  V: TValue;
begin
  Result := Fn;
  { a function that pcall called directly has no call-site name; real Lua then finds it in the loaded libraries: 'string.rep' }
  if (CurLine >= 0) or (CurNative = nil) then Exit;
  for I := 0 to High(Libs) do
  begin
    T := GetField(Globals, Libs[I]);
    if T.K <> vkTable then Continue;
    V := GetField(TableOf(T), Fn);
    if (V.K = vkFunc) and (TLFunc(V.P) = CurNative) then begin Result := Libs[I] + '.' + Fn; Exit; end;
  end;
end;

function TLuaInterp.Where(Level: Integer): string;
var
  D: Integer;
begin
  { Level 1 = the function that called error (current line), 2 = the one that called it }
  Result := '';
  if Level = 1 then
  begin
    if CurLine >= 0 then Result := CurChunk + ':' + IntToStr(CurLine) + ': ';
  end
  else if Level >= 2 then
  begin
    D := Depth - (Level - 2);
    if (D >= 1) and (D <= Length(CallStack)) and (D - 1 >= 1) then
      Result := CallStack[D - 2].Proto.Chunk + ':' + IntToStr(CallStack[D - 1].CallLine) + ': '
    else if (D = 1) and (Length(CallStack) >= 1) then
      Result := ''
  end;
end;

function TLuaInterp.GetCurChunk: string;
begin
  if CurProto <> nil then Result := CurProto.Chunk else Result := '?';
end;

procedure TLuaInterp.ThrowValue(const V: TValue);
var
  E: ELuaError;
begin
  E := ELuaError.Create(ToStringMeta(V));
  E.Value := V;
  raise E;
end;

procedure TLuaInterp.RuntimeError(const Msg: string);
begin
  if CurLine < 0 then ThrowValue(NewStr(Msg))       // raised by a native function that pcall called directly: no position
  else ThrowValue(NewStr(CurChunk + ':' + IntToStr(CurLine) + ': ' + Msg));
end;

function TLuaInterp.Describe(const V: TValue; Node: TExpr): string;
var
  D: string;
begin
  Result := TypeName(V) + ' value';
  if Node <> nil then
  begin
    D := Node.Describe;
    if D <> '' then Result := Result + ' (' + D + ')';
  end;
end;

{ ---------------- metatables ---------------- }

function TLuaInterp.MetaOf(const V: TValue): TLTable;
begin
  case V.K of
    vkTable: Result := TableOf(V).Meta;
    vkStr: Result := StringMeta;
  else
    Result := nil;
  end;
end;

function TLuaInterp.MetaField(const V: TValue; const Name: string): TValue;
var
  M: TLTable;
begin
  M := MetaOf(V);
  if M = nil then Result := NilValue else Result := M.GetStr(Name);
end;

function TLuaInterp.ToStringMeta(const V: TValue): RawByteString;
var
  H: TValue;
  R: TValArr;
  Nm: TValue;
begin
  case V.K of
    vkNil: Result := 'nil';
    vkBool: if V.I <> 0 then Result := 'true' else Result := 'false';
    vkInt, vkFloat: Result := NumberToStr(V);
    vkStr: Result := StrOf(V);
  else
    H := MetaField(V, '__tostring');
    if H.K <> vkNil then
    begin
      R := Call(H, [V]);
      if (Length(R) = 0) or not (R[0].K in [vkStr, vkInt, vkFloat]) then RuntimeError('''__tostring'' must return a string');
      if R[0].K = vkStr then Result := StrOf(R[0]) else Result := NumberToStr(R[0]);
    end
    else
    begin
      Nm := MetaField(V, '__name');
      if (Nm.K = vkStr) then Result := StrOf(Nm) else Result := TypeName(V);
      Result := Result + ': 0x' + LowerCase(IntToHex(PtrUInt(V.P), 14));
    end;
  end;
end;

{ ---------------- calls ---------------- }

procedure SetVar(F: TFrame; Info: TVarInfo; const V: TValue);
var
  C: TLCell;
begin
  if Info.Captured then
  begin
    C := TLCell.Create;
    F.I.Heap.Add(C, 32);
    C.V := V;
    F.Slots[Info.Slot].K := vkCell;
    F.Slots[Info.Slot].P := C;
  end
  else
    F.Slots[Info.Slot] := V;
end;

procedure TLuaInterp.ReleaseFrame(F: TFrame);
begin
  F.Ret := nil;
  F.Varargs := nil;
  F.Cl := nil;
  if PoolTop >= Length(FramePool) then SetLength(FramePool, PoolTop * 2 + 16);
  FramePool[PoolTop] := F;
  Inc(PoolTop);
end;

{ A Lua error unwinds the Pascal stack without CallClosure's normal exit running: whoever catches it (pcall, a to-be-closed
  variable, the end of a coroutine or session) puts the interpreter state back and recycles the frames that were abandoned. }
procedure TLuaInterp.Unwind(SaveFrame: TFrame; SaveDepth, SaveRoot: Integer; SaveProto: TFuncProto);
var
  F: TFrame;
begin
  while (CurFrame <> nil) and (CurFrame <> SaveFrame) do
  begin
    F := CurFrame;
    CurFrame := F.Prev;
    ReleaseFrame(F);
  end;
  CurFrame := SaveFrame;
  Depth := SaveDepth;
  RootTop := SaveRoot;
  CurProto := SaveProto;
end;

{ A call is split in two so that the fast path of TCallExpr can evaluate the arguments straight into the new frame:
  AcquireFrame (take a frame, link it into the chain) ... fill the parameter slots ... RunFrame (run the body, unlink). }
function TLuaInterp.AcquireFrame(Cl: TLClosure): TFrame;
var
  P: TFuncProto;
begin
  P := Cl.Proto;
  if Depth >= DepthLimit then RuntimeError('stack overflow');
  if PoolTop > 0 then
  begin
    Dec(PoolTop);
    Result := FramePool[PoolTop];
  end
  else
  begin
    Result := TFrame.Create;
    Result.I := Self;
  end;
  Result.RootMark := RootTop;
  Result.Cl := Cl;
  Result.Prev := CurFrame;
  Result.RetSingle := False;
  if Length(Result.Slots) < P.NSlots then SetLength(Result.Slots, P.NSlots);
  Result.NSlots := P.NSlots;
  if P.NSlots > 0 then FillChar(Result.Slots[0], P.NSlots * SizeOf(TValue), 0);   // vkNil = 0
  CurFrame := Result;               // from here on whatever is in the slots is seen by the collector
end;

function TLuaInterp.RunFrame(F: TFrame): TSig;
var
  P: TFuncProto;
  SaveProto: TFuncProto;
  SaveLine: Integer;
begin
  P := F.Cl.Proto;
  Tick;
  SaveProto := CurProto;
  SaveLine := CurLine;
  Inc(Depth);
  if Depth > Length(CallStack) then SetLength(CallStack, Depth + 64);
  CallStack[Depth - 1].Proto := P;
  CallStack[Depth - 1].CallLine := SaveLine;
  CurProto := P;
  Result := P.Body.Exec(F);       // an exception leaves the restoring to the catcher: see Unwind
  Dec(Depth);
  CurProto := SaveProto;
  CurLine := SaveLine;
  CurFrame := F.Prev;
  RootTop := F.RootMark;
end;

function TLuaInterp.CallClosure(Cl: TLClosure; const Args: TValArr): TValArr;
var
  F: TFrame;
  P: TFuncProto;
  I, N, NP: Integer;
  Sig: TSig;
begin
  P := Cl.Proto;
  F := AcquireFrame(Cl);
  N := Length(Args);
  NP := Length(P.Params);
  for I := 0 to NP - 1 do
    if I < N then SetVar(F, P.Params[I], Args[I])
    else if P.Params[I].Captured then SetVar(F, P.Params[I], NilValue);
  if P.IsVararg and (N > NP) then
    F.Varargs := Copy(Args, NP, N - NP);
  Sig := RunFrame(F);
  if Sig = sgReturn then
  begin
    if F.RetSingle then Result := [F.RetV] else Result := F.Ret;
  end
  else SetLength(Result, 0);
  ReleaseFrame(F);
  if Sig = sgGoto then RuntimeError('no visible label ''' + GotoLabel + ''' for goto');
end;

function TLuaInterp.Call(const F: TValue; const Args: TValArr): TValArr;
var
  H: TValue;
  A2: TValArr;
  I, SaveRoot: Integer;
begin
  if F.K = vkFunc then
  begin
    if TLFunc(F.P).Native <> nil then
    begin
      { the function and its arguments are held by Pascal code only: root them while the native runs }
      SaveRoot := RootTop;
      PushRoot(F);
      PushRoots(Args);
      Tick;
      CurNative := TLFunc(F.P);
      Result := TLFunc(F.P).Native(Self, Args);
      RootTop := SaveRoot;
    end
    else
      Result := CallClosure(TLClosure(F.P), Args);
    Exit;
  end;
  H := MetaField(F, '__call');
  if H.K = vkNil then RuntimeError('attempt to call a ' + TypeName(F) + ' value');
  SetLength(A2, Length(Args) + 1);
  A2[0] := F;
  for I := 0 to Length(Args) - 1 do A2[I + 1] := Args[I];
  Result := Call(H, A2);
end;

{ ---------------- operations ---------------- }

function TLuaInterp.Index(const O, K: TValue; Node: TExpr): TValue;
var
  Cur, H: TValue;
  T: TLTable;
  Loop: Integer;
  R: TValArr;
begin
  Cur := O;
  for Loop := 1 to 100 do
  begin
    if Cur.K = vkTable then
    begin
      T := TableOf(Cur);
      Result := T.Get(K);
      if Result.K <> vkNil then Exit;
      if T.Meta = nil then Exit;
      H := T.Meta.GetStr('__index');
      if H.K = vkNil then Exit;
    end
    else
    begin
      H := MetaField(Cur, '__index');
      if H.K = vkNil then
      begin
        if Loop = 1 then
        begin
          RuntimeError('attempt to index a ' + Describe(Cur, Node));
        end;
        RuntimeError('attempt to index a ' + TypeName(Cur) + ' value');
      end;
    end;
    if H.K = vkFunc then
    begin
      R := Call(H, [Cur, K]);
      if Length(R) > 0 then Result := R[0] else Result := NilValue;
      Exit;
    end;
    Cur := H;
  end;
  RuntimeError('''__index'' chain too long; possible loop');
end;

procedure TLuaInterp.SetIndex(const O, K, V: TValue; Node: TExpr);
var
  Cur, H: TValue;
  T: TLTable;
  Loop: Integer;
begin
  Cur := O;
  for Loop := 1 to 100 do
  begin
    if Cur.K = vkTable then
    begin
      T := TableOf(Cur);
      H := NilValue;
      if T.Meta <> nil then
      begin
        H := T.Meta.GetStr('__newindex');
        if (H.K <> vkNil) and (T.Get(K).K <> vkNil) then H := NilValue;
      end;
      if H.K = vkNil then
      begin
        if K.K = vkNil then RuntimeError('table index is nil');
        if (K.K = vkFloat) and IsNan(K.N) then RuntimeError('table index is NaN');
        T.SetV(K, V);
        Exit;
      end;
    end
    else
    begin
      H := MetaField(Cur, '__newindex');
      if H.K = vkNil then
      begin
        if Loop = 1 then RuntimeError('attempt to index a ' + Describe(Cur, Node));
        RuntimeError('attempt to index a ' + TypeName(Cur) + ' value');
      end;
    end;
    if H.K = vkFunc then
    begin
      Call(H, [Cur, K, V]);
      Exit;
    end;
    Cur := H;
  end;
  RuntimeError('''__newindex'' chain too long; possible loop');
end;

const
  OpEvent: array[0..11] of string = ('__add', '__sub', '__mul', '__div', '__idiv', '__mod', '__pow',
    '__band', '__bor', '__bxor', '__shl', '__shr');

function FloorDivInt(A, B: Int64): Int64; inline;
begin
  if B = -1 then begin Result := -A; Exit; end;      // also wraps for the most negative value
  Result := A div B;
  if ((A mod B) <> 0) and ((A xor B) < 0) then Dec(Result);
end;

function ModInt(A, B: Int64): Int64; inline;
begin
  if B = -1 then begin Result := 0; Exit; end;
  Result := A mod B;
  if (Result <> 0) and ((Result xor B) < 0) then Inc(Result, B);
end;

function ModFloat(A, B: Double): Double;
begin
  Result := c_fmod(A, B);
  if (Result > 0) then begin if B < 0 then Result := Result + B; end
  else if (Result < 0) and (B <> Result) then
  begin
    if B > 0 then Result := Result + B;
  end;
end;

function ShiftLeft(A, N: Int64): Int64;
begin
  if N <= -64 then Result := 0
  else if N < 0 then Result := Int64(QWord(A) shr (-N))
  else if N >= 64 then Result := 0
  else Result := Int64(QWord(A) shl N);
end;

function TLuaInterp.Arith(Op: Integer; const A, B: TValue; NA, NB: TExpr): TValue;
var
  X, Y: TValue;
  FA, FB: Double;
  IA, IB: Int64;
  H: TValue;
  R: TValArr;
  Bad: TValue;
  BadNode: TExpr;
begin
  { numbers (and numeric strings) first }
  if (Op >= OpBand) and (Op <= OpShr) then
  begin
    if ToNumber(A, X) and ToNumber(B, Y) then
    begin
      if not ToInteger(X, IA) or not ToInteger(Y, IB) then
        RuntimeError('number has no integer representation');
      case Op of
        OpBand: Result := MkInt(IA and IB);
        OpBor: Result := MkInt(IA or IB);
        OpBxor: Result := MkInt(IA xor IB);
        OpShl: Result := MkInt(ShiftLeft(IA, IB));
      else
        Result := MkInt(ShiftLeft(IA, -IB));
      end;
      Exit;
    end;
  end
  else if ToNumber(A, X) and ToNumber(B, Y) then
  begin
    if (X.K = vkInt) and (Y.K = vkInt) and (Op <> OpDiv) and (Op <> OpPow) then
    begin
      case Op of
        OpAdd: Result := MkInt(X.I + Y.I);
        OpSub: Result := MkInt(X.I - Y.I);
        OpMul: Result := MkInt(X.I * Y.I);
        OpIDiv:
          begin
            if Y.I = 0 then RuntimeError('attempt to divide by zero');
            Result := MkInt(FloorDivInt(X.I, Y.I));
          end;
        OpMod:
          begin
            if Y.I = 0 then RuntimeError('attempt to perform ''n%0''');
            Result := MkInt(ModInt(X.I, Y.I));
          end;
      end;
      Exit;
    end;
    if X.K = vkInt then FA := X.I else FA := X.N;
    if Y.K = vkInt then FB := Y.I else FB := Y.N;
    case Op of
      OpAdd: Result := MkFloat(FA + FB);
      OpSub: Result := MkFloat(FA - FB);
      OpMul: Result := MkFloat(FA * FB);
      OpDiv: Result := MkFloat(FA / FB);
      OpIDiv: Result := MkFloat(FloorD(FA / FB));
      OpMod: Result := MkFloat(ModFloat(FA, FB));
      OpPow:
        if FB = 2 then Result := MkFloat(FA * FA)
        else if FB = 0.5 then Result := MkFloat(Sqrt(FA))
        else Result := MkFloat(Power(FA, FB));
    end;
    if (Op = OpIDiv) and (FB = 0) then
    begin
      if FA = 0 then Result := MkFloat(NaN)
      else if (FA > 0) = (not (PInt64(@FB)^ < 0)) then Result := MkFloat(Infinity) else Result := MkFloat(NegInfinity);
    end;
    Exit;
  end;
  { metamethods }
  H := MetaField(A, OpEvent[Op]);
  if H.K = vkNil then H := MetaField(B, OpEvent[Op]);
  if H.K <> vkNil then
  begin
    R := Call(H, [A, B]);
    if Length(R) > 0 then Result := R[0] else Result := NilValue;
    Exit;
  end;
  if (Op >= OpBand) and (Op <= OpShr) then
  begin
    if IsNumber(A) and IsNumber(B) then RuntimeError('number has no integer representation');
    if not IsNumber(A) then begin Bad := A; BadNode := NA; end else begin Bad := B; BadNode := NB; end;
    RuntimeError('attempt to perform bitwise operation on a ' + Describe(Bad, BadNode));
  end;
  if not ToNumber(A, X) then begin Bad := A; BadNode := NA; end else begin Bad := B; BadNode := NB; end;
  RuntimeError('attempt to perform arithmetic on a ' + Describe(Bad, BadNode));
end;

function TLuaInterp.Concat(const A, B: TValue; NA, NB: TExpr): TValue;
var
  H: TValue;
  R: TValArr;
  Bad: TValue;
  BadNode: TExpr;
begin
  if (A.K in [vkStr, vkInt, vkFloat]) and (B.K in [vkStr, vkInt, vkFloat]) then
  begin
    Result := NewStr(ToStringMeta(A) + ToStringMeta(B));
    Exit;
  end;
  H := MetaField(A, '__concat');
  if H.K = vkNil then H := MetaField(B, '__concat');
  if H.K <> vkNil then
  begin
    R := Call(H, [A, B]);
    if Length(R) > 0 then Result := R[0] else Result := NilValue;
    Exit;
  end;
  if not (A.K in [vkStr, vkInt, vkFloat]) then begin Bad := A; BadNode := NA; end else begin Bad := B; BadNode := NB; end;
  RuntimeError('attempt to concatenate a ' + Describe(Bad, BadNode));
end;

function TLuaInterp.ValuesEqual(const A, B: TValue): Boolean;
var
  H: TValue;
  R: TValArr;
begin
  if RawEquals(A, B) then begin Result := True; Exit; end;
  Result := False;
  if (A.K <> vkTable) or (B.K <> vkTable) then Exit;
  H := MetaField(A, '__eq');
  if H.K = vkNil then H := MetaField(B, '__eq');
  if H.K = vkNil then Exit;
  R := Call(H, [A, B]);
  Result := (Length(R) > 0) and Truthy(R[0]);
end;

function TLuaInterp.LessThan(const A, B: TValue): Boolean;
var
  H: TValue;
  R: TValArr;
begin
  if IsNumber(A) and IsNumber(B) then begin Result := LessThanNum(A, B); Exit; end;
  if (A.K = vkStr) and (B.K = vkStr) then begin Result := StrCompare(StrOf(A), StrOf(B)) < 0; Exit; end;
  H := MetaField(A, '__lt');
  if H.K = vkNil then H := MetaField(B, '__lt');
  if H.K <> vkNil then
  begin
    R := Call(H, [A, B]);
    Result := (Length(R) > 0) and Truthy(R[0]);
    Exit;
  end;
  if TypeName(A) = TypeName(B) then RuntimeError('attempt to compare two ' + TypeName(A) + ' values');
  RuntimeError('attempt to compare ' + TypeName(A) + ' with ' + TypeName(B));
  Result := False;
end;

function TLuaInterp.LessEqual(const A, B: TValue): Boolean;
var
  H: TValue;
  R: TValArr;
begin
  if IsNumber(A) and IsNumber(B) then begin Result := LessEqNum(A, B); Exit; end;
  if (A.K = vkStr) and (B.K = vkStr) then begin Result := StrCompare(StrOf(A), StrOf(B)) <= 0; Exit; end;
  H := MetaField(A, '__le');
  if H.K = vkNil then H := MetaField(B, '__le');
  if H.K <> vkNil then
  begin
    R := Call(H, [A, B]);
    Result := (Length(R) > 0) and Truthy(R[0]);
    Exit;
  end;
  if TypeName(A) = TypeName(B) then RuntimeError('attempt to compare two ' + TypeName(A) + ' values');
  RuntimeError('attempt to compare ' + TypeName(A) + ' with ' + TypeName(B));
  Result := False;
end;

function TLuaInterp.Len(const V: TValue; Node: TExpr): TValue;
var
  H: TValue;
  R: TValArr;
begin
  if V.K = vkStr then begin Result := MkInt(Length(StrOf(V))); Exit; end;
  H := MetaField(V, '__len');
  if H.K <> vkNil then
  begin
    R := Call(H, [V]);
    if Length(R) > 0 then Result := R[0] else Result := NilValue;
    Exit;
  end;
  if V.K = vkTable then begin Result := MkInt(TableOf(V).Length); Exit; end;
  RuntimeError('attempt to get length of a ' + Describe(V, Node));
end;

{ ---------------- expression nodes ---------------- }

function TExpr.IsMulti: Boolean;
begin
  Result := False;
end;

function TExpr.EvalMulti(F: TFrame): TValArr;
begin
  SetLength(Result, 1);
  Result[0] := Eval(F);
end;

function TExpr.Describe: string;
begin
  Result := '';
end;

function EvalList(F: TFrame; const Exprs: TExprList): TValArr;
var
  I, N, M, Mark: Integer;
  Last: TValArr;
begin
  N := Length(Exprs);
  if N = 0 then begin SetLength(Result, 0); Exit; end;
  Mark := F.I.RootTop;
  if not Exprs[N - 1].IsMulti then
  begin
    SetLength(Result, N);
    for I := 0 to N - 1 do
    begin
      Result[I] := Exprs[I].Eval(F);
      if I < N - 1 then F.I.PushRoot(Result[I]);       // held by this array only while the next expressions run
    end;
    F.I.RootTop := Mark;
    Exit;
  end;
  SetLength(Result, N - 1);
  for I := 0 to N - 2 do
  begin
    Result[I] := Exprs[I].Eval(F);
    F.I.PushRoot(Result[I]);
  end;
  Last := Exprs[N - 1].EvalMulti(F);
  F.I.RootTop := Mark;
  M := Length(Last);
  SetLength(Result, N - 1 + M);
  for I := 0 to M - 1 do Result[N - 1 + I] := Last[I];
end;

function TConstExpr.Eval(F: TFrame): TValue;
begin
  Result := V;
end;

function TLocalExpr.Eval(F: TFrame): TValue;
begin
  Result := F.Slots[Info.Slot];
  if Result.K = vkCell then Result := TLCell(Result.P).V;
end;

function TLocalExpr.Describe: string;
begin
  Result := 'local ''' + Info.Name + '''';
end;

function TGlobalsExpr.Eval(F: TFrame): TValue;
begin
  Result := MkTable(F.I.Globals);
end;

function TUpExpr.Eval(F: TFrame): TValue;
begin
  Result := F.Cl.Ups[Idx].V;
end;

function TUpExpr.Describe: string;
begin
  Result := 'upvalue ''' + Name + '''';
end;

function TGlobalExpr.Eval(F: TFrame): TValue;
var
  G: TLTable;
begin
  G := F.I.Globals;
  Result := G.Get(Key);
  if (Result.K = vkNil) and (G.Meta <> nil) then Result := F.I.Index(MkTable(G), Key);
end;

function TGlobalExpr.Describe: string;
begin
  Result := 'global ''' + Name + '''';
end;

function TIndexExpr.Eval(F: TFrame): TValue;
var
  O, K: TValue;
  Mark: Integer;
begin
  O := Obj.Eval(F);
  if O.K >= vkStr then
  begin
    Mark := F.I.RootTop;
    F.I.PushRoot(O);
    K := Key.Eval(F);
    F.I.RootTop := Mark;
  end
  else K := Key.Eval(F);
  if O.K = vkTable then
  begin
    Result := TableOf(O).Get(K);
    if (Result.K <> vkNil) or (TableOf(O).Meta = nil) then Exit;
  end;
  F.I.CurLine := Line;
  Result := F.I.Index(O, K, Obj);
end;

function TIndexExpr.Describe: string;
begin
  if (Key is TConstExpr) and (TConstExpr(Key).V.K = vkStr) then
    begin
      if IsEnvField then Result := 'global ''' else Result := 'field ''';
      Result := Result + StrOf(TConstExpr(Key).V) + '''';
    end
  else
    Result := '';
end;

function TVarargExpr.Eval(F: TFrame): TValue;
begin
  if Length(F.Varargs) > 0 then Result := F.Varargs[0] else Result := NilValue;
end;

function TVarargExpr.IsMulti: Boolean;
begin
  Result := True;
end;

function TVarargExpr.EvalMulti(F: TFrame): TValArr;
begin
  Result := Copy(F.Varargs);
end;

function TParenExpr.Eval(F: TFrame): TValue;
begin
  Result := E.Eval(F);
end;

function TCallExpr.IsMulti: Boolean;
begin
  Result := True;
end;

function TCallExpr.Describe: string;
begin
  if IsMethod then Result := 'method ''' + StrOf(MethName) + ''''
  else Result := '';
end;

{ Fast path: a plain call of a Lua function that is not vararg, with a fixed number of arguments.  No argument array, no
  result array: the arguments are evaluated straight into the parameter slots of the callee's frame.  (No managed locals
  here, which keeps the function free of exception frames.) }
function TCallExpr.EvalFast(F: TFrame; Cl: TLClosure; HasSelf: Boolean; const SelfV: TValue): TValue;
var
  Ip: TLuaInterp;
  NF: TFrame;
  P: TFuncProto;
  I, N, NP, Off: Integer;
  V: TValue;
  Sig: TSig;
begin
  Ip := F.I;
  P := Cl.Proto;
  NF := Ip.AcquireFrame(Cl);
  N := Length(Args);
  NP := Length(P.Params);
  Off := 0;
  if HasSelf then
  begin
    Off := 1;
    if NP > 0 then SetVar(NF, P.Params[0], SelfV);
  end;
  for I := 0 to N - 1 do
  begin
    V := Args[I].Eval(F);
    if Off + I < NP then SetVar(NF, P.Params[Off + I], V);
  end;
  for I := Off + N to NP - 1 do
    if P.Params[I].Captured then SetVar(NF, P.Params[I], NilValue);
  Ip.CurLine := Line;
  Sig := Ip.RunFrame(NF);
  if Sig = sgReturn then
  begin
    if NF.RetSingle then Result := NF.RetV
    else if Length(NF.Ret) > 0 then Result := NF.Ret[0]
    else Result := NilValue;
  end
  else Result := NilValue;
  Ip.ReleaseFrame(NF);
  Ip.CurLine := Line;
  if Sig = sgGoto then Ip.RuntimeError('no visible label ''' + Ip.GotoLabel + ''' for goto');
end;

function TCallExpr.Eval(F: TFrame): TValue;
var
  R: TValArr;
  FV, O: TValue;
  Ip: TLuaInterp;
  Mark: Integer;
begin
  if FastState = 0 then
  begin
    if (Length(Args) > 0) and Args[High(Args)].IsMulti then FastState := 2 else FastState := 1;
  end;
  if FastState = 1 then
  begin
    if IsMethod then
    begin
      Ip := F.I;
      O := Fn.Eval(F);
      Mark := Ip.RootTop;
      Ip.PushRoot(O);
      Ip.CurLine := Line;
      FV := Ip.Index(O, MethName, Fn);
      Ip.RootTop := Mark;
      if (FV.K = vkFunc) and (TLFunc(FV.P).Native = nil) and not TLClosure(FV.P).Proto.IsVararg then
      begin
        Result := EvalFast(F, TLClosure(FV.P), True, O);
        Exit;
      end;
      R := EvalMultiWith(F, FV, O, True);
    end
    else
    begin
      FV := Fn.Eval(F);
      if (FV.K = vkFunc) and (TLFunc(FV.P).Native = nil) and not TLClosure(FV.P).Proto.IsVararg then
      begin
        Result := EvalFast(F, TLClosure(FV.P), False, NilValue);
        Exit;
      end;
      { the function expression was evaluated already: do not evaluate it twice }
      R := EvalMultiWith(F, FV, NilValue, True);
    end;
  end
  else R := EvalMulti(F);
  if Length(R) > 0 then Result := R[0] else Result := NilValue;
end;

function TCallExpr.EvalMulti(F: TFrame): TValArr;
begin
  Result := EvalMultiWith(F, NilValue, NilValue, False);
end;

function TCallExpr.EvalMultiWith(F: TFrame; const FV0, O0: TValue; Have: Boolean): TValArr;
var
  FV, O: TValue;
  A: TValArr;
  I, N, Off, Mark: Integer;
  Ip: TLuaInterp;
  Last: TValArr;
begin
  Ip := F.I;
  Mark := Ip.RootTop;
  if IsMethod then
  begin
    if Have then begin O := O0; FV := FV0; Ip.PushRoot(O); end
    else
    begin
      O := Fn.Eval(F);
      Ip.PushRoot(O);
      Ip.CurLine := Line;
      FV := Ip.Index(O, MethName, Fn);
    end;
    Off := 1;
  end
  else
  begin
    if Have then FV := FV0 else FV := Fn.Eval(F);       // FV0 = already evaluated by Eval's fast path attempt
    Off := 0;
  end;
  Ip.PushRoot(FV);
  N := Length(Args);
  if (N > 0) and Args[N - 1].IsMulti then
  begin
    SetLength(A, Off + N - 1);
    for I := 0 to N - 2 do begin A[Off + I] := Args[I].Eval(F); Ip.PushRoot(A[Off + I]); end;
    Last := Args[N - 1].EvalMulti(F);
    SetLength(A, Off + N - 1 + Length(Last));
    for I := 0 to Length(Last) - 1 do A[Off + N - 1 + I] := Last[I];
  end
  else
  begin
    SetLength(A, Off + N);
    for I := 0 to N - 1 do begin A[Off + I] := Args[I].Eval(F); Ip.PushRoot(A[Off + I]); end;
  end;
  if IsMethod then A[0] := O;
  Ip.CurLine := Line;
  if FV.K <> vkFunc then
  begin
    if Ip.MetaField(FV, '__call').K = vkNil then
    begin
      if IsMethod then Ip.RuntimeError('attempt to call a ' + TypeName(FV) + ' value (method ''' + StrOf(MethName) + ''')')
      else Ip.RuntimeError('attempt to call a ' + Ip.Describe(FV, Fn));
    end;
  end;
  Result := Ip.Call(FV, A);
  Ip.RootTop := Mark;
  Ip.CurLine := Line;
end;

function TFuncExpr.Eval(F: TFrame): TValue;
var
  C: TLClosure;
  I: Integer;
  D: TUpDesc;
begin
  C := TLClosure.Create;
  C.Proto := Proto;
  C.Name := Proto.Name;
  F.I.Heap.Add(C, 64);
  SetLength(C.Ups, Length(Proto.Ups));
  for I := 0 to Length(Proto.Ups) - 1 do
  begin
    D := Proto.Ups[I];
    if D.FromParentLocal then C.Ups[I] := TLCell(F.Slots[D.Idx].P)
    else C.Ups[I] := F.Cl.Ups[D.Idx];
  end;
  Result := MkFunc(C);
end;

function ConcatFast(Ip: TLuaInterp; const A, B: TValue): TValue;
var
  SA, SB: RawByteString;
begin
  if A.K = vkStr then SA := TLStr(A.P).S else SA := IntToStr(A.I);
  if B.K = vkStr then SB := TLStr(B.P).S else SB := IntToStr(B.I);
  Result := Ip.NewStr(SA + SB);
end;

function TBinExpr.Eval(F: TFrame): TValue;
var
  A, B: TValue;
  Mark: Integer;
  Ip: TLuaInterp;
begin
  A := L.Eval(F);
  if A.K >= vkStr then
  begin
    Mark := F.I.RootTop;
    F.I.PushRoot(A);               // A is held only here while the right operand runs
    B := R.Eval(F);
    F.I.RootTop := Mark;
  end
  else B := R.Eval(F);
  { fast paths }
  if (A.K = vkInt) and (B.K = vkInt) then
  begin
    case Op of
      OpAdd: begin Result.K := vkInt; Result.I := A.I + B.I; Exit; end;
      OpSub: begin Result.K := vkInt; Result.I := A.I - B.I; Exit; end;
      OpMul: begin Result.K := vkInt; Result.I := A.I * B.I; Exit; end;
      OpMod:
        if B.I > 0 then
        begin
          Result.K := vkInt; Result.I := A.I mod B.I;
          if Result.I < 0 then Inc(Result.I, B.I);
          Exit;
        end;
      OpEq: begin Result := MkBool(A.I = B.I); Exit; end;
      OpNe: begin Result := MkBool(A.I <> B.I); Exit; end;
      OpLt: begin Result := MkBool(A.I < B.I); Exit; end;
      OpLe: begin Result := MkBool(A.I <= B.I); Exit; end;
      OpGt: begin Result := MkBool(A.I > B.I); Exit; end;
      OpGe: begin Result := MkBool(A.I >= B.I); Exit; end;
    end;
  end
  else if (A.K = vkFloat) and (B.K = vkFloat) then
  begin
    case Op of
      OpAdd: begin Result.K := vkFloat; Result.N := A.N + B.N; Exit; end;
      OpSub: begin Result.K := vkFloat; Result.N := A.N - B.N; Exit; end;
      OpMul: begin Result.K := vkFloat; Result.N := A.N * B.N; Exit; end;
      OpDiv: begin Result.K := vkFloat; Result.N := A.N / B.N; Exit; end;
      OpGt: begin Result := MkBool(A.N > B.N); Exit; end;
      OpGe: begin Result := MkBool(A.N >= B.N); Exit; end;
      OpLt: begin Result := MkBool(A.N < B.N); Exit; end;
      OpLe: begin Result := MkBool(A.N <= B.N); Exit; end;
    end;
  end;
  if (Op = OpDiv) and (A.K in [vkInt, vkFloat]) and (B.K in [vkInt, vkFloat]) then
  begin
    Result.K := vkFloat;
    if A.K = vkInt then Result.N := A.I else Result.N := A.N;
    if B.K = vkInt then Result.N := Result.N / B.I else Result.N := Result.N / B.N;
    Exit;
  end;
  Ip := F.I;
  Ip.CurLine := Line;
  case Op of
    OpConcat:
      if (A.K in [vkStr, vkInt]) and (B.K in [vkStr, vkInt]) then Result := ConcatFast(Ip, A, B)
      else Result := Ip.Concat(A, B, L, R);
    OpEq: Result := MkBool(Ip.ValuesEqual(A, B));
    OpNe: Result := MkBool(not Ip.ValuesEqual(A, B));
    OpLt: Result := MkBool(Ip.LessThan(A, B));
    OpLe: Result := MkBool(Ip.LessEqual(A, B));
    OpGt: Result := MkBool(Ip.LessThan(B, A));
    OpGe: Result := MkBool(Ip.LessEqual(B, A));
  else
    Result := Ip.Arith(Op, A, B, L, R);
  end;
end;

function TLogicExpr.Eval(F: TFrame): TValue;
begin
  Result := L.Eval(F);
  if IsAnd then
  begin
    if Truthy(Result) then Result := R.Eval(F);
  end
  else if not Truthy(Result) then Result := R.Eval(F);
end;

function TUnExpr.Eval(F: TFrame): TValue;
var
  V, X, H: TValue;
  IA: Int64;
  Ip: TLuaInterp;
  Rs: TValArr;
begin
  V := E.Eval(F);
  Ip := F.I;
  case Op of
    OpNot: Result := MkBool(not Truthy(V));
    OpLen: begin Ip.CurLine := Line; Result := Ip.Len(V, E); end;
    OpNeg:
      begin
        if V.K = vkInt then Result := MkInt(-V.I)
        else if V.K = vkFloat then Result := MkFloat(-V.N)
        else
        begin
          Ip.CurLine := Line;
          if ToNumber(V, X) then
          begin
            if X.K = vkInt then Result := MkInt(-X.I) else Result := MkFloat(-X.N);
          end
          else
          begin
            H := Ip.MetaField(V, '__unm');
            if H.K = vkNil then Ip.RuntimeError('attempt to perform arithmetic on a ' + Ip.Describe(V, E));
            Rs := Ip.Call(H, [V, V]);
            if Length(Rs) > 0 then Result := Rs[0] else Result := NilValue;
          end;
        end;
      end;
    OpBnot:
      begin
        Ip.CurLine := Line;
        if ToNumber(V, X) then
        begin
          if not ToInteger(X, IA) then Ip.RuntimeError('number has no integer representation');
          Result := MkInt(not IA);
        end
        else
        begin
          H := Ip.MetaField(V, '__bnot');
          if H.K = vkNil then Ip.RuntimeError('attempt to perform bitwise operation on a ' + Ip.Describe(V, E));
          Rs := Ip.Call(H, [V, V]);
          if Length(Rs) > 0 then Result := Rs[0] else Result := NilValue;
        end;
      end;
  end;
end;

procedure AddMulti(F: TFrame; T: TLTable; var Idx: Int64; E: TExpr);
var
  Multi: TValArr;
  J: Integer;
begin
  Multi := E.EvalMulti(F);
  for J := 0 to Length(Multi) - 1 do begin T.SetInt(Idx, Multi[J]); Inc(Idx); end;
end;

function TTableExpr.Eval(F: TFrame): TValue;
var
  T: TLTable;
  Mark: Integer;
  I, N: Integer;
  K, V: TValue;
  Idx: Int64;
begin
  T := F.I.NewTable;
  Mark := F.I.RootTop;
  F.I.PushRoot(MkTable(T));        // the table under construction is held only here
  Idx := 1;
  N := Length(Items);
  for I := 0 to N - 1 do
  begin
    if Items[I].Key <> nil then
    begin
      K := Items[I].Key.Eval(F);
      V := Items[I].Val.Eval(F);
      if K.K = vkNil then begin F.I.CurLine := Line; F.I.RuntimeError('table index is nil'); end;
      if (K.K = vkFloat) and IsNan(K.N) then begin F.I.CurLine := Line; F.I.RuntimeError('table index is NaN'); end;
      T.SetV(K, V);
    end
    else if (I = N - 1) and Items[I].Val.IsMulti then
    begin
      AddMulti(F, T, Idx, Items[I].Val);
    end
    else
    begin
      V := Items[I].Val.Eval(F);
      T.SetInt(Idx, V);
      Inc(Idx);
    end;
  end;
  F.I.RootTop := Mark;
  Result := MkTable(T);
end;

{ ---------------- statements ---------------- }

function TBlockStmt.Exec(F: TFrame): TSig;
begin
  Result := ExecBody(F);
  if ClearHi > ClearLo then FillChar(F.Slots[ClearLo], (ClearHi - ClearLo) * SizeOf(TValue), 0);   // vkNil = 0
end;

function TBlockStmt.ExecBody(F: TFrame): TSig;
var
  I, J, N: Integer;
  Ip: TLuaInterp;
begin
  N := Length(Stmts);
  I := 0;
  Ip := F.I;
  while I < N do
  begin
    Ip.CurLine := Stmts[I].Line;
    Result := Stmts[I].Exec(F);
    if Result <> sgNone then
    begin
      if Result = sgGoto then
      begin
        for J := 0 to Length(LabelNames) - 1 do
          if LabelNames[J] = Ip.GotoLabel then
          begin
            I := LabelPos[J];
            Result := sgNone;
            Break;
          end;
        if Result = sgNone then begin Ip.Tick; Continue; end;
      end;
      Exit;
    end;
    Inc(I);
  end;
  Result := sgNone;
end;

function TExprStmt.Exec(F: TFrame): TSig;
begin
  if E is TCallExpr then TCallExpr(E).Eval(F)      // the fast path, results are dropped anyway
  else E.EvalMulti(F);
  Result := sgNone;
end;

function TLocalStmt.Exec(F: TFrame): TSig;
begin
  if (Length(Vars) = 1) and (Length(Exprs) = 1) then
  begin
    SetVar(F, Vars[0], Exprs[0].Eval(F));
    Result := sgNone;
  end
  else Result := ExecGeneral(F);
end;

function TLocalStmt.ExecGeneral(F: TFrame): TSig;
var
  I, NV: Integer;
  V: TValue;
  Vals: TValArr;
begin
  NV := Length(Vars);
  Vals := EvalList(F, Exprs);
  for I := 0 to NV - 1 do
  begin
    if I < Length(Vals) then V := Vals[I] else V := NilValue;
    SetVar(F, Vars[I], V);
  end;
  Result := sgNone;
end;

function TCloseStmt.Exec(F: TFrame): TSig;
var
  Ip: TLuaInterp;
  V, Err: TValue;
  Info: TVarInfo;
  Mark, SDepth: Integer;
  SProto: TFuncProto;

  procedure CallClose(const E: TValue);
  begin
    Ip.Call(Ip.MetaField(V, '__close'), [V, E]);
  end;
begin
  Ip := F.I;
  Decl.Exec(F);
  Info := Decl.CloseVar;
  if Info.Captured then V := TLCell(F.Slots[Info.Slot].P).V else V := F.Slots[Info.Slot];
  if not Truthy(V) then
  begin
    Result := Rest.Exec(F);
    Exit;
  end;
  Ip.CurLine := Line;
  if Ip.MetaField(V, '__close').K = vkNil then
    Ip.RuntimeError('variable ''' + Info.Name + ''' got a non-closable value');
  Mark := Ip.RootTop;
  SDepth := Ip.Depth;
  SProto := Ip.CurProto;
  try
    Result := Rest.Exec(F);
  except
    on E: ELuaError do
    begin
      Ip.Unwind(F, SDepth, Mark, SProto);
      Err := E.Value;
      Ip.PushRoot(Err);
      CallClose(Err);                     // an error raised here replaces the original one
      Ip.RootTop := Mark;
      raise;
    end;
  end;
  Ip.PushRoots(F.Ret);
  if F.RetSingle then Ip.PushRoot(F.RetV);   // results of a return are already evaluated; keep them while closing
  CallClose(NilValue);
  Ip.RootTop := Mark;
end;

function TLocalFuncStmt.Exec(F: TFrame): TSig;
var
  V: TValue;
begin
  SetVar(F, Info, NilValue);
  V := Fn.Eval(F);
  if Info.Captured then TLCell(F.Slots[Info.Slot].P).V := V else F.Slots[Info.Slot] := V;
  Result := sgNone;
end;

procedure TAssignStmt.Store(F: TFrame; T: TExpr; const V: TValue; const O, K: TValue);
var
  Ip: TLuaInterp;
  Info: TVarInfo;
begin
  Ip := F.I;
  if T is TLocalExpr then
  begin
    Info := TLocalExpr(T).Info;
    if Info.Captured then TLCell(F.Slots[Info.Slot].P).V := V else F.Slots[Info.Slot] := V;
  end
  else if T is TUpExpr then
    F.Cl.Ups[TUpExpr(T).Idx].V := V
  else if T is TGlobalExpr then
  begin
    if Ip.Globals.Meta = nil then Ip.Globals.SetV(TGlobalExpr(T).Key, V)
    else Ip.SetIndex(MkTable(Ip.Globals), TGlobalExpr(T).Key, V);
  end
  else
  begin
    Ip.CurLine := T.Line;
    Ip.SetIndex(O, K, V, TIndexExpr(T).Obj);
  end;
end;

function TAssignStmt.Exec(F: TFrame): TSig;
var
  V: TValue;
  Info: TVarInfo;
begin
  if Mode = 0 then
  begin
    Mode := 3;
    if (Length(Targets) = 1) and (Length(Exprs) = 1) then
    begin
      if Targets[0] is TLocalExpr then Mode := 1
      else if Targets[0] is TUpExpr then Mode := 2
      else if Targets[0] is TIndexExpr then Mode := 4;
    end;
  end;
  case Mode of
    1:
      begin
        V := Exprs[0].Eval(F);
        Info := TLocalExpr(Targets[0]).Info;
        if Info.Captured then TLCell(F.Slots[Info.Slot].P).V := V else F.Slots[Info.Slot] := V;
        Result := sgNone;
      end;
    2:
      begin
        V := Exprs[0].Eval(F);
        F.Cl.Ups[TUpExpr(Targets[0]).Idx].V := V;
        Result := sgNone;
      end;
    4: Result := ExecIndex(F);
  else
    Result := ExecGeneral(F);
  end;
end;

{ t[k] = v with one target: the object and key stay in Pascal variables while the value is evaluated, so they are rooted
  only when they are heap values (no managed locals here) }
function TAssignStmt.ExecIndex(F: TFrame): TSig;
var
  Ip: TLuaInterp;
  Os, Ks, V: TValue;
  Mark: Integer;
begin
  Ip := F.I;
  Mark := Ip.RootTop;
  Os := TIndexExpr(Targets[0]).Obj.Eval(F);
  Ip.PushRoot(Os);
  Ks := TIndexExpr(Targets[0]).Key.Eval(F);
  Ip.PushRoot(Ks);
  V := Exprs[0].Eval(F);
  if (Os.K = vkTable) and (TableOf(Os).Meta = nil) and (Ks.K = vkInt) then
    TableOf(Os).SetInt(Ks.I, V)
  else
  begin
    Ip.PushRoot(V);
    Store(F, Targets[0], V, Os, Ks);
  end;
  Ip.RootTop := Mark;
  Result := sgNone;
end;

function TAssignStmt.ExecGeneral(F: TFrame): TSig;
var
  I, NT, Mark: Integer;
  Vals: TValArr;
  Os, Ks: TValArr;
  V, Os1, Ks1: TValue;
begin
  NT := Length(Targets);
  Result := sgNone;
  if (NT = 1) and (Length(Exprs) = 1) then
  begin
    if Targets[0] is TIndexExpr then
    begin
      Mark := F.I.RootTop;
      Os1 := TIndexExpr(Targets[0]).Obj.Eval(F);
      F.I.PushRoot(Os1);
      Ks1 := TIndexExpr(Targets[0]).Key.Eval(F);
      F.I.PushRoot(Ks1);
      V := Exprs[0].Eval(F);
      F.I.PushRoot(V);
      if (Os1.K = vkTable) and (TableOf(Os1).Meta = nil) and (Ks1.K = vkInt) then
        TableOf(Os1).SetInt(Ks1.I, V)
      else
        Store(F, Targets[0], V, Os1, Ks1);
      F.I.RootTop := Mark;
    end
    else
      Store(F, Targets[0], Exprs[0].Eval(F), NilValue, NilValue);
    Exit;
  end;
  { general case: evaluate table and key expressions, then the values, then assign right to left }
  SetLength(Os, NT);
  SetLength(Ks, NT);
  Mark := F.I.RootTop;
  for I := 0 to NT - 1 do
    if Targets[I] is TIndexExpr then
    begin
      Os[I] := TIndexExpr(Targets[I]).Obj.Eval(F);
      F.I.PushRoot(Os[I]);
      Ks[I] := TIndexExpr(Targets[I]).Key.Eval(F);
      F.I.PushRoot(Ks[I]);
    end;
  Vals := EvalList(F, Exprs);
  F.I.PushRoots(Vals);
  for I := NT - 1 downto 0 do
  begin
    if I < Length(Vals) then V := Vals[I] else V := NilValue;
    Store(F, Targets[I], V, Os[I], Ks[I]);
  end;
  F.I.RootTop := Mark;
end;

function TIfStmt.Exec(F: TFrame): TSig;
var
  I: Integer;
begin
  for I := 0 to Length(Conds) - 1 do
    if Truthy(Conds[I].Eval(F)) then
    begin
      Result := Blocks[I].Exec(F);
      Exit;
    end;
  if ElseBlock <> nil then Result := ElseBlock.Exec(F) else Result := sgNone;
end;

function TWhileStmt.Exec(F: TFrame): TSig;
begin
  Result := sgNone;
  while Truthy(Cond.Eval(F)) do
  begin
    F.I.Tick;
    Result := Body.Exec(F);
    if Result = sgBreak then begin Result := sgNone; Exit; end;
    if Result <> sgNone then Exit;
  end;
end;

function TRepeatStmt.Exec(F: TFrame): TSig;
begin
  repeat
    F.I.Tick;
    Result := Body.Exec(F);
    if Result = sgBreak then begin Result := sgNone; Exit; end;
    if Result <> sgNone then Exit;
  until Truthy(Cond.Eval(F));
  Result := sgNone;
end;

procedure CheckForArgs(Ip: TLuaInterp; const A, B, C: TValue);
var
  X: TValue;
begin
  if not ToNumber(A, X) or (A.K = vkStr) then Ip.RuntimeError('bad ''for'' initial value (number expected, got ' + TypeName(A) + ')');
  if not ToNumber(B, X) or (B.K = vkStr) then Ip.RuntimeError('bad ''for'' limit (number expected, got ' + TypeName(B) + ')');
  if not ToNumber(C, X) or (C.K = vkStr) then Ip.RuntimeError('bad ''for'' step (number expected, got ' + TypeName(C) + ')');
end;

function TNumForStmt.Exec(F: TFrame): TSig;
var
  A, B, C: TValue;
  Ip: TLuaInterp;
  I0, Lim, St: Int64;
  Cnt: QWord;
  FI, FL, FS: Double;
  V: TValue;
begin
  Ip := F.I;
  Result := sgNone;
  A := Start.Eval(F);
  B := Stop.Eval(F);
  if Step <> nil then C := Step.Eval(F) else C := MkInt(1);
  Ip.CurLine := Line;
  if not ((A.K in [vkInt, vkFloat]) and (B.K in [vkInt, vkFloat]) and (C.K in [vkInt, vkFloat])) then CheckForArgs(Ip, A, B, C);
  if (A.K = vkInt) and (C.K = vkInt) then
  begin
    I0 := A.I; St := C.I;
    if St = 0 then Ip.RuntimeError('''for'' step is zero');
    { limit: clip a float limit to an integer }
    if B.K = vkInt then Lim := B.I
    else
    begin
      if IsNan(B.N) then Exit;
      if St > 0 then
      begin
        if B.N >= 9223372036854775808.0 then Lim := High(Int64)
        else if B.N < -9223372036854775808.0 then Exit
        else Lim := Trunc(FloorD(B.N));
      end
      else
      begin
        if B.N <= -9223372036854775808.0 then Lim := Low(Int64)
        else if B.N >= 9223372036854775808.0 then Exit
        else Lim := Trunc(CeilD(B.N));
      end;
    end;
    if St > 0 then begin if I0 > Lim then Exit; Cnt := (QWord(Lim) - QWord(I0)) div QWord(St); end
    else begin if I0 < Lim then Exit; Cnt := (QWord(I0) - QWord(Lim)) div (QWord(-(St + 1)) + 1); end;
    while True do
    begin
      Ip.Tick;
      SetVar(F, Var_, MkInt(I0));
      Result := Body.Exec(F);
      if Result = sgBreak then begin Result := sgNone; Exit; end;
      if Result <> sgNone then Exit;
      if Cnt = 0 then Break;
      Dec(Cnt);
      Inc(I0, St);
    end;
    Exit;
  end;
  { float loop }
  ToFloat(A, FI); ToFloat(B, FL); ToFloat(C, FS);
  if FS = 0 then Ip.RuntimeError('''for'' step is zero');
  while (FS > 0) and (FI <= FL) or (FS < 0) and (FI >= FL) do
  begin
    Ip.Tick;
    V := MkFloat(FI);
    SetVar(F, Var_, V);
    Result := Body.Exec(F);
    if Result = sgBreak then begin Result := sgNone; Exit; end;
    if Result <> sgNone then Exit;
    FI := FI + FS;
  end;
end;

function TGenForStmt.Exec(F: TFrame): TSig;
var
  Mark: Integer;
  Init, R: TValArr;
  Fn, S, Ctl: TValue;
  Ip: TLuaInterp;
  I: Integer;
  T: TLTable;
  Idx: Integer;
  K, V: TValue;
  Fast: Boolean;
  Found: Boolean;
begin
  Ip := F.I;
  Result := sgNone;
  Init := EvalList(F, Exprs);
  Fn := NilValue; S := NilValue; Ctl := NilValue;
  if Length(Init) > 0 then Fn := Init[0];
  if Length(Init) > 1 then S := Init[1];
  if Length(Init) > 2 then Ctl := Init[2];
  Fast := (Fn.K = vkFunc) and (TLFunc(Fn.P) = Ip.NextFn) and (S.K = vkTable) and (Ctl.K = vkNil);
  Mark := Ip.RootTop;
  Ip.PushRoot(Fn); Ip.PushRoot(S); Ip.PushRoot(Ctl);      // the loop state lives only in this procedure
  try
  if Fast then
  begin
    { pairs(t) over a table: walk it directly (a change to other keys during the walk is as undefined as in Lua) }
    T := TableOf(S);
    Idx := 0;
    while T.Next(Idx, K, V) do
    begin
      Ip.Tick;
      SetVar(F, Vars[0], K);
      if Length(Vars) > 1 then SetVar(F, Vars[1], V);
      for I := 2 to Length(Vars) - 1 do SetVar(F, Vars[I], NilValue);
      Result := Body.Exec(F);
      if Result = sgBreak then begin Result := sgNone; Exit; end;
      if Result <> sgNone then Exit;
    end;
    Found := True;
    Exit;
  end;
  while True do
  begin
    Ip.Tick;
    Ip.CurLine := Line;
    if (Fn.K <> vkFunc) and (Ip.MetaField(Fn, '__call').K = vkNil) then
      Ip.RuntimeError('attempt to call a ' + TypeName(Fn) + ' value');
    R := Ip.Call(Fn, [S, Ctl]);
    if (Length(R) = 0) or (R[0].K = vkNil) then Exit;
    Ctl := R[0];
    Ip.Roots[Mark + 2] := Ctl;
    for I := 0 to Length(Vars) - 1 do
      if I < Length(R) then SetVar(F, Vars[I], R[I]) else SetVar(F, Vars[I], NilValue);
    Result := Body.Exec(F);
    if Result = sgBreak then begin Result := sgNone; Exit; end;
    if Result <> sgNone then Exit;
  end;
  finally
    Ip.RootTop := Mark;
  end;
end;

function TReturnStmt.Exec(F: TFrame): TSig;
begin
  if (Length(Exprs) = 1) and not Exprs[0].IsMulti then
  begin
    F.RetV := Exprs[0].Eval(F);
    F.RetSingle := True;
  end
  else F.Ret := EvalList(F, Exprs);
  Result := sgReturn;
end;

function TBreakStmt.Exec(F: TFrame): TSig;
begin
  Result := sgBreak;
end;

function TGotoStmt.Exec(F: TFrame): TSig;
begin
  F.I.GotoLabel := LabelName;
  Result := sgGoto;
end;

end.
