{ SPDX-License-Identifier: GPL-3.0-or-later }
unit lua_costub;
{ The coroutine library of a build without threads (-dMKLUA_NOTHREADS): the functions exist, but create and wrap raise a Lua error,
  so a script can test for it with pcall.  lua_co is the real one. }
{$mode objfpc}{$H+}

interface

uses
  SysUtils, lua_value, lua_interp, lua_args;

procedure OpenCoroutineLib(L: TLuaInterp);

implementation

const
  NoCo = 'coroutines are not available in this build';

function CoNo(L: TLuaState; const A: TValArr): TValArr;
begin
  L.RuntimeError(NoCo);
  Result := nil;
end;

function CoYieldable(L: TLuaState; const A: TValArr): TValArr;
begin
  Result := [MkBool(False)];
end;

function CoRunning(L: TLuaState; const A: TValArr): TValArr;
begin
  Result := [NilValue, MkBool(True)];
end;

procedure OpenCoroutineLib(L: TLuaInterp);
var
  T: TLTable;
begin
  T := L.NewTable;
  L.Reg(T, 'create', @CoNo);
  L.Reg(T, 'wrap', @CoNo);
  L.Reg(T, 'resume', @CoNo);
  L.Reg(T, 'yield', @CoNo);
  L.Reg(T, 'status', @CoNo);
  L.Reg(T, 'close', @CoNo);
  L.Reg(T, 'isyieldable', @CoYieldable);
  L.Reg(T, 'running', @CoRunning);
  L.SetField(L.Globals, 'coroutine', MkTable(T));
end;

end.
