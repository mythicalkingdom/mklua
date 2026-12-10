# MKLua

A Lua 5.4 interpreter in Free Pascal for embedding in text-mode hosts (terminal object + file harness, resource limits,
break from another thread). Same style as MKPascal-FPC. See `CLAUDE.md` for the design and the list of what is missing.

    make && make test
    bin/mkluarun script.lua

Requires Free Pascal 3.2.x. Linux first; Windows is kept possible (all file and platform access goes through `MKFile` / `MKPlat`).

## Embedding

```pascal
S := TLuaSession.Create(Term, Files);   // TMKTerm and TMKFiles: the only outside world a script can reach
S.Limits := L;                          // MaxSteps, MaxTimeMs, MaxOutput, MaxDepth, MaxBytes, MaxCoDepth, MaxFileBytes, MaxOpenFiles (0 = off)
S.Params.Add('arg1');                   // arg[1..n] and ... of the script
S.OnYield := @Host.Yield;               // every few thousand steps and while the script waits: check Ctrl-C, carrier, idle; call RequestBreak
S.ReportErrors := True;                 // write errors, limits and interrupts to the terminal (as mkpascal does)
S.SetScreenSize(80, 25);                // what term.size() reports
if S.LoadSource(Text, 'name') then How := S.Run;   // rrEnd rrError rrLimit rrBreak rrHalt
S.RequestBreak;                         // from another thread
```

Scripts cannot touch the host except through the terminal, the file harness (a disk harness confines them to its folder) and
`host.call`. `os.getenv` returns nil; `os.execute` and `io.popen` do not exist.

## What is supported

- **Language:** all of Lua 5.4: integer/float subtypes, goto, `<const>` and `<close>` variables (`__close`), metatables and
  metamethods, varargs, coroutines, `_ENV` (`local _ENV`, parameters named `_ENV`, `load(src, name, mode, env)`).
  Not supported: assigning to the top-level `_ENV` itself.
- **Libraries:** `string` (patterns, `format`, `pack`/`unpack`/`packsize`), `utf8`, `table`, `math`, `os`, `io`, `coroutine`,
  base functions (`load`, `require`, `pcall`, `xpcall`, `collectgarbage`, ...), a small `debug` (`traceback`, `getinfo`,
  `get/setmetatable`, `get/setupvalue`; no `getlocal` or hooks).
- **Numbers:** output matches real Lua: `%.14g`, `%a`, exact `string.format` rounding, integer wraparound, floor division.
- **Coroutines:** one thread per coroutine (`MaxCoDepth` bounds their recursion, each one is charged 64 KB to `MaxBytes`).
  Yields work across `pcall`. Abandoned coroutines are collected and their threads unwound.
- **Garbage collection:** precise mark and sweep, with weak tables (`__mode`), `__gc` finalizers (also run at the end of a
  script) and `collectgarbage("collect")`. `MaxBytes` limits the live size, so long-running scripts that make garbage are fine.
  `MKLUA_GCSTRESS=1` collects at every safe point to catch bugs.
- **Limits:** steps, wall time (waiting for input does not count), output size, memory, recursion depth, size of a file a script
  writes (`MaxFileBytes`, also the largest it may open) and files open at once (`MaxOpenFiles`). A limit stops the
  script and cannot be caught by `pcall`.

## Build without threads

`-dMKLUA_NOTHREADS` (`make nothreads`) runs scripts on the caller's thread, so the host needs no `cthreads`. Cost: no coroutines (they raise an error) and a recursion limit of 2000.

## BBS helper

`ext/mkbbs.lua` wraps `host.call` for a BBS host (`local bbs = require "mkbbs"`; `bbs.query`, `bbs.field`, `bbs.records`, `bbs.each`, `bbs.text`, ...). See `ext/who.lua`.
Build needs `../mkhostreg-fpc/src` (override with `HOSTREG=`).

## Terminal library (full-screen programs, door games)

| | |
|---|---|
| `term.clear()`, `term.gotoxy(x, y)`, `term.getxy()` | screen and cursor |
| `term.color(fg [, bg])` | IBM colours 0..15 / 0..7 |
| `term.size()` | columns, rows (default 80x25, set with `SetScreenSize`) |
| `term.readkey()` | wait for one key, returns its code (nil when input is closed) |
| `term.keypressed()` | is a key waiting |
| `term.getkey(ms)` | key code, or `nil, "timeout"` / `nil, "closed"` |
| `term.sleep(ms)` | delay; a break request interrupts it, it is not charged to `MaxTimeMs` |
| `term.endsession()` | tells the host terminal to end the session (hang up, log off) |
| `host.call(cmd)` | ask the embedding program (commands registered in `Term.Hosts`): text, or `nil, error` |

`io.read`/`io.write`/`print` work on whole lines through the same terminal; output LF becomes CR LF.

## Speed

`fib(30)` takes about 0.4 s (real Lua: 0.1 s); typical loops and calls run 3 to 10 times slower than real Lua.

## Building

Besides Free Pascal, mklua needs two sibling projects: the base units [mkrtl](https://github.com/mythicalkingdom/mkrtl) (a git submodule here: `git clone --recurse-submodules`, or `git submodule update --init`; a sibling
`../mkrtl` is used first, `MKRTL=dir` overrides) and `../mkhostreg-fpc/src` (`HOSTREG=dir`).  `make checkdeps` says what is missing.

## Tests

`make test` runs `bin/runtests tests/cases` (every case is a script with its expected output) and `bin/test_api` (limits, break,
coroutines, terminal library, file confinement). `tests/difftest.sh [case]` runs the cases under real `lua` and diffs the
outputs: every case matches Lua 5.4.7. `MKLUA_GCSTRESS=1 bin/runtests tests/cases` runs them with a collection at every safe point.

License: GPL-3.0-or-later (like the units it shares with the MK projects).
