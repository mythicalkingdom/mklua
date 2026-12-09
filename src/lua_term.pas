{ SPDX-License-Identifier: GPL-3.0-or-later }
unit lua_term;
{ The host terminal for scripts that run a full screen: single keys, cursor and colour, delays, and a question to the host.
  Everything goes through the session's TMKTerm; time spent waiting does not count against MaxTimeMs.

  term.clear()                 term.gotoxy(x, y)          term.getxy() -> x, y
  term.color(fg [, bg])        IBM colours 0..15 / 0..7   term.size() -> columns, rows
  term.readkey() -> code       blocks; nil when the input is closed
  term.keypressed() -> bool    term.getkey(ms) -> code | nil, "timeout" | nil, "closed"
  term.sleep(ms)               term.endsession()          (the host decides what that means: hang up, log off)
  host.call(cmd) -> text | nil, error      a command for the program the interpreter is embedded in }
{$mode objfpc}{$H+}

interface

uses
  SysUtils, MKPlat, lua_value, lua_defs, lua_interp, lua_args;

procedure OpenTermLib(L: TLuaInterp);

implementation

procedure Wait(L: TLuaInterp; Ms: Int64);
var
  T0, Left: Int64;
begin
  { sleep in short slices so that a break request and the other limits are seen }
  T0 := MKTicks;
  repeat
    Left := Ms - (MKTicks - T0);
    if Left <= 0 then Break;
    if Left > 20 then Left := 20;
    Sleep(Left);
    Inc(L.WaitMs, Left);
    L.CheckLimits;
  until False;
end;

function TmClear(L: TLuaState; const A: TValArr): TValArr;
begin
  TLuaInterp(L).Term.ClearScreen;
  Result := [];
end;

function TmGotoXY(L: TLuaState; const A: TValArr): TValArr;
var
  X, Y: Int64;
begin
  X := CheckInt(L, A, 0, 'gotoxy');
  Y := CheckInt(L, A, 1, 'gotoxy');
  if (X < 1) or (X > 9999) then ArgError(L, 0, 'gotoxy', 'column out of range');
  if (Y < 1) or (Y > 9999) then ArgError(L, 1, 'gotoxy', 'row out of range');
  TLuaInterp(L).Term.GotoXY(Integer(X), Integer(Y));
  Result := [];
end;

function TmGetXY(L: TLuaState; const A: TValArr): TValArr;
var
  X, Y: Integer;
begin
  TLuaInterp(L).Term.GetXY(X, Y);
  Result := [MkInt(X), MkInt(Y)];
end;

function TmColor(L: TLuaState; const A: TValArr): TValArr;
var
  Fg, Bg: Int64;
begin
  Fg := CheckInt(L, A, 0, 'color');
  Bg := OptInt(L, A, 1, 0, 'color');
  if (Fg < 0) or (Fg > 15) then ArgError(L, 0, 'color', 'foreground colour must be 0..15');
  if (Bg < 0) or (Bg > 7) then ArgError(L, 1, 'color', 'background colour must be 0..7');
  TLuaInterp(L).Term.SetColor(Integer(Fg), Integer(Bg));
  Result := [];
end;

function TmSize(L: TLuaState; const A: TValArr): TValArr;
begin
  Result := [MkInt(TLuaInterp(L).ScreenW), MkInt(TLuaInterp(L).ScreenH)];
end;

function TmReadKey(L: TLuaState; const A: TValArr): TValArr;
var
  Ip: TLuaInterp;
  T0: Int64;
  K: Integer;
begin
  Ip := TLuaInterp(L);
  T0 := MKTicks;
  K := Ip.Term.ReadKey;
  Inc(Ip.WaitMs, MKTicks - T0);
  if K < 0 then Result := [NilValue] else Result := [MkInt(K)];
end;

function TmKeyPressed(L: TLuaState; const A: TValArr): TValArr;
begin
  Result := [MkBool(TLuaInterp(L).Term.KeyPressed)];
end;

function TmGetKey(L: TLuaState; const A: TValArr): TValArr;
var
  Ip: TLuaInterp;
  Ms, T0: Int64;
  K: Integer;
begin
  Ip := TLuaInterp(L);
  if Arg(A, 0).K = vkNil then begin Result := TmReadKey(L, A); if Result[0].K = vkNil then Result := [NilValue, Ip.NewStr('closed')]; Exit; end;
  Ms := CheckInt(L, A, 0, 'getkey');
  if Ms < 0 then Ms := 0;
  T0 := MKTicks;
  while not Ip.Term.KeyPressed do
  begin
    if MKTicks - T0 >= Ms then begin Result := [NilValue, Ip.NewStr('timeout')]; Exit; end;
    Wait(Ip, 5);
  end;
  K := Ip.Term.ReadKey;
  if K < 0 then Result := [NilValue, Ip.NewStr('closed')] else Result := [MkInt(K)];
end;

function TmSleep(L: TLuaState; const A: TValArr): TValArr;
var
  Ms: Int64;
begin
  Ms := CheckInt(L, A, 0, 'sleep');
  if Ms > 0 then Wait(TLuaInterp(L), Ms);
  Result := [];
end;

function TmEndSession(L: TLuaState; const A: TValArr): TValArr;
begin
  TLuaInterp(L).Term.EndSession;
  Result := [];
end;

function HostCall(L: TLuaState; const A: TValArr): TValArr;
var
  Ip: TLuaInterp;
  Ans: RawByteString;
  Err: string;
  T0: Int64;
begin
  Ip := TLuaInterp(L);
  T0 := MKTicks;
  Ans := Ip.Term.HostCall(CheckStr(L, A, 0, 'call'), Err);
  Inc(Ip.WaitMs, MKTicks - T0);
  if Err <> '' then Result := [NilValue, Ip.NewStr(Err)]
  else Result := [Ip.NewStr(Ans)];
end;

procedure OpenTermLib(L: TLuaInterp);
var
  T: TLTable;
begin
  T := L.NewTable;
  L.Reg(T, 'clear', @TmClear);
  L.Reg(T, 'gotoxy', @TmGotoXY);
  L.Reg(T, 'getxy', @TmGetXY);
  L.Reg(T, 'color', @TmColor);
  L.Reg(T, 'size', @TmSize);
  L.Reg(T, 'readkey', @TmReadKey);
  L.Reg(T, 'keypressed', @TmKeyPressed);
  L.Reg(T, 'getkey', @TmGetKey);
  L.Reg(T, 'sleep', @TmSleep);
  L.Reg(T, 'endsession', @TmEndSession);
  L.SetField(L.Globals, 'term', MkTable(T));
  T := L.NewTable;
  L.Reg(T, 'call', @HostCall);
  L.SetField(L.Globals, 'host', MkTable(T));
end;

end.
