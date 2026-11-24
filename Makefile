# The commands a contributor actually types. Everything here is a thin wrapper around a script that
# already existed, so a reader can follow any line straight to the thing it runs.
#
#   make            same as `make help`
#   make build      configure + build the release preset (about 2 min warm, 5 min cold)
#   make test       the suite (about 100 s)
#   make verify     the pre-push gate: build, suite, CLI, security, ledger, counts, instructions
#                   (about 4 min warm; the instruction gate is most of it)
#   make gate       re-measure the ten tools and diff against docs/results/gate.tsv
#   make noise      is the instruction gate quieter than its own 1% threshold? (about 30 min)
#   make clean      remove the build tree (not the data, not out/)

PRESET  ?= release
BUILD   := build/$(PRESET)
JOBS    ?= $(shell nproc 2>/dev/null || echo 4)

.PHONY: help configure build test verify gate noise clean

help:
	@echo "make build    configure + build $(BUILD)   (~2 min warm)"
	@echo "make test     ctest $(BUILD)                (~100 s)"
	@echo "make verify   scripts/verify.sh             (~4 min warm, the pre-push gate)"
	@echo "make gate     scripts/bench_gate.sh $(BUILD) --check   (~4 min, ±1%)"
	@echo "make noise    scripts/bench_gate.sh $(BUILD) --noise   (~30 min, five runs per row)"
	@echo "PRESET=<name> picks another preset (debug, native, asan, ubsan, tsan)"

configure:
	@[ -f "$(BUILD)/CMakeCache.txt" ] || cmake --preset $(PRESET)

build: configure
	cmake --build $(BUILD) -j$(JOBS)

test: build
	ctest --test-dir $(BUILD) --output-on-failure

verify:
	scripts/verify.sh --preset $(PRESET)

gate: build
	scripts/bench_gate.sh $(BUILD) --check

noise: build
	scripts/bench_gate.sh $(BUILD) --noise

clean:
	rm -rf $(BUILD)
