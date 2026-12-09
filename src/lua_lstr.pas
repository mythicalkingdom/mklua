{ SPDX-License-Identifier: GPL-3.0-or-later }
unit lua_lstr;
{ The string library: byte char find format gmatch gmatch gsub len lower match rep reverse sub upper,
  with Lua patterns (a port of the matcher of lstrlib.c). }
{$mode objfpc}{$H+}

interface

uses
  SysUtils, StrUtils, Math, lua_value, lua_interp, lua_args, lua_fmt, lua_pack;

procedure OpenStringLib(L: TLuaInterp);
procedure OpenUtf8Lib(L: TLuaInterp);

implementation

const
  MaxCaptures = 32;
  CapUnfinished = -1;
  CapPosition = -2;
  MaxMatchDepth = 200;

type
  TMatcher = class
  public
    L: TLuaInterp;
    Src, Pat: RawByteString;
    SL, PL: Integer;
    Level: Integer;
    CapInit: array[0..MaxCaptures - 1] of Integer;
    CapLen: array[0..MaxCaptures - 1] of Integer;
    Depth: Integer;
    Calls: Integer;
    procedure Err(const Msg: string);
    function ClassEnd(P: Integer): Integer;
    function MatchClass(C: Byte; Cl: Byte): Boolean;
    function MatchBracket(C: Byte; P, EC: Integer): Boolean;
    function SingleMatch(S, P, EP: Integer): Boolean;
    function MatchBalance(S, P: Integer): Integer;
    function MaxExpand(S, P, EP: Integer): Integer;
    function MinExpand(S, P, EP: Integer): Integer;
    function StartCapture(S, P, What: Integer): Integer;
    function EndCapture(S, P: Integer): Integer;
    function MatchCapture(S: Integer; Lc: Byte): Integer;
    function DoMatch(S, P: Integer): Integer;
    function CaptureToClose: Integer;
    function CheckCapture(Lc: Byte): Integer;
    procedure Reset;
    function GetCapture(I, S, E: Integer): TValue;
    function NumCaptures(Whole: Boolean): Integer;
  end;

procedure TMatcher.Err(const Msg: string);
begin
  L.RuntimeError(Msg);
end;

procedure TMatcher.Reset;
begin
  Level := 0;
  Depth := 0;
end;

function TMatcher.ClassEnd(P: Integer): Integer;
var
  C: Byte;
begin
  if P >= PL then Err('malformed pattern (ends with ''%'')');
  C := Ord(Pat[P + 1]);
  Inc(P);
  if C = Ord('%') then
  begin
    if P >= PL then Err('malformed pattern (ends with ''%'')');
    Result := P + 1;
    Exit;
  end;
  if C = Ord('[') then
  begin
    if (P < PL) and (Pat[P + 1] = '^') then Inc(P);
    repeat
      if P >= PL then Err('malformed pattern (missing '']'')');
      C := Ord(Pat[P + 1]);
      Inc(P);
      if (C = Ord('%')) and (P < PL) then Inc(P);
    until (P < PL) and (Pat[P + 1] = ']');
    Result := P + 1;
    Exit;
  end;
  Result := P;
end;

function TMatcher.MatchClass(C: Byte; Cl: Byte): Boolean;
var
  Lw: Byte;
  Res: Boolean;
