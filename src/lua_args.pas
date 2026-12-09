{ SPDX-License-Identifier: GPL-3.0-or-later }
unit lua_args;
{ Argument checking for native functions.  Index I is 0-based here; the messages count from 1 like Lua's. }
{$mode objfpc}{$H+}

interface

uses
  SysUtils, lua_value;

function Arg(const A: TValArr; I: Integer): TValue; inline;
function TypeNameOrNoValue(const A: TValArr; I: Integer): string;
procedure ArgError(L: TLuaState; I: Integer; const Fn, Msg: string);
procedure TypeError(L: TLuaState; I: Integer; const Fn, Expected: string; const A: TValArr);
function CheckInt(L: TLuaState; const A: TValArr; I: Integer; const Fn: string): Int64;
function CheckNum(L: TLuaState; const A: TValArr; I: Integer; const Fn: string): Double;
function CheckNumVal(L: TLuaState; const A: TValArr; I: Integer; const Fn: string): TValue;
function CheckStr(L: TLuaState; const A: TValArr; I: Integer; const Fn: string): RawByteString;
function CheckTable(L: TLuaState; const A: TValArr; I: Integer; const Fn: string): TLTable;
function OptInt(L: TLuaState; const A: TValArr; I: Integer; Def: Int64; const Fn: string): Int64;
function OptStr(L: TLuaState; const A: TValArr; I: Integer; const Def: RawByteString; const Fn: string): RawByteString;
procedure CheckAny(L: TLuaState; const A: TValArr; I: Integer; const Fn: string);

implementation

function Arg(const A: TValArr; I: Integer): TValue;
begin
  if I < Length(A) then Result := A[I] else Result := NilValue;
end;

function TypeNameOrNoValue(const A: TValArr; I: Integer): string;
begin
  if I >= Length(A) then Result := 'no value' else Result := TypeName(A[I]);
end;

procedure ArgError(L: TLuaState; I: Integer; const Fn, Msg: string);
begin
  L.RuntimeError('bad argument #' + IntToStr(I + 1) + ' to ''' + L.FuncLabel(Fn) + ''' (' + Msg + ')');
end;

procedure TypeError(L: TLuaState; I: Integer; const Fn, Expected: string; const A: TValArr);
begin
  ArgError(L, I, Fn, Expected + ' expected, got ' + TypeNameOrNoValue(A, I));
end;

function CheckInt(L: TLuaState; const A: TValArr; I: Integer; const Fn: string): Int64;
var
  V: TValue;
begin
  V := Arg(A, I);
  if V.K = vkInt then begin Result := V.I; Exit; end;
  if not ToNumber(V, V) then TypeError(L, I, Fn, 'number', A);
  if not ToInteger(V, Result) then ArgError(L, I, Fn, 'number has no integer representation');
end;

function CheckNumVal(L: TLuaState; const A: TValArr; I: Integer; const Fn: string): TValue;
begin
  if not ToNumber(Arg(A, I), Result) then TypeError(L, I, Fn, 'number', A);
end;

function CheckNum(L: TLuaState; const A: TValArr; I: Integer; const Fn: string): Double;
var
  V: TValue;
begin
  V := CheckNumVal(L, A, I, Fn);
  if V.K = vkInt then Result := V.I else Result := V.N;
end;

function CheckStr(L: TLuaState; const A: TValArr; I: Integer; const Fn: string): RawByteString;
var
  V: TValue;
begin
  V := Arg(A, I);
  case V.K of
    vkStr: Result := StrOf(V);
    vkInt, vkFloat: Result := NumberToStr(V);
  else
    TypeError(L, I, Fn, 'string', A);
  end;
end;

function CheckTable(L: TLuaState; const A: TValArr; I: Integer; const Fn: string): TLTable;
var
  V: TValue;
begin
  V := Arg(A, I);
  if (V.K <> vkTable) or TableOf(V).IsUD then TypeError(L, I, Fn, 'table', A);
  Result := TableOf(V);
end;

function OptInt(L: TLuaState; const A: TValArr; I: Integer; Def: Int64; const Fn: string): Int64;
begin
  if Arg(A, I).K = vkNil then Result := Def else Result := CheckInt(L, A, I, Fn);
end;

function OptStr(L: TLuaState; const A: TValArr; I: Integer; const Def: RawByteString; const Fn: string): RawByteString;
begin
  if Arg(A, I).K = vkNil then Result := Def else Result := CheckStr(L, A, I, Fn);
end;

procedure CheckAny(L: TLuaState; const A: TValArr; I: Integer; const Fn: string);
begin
  if I >= Length(A) then ArgError(L, I, Fn, 'value expected');
end;

end.
