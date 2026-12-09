# CLAUDE.md

## Project overview

MKLua is a Lua 5.4 interpreter in Free Pascal (fpc 3.2.2, `{$mode objfpc}{$H+}`), built to be embedded the same way as
`../mkpascal-fpc`: the host gives a session a terminal (`TMKTerm`) and a file harness (`TMKFiles`); nothing else of the
outside world is reachable from a script. Linux first; Windows must stay possible, so every file and platform call goes
through `MKFile` / `MKPlat` (copies of `../mk-fpc/src`; refresh them from there, do not edit them here).
Build `make`, test `make test` (`bin/runtests tests/cases`, `bin/test_api`). Run a script: `bin/mkluarun script.lua`.

```pascal
S := TLuaSession.Create(Term, Files);
S.Limits := L;                       // TLuaLimits: MaxSteps, MaxTimeMs, MaxOutput, MaxDepth, MaxBytes, MaxCoDepth, MaxFileBytes, MaxOpenFiles (0 = off; depth default 12000)
S.Params.Add('x'); S.OnYield := @Host.Yield; S.ReportErrors := True;   // arguments; a host poll every ~2048 ticks and while waiting; errors to the terminal
if S.LoadSource(Text, 'name') then How := S.Run;   // rrEnd rrError rrLimit rrBreak rrHalt; S.LastError, S.ExitCode
S.RequestBreak;                      // from another thread
```

## Files (src/)

| Unit | Role |
|---|---|
| `lua_harness.pas`, `lua_defs.pas` | copied from mkpascal-fpc (`HostReg.pas` is no longer copied: it is found in `../mkhostreg-fpc/src`, as in mkpascal-fpc): `TMKTerm`, `TMKFiles` (+ console, buffer, disk, memory, deny), exceptions `EMKLimit/EMKBreak/EMKHalt`. `TDiskFiles` is changed to use `mf*` calls (MKFile). |
| `lua_value.pas` | `TValue` (nil, bool, int64, double, string, table, function, cell), `TLTable` (array part + open-addressing hash), number/string conversions, `%.14g` formatting, `TLuaHeap` |
| `lua_lexer.pas` | tokens (long strings, escapes incl. `\u{}`, hex floats) |
| `lua_interp.pas` | the executable tree (`TExpr.Eval`, `TStmt.Exec`) and `TLuaInterp` (metatables, arithmetic, calls, limits, errors) |
| `lua_parser.pas` | recursive descent, builds the tree directly, resolves names to local slot / upvalue index / global |
| `lua_args.pas` | argument checking helpers for native functions (messages like real Lua) |
| `lua_lstr.pas` | string and utf8 libraries: Lua patterns (port of lstrlib.c matcher), `format`, `gsub`, `gmatch` |
| `lua_fmt.pas` | exact `%f %e %g %a` conversion (bignum digits, round half to even) so output matches C printf and real Lua |
| `lua_pack.pas` | `string.pack/unpack/packsize` (port of the lstrlib.c format handling) |
| `lua_debug.pas` | small `debug` library: traceback, getinfo (no locals/hooks), get/setmetatable, get/setupvalue |
| `lua_term.pas` | `term` (clear, gotoxy, getxy, color, size, readkey, keypressed, getkey(ms), sleep, endsession) and `host.call(cmd)` over `TMKTerm`; waiting is not charged to `MaxTimeMs`, sleeps see break requests |
| `lua_co.pas` | coroutines, one thread per coroutine, strict hand-off with events |
| `lua_lib.pas` | base, table, math, os, io (files via `TMKFiles`, whole file in memory, written back on flush/close), `load`, `require` |
| `mklua.pas` | `TLuaSession`: runs the script on a thread with a stack sized to `MaxDepth` |
| `mklua_run.pas` | command line runner |

## Key design points

- **Tree walker.** Nodes are objects with virtual `Eval(F: TFrame): TValue` / `Exec`; multiple results go through `EvalMulti` (calls, `...`).
  Statements return a `TSig` (none, break, return, goto). `goto` is a signal caught by the block that holds the label.
- **Locals.** Every local has a slot in the frame; a local that an inner function captures (`TVarInfo.Captured`, decided while parsing) is boxed in a
  `TLCell` created each time its declaration runs (so loop variables are fresh per iteration). Nodes test `Captured` at run time.
