# LobIQ — session handoff plan

Everything below is what I found, what is already sitting in the working tree, what is broken, and
the order to finish it. Nothing in this plan needs a real Nasdaq day: the synthetic days and the
bundled 20-minute Polymarket recording cover every check.

**State: work in progress, not committed, build currently red on two include lines.** Details in
§4. The tree is otherwise complete and the execution feature compiled clean before the refactor
(§3.1).

---

## 0. TL;DR

1. The repo is not unfinished. Audit found 0 TODOs/stubs, 0 broken doc links, every tool exposed,
   roadmap empty. So "what needs implementation" is not maintenance.
2. There is exactly **one functional hole** in the system's story: it can *teach* optimal execution
   (studio Models tab, METHODS.md) and *measure* the market's execution quality (`bestex`), but it
   cannot *execute* anything. That is now implemented on disk (TWAP / POV / Almgren–Chriss + 
   implementation shortfall), plus a **latency ladder** instrument.
3. "I have seen this same project five times this week" is a **positioning** problem, not a code
   problem. §6 says what to change and, importantly, says that adding feature #13 without that
   change makes the problem worse.
4. Finish order: fix 2 includes (§4) → build/ctest (§7) → docs (§5.3) → then the differentiation work in
   §6: give the repo a **spine** (a low-level gate over every tool, a past-measurement-turned-decision
   tool, and a present-tense daily artifact). **Nothing is removed**: the six-part list, the studio,
   the prediction-market stack, the options engine, `docs/FIRMS.md` all stay.

### 0.1 Phase map

| Phase | What | Adds/edits | Effort | Status |
|---|---|---|---|---|
| A | Land the execution work already in the tree (TWAP/POV/AC, shortfall, ladder) | 10 modified + 6 new files | 2–4 h | **code done and verified** (§3.3); docs (§5.3) open |
| B | The gate: one published instruction/cache table over every tool, CI-checked | `scripts/bench_gate.sh`, `docs/results/gate.{md,json}`, 1 lobiq line | 5–7 h | next |
| C | `lobiq budget`: turn a ladder into a decision | `src/backtest/budget.hpp`, `itch_latency --budget`, 1 test | 3–4 h | after B |
| D | `lobiq today`: present tense, daily page | `scripts/daily.sh`, optional `daily.yml` | 5–7 h | after B |
| E | Optional: the verified-claims ledger | `docs/FINDINGS.md`, `scripts/findings.py` | 4 h | after B |

Phase B is the identity move (it makes "low-level" checkable), C is the answer to "past data is
useless" (it decides something today), D is the answer to "it is always last year". All additive.

---

## 1. What was asked

- "See if anything needs implementation and make it the best it can be."
- Then: "we need something more — I have literally seen this same project 5 times this week."
- Last instruction: stop executing, write this plan, investigate thoroughly.

So this document both records the in-flight implementation and answers the second, harder question.

---

## 2. Audit: what actually needs implementation

Read-only audit of the whole tree (34 markdown files, 120 C++ sources, 30,534 LOC, 30 apps,
410 tests):

| Check | Result |
|---|---|
| TODO / FIXME / XXX / "not implemented" / stubs | none outside test stubs |
| Internal markdown links (all 34 docs) | 0 broken |
| `lobiq <sub>` commands referenced in docs vs `scripts/lobiq` | all exist |
| Apps in `apps/CMakeLists.txt` vs `scripts/check_cli.sh` | in sync |
| `docs/ROADMAP.md` | "Nothing is open" |
| Studio catalog vs registered strategies | asserted by `Studio.EndToEnd` |

**Conclusion: the code side is done.** The gaps are (a) one missing capability, (b) how the repo
presents itself.

### 2.1 The one real capability gap: execution

Evidence:

- `docs/METHODS.md:140` documents Almgren–Chriss; `studio/static/models.js:40` implements it and
  `studio/test_models.mjs` asserts its identities — but **only as an interactive picture**. Nothing
  in `src/` or `strategies/` consumes it.
- `docs/APPLICATIONS.md:9` maps "institutional transaction-cost analysis" to `itch_bestex`, which
  measures *the market's* fill quality (SEC 605), not *ours*.
- README advertises "Almgren-Chriss (2000) optimal execution" as a Models-tab toy.
- Every desk runs execution algos; no LinkedIn clone that replays a book implements one, because
  it needs a queue-accurate venue with latency and fees — which this repo already has.

Hence the work in §3.

### 2.2 Why it reads generic (the actual complaint)

The depth is real and unusual; the *surface* is the same shape as every AI-assisted portfolio repo
posted this year. Concrete signals, strongest first:

