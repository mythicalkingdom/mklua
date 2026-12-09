# SPDX-License-Identifier: GPL-3.0-or-later
# MKLua build.  Requires Free Pascal 3.2.x (fpc).  Linux first, Windows kept compatible (all file and platform
# access goes through MKFile / MKPlat).
FPC     ?= fpc
FLAGS   = -Mobjfpc -Sh -O2 -vewn -Fu$(CURDIR)/src -FU$(CURDIR)/build -FE$(CURDIR)/bin
SRC     = $(wildcard src/*.pas src/*.inc)

all: bin/mkluarun bin/runtests bin/test_api

bin/mkluarun: src/mklua_run.pas $(SRC)
	$(FPC) $(FLAGS) src/mklua_run.pas -o$(CURDIR)/bin/mkluarun

bin/runtests: tests/runtests.pas $(SRC)
	$(FPC) $(FLAGS) tests/runtests.pas

bin/test_api: tests/test_api.pas $(SRC)
	$(FPC) $(FLAGS) tests/test_api.pas

test: all
	bin/runtests tests/cases
	bin/test_api

clean:
	rm -rf build/* bin/*

.PHONY: all test clean
