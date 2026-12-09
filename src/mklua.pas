{ SPDX-License-Identifier: GPL-3.0-or-later }
unit mklua;
{ MKLua: the embedding API.  A host gives a session a terminal (TMKTerm) and a file harness (TMKFiles); nothing else of the
  outside world is reachable from a script.

    S := TLuaSession.Create(Term, Files);
    if S.LoadSource(Text, 'name') then How := S.Run;     // rrEnd, rrError, rrLimit, rrBreak, rrHalt
    S.RequestBreak;                                       // from another thread
}
{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, Math, lua_value, lua_defs, lua_harness, lua_interp, lua_lexer, lua_lib, MKPlat;

const
  NoThreadsMaxDepth = 2000;      // -dMKLUA_NOTHREADS: the deepest Lua recursion that fits the usual 8 MB main stack

type
  TRunResult = (rrEnd, rrError, rrLimit, rrBreak, rrHalt);

  TLuaSession = class;

{$IFNDEF MKLUA_NOTHREADS}
  { the script runs on a thread of its own: Lua calls nest on the native stack, so the stack is sized to the depth limit }
  TRunThread = class(TThread)
  private
    FSession: TLuaSession;
  protected
    procedure Execute; override;
  public
    constructor Create(ASession: TLuaSession; StackSize: SizeUInt);
  end;
{$ENDIF}

  TLuaSession = class
  private
    FResult: TRunResult;
    FInterp: TLuaInterp;
    FMain: TValue;
    FLoaded: Boolean;
    FExitCode: Integer;
    FLastError: string;
    FScriptName: string;
    FReport: Boolean;
    procedure ReportResult;
    function GetOnYield: TThreadMethod;
    procedure SetOnYield(Value: TThreadMethod);
    procedure RunBody;
    function GetParams: TStringList;
    function GetLimits: TLuaLimits;
    procedure SetLimits(const L: TLuaLimits);
  public
    constructor Create(ATerm: TMKTerm; AFiles: TMKFiles);
    destructor Destroy; override;
    function LoadSource(const Source: RawByteString; const Name: string = 'input'): Boolean;
    function LoadFile(const FileName: string): Boolean;
    function Run: TRunResult;
    procedure RequestBreak;
    property Limits: TLuaLimits read GetLimits write SetLimits;
    { what term.size() reports (the terminal harness cannot be asked): default 80 x 25 }
    procedure SetScreenSize(Cols, Rows: Integer);
    property ExitCode: Integer read FExitCode;
    property LastError: string read FLastError;       // the compile error or the run-time error text
    property Interp: TLuaInterp read FInterp;
    { the arguments of the script: arg[1..n] and the varargs of the main chunk }
    property Params: TStringList read GetParams;
    { called every few thousand steps, and while the script waits (term.sleep, term.getkey), on the thread that runs it: the host
      checks Ctrl-C, carrier and idle time there and calls RequestBreak }
    property OnYield: TThreadMethod read GetOnYield write SetOnYield;
    { write a run-time error, a limit or an interrupt to the terminal when Run ends (as mkpascal does); off: LastError only }
    property ReportErrors: Boolean read FReport write FReport;
  end;

implementation

constructor TLuaSession.Create(ATerm: TMKTerm; AFiles: TMKFiles);
begin
  inherited Create;
  FInterp := TLuaInterp.Create(ATerm, AFiles);
  FInterp.Limits.MaxDepth := 12000;
  if GetEnvironmentVariable('MKLUA_DEPTH') <> '' then FInterp.Limits.MaxDepth := StrToInt(GetEnvironmentVariable('MKLUA_DEPTH'));
  if GetEnvironmentVariable('MKLUA_GCSTRESS') <> '' then FInterp.SetGCStress(True);
  OpenLibs(FInterp);
end;

destructor TLuaSession.Destroy;
begin
  CloseAllFiles(FInterp);
  FInterp.Free;
  inherited Destroy;
end;

function TLuaSession.GetLimits: TLuaLimits;
begin
  Result := FInterp.Limits;
end;

procedure TLuaSession.SetLimits(const L: TLuaLimits);
begin
  FInterp.Limits := L;
  FInterp.Heap.MaxBytes := L.MaxBytes;
end;

function TLuaSession.LoadSource(const Source: RawByteString; const Name: string): Boolean;
var
  Err: string;
begin
  FLastError := '';
  FScriptName := Name;
  FLoaded := lua_lib.LoadSource(FInterp, Source, Name, FMain, Err);
  if not FLoaded then FLastError := Err;
  Result := FLoaded;
end;

function TLuaSession.LoadFile(const FileName: string): Boolean;
var
  Src: RawByteString;
begin
  try
    Src := FInterp.Files.ReadFile(FileName);
  except
    on E: EMKFile do begin FLastError := 'cannot open ' + FileName; Result := False; Exit; end;
  end;
  Result := LoadSource(Src, FileName);
end;

function TLuaSession.GetParams: TStringList;
begin
  Result := FInterp.Params;
end;

function TLuaSession.GetOnYield: TThreadMethod;
begin
  Result := FInterp.OnYield;
end;

procedure TLuaSession.SetOnYield(Value: TThreadMethod);
begin
  FInterp.OnYield := Value;
end;

procedure TLuaSession.ReportResult;
begin
  case FResult of
    rrError: FInterp.Term.Write(#13#10 + FLastError + #13#10);
    rrLimit: FInterp.Term.Write(#13#10'Limit reached: ' + FLastError + #13#10);
    rrBreak: FInterp.Term.Write(#13#10'Program interrupted.'#13#10);
  end;
end;

procedure TLuaSession.SetScreenSize(Cols, Rows: Integer);
begin
  FInterp.ScreenW := Cols;
  FInterp.ScreenH := Rows;
end;

procedure TLuaSession.RequestBreak;
begin
  FInterp.RequestBreak;
end;

{$IFNDEF MKLUA_NOTHREADS}
constructor TRunThread.Create(ASession: TLuaSession; StackSize: SizeUInt);
begin
  FSession := ASession;
  inherited Create(True, StackSize);
end;

procedure TRunThread.Execute;
begin
  FSession.RunBody;
end;

const
  StackPerLevel = 4096;      // native stack reserved per nested Lua call (measured use is about 1 KB)
{$ENDIF}

{$IFDEF MKLUA_NOTHREADS}
function TLuaSession.Run: TRunResult;
begin
  { no threads: the script runs on the calling thread, whose stack is fixed by the system (8 MB on Linux), so the depth is capped }
  if (FInterp.Limits.MaxDepth <= 0) or (FInterp.Limits.MaxDepth > NoThreadsMaxDepth) then
    FInterp.Limits.MaxDepth := NoThreadsMaxDepth;
  FResult := rrEnd;
  RunBody;
  Result := FResult;
end;
{$ELSE}
function TLuaSession.Run: TRunResult;
var
  T: TRunThread;
  Stack: SizeUInt;
begin
  Stack := SizeUInt(FInterp.Limits.MaxDepth) * StackPerLevel + 8 * 1024 * 1024;
  FResult := rrEnd;
  T := TRunThread.Create(Self, Stack);
  try
    T.Start;
    T.WaitFor;
  finally
    T.Free;
  end;
  Result := FResult;
end;
{$ENDIF}

procedure TLuaSession.RunBody;
var
  Args: TValArr;
  I: Integer;
  Mask: TFPUExceptionMask;
  ArgT: TLTable;
begin
  FExitCode := 0;
  FLastError := '';
  FResult := rrEnd;
  if not FLoaded then begin FResult := rrError; Exit; end;
  Mask := GetExceptionMask;
  SetExceptionMask([exInvalidOp, exDenormalized, exZeroDivide, exOverflow, exUnderflow, exPrecision]);
  FInterp.StartMs := MKTicks;
  FInterp.Ticks := 0;
  FInterp.Depth := 0;
  FInterp.DepthLimit := FInterp.Limits.MaxDepth;
  ArgT := FInterp.NewTable;
  for I := 0 to FInterp.Params.Count - 1 do ArgT.SetInt(I + 1, FInterp.NewStr(FInterp.Params[I]));
  ArgT.SetInt(0, FInterp.NewStr(FScriptName));
  FInterp.SetField(FInterp.Globals, 'arg', MkTable(ArgT));
  SetLength(Args, FInterp.Params.Count);
  for I := 0 to FInterp.Params.Count - 1 do Args[I] := FInterp.NewStr(FInterp.Params[I]);
  try
    try
      FInterp.Call(FMain, Args);
    except
      on E: ELuaError do begin FResult := rrError; FLastError := E.Message; end;
      on E: EMKHalt do begin FResult := rrHalt; FExitCode := E.Code; end;
      on E: EMKLimit do begin FResult := rrLimit; FLastError := E.Message; end;
      on E: EMKBreak do begin FResult := rrBreak; FLastError := 'interrupted'; end;
      on E: Exception do begin FResult := rrError; FLastError := 'internal error: ' + E.ClassName + ': ' + E.Message; end;
    end;
    FInterp.Unwind(nil, 0, 0, nil);
    if FResult in [rrEnd, rrError] then
      try
        FInterp.CloseState;               // the __gc metamethods of everything still alive, as lua_close does
      except
        on E: Exception do ;
      end;
    if FReport then
      try ReportResult; except on E: Exception do ; end;
  finally
    FInterp.Unwind(nil, 0, 0, nil);
    SetExceptionMask(Mask);
    CloseAllFiles(FInterp);
  end;
end;

end.
