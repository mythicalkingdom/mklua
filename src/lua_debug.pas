{ SPDX-License-Identifier: GPL-3.0-or-later }
unit lua_debug;
{ A small debug library: traceback, getinfo (no locals, no hooks), get/setmetatable without __metatable protection,
  get/setupvalue.  Enough for scripts that print tracebacks or look at their own source position. }
{$mode objfpc}{$H+}

interface

uses
  SysUtils, lua_value, lua_interp, lua_args;

procedure OpenDebugLib(L: TLuaInterp);

implementation

{ level 0 = getinfo/traceback itself (native), 1 = the function that called it, ... }
function LevelProto(L: TLuaInterp; Level: Integer; out Line: Integer): TFuncProto;
var
  D: Integer;
begin
  Result := nil;
  Line := -1;
  if Level < 1 then Exit;
  D := L.Depth - (Level - 1);          // CallStack index + 1 of that level
  if (D < 1) or (D > Length(L.CallStack)) then Exit;
  Result := L.CallStack[D - 1].Proto;
  if Level = 1 then Line := L.CurLine
  else Line := L.CallStack[D].CallLine;
end;

function FrameText(Proto: TFuncProto; Line: Integer): string;
begin
  Result := Proto.Chunk + ':' + IntToStr(Line) + ': in ';
  if Proto.Name = 'main chunk' then Result := Result + 'main chunk'
  else if Proto.Name <> '' then Result := Result + 'function ''' + Proto.Name + ''''
  else Result := Result + 'function <' + Proto.Chunk + ':' + IntToStr(Proto.Line) + '>';
end;

function DbTraceback(L: TLuaState; const A: TValArr): TValArr;
var
  Ip: TLuaInterp;
  Msg: string;
  Level, I, Ln: Integer;
  P: TFuncProto;
  Base: Integer;
begin
  Ip := TLuaInterp(L);
  Base := 0;
  if Arg(A, 0).K = vkThread then Base := 1;
  if (Arg(A, Base).K <> vkStr) and (Arg(A, Base).K <> vkNil) and (Arg(A, Base).K <> vkInt) and (Arg(A, Base).K <> vkFloat) then
  begin
    Result := [A[Base]];            // not a string: returned untouched
    Exit;
  end;
  Msg := '';
  if Arg(A, Base).K <> vkNil then Msg := Ip.ToStringMeta(A[Base]) + #10;
  Level := Integer(OptInt(L, A, Base + 1, 1, 'traceback'));
  Msg := Msg + 'stack traceback:';
  I := Level;
  while True do
  begin
    P := LevelProto(Ip, I, Ln);
    if P = nil then Break;
    Msg := Msg + #10#9 + FrameText(P, Ln);
    Inc(I);
  end;
  Msg := Msg + #10#9'[C]: in ?';
  Result := [Ip.NewStr(Msg)];
end;

function DbGetinfo(L: TLuaState; const A: TValArr): TValArr;
var
  Ip: TLuaInterp;
  T: TLTable;
  P: TFuncProto;
  Fn: TValue;
  Ln, Base: Integer;
  What: string;
  IsLua: Boolean;
begin
  Ip := TLuaInterp(L);
  Base := 0;
  if Arg(A, 0).K = vkThread then Base := 1;
  What := OptStr(L, A, Base + 1, 'flnSrtu', 'getinfo');
  Fn := NilValue;
  P := nil;
  Ln := -1;
  if Arg(A, Base).K = vkFunc then
  begin
    Fn := A[Base];
    if TLFunc(Fn.P).Native = nil then P := TLClosure(Fn.P).Proto;
  end
  else
  begin
    P := LevelProto(Ip, Integer(CheckInt(L, A, Base, 'getinfo')), Ln);
    if P = nil then
    begin
      { level 0 is getinfo itself, the level just past the outermost Lua function is the host: report nothing }
      if CheckInt(L, A, Base, 'getinfo') = 0 then Fn := MkFunc(Ip.CurNative)
      else begin Result := [NilValue]; Exit; end;
    end;
  end;
  IsLua := P <> nil;
  T := Ip.NewTable;
  Ip.PushRoot(MkTable(T));
  if IsLua then
  begin
    Ip.SetField(T, 'source', Ip.NewStr('@' + P.Chunk));
    Ip.SetField(T, 'short_src', Ip.NewStr(P.Chunk));
    Ip.SetField(T, 'linedefined', MkInt(P.Line));
    Ip.SetField(T, 'lastlinedefined', MkInt(P.Line));
    if P.Name = 'main chunk' then Ip.SetField(T, 'what', Ip.NewStr('main'))
    else Ip.SetField(T, 'what', Ip.NewStr('Lua'));
    Ip.SetField(T, 'nups', MkInt(Length(P.Ups)));
    Ip.SetField(T, 'nparams', MkInt(Length(P.Params)));
    Ip.SetField(T, 'isvararg', MkBool(P.IsVararg));
    if (P.Name <> '') and (P.Name <> 'main chunk') then
    begin
      Ip.SetField(T, 'name', Ip.NewStr(P.Name));
      Ip.SetField(T, 'namewhat', Ip.NewStr('global'));
    end
    else Ip.SetField(T, 'namewhat', Ip.NewStr(''));
  end
  else
  begin
    Ip.SetField(T, 'source', Ip.NewStr('=[C]'));
    Ip.SetField(T, 'short_src', Ip.NewStr('[C]'));
    Ip.SetField(T, 'linedefined', MkInt(-1));
    Ip.SetField(T, 'lastlinedefined', MkInt(-1));
    Ip.SetField(T, 'what', Ip.NewStr('C'));
    Ip.SetField(T, 'nups', MkInt(0));
    Ip.SetField(T, 'nparams', MkInt(0));
    Ip.SetField(T, 'isvararg', MkBool(True));
    Ip.SetField(T, 'namewhat', Ip.NewStr(''));
  end;
  Ip.SetField(T, 'currentline', MkInt(Ln));
  if Fn.K = vkFunc then Ip.SetField(T, 'func', Fn);
  Ip.SetField(T, 'istailcall', MkBool(False));
  Ip.RootTop := Ip.RootTop - 1;
  Result := [MkTable(T)];
end;

function DbGetmetatable(L: TLuaState; const A: TValArr): TValArr;
var
  M: TLTable;
begin
  CheckAny(L, A, 0, 'getmetatable');
  M := TLuaInterp(L).MetaOf(A[0]);
  if M = nil then Result := [NilValue] else Result := [MkTable(M)];
end;

function DbSetmetatable(L: TLuaState; const A: TValArr): TValArr;
begin
  if Arg(A, 0).K = vkTable then
  begin
    if Arg(A, 1).K = vkNil then TableOf(A[0]).Meta := nil
    else TableOf(A[0]).Meta := CheckTable(L, A, 1, 'setmetatable');
    TLuaInterp(L).NoteMetatable(TableOf(A[0]));
  end;
  Result := [Arg(A, 0)];
end;

function DbGetupvalue(L: TLuaState; const A: TValArr): TValArr;
var
  N: Integer;
  Cl: TLClosure;
begin
  if (Arg(A, 0).K <> vkFunc) then TypeError(L, 0, 'getupvalue', 'function', A);
  N := Integer(CheckInt(L, A, 1, 'getupvalue'));
  Result := [];
  if TLFunc(A[0].P).Native <> nil then Exit;
  Cl := TLClosure(A[0].P);
  if (N < 1) or (N > Length(Cl.Ups)) then Exit;
  Result := [TLuaInterp(L).NewStr(Cl.Proto.Ups[N - 1].Name), Cl.Ups[N - 1].V];
end;

function DbSetupvalue(L: TLuaState; const A: TValArr): TValArr;
var
  N: Integer;
  Cl: TLClosure;
begin
  if (Arg(A, 0).K <> vkFunc) then TypeError(L, 0, 'setupvalue', 'function', A);
  N := Integer(CheckInt(L, A, 1, 'setupvalue'));
  CheckAny(L, A, 2, 'setupvalue');
  Result := [];
  if TLFunc(A[0].P).Native <> nil then Exit;
  Cl := TLClosure(A[0].P);
  if (N < 1) or (N > Length(Cl.Ups)) then Exit;
  Cl.Ups[N - 1].V := A[2];
  Result := [TLuaInterp(L).NewStr(Cl.Proto.Ups[N - 1].Name)];
end;

function DbNothing(L: TLuaState; const A: TValArr): TValArr;
begin
  Result := [];
end;

function DbGetlocal(L: TLuaState; const A: TValArr): TValArr;
begin
  Result := [NilValue];             // locals are not exposed
end;

procedure OpenDebugLib(L: TLuaInterp);
var
  T: TLTable;
begin
  T := L.NewTable;
  L.Reg(T, 'traceback', @DbTraceback);
  L.Reg(T, 'getinfo', @DbGetinfo);
  L.Reg(T, 'getmetatable', @DbGetmetatable);
  L.Reg(T, 'setmetatable', @DbSetmetatable);
  L.Reg(T, 'getupvalue', @DbGetupvalue);
  L.Reg(T, 'setupvalue', @DbSetupvalue);
  L.Reg(T, 'sethook', @DbNothing);
  L.Reg(T, 'gethook', @DbGetlocal);
  L.Reg(T, 'getlocal', @DbGetlocal);
  L.SetField(L.Globals, 'debug', MkTable(T));
end;

end.