- **Memory / GC.** Every string, table, function, cell and coroutine is a `TLObj` owned by `TLuaHeap`. Stop-the-world mark and sweep (`TLuaInterp.CollectGarbage`),
  run from `Tick` when `Heap.Bytes >= Heap.NextGC` (twice the live size, at least 4 MB, capped by `MaxBytes`); only at safe points (calls, loop iterations), never inside an allocation.
  Roots: `Globals`, `StringMeta`, `FileMeta`, pinned objects (library tables, constants of compiled code, file handles, coroutines: `Heap.Pinning`/`Pin`),
  the `TFrame.Prev` chain of the running flow (`CurFrame`; slots, varargs, `Ret`, closure), and `Interp.Roots[0..RootTop)`, a value stack for anything Pascal code holds while Lua code can run.
  **Rule: a node or native that keeps a heap value in a Pascal variable across a call to `Eval/EvalMulti/Exec/Call` must `PushRoot` it first and reset `RootTop` after** (see `TBinExpr`, `TIndexExpr`, `TCallExpr`, `TTableExpr`, `EvalList`, `TAssignStmt`, `TGenForStmt`; `Call` roots the function and arguments of natives; `CallClosure` resets `RootTop` on exit).
  Natives that allocate but never call back into Lua need nothing. Each coroutine keeps its own `CurFrame/Roots/RootTop` (saved in `TCoroutine.Sv*` while not running; `GCHook` marks the main flow).
  **Stress mode:** `MKLUA_GCSTRESS=1` (or `Interp.SetGCStress(True)`) collects at every safe point and poisons dead objects instead of freeing them, so a missed root shows as wrong data or an access violation. Run `MKLUA_GCSTRESS=1 bin/runtests tests/cases` (not `test_api`: its churn tests are quadratic under stress) after touching evaluator nodes or natives.
  `MaxBytes` bounds the live size (checked after a collection); a native can overshoot by up to `HardLimit`.
  **Weak tables** (`__mode`): `TLTable.MarkChildren` skips the weak parts (strings are never weak) and queues the table; `Heap.ClearWeak` runs after marking (a dead key becomes a harmless tombstone).
  Weak-key tables are not ephemerons (a value that refers to its own key keeps it alive).
  **`__gc`**: `setmetatable` registers the table (`NoteMetatable`) only if the metatable has `__gc` at that moment, as in Lua. After marking, unreachable registered tables are resurrected (`Heap.Resurrect`) and
  `RunFinalizers` calls them after the sweep (errors ignored, newest first, not re-entrant); `CloseState` finalizes everything left when a run ends normally or with an error (not for os.exit, limits, break).
  Locals of a `do ... end` block are cleared on exit (`TBlockStmt.ClearLo/Hi`) so dead locals do not keep objects alive. `collectgarbage()` and `collectgarbage("step")` run a full collection.
  **Coroutines are collected** like other objects (`TCoroutine.Release` unwinds the thread of an unreachable suspended one); the running coroutine and its resumer chain are marked by `GCHook`.
  Creating a coroutine costs a thread (about 0.25 ms of system time): 20000 abandoned `wrap`s take several seconds.
- **Errors.** `ELuaError.Value` carries the Lua error value. `pcall`/`xpcall` catch only that; `EMKLimit`, `EMKBreak`, `EMKHalt` pass through.
  `CurLine = -1` marks "a native function called straight from pcall": no position is added (as in real Lua).
  Messages follow Lua 5.4 including variable names (`attempt to index a nil value (local 'x')`).
- **Stack.** Lua calls nest on the native stack (about 1 KB per level); `TLuaSession.Run` makes a thread with `MaxDepth * 4096 + 8 MB` of stack.
  Exceeding `MaxDepth` is the catchable Lua error "stack overflow". `cthreads` must be the first unit of a Unix program that uses a session.
- **Output** goes through `Interp.Out`, which turns LF into CR LF for the terminal. `io.read` reads whole lines from the terminal into a buffer.
- **Files.** `io.open` loads/creates through the `TMKFiles` harness (`ReadFile`/`WriteFile`), so a disk harness confines scripts to its folder. `os.getenv` returns nil.
- **Numbers.** Lua 5.4 integer/float subtypes, integer wraparound, floor division and modulo, `%.14g` printing. FPU exceptions are masked while a script runs.

## Not done yet (in rough priority order)

1. (done) Coroutines.
2. (done) weak tables, `__gc`, collecting abandoned coroutines.
3. `os.execute/popen` (deliberately absent), `debug.getlocal/sethook` (stubs), assignment to `_ENV` itself (`_ENV = t`; reading it, `local _ENV`, parameters named `_ENV` and `load(..., env)` work), `goto` into nested blocks edge cases.
4. Speed: fib(30) 0.4 s (real Lua 0.1 s). Remaining costs: argument/result arrays for native calls, `TCallExpr.EvalMulti` (vararg/multi-value calls), table allocation, `Tick` per call.

## Speed rules (the evaluator is hot code)