| Signal | Where | Why it reads generic |
|---|---|---|
| Omnibus feature list: "six parts", 12 tools, 24 README sections | README:7–25, 117–800 | Nobody can hold one idea. A repo with 12 tools has no thesis, so it feels like a sampler. |
| Docs sprawl mirroring a PMO: ROADMAP, CHANGELOG, METHODS, APPLICATIONS, FIRMS, ADR, exec/PHASES, RESULTS, STATUS | `docs/` (34 files) | Reads as generated scaffolding, not as notes from doing the work. |
| `docs/FIRMS.md` — "what HRT, Jane Street and Optiver publish, mapped to my components" | `docs/FIRMS.md` | The single most template-like artifact in the tree: it exists to name-drop, not to explain. |
| Screenshot collage of dark dashboards | README:44–56, `docs/img/*.png` | Every post has one. Zero information per pixel. |
| Badges + Codespaces badge + "open in devcontainer" | README:3–5 | Portfolio-template furniture. |
| Uniform austere voice, em-dash everywhere, "it never sends an order", "Nothing is open" | all docs | One voice, one rhythm, no evidence of a person arguing with themselves. |
| Every number already good | `docs/results/*` | Nothing is allowed to fail, so nothing is believable; senior readers discount all of it. |

What is *not* generic and never gets shown: the queue-accurate fill model, the divergence counters,
the PnL identity check after every event, the deflated Sharpe over a sweep, the LOBSTER export, the
realism scorecard. Those are the moat and they sit below the fold.

So the fix is a **spine plus layering, not deletion** (§6): the owner wants every feature kept, and
breadth is genuinely part of the value for a hiring reader. What is missing is a single low-level
proof that the twelve tools are one engine, and a present-tense output.

### 2.3 "It works on the past — how is that useful?"

Fair, and the honest answer has to be on the page, because "backtest" sounds like trivia. A replay of
one day cannot predict tomorrow. What it does is **price mechanisms**, and those prices are what
decisions are made of:

| Question a desk actually asks | What answers it here | Past or present |
|---|---|---|
| Is this edge worth the engineering / the colo bill? | `lobiq budget` (built on the ladder, §3 and Phase C) | decision for now |
| How much does one microsecond cost me? | the ladder, `market_data_ns` / `order_entry_ns` | transfers to live |
| What size can I work without paying > Z bp? | shortfall from `itch_backtest` + TWAP/POV/AC | transfers to live |
| Is my matching engine / OMS / risk right under faults? | fault campaigns, PnL identity per event, parity hashes | correctness, not history |
| Would this surveillance rule fire on real flow before compliance ships it? | `itch_surveil` on any stored day | current-day rule, tested on a day |
| Is the simulator realistic enough to trust a strategy on? | `itch_realism`, LOB-Bench statistics | a trust decision |
| Can someone else train on this data? | `itch_lobster` export (LOBSTER format) | reusable dataset |

What it will **not** do, and should say so on the page: predict prices, make money, or stand in for a
live trading system (there is deliberately no order entry and a CI gate enforces that). The product is
a **measurement instrument and a test bench**, not a fund. A repo that claims to be both is the generic
one; a repo that claims the bench is the rare one.

The one thing that genuinely changes the tense is Phase D (§6): run the instrument on the most recently
published day and publish that page daily. Then the repo stops showing last year and starts showing
today.

---

## 3. Implemented this session (in the working tree, uncommitted)

`git status`: 10 modified, 6 new. `git diff --stat`: +170/−73 in modified files, 596 new lines.

### 3.1 Verified status per piece

**Status now: everything below builds and the whole suite is green** — 416/416 tests, the three
pinned demo totals unchanged, `check_cli.sh` clean (§3.3 and §5.1 record the run). The columns below
describe how each piece stood when this plan was first written.

| File | What it does | Compiled? | Tested? |
|---|---|---|---|
| `src/backtest/execution.hpp` (new, 69) | Schedules: linear (TWAP), POV, Almgren–Chriss closed form | **yes** (GCC 13, `-Wall -Wextra -Werror`, Release) | no |
| `strategies/execution.cpp` (new, 142) | Strategies `twap`, `pov`, `almgren_chriss` | **yes** | no |
| `src/engine/replay_exchange.hpp` | Market printed volume/notional counters (`traded_volume()`, `traded_notional()`) | **yes** | no |
| `src/backtest/backtest.hpp` | `View::market_volume/market_notional`, `Summary::arrival_mid/market_volume/market_notional`, window bookkeeping in `mark()` | **yes** | no |
| `src/backtest/report.hpp` | `ExecStats` + `exec_stats()`, six new `summary.csv` keys, execution cards in `report.html` | **yes** | no |
| `apps/itch_backtest.cpp` | Prints arrival/avg fill/IS/IS-vs-VWAP/participation; venue help text | **no** (include, §4) | no |
| `apps/backtest_cli.hpp` (new, 74) | `find_locate` + `configure` moved out of `itch_backtest.cpp`, shared | **yes** | no |
| `apps/itch_latency.cpp` (new, 205) | The latency ladder: one strategy × symbols × one-way latencies, parallel, TSV + HTML | **no** (includes, §4) | no |
| `tests/execution_test.cpp` (new, 91) | Pins AC to the JS model's numbers; TWAP/POV clamps; degenerate κ | **yes** | no |
| `tests/backtest_test.cpp` | 14 `View{}` aggregate inits extended with the two new fields | **yes** | no |
| `tests/CMakeLists.txt` | adds `execution_test.cpp` | n/a | — |
| `apps/CMakeLists.txt` | adds `itch_latency` target | n/a | — |
| `scripts/check_cli.sh` | `itch_latency` in the bad-argument sweep | n/a | no |
| `scripts/lobiq` | new `latency` and `exec` subcommands + help text | n/a | no |
| `studio/catalog.json` | the three new strategies with their keys | n/a | no (`Studio.EndToEnd` asserts it) |
| `Dockerfile.dev` (new, 15) | throwaway dev image I built to get a compiler on Windows | n/a | — |

