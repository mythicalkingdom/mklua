# SPDX-License-Identifier: GPL-3.0-or-later
# MKLua build.  Requires Free Pascal 3.2.x (fpc).  Linux first, Windows kept compatible (all file and platform
# access goes through MKFile / MKPlat).
FPC     ?= fpc
# the base units (MKFile, MKPlat, MKString ...): the project mkrtl: a sibling checkout, the git submodule here (git submodule update --init), or the one of mk-fpc
MKRTL   ?= $(firstword $(wildcard $(CURDIR)/../mkrtl $(CURDIR)/mkrtl $(CURDIR)/../mk-fpc/mkrtl))
HOSTREG ?= $(CURDIR)/../mkhostreg-fpc/src
# Range checks (-Cr) are ON: the interpreter runs hostile or buggy scripts, and a bad index should be an error, not a corrupted heap.  Stack checks (-Ct) too, but only in the build
# without threads (NTCHECKS): in the threaded build the script runs on a thread whose stack FPC's check does not know (a false EStackOverflow).  Checks cost about 2x on
# arithmetic-heavy scripts.  make CHECKS= NTCHECKS= builds without them (do not do that for a host that runs other people's scripts).
CHECKS  ?= -Cr
NTCHECKS ?= -Cr -Ct
FLAGS   = -Mobjfpc -Sh -O2 -vewn $(CHECKS) -Fu$(CURDIR)/src -Fu$(MKRTL)/src -Fi$(MKRTL)/src -Fu$(HOSTREG) -FU$(CURDIR)/build -FE$(CURDIR)/bin
SRC     = $(wildcard src/*.pas src/*.inc)

all: bin/mkluarun bin/runtests bin/test_api

bin/mkluarun: src/mklua_run.pas $(SRC)
	$(FPC) $(FLAGS) src/mklua_run.pas -o$(CURDIR)/bin/mkluarun

bin/runtests: tests/runtests.pas $(SRC)
	$(FPC) $(FLAGS) tests/runtests.pas

bin/test_api: tests/test_api.pas $(SRC)
	$(FPC) $(FLAGS) tests/test_api.pas

# The base units (MKFile, MKFileWin, MKPlat, MKString, MKB.Def) are not kept here: they come from the project mkrtl (one source for all
# the MK projects).  HostReg comes from ../mkhostreg-fpc/src like in mkpascal-fpc.
checkdeps:
	@test -f $(HOSTREG)/HostReg.pas || { echo "HostReg.pas not found in $(HOSTREG) (project mkhostreg-fpc, or set HOSTREG)"; exit 1; }
	@test -f $(MKRTL)/src/MKFile.pas || { echo "MKFile.pas not found: the project mkrtl is needed (next to this one, or set MKRTL)"; exit 1; }

# The build without threads (for a host that does not use cthreads): coroutines are absent, depth is capped at 2000.
NTFLAGS = -Mobjfpc -Sh -O2 -vewn $(NTCHECKS) -dMKLUA_NOTHREADS -Fu$(CURDIR)/src -Fu$(MKRTL)/src -Fi$(MKRTL)/src -Fu$(HOSTREG) -FU$(CURDIR)/build/nt -FE$(CURDIR)/bin/nt

nothreads: $(SRC)
	mkdir -p build/nt bin/nt
	$(FPC) $(NTFLAGS) src/mklua_run.pas -o$(CURDIR)/bin/nt/mkluarun
	$(FPC) $(NTFLAGS) tests/runtests.pas

test: checkdeps all nothreads
	bin/nt/runtests tests/cases
	bin/runtests tests/cases
	bin/test_api

clean:
	rm -rf build/* bin/*

.PHONY: nothreads all test clean checkdeps
