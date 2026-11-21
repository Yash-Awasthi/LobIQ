# The commands a contributor actually types. Everything here is a thin wrapper around a script that
# already existed, so a reader can follow any line straight to the thing it runs.
#
#   make            same as `make help`
#   make build      configure + build the release preset (about 2 min warm, 5 min cold)
#   make test       the suite (about 100 s)
#   make verify     the pre-push gate: build, suite, CLI, security, ledger, counts, instructions
#                   (about 4 min warm; the instruction gate is most of it)
#   make demo       every demo, then the pinned totals with a pass/fail line (about 3 min)
#   make gate       re-measure the ten tools and diff against docs/results/gate.tsv
#   make noise      is the instruction gate quieter than its own 1% threshold? (about 30 min)
#   make clean      remove the build tree (not the data, not out/)

PRESET  ?= release
BUILD   := build/$(PRESET)
JOBS    ?= $(shell nproc 2>/dev/null || echo 4)

.PHONY: help configure build test verify demo gate noise clean

help:
	@echo "make build    configure + build $(BUILD)   (~2 min warm)"
	@echo "make test     ctest $(BUILD)                (~100 s)"
	@echo "make verify   scripts/verify.sh             (~4 min warm, the pre-push gate)"
	@echo "make demo     scripts/demo/all.sh out       (~3 min, pinned totals checked)"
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

# Every demo, then the pinned totals with one pass/fail line. The totals are asserted by
# scripts/demo/backtest.sh and paper.sh themselves; this target reports their verdict and, on a
# failure, points at the file that has to explain it.
demo: build
	@out=out; \
	if scripts/demo/all.sh $$out; then \
	  echo "demo: pinned totals 5610.80 / 5500.90 / 8551.50, paper decision hash 510bf844d3995b0b -- PASS"; \
	else \
	  echo "demo: a pinned total moved -- FAIL (the reason belongs in CHANGELOG.md, with the new number)"; \
	  exit 1; \
	fi