Build history, for the record:

- Build 1/2: failed on `View{}` aggregate initialisers in tests (fixed) — my change, not pre-existing.
- **Build 3: full success, 45/45 targets, GCC 13 Release, `-Werror`.** That includes the whole
  execution feature and `tests/execution_test.cpp`.
- Build 4 (after moving `configure`/`find_locate` into `apps/backtest_cli.hpp` and adding
  `apps/itch_latency.cpp`): failed, 2 targets, include paths only. See §4.

`ctest` has **never** been run. No demo has been re-run. No studio test has been run. That is the
first thing to do next session.

### 3.2 Design notes worth keeping

- **Units.** Ticks (ITCH fixed point, 100/cent), lots, seconds. AC inputs: `sigma` ticks/√s, `eta`
  ticks·s/lot, `gamma` ticks/lot, `lambda` 1/(ticks·lot), `tau_s` slice seconds. Then
  `κτ = acosh(1 + λσ²τ²/(2η̃))`, `η̃ = η − γτ/2`, and `done(t) = 1 − sinh(κ(T−t))/sinh(κT)`.
  This is **the same closed form** as `studio/static/models.js:40`; the C++ test pins the JS
  numbers (`0.5218430147` at half the window for λ=1e-6, `0.6638136939` for λ=1e-5) so the two
  implementations cannot drift.
- **Numerics.** `done()` evaluates the sinh ratio through `exp(-a·f)` and `-expm1`, so
  `κT` in the hundreds neither overflows nor loses precision; `κT < 1e-9` returns TWAP; `η̃ ≤ 0`
  (permanent impact eating the convexity) returns TWAP.
- **POV without look-ahead.** The exchange counts *real printed* shares only (our virtual fills are
  excluded), so `rate × (V(t) − V(start))` is causal. `View` exposes it.
- **Implementation shortfall.** Arrival mid = first mid at or after `start_ns`; average fill =
  quantity-weighted over the run's fills; window VWAP = `market_notional / market_volume` over
  `[start_ns, end_ns]`; sign convention is one formula for both sides (`sgn = −1` when fills net
  short). Participation = our shares / printed shares, percent.
- **`lobiq exec`** sets `max_position=$qty` automatically, because the risk collar rejects a parent
  larger than the position limit; the raw `itch_backtest` route needs it passed by hand (documented
  in the usage text).
- **Latency ladder** applies the same one-way latency to market data and order entry (round trip =
  2×). It runs the ladder in one process on the thread pool, one replay per point, not one process
  per point.

---

### 3.3 Verification record (and the six defects it found)

**Environment.** Docker `lobiq-dev` (Ubuntu 24.04, GCC 13, Release preset, `-Werror`). The tree was
verified from a LF copy at `out/lfsrc`, because this Windows checkout has `core.autocrlf=true`: with
CRLF scripts, 9 tests fail on `bash\r` alone, and `data/sample/**/*.tsv` parses as malformed. Both are
checkout artifacts, not code — but note for anyone testing here: **never normalize the `.zst` files**
(doing so corrupts the bundled recording).

| Check | Result |
|---|---|
| Build | 28 steps, 0 errors, 0 warnings |
| `ctest` | **416/416 pass** (1 skipped: `PerfCounters` — no PMU in WSL/container) |
| Pinned demo totals | **5610.80 / 5500.90 / 8551.50 — unchanged** |
| `scripts/check_cli.sh` | clean, now including `itch_latency` |
| `lobiq exec ... qty=5000` | 438 fills, 0 rejects, `is_bps -86.84` |
| `lobiq latency ... --points 0,50` | runs, writes the HTML report |
| AC `lambda=0` vs `twap` | identical schedule **and** identical fills: 588 / 588, `is_bps -87.274` both |

**Finding for the docs (not a bug):** on the synthetic day the ladder is flat below ~250 µs, because
`gen_day` produces ~16 events/s — one event every 62 ms. A sub-millisecond ladder can only bend on a
real day (~36k events/s on S121025). The METHODS section must say which day a curve came from.

**Defects found by verifying, and fixed:**

1. **`scripts/lobiq` was syntactically broken** — a stray `;;` inside a `for` in the new `exec)`
   branch (`syntax error near unexpected token ';;'`) broke *every* subcommand: 9 studio tests failed,
   `test_catalog_from_the_tools` saw an empty tool list. Fixed, and `qty=` is now required rather than
   silently defaulting to 500.