- A function with a managed local (dynamic array, string, record containing them) gets an implicit try/finally (setjmp) on **every** call. Keep hot nodes (`TBinExpr.Eval`, `TAssignStmt.Exec`, `TLocalStmt.Exec`, `TCallExpr.EvalFast`, `TNumForStmt.Exec`, `TTableExpr.Eval`) free of them and push the slow cases into separate procedures (`ExecGeneral`, `ConcatFast`, `CheckForArgs`, `AddMulti`).
- Calls: `AcquireFrame` / `RunFrame` split. `TCallExpr.EvalFast` (plain or method call of a non-vararg Lua function without a multi-value last argument) evaluates the arguments straight into the callee's parameter slots; `return e` with one value uses `F.RetV`/`RetSingle` instead of an array. Frames are pooled (`FramePool`).
- There is no `try/finally` in `CallClosure`: a Lua error leaves `Depth, CurFrame, RootTop, CurProto` as they were at the throw, and **whoever catches it must call `Interp.Unwind(...)`** (pcall, xpcall, `TCloseStmt`, end of a coroutine thread or session).
- Dead tables and strings go to small pools in `TLuaHeap` (`NewTableObj`, `NewStrObj`) instead of the FPC heap; string constants of compiled code are interned (`Interp.Interned`) so table lookups usually hit by pointer.

## Build without threads (`-dMKLUA_NOTHREADS`)

For a host that must not link `cthreads` (mk-fpc): `make nothreads` builds `bin/nt/mkluarun` and `bin/nt/runtests` (run by `make test`). `Run` executes the script on the calling thread
(no `TRunThread`), `MaxDepth` is capped at `NoThreadsMaxDepth` (2000, the usual 8 MB main stack), and `lua_costub` replaces `lua_co`: `coroutine.create/wrap/resume/yield/status/close`
raise "coroutines are not available in this build" (`isyieldable` is false). Programs of that build must not list `cthreads`. Test cases that need coroutines have a `NAME.threads` marker and are skipped.
`RequestBreak` from another thread still works if the host has one.

## Copies and the BBS helper

- `src/MKFile*.pas MKPlat.pas MKString.pas MKB.Def` are copies of `../mk-fpc/src`: `make checkcopies` (run by `make test`) warns when they differ, `make refresh` recopies. Inside mk-fpc's build put `mk-fpc/src` first on the unit path so one set of units is used (checked: mklua compiles that way).
- `ext/mkbbs.lua` (`require "mkbbs"`, next to the script) is the Lua counterpart of `mk-fpc/ext/mkbbs.pas`: `query field line meta value records text each argc arg log quote` over `host.call`; a failed command is a Lua error. `ext/who.lua` is the example. Tested in `tests/test_api.pas` with a `THostRegistry` provider.

## Terminal library (lua_term)

For full-screen / door-game scripts. Everything goes to the session's `TMKTerm` (`ReadKey`, `KeyPressed`, `ClearScreen`, `GotoXY`, `GetXY`, `SetColor`, `EndSession`, `HostCall`), so a host terminal that overrides them gets the behaviour.
`getkey(ms)` polls `KeyPressed` (a terminal that only delivers lines never reports a key waiting, so it times out). The terminal cannot be asked for its size: `TLuaSession.SetScreenSize(cols, rows)` sets what `term.size()` returns (default 80x25).
`host.call(cmd)` is `TMKTerm.HostCall`: the embedder registers commands in `Term.Hosts` (see `HostReg.pas`); the answer is text, errors come back as `nil, message`. User name, time left, node number etc. belong in such commands.

## `<close>`

`local x <close>` makes the parser wrap the rest of the block in a `TCloseStmt` (declaration + nested block). It calls `__close(value, err)` on normal exit, break, goto, return
(results already evaluated) and on a Lua error (the error is re-raised, or replaced by an error from `__close`). Limits/break/halt and coroutine kills do not run it.

## Coroutines (lua_co)

- One OS thread per coroutine, created on the first resume with a stack of `MaxCoDepth * 4096 + 512 KB` (`MaxCoDepth` default 400); only one thread runs at any time.
  `Resume` and `DoYield` each save `Depth, DepthLimit, CurLine, CallStack, CurChunk` before they block and restore them on waking.
- Each coroutine is charged 64 KB to the heap, so `MaxBytes` bounds how many can exist. `EMKLimit/EMKBreak/EMKHalt` raised inside one are re-raised in the resumer.
- A coroutine that is closed or still suspended when the session ends is unwound with the internal `ECoKill` (never caught by `pcall`); `Shutdown` does this for all of them.
- `pcall` around a yield works because the whole Lua stack of the coroutine lives on its own thread.

## Tests

- `tests/cases/NAME.lua` + `NAME.out` (+ `NAME.in` lines for `io.read`, `NAME.f.FILE` files in the harness). A runtime error adds `ERROR: text` as the last output line.
  The outputs were first checked by hand and then against real Lua 5.4.7 with `difftest.sh`; where the real message differs in an unimportant way the test avoids it.
- `tests/test_api.pas`: limits, break from another thread, `os.exit`, file confinement.
- `tests/difftest.sh [case]` runs the cases under the real `lua` (5.4.7 is installed here) and diffs against the `.out` files; every case matches except the `arg[0]` chunk name artifact. Use it first when a behaviour is in doubt.
- Add a case with every change.
