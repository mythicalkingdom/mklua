{ SPDX-License-Identifier: GPL-3.0-or-later }
unit lua_lib;
{ The base library, table, math, os and io.  Files are reached only through the session's TMKFiles harness and the
  clock/time calls only through MKPlat. }
{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, Math, lua_value, lua_defs, lua_harness, lua_interp, lua_lexer, lua_parser, lua_args, lua_lstr, {$IFDEF MKLUA_NOTHREADS}lua_costub{$ELSE}lua_co{$ENDIF}, lua_debug, lua_term,
  MKPlat;

procedure OpenLibs(L: TLuaInterp);
function LoadSource(L: TLuaInterp; const Src: RawByteString; const ChunkName: string; out Fn: TValue; out Err: string): Boolean;
procedure CloseAllFiles(L: TLuaInterp);
function ChunkDisplayName(const Name: string; IsFile: Boolean): string;

implementation

{ ---------------- base ---------------- }

function LbPrint(L: TLuaState; const A: TValArr): TValArr;
var
  I: Integer;
  S: RawByteString;
begin
  S := '';
  for I := 0 to High(A) do
  begin
    if I > 0 then S := S + #9;
    S := S + L.ToStringMeta(A[I]);
  end;
  TLuaInterp(L).Out(S + #10);
  SetLength(Result, 0);
end;

function LbType(L: TLuaState; const A: TValArr): TValArr;
begin
  CheckAny(L, A, 0, 'type');
  Result := [L.NewStr(TypeName(A[0]))];
end;

function LbToString(L: TLuaState; const A: TValArr): TValArr;
begin
  CheckAny(L, A, 0, 'tostring');
  Result := [L.NewStr(L.ToStringMeta(A[0]))];
end;

function LbToNumber(L: TLuaState; const A: TValArr): TValArr;
var
  V, R: TValue;
  B: Int64;
  S: RawByteString;
  I: Integer;
  Neg: Boolean;
  N: Int64;
  D: Integer;
  C: Char;
begin
  if Length(A) < 2 then
  begin
    CheckAny(L, A, 0, 'tonumber');
    V := A[0];
    if V.K in [vkInt, vkFloat] then Result := [V]
    else if (V.K = vkStr) and StrToNumber(StrOf(V), R) then Result := [R]
    else Result := [NilValue];
    Exit;
  end;
  B := CheckInt(L, A, 1, 'tonumber');
  if (A[0].K <> vkStr) then TypeError(L, 0, 'tonumber', 'string', A);
  if (B < 2) or (B > 36) then ArgError(L, 1, 'tonumber', 'base out of range');
  S := Trim(StrOf(A[0]));
  Neg := False;
  I := 1;
  if (S <> '') and (S[1] = '-') then begin Neg := True; Inc(I); end
  else if (S <> '') and (S[1] = '+') then Inc(I);
  if I > Length(S) then begin Result := [NilValue]; Exit; end;
  N := 0;
  while I <= Length(S) do
  begin
    C := UpCase(S[I]);
    if C in ['0'..'9'] then D := Ord(C) - 48
    else if C in ['A'..'Z'] then D := Ord(C) - 55
    else begin Result := [NilValue]; Exit; end;
    if D >= B then begin Result := [NilValue]; Exit; end;
    N := N * B + D;
    Inc(I);
  end;
  if Neg then N := -N;
  Result := [MkInt(N)];
end;

function IpairsIter(L: TLuaState; const A: TValArr): TValArr;
var
  I: Int64;
  V: TValue;
begin
  I := CheckInt(L, A, 1, 'ipairs') + 1;
  if (Arg(A, 0).K = vkTable) and (TableOf(A[0]).Meta = nil) then V := TableOf(A[0]).GetInt(I)
  else V := TLuaInterp(L).Index(Arg(A, 0), MkInt(I));
  if V.K = vkNil then Result := [NilValue] else Result := [MkInt(I), V];
end;

function LbIpairs(L: TLuaState; const A: TValArr): TValArr;
var
  Ip: TLuaInterp;
begin
  Ip := TLuaInterp(L);
  CheckAny(L, A, 0, 'ipairs');
  Result := [Ip.GetField(Ip.Globals, '__ipairs_iter'), A[0], MkInt(0)];
end;

function LbNext(L: TLuaState; const A: TValArr): TValArr;
var
  T: TLTable;
  K, V: TValue;
  Found: Boolean;
begin
  T := CheckTable(L, A, 0, 'next');
  if not T.NextAfter(Arg(A, 1), K, V, Found) then
  begin
    if not Found then L.RuntimeError('invalid key to ''next''');
    Result := [NilValue];
    Exit;
  end;
  Result := [K, V];
end;

function LbPairs(L: TLuaState; const A: TValArr): TValArr;
var
  Ip: TLuaInterp;
  H: TValue;
begin
  Ip := TLuaInterp(L);
  CheckAny(L, A, 0, 'pairs');
  H := Ip.MetaField(A[0], '__pairs');
  if H.K <> vkNil then
  begin
    Result := Ip.Call(H, [A[0]]);
    while Length(Result) < 3 do begin SetLength(Result, Length(Result) + 1); Result[High(Result)] := NilValue; end;
    SetLength(Result, 3);
    Exit;
  end;
  CheckTable(L, A, 0, 'pairs');
  Result := [MkFunc(Ip.NextFn), A[0], NilValue];
end;

function LbRawGet(L: TLuaState; const A: TValArr): TValArr;
begin
  Result := [CheckTable(L, A, 0, 'rawget').Get(Arg(A, 1))];
end;

function LbRawSet(L: TLuaState; const A: TValArr): TValArr;
var
  K: TValue;
begin
  K := Arg(A, 1);
  if K.K = vkNil then L.RuntimeError('table index is nil');
  CheckTable(L, A, 0, 'rawset').SetV(K, Arg(A, 2));
  Result := [A[0]];
end;

function LbRawEqual(L: TLuaState; const A: TValArr): TValArr;
begin
  Result := [MkBool(RawEquals(Arg(A, 0), Arg(A, 1)))];
end;

function LbRawLen(L: TLuaState; const A: TValArr): TValArr;
var
  V: TValue;
begin
  V := Arg(A, 0);
  if V.K = vkTable then Result := [MkInt(TableOf(V).Length)]
  else if V.K = vkStr then Result := [MkInt(Length(StrOf(V)))]
  else ArgError(L, 0, 'rawlen', 'table or string expected');
end;

function LbSetMeta(L: TLuaState; const A: TValArr): TValArr;
var
  T: TLTable;
  M: TValue;
begin
  T := CheckTable(L, A, 0, 'setmetatable');
  M := Arg(A, 1);
  if (M.K <> vkNil) and (M.K <> vkTable) then TypeError(L, 1, 'setmetatable', 'nil or table', A);
  if (T.Meta <> nil) and (T.Meta.GetStr('__metatable').K <> vkNil) then
    L.RuntimeError('cannot change a protected metatable');
  if M.K = vkNil then T.Meta := nil else T.Meta := TableOf(M);
  TLuaInterp(L).NoteMetatable(T);
  Result := [A[0]];
end;

function LbGetMeta(L: TLuaState; const A: TValArr): TValArr;
var
  M: TLTable;
  P: TValue;
begin
  CheckAny(L, A, 0, 'getmetatable');
  M := L.MetaOf(A[0]);
  if M = nil then begin Result := [NilValue]; Exit; end;
  P := M.GetStr('__metatable');
  if P.K <> vkNil then Result := [P] else Result := [MkTable(M)];
end;

function LbAssert(L: TLuaState; const A: TValArr): TValArr;
begin
  CheckAny(L, A, 0, 'assert');
  if not Truthy(A[0]) then
  begin
    if Length(A) > 1 then TLuaInterp(L).ThrowValue(A[1]);
    L.RuntimeError('assertion failed!');
  end;
  Result := A;
end;

function LbError(L: TLuaState; const A: TValArr): TValArr;
var
  Ip: TLuaInterp;
  V: TValue;
  Lv: Int64;
begin
  Ip := TLuaInterp(L);
  V := Arg(A, 0);
  Lv := OptInt(L, A, 1, 1, 'error');
  if (V.K = vkStr) and (Lv > 0) then V := Ip.NewStr(Ip.Where(Lv) + StrOf(V));
  Ip.ThrowValue(V);
  SetLength(Result, 0);
end;

function LbPcall(L: TLuaState; const A: TValArr): TValArr;
var
  Ip: TLuaInterp;
  R: TValArr;
  SaveDepth, SaveLine: Integer;
  SaveChunk: TFuncProto;
  SaveFrame: TFrame;
  SaveRoot: Integer;
  I: Integer;
begin
  Ip := TLuaInterp(L);
  CheckAny(L, A, 0, 'pcall');
  SaveDepth := Ip.Depth;
  SaveChunk := Ip.CurProto;
  SaveFrame := Ip.CurFrame;
  SaveRoot := Ip.RootTop;
  SaveLine := Ip.CurLine;
  try
    if (A[0].K = vkFunc) and (FuncOf(A[0]).Native <> nil) then Ip.CurLine := -1;
    R := Ip.Call(A[0], Copy(A, 1, Length(A) - 1));
    Ip.CurLine := SaveLine;
    SetLength(Result, Length(R) + 1);
    Result[0] := MkBool(True);
    for I := 0 to High(R) do Result[I + 1] := R[I];
  except
    on E: ELuaError do
    begin
      Ip.Unwind(SaveFrame, SaveDepth, SaveRoot, SaveChunk);
      Ip.CurLine := SaveLine;
      Result := [MkBool(False), E.Value];
    end;
  end;
end;

function LbXpcall(L: TLuaState; const A: TValArr): TValArr;
var
  Ip: TLuaInterp;
  R: TValArr;
  SaveDepth, SaveLine: Integer;
  SaveChunk: TFuncProto;
  SaveFrame: TFrame;
  SaveRoot: Integer;
  I: Integer;
  H: TValue;
begin
  Ip := TLuaInterp(L);
  CheckAny(L, A, 1, 'xpcall');
  H := A[1];
  SaveDepth := Ip.Depth;
  SaveChunk := Ip.CurProto;
  SaveFrame := Ip.CurFrame;
  SaveRoot := Ip.RootTop;
  SaveLine := Ip.CurLine;
  try
    if (A[0].K = vkFunc) and (FuncOf(A[0]).Native <> nil) then Ip.CurLine := -1;
    R := Ip.Call(A[0], Copy(A, 2, Length(A) - 2));
    Ip.CurLine := SaveLine;
    SetLength(Result, Length(R) + 1);
    Result[0] := MkBool(True);
    for I := 0 to High(R) do Result[I + 1] := R[I];
  except
    on E: ELuaError do
    begin
      Ip.Unwind(SaveFrame, SaveDepth, SaveRoot, SaveChunk);
      Ip.CurLine := SaveLine;
      R := Ip.Call(H, [E.Value]);
      SetLength(Result, Length(R) + 1);
      Result[0] := MkBool(False);
      for I := 0 to High(R) do Result[I + 1] := R[I];
    end;
  end;
end;

function LbSelect(L: TLuaState; const A: TValArr): TValArr;
var
  N: Int64;
begin
  if (Arg(A, 0).K = vkStr) and (StrOf(A[0]) = '#') then
  begin
    Result := [MkInt(Length(A) - 1)];
    Exit;
  end;
  N := CheckInt(L, A, 0, 'select');
  if N < 0 then N := Length(A) + N
  else if N > Length(A) - 1 then N := Length(A);
  if N < 1 then ArgError(L, 0, 'select', 'index out of range');
  Result := Copy(A, N, Length(A) - N);
end;

function LbUnpack(L: TLuaState; const A: TValArr): TValArr;
var
  T: TValue;
  I, J, K: Int64;
begin
  T := Arg(A, 0);
  I := OptInt(L, A, 1, 1, 'unpack');
  if Arg(A, 2).K = vkNil then J := TLuaInterp(L).Len(T).I else J := CheckInt(L, A, 2, 'unpack');
  if I > J then begin SetLength(Result, 0); Exit; end;
  if J - I >= 10000000 then L.RuntimeError('too many results to unpack');
  SetLength(Result, J - I + 1);
  for K := I to J do Result[K - I] := TLuaInterp(L).Index(T, MkInt(K));
end;

function LbCollect(L: TLuaState; const A: TValArr): TValArr;
var
  Opt: string;
begin
  Opt := OptStr(L, A, 0, 'collect', 'collectgarbage');
  if Opt = 'count' then Result := [MkFloat(TLuaInterp(L).Heap.Bytes / 1024.0)]
  else if Opt = 'collect' then
  begin
    TLuaInterp(L).CollectGarbage;
    Result := [MkInt(0)];
  end
  else if Opt = 'step' then
  begin
    TLuaInterp(L).CollectGarbage;
    Result := [MkBool(True)];
  end
  else if Opt = 'isrunning' then Result := [MkBool(True)]
  else if (Opt = 'incremental') or (Opt = 'generational') then Result := [L.NewStr('incremental')]
  else if (Opt = 'stop') or (Opt = 'restart') then Result := [MkInt(0)]
  else if (Opt = 'setpause') or (Opt = 'setstepmul') then Result := [MkInt(100)]
  else ArgError(L, 0, 'collectgarbage', 'invalid option ''' + Opt + '''');
end;

function ChunkDisplayName(const Name: string; IsFile: Boolean): string;
var
  S: string;
  P: Integer;
begin
  if (Name <> '') and (Name[1] in ['=', '@']) then Result := Copy(Name, 2, Length(Name))
  else if IsFile then Result := Name
  else
  begin
    S := Name;
    P := Pos(#10, S);
    if P > 0 then S := Copy(S, 1, P - 1) + '...';
    if Length(S) > 40 then S := Copy(S, 1, 37) + '...';
    Result := '[string "' + S + '"]';
  end;
end;

function LoadSourceEnv(L: TLuaInterp; const Src: RawByteString; const ChunkName: string; out Fn: TValue; out Err: string;
  HasEnv: Boolean; const Env: TValue): Boolean;
var
  C: TLClosure;
begin
  Result := False;
  Err := '';
  try
    C := CompileChunk(L, Src, ChunkName, HasEnv);
    if HasEnv then C.Ups[0].V := Env;
    Fn := MkFunc(C);
    Result := True;
  except
    on E: ELuaSyntax do Err := E.Message;
  end;
end;

function LoadSource(L: TLuaInterp; const Src: RawByteString; const ChunkName: string; out Fn: TValue; out Err: string): Boolean;
begin
  Result := LoadSourceEnv(L, Src, ChunkName, Fn, Err, False, NilValue);
end;

function LbLoad(L: TLuaState; const A: TValArr): TValArr;
var
  Ip: TLuaInterp;
  Src: RawByteString;
  Name: string;
  Fn: TValue;
  Err: string;
  R: TValArr;
begin
  Ip := TLuaInterp(L);
  if Arg(A, 0).K = vkFunc then
  begin
    Src := '';
    repeat
      R := Ip.Call(A[0], []);
      if (Length(R) = 0) or (R[0].K = vkNil) or ((R[0].K = vkStr) and (StrOf(R[0]) = '')) then Break;
      if R[0].K <> vkStr then begin Result := [NilValue, Ip.NewStr('reader function must return a string')]; Exit; end;
      Src := Src + StrOf(R[0]);
    until False;
    Name := OptStr(L, A, 1, '=(load)', 'load');
  end
  else
  begin
    Src := CheckStr(L, A, 0, 'load');
    Name := OptStr(L, A, 1, Src, 'load');
  end;
  if LoadSourceEnv(Ip, Src, ChunkDisplayName(Name, False), Fn, Err, Length(A) > 3, Arg(A, 3)) then Result := [Fn]
  else Result := [NilValue, Ip.NewStr(Err)];
end;

function ReadChunkFile(Ip: TLuaInterp; const Name: string; out Src: RawByteString; out Err: string): Boolean;
begin
  Result := False;
  try
    Src := Ip.Files.ReadFile(Name);
    Result := True;
  except
    on E: EMKFile do Err := 'cannot open ' + Name;
  end;
end;

function LbLoadfile(L: TLuaState; const A: TValArr): TValArr;
var
  Ip: TLuaInterp;
  Src: RawByteString;
  Fn: TValue;
  Err, Name: string;
begin
  Ip := TLuaInterp(L);
  Name := CheckStr(L, A, 0, 'loadfile');
  if not ReadChunkFile(Ip, Name, Src, Err) then begin Result := [NilValue, Ip.NewStr(Err)]; Exit; end;
  if LoadSource(Ip, Src, Name, Fn, Err) then Result := [Fn] else Result := [NilValue, Ip.NewStr(Err)];
end;

function LbDofile(L: TLuaState; const A: TValArr): TValArr;
var
  Ip: TLuaInterp;
  Src: RawByteString;
  Fn: TValue;
  Err, Name: string;
begin
  Ip := TLuaInterp(L);
  Name := CheckStr(L, A, 0, 'dofile');
  if not ReadChunkFile(Ip, Name, Src, Err) then Ip.RuntimeError(Err);
  if not LoadSource(Ip, Src, Name, Fn, Err) then Ip.ThrowValue(Ip.NewStr(Err));
  Result := Ip.Call(Fn, []);
end;

function LbRequire(L: TLuaState; const A: TValArr): TValArr;
var
  Ip: TLuaInterp;
  Name, FName: string;
  Pkg, Loaded, Preload: TLTable;
  V, Fn, Loader: TValue;
  Src: RawByteString;
  Err: string;
  R: TValArr;
  Cands: array[0..1] of string;
  I: Integer;
  Found: Boolean;
begin
  Ip := TLuaInterp(L);
  Name := CheckStr(L, A, 0, 'require');
  Pkg := TableOf(Ip.GetField(Ip.Globals, 'package'));
  Loaded := TableOf(Ip.GetField(Pkg, 'loaded'));
  V := Loaded.GetStr(Name);
  if V.K <> vkNil then begin Result := [V]; Exit; end;
  Preload := TableOf(Ip.GetField(Pkg, 'preload'));
  Loader := Preload.GetStr(Name);
  if Loader.K = vkNil then
  begin
    FName := StringReplace(Name, '.', '/', [rfReplaceAll]);
    Cands[0] := FName + '.lua';
    Cands[1] := FName + '/init.lua';
    Found := False;
    for I := 0 to 1 do
      if ReadChunkFile(Ip, Cands[I], Src, Err) then begin Found := True; Break; end;
    if not Found then
      Ip.RuntimeError('module ''' + Name + ''' not found:' + #10#9'no field package.preload[''' + Name + ''']' + #10#9'no file ''' + Cands[0] + '''');
    if not LoadSource(Ip, Src, Cands[I], Fn, Err) then Ip.RuntimeError('error loading module ''' + Name + ''' from file ''' + Cands[I] + ''':' + #10#9 + Err);
    Loader := Fn;
    R := Ip.Call(Loader, [Ip.NewStr(Name), Ip.NewStr(Cands[I])]);
  end
  else
    R := Ip.Call(Loader, [Ip.NewStr(Name), Ip.NewStr(':preload:')]);
  if (Length(R) > 0) and (R[0].K <> vkNil) then V := R[0]
  else
  begin
    V := Loaded.GetStr(Name);
    if V.K = vkNil then V := MkBool(True);
  end;
  Loaded.SetV(Ip.NewStr(Name), V);
  Result := [V];
end;

{ ---------------- table ---------------- }

function TbInsert(L: TLuaState; const A: TValArr): TValArr;
var
  T: TLTable;
  N, P: Int64;
begin
  T := CheckTable(L, A, 0, 'insert');
  N := T.Length;
  SetLength(Result, 0);
  case Length(A) of
    2: T.SetInt(N + 1, A[1]);
    3:
      begin
        P := CheckInt(L, A, 1, 'insert');
        if (P < 1) or (P > N + 1) then ArgError(L, 1, 'insert', 'position out of bounds');
        T.Insert(P, A[2]);
      end;
  else
    L.RuntimeError('wrong number of arguments to ''insert''');
  end;
end;

function TbRemove(L: TLuaState; const A: TValArr): TValArr;
var
  T: TLTable;
  N, P: Int64;
begin
  T := CheckTable(L, A, 0, 'remove');
  N := T.Length;
  P := OptInt(L, A, 1, N, 'remove');
  if Length(A) > 1 then
  begin
    if (N + 1 = P) then begin Result := [T.GetInt(P)]; T.SetInt(P, NilValue); Exit; end;
    if (N = 0) and (P = 0) then begin Result := [T.GetInt(P)]; Exit; end;
    if (P < 1) or (P > N + 1) then ArgError(L, 1, 'remove', 'position out of bounds');
  end;
  if N = 0 then begin Result := [NilValue]; Exit; end;
  Result := [T.Remove(P)];
end;

function TbConcat(L: TLuaState; const A: TValArr): TValArr;
var
  T: TLTable;
  Sep, R: RawByteString;
  I, J, K: Int64;
  V: TValue;
begin
  T := CheckTable(L, A, 0, 'concat');
  Sep := OptStr(L, A, 1, '', 'concat');
  I := OptInt(L, A, 2, 1, 'concat');
  if Arg(A, 3).K = vkNil then J := T.Length else J := CheckInt(L, A, 3, 'concat');
  R := '';
  for K := I to J do
  begin
    V := T.GetInt(K);
    if not (V.K in [vkStr, vkInt, vkFloat]) then
      L.RuntimeError('invalid value (' + TypeName(V) + ') at index ' + IntToStr(K) + ' in table for ''concat''');
    if V.K = vkStr then R := R + StrOf(V) else R := R + NumberToStr(V);
    if K < J then R := R + Sep;
  end;
  Result := [L.NewStr(R)];
end;

function TbUnpack(L: TLuaState; const A: TValArr): TValArr;
begin
  Result := LbUnpack(L, A);
end;

function TbPack(L: TLuaState; const A: TValArr): TValArr;
var
  T: TLTable;
  I: Integer;
begin
  T := L.NewTable;
  for I := 0 to High(A) do T.SetInt(I + 1, A[I]);
  TLuaInterp(L).SetField(T, 'n', MkInt(Length(A)));
  Result := [MkTable(T)];
end;

function TbMove(L: TLuaState; const A: TValArr): TValArr;
var
  A1, T2: TLTable;
  F, E, T, I: Int64;
begin
  A1 := CheckTable(L, A, 0, 'move');
  F := CheckInt(L, A, 1, 'move');
  E := CheckInt(L, A, 2, 'move');
  T := CheckInt(L, A, 3, 'move');
  if Arg(A, 4).K = vkNil then T2 := A1 else T2 := CheckTable(L, A, 4, 'move');
  if E >= F then
  begin
    { the checks of real Lua: no wrap-around of the element count or of the destination }
    if not ((F > 0) or (E < High(Int64) + F)) then L.RuntimeError('bad argument #3 to ''move'' (too many elements to move)');
    if T > High(Int64) - (E - F + 1) + 1 then L.RuntimeError('bad argument #4 to ''move'' (destination wrap around)');
    if (T > E) or (T <= F) or (T2 <> A1) then
      for I := 0 to E - F do
      begin
        if (I and 4095) = 4095 then TLuaInterp(L).CheckLimits;   { a long move must stay interruptible (-T, Ctrl-C) }
        T2.SetInt(T + I, A1.GetInt(F + I));
      end
    else
      for I := E - F downto 0 do
      begin
        if (I and 4095) = 4095 then TLuaInterp(L).CheckLimits;
        T2.SetInt(T + I, A1.GetInt(F + I));
      end;
  end;
  Result := [MkTable(T2)];
end;

function TbSort(L: TLuaState; const A: TValArr): TValArr;
var
  Ip: TLuaInterp;
  T: TLTable;
  N, I: Integer;
  Items, Tmp: TValArr;
  Cmp: TValue;

  function DefaultLess(const X, Y: TValue): Boolean;
  begin
    Result := Ip.LessThan(X, Y);
  end;

  function LessFn(const X, Y: TValue): Boolean;
  var
    R: TValArr;
  begin
    R := Ip.Call(Cmp, [X, Y]);
    Result := (Length(R) > 0) and Truthy(R[0]);
  end;

  procedure MergeSort(Lo, Hi: Integer);
  var
    Mid, P, Q, K: Integer;
  begin
    if Hi - Lo < 1 then Exit;
    Mid := (Lo + Hi) div 2;
    MergeSort(Lo, Mid);
    MergeSort(Mid + 1, Hi);
    P := Lo; Q := Mid + 1; K := Lo;
    while (P <= Mid) and (Q <= Hi) do
    begin
      if (Cmp.K = vkNil) then
      begin
        if DefaultLess(Items[Q], Items[P]) then begin Tmp[K] := Items[Q]; Inc(Q); end
        else begin Tmp[K] := Items[P]; Inc(P); end;
      end
      else
      begin
        if LessFn(Items[Q], Items[P]) then begin Tmp[K] := Items[Q]; Inc(Q); end
        else begin Tmp[K] := Items[P]; Inc(P); end;
      end;
      Inc(K);
    end;
    while P <= Mid do begin Tmp[K] := Items[P]; Inc(P); Inc(K); end;
    while Q <= Hi do begin Tmp[K] := Items[Q]; Inc(Q); Inc(K); end;
    for K := Lo to Hi do Items[K] := Tmp[K];
  end;

begin
  Ip := TLuaInterp(L);
  T := CheckTable(L, A, 0, 'sort');
  Cmp := Arg(A, 1);
  if (Cmp.K <> vkNil) and (Cmp.K <> vkFunc) then TypeError(L, 1, 'sort', 'function', A);
  N := T.Length;
  SetLength(Items, N);
  SetLength(Tmp, N);
  for I := 0 to N - 1 do Items[I] := T.GetInt(I + 1);
  if N > 1 then MergeSort(0, N - 1);
  for I := 0 to N - 1 do T.SetInt(I + 1, Items[I]);
  SetLength(Result, 0);
end;

{ ---------------- math ---------------- }

function MFloor(L: TLuaState; const A: TValArr): TValArr;
var
  V: TValue;
  I: Int64;
begin
  V := CheckNumVal(L, A, 0, 'floor');
  if V.K = vkInt then begin Result := [V]; Exit; end;
  if FloatToInt(FloorD(V.N), I) then Result := [MkInt(I)] else Result := [MkFloat(FloorD(V.N))];
end;

function MCeil(L: TLuaState; const A: TValArr): TValArr;
var
  V: TValue;
  I: Int64;
begin
  V := CheckNumVal(L, A, 0, 'ceil');
  if V.K = vkInt then begin Result := [V]; Exit; end;
  if FloatToInt(CeilD(V.N), I) then Result := [MkInt(I)] else Result := [MkFloat(CeilD(V.N))];
end;

function MAbs(L: TLuaState; const A: TValArr): TValArr;
var
  V: TValue;
begin
  V := CheckNumVal(L, A, 0, 'abs');
  if V.K = vkInt then begin if V.I < 0 then Result := [MkInt(-V.I)] else Result := [V]; end
  else Result := [MkFloat(Abs(V.N))];
end;

function MSqrt(L: TLuaState; const A: TValArr): TValArr;
begin
  Result := [MkFloat(Sqrt(CheckNum(L, A, 0, 'sqrt')))];
end;

function MSin(L: TLuaState; const A: TValArr): TValArr;
begin
  Result := [MkFloat(Sin(CheckNum(L, A, 0, 'sin')))];
end;

function MCos(L: TLuaState; const A: TValArr): TValArr;
begin
  Result := [MkFloat(Cos(CheckNum(L, A, 0, 'cos')))];
end;

function MTan(L: TLuaState; const A: TValArr): TValArr;
begin
  Result := [MkFloat(Tan(CheckNum(L, A, 0, 'tan')))];
end;

function MAsin(L: TLuaState; const A: TValArr): TValArr;
begin
  Result := [MkFloat(ArcSin(CheckNum(L, A, 0, 'asin')))];
end;

function MAcos(L: TLuaState; const A: TValArr): TValArr;
begin
  Result := [MkFloat(ArcCos(CheckNum(L, A, 0, 'acos')))];
end;

function MAtan(L: TLuaState; const A: TValArr): TValArr;
begin
  Result := [MkFloat(ArcTan2(CheckNum(L, A, 0, 'atan'), 1.0 * 1))];
  if Length(A) > 1 then Result := [MkFloat(ArcTan2(CheckNum(L, A, 0, 'atan'), CheckNum(L, A, 1, 'atan')))];
end;

function MExp(L: TLuaState; const A: TValArr): TValArr;
begin
  Result := [MkFloat(Exp(CheckNum(L, A, 0, 'exp')))];
end;

function MLog(L: TLuaState; const A: TValArr): TValArr;
var
  X, B: Double;
begin
  X := CheckNum(L, A, 0, 'log');
  if Arg(A, 1).K = vkNil then Result := [MkFloat(Ln(X))]
  else
  begin
    B := CheckNum(L, A, 1, 'log');
    if B = 2 then Result := [MkFloat(Log2(X))]
    else if B = 10 then Result := [MkFloat(Log10(X))]
    else Result := [MkFloat(Ln(X) / Ln(B))];
  end;
end;

function MPow(L: TLuaState; const A: TValArr): TValArr;
begin
  Result := [MkFloat(Power(CheckNum(L, A, 0, 'pow'), CheckNum(L, A, 1, 'pow')))];
end;

function MFmod(L: TLuaState; const A: TValArr): TValArr;
var
  X, Y: TValue;
begin
  X := CheckNumVal(L, A, 0, 'fmod');
  Y := CheckNumVal(L, A, 1, 'fmod');
  if (X.K = vkInt) and (Y.K = vkInt) then
  begin
    if Y.I = 0 then ArgError(L, 1, 'fmod', 'zero');
    if Y.I = -1 then Result := [MkInt(0)] else Result := [MkInt(X.I mod Y.I)];
  end
  else
  begin
    if X.K = vkInt then X := MkFloat(X.I);
    if Y.K = vkInt then Y := MkFloat(Y.I);
    Result := [MkFloat(X.N - Int(X.N / Y.N) * Y.N)];
    if IsInfinite(Y.N) and not IsInfinite(X.N) then Result := [X];
  end;
end;

function MModf(L: TLuaState; const A: TValArr): TValArr;
var
  X: Double;
  IP: Double;
  I: Int64;
begin
  if Arg(A, 0).K = vkInt then begin Result := [A[0], MkFloat(0)]; Exit; end;
  X := CheckNum(L, A, 0, 'modf');
  if IsInfinite(X) then begin Result := [MkFloat(X), MkFloat(0)]; Exit; end;
  IP := Int(X);
  if FloatToInt(IP, I) then Result := [MkInt(I), MkFloat(X - IP)] else Result := [MkFloat(IP), MkFloat(X - IP)];
end;

function MMax(L: TLuaState; const A: TValArr): TValArr;
var
  I: Integer;
  M, V: TValue;
begin
  M := CheckNumVal(L, A, 0, 'max');
  for I := 1 to High(A) do
  begin
    V := CheckNumVal(L, A, I, 'max');
    if LessThanNum(M, V) then M := V;
  end;
  Result := [M];
end;

function MMin(L: TLuaState; const A: TValArr): TValArr;
var
  I: Integer;
  M, V: TValue;
begin
  M := CheckNumVal(L, A, 0, 'min');
  for I := 1 to High(A) do
  begin
    V := CheckNumVal(L, A, I, 'min');
    if LessThanNum(V, M) then M := V;
  end;
  Result := [M];
end;

function MToInteger(L: TLuaState; const A: TValArr): TValArr;
var
  V: TValue;
  I: Int64;
begin
  CheckAny(L, A, 0, 'tointeger');
  V := A[0];
  if (V.K = vkStr) then begin if not StrToNumber(StrOf(V), V) then begin Result := [NilValue]; Exit; end; end;
  if V.K = vkInt then Result := [V]
  else if (V.K = vkFloat) and FloatToInt(V.N, I) then Result := [MkInt(I)]
  else Result := [NilValue];
end;

function MType(L: TLuaState; const A: TValArr): TValArr;
begin
  CheckAny(L, A, 0, 'type');
  case A[0].K of
    vkInt: Result := [L.NewStr('integer')];
    vkFloat: Result := [L.NewStr('float')];
  else
    Result := [NilValue];
  end;
end;

function MUlt(L: TLuaState; const A: TValArr): TValArr;
begin
  Result := [MkBool(QWord(CheckInt(L, A, 0, 'ult')) < QWord(CheckInt(L, A, 1, 'ult')))];
end;

function NextRand(Ip: TLuaInterp): QWord;
var
  S: ^QWord;
  R, T: QWord;
begin
  S := @Ip.RandState[0];
  { xoshiro256** }
  R := RolQWord(S[1] * 5, 7) * 9;
  T := S[1] shl 17;
  S[2] := S[2] xor S[0];
  S[3] := S[3] xor S[1];
  S[1] := S[1] xor S[2];
  S[0] := S[0] xor S[3];
  S[2] := S[2] xor T;
  S[3] := RolQWord(S[3], 45);
  Result := R;
end;

function MRandom(L: TLuaState; const A: TValArr): TValArr;
var
  Ip: TLuaInterp;
  R: QWord;
  Lo, Hi, Range, Lim: QWord;
begin
  Ip := TLuaInterp(L);
  R := NextRand(Ip);
  if Length(A) = 0 then begin Result := [MkFloat((R shr 11) * (0.5 / (QWord(1) shl 52)))]; Exit; end;
  if Length(A) = 1 then begin Lo := 1; Hi := QWord(CheckInt(L, A, 0, 'random')); if Hi = 0 then begin Result := [MkInt(Int64(R))]; Exit; end; end
  else begin Lo := QWord(CheckInt(L, A, 0, 'random')); Hi := QWord(CheckInt(L, A, 1, 'random')); end;
  if Int64(Lo) > Int64(Hi) then ArgError(L, Length(A) - 1, 'random', 'interval is empty');
  Range := Hi - Lo;
  if Range = High(QWord) then begin Result := [MkInt(Int64(R))]; Exit; end;
  { project into the interval without bias }
  Inc(Range);
  Lim := High(QWord) - (High(QWord) mod Range) - 1;
  while R > Lim do R := NextRand(Ip);
  Result := [MkInt(Int64(Lo + (R mod Range)))];
end;

function MRandomSeed(L: TLuaState; const A: TValArr): TValArr;
var
  Ip: TLuaInterp;
  N1, N2: QWord;
  I: Integer;
begin
  Ip := TLuaInterp(L);
  if Length(A) = 0 then begin N1 := QWord(MKTicks); N2 := QWord(MKUnixTime); end
  else
  begin
    if A[0].K = vkFloat then N1 := QWord(PInt64(@A[0].N)^) else N1 := QWord(CheckInt(L, A, 0, 'randomseed'));
    N2 := QWord(OptInt(L, A, 1, 0, 'randomseed'));
  end;
  Ip.RandState[0] := N1; Ip.RandState[1] := $FF; Ip.RandState[2] := N2; Ip.RandState[3] := 0;
  for I := 1 to 16 do NextRand(Ip);
  SetLength(Result, 0);
end;

function ErrnoOf(const Code: string): Integer;
begin
  if Code = 'ENOENT' then Result := 2
  else if Code = 'EACCES' then Result := 13
  else if Code = 'EEXIST' then Result := 17
  else if Code = 'ENOTDIR' then Result := 20
  else if Code = 'EINVAL' then Result := 22
  else if Code = 'EPERM' then Result := 1
  else Result := 5;
end;

function ErrnoText(const Code: string): string;
begin
  if Code = 'ENOENT' then Result := 'No such file or directory'
  else if Code = 'EACCES' then Result := 'Permission denied'
  else if Code = 'EEXIST' then Result := 'File exists'
  else if Code = 'ENOTDIR' then Result := 'Not a directory'
  else if Code = 'EINVAL' then Result := 'Invalid argument'
  else if Code = 'EPERM' then Result := 'Operation not permitted'
  else Result := 'Input/output error';
end;

{ ---------------- os ---------------- }

function OsTime(L: TLuaState; const A: TValArr): TValArr;
var
  T: TLTable;
  Y, Mo, D, H, Mi, S: Int64;
  DT: TDateTime;
  U: Int64;
  Ip: TLuaInterp;

  function Fld(const N: string; Def: Int64; Req: Boolean): Int64;
  var
    V: TValue;
  begin
    V := Ip.GetField(T, N);
    if V.K = vkNil then
    begin
      if Req then L.RuntimeError('field ''' + N + ''' missing in date table');
      Result := Def;
    end
    else if not ToInteger(V, Result) then L.RuntimeError('field ''' + N + ''' is not an integer');
  end;

begin
  Ip := TLuaInterp(L);
  if Arg(A, 0).K = vkNil then begin Result := [MkInt(MKUnixTime)]; Exit; end;
  T := CheckTable(L, A, 0, 'time');
  Y := Fld('year', 0, True); Mo := Fld('month', 0, True); D := Fld('day', 0, True);
  H := Fld('hour', 12, False); Mi := Fld('min', 0, False); S := Fld('sec', 0, False);
  { real Lua wants every field to fit a C int; EncodeDate wants a year 1..9999 }
  if (Abs(Y) > MaxInt) or (Abs(Mo) > MaxInt) or (Abs(D) > MaxInt) or (Abs(H) > MaxInt) or (Abs(Mi) > MaxInt) or (Abs(S) > MaxInt) then
    L.RuntimeError('field out-of-bound');
  { normalise months, then add days/hours as offsets }
  Y := Y + (Mo - 1) div 12; Mo := (Mo - 1) mod 12;
  if Mo < 0 then begin Mo := Mo + 12; Dec(Y); end;
  if (Y < 1) or (Y > 9999) then L.RuntimeError('time result cannot be represented in this installation');
  DT := EncodeDate(Y, Mo + 1, 1) + (D - 1) + (H * 3600 + Mi * 60 + S) / 86400.0;
  U := Round((DT - EncodeDate(1970, 1, 1)) * 86400.0) - MKLocalUtcOffset * 60;
  Result := [MkInt(U)];
end;

function OsClock(L: TLuaState; const A: TValArr): TValArr;
var
  Ip: TLuaInterp;
begin
  Ip := TLuaInterp(L);
  Result := [MkFloat((MKTicks - Ip.StartMs) / 1000.0)];
end;

function OsDate(L: TLuaState; const A: TValArr): TValArr;
var
  Ip: TLuaInterp;
  Fmt: RawByteString;
  T: Int64;
  Utc: Boolean;
  DT: TDateTime;
  Y, Mo, D, H, Mi, S, Ms: Word;
  Tb: TLTable;
  I: Integer;
  R: RawByteString;
  C: Char;
  Days: array[0..6] of string = ('Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday');
  Months: array[1..12] of string = ('January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December');
  Wd, Yd: Integer;

  function Two(N: Integer): string;
  begin
    Result := Format('%.2d', [N]);
  end;

begin
  Ip := TLuaInterp(L);
  Fmt := OptStr(L, A, 0, '%c', 'date');
  if Arg(A, 1).K = vkNil then T := MKUnixTime else T := CheckInt(L, A, 1, 'date');
  Utc := (Fmt <> '') and (Fmt[1] = '!');
  if Utc then Delete(Fmt, 1, 1);
  { years 1..9999 only (TDateTime); real Lua says the same for a time it cannot represent }
  if (T < -62135596800 + 86400) or (T > 253402300799 - 86400) then L.RuntimeError('date result cannot be represented in this installation');
  DT := EncodeDate(1970, 1, 1) + T / 86400.0;
  if not Utc then DT := DT + MKLocalUtcOffset / 1440.0;
  DecodeDate(DT, Y, Mo, D);
  DecodeTime(DT, H, Mi, S, Ms);
  Wd := DayOfWeek(DT) - 1;
  Yd := Trunc(DT) - Trunc(EncodeDate(Y, 1, 1)) + 1;
  if Copy(Fmt, 1, 2) = '*t' then
  begin
    Tb := L.NewTable;
    Ip.SetField(Tb, 'year', MkInt(Y)); Ip.SetField(Tb, 'month', MkInt(Mo)); Ip.SetField(Tb, 'day', MkInt(D));
    Ip.SetField(Tb, 'hour', MkInt(H)); Ip.SetField(Tb, 'min', MkInt(Mi)); Ip.SetField(Tb, 'sec', MkInt(S));
    Ip.SetField(Tb, 'wday', MkInt(Wd + 1)); Ip.SetField(Tb, 'yday', MkInt(Yd)); Ip.SetField(Tb, 'isdst', MkBool(False));
    Result := [MkTable(Tb)];
    Exit;
  end;
  R := '';
  I := 1;
  while I <= Length(Fmt) do
  begin
    C := Fmt[I];
    if (C <> '%') or (I = Length(Fmt)) then begin R := R + C; Inc(I); Continue; end;
    Inc(I);
    case Fmt[I] of
      'Y': R := R + IntToStr(Y);
      'y': R := R + Two(Y mod 100);
      'm': R := R + Two(Mo);
      'd': R := R + Two(D);
      'H': R := R + Two(H);
      'M': R := R + Two(Mi);
      'S': R := R + Two(S);
      'I': R := R + Two(((H + 11) mod 12) + 1);
      'p': if H < 12 then R := R + 'AM' else R := R + 'PM';
      'A': R := R + Days[Wd];
      'a': R := R + Copy(Days[Wd], 1, 3);
      'B': R := R + Months[Mo];
      'b', 'h': R := R + Copy(Months[Mo], 1, 3);
      'j': R := R + Format('%.3d', [Yd]);
      'w': R := R + IntToStr(Wd);
      'c': R := R + Copy(Days[Wd], 1, 3) + ' ' + Copy(Months[Mo], 1, 3) + ' ' + Format('%2d', [D]) + ' ' + Two(H) + ':' + Two(Mi) + ':' + Two(S) + ' ' + IntToStr(Y);
      'x', 'D': R := R + Two(Mo) + '/' + Two(D) + '/' + Two(Y mod 100);
      'X', 'T': R := R + Two(H) + ':' + Two(Mi) + ':' + Two(S);
      'F': R := R + IntToStr(Y) + '-' + Two(Mo) + '-' + Two(D);
      'R': R := R + Two(H) + ':' + Two(Mi);
      '%': R := R + '%';
    else
      Ip.RuntimeError('bad argument #1 to ''date'' (invalid conversion specifier ''%' + Fmt[I] + ''')');
    end;
    Inc(I);
  end;
  Result := [L.NewStr(R)];
end;

function OsGetenv(L: TLuaState; const A: TValArr): TValArr;
begin
  CheckStr(L, A, 0, 'getenv');
  Result := [NilValue];       // a script does not see the environment of the host
end;

function OsExit(L: TLuaState; const A: TValArr): TValArr;
var
  C: Int64;
begin
  if Arg(A, 0).K = vkBool then begin if A[0].I <> 0 then C := 0 else C := 1; end
  else C := OptInt(L, A, 0, 0, 'exit');
  raise EMKHalt.CreateCode(C);
end;

function OsRemove(L: TLuaState; const A: TValArr): TValArr;
var
  Ip: TLuaInterp;
  N: string;
begin
  Ip := TLuaInterp(L);
  N := CheckStr(L, A, 0, 'remove');
  try
    Ip.Files.Remove(N);
    Result := [MkBool(True)];
  except
    on E: EMKFile do Result := [NilValue, Ip.NewStr(N + ': ' + ErrnoText(E.Code)), MkInt(ErrnoOf(E.Code))];
  end;
end;

function OsRename(L: TLuaState; const A: TValArr): TValArr;
var
  Ip: TLuaInterp;
  N1, N2: string;
begin
  Ip := TLuaInterp(L);
  N1 := CheckStr(L, A, 0, 'rename');
  N2 := CheckStr(L, A, 1, 'rename');
  try
    Ip.Files.Rename(N1, N2);
    Result := [MkBool(True)];
  except
    on E: EMKFile do Result := [NilValue, Ip.NewStr(N1 + ': ' + ErrnoText(E.Code)), MkInt(ErrnoOf(E.Code))];
  end;
end;

function OsTmpname(L: TLuaState; const A: TValArr): TValArr;
begin
  Result := [L.NewStr('lua_' + IntToStr(MKProcessID) + '_' + IntToStr(MKTicks))];
end;

function OsDifftime(L: TLuaState; const A: TValArr): TValArr;
begin
  Result := [MkFloat(CheckNum(L, A, 0, 'difftime') - CheckNum(L, A, 1, 'difftime'))];
end;

{ ---------------- io ---------------- }

type
  TLFile = class
  public
    Name: string;
    Data: RawByteString;
    Pos: Integer;           // 0-based
    CanRead, CanWrite, Append, Dirty, Closed: Boolean;
    Kind: Integer;          // 0 = a file of the harness, 1 = stdin, 2 = stdout, 3 = stderr
    Files: TMKFiles;
    procedure Flush;
  end;

procedure TLFile.Flush;
begin
  if (Kind = 0) and Dirty and CanWrite then
  begin
    Files.WriteFile(Name, Data);
    Dirty := False;
  end;
end;

procedure CloseAllFiles(L: TLuaInterp);
var
  I: Integer;
  F: TLFile;
begin
  if L.OpenFiles = nil then Exit;
  for I := 0 to L.OpenFiles.Count - 1 do
  begin
    F := TLFile(L.OpenFiles[I]);
    if not F.Closed then
    begin
      try F.Flush; except on EMKFile do ; end;
      F.Closed := True;
    end;
  end;
end;

function NewFileValue(Ip: TLuaInterp; F: TLFile): TValue;
var
  T: TLTable;
begin
  T := Ip.NewTable;
  T.IsUD := True;
  T.UData := F;           // freed with the table
  Ip.Heap.Pin(T);         // OpenFiles refers to F, so the handle must outlive collections
  T.Meta := Ip.FileMeta;
  if Ip.OpenFiles = nil then Ip.OpenFiles := TList.Create;
  Ip.OpenFiles.Add(F);
  Result := MkTable(T);
end;

function GetFile(L: TLuaState; const A: TValArr; I: Integer; const Fn: string; Open: Boolean = True): TLFile;
var
  V: TValue;
begin
  V := Arg(A, I);
  if (V.K <> vkTable) or not TableOf(V).IsUD or not (TableOf(V).UData is TLFile) then TypeError(L, I, Fn, 'FILE*', A);
  Result := TLFile(TableOf(V).UData);
  if Open and Result.Closed then L.RuntimeError('attempt to use a closed file');
end;

function FillStdin(Ip: TLuaInterp; F: TLFile): Boolean;
var
  Line: RawByteString;
begin
  { stdin is read a line at a time from the terminal into F.Data; True when more text arrived }
  Result := False;
  if (F.Kind <> 1) or F.Closed then Exit;
  if Ip.ReadLine(Line) then
  begin
    F.Data := Copy(F.Data, F.Pos + 1, MaxInt) + Line + #10;
    F.Pos := 0;
    Result := True;
  end
  else F.Closed := F.Closed;
end;

function ReadLineFrom(Ip: TLuaInterp; F: TLFile; KeepNL: Boolean; out S: RawByteString): Boolean;
var
  P: Integer;
begin
  while True do
  begin
    P := F.Pos + 1;
    while (P <= Length(F.Data)) and (F.Data[P] <> #10) do Inc(P);
    if P <= Length(F.Data) then Break;         // a whole line is there
    if not FillStdin(Ip, F) then Break;
  end;
  if F.Pos >= Length(F.Data) then begin Result := False; Exit; end;
  P := F.Pos + 1;
  while (P <= Length(F.Data)) and (F.Data[P] <> #10) do Inc(P);
  if KeepNL and (P <= Length(F.Data)) then S := Copy(F.Data, F.Pos + 1, P - F.Pos)
  else S := Copy(F.Data, F.Pos + 1, P - F.Pos - 1);
  F.Pos := P;
  Result := True;
end;

function ReadFormats(L: TLuaState; F: TLFile; const A: TValArr; First: Integer; const Fn: string): TValArr;
var
  Ip: TLuaInterp;
  I, N: Integer;
  Fm: RawByteString;
  S: RawByteString;
  V: TValue;
  Cnt: Int64;
  Ok: Boolean;
  P, Q: Integer;
begin
  Ip := TLuaInterp(L);
  if not F.CanRead then begin Result := [NilValue, Ip.NewStr('Bad file descriptor'), MkInt(9)]; Exit; end;
  N := Length(A) - First;
  SetLength(Result, 0);
  if N <= 0 then
  begin
    Ok := ReadLineFrom(Ip, F, False, S);
    if Ok then Result := [Ip.NewStr(S)] else Result := [NilValue];
    Exit;
  end;
  SetLength(Result, N);
  for I := 0 to N - 1 do
  begin
    V := A[First + I];
    Ok := True;
    if V.K in [vkInt, vkFloat] then
    begin
      ToInteger(V, Cnt);
      while (Length(F.Data) - F.Pos < Cnt) and FillStdin(Ip, F) do ;
      if F.Pos >= Length(F.Data) then begin Ok := False; Result[I] := NilValue; end
      else begin Result[I] := Ip.NewStr(Copy(F.Data, F.Pos + 1, Cnt)); Inc(F.Pos, Length(StrOf(Result[I]))); end;
    end
    else
    begin
      Fm := CheckStr(L, A, First + I, Fn);
      if (Fm <> '') and (Fm[1] = '*') then Delete(Fm, 1, 1);
      if Fm = '' then ArgError(L, First + I, Fn, 'invalid format');
      case Fm[1] of
        'l': if ReadLineFrom(Ip, F, False, S) then Result[I] := Ip.NewStr(S) else begin Result[I] := NilValue; Ok := False; end;
        'L': if ReadLineFrom(Ip, F, True, S) then Result[I] := Ip.NewStr(S) else begin Result[I] := NilValue; Ok := False; end;
        'a':
          begin
            while FillStdin(Ip, F) do ;
            Result[I] := Ip.NewStr(Copy(F.Data, F.Pos + 1, Length(F.Data)));
            F.Pos := Length(F.Data);
          end;
        'n':
          begin
            repeat
              P := F.Pos + 1;
              while (P <= Length(F.Data)) and (F.Data[P] in [' ', #9, #10, #13, #11, #12]) do Inc(P);
              if P <= Length(F.Data) then Break;
              F.Pos := Length(F.Data);
            until not FillStdin(Ip, F);
            P := F.Pos + 1;
            while (P <= Length(F.Data)) and (F.Data[P] in [' ', #9, #10, #13, #11, #12]) do Inc(P);
            Q := P;
            while (Q <= Length(F.Data)) and (F.Data[Q] in ['0'..'9', '+', '-', '.', 'x', 'X', 'a'..'f', 'A'..'F', 'p', 'P']) do Inc(Q);
            if (Q > P) and StrToNumber(Copy(F.Data, P, Q - P), V) then begin Result[I] := V; F.Pos := Q - 1; end
            else begin Result[I] := NilValue; Ok := False; F.Pos := Q - 1; end;
          end;
      else
        ArgError(L, First + I, Fn, 'invalid format');
      end;
    end;
    if not Ok then begin SetLength(Result, I + 1); Exit; end;
  end;
end;

function WriteValues(L: TLuaState; F: TLFile; const A: TValArr; First: Integer; const Fn: string): Boolean;
var
  Ip: TLuaInterp;
  I: Integer;
  S: RawByteString;
begin
  Ip := TLuaInterp(L);
  Result := True;
  for I := First to High(A) do
  begin
    if A[I].K = vkFloat then S := FormatFloat14(A[I].N)       // io.write prints a float with %.14g only (2.0 gives 2)
    else S := CheckStr(L, A, I, Fn);
    case F.Kind of
      2, 3: Ip.Out(S);
      0:
        begin
          if not F.CanWrite then begin Ip.IoErrno := 9; Result := False; Continue; end;
          if F.Append then F.Pos := Length(F.Data);
          if (Ip.Limits.MaxFileBytes > 0) and (Int64(F.Pos) + Length(S) > Ip.Limits.MaxFileBytes) and
             (Int64(F.Pos) + Length(S) > Length(F.Data)) then
          begin
            Ip.IoErrno := 27;                // File too large
            Result := False;
            Continue;
          end;
          if F.Pos >= Length(F.Data) then F.Data := F.Data + S
          else
          begin
            if F.Pos + Length(S) > Length(F.Data) then SetLength(F.Data, F.Pos + Length(S));
            Move(S[1], F.Data[F.Pos + 1], Length(S));
          end;
          Inc(F.Pos, Length(S));
          F.Dirty := True;
        end;
    else
      Result := False;
    end;
  end;
end;

function IoWrite(L: TLuaState; const A: TValArr): TValArr;
var
  Ip: TLuaInterp;
begin
  Ip := TLuaInterp(L);
  WriteValues(L, TLFile(TableOf(Ip.GetField(TableOf(Ip.GetField(Ip.Globals, 'io')), 'stdout')).UData), A, 0, 'write');
  Result := [Ip.GetField(TableOf(Ip.GetField(Ip.Globals, 'io')), 'stdout')];
end;

function IoRead(L: TLuaState; const A: TValArr): TValArr;
var
  Ip: TLuaInterp;
begin
  Ip := TLuaInterp(L);
  Result := ReadFormats(L, TLFile(TableOf(Ip.GetField(TableOf(Ip.GetField(Ip.Globals, 'io')), 'stdin')).UData), A, 0, 'read');
end;

function FileWrite(L: TLuaState; const A: TValArr): TValArr;
var
  F: TLFile;
begin
  F := GetFile(L, A, 0, 'write');
  TLuaInterp(L).IoErrno := 9;
  if WriteValues(L, F, A, 1, 'write') then Result := [A[0]]
  else if TLuaInterp(L).IoErrno = 27 then Result := [NilValue, L.NewStr('File too large'), MkInt(27)]
  else Result := [NilValue, L.NewStr('Bad file descriptor'), MkInt(9)];
end;

function FileRead(L: TLuaState; const A: TValArr): TValArr;
begin
  Result := ReadFormats(L, GetFile(L, A, 0, 'read'), A, 1, 'read');
end;

function FileClose(L: TLuaState; const A: TValArr): TValArr;
var
  F: TLFile;
begin
  if Length(A) = 0 then
    F := TLFile(TableOf(TLuaInterp(L).GetField(TableOf(TLuaInterp(L).GetField(TLuaInterp(L).Globals, 'io')), 'stdout')).UData)
  else F := GetFile(L, A, 0, 'close');
  if F.Kind <> 0 then begin Result := [NilValue, L.NewStr('cannot close standard file')]; Exit; end;
  try
    F.Flush;
  except
    on E: EMKFile do begin F.Closed := True; Result := [NilValue, L.NewStr(F.Name + ': ' + E.Message), MkInt(5)]; Exit; end;
  end;
  F.Closed := True;
  Result := [MkBool(True)];
end;

function FileFlush(L: TLuaState; const A: TValArr): TValArr;
var
  F: TLFile;
begin
  F := GetFile(L, A, 0, 'flush');
  try F.Flush; except on E: EMKFile do begin Result := [NilValue, L.NewStr(E.Message)]; Exit; end; end;
  Result := [A[0]];
end;

function IoFlush(L: TLuaState; const A: TValArr): TValArr;
begin
  SetLength(Result, 0);
end;

function FileSeek(L: TLuaState; const A: TValArr): TValArr;
var
  F: TLFile;
  Whence: string;
  Off: Int64;
  Base: Int64;
begin
  F := GetFile(L, A, 0, 'seek');
  Whence := OptStr(L, A, 1, 'cur', 'seek');
  Off := OptInt(L, A, 2, 0, 'seek');
  if F.Kind <> 0 then begin Result := [NilValue, L.NewStr('Illegal seek'), MkInt(29)]; Exit; end;
  if Whence = 'set' then Base := 0
  else if Whence = 'cur' then Base := F.Pos
  else if Whence = 'end' then Base := Length(F.Data)
  else begin ArgError(L, 1, 'seek', 'invalid option ''' + Whence + ''''); Base := 0; end;
  if Base + Off < 0 then begin Result := [NilValue, L.NewStr('Invalid argument'), MkInt(22)]; Exit; end;
  F.Pos := Base + Off;
  if F.Pos > Length(F.Data) then F.Pos := Length(F.Data);
  Result := [MkInt(F.Pos)];
end;

function FileSetvbuf(L: TLuaState; const A: TValArr): TValArr;
begin
  Result := [MkBool(True)];
end;

function LinesIter(L: TLuaState; const A: TValArr): TValArr;
var
  Ip: TLuaInterp;
  Fv: TValue;
  F: TLFile;
  Fmts: TValArr;
  S: RawByteString;
  CloseAtEof: Boolean;
begin
  Ip := TLuaInterp(L);
  Fv := Ip.CurNative.Vals[0];
  CloseAtEof := Truthy(Ip.CurNative.Vals[1]);
  F := TLFile(TableOf(Fv).UData);
  if F.Closed then Ip.RuntimeError('file is already closed');
  Fmts := Copy(Ip.CurNative.Vals, 2, Length(Ip.CurNative.Vals) - 2);
  if Length(Fmts) = 0 then
  begin
    if ReadLineFrom(Ip, F, False, S) then Result := [Ip.NewStr(S)] else Result := [NilValue];
  end
  else Result := ReadFormats(L, F, Fmts, 0, 'lines');
  if CloseAtEof and ((Length(Result) = 0) or (Result[0].K = vkNil)) then F.Closed := True;
end;

function MakeLines(Ip: TLuaInterp; const Fv: TValue; CloseAtEof: Boolean; const A: TValArr; First: Integer): TValArr;
var
  Fn: TLFunc;
  I: Integer;
begin
  Fn := Ip.NewNative('lines_iter', @LinesIter);
  { io.lines() has no arguments, so First can be one past the end: Vals needs its two fixed slots anyway (this was a one-element heap overflow) }
  if First > Length(A) then First := Length(A);
  SetLength(Fn.Vals, 2 + Length(A) - First);
  Fn.Vals[0] := Fv;
  Fn.Vals[1] := MkBool(CloseAtEof);
  for I := First to High(A) do Fn.Vals[2 + I - First] := A[I];
  Result := [MkFunc(Fn)];
end;

function FileLines(L: TLuaState; const A: TValArr): TValArr;
begin
  GetFile(L, A, 0, 'lines');
  Result := MakeLines(TLuaInterp(L), A[0], False, A, 1);
end;

function CountOpenFiles(Ip: TLuaInterp): Integer;
var
  I: Integer;
begin
  Result := 0;
  if Ip.OpenFiles = nil then Exit;
  for I := 0 to Ip.OpenFiles.Count - 1 do
    if (TLFile(Ip.OpenFiles[I]).Kind = 0) and not TLFile(Ip.OpenFiles[I]).Closed then Inc(Result);
end;

function OpenFile(Ip: TLuaInterp; const Name, Mode: string; out Err: string; out Errno: Integer): TValue;
var
  F: TLFile;
  M: string;
  Plus: Boolean;
begin
  Result := NilValue;
  Errno := 22;
  M := StringReplace(Mode, 'b', '', [rfReplaceAll]);
  Plus := Pos('+', M) > 0;
  if (Ip.Limits.MaxOpenFiles > 0) and (CountOpenFiles(Ip) >= Ip.Limits.MaxOpenFiles) then
  begin
    Err := Name + ': Too many open files';
    Errno := 24;
    Exit;
  end;
  F := TLFile.Create;
  F.Name := Name;
  F.Files := Ip.Files;
  try
    if (M = '') or not (M[1] in ['r', 'w', 'a']) then begin Err := 'invalid mode'; F.Free; Exit; end;
    case M[1] of
      'r':
        begin
          F.CanRead := True; F.CanWrite := Plus;
          try
            F.Data := Ip.Files.ReadFile(Name);
          except
            on E: EMKFile do begin Err := Name + ': ' + ErrnoText(E.Code); Errno := ErrnoOf(E.Code); F.Free; Exit; end;
          end;
        end;
      'w':
        begin
          F.CanWrite := True; F.CanRead := Plus;
          Ip.Files.WriteFile(Name, '');     // creates or truncates, and checks that writing is allowed
        end;
      'a':
        begin
          F.CanWrite := True; F.CanRead := Plus; F.Append := True;
          try F.Data := Ip.Files.ReadFile(Name); except on E: EMKFile do F.Data := ''; end;
          Ip.Files.WriteFile(Name, F.Data);
          F.Pos := Length(F.Data);
        end;
    end;
  except
    on E: EMKFile do begin Err := Name + ': ' + ErrnoText(E.Code); Errno := ErrnoOf(E.Code); F.Free; Exit; end;
  end;
  if (Ip.Limits.MaxFileBytes > 0) and (Length(F.Data) > Ip.Limits.MaxFileBytes) then
  begin
    Err := Name + ': File too large';
    Errno := 27;
    F.Free;
    Exit;
  end;
  Result := NewFileValue(Ip, F);
end;

function IoOpen(L: TLuaState; const A: TValArr): TValArr;
var
  Ip: TLuaInterp;
  V: TValue;
  Err: string;
  Eno: Integer;
begin
  Ip := TLuaInterp(L);
  V := OpenFile(Ip, CheckStr(L, A, 0, 'open'), OptStr(L, A, 1, 'r', 'open'), Err, Eno);
  if V.K = vkNil then Result := [NilValue, Ip.NewStr(Err), MkInt(Eno)] else Result := [V];
end;

function IoLines(L: TLuaState; const A: TValArr): TValArr;
var
  Ip: TLuaInterp;
  V: TValue;
  Err: string;
  Eno: Integer;
begin
  Ip := TLuaInterp(L);
  if Arg(A, 0).K = vkNil then
  begin
    Result := MakeLines(Ip, Ip.GetField(TableOf(Ip.GetField(Ip.Globals, 'io')), 'stdin'), False, A, 1);
    Exit;
  end;
  V := OpenFile(Ip, CheckStr(L, A, 0, 'lines'), 'r', Err, Eno);
  if V.K = vkNil then L.RuntimeError('cannot open file ''' + CheckStr(L, A, 0, 'lines') + ''' (' + Copy(Err, Pos(': ', Err) + 2, 200) + ')');
  Result := MakeLines(Ip, V, True, A, 1);
end;

function IoClose(L: TLuaState; const A: TValArr): TValArr;
begin
  Result := FileClose(L, A);
end;

function IoType(L: TLuaState; const A: TValArr): TValArr;
var
  V: TValue;
begin
  CheckAny(L, A, 0, 'type');
  V := A[0];
  if (V.K = vkTable) and TableOf(V).IsUD and (TableOf(V).UData is TLFile) then
  begin
    if TLFile(TableOf(V).UData).Closed then Result := [L.NewStr('closed file')] else Result := [L.NewStr('file')];
  end
  else Result := [NilValue];
end;

function FileToString(L: TLuaState; const A: TValArr): TValArr;
var
  F: TLFile;
begin
  F := GetFile(L, A, 0, 'tostring', False);
  if F.Closed then Result := [L.NewStr('file (closed)')] else Result := [L.NewStr('file (0x' + LowerCase(IntToHex(PtrUInt(F), 8)) + ')')];
end;

{ ---------------- setup ---------------- }

procedure MakeStdFile(Ip: TLuaInterp; IoT: TLTable; const Name: string; Kind: Integer);
var
  F: TLFile;
begin
  F := TLFile.Create;
  F.Kind := Kind;
  F.Name := Name;
  F.CanRead := Kind = 1;
  F.CanWrite := Kind <> 1;
  Ip.SetField(IoT, Name, NewFileValue(Ip, F));
end;

procedure OpenLibsPinned(L: TLuaInterp); forward;

procedure OpenLibs(L: TLuaInterp);
var
  G, T, Pkg, Meth, Loaded: TLTable;
begin
  L.Heap.Pinning := True;
  try
    OpenLibsPinned(L);
  finally
    L.Heap.Pinning := False;
  end;
end;

procedure OpenLibsPinned(L: TLuaInterp);
var
  G, T, Pkg, Meth, Loaded: TLTable;
begin
  G := L.Globals;
  L.SetField(G, '_G', MkTable(G));
  L.SetField(G, '_VERSION', L.NewStr('Lua 5.4'));
  L.Reg(G, 'print', @LbPrint);
  L.Reg(G, 'type', @LbType);
  L.Reg(G, 'tostring', @LbToString);
  L.Reg(G, 'tonumber', @LbToNumber);
  L.Reg(G, 'ipairs', @LbIpairs);
  L.SetField(G, '__ipairs_iter', MkFunc(L.NewNative('ipairs_iter', @IpairsIter)));
  L.Reg(G, 'pairs', @LbPairs);
  L.Reg(G, 'next', @LbNext);
  L.NextFn := FuncOf(L.GetField(G, 'next'));
  L.Reg(G, 'rawget', @LbRawGet);
  L.Reg(G, 'rawset', @LbRawSet);
  L.Reg(G, 'rawequal', @LbRawEqual);
  L.Reg(G, 'rawlen', @LbRawLen);
  L.Reg(G, 'setmetatable', @LbSetMeta);
  L.Reg(G, 'getmetatable', @LbGetMeta);
  L.Reg(G, 'assert', @LbAssert);
  L.Reg(G, 'error', @LbError);
  L.Reg(G, 'pcall', @LbPcall);
  L.Reg(G, 'xpcall', @LbXpcall);
  L.Reg(G, 'select', @LbSelect);
  L.Reg(G, 'unpack', @LbUnpack);
  L.Reg(G, 'collectgarbage', @LbCollect);
  L.Reg(G, 'load', @LbLoad);
  L.Reg(G, 'loadfile', @LbLoadfile);
  L.Reg(G, 'dofile', @LbDofile);
  L.Reg(G, 'require', @LbRequire);

  Pkg := L.NewTable;
  Loaded := L.NewTable;
  L.SetField(Pkg, 'loaded', MkTable(Loaded));
  L.SetField(Pkg, 'preload', MkTable(L.NewTable));
  L.SetField(Pkg, 'path', L.NewStr('?.lua;?/init.lua'));
  L.SetField(G, 'package', MkTable(Pkg));

  OpenStringLib(L);
  OpenCoroutineLib(L);
  L.SetField(Loaded, 'coroutine', L.GetField(G, 'coroutine'));
  OpenDebugLib(L);
  OpenTermLib(L);
  L.SetField(Loaded, 'debug', L.GetField(G, 'debug'));
  OpenUtf8Lib(L);
  L.SetField(Loaded, 'utf8', L.GetField(G, 'utf8'));
  L.SetField(Loaded, 'string', L.GetField(G, 'string'));

  T := L.NewTable;
  L.Reg(T, 'insert', @TbInsert);
  L.Reg(T, 'remove', @TbRemove);
  L.Reg(T, 'concat', @TbConcat);
  L.Reg(T, 'unpack', @TbUnpack);
  L.Reg(T, 'pack', @TbPack);
  L.Reg(T, 'move', @TbMove);
  L.Reg(T, 'sort', @TbSort);
  L.SetField(G, 'table', MkTable(T));
  L.SetField(Loaded, 'table', MkTable(T));

  T := L.NewTable;
  L.Reg(T, 'floor', @MFloor);
  L.Reg(T, 'ceil', @MCeil);
  L.Reg(T, 'abs', @MAbs);
  L.Reg(T, 'sqrt', @MSqrt);
  L.Reg(T, 'sin', @MSin);
  L.Reg(T, 'cos', @MCos);
  L.Reg(T, 'tan', @MTan);
  L.Reg(T, 'asin', @MAsin);
  L.Reg(T, 'acos', @MAcos);
  L.Reg(T, 'atan', @MAtan);
  L.Reg(T, 'exp', @MExp);
  L.Reg(T, 'log', @MLog);
  L.Reg(T, 'pow', @MPow);
  L.Reg(T, 'fmod', @MFmod);
  L.Reg(T, 'modf', @MModf);
  L.Reg(T, 'max', @MMax);
  L.Reg(T, 'min', @MMin);
  L.Reg(T, 'tointeger', @MToInteger);
  L.Reg(T, 'type', @MType);
  L.Reg(T, 'ult', @MUlt);
  L.Reg(T, 'random', @MRandom);
  L.Reg(T, 'randomseed', @MRandomSeed);
  L.SetField(T, 'pi', MkFloat(Pi));
  L.SetField(T, 'huge', MkFloat(Infinity));
  L.SetField(T, 'maxinteger', MkInt(High(Int64)));
  L.SetField(T, 'mininteger', MkInt(Low(Int64)));
  L.SetField(G, 'math', MkTable(T));
  L.SetField(Loaded, 'math', MkTable(T));

  T := L.NewTable;
  L.Reg(T, 'time', @OsTime);
  L.Reg(T, 'clock', @OsClock);
  L.Reg(T, 'date', @OsDate);
  L.Reg(T, 'getenv', @OsGetenv);
  L.Reg(T, 'exit', @OsExit);
  L.Reg(T, 'remove', @OsRemove);
  L.Reg(T, 'rename', @OsRename);
  L.Reg(T, 'tmpname', @OsTmpname);
  L.Reg(T, 'difftime', @OsDifftime);
  L.SetField(G, 'os', MkTable(T));
  L.SetField(Loaded, 'os', MkTable(T));

  { io: a file is a userdata (a table flagged IsUD) with the metatable FileMeta }
  L.FileMeta := L.NewTable;
  Meth := L.NewTable;
  L.Reg(Meth, 'write', @FileWrite);
  L.Reg(Meth, 'read', @FileRead);
  L.Reg(Meth, 'close', @FileClose);
  L.Reg(Meth, 'flush', @FileFlush);
  L.Reg(Meth, 'seek', @FileSeek);
  L.Reg(Meth, 'lines', @FileLines);
  L.Reg(Meth, 'setvbuf', @FileSetvbuf);
  L.SetField(L.FileMeta, '__index', MkTable(Meth));
  L.SetField(L.FileMeta, '__name', L.NewStr('FILE*'));
  L.Reg(L.FileMeta, '__tostring', @FileToString);
  T := L.NewTable;
  L.Reg(T, 'write', @IoWrite);
  L.Reg(T, 'read', @IoRead);
  L.Reg(T, 'open', @IoOpen);
  L.Reg(T, 'lines', @IoLines);
  L.Reg(T, 'close', @IoClose);
  L.Reg(T, 'type', @IoType);
  L.Reg(T, 'flush', @IoFlush);
  MakeStdFile(L, T, 'stdin', 1);
  MakeStdFile(L, T, 'stdout', 2);
  MakeStdFile(L, T, 'stderr', 3);
  L.SetField(G, 'io', MkTable(T));
  L.SetField(Loaded, 'io', MkTable(T));
  L.SetField(Loaded, '_G', MkTable(G));
end;

end.