2. **Last-slice hammering** — the schedule emitted a child on *every* decide call in the final slice
   (82,501 rejects on TWAP). Fixed in `strategies/execution.cpp`: `load()` shortens the slot when the
   parent needs more children than the window has slices, and `work()` places at most one child per
   slot, always.
3. **Kill-switch reject storm (latent)** — after the loss kill tripped, `flatten()` retried on every
   event and every order was rejected, so the storm above was really `killed`. Fixed in
   `backtest.hpp`: once the risk layer is killed, nothing is planned; `Summary::killed` and a console
   line state that the parent was stopped, not completed.
4. **Rejects were opaque** — `Risk::count()` existed but nothing surfaced it, which is why #3 took a
   detour to find. Added `Summary::rejects_by[6]` and a summary line
   `rejects_by\tkilled:.. position:.. size:.. collar:.. throttle:..`. This is what made "82,501 rejects"
   readable as one cause.
5. **`kill_loss` was not a key** — the $5,000 default always stopped a 20,000-share parent. Now a
   documented key (`kill_loss`, micro-dollars), and `lobiq exec`'s usage text says a big parent may
   need a wider one or the risk layer will stop it part way.
6. **`itch_latency` printed a meaningless headline** for a losing run ("half the edge gone at beyond
   the ladder") and passed temporaries' `c_str()`. It now says *"no edge to lose — read the is_bps
   curve"*, with the swept range named.

The lesson worth keeping: a green first compile is not verification. Three of the six were mine, two
were latent in existing code that only a directional parent could expose, and one (the kill-switch
storm) would have made the new feature look broken on exactly the days it matters.

---

## 4. The blocking error — resolved, with the record

`apps/` is **not** an include directory: the only include root is `src` (`CMakeLists.txt:31`).
Same-directory headers are included bare, e.g. `apps/checkpoint.cpp:18` has `#include "args.hpp"`.

Fixed:

1. `apps/itch_backtest.cpp`: `#include "apps/backtest_cli.hpp"` → `#include "backtest_cli.hpp"`.
2. `apps/itch_latency.cpp`: same for `args.hpp` and `backtest_cli.hpp`, plus the three standard
   headers it used without including: `<ranges>` (`std::views::split`), `<filesystem>`
   (`create_directories`), `<iterator>` (`std::size` on a C array).

**A root cause worth remembering:** the include fix was not the last error. Verification then found
five more defects, three of them mine, two of them latent bugs the new strategies exposed for the
first time (bolded in §3.3). That is why Phase A ends in a verified build, not in a green first
compile.

---

## 5. Remaining work, in order

### 5.1 Build and test — **done** (see §3.3 for the result record)

```bash
# from the repo root, Git Bash on Windows. PATH must contain Docker Desktop's bin dir,
# and MSYS_NO_PATHCONV=1 or Git Bash rewrites -w /work into C:/Program Files/Git/work.
export PATH="/c/Program Files/Docker/Docker/resources/bin:$PATH"
export MSYS_NO_PATHCONV=1

# the dev image already exists locally as lobiq-dev; recreate only if gone
docker build -f Dockerfile.dev -t lobiq-dev .          # ~6 min, vcpkg deps pinned to the repo's commit

docker run --rm -v "C:/GITHUB/yash-awasthi/LobIQ:/work" -w /work lobiq-dev bash -lc '
  cmake --preset release -DVCPKG_INSTALLED_DIR=/opt/vcpkg_installed &&
  cmake --build build/release -j"$(nproc)" &&
  ctest --test-dir build/release --output-on-failure -j"$(nproc)"'
```

Expected: 45+ targets build; the full suite plus the 5 new `Execution.*` tests pass; `Studio.StubTools`,
`Studio.EndToEnd` (catalog names match), `LobiqCli.SyntheticDay` pass.

### 5.2 Regression guard — **done, and it did not move**

The `View`/`Summary`/exchange changes are observational only, so the pinned demo totals had to be
unchanged, and they are: **5610.80 / 5500.90 / 8551.50** after every change in §3.3, re-checked after
the last one. If a future change moves any of them, the bug is in `mark()`/`execution_window()` (it
must not touch decisions) and that hunk goes back first.

```bash
docker run --rm -v "C:/GITHUB/yash-awasthi/LobIQ:/work" -w /work lobiq-dev bash -lc \
  'LOBIQ_BIN=build/release/apps scripts/demo/backtest.sh /tmp/out'
```

Must print `naive: total_usd 5610.80`, `imbalance: total_usd 5500.90`,
`sweep: best total_usd 8551.50`. If any differs, the bug is in `mark()`/`execution_window()` (it
must not touch decisions) — revert that hunk first.

Then record real numbers for the new feature (these are also the docs' evidence):

```bash
S=/tmp/qr && build/release/apps/gen_day 7 390 2>/dev/null | build/release/apps/ingest $S && build/release/apps/checkpoint $S

# execution: does the parent complete, and what does it cost? Add kill_loss for a large parent.
build/release/apps/itch_backtest $S QRSIM twap qty=20000 max_position=20000 kill_loss=20000000000
build/release/apps/itch_backtest $S QRSIM pov qty=20000 max_position=20000 pov=0.1 kill_loss=20000000000
build/release/apps/itch_backtest $S QRSIM almgren_chriss qty=20000 max_position=20000 lambda=0.01
build/release/apps/itch_backtest $S QRSIM almgren_chriss qty=20000 max_position=20000 lambda=0   # must equal twap's schedule

# the ladder, and the maker/taker pair on one axis
build/release/apps/itch_latency $S QRSIM naive --report /tmp/x/lat-naive
build/release/apps/itch_latency $S QRSIM twap qty=20000 max_position=20000 --report /tmp/x/lat-twap
```

Watch for: parent completion rate (fills ≈ qty), `is_bps` finite, `λ=0` AC ≡ TWAP, POV
participation ≈ 10%, and no `rejects` explosion (throttle/position/collar).

### 5.3 Docs (needed before this can be called finished)

| File | Change |
|---|---|
| `docs/METHODS.md` | New `## Optimal execution on the replayed book` (TWAP/POV/AC schedules, units, `κτ` formula, why λ=0 is TWAP) and `## Implementation shortfall and the latency ladder` (arrival mid, avg fill, window VWAP, participation, the ladder's one-way latency, what it can and cannot show). Put them after `## Market making` (line ~226) and next to `## Backtest fill model` (line ~252). Update `## Models` to cross-reference the C++ implementation of AC. |
| `docs/STRATEGIES.md` | New `### Optimal execution` after the fitted-model paragraph (line ~157): keys for the three strategies, the `lobiq exec` shortcut, an IS table, and why the risk keys are needed. |
| `README.md` | `## Use it` (line 117) gets `lobiq exec` and `lobiq latency`; `## Execution quality` (line 781) gains the "we can also execute" paragraph; the six-part list (line 7) gains a clause only if it stays one line. |
| `docs/APPLICATIONS.md` | New row: execution/TCA desks → `twap`/`pov`/`almgren_chriss`, `lobiq exec`, IS in bp. |
| `CHANGELOG.md` | New `## v1.8 (date)` at the top: the three strategies, the market-volume plumbing, IS reporting, the ladder, tests. Keep the existing voice: what changed, what did not (hot paths untouched, demo totals unchanged). |
| `STATUS.md` | New verification entry **only after §5.1–5.2 pass**, with the actual test count and the measured IS/ladder numbers. |
| `docs/STUDIO.md` | Only if the ladder tab (§5.4) lands. |

### 5.4 Wire it into the product surface (optional but cheap)

- `tests/lobiq_cli.sh`: add
  `"$lobiq" exec 2025-01-01 QRSIM qty=2000 | grep '^is_bps'` and
  `"$lobiq" latency 2025-01-01 QRSIM naive --points 0,100 | grep 'one_way_us'`.
- `scripts/demo/`: a `latency.sh` that writes `out/latency/index.html`; call it from
  `scripts/demo/all.sh` (which only runs when python3 exists for the snapshot part) and add
  `out/latency/index.html` to the file list in `.github/workflows/image.yml:35`. **Do not pin new
  numbers there** until §5.2 is green.
- Studio tab (bigger): `studio/server.py` needs `PATTERNS["points"]`, a `lobiq_args` branch
  (`kind == "latency"` → `["latency", day, symbols, strategy, *params, "--points", points]`), a
  form in `studio/static/index.html` (clone the Backtest form), wiring in `studio/static/app.js`,
  a `test_studio.py` case, and a snapshot entry so the published page shows the chart. Only do this
  if the ladder survives §6's honesty test.

### 5.5 Housekeeping

- **Delete `Dockerfile.dev`** before committing, or keep it and mention it in §5.1 — `.devcontainer/
  devcontainer.json` already builds the `build` target of the main `Dockerfile`, so it is redundant.
- `build/` is gitignored (`build/`, `out/`): nothing large will be staged.
- Commit in three commits: (1) `execution.hpp` + strategies + tests, (2) the market-volume/IS
  plumbing + report, (3) the ladder app + CLI + docs. Each one builds on its own.

---

## 6. The spine: three additive phases (no feature is removed)

Constraint from the owner: **low-level + quant, keep every feature.** So the fix is not amputation but
a spine — three additions that make twelve tools read as one engine, and that answer "it works on the
past, so what is it for?" by turning measurements into a decision and into a present-tense artifact.

### 6.0 What already exists, so this is smaller than it looks

Deeper dive result — most of the low-level machinery is already here:

| Already built | Where | What the gate still needs |
|---|---|---|
| Hardware counters for 6 events, hybrid-aware (opens `cpu_core` + `cpu_atom` and sums) | `src/core/perf_counters.hpp`, tested in `tests/timing_test.cpp` | nothing |
| **Deterministic instruction-count gate**, base vs head worktree, ±3%, in its own CI job | `scripts/perf_gate.sh`, `ci.yml` `perf-gate` | 3 workloads → ~10 |
| Deterministic *correctness* digests (`BBO hash` per symbol, `decision_hash` on the paper path) | `apps/book_replay.cpp:1`, `scripts/check_parity.sh` | reuse as the gate's hash column |
| Wall-clock tables with turbo/thermal control, pinned CPUs, published Markdown | `scripts/bench_max.sh` → `docs/results/max-performance.md` | one table instead of four |
| Machine-state document (H1–H13, W8) | `docs/exec/HW.md` | cite it from the gate |
| Nine dedicated microbenchmarks | `bench/` (`lobiq_bench`, `book_study`, `jitter`, `wake_bench`) | not in scope |

Two facts from `docs/exec/HW.md` decide the design and must not be papered over:

- **W8: no hardware PMU under WSL** (paranoid 2, no `/sys/devices/cpu`), and a Docker container has no
  `CAP_PERFMON` by default. So `perf stat` cannot be the source of the published table on this machine.
- **`valgrind --tool=cachegrind` works everywhere and is deterministic to ~0.002%**, which is exactly
  why `perf_gate.sh` uses it for the CI gate.

Therefore the gate is **two columns with different guarantees**, and the README must say which is which:

| Column | Source | Guarantee |
|---|---|---|
| instr/event, IPC-ish ratios | cachegrind | machine-independent, **value-gated in CI** |
| ns/msg, p50/p99, LLC misses | hardware counters, `taskset -c 4`, turbo off | reference box only (HW.md H1–H12), published, not CI-gated |
| BBO hash / decision hash | the tool's own digest | exact equality in CI |

### Phase B — `lobiq gate` (highest value; 5–7 h, 1 new script, 0 C++ changes)

**Design.** Extend the existing gate rather than invent one:

1. `scripts/perf_gate.sh`: `work` matrix 3 → 8–10 rows, keeping its ±3% instruction rule and its
   base-vs-head worktree in the `perf-gate` CI job. Bounded inputs only (synthetic `gen_day 7 390`,
   the bundled 20-minute Polymarket sample), so the job stays inside its 60-minute timeout.
2. `scripts/bench_gate.sh` (**new**, ~120 lines of bash, no C++): runs one fixed matrix on the
   reference box and prints the Markdown table; `--write` writes `docs/results/gate.md` +
   `docs/results/gate.json`, `--check` diffs the JSON with tolerances and exits non-zero on drift.
3. `scripts/lobiq gate [--check]` — thin wrapper, like `lobiq replay`.
4. `docs/results/gate.md` — the published table with its machine block; `docs/results/gate.json` — the
   baseline, one record per row `{tool, workload, instr_per_event, hash, divisor_cmd, commit, preset}`.

Proposed matrix (divisor = the message/event count each tool already prints, so instr/event is real):

| row | workload | hash |
|---|---|---|
| `book_replay` tick | synthetic day, `THREADS=1` | BBO hash |
| `book_replay` map | same store, map mode | BBO hash |
| `ingest` | `gen_day 7 390` piped in | — |
| `itch_backtest` decide path | `twap qty=20000`, 1 symbol | — |
| `itch_backtest` avellaneda | `AS`, 1 symbol | — |
| `itch_mlofi` | 5 symbols | — |
| `itch_hawkes` fit | 5 symbols | — |
| `itch_surveil` | 25 symbols | — |
| `itch_bestex` | 25 symbols | — |
| `pm_live --replay` | bundled 20-min recording | `decision_hash` |

The table shape (published, with the machine block above it):

```
tool            workload          instr/event   nx  IPC   LLC/1k   br-miss/1k   ns/msg*  hash
book_replay     tick              62.3        1.00  2.34    1.7        0.9         4.1     a91f3c
pm_live         replay           141.0       1.00  1.95    4.2        1.4       183     7d2b90
* reference box only: i7-13650HX, turbo off, CPU 4 pinned, kernel 6.8, commit 9370a04
```

**Acceptance.** `bench_gate.sh --write` produces the table in < 15 min; `--check` passes on an
unchanged tree and fails when any instr/event moves > 3%; `perf_gate.sh` still passes; the CI
`perf-gate` job stays under its timeout; the table renders in `docs/results/gate.md` with the machine
block; README's *Tests* section gains three lines and a link.

**Risks.** cachegrind cost on the busier rows (cap them: 1 symbol for backtests, 5 for fits); do not
put ns/msg on the front page without the machine block; keep `perf_gate.sh`'s determinism rule as the
only CI gate on values.

### Phase C — `lobiq budget`: make the measurements decide (3–4 h)

**Design.** No new binary and no second replay: extend `apps/itch_latency.cpp` (which already sweeps
the ladder) with a decision mode, and put the math in a pure, unit-tested header.

- `src/backtest/budget.hpp` (**new**, ~40 lines, allocation-free):
  - `double crossing(span x, span y, double level)` — piecewise-linear first crossing, `NaN` when the
    curve never crosses inside the swept range (reported as "no breakeven in 0..2500 us", not as a
    fake number).
  - `ptrdiff_t largest_under(span x, span y, double limit)` — the largest size/latency that stays
    under a cost limit, `-1` when none.
- `apps/itch_latency.cpp` gains `--budget`, `--fees MICRODOLLARS_PER_SHARE` (the repo's native unit —
  the same scale as the demo's `taker_fee=3000`, i.e. $0.003/share; the report converts to bp, so no
  invented unit), `--target-bp BP` (default 5), `--sizes 5000,10000,20000` (optional sweep).
- Output contract, TSV first so `tests/lobiq_cli.sh` can grep it, then a human block:

```
budget	maker	edge_usd_per_hour	18.4
budget	maker	breakeven_us	137
budget	taker	is_bps	4.6
budget	taker	largest_size_under_target	14000
```

```
budget · INTC · 2025-12-10 · fee 3.0 bp round turn · 390 min
  maker (avellaneda_stoikov): +$18/hour at 0 us, breakeven 137 us, +$9/hour at 137 us
  taker (twap, 20,000 sh):    arrival 41.20, 4.6 bp at 0 us, 9.1 bp at 250 us, under 5 bp to 180 us
```

- Tests: `tests/budget_test.cpp` (crossing inside/outside/exactly on a knot, `largest_under`, empty
  span, NaN input) + one grep in `tests/lobiq_cli.sh`.
- Docs: METHODS's "The latency ladder" gains "From a ladder to a budget" (the two interpolations and
  why `NaN` is the honest answer); STRATEGIES cross-references the execution keys; README `Use it`
  gains the one-liner; APPLICATIONS gains the "should we pay for colocation" row.

### Phase D — `lobiq today`: present tense (5–7 h)

**Design.** A day resolver + the existing report bundle, no new C++.

1. `scripts/daily.sh` (**new**): candidate day = `date -u -d 'TZ="America/New_York" 09:00 yesterday'`,
   then probe `curl -sfI "$LOBIQ_BASE/S$(mmddyy)-v50.txt.gz"` backwards up to 7 days and take the
   newest 200 (Nasdaq publishes with a lag and some days are simply absent). If the store is missing,
   call `scripts/ingest_day.sh` (aria2c, 16 connections — the server throttles one connection to
   ~220 KB/s).
2. Report bundle for that day: `book_replay` (rate + invariants), `itch_bestex` (Rule 605 numbers),
   `itch_surveil` (hits with evidence), `itch_mlofi` (top 25), `itch_book` for 3 names, one
   `itch_backtest` `twap qty=` run for shortfall, and the `book_replay` gate row.
3. Writes `$reports/today-<date>/{index.html,summary.csv,log.txt}` with `report::page` + a machine
   block and a blunt note on what the day cannot show.
4. `scripts/lobiq`: `today)` branch → `daily.sh`.
5. Optional: `.github/workflows/daily.yml`, `workflow_dispatch` first, then `schedule: cron '0 13 * * *'`
   (09:00 ET), caching `~/data` in an Actions cache, uploading the page as an artifact. Reuse
   `image.yml`'s Pages mechanics; do not invent a second publishing path.

**Honest caveats to print in the page, not bury:** ITCH filename/version drift (`-v50` is hardcoded
across `scripts/lobiq` and `store-*`), 1.5–10 GB per day, cache and runner disk limits, and the fact
that a store built today is one day of one venue.

### 6.5 On the ladder itself (already built, §3): keep it honest

The ladder is an instrument, not a headline. I claimed earlier there would be a "cliff"; the repo's own
data does not support it: `docs/results/maker-walkforward.md:169` has the maker flat-to-noisy from
0 → 5 ms, and `docs/results/leader-walkforward.md:75` shows a maker *improving* with latency through
the inventory path. Publish both curves (maker total, taker shortfall) and say which one bends. Phase C
is where the honest version still pays for itself.

### Optional Phase E — the verified-claims ledger (4 h)

`docs/FINDINGS.md` + `findings.json`: `{claim, command, value, tolerance}`, re-run by
`scripts/findings.py --check` in CI. This is the natural home for Phase B's table, so it comes after
it, never instead of it.

Rejected: removing tools or docs (owner's constraint; breadth is the resume value); WASM replay in the
browser (emsdk + a data story, ~a week); GitHub Actions as an on-demand backtest service (infra, not
engineering).

---

## 7. Verification checklist

**Steps 1–10 below are done** — results in §3.3. What remains of Phase A is step 11 (docs), then
Phase B (§6). The steps are kept so they can be re-run after any later change.

Copy-paste, in order. Each line states what to look at.

1. `git diff --stat` — expect 10 modified, 6 new; `Dockerfile.dev` still there.
2. Fix §4's three includes.
3. Docker build + `ctest` (§5.1) — expect all green, including the 5 `Execution.*` tests.
4. `scripts/demo/backtest.sh` — expect exactly `5610.80 / 5500.90 / 8551.50`.
5. `itch_backtest ... twap qty=20000 max_position=20000` — expect fills ≈ 20000, finite `is_bps`,
   `participation_pct` ≈ our shares / printed shares, no reject storm.
6. `almgren_chriss lambda=0` — must match `twap`'s fill count and IS closely (same schedule; fills
   can differ slightly through the queue, so compare schedule completion, not cents).
7. `pov pov=0.1` — expect participation ≈ 10% (it is throttled by slice cadence, so "≈" is 8–12%).
8. `itch_latency ... naive` and `... twap` — expect a monotone-ish IS curve for TWAP and a noisy
   total curve for naive; record both honestly.
9. `python3 studio/test_studio.py build/release/apps` — expect the catalog test to pass with the
   three new names.
10. `scripts/check_cli.sh build/release/apps` — expect `cli: all apps refuse bad arguments`
    (this now includes `itch_latency`).
11. Only then: docs (§5.3), CHANGELOG, STATUS with the real numbers.

### 7.1 Acceptance for the spine phases (§6)

Phase B (gate):

```bash
scripts/bench_gate.sh --write      # < 15 min, writes docs/results/gate.md + gate.json
scripts/bench_gate.sh --check      # exit 0 on an unchanged tree
scripts/perf_gate.sh <base> <head> # still exit 0, now over the wider matrix
```

Pass: every row has a divisor-backed instr/event, the hash column matches, the machine block is
printed, and a deliberate one-line regression in a hot path (e.g. add a bounds-checked `at()` in the
book update) makes `--check` fail while the tree is otherwise green.

Phase C (budget):

```bash
build/release/apps/itch_latency $S QRSIM twap qty=20000 max_position=20000 --budget --fees 3000
  | grep '^budget'
ctest --test-dir build/release -R Budget
```

Pass: the four `budget` TSV lines appear, `breakeven_us` is either a number inside the swept range or
the literal "none in range" (never a fabricated value), and `largest_size_under_target` moves down
when `--target-bp` is tightened.

Phase D (today):

```bash
scripts/daily.sh --dry-run     # resolves and prints the day without downloading
scripts/daily.sh               # end to end on a real published day
```

Pass: the page exists with the day in its title and in the file name, `summary.csv` has one row per
section, and a missing/unpublished day produces a clear error rather than an empty report.

---

## 8. Risks and do-not-do

- **Do not** claim a latency cliff or a "halves at X µs" headline from one synthetic day. The repo's
  own real-day tables contradict it.
- **Do not** add the studio tab before the numbers exist; the snapshot would publish a chart nobody
  validated.
- **Do not** let the ladder change `itch_backtest`'s default behaviour: the ladder sets
  `market_data_ns`/`order_entry_ns` only through `Params`, and the demo totals are the guard.
- **Do not** bump `docs/ROADMAP.md` "Nothing is open" until the docs in §5.3 are written.
- The `-Werror` build is unforgiving about aggregate initialisers: any new `View{}` in tests needs the
  two trailing zeros (14 call sites patched already).

---

## 9. Decisions I need from you

1. **Phase order:** A (land the execution work) → B (gate) → C (budget) → D (today)? B first after A
   is my recommendation; C and D are independent of each other.
2. **The ns/msg column:** do you still have the bare-metal Linux box from `docs/exec/HW.md` (turbo off,
   pinned CPU)? If not, the published gate ships with `instr/event` (cachegrind, CI-checked) plus your
   laptop's numbers clearly labelled, and no ns/msg claims for tools you have not measured.
3. **`--fees` units:** native micro-dollars per share (same scale as the demo's `taker_fee=3000`),
   with the report converting to bp — or a bp input? I recommend native units, no conversion at the
   CLI.
4. **`lobiq today` publishing:** artifact only, or also a GitHub Pages path like `image.yml`? Pages is
   the difference between "a stranger can open it" and "a stranger cannot".
5. **`Dockerfile.dev`:** keep it as the documented no-WSL build, or delete it?
6. **Version:** a `v1.8` CHANGELOG entry for the execution work, or fold into v1.7.1?

## 10. Effort

| Phase | Hours | New files | Modified | Risk |
|---|---|---|---|---|
| A land execution | 2–4 | 0 | docs only | the 3 include lines; demo totals must not move |
| B gate | 5–7 | 2 (`bench_gate.sh`, `gate.md/json`) | `perf_gate.sh`, `ci.yml`, `scripts/lobiq`, `docs/results/`, README | cachegrind runtime; no PMU in WSL/container |
| C budget | 3–4 | 2 (`budget.hpp`, `budget_test.cpp`) | `itch_latency.cpp`, `tests/CMakeLists.txt`, `scripts/lobiq`, docs | the interpolation must report "none in range", not a fake |
| D today | 5–7 | 1–2 (`daily.sh`, optional `daily.yml`) | `scripts/lobiq`, workflows, docs | Nasdaq drift, 1.5–10 GB/day, runner disk |
| E ledger | 4 | 2 | docs | none if B has landed |

Total for A–D: **15–22 hours**, no feature removed, every existing test still meaningful.
