{ SPDX-License-Identifier: GPL-3.0-or-later }
unit lua_co;
{ Coroutines, one thread per coroutine.  Exactly one thread runs at any time: resume hands control to the coroutine's thread
  and blocks until it yields, returns or fails; yield does the reverse.  The interpreter state that belongs to a flow of control
  (Depth, CallStack, CurChunk, CurLine, DepthLimit) is saved by each side around its wait and restored when it wakes. }
{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, Math, SyncObjs, lua_value, lua_defs, lua_interp, lua_args;

procedure OpenCoroutineLib(L: TLuaInterp);

implementation

type
  TCoStatus = (csSuspended, csRunning, csNormal, csDead);

  ECoKill = class(Exception);      // unwinds the thread of a coroutine that is being discarded; never caught by Lua code

  TCoroutine = class;

  TCoThread = class(TThread)
  public
    Co: TCoroutine;
    constructor Create(ACo: TCoroutine; StackSize: SizeUInt);
    procedure Execute; override;
  end;

  TCoroutine = class(TLObj)
  public
    Interp: TLuaInterp;
    Fn: TValue;
    Status: TCoStatus;
    Thread: TCoThread;
    Started, Finished, Killing: Boolean;
    ResumeEv, YieldEv: TEvent;
    Transfer: TValArr;           // values passed by resume/yield/return
    ErrValue: TValue;
    HasError: Boolean;
    PendingExc: Exception;       // EMKLimit/EMKBreak/EMKHalt raised inside, re-raised in the resumer
    Resumer: TCoroutine;         // the coroutine that resumed this one (nil = main)
    IsMain: Boolean;
    SvFrame: TFrame;             // the flow of this coroutine while it is not running (for the collector)
    SvRoots: TValArr;
    SvTop: Integer;
    HasSaved: Boolean;
    constructor Create(AInterp: TLuaInterp);
    destructor Destroy; override;
    procedure MarkChildren(H: TLuaHeap); override;
    procedure Release; override;
    function ByteSize: Integer; override;
  end;

  TCoState = class
  public
    Current: TCoroutine;          // nil = the main flow
    All: TList;
    MainCo: TCoroutine;
    MainFrame: TFrame;
    MainRoots: TValArr;
    MainTop: Integer;
    constructor Create;
    destructor Destroy; override;
  end;

constructor TCoState.Create;
begin
  inherited Create;
  All := TList.Create;
end;

destructor TCoState.Destroy;
begin
  All.Free;
  inherited Destroy;
end;

constructor TCoroutine.Create(AInterp: TLuaInterp);
begin
  inherited Create;
  Interp := AInterp;
  ResumeEv := TEvent.Create(nil, False, False, '');
  YieldEv := TEvent.Create(nil, False, False, '');
end;

procedure TCoroutine.MarkChildren(H: TLuaHeap);
var
  I: Integer;
begin
  H.MarkValue(Fn);
  H.MarkValue(ErrValue);
  for I := 0 to High(Transfer) do H.MarkValue(Transfer[I]);
  if HasSaved then Interp.MarkFlow(SvFrame, SvRoots, SvTop);
end;

function TCoroutine.ByteSize: Integer;
begin
  Result := 64 * 1024;           // charged like the stack of its thread
end;

procedure KillCo(L: TLuaInterp; Co: TCoroutine); forward;

{ Called when the collector finds the coroutine unreachable (or when the heap is destroyed, after Shutdown): a suspended one
  still has a thread with a stack that must be unwound. }
procedure TCoroutine.Release;
var
  St: TCoState;
begin
  St := TCoState(Interp.CoState);
  if St = nil then Exit;
  St.All.Remove(Self);
  if Started and not Finished then KillCo(Interp, Self);
end;

destructor TCoroutine.Destroy;
begin
  PendingExc.Free;
  ResumeEv.Free;
  YieldEv.Free;
  inherited Destroy;
end;

constructor TCoThread.Create(ACo: TCoroutine; StackSize: SizeUInt);
begin
  Co := ACo;
  FreeOnTerminate := False;
  inherited Create(True, StackSize);
end;

function State(L: TLuaInterp): TCoState;
begin
  Result := TCoState(L.CoState);
end;

procedure TCoThread.Execute;
var
  L: TLuaInterp;
  R: TValArr;
  Mask: TFPUExceptionMask;
begin
  L := Co.Interp;
  Mask := GetExceptionMask;
  SetExceptionMask([exInvalidOp, exDenormalized, exZeroDivide, exOverflow, exUnderflow, exPrecision]);
  try
    try
      L.Depth := 0;
      SetLength(L.CallStack, 0);
      R := L.Call(Co.Fn, Co.Transfer);
      Co.Transfer := R;
    except
      on E: ELuaError do begin Co.HasError := True; Co.ErrValue := E.Value; end;
      on E: ECoKill do ;
      on E: EMKHalt do Co.PendingExc := EMKHalt.CreateCode(E.Code);
      on E: EMKLimit do Co.PendingExc := EMKLimit.Create(E.Message);
      on E: EMKBreak do Co.PendingExc := EMKBreak.Create(E.Message);
      on E: Exception do begin Co.HasError := True; Co.ErrValue := L.NewStr('internal error: ' + E.Message); end;
    end;
  finally
    L.Unwind(nil, 0, 0, nil);
    SetExceptionMask(Mask);
    Co.Status := csDead;
    Co.Finished := True;
    Co.HasSaved := False;          // its frames are gone
    Co.YieldEv.SetEvent;
  end;
end;

{ ---- the two sides of a switch ---- }

type
  TSaved = record
    Depth, DepthLimit, CurLine: Integer;
    CallStack: array of TCallInfo;
    CurProto: TFuncProto;
    Cur: TCoroutine;
    Frame: TFrame;
    Roots: TValArr;
    Top: Integer;
  end;

procedure SaveFlow(L: TLuaInterp; out S: TSaved);
begin
  S.Depth := L.Depth; S.DepthLimit := L.DepthLimit; S.CurLine := L.CurLine;
  S.CallStack := L.CallStack; S.CurProto := L.CurProto;
  S.Cur := State(L).Current;
  S.Frame := L.CurFrame; S.Roots := L.Roots; S.Top := L.RootTop;
  { publish it where the collector looks for the flows that are not running }
  if S.Cur <> nil then
  begin
    S.Cur.SvFrame := S.Frame; S.Cur.SvRoots := S.Roots; S.Cur.SvTop := S.Top; S.Cur.HasSaved := True;
  end
  else
  begin
    State(L).MainFrame := S.Frame; State(L).MainRoots := S.Roots; State(L).MainTop := S.Top;
  end;
end;

procedure RestoreFlow(L: TLuaInterp; const S: TSaved);
begin
  L.Depth := S.Depth; L.DepthLimit := S.DepthLimit; L.CurLine := S.CurLine;
  L.CallStack := S.CallStack; L.CurProto := S.CurProto;
  State(L).Current := S.Cur;
  L.CurFrame := S.Frame; L.Roots := S.Roots; L.RootTop := S.Top;
  if S.Cur <> nil then S.Cur.HasSaved := False
  else begin State(L).MainFrame := nil; State(L).MainRoots := nil; State(L).MainTop := 0; end;
end;

function CoDepth(L: TLuaInterp): Integer;
begin
  Result := L.Limits.MaxCoDepth;
  if Result <= 0 then Result := 400;
end;

{ run Co until it yields or ends; returns True when it ended or yielded normally, False when it raised a Lua error }
function Resume(L: TLuaInterp; Co: TCoroutine; const Args: TValArr; out Res: TValArr; out Err: TValue): Boolean;
var
  Sv: TSaved;
  St: TCoState;
  Prev: TCoroutine;
  Exc: Exception;
begin
  St := State(L);
  Prev := St.Current;
  SaveFlow(L, Sv);
  if Prev <> nil then Prev.Status := csNormal;
  Co.Status := csRunning;
  Co.Resumer := Prev;
  Co.Transfer := Args;
  St.Current := Co;
  L.DepthLimit := CoDepth(L);
  L.Depth := 0;
  if not Co.Started then
  begin
    L.CurFrame := nil; L.Roots := nil; L.RootTop := 0;
    Co.Started := True;
    Co.Thread := TCoThread.Create(Co, SizeUInt(CoDepth(L)) * 4096 + 512 * 1024);
    Co.Thread.Start;
  end
  else
    Co.ResumeEv.SetEvent;
  Co.YieldEv.WaitFor(INFINITE);
  if Co.Finished and (Co.Thread <> nil) then begin Co.Thread.WaitFor; FreeAndNil(Co.Thread); end;
  RestoreFlow(L, Sv);
  if Prev <> nil then Prev.Status := csRunning;
  St.Current := Prev;
  if Co.PendingExc <> nil then
  begin
    Exc := Co.PendingExc;
    Co.PendingExc := nil;
    raise Exc;
  end;
  if Co.HasError then
  begin
    Co.HasError := False;
    Err := Co.ErrValue;
    Res := nil;
    Result := False;
    Exit;
  end;
  Res := Co.Transfer;
  Co.Transfer := nil;
  Result := True;
end;

function DoYield(L: TLuaInterp; const Args: TValArr): TValArr;
var
  Sv: TSaved;
  St: TCoState;
  Co: TCoroutine;
begin
  St := State(L);
  Co := St.Current;
  if Co = nil then L.RuntimeError('attempt to yield from outside a coroutine');
  SaveFlow(L, Sv);
  Co.Transfer := Args;
  Co.Status := csSuspended;
  Co.YieldEv.SetEvent;
  Co.ResumeEv.WaitFor(INFINITE);
  RestoreFlow(L, Sv);
  if Co.Killing then raise ECoKill.Create('coroutine closed');      // unwinds on its own frames; the killer restores its flow afterwards
  St.Current := Co;
  Result := Co.Transfer;
  Co.Transfer := nil;
end;

procedure KillCo(L: TLuaInterp; Co: TCoroutine);
var
  Sv: TSaved;
begin
  if Co.Started and not Co.Finished then
  begin
    SaveFlow(L, Sv);
    Co.Killing := True;
    Co.ResumeEv.SetEvent;
    Co.Thread.WaitFor;
    RestoreFlow(L, Sv);
  end;
  Co.Status := csDead;
  if Co.Thread <> nil then FreeAndNil(Co.Thread);
end;

procedure GCMark(L: TLuaInterp);
var
  St: TCoState;
  Co: TCoroutine;
begin
  St := State(L);
  if St = nil then Exit;
  if St.MainCo <> nil then L.Heap.MarkObj(St.MainCo);
  if St.Current <> nil then
  begin
    L.MarkFlow(St.MainFrame, St.MainRoots, St.MainTop);
    { the running coroutine and the ones that resumed it (their flows are saved in them) }
    Co := St.Current;
    while Co <> nil do
    begin
      L.Heap.MarkObj(Co);
      Co := Co.Resumer;
    end;
  end;
end;

procedure Shutdown(L: TLuaInterp);
var
  St: TCoState;
  I: Integer;
begin
  St := State(L);
  if St = nil then Exit;
  for I := 0 to St.All.Count - 1 do KillCo(L, TCoroutine(St.All[I]));
  L.CoState := nil;
  St.Free;
end;

{ ---- the library ---- }

function CoValue(Co: TCoroutine): TValue;
begin
  Result.K := vkThread;
  Result.P := Co;
end;

function CheckCo(L: TLuaState; const A: TValArr; I: Integer; const Fn: string): TCoroutine;
begin
  if Arg(A, I).K <> vkThread then TypeError(L, I, Fn, 'thread', A);
  Result := TCoroutine(A[I].P);
end;

function NewCo(L: TLuaInterp; const F: TValue): TCoroutine;
begin
  Result := TCoroutine.Create(L);
  L.Heap.Add(Result, 64 * 1024);      // charged like the stack of its thread, so MaxBytes bounds the number of coroutines
  if (L.Heap.MaxBytes > 0) and (L.Heap.Bytes > L.Heap.MaxBytes) then raise EMKLimit.Create('memory limit');
  Result.Fn := F;
  Result.Status := csSuspended;
  State(L).All.Add(Result);
end;

function CoCreate(L: TLuaState; const A: TValArr): TValArr;
begin
  if Arg(A, 0).K <> vkFunc then TypeError(L, 0, 'create', 'function', A);
  Result := [CoValue(NewCo(TLuaInterp(L), A[0]))];
end;

function CoResume(L: TLuaState; const A: TValArr): TValArr;
var
  Ip: TLuaInterp;
  Co: TCoroutine;
  R: TValArr;
  E: TValue;
  I: Integer;
begin
  Ip := TLuaInterp(L);
  Co := CheckCo(L, A, 0, 'resume');
  if Co.Status <> csSuspended then
  begin
    if Co.Status = csDead then Result := [MkBool(False), Ip.NewStr('cannot resume dead coroutine')]
    else if Co.Status = csRunning then Result := [MkBool(False), Ip.NewStr('cannot resume non-suspended coroutine')]
    else Result := [MkBool(False), Ip.NewStr('cannot resume non-suspended coroutine')];
    Exit;
  end;
  if Resume(Ip, Co, Copy(A, 1, Length(A) - 1), R, E) then
  begin
    SetLength(Result, Length(R) + 1);
    Result[0] := MkBool(True);
    for I := 0 to High(R) do Result[I + 1] := R[I];
  end
  else Result := [MkBool(False), E];
end;

function CoYield(L: TLuaState; const A: TValArr): TValArr;
begin
  Result := DoYield(TLuaInterp(L), A);
end;

function CoStatus(L: TLuaState; const A: TValArr): TValArr;
const
  Names: array[TCoStatus] of string = ('suspended', 'running', 'normal', 'dead');
var
  Co: TCoroutine;
begin
  Co := CheckCo(L, A, 0, 'status');
  Result := [L.NewStr(Names[Co.Status])];
end;

function CoIsYieldable(L: TLuaState; const A: TValArr): TValArr;
begin
  Result := [MkBool(State(TLuaInterp(L)).Current <> nil)];
end;

function CoRunning(L: TLuaState; const A: TValArr): TValArr;
var
  St: TCoState;
begin
  St := State(TLuaInterp(L));
  if St.Current <> nil then Result := [CoValue(St.Current), MkBool(False)]
  else
  begin
    if St.MainCo = nil then
    begin
      St.MainCo := NewCo(TLuaInterp(L), NilValue);
      TLuaInterp(L).Heap.Pin(St.MainCo);
      St.MainCo.IsMain := True;
      St.MainCo.Status := csRunning;
      St.MainCo.Started := True;
      St.MainCo.Finished := True;
    end;
    Result := [CoValue(St.MainCo), MkBool(True)];
  end;
end;

function WrapCall(L: TLuaState; const A: TValArr): TValArr;
var
  Ip: TLuaInterp;
  Co: TCoroutine;
  R: TValArr;
  E: TValue;
begin
  Ip := TLuaInterp(L);
  Co := TCoroutine(Ip.CurNative.Vals[0].P);
  if Co.Status <> csSuspended then
  begin
    if Co.Status = csDead then Ip.RuntimeError('cannot resume dead coroutine')
    else Ip.RuntimeError('cannot resume non-suspended coroutine');
  end;
  if Resume(Ip, Co, A, R, E) then Result := R
  else
  begin
    if E.K = vkStr then ;      // real Lua prepends position information to string errors; we pass the value on unchanged
    Ip.ThrowValue(E);
  end;
end;

function CoWrap(L: TLuaState; const A: TValArr): TValArr;
var
  Ip: TLuaInterp;
  Co: TCoroutine;
  F: TLFunc;
begin
  Ip := TLuaInterp(L);
  if Arg(A, 0).K <> vkFunc then TypeError(L, 0, 'wrap', 'function', A);
  Co := NewCo(Ip, A[0]);
  F := Ip.NewNative('wrap', @WrapCall);
  F.Vals := [CoValue(Co)];
  Result := [MkFunc(F)];
end;

function CoClose(L: TLuaState; const A: TValArr): TValArr;
var
  Co: TCoroutine;
begin
  Co := CheckCo(L, A, 0, 'close');
  case Co.Status of
    csSuspended:
      begin
        KillCo(TLuaInterp(L), Co);
        Result := [MkBool(True)];
      end;
    csDead: Result := [MkBool(True)];
  else
    if Co.Status = csRunning then L.RuntimeError('cannot close a running coroutine')
    else L.RuntimeError('cannot close a normal coroutine');
  end;
end;

procedure OpenCoroutineLib(L: TLuaInterp);
var
  T: TLTable;
begin
  L.CoState := TCoState.Create;
  L.OnShutdown := @Shutdown;
  L.GCHook := @GCMark;
  T := L.NewTable;
  L.Reg(T, 'create', @CoCreate);
  L.Reg(T, 'resume', @CoResume);
  L.Reg(T, 'yield', @CoYield);
  L.Reg(T, 'status', @CoStatus);
  L.Reg(T, 'isyieldable', @CoIsYieldable);
  L.Reg(T, 'running', @CoRunning);
  L.Reg(T, 'wrap', @CoWrap);
  L.Reg(T, 'close', @CoClose);
  L.SetField(L.Globals, 'coroutine', MkTable(T));
end;

end.
