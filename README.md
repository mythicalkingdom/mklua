# MKLua

A Lua 5.4 interpreter in Free Pascal for embedding in text-mode hosts (terminal object + file harness, resource limits,
break from another thread). Same style as MKPascal-FPC. See `CLAUDE.md` for the design and the list of what is missing
(debug.getlocal and hooks, assignment to _ENV, speed).

    make && make test
    bin/mkluarun script.lua

License: GPL-3.0-or-later (like the units it shares with the MK projects).
