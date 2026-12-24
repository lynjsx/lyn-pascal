FPC      ?= fpc
NODE     ?= node
FU_DIRS  := -Fusrc -Fusrc/Runtime -Fusrc/Config -Fusrc/Db -Fusrc/Http -Fusrc/Auth -Fusrc/Compiler -Fusrc/Dev -Fusrc/Admin -Fusrc/Lsp -Fusrc/Cli -Fusrc/Testing
# -Cr -Co: range and overflow checks, also in what is released
FPCFLAGS := -Mobjfpc -Sh -O2 -Cr -Co -vewnhibq $(FU_DIRS) -FUbuild/units -FEbin
# For the tests: a build of its own with line numbers and the heap trace
CHECKED  := -Mobjfpc -Sh -O1 -gl -gh -Cr -Co -vewnhibq $(FU_DIRS) -FUbuild/check

SRCS   := $(wildcard src/*.pas src/*/*.pas src/*.lpr)
SUITES := new_app same language secrets core cli project contract studio admin demos security outbound load tools docs

.PHONY: all runtime test test-units $(SUITES:%=test-%) check-demos clean

all: bin/lynpa

build/units build/check build/tmp bin:
	@mkdir -p $@

runtime:
	$(NODE) runtime/build.mjs

# The units an app is compiled with are part of it: lynpa check, serve and build use build/units
bin/lynpa: $(SRCS) Makefile | build/units bin
	$(FPC) $(FPCFLAGS) -o$@ src/lynpa.lpr
	$(FPC) $(FPCFLAGS) src/Http/lyn_server.pas
	$(FPC) $(FPCFLAGS) src/Testing/lyn_test.pas

# The .mjs tests need jsdom: npm ci
test: test-units $(SUITES:%=test-%)

build/%-check: tests/%.lpr $(SRCS) | build/check build/tmp
	$(FPC) $(CHECKED) -o$@ $<

# A block of memory that isn't freed is a failure
test-units: build/units-check build/visitor-check
	@mkdir -p build/tmp/units
	@for t in visitor units; do rm -f build/tmp/units/$$t.txt; \
	  HEAPTRC="log=build/tmp/units/$$t.txt" ./build/$$t-check build/tmp/units/files || exit 1; \
	  grep -q '^0 unfreed memory blocks' build/tmp/units/$$t.txt || { cat build/tmp/units/$$t.txt; exit 1; }; done

$(SUITES:%=test-%): test-%: bin/lynpa
	$(NODE) tests/$*.mjs

check-demos: bin/lynpa
	./bin/lynpa check examples/app.lynpa
	./bin/lynpa check examples/board
	./bin/lynpa check examples/site
	./bin/lynpa check examples/kanban
	./bin/lynpa check examples/roster
	./bin/lynpa check examples/coop
	./bin/lynpa check examples/forum

clean:
	rm -rf build bin/lynpa