begin
  if (Cl >= 65) and (Cl <= 90) then Lw := Cl + 32 else Lw := Cl;
  case Chr(Lw) of
    'a': Res := Chr(C) in ['a'..'z', 'A'..'Z'];
    'c': Res := (C < 32) or (C = 127);
    'd': Res := Chr(C) in ['0'..'9'];
    'g': Res := (C > 32) and (C < 127);
    'l': Res := Chr(C) in ['a'..'z'];
    'p': Res := (C > 32) and (C < 127) and not (Chr(C) in ['a'..'z', 'A'..'Z', '0'..'9']);
    's': Res := Chr(C) in [' ', #9, #10, #11, #12, #13];
    'u': Res := Chr(C) in ['A'..'Z'];
    'w': Res := Chr(C) in ['a'..'z', 'A'..'Z', '0'..'9'];
    'x': Res := Chr(C) in ['0'..'9', 'a'..'f', 'A'..'F'];
  else
    Result := Cl = C;
    Exit;
  end;
  if Chr(Cl) in ['A'..'Z'] then Res := not Res;
  Result := Res;
end;

function TMatcher.MatchBracket(C: Byte; P, EC: Integer): Boolean;
var
  Sig: Boolean;
begin
  { P at '[', EC at the closing ']' (0-based) }
  Sig := True;
  if Pat[P + 2] = '^' then begin Sig := False; Inc(P); end;
  Inc(P);
  while P < EC do
  begin
    if Pat[P + 1] = '%' then
    begin
      Inc(P);
      if MatchClass(C, Ord(Pat[P + 1])) then begin Result := Sig; Exit; end;
    end
    else if (P + 2 < EC) and (Pat[P + 2] = '-') then
    begin
      Inc(P, 2);
      if (Ord(Pat[P - 1]) <= C) and (C <= Ord(Pat[P + 1])) then begin Result := Sig; Exit; end;
    end
    else if Ord(Pat[P + 1]) = C then begin Result := Sig; Exit; end;
    Inc(P);
  end;
  Result := not Sig;
end;

function TMatcher.SingleMatch(S, P, EP: Integer): Boolean;
var
  C: Byte;
begin
  if S >= SL then begin Result := False; Exit; end;
  C := Ord(Src[S + 1]);
  case Pat[P + 1] of
    '.': Result := True;
    '%': Result := MatchClass(C, Ord(Pat[P + 2]));
    '[': Result := MatchBracket(C, P, EP - 1);
  else
    Result := Ord(Pat[P + 1]) = C;
  end;
end;

function TMatcher.MatchBalance(S, P: Integer): Integer;
var
  B, E: Char;
  Cont: Integer;
begin
  if P + 1 >= PL then Err('malformed pattern (missing arguments to ''%b'')');
  if (S >= SL) or (Src[S + 1] <> Pat[P + 1]) then begin Result := -1; Exit; end;
  B := Pat[P + 1];
  E := Pat[P + 2];
  Cont := 1;
  Inc(S);
  while S < SL do
  begin
    if Src[S + 1] = E then
    begin
      Dec(Cont);
      if Cont = 0 then begin Result := S + 1; Exit; end;
    end
    else if Src[S + 1] = B then Inc(Cont);
    Inc(S);
  end;
  Result := -1;
end;

function TMatcher.MaxExpand(S, P, EP: Integer): Integer;
var
  I, R: Integer;
begin
  I := 0;
  while SingleMatch(S + I, P, EP) do Inc(I);
  while I >= 0 do
  begin
    R := DoMatch(S + I, EP + 1);
    if R <> -1 then begin Result := R; Exit; end;
    Dec(I);
  end;
  Result := -1;
end;

function TMatcher.MinExpand(S, P, EP: Integer): Integer;
var
  R: Integer;
begin
  while True do
  begin
    R := DoMatch(S, EP + 1);
    if R <> -1 then begin Result := R; Exit; end;
    if SingleMatch(S, P, EP) then Inc(S)
    else begin Result := -1; Exit; end;
  end;
end;

function TMatcher.StartCapture(S, P, What: Integer): Integer;
begin
  if Level >= MaxCaptures then Err('too many captures');
  CapInit[Level] := S;
  CapLen[Level] := What;
  Inc(Level);
  Result := DoMatch(S, P);
  if Result = -1 then Dec(Level);
end;

function TMatcher.CaptureToClose: Integer;
var
  Lv: Integer;
begin
  Lv := Level;
  while Lv > 0 do
  begin
    Dec(Lv);
    if CapLen[Lv] = CapUnfinished then begin Result := Lv; Exit; end;
  end;
  Err('invalid pattern capture');
  Result := 0;
end;

function TMatcher.EndCapture(S, P: Integer): Integer;
var
  Lv: Integer;
begin
  Lv := CaptureToClose;
  CapLen[Lv] := S - CapInit[Lv];
  Result := DoMatch(S, P);
  if Result = -1 then CapLen[Lv] := CapUnfinished;
end;

function TMatcher.CheckCapture(Lc: Byte): Integer;
var
  N: Integer;
begin
  N := Lc - Ord('1');
  if (N < 0) or (N >= Level) or (CapLen[N] = CapUnfinished) then
    Err('invalid capture index %' + IntToStr(N + 1));
  Result := N;
end;

function TMatcher.MatchCapture(S: Integer; Lc: Byte): Integer;
var
  N, Ln: Integer;
begin
  N := CheckCapture(Lc);
  Ln := CapLen[N];
  if (SL - S >= Ln) and (CompareByte(Src[CapInit[N] + 1], Src[S + 1], Ln) = 0) then Result := S + Ln
  else Result := -1;
end;

function TMatcher.DoMatch(S, P: Integer): Integer;
var
  EP: Integer;
  C: Char;
  Prev: Byte;
  Cur: Byte;
begin
  Inc(Depth);
  if Depth > MaxMatchDepth * 50 then Err('pattern too complex');
  { backtracking can run for hours inside one native call: keep it interruptible (step and time limits, Ctrl-C, the caller hanging up) }
  Inc(Calls);
  if (Calls and 4095) = 0 then L.CheckLimits;
  try
    while True do
    begin
      if P >= PL then begin Result := S; Exit; end;
      C := Pat[P + 1];
      case C of
        '(':
          begin
            if (P + 1 < PL) and (Pat[P + 2] = ')') then Result := StartCapture(S, P + 2, CapPosition)
            else Result := StartCapture(S, P + 1, CapUnfinished);
            Exit;
          end;
        ')': begin Result := EndCapture(S, P + 1); Exit; end;
        '$':
          if P + 1 = PL then
          begin
            if S = SL then Result := S else Result := -1;
            Exit;
          end;
        '%':
          if P + 1 < PL then
          begin
            case Pat[P + 2] of
              'b':
                begin
                  S := MatchBalance(S, P + 2);
                  if S <> -1 then begin Inc(P, 4); Continue; end;
                  Result := -1; Exit;
                end;
              'f':
                begin
                  Inc(P, 2);
                  if (P >= PL) or (Pat[P + 1] <> '[') then Err('missing ''['' after ''%f'' in pattern');
                  EP := ClassEnd(P);
                  if S = 0 then Prev := 0 else Prev := Ord(Src[S]);
                  if S < SL then Cur := Ord(Src[S + 1]) else Cur := 0;
                  if (not MatchBracket(Prev, P, EP - 1)) and MatchBracket(Cur, P, EP - 1) then
                  begin
                    P := EP;
                    Continue;
                  end;
                  Result := -1; Exit;
                end;
              '0'..'9':
                begin
                  S := MatchCapture(S, Ord(Pat[P + 2]));
                  if S <> -1 then begin Inc(P, 2); Continue; end;
                  Result := -1; Exit;
                end;
            end;
          end;
      end;
      { default }
      EP := ClassEnd(P);
      if not SingleMatch(S, P, EP) then
      begin
        if (EP < PL) and (Pat[EP + 1] in ['*', '?', '-']) then begin P := EP + 1; Continue; end;
        Result := -1; Exit;
      end;
      if EP < PL then
        case Pat[EP + 1] of
          '?':
            begin
              Result := DoMatch(S + 1, EP + 1);
              if Result <> -1 then Exit;
              P := EP + 1;
              Continue;
            end;
          '+': begin Result := MaxExpand(S + 1, P, EP); Exit; end;
          '*': begin Result := MaxExpand(S, P, EP); Exit; end;
          '-': begin Result := MinExpand(S, P, EP); Exit; end;
        end;
      Inc(S);
      P := EP;
    end;
  finally
    Dec(Depth);
  end;
end;

function TMatcher.GetCapture(I, S, E: Integer): TValue;
begin
  if I >= Level then
  begin
    if I = 0 then Result := L.NewStr(Copy(Src, S + 1, E - S))
    else begin L.RuntimeError('invalid capture index %' + IntToStr(I + 1)); Result := NilValue; end;
  end
  else
  begin
    if CapLen[I] = CapUnfinished then L.RuntimeError('unfinished capture');
    if CapLen[I] = CapPosition then Result := MkInt(CapInit[I] + 1)
    else Result := L.NewStr(Copy(Src, CapInit[I] + 1, CapLen[I]));
  end;
end;

function TMatcher.NumCaptures(Whole: Boolean): Integer;
begin
  if (Level = 0) and Whole then Result := 1 else Result := Level;
end;

{ ---------------- the library ---------------- }

function PosRel(P: Int64; Len: Integer): Int64;
begin
  if P >= 0 then Result := P
  else if -P > Len then Result := 0
  else Result := Len + P + 1;
end;

function StrLen(L: TLuaState; const A: TValArr): TValArr;
begin
  Result := [MkInt(Length(CheckStr(L, A, 0, 'len')))];
end;

function StrSub(L: TLuaState; const A: TValArr): TValArr;
var
  S: RawByteString;
  I, J: Int64;
begin
  S := CheckStr(L, A, 0, 'sub');
  I := PosRel(CheckInt(L, A, 1, 'sub'), Length(S));
  J := PosRel(OptInt(L, A, 2, -1, 'sub'), Length(S));
  if I < 1 then I := 1;
  if J > Length(S) then J := Length(S);
  if I > J then Result := [L.NewStr('')]
  else Result := [L.NewStr(Copy(S, I, J - I + 1))];
end;

function StrUpper(L: TLuaState; const A: TValArr): TValArr;
var
  S: RawByteString;
  I: Integer;
begin
  S := CheckStr(L, A, 0, 'upper');
  UniqueString(S);
  for I := 1 to Length(S) do if S[I] in ['a'..'z'] then S[I] := Chr(Ord(S[I]) - 32);
  Result := [L.NewStr(S)];
end;

function StrLower(L: TLuaState; const A: TValArr): TValArr;
var
  S: RawByteString;
  I: Integer;
begin
  S := CheckStr(L, A, 0, 'lower');
  UniqueString(S);
  for I := 1 to Length(S) do if S[I] in ['A'..'Z'] then S[I] := Chr(Ord(S[I]) + 32);
  Result := [L.NewStr(S)];
end;

function StrRep(L: TLuaState; const A: TValArr): TValArr;
var
  S, Sep, R: RawByteString;
  N, I: Int64;
begin
  S := CheckStr(L, A, 0, 'rep');
  N := CheckInt(L, A, 1, 'rep');
  Sep := OptStr(L, A, 2, '', 'rep');
  if N <= 0 then begin Result := [L.NewStr('')]; Exit; end;
  if (Length(S) + Length(Sep)) * N > 256 * 1024 * 1024 then L.RuntimeError('resulting string too large');
  R := '';
  SetLength(R, 0);
  for I := 1 to N do
  begin
    R := R + S;
    if (I < N) and (Sep <> '') then R := R + Sep;
  end;
  Result := [L.NewStr(R)];
end;

function StrReverse(L: TLuaState; const A: TValArr): TValArr;
var
  S, R: RawByteString;
  I, N: Integer;
begin
  S := CheckStr(L, A, 0, 'reverse');
  N := Length(S);
  SetLength(R, N);
  for I := 1 to N do R[I] := S[N - I + 1];
  Result := [L.NewStr(R)];
end;

function StrByte(L: TLuaState; const A: TValArr): TValArr;
var
  S: RawByteString;
  I, J, K: Int64;
begin
  S := CheckStr(L, A, 0, 'byte');
  I := PosRel(OptInt(L, A, 1, 1, 'byte'), Length(S));
  J := PosRel(OptInt(L, A, 2, I, 'byte'), Length(S));
  if I < 1 then I := 1;
  if J > Length(S) then J := Length(S);
  SetLength(Result, 0);
  if I > J then Exit;
  SetLength(Result, J - I + 1);
  for K := I to J do Result[K - I] := MkInt(Ord(S[K]));
end;

function StrChar(L: TLuaState; const A: TValArr): TValArr;
var
  R: RawByteString;
  I: Integer;
  C: Int64;
begin
  SetLength(R, Length(A));
  for I := 0 to High(A) do
  begin
    C := CheckInt(L, A, I, 'char');
    if (C < 0) or (C > 255) then ArgError(L, I, 'char', 'value out of range');
    R[I + 1] := Chr(C);
  end;
  Result := [L.NewStr(R)];
end;

function NoSpecials(const P: RawByteString): Boolean;
var
  I: Integer;
begin
  Result := True;
  for I := 1 to Length(P) do
    if P[I] in ['^', '$', '*', '+', '?', '.', '(', ')', '[', ']', '%', '-'] then begin Result := False; Exit; end;
end;

function FindAux(L: TLuaState; const A: TValArr; Find: Boolean): TValArr;
var
  Ip: TLuaInterp;
  S, P: RawByteString;
  Init: Int64;
  Fn: string;
  M: TMatcher;
  S1, E, I, N: Integer;
  Anchor: Boolean;
  PP: Integer;
begin
  Ip := TLuaInterp(L);
  if Find then Fn := 'find' else Fn := 'match';
  S := CheckStr(L, A, 0, Fn);
  P := CheckStr(L, A, 1, Fn);
  Init := PosRel(OptInt(L, A, 2, 1, Fn), Length(S));
  if Init < 1 then Init := 1;
  if Init > Length(S) + 1 then begin Result := [NilValue]; Exit; end;
  if Find and (Truthy(Arg(A, 3)) or NoSpecials(P)) then
  begin
    I := PosEx(P, S, Init);
    if I > 0 then Result := [MkInt(I), MkInt(I + Length(P) - 1)]
    else Result := [NilValue];
    Exit;
  end;
  M := TMatcher.Create;
  try
    M.L := Ip; M.Src := S; M.Pat := P; M.SL := Length(S); M.PL := Length(P);
    Anchor := (Length(P) > 0) and (P[1] = '^');
    if Anchor then PP := 1 else PP := 0;
    S1 := Init - 1;
    repeat
      M.Reset;
      E := M.DoMatch(S1, PP);
      if E <> -1 then
      begin
        if Find then
        begin
          N := M.NumCaptures(False);
          SetLength(Result, 2 + N);
          Result[0] := MkInt(S1 + 1);
          Result[1] := MkInt(E);
          for I := 0 to N - 1 do Result[2 + I] := M.GetCapture(I, S1, E);
        end
        else
        begin
          N := M.NumCaptures(True);
          SetLength(Result, N);
          for I := 0 to N - 1 do Result[I] := M.GetCapture(I, S1, E);
        end;
        Exit;
      end;
      Inc(S1);
    until (S1 > M.SL) or Anchor;
  finally
    M.Free;
  end;
  Result := [NilValue];
end;

function StrFind(L: TLuaState; const A: TValArr): TValArr;
begin
  Result := FindAux(L, A, True);
end;

function StrMatch(L: TLuaState; const A: TValArr): TValArr;
begin
  Result := FindAux(L, A, False);
end;

type
  TGmatchState = class
  public
    M: TMatcher;
    Pos: Integer;
    LastMatch: Integer;
    destructor Destroy; override;
  end;

destructor TGmatchState.Destroy;
begin
  M.Free;
  inherited Destroy;
end;

function GmatchIter(L: TLuaState; const A: TValArr): TValArr;
var
  G: TGmatchState;
  Src: Integer;
  E, I, N: Integer;
begin
  G := TGmatchState(TLuaInterp(L).CurNative.State);
  Src := G.Pos;
  while Src <= G.M.SL do
  begin
    G.M.Reset;
    E := G.M.DoMatch(Src, 0);
    if (E <> -1) and (E <> G.LastMatch) then
    begin
      G.Pos := E;
      G.LastMatch := E;
      N := G.M.NumCaptures(True);
      SetLength(Result, N);
      for I := 0 to N - 1 do Result[I] := G.M.GetCapture(I, Src, E);
      Exit;
    end;
    Inc(Src);
  end;
  G.Pos := G.M.SL + 1;
  Result := [NilValue];
end;

function StrGmatch(L: TLuaState; const A: TValArr): TValArr;
var
  Ip: TLuaInterp;
  G: TGmatchState;
  F: TLFunc;
begin
  Ip := TLuaInterp(L);
  G := TGmatchState.Create;
  G.M := TMatcher.Create;
  G.M.L := Ip;
  G.M.Src := CheckStr(L, A, 0, 'gmatch');
  G.M.Pat := CheckStr(L, A, 1, 'gmatch');
  G.M.SL := Length(G.M.Src);
  G.M.PL := Length(G.M.Pat);
  G.Pos := 0;
  G.LastMatch := -1;
  F := Ip.NewNative('gmatch_iter', @GmatchIter);
  F.State := G;
  Result := [MkFunc(F)];
end;

function StrGsub(L: TLuaState; const A: TValArr): TValArr;
var
  Ip: TLuaInterp;
  Src, Pat: RawByteString;
  Repl: TValue;
  MaxN: Int64;
  M: TMatcher;
  Anchor: Boolean;
  PP, S, E, N, I: Integer;
  B: RawByteString;
  Cnt: Int64;
  ReplStr: RawByteString;
  V: TValue;
  Caps: TValArr;
  RK: TKind;
  Rs: TValArr;
  LastMatch: Integer;

  function ExpandString(S0, E0: Integer): RawByteString;
  var
    J: Integer;
    C: Char;
    Cv: TValue;
  begin
    Result := '';
    J := 1;
    while J <= Length(ReplStr) do
    begin
      C := ReplStr[J];
      if C <> '%' then begin Result := Result + C; Inc(J); Continue; end;
      Inc(J);
      if J > Length(ReplStr) then Ip.RuntimeError('invalid use of ''%'' in replacement string');
      C := ReplStr[J];
      if C = '%' then Result := Result + '%'
      else if C in ['0'..'9'] then
      begin
        if C = '0' then Result := Result + Copy(Src, S0 + 1, E0 - S0)
        else
        begin
          Cv := M.GetCapture(Ord(C) - Ord('1'), S0, E0);
          if Cv.K = vkStr then Result := Result + StrOf(Cv) else Result := Result + NumberToStr(Cv);
        end;
      end
      else Ip.RuntimeError('invalid use of ''%'' in replacement string');
      Inc(J);
    end;
  end;

begin
  Ip := TLuaInterp(L);
  Src := CheckStr(L, A, 0, 'gsub');
  Pat := CheckStr(L, A, 1, 'gsub');
  Repl := Arg(A, 2);
  RK := Repl.K;
  if not (RK in [vkStr, vkInt, vkFloat, vkTable, vkFunc]) then
    ArgError(L, 2, 'gsub', 'string/function/table expected, got ' + TypeNameOrNoValue(A, 2));
  MaxN := OptInt(L, A, 3, Length(Src) + 1, 'gsub');
  if RK in [vkInt, vkFloat] then ReplStr := NumberToStr(Repl) else if RK = vkStr then ReplStr := StrOf(Repl);
  M := TMatcher.Create;
  try
    M.L := Ip; M.Src := Src; M.Pat := Pat; M.SL := Length(Src); M.PL := Length(Pat);
    Anchor := (Length(Pat) > 0) and (Pat[1] = '^');
    if Anchor then PP := 1 else PP := 0;
    S := 0;
    Cnt := 0;
    LastMatch := -1;
    B := '';
    while Cnt < MaxN do
    begin
      M.Reset;
      E := M.DoMatch(S, PP);
      if (E <> -1) and (E <> LastMatch) then
      begin
        Inc(Cnt);
        case RK of
          vkStr, vkInt, vkFloat: B := B + ExpandString(S, E);
        else
          begin
            if RK = vkTable then
            begin
              V := M.GetCapture(0, S, E);
              V := Ip.Index(Repl, V);
            end
            else
            begin
              N := M.NumCaptures(True);
              SetLength(Caps, N);
              for I := 0 to N - 1 do Caps[I] := M.GetCapture(I, S, E);
              Rs := Ip.Call(Repl, Caps);
              if Length(Rs) > 0 then V := Rs[0] else V := NilValue;
            end;
            if not Truthy(V) then B := B + Copy(Src, S + 1, E - S)
            else if V.K = vkStr then B := B + StrOf(V)
            else if V.K in [vkInt, vkFloat] then B := B + NumberToStr(V)
            else Ip.RuntimeError('invalid replacement value (a ' + TypeName(V) + ')');
          end;
        end;
      end;
      if (E <> -1) and (E <> LastMatch) then begin S := E; LastMatch := E; end
      else if S < M.SL then begin B := B + Src[S + 1]; Inc(S); end
      else Break;
      if Anchor then Break;
    end;
    if S < M.SL then B := B + Copy(Src, S + 1, M.SL - S);
  finally
    M.Free;
  end;
  Result := [L.NewStr(B), MkInt(Cnt)];
end;

{ ---- string.format ---- }

function Pad(const S: string; Width: Integer; Left, Zero: Boolean): string;
var
  Sign: string;
  Body: string;
begin
  Result := S;
  if Length(S) >= Width then Exit;
  if Left then Result := S + StringOfChar(' ', Width - Length(S))
  else if Zero then
  begin
    Sign := '';
    Body := S;
    if (Body <> '') and (Body[1] in ['-', '+', ' ']) then begin Sign := Body[1]; Delete(Body, 1, 1); end;
    if (Length(Body) > 1) and (Body[1] = '0') and (Body[2] in ['x', 'X']) then begin Sign := Sign + Copy(Body, 1, 2); Delete(Body, 1, 2); end;
    Result := Sign + StringOfChar('0', Width - Length(S)) + Body;
  end
  else Result := StringOfChar(' ', Width - Length(S)) + S;
end;

function QuoteString(const S: RawByteString): RawByteString;
var
  I: Integer;
  C: Char;
begin
  Result := '"';
  for I := 1 to Length(S) do
  begin
    C := S[I];
    case C of
      '"': Result := Result + '\"';
      '\': Result := Result + '\\';
      #10: Result := Result + '\' + #10;
      #0: if (I < Length(S)) and (S[I + 1] in ['0'..'9']) then Result := Result + '\000' else Result := Result + '\0';
    else
      if (C < ' ') or (C = #127) then
      begin
        if (I < Length(S)) and (S[I + 1] in ['0'..'9']) then Result := Result + '\' + Format('%.3d', [Ord(C)])
        else Result := Result + '\' + IntToStr(Ord(C));
      end
      else Result := Result + C;
    end;
  end;
  Result := Result + '"';
end;

function StrFormat(L: TLuaState; const A: TValArr): TValArr;
var
  Ip: TLuaInterp;
  Fmt, R, Spec, S: RawByteString;
  I, ArgN, Width, Prec: Integer;
  C: Char;
  Left, Plus, Space, Alt, Zero, HasPrec: Boolean;
  Iv: Int64;
  N: Double;
  V: TValue;
  Body: string;
  Neg: Boolean;
begin
  Ip := TLuaInterp(L);
  Fmt := CheckStr(L, A, 0, 'format');
  R := '';
  I := 1;
  ArgN := 0;
  while I <= Length(Fmt) do
  begin
    C := Fmt[I];
    if C <> '%' then begin R := R + C; Inc(I); Continue; end;
    Inc(I);
    if I > Length(Fmt) then Ip.RuntimeError('invalid conversion ''%'' to ''format''');
    if Fmt[I] = '%' then begin R := R + '%'; Inc(I); Continue; end;
    Left := False; Plus := False; Space := False; Alt := False; Zero := False;
    Spec := '%';
    while (I <= Length(Fmt)) and (Fmt[I] in ['-', '+', ' ', '#', '0']) do
    begin
      case Fmt[I] of
        '-': Left := True; '+': Plus := True; ' ': Space := True; '#': Alt := True; '0': Zero := True;
      end;
      Spec := Spec + Fmt[I];
      Inc(I);
    end;
    Width := 0;
    while (I <= Length(Fmt)) and (Fmt[I] in ['0'..'9']) do begin Width := Width * 10 + Ord(Fmt[I]) - 48; Spec := Spec + Fmt[I]; Inc(I); end;
    Prec := -1;
    HasPrec := False;
    if (I <= Length(Fmt)) and (Fmt[I] = '.') then
    begin
      HasPrec := True;
      Prec := 0;
      Spec := Spec + '.';
      Inc(I);
      while (I <= Length(Fmt)) and (Fmt[I] in ['0'..'9']) do begin Prec := Prec * 10 + Ord(Fmt[I]) - 48; Spec := Spec + Fmt[I]; Inc(I); end;
    end;
    if (Width > 99) or (Prec > 99) then Ip.RuntimeError('invalid conversion ''' + Spec + ''' to ''format''');
    if I > Length(Fmt) then Ip.RuntimeError('invalid conversion ''' + Spec + ''' to ''format''');
    C := Fmt[I];
    Inc(I);
    Inc(ArgN);
    if (C <> '%') and (ArgN >= Length(A)) then ArgError(L, ArgN, 'format', 'no value');
    case C of
      'd', 'i':
        begin
          Iv := CheckInt(L, A, ArgN, 'format');
          Neg := Iv < 0;
          if Iv = Low(Int64) then Body := '9223372036854775808' else Body := IntToStr(Abs(Iv));
          if HasPrec then
          begin
            if Length(Body) < Prec then Body := StringOfChar('0', Prec - Length(Body)) + Body;
            if (Prec = 0) and (Iv = 0) then Body := '';
          end;
          if Neg then Body := '-' + Body else if Plus then Body := '+' + Body else if Space then Body := ' ' + Body;
          R := R + Pad(Body, Width, Left, Zero and not HasPrec);
        end;
      'u':
        begin
          Iv := CheckInt(L, A, ArgN, 'format');
          Body := IntToStr(QWord(Iv));
          R := R + Pad(Body, Width, Left, Zero);
        end;
      'c':
        begin
          Iv := CheckInt(L, A, ArgN, 'format');
          R := R + Pad(Chr(Iv and 255), Width, Left, False);
        end;
      'x', 'X', 'o':
        begin
          Iv := CheckInt(L, A, ArgN, 'format');
          if C = 'o' then Body := OctStr(Iv, 22) else Body := IntToHex(Iv, 1);
          if C = 'o' then begin while (Length(Body) > 1) and (Body[1] = '0') do Delete(Body, 1, 1); end
          else begin Body := IntToHex(QWord(Iv), 1); end;
          if C = 'x' then Body := LowerCase(Body);
          if HasPrec and (Length(Body) < Prec) then Body := StringOfChar('0', Prec - Length(Body)) + Body;
          if Alt and (Iv <> 0) then
          begin
            if C = 'x' then Body := '0x' + Body else if C = 'X' then Body := '0X' + Body else Body := '0' + Body;
          end;
          R := R + Pad(Body, Width, Left, Zero and not HasPrec);
        end;
      'e', 'E', 'f', 'F', 'g', 'G':
        begin
          N := CheckNum(L, A, ArgN, 'format');
          if IsNan(N) or IsInfinite(N) then
          begin
            if IsNan(N) then Body := 'nan' else if N < 0 then Body := '-inf' else Body := 'inf';
            if C in ['E', 'F', 'G'] then Body := UpperCase(Body);
            if (N > 0) and Plus then Body := '+' + Body;
            R := R + Pad(Body, Width, Left, False);
          end
          else
          begin
            if not HasPrec then Prec := 6;
            Neg := (N < 0) or ((N = 0) and (PInt64(@N)^ < 0));
            case C of
              'e', 'E': Body := FmtExp(Abs(N), Prec, C = 'E');
              'f', 'F': Body := FmtFixed(Abs(N), Prec);
            else
              Body := FmtGen(Abs(N), Prec, Alt, C = 'G');
            end;
            if Alt and (Prec = 0) and (C in ['f', 'F']) then Body := Body + '.';
            if Neg then Body := '-' + Body else if Plus then Body := '+' + Body else if Space then Body := ' ' + Body;
            R := R + Pad(Body, Width, Left, Zero);
          end;
        end;
      'p':
        begin
          V := Arg(A, ArgN);
          if V.K in [vkTable, vkFunc] then S := '0x' + LowerCase(IntToHex(PtrUInt(V.P), 14)) else S := '(null)';
          R := R + Pad(S, Width, Left, False);
        end;
      'a', 'A':
        begin
          N := CheckNum(L, A, ArgN, 'format');
          if IsNan(N) or IsInfinite(N) then Body := FormatFloat14(N)
          else if PInt64(@N)^ < 0 then Body := '-' + FmtHexFloat(-N, C = 'A')
          else Body := FmtHexFloat(N, C = 'A');
          if (Body <> '') and (Body[1] <> '-') then begin if Plus then Body := '+' + Body else if Space then Body := ' ' + Body; end;
          R := R + Pad(Body, Width, Left, Zero);
        end;
      's':
        begin
          V := Arg(A, ArgN);
          S := Ip.ToStringMeta(V);
          if HasPrec and (Length(S) > Prec) then S := Copy(S, 1, Prec);
          R := R + Pad(S, Width, Left, False);
        end;
      'q':
        begin
          V := Arg(A, ArgN);
          case V.K of
            vkStr: R := R + QuoteString(StrOf(V));
            vkInt: if V.I = Low(Int64) then R := R + '0x8000000000000000' else R := R + IntToStr(V.I);
            vkFloat:
              if IsNan(V.N) then R := R + '(0/0)'
              else if IsInfinite(V.N) then begin if V.N < 0 then R := R + '-1e9999' else R := R + '1e9999'; end
              else if PInt64(@V.N)^ < 0 then R := R + '-' + FmtHexFloat(-V.N, False)
              else R := R + FmtHexFloat(V.N, False);
            vkNil, vkBool: R := R + Ip.ToStringMeta(V);
          else
            Ip.RuntimeError('bad argument #' + IntToStr(ArgN + 1) + ' to ''format'' (value has no literal form)');
          end;
        end;
    else
      Ip.RuntimeError('invalid conversion ''' + Spec + C + ''' to ''format''');
    end;
  end;
  Result := [L.NewStr(R)];
end;

procedure OpenStringLib(L: TLuaInterp);
var
  T, M: TLTable;
begin
  T := L.NewTable;
  L.Reg(T, 'len', @StrLen);
  L.Reg(T, 'sub', @StrSub);
  L.Reg(T, 'upper', @StrUpper);
  L.Reg(T, 'lower', @StrLower);
  L.Reg(T, 'rep', @StrRep);
  L.Reg(T, 'reverse', @StrReverse);
  L.Reg(T, 'byte', @StrByte);
  L.Reg(T, 'char', @StrChar);
  L.Reg(T, 'find', @StrFind);
  L.Reg(T, 'match', @StrMatch);
  L.Reg(T, 'gmatch', @StrGmatch);
  L.Reg(T, 'gsub', @StrGsub);
  L.Reg(T, 'format', @StrFormat);
  RegisterPack(L, T);
  L.SetField(L.Globals, 'string', MkTable(T));
  M := L.NewTable;
  L.SetField(M, '__index', MkTable(T));
  L.StringMeta := M;
end;

{ ---------------- utf8 ---------------- }

const
  MaxUnicode = $10FFFF;

{ decode one sequence at S[P] (1-based); returns the length, or 0 when invalid }
function Utf8Decode(const S: RawByteString; P: Integer; out Code: Int64; Strict: Boolean): Integer;
const
  Limits: array[0..5] of Int64 = (-1, $80, $800, $10000, $200000, $4000000);
var
  C: Cardinal;
  Res: Int64;
  Count: Integer;
begin
  Result := 0;
  C := Ord(S[P]);
  Res := 0;
  if C < $80 then Res := C
  else
  begin
    Count := 0;
    while (C and $40) <> 0 do
    begin
      Inc(Count);
      if P + Count > Length(S) then Exit;
      if (Ord(S[P + Count]) and $C0) <> $80 then Exit;
      Res := (Res shl 6) or (Ord(S[P + Count]) and $3F);
      C := C shl 1;
    end;
    Res := Res or (Int64(C and $7F) shl (Count * 5));
    if (Count > 5) or (Res > $7FFFFFFF) or (Res < Limits[Count]) then Exit;
    Result := Count + 1;
    if Strict and ((Res > MaxUnicode) or ((Res >= $D800) and (Res <= $DFFF))) then begin Result := 0; Exit; end;
    Code := Res;
    Exit;
  end;
  Code := Res;
  Result := 1;
end;

function Utf8Encode(Code: Int64): RawByteString;
begin
  if Code < $80 then Result := Chr(Code)
  else if Code < $800 then Result := Chr($C0 or (Code shr 6)) + Chr($80 or (Code and $3F))
  else if Code < $10000 then Result := Chr($E0 or (Code shr 12)) + Chr($80 or ((Code shr 6) and $3F)) + Chr($80 or (Code and $3F))
  else if Code < $200000 then Result := Chr($F0 or (Code shr 18)) + Chr($80 or ((Code shr 12) and $3F)) + Chr($80 or ((Code shr 6) and $3F)) + Chr($80 or (Code and $3F))
  else if Code < $4000000 then Result := Chr($F8 or (Code shr 24)) + Chr($80 or ((Code shr 18) and $3F)) + Chr($80 or ((Code shr 12) and $3F)) + Chr($80 or ((Code shr 6) and $3F)) + Chr($80 or (Code and $3F))
  else Result := Chr($FC or (Code shr 30)) + Chr($80 or ((Code shr 24) and $3F)) + Chr($80 or ((Code shr 18) and $3F)) + Chr($80 or ((Code shr 12) and $3F)) + Chr($80 or ((Code shr 6) and $3F)) + Chr($80 or (Code and $3F));
end;

function UChar(L: TLuaState; const A: TValArr): TValArr;
var
  R: RawByteString;
  I: Integer;
  C: Int64;
begin
  R := '';
  for I := 0 to High(A) do
  begin
    C := CheckInt(L, A, I, 'char');
    if (C < 0) or (C > $7FFFFFFF) then ArgError(L, I, 'char', 'value out of range');
    R := R + Utf8Encode(C);
  end;
  Result := [L.NewStr(R)];
end;

function UPos(L: TLuaState; const A: TValArr; I: Integer; Def: Int64; Len: Integer; const Fn: string): Int64;
var
  P: Int64;
begin
  P := OptInt(L, A, I, Def, Fn);
  if P < 0 then begin if -P > Len then P := 0 else P := Len + P + 1; end;
  Result := P;
end;

function UCodepoint(L: TLuaState; const A: TValArr): TValArr;
var
  S: RawByteString;
  I, J, P: Int64;
  Lax: Boolean;
  Code: Int64;
  N: Integer;
  Res: TValArr;
begin
  S := CheckStr(L, A, 0, 'codepoint');
  I := UPos(L, A, 1, 1, Length(S), 'codepoint');
  J := UPos(L, A, 2, I, Length(S), 'codepoint');
  Lax := Truthy(Arg(A, 3));
  if I < 1 then ArgError(L, 1, 'codepoint', 'out of bounds');
  if J > Length(S) then ArgError(L, 2, 'codepoint', 'out of bounds');
  SetLength(Res, 0);
  P := I;
  while P <= J do
  begin
    N := Utf8Decode(S, P, Code, not Lax);
    if N = 0 then L.RuntimeError('invalid UTF-8 code');
    SetLength(Res, Length(Res) + 1);
    Res[High(Res)] := MkInt(Code);
    Inc(P, N);
  end;
  Result := Res;
end;

function ULen(L: TLuaState; const A: TValArr): TValArr;
var
  S: RawByteString;
  I, J, P, Cnt: Int64;
  Lax: Boolean;
  Code: Int64;
  N: Integer;
begin
  S := CheckStr(L, A, 0, 'len');
  I := UPos(L, A, 1, 1, Length(S), 'len');
  J := UPos(L, A, 2, -1, Length(S), 'len');
  Lax := Truthy(Arg(A, 3));
  if (I < 1) or (I > Length(S) + 1) then ArgError(L, 1, 'len', 'initial position out of bounds');
  if J > Length(S) then ArgError(L, 2, 'len', 'final position out of bounds');
  P := I;
  Cnt := 0;
  while P <= J do
  begin
    N := Utf8Decode(S, P, Code, not Lax);
    if N = 0 then begin Result := [NilValue, MkInt(P)]; Exit; end;
    Inc(P, N);
    Inc(Cnt);
  end;
  Result := [MkInt(Cnt)];
end;

function IsCont(const S: RawByteString; P: Int64): Boolean;
begin
  Result := (P >= 1) and (P <= Length(S)) and ((Ord(S[P]) and $C0) = $80);
end;

function UOffset(L: TLuaState; const A: TValArr): TValArr;
var
  S: RawByteString;
  N, P: Int64;
  Len: Integer;
begin
  S := CheckStr(L, A, 0, 'offset');
  Len := Length(S);
  N := CheckInt(L, A, 1, 'offset');
  if N > 0 then P := 1 else P := Len + 1;
  P := UPos(L, A, 2, P, Len, 'offset');
  if (P < 1) or (P > Len + 1) then ArgError(L, 2, 'offset', 'position out of bounds');
  if N = 0 then
  begin
    while (P > 1) and IsCont(S, P) do Dec(P);
    Result := [MkInt(P)];
    Exit;
  end;
  if IsCont(S, P) then L.RuntimeError('initial position is a continuation byte');
  if N < 0 then
  begin
    while (N < 0) and (P > 1) do
    begin
      repeat Dec(P); until (P <= 1) or not IsCont(S, P);
      Inc(N);
    end;
  end
  else
  begin
    Dec(N);
    while (N > 0) and (P <= Len) do
    begin
      repeat Inc(P); until not IsCont(S, P);
      Dec(N);
    end;
  end;
  if N = 0 then Result := [MkInt(P)] else Result := [NilValue];
end;

function UCodesIter(L: TLuaState; const A: TValArr): TValArr;
var
  S: RawByteString;
  I: Int64;
  Code: Int64;
  N: Integer;
begin
  S := CheckStr(L, A, 0, 'codes');
  I := CheckInt(L, A, 1, 'codes');
  { skip the rest of the current character }
  if I > 0 then
  begin
    Inc(I);
    while IsCont(S, I) do Inc(I);
  end
  else I := 1;
  if I > Length(S) then begin Result := [NilValue]; Exit; end;
  N := Utf8Decode(S, I, Code, True);
  if (N = 0) or IsCont(S, I + N) then L.RuntimeError('invalid UTF-8 code');
  Result := [MkInt(I), MkInt(Code)];
end;

function UCodes(L: TLuaState; const A: TValArr): TValArr;
var
  Ip: TLuaInterp;
begin
  Ip := TLuaInterp(L);
  CheckStr(L, A, 0, 'codes');
  Result := [Ip.GetField(TableOf(Ip.GetField(Ip.Globals, 'utf8')), '__codes_iter'), A[0], MkInt(0)];
end;

procedure OpenUtf8Lib(L: TLuaInterp);
var
  T: TLTable;
begin
  T := L.NewTable;
  L.Reg(T, 'char', @UChar);
  L.Reg(T, 'codepoint', @UCodepoint);
  L.Reg(T, 'len', @ULen);
  L.Reg(T, 'offset', @UOffset);
  L.Reg(T, 'codes', @UCodes);
  L.SetField(T, '__codes_iter', MkFunc(L.NewNative('codes_iter', @UCodesIter)));
  L.SetField(T, 'charpattern', L.NewStr(#91#0'-'#$7F#$C2'-'#$FD#93'['#$80'-'#$BF']*'));
  L.SetField(L.Globals, 'utf8', MkTable(T));
end;

end.
