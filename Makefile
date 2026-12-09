# SPDX-License-Identifier: GPL-3.0-or-later
# MKLua build.  Requires Free Pascal 3.2.x (fpc).  Linux first, Windows kept compatible (all file and platform
# access goes through MKFile / MKPlat).
FPC     ?= fpc
MKFPC   ?= $(CURDIR)/../mk-fpc/src
HOSTREG ?= $(CURDIR)/../mkhostreg-fpc/src
FLAGS   = -Mobjfpc -Sh -O2 -vewn -Fu$(CURDIR)/src -Fu$(HOSTREG) -FU$(CURDIR)/build -FE$(CURDIR)/bin
SRC     = $(wildcard src/*.pas src/*.inc)

all: bin/mkluarun bin/runtests bin/test_api

bin/mkluarun: src/mklua_run.pas $(SRC)
	$(FPC) $(FLAGS) src/mklua_run.pas -o$(CURDIR)/bin/mkluarun

bin/runtests: tests/runtests.pas $(SRC)
	$(FPC) $(FLAGS) tests/runtests.pas

bin/test_api: tests/test_api.pas $(SRC)
	$(FPC) $(FLAGS) tests/test_api.pas

# MKFile, MKFileWin, MKPlat, MKString and MKB.Def are copies of mk-fpc/src (refresh them, do not edit them); HostReg is not copied:
# it comes from ../mkhostreg-fpc/src like in mkpascal-fpc.  Inside mk-fpc's build the mk-fpc/src versions are the ones used.
COPIES  = MKFile.pas MKFileWin.pas MKPlat.pas MKString.pas MKB.Def

checkcopies:
	@test -f $(HOSTREG)/HostReg.pas || { echo "HostReg.pas not found in $(HOSTREG) (project mkhostreg-fpc, or set HOSTREG)"; exit 1; }
	@if [ -d $(MKFPC) ]; then for f in $(COPIES); do cmp -s src/$$f $(MKFPC)/$$f || echo "WARNING: src/$$f differs from $(MKFPC)/$$f (make refresh)"; done; fi

refresh:
	@for f in $(COPIES); do cp $(MKFPC)/$$f src/$$f; done; echo "refreshed from $(MKFPC)"

# The build without threads (for a host that does not use cthreads): coroutines are absent, depth is capped at 2000.
NTFLAGS = -Mobjfpc -Sh -O2 -vewn -dMKLUA_NOTHREADS -Fu$(CURDIR)/src -Fu$(HOSTREG) -FU$(CURDIR)/build/nt -FE$(CURDIR)/bin/nt

nothreads: $(SRC)
	mkdir -p build/nt bin/nt
	$(FPC) $(NTFLAGS) src/mklua_run.pas -o$(CURDIR)/bin/nt/mkluarun
	$(FPC) $(NTFLAGS) tests/runtests.pas

test: checkcopies all nothreads
	bin/nt/runtests tests/cases
	bin/runtests tests/cases
	bin/test_api

clean:
	rm -rf build/* bin/*

.PHONY: nothreads all test clean checkcopies refresh
