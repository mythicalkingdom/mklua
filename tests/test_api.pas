{ SPDX-License-Identifier: GPL-3.0-or-later }
program test_api;
// the embedding API: limits, break from another thread, halt, errors, file confinement
{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  HostReg, SysUtils, Classes, lua_harness, lua_interp, mklua, MKPlat;

var
  Failures: Integer = 0;

procedure Check(Cond: Boolean; const What: string);
begin
  if not Cond then begin WriteLn('FAIL: ', What); Inc(Failures); end;
end;

function Exec(const Src: string; out Output: string; Limits: TLuaLimits; out Msg: string): TRunResult;
var
  T: TBufferTerm;
  F: TMemoryFiles;
  S: TLuaSession;
begin
  T := TBufferTerm.Create;
  F := TMemoryFiles.Create;
  S := TLuaSession.Create(T, F);
  try
    S.Limits := Limits;
    if not S.LoadSource(Src, 'test') then begin Msg := S.LastError; Output := ''; Result := rrError; Exit; end;
    Result := S.Run;
    Output := T.Output;
    Msg := S.LastError;
  finally
    S.Free; F.Free; T.Free;
  end;
end;

function DefLimits: TLuaLimits;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.MaxDepth := 200;
end;

type
  { a provider of host commands: demo.list (a table), demo.text (lines), demo.fail }
  TDemoHost = class
  public
    function Handle(const Verb: string; Args: TStrings; Res: THostResult; out Err: string): Boolean;
  end;

  { stands for a host that checks Ctrl-C: counts the calls and breaks after a while }
  TYielder = class
  public
    S: TLuaSession;
    Calls, BreakAt: Integer;
    procedure Yield;
  end;

  TBreaker = class(TThread)
  public
    S: TLuaSession;
    procedure Execute; override;
  end;

function TDemoHost.Handle(const Verb: string; Args: TStrings; Res: THostResult; out Err: string): Boolean;
begin
  Result := True;
  if Verb = 'demo.list' then
  begin
    Res.Table(['node', 'user', 'activity']);
    Res.Row(['1', 'Mark May', 'main menu']);
    Res.Row(['2', '', 'chat']);
  end
  else if Verb = 'demo.text' then
    Res.Text('first line' + #10 + 'second line')
  else
  begin
    Err := 'not allowed: ' + Verb;
    Result := False;
  end;
end;

procedure TYielder.Yield;
begin
  Inc(Calls);
  if (BreakAt > 0) and (Calls >= BreakAt) then S.RequestBreak;
end;

procedure TBreaker.Execute;
begin
  Sleep(200);
  S.RequestBreak;
end;

var
  Y: TYielder;
  Demo: TDemoHost;
  Lib: TStringList;
  Out_, Msg: string;
  L: TLuaLimits;
  R: TRunResult;
  T: TBufferTerm;
  F: TMemoryFiles;
  S: TLuaSession;
  B: TBreaker;
  T0: Int64;
  Dir: string;
  D: TDiskFiles;
begin
  { normal end, error, compile error }
  R := Exec('print("ok")', Out_, DefLimits, Msg);
  Check((R = rrEnd) and (Out_ = 'ok' + #13#10), 'plain run');
  R := Exec('error("bad")', Out_, DefLimits, Msg);
  Check((R = rrError) and (Msg = 'test:1: bad'), 'error: ' + Msg);
  R := Exec('x = = 1', Out_, DefLimits, Msg);
  Check((R = rrError) and (Pos('unexpected symbol', Msg) > 0), 'compile error: ' + Msg);
  R := Exec('os.exit(3)', Out_, DefLimits, Msg);
  Check(R = rrHalt, 'os.exit');
  { step limit, not catchable by pcall }
  L := DefLimits; L.MaxSteps := 100000;
  R := Exec('print(pcall(function() while true do end end))', Out_, L, Msg);
  Check(R = rrLimit, 'step limit not catchable');
  { time limit }
  L := DefLimits; L.MaxTimeMs := 150;
  T0 := MKTicks;
  R := Exec('local n = 0 while true do n = n + 1 end', Out_, L, Msg);
  Check((R = rrLimit) and (MKTicks - T0 < 3000), 'time limit');
  { long native calls must stay interruptible: a backtracking pattern and a huge table.move used to run on until the process was killed }
  L := DefLimits; L.MaxTimeMs := 300;
  T0 := MKTicks;
  R := Exec('print(("a"):rep(5000):find(("a?"):rep(5000) .. ("a"):rep(5000)))', Out_, L, Msg);
  Check((R = rrLimit) and (MKTicks - T0 < 5000), 'time limit inside a pattern match');
  T0 := MKTicks;
  R := Exec('table.move({}, 1, 1 << 40, 1 << 41)', Out_, L, Msg);
  Check((R = rrLimit) and (MKTicks - T0 < 5000), 'time limit inside table.move');
  { output limit }
  L := DefLimits; L.MaxOutput := 100;
  R := Exec('for i = 1, 1000 do print("0123456789") end', Out_, L, Msg);
  Check(R = rrLimit, 'output limit');
  { memory limit }
  L := DefLimits; L.MaxBytes := 2 * 1024 * 1024;
  R := Exec('local t = {} for i = 1, 10000000 do t[i] = {i} end', Out_, L, Msg);
  Check(R = rrLimit, 'memory limit');
  R := Exec('local s = "x" while true do s = s .. s end', Out_, L, Msg);
  Check(R = rrLimit, 'memory limit (strings)');
  { depth }
  L := DefLimits; L.MaxDepth := 50;
  R := Exec('local function f(n) return 1 + f(n + 1) end print(pcall(f, 1))', Out_, L, Msg);
  Check((R = rrEnd) and (Pos('stack overflow', Out_) > 0), 'stack overflow is a catchable error: ' + Out_);
  { coroutines: limits and break reach the coroutine thread; abandoned coroutines are cleaned up }
  L := DefLimits; L.MaxSteps := 200000;
  R := Exec('local c = coroutine.wrap(function() while true do end end) c()', Out_, L, Msg);
  Check(R = rrLimit, 'step limit inside a coroutine');
  R := Exec('local c = coroutine.wrap(function() os.exit(5) end) c()', Out_, DefLimits, Msg);
  Check(R = rrHalt, 'os.exit inside a coroutine');
  R := Exec('for i = 1, 50 do local c = coroutine.wrap(function() coroutine.yield(1) end) c() end print("ok")', Out_, DefLimits, Msg);
  Check((R = rrEnd) and (Out_ = 'ok' + #13#10), 'abandoned coroutines');
  L := DefLimits; L.MaxBytes := 1024 * 1024;
  R := Exec('local t = {} for i = 1, 100000 do t[i] = coroutine.create(print) end', Out_, L, Msg);
  Check(R = rrLimit, 'coroutine count bounded by MaxBytes');
  L := DefLimits; L.MaxCoDepth := 100;
  R := Exec('local c = coroutine.wrap(function() local function f(n) return 1 + f(n + 1) end print(pcall(f, 1)) end) c()', Out_, L, Msg);
  Check((R = rrEnd) and (Pos('stack overflow', Out_) > 0), 'coroutine depth: ' + Out_);
  { garbage is collected: a script that churns far more than MaxBytes survives, a real leak still hits the limit }
  L := DefLimits; L.MaxBytes := 8 * 1024 * 1024;
  R := Exec('local keep = {} for i = 1, 300000 do local t = {string.rep("x", 200), i} if i % 1000 == 0 then keep[#keep + 1] = t end end print(#keep)', Out_, L, Msg);
  Check((R = rrEnd) and (Out_ = '300' + #13#10), 'collector reclaims garbage: ' + Out_ + Msg);
  R := Exec('local keep = {} for i = 1, 300000 do keep[i] = {string.rep("x", 200), i} end', Out_, L, Msg);
  Check(R = rrLimit, 'live data still hits MaxBytes');
  { break from another thread }
  T := TBufferTerm.Create;
  F := TMemoryFiles.Create;
  S := TLuaSession.Create(T, F);
  B := TBreaker.Create(True);
  try
    S.LoadSource('while true do end', 'brk');
    B.S := S;
    B.Start;
    R := S.Run;
    Check(R = rrBreak, 'requestBreak');
    B.WaitFor;
  finally
    B.Free; S.Free; F.Free; T.Free;
  end;
  { ext/mkbbs.lua over a host provider }
  T := TBufferTerm.Create;
  F := TMemoryFiles.Create;
  Demo := TDemoHost.Create;
  Lib := TStringList.Create;
  S := TLuaSession.Create(T, F);
  try
    Check(T.Hosts.Add('demo', 'a test provider', 'list text fail', @Demo.Handle), 'provider added');
    Lib.LoadFromFile('ext/mkbbs.lua');
    F.WriteFile('mkbbs.lua', Lib.Text);
    S.Params.Add('arg one');
    S.LoadSource('local bbs = require "mkbbs" ' +
      'print(bbs.query("demo.list"), bbs.field(1, "user"), "[" .. bbs.field(2, "user") .. "]", bbs.line(0)) ' +
      'for i, r in bbs.each("demo.list") do print(i, r.node, r.user, r.activity) end ' +
      'local t = bbs.text("demo.text") print(#t, t[1], t[2]) ' +
      'print(bbs.value("demo.list"), bbs.argc(), bbs.arg(1), bbs.quote(''say "hi"'')) ' +
      'print(pcall(bbs.query, "demo.fail")) print(#bbs.records("demo.list"))', 'mkbbs');
    R := S.Run;
    Check(R = rrEnd, 'mkbbs run: ' + S.LastError + ' | ' + T.Output);
    Check(Pos('2'#9'Mark May'#9'[]'#9'node'#9'user'#9'activity', T.Output) > 0, 'query/field/line: ' + T.Output);
    Check(Pos('2'#9'2'#9#9'chat', T.Output) > 0, 'each: records with an empty field');
    Check(Pos('2'#9'first line'#9'second line', T.Output) > 0, 'text');
    Check(Pos('"say ''hi''"', T.Output) > 0, 'quote');
    Check(Pos('false'#9'mkbbs:1: not allowed: demo.fail', T.Output) > 0, 'a failed command is a Lua error: ' + T.Output);
  finally
    S.Free; Lib.Free; Demo.Free; F.Free; T.Free;
  end;
  { OnYield, Params, ReportErrors, file limits }
  T := TBufferTerm.Create;
  F := TMemoryFiles.Create;
  S := TLuaSession.Create(T, F);
  Y := TYielder.Create;
  try
    Y.S := S; Y.BreakAt := 5;
    S.OnYield := @Y.Yield;
    S.ReportErrors := True;
    S.LoadSource('while true do end', 'spin');
    R := S.Run;
    Check(R = rrBreak, 'OnYield can break a computing script');
    Check(Y.Calls >= 5, 'OnYield is called repeatedly');
    Check(Pos('Program interrupted', T.Output) > 0, 'ReportErrors: interrupt');
  finally
    Y.Free; S.Free; F.Free; T.Free;
  end;
  T := TBufferTerm.Create;
  F := TMemoryFiles.Create;
  S := TLuaSession.Create(T, F);
  try
    S.ReportErrors := True;
    S.Params.Add('one'); S.Params.Add('two');
    S.LoadSource('print(#arg, arg[1], arg[2], ...) local x = nil; x.y = 1', 'rep');
    R := S.Run;
    Check(R = rrError, 'error result');
    Check(Pos('2'#9'one'#9'two'#9'one'#9'two', T.Output) > 0, 'Params: ' + T.Output);
    Check(Pos('rep:1: attempt to index a nil value', T.Output) > 0, 'ReportErrors: error text');
  finally
    S.Free; F.Free; T.Free;
  end;
  T := TBufferTerm.Create;
  F := TMemoryFiles.Create;
  S := TLuaSession.Create(T, F);
  try
    L := DefLimits; L.MaxFileBytes := 100; L.MaxOpenFiles := 2;
    S.Limits := L;
    S.LoadSource('local a = io.open("a", "w") local b = io.open("b", "w") ' +
      'print(io.open("c", "w")) a:close() local c = io.open("c", "w") print(c ~= nil) c:close() ' +
      'print(b:write(string.rep("x", 100))) print(b:write("y")) b:close() ' +
      'print(#io.open("b"):read("a")) ' +
      'local d = io.open("big", "w") print(pcall(function() for i = 1, 1000 do assert(d:write("0123456789")) end end)) d:close() ' +
      'print(#io.open("big"):read("a"))', 'lim');
    R := S.Run;
    Check(R = rrEnd, 'file limits run: ' + S.LastError + ' | ' + T.Output);
    Check(Pos('nil'#9'c: Too many open files'#9'24', T.Output) > 0, 'MaxOpenFiles: ' + T.Output);
    Check(Pos('nil'#9'File too large'#9'27', T.Output) > 0, 'MaxFileBytes on write');
    Check(Pos(#10'100'#13#10, T.Output + #13#10) > 0, 'file keeps what fit');
  finally
    S.Free; F.Free; T.Free;
  end;
  { terminal library: keys, timeout, size, sleep not counted against the time limit, host question without a host }
  T := TBufferTerm.Create;
  F := TMemoryFiles.Create;
  S := TLuaSession.Create(T, F);
  try
    T.AddKeys('ab');
    L := DefLimits; L.MaxTimeMs := 300;
    S.Limits := L;
    S.SetScreenSize(100, 40);
    S.LoadSource('print(term.keypressed(), term.readkey(), term.getkey(100)) ' +
      'print(term.keypressed(), term.getkey(30)) print(term.size()) ' +
      'term.sleep(500) print("slept") term.gotoxy(5, 3) print(term.getxy()) term.color(14, 1) term.clear() ' +
      'print(pcall(term.color, 16)) print(host.call("weather today"))', 'term');
    R := S.Run;
    Check(R = rrEnd, 'term run: ' + S.LastError);
    Check(Pos('true'#9'97'#9'98', T.Output) > 0, 'keys: ' + T.Output);
    Check(Pos('false'#9'nil'#9'timeout', T.Output) > 0, 'getkey timeout');
    Check(Pos('100'#9'40', T.Output) > 0, 'size');
    Check(Pos('slept', T.Output) > 0, 'sleep is not charged to MaxTimeMs');
    Check(Pos('5'#9'3', T.Output) > 0, 'gotoxy/getxy');
    Check(Pos('foreground colour', T.Output) > 0, 'color range');
    Check(Pos('nil'#9'there is no host', T.Output) > 0, 'host.call without host');
  finally
    S.Free; F.Free; T.Free;
  end;
  { break while sleeping }
  T := TBufferTerm.Create;
  F := TMemoryFiles.Create;
  S := TLuaSession.Create(T, F);
  B := TBreaker.Create(True);
  try
    S.LoadSource('term.sleep(60000)', 'sl');
    B.S := S;
    B.Start;
    T0 := GetTickCount64;
    R := S.Run;
    Check((R = rrBreak) and (GetTickCount64 - T0 < 5000), 'break interrupts sleep');
    B.WaitFor;
  finally
    B.Free; S.Free; F.Free; T.Free;
  end;
  { file confinement: a disk harness rooted in a temp folder }
  Dir := MKTempDir + 'mklua_test_' + IntToStr(MKProcessID) + PathDelim;
  ForceDirectories(Dir);
  T := TBufferTerm.Create;
  D := TDiskFiles.Create(Dir);
  S := TLuaSession.Create(T, D);
  try
    S.LoadSource('local f = assert(io.open("a.txt", "w")) f:write("hi") f:close() ' +
      'print(io.open("../escape.txt", "w")) print(io.open("/etc/passwd")) print(io.open("sub/../x", "w")) ' +
      'print(io.open("a.txt"):read("a"))', 'conf');
    R := S.Run;
    Check(R = rrEnd, 'confinement run: ' + S.LastError);
    Check(Pos('hi', T.Output) > 0, 'file written and read back');
    Check(FileExists(Dir + 'a.txt'), 'file on disk');
    Check(not FileExists(Dir + '../escape.txt'), 'no escape');
    Check(Pos('Permission denied', T.Output) > 0, 'escape refused: ' + T.Output);
  finally
    S.Free; D.Free; T.Free;
  end;
  DeleteFile(Dir + 'a.txt');
  RemoveDir(Dir);
  if Failures = 0 then WriteLn('api tests passed') else begin WriteLn(Failures, ' failed'); Halt(1); end;
end.
