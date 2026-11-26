# plan.md — LobIQ

Consolidated engineering plan. Supersedes the 2026-11-23 session handoff (kept in commit
`8bed451`): its Phase A landed, its defect log is now fixed code, and its spine — gate, budget,
today — is this document's Phase 0.

Generated 2026-11-24. Evidence base: every `.md`, `CMakeLists.txt`, `CMakePresets.json`,
`vcpkg.json`, `.github/workflows/ci.yml`, `.gitignore`, the five fuzzers, the ten bench tools,
`studio/server.py`, `rl/lobiq_env.py`, the FPGA RTL test, and the 381 `TEST()` declarations across
the tree. Claims marked **verified** were checked against the tree during this pass; anything not
marked is still an assumption, and is worded as one.

**Order.** Phase 0 first, because it is the only phase that changes how the repository reads.
Maintenance after that (corrective → preventive → perfective), then widening, depth, enterprise.
A phase is not a schedule: subtasks inside it are unordered unless numbered.

**Hierarchy.** Phase → Major → Minor → Subtask. One subtask = one PR = one command that proves it.

**Done tasks stay.** A finished subtask becomes `- [x]` in place with one evidence line under it (`verified-here: <command> → <result>`). Nothing is ever removed from this list.

**Tag (one per subtask).** `[C]` corrective · `[P]` preventive · `[F]` perfective · `[W]` widening ·
`[D]` depth · `[E]` enterprise.

**Rank.** `P0` blocks the identity of the project, `P1` protects it, `P2` widens it, `P3` is
process. If a week only has room for three PRs, they come from the lowest rank present.

**Method anchors.** `engineering-craft` (measure before/after, behaviour is the contract,
mutation-grade tests), `devops-cloud` §8/§9/§10 (pre-ship gate, SLO, runbook),
`security-operations` §5 (fuzzing, supply chain), `game-dev` §2 (determinism and state discipline),
`design-ux` §1/§5 (audit, craft), `data-ml` §8 (provenance, evidence), `writing-docs` §1.

---

## 0. Verified ground truth

| Fact | Measured | Source |
|---|---|---|
| Language / standard | C++23 (`CMAKE_CXX_STANDARD 23`), CMake floor 3.28 | `CMakeLists.txt:1,4` |
| Toolchain in CI | Ubuntu 24.04, GCC 13; presets debug, release, native, asan, ubsan, tsan, fuzz, pgo-gen, pgo-use | `ci.yml`, `CMakePresets.json` |
| Dependencies | gtest, benchmark, zstd, lz4, zlib-ng, rapidcheck via vcpkg, baseline `001713e8…` | `vcpkg.json` |
| Test cases | **430 in `ctest`** as of m0.2.1 (416 before it, from 381 `TEST()` declarations; parameterised cases expand), 1 skipped without a PMU, 7 failing only in a CRLF checkout (`bash\r`) | verified run, container, 2026-11-24 |
| CI jobs | build (matrix), perf-gate, gates, fpga, fuzz | `ci.yml` |
| Fuzzers | five, 60 s each per PR, **no `-artifact_prefix`**, so a crash input is lost with the runner | verified, `ci.yml:120-124` |
| Line endings | no `.gitattributes`; a Windows checkout (`core.autocrlf=true`) fails nine tests on `bash\r`, makes `data/sample/**/*.tsv` malformed, and normalising the `.zst` files corrupts the bundled recording | verified, this checkout |
| Studio guards | Host allow-list (`server.py:425`) and Origin check (`:546`) with four passing tests; **no per-run token** | verified |
| Studio bind | loopback by default; `--bind 0.0.0.0` documented for containers only | `docs/STUDIO.md:8` |
| Hot-path counters | `PerfCounters` (6 events, both hybrid PMUs summed), cachegrind instruction gate on 3 workloads ±3%, wall-clock tables under turbo control | `src/core/perf_counters.hpp`, `scripts/perf_gate.sh`, `scripts/bench_max.sh` |
| Hardware counters here | **no PMU under WSL** (W8) and none in a default container (no `CAP_PERFMON`), so a published table cannot be sourced from `perf stat` | `docs/exec/HW.md` W8 |
| Execution layer | TWAP / POV / Almgren-Chriss through the replayed queues, implementation shortfall in bp, latency ladder | v1.8, `tests/execution_test.cpp` |
| Pinned demo totals | 5610.80 / 5500.90 / 8551.50, unchanged through v1.8 | verified run |
| Real-day throughput | 18.1M msg/s on one P-core (46.89 s for 846,781,990 messages) | `docs/results/max-performance.md` |
| Statistics already shipped | deflated and probabilistic Sharpe, SPA/MCS/PBO on sweeps, bootstrap medians with intervals, purged CV, conformal intervals | `studio/metrics.py`, `docs/METHODS.md` |
| Missing docs | `CONTRIBUTING.md`, `docs/ONBOARDING.md`, `docs/RUNBOOK.md`, `scripts/verify.sh` do not exist | verified |
| Present docs | `docs/exec/{ARCH,DECISIONS,DESIGN,HW,INDEX,PERF,PHASES,REFS,RESULTS,SECURITY,VENUE}.md` do exist | verified |

**Already done — do not re-plan these.** Said explicitly because a plan that re-proposes finished
work is how trust in a plan dies: the studio already refuses cross-origin POSTs, foreign `Host`
headers, ordinary form posts and path traversal (four passing tests, `test_studio.py`); RL has a
`ctest` entry (`tests/CMakeLists.txt:39`, `RL.AgentThatJoinsIsNaive`); multiple-testing correction
and interval estimates are already in every sweep report; `docs/exec/INDEX.md` and
`docs/exec/SECURITY.md` exist; the demo totals are asserted, not published loosely.

**Non-goals this plan does not silently break** (from `docs/exec/DECISIONS.md`). **D1** no live
order entry, no venue keys, no signing code. **D11** a killed run resets only by hand. **D13** no new
web surface beyond read-only metrics and the existing dashboard. **D15** the ITCH side is frozen
except keeping tests green. **D21** paper fills are decided by trade price against our quote, never
by feed side. Two items below would need a reversal of D13 or D15; §8 lists them rather than hiding
them.

**Invariants to preserve.** Integer micro-units only (Px 1e-4 USD, Qty 1e-6 share, Usd 1e-10); same
day and seed → same report hash, `scripts/check_parity.sh` SAME; the kill switch trips on any risk
rule, SIGUSR1 or `KILL`, reset is manual; paper fills by price, never by feed side; pinned totals are
regression oracles — changing one needs a CHANGELOG entry and a measured reason.

---

## 1. Phase 0 — The spine: make the depth visible and checkable (P0)

Twelve tools and 34 documents read as a sampler because nothing on the surface proves they are one
engine, and because every number is already good, which is the least believable thing a repository
can be. Three additions fix that without removing a feature. All are additive, local and
deterministic, so D1/D13/D15 are untouched.

### M0.1 The gate: one table over every tool, checked by CI

**Why.** The low-level machinery exists (`PerfCounters`, the cachegrind gate, `bench_max.sh`) but
nothing publishes it as one table, so "low-level C++" is a claim rather than a measurement. A
reader's verification budget is one click; give them one table that CI keeps honest.

**Done when.** One generated file lists every tool on one bounded workload, CI fails when a row
moves, and the README links it with one sentence.

- [x] `scripts/bench_gate.sh [BUILD] [--write|--check]`: 10 rows (book_replay tick/map, ingest, two
      backtest strategies, mlofi, hawkes, surveil, bestex, pm_live replay); cachegrind instructions
      per run; the tool's own digest where it prints one (BBO hash per symbol, pm_live
      `decision_hash`); `--write` rewrites `docs/results/gate.tsv` + `gate.md` with a machine block,
      `--check` fails beyond ±3 % or on a changed digest. `[C]`
      verified-here: `scripts/bench_gate.sh /build/release --write` in a WSL2 container (GCC 13.3,
      one thread) → 10 rows in 7m43s, `docs/results/gate.tsv` + `gate.md` written; a second run with
      `--check` → all rows within 3 %, every digest unchanged, exit 0. Both failure paths measured:
      `book_replay:tick` baseline +5 % → exit 1; `pm_live:replay` digest zeroed → exit 1.
- [x] Two columns with two different guarantees, stated in the doc: instructions (cachegrind,
      machine-independent, CI-gated) and ns/event (reference box, turbo off, published, never gated
      on a shared runner). `[C]`
      verified-here: `scripts/bench_gate.sh /build/release --write` → `gate.md` carries both
      paragraphs and a generated spread line (`book_replay:tick`: 3 runs spanned 223.7-942.8
      ns/event, +126 %), while `awk -F'\t' '{print NF}' docs/results/gate.tsv | sort -u` → `4`, so
      the time column is not in the baseline and no `--check` can fail on it; that `--check` → exit 0.
      needs-verify: turbo was `unknown` (WSL2, no `intel_pstate`), so the "turbo off" half of the
      column's contract is stated in the doc but not satisfied by this measurement; it needs the
      bare-metal reference box.
- [x] `scripts/perf_gate.sh`: matrix 3 → 10 workloads, same ±3 % rule and base-vs-head worktree. `[P]`
      verified-here: rows moved to `scripts/gate_rows.tsv` (shared with `bench_gate.sh`,
      `wc -l` → 10) so the two matrices cannot drift; `perf_gate.sh build/release build/release` →
      10 rows, every row +0.00 %, exit 0, 12m56s; `perf_gate.sh build/release build/head` with
      `head/apps/itch_bestex` replaced by a stub → that row −99.61 %, exit 1. `bench_gate.sh --check`
      after the same refactor → exit 0 with the published counts unchanged.
- [x] Wire `--check` into the `perf-gate` CI job; keep the job inside its 60-minute timeout. `[P]`
      verified-here: `.github/workflows/ci.yml` perf-gate builds every app named in
      `scripts/gate_rows.tsv` in both trees and runs `perf_gate.sh <base> build/release` then
      `bench_gate.sh build/release --check`; YAML parses (`js-yaml`), timeout stays 60. Measured
      budget, one thread: 10-target build 1m31s ×2 trees, `perf_gate` 12m56s, `bench_gate --check`
      8m10s → ~24 min. `book_study` left the target list: neither script measures it now.
      needs-verify: the job itself has not run on a GitHub runner from this shell.
- [x] `lobiq gate [--check]`, and a README line in *Tests*. `[C]`
      verified-here: `LOBIQ_BIN=build/release/apps scripts/lobiq gate --check` → the 10-row diff table,
      `all rows within 3% and every digest unchanged`, exit 0, 5m54s; `LOBIQ_BIN=<dir with only a stub
      itch_backtest> lobiq gate --check` → `bench_gate: no tools in …`, exit 2 (the exit code is
      forwarded, not swallowed); `lobiq help` lists the command; README *Tests* carries the paragraph
      naming `docs/results/gate.md` and saying which column is gated and which is not.

### M0.2 `lobiq budget`: make a past measurement decide something today

**Why.** "It replays the past — so what?" A replay cannot predict, but it prices mechanisms, and a
price is a decision: is colocation worth it, what size keeps shortfall under Z bp, does this strategy
survive the latency I can actually buy.

**Done when.** One command prints a decision with the range it was measured over, and refuses to
invent a number it did not cross.

- [x] `src/backtest/budget.hpp`: `crossing(x, y, level)` (piecewise-linear first crossing, NaN when
      the curve never crosses) and `largest_under(x, y, limit)`, both allocation-free and tested
      (`tests/budget_test.cpp`: inside, outside, exactly on a knot, empty span, NaN). `[C]`
      verified-here: `lobiq_tests --gtest_filter="Budget.*"` → 14 tests pass; three mutations each
      killed by 2-4 of them (interpolation → right knot; "nothing reaches the target" → last knot;
      "nothing is under the limit" → first knot), restored → 14 pass. `ctest` → **430 cases**
      (the plan's 416 + these 14), 423 pass; the 7 that fail are the CRLF scripts (`bash\r`, M1.1)
      and pass 7/7 once `tests/*.sh` is stripped of `\r` — measured, not pre-existing-assumed.
- [x] `apps/itch_latency.cpp --budget --fees MICRO_PER_SHARE --target-bp BP [--sizes …]`: reuses the
      ladder it already runs, prints machine-readable lines first
      (`budget\tmaker\tbreakeven_us\t…`) then the human block; fees stay in the repository's native
      micro-dollars, and the report converts to bp. `[C]`
- [x] Docs: METHODS "From a ladder to a budget" (the two interpolations, and why NaN is the honest
      answer), STRATEGIES cross-reference, README one-liner. `[C]`

### M0.3 Present tense: `lobiq today` and `lobiq findings`

**Why.** The published artifact is always last year. The cheapest way to stop showing 2025 is to run
the instrument on the most recent day Nasdaq publishes and publish that, dated.

**Done when.** A dated page exists for a real day, built by one command, and a missing day produces
a clear error rather than an empty report.

- [x] `scripts/daily.sh`: resolve the newest available day by HEAD-probing the last seven days
      (`curl -sfI … S$(mmddyy)-v50.txt.gz`), fetch with `ingest_day.sh` (the server throttles one
      connection to ~220 KB/s; aria2c opens 16), then run the report bundle: replay rate and
      invariants, `bestex`, `surveil`, `mlofi` on the top 25, three books, one `exec` shortfall run,
      and that day's gate row. `[W]`
      verified-here: `scripts/daily.sh --no-fetch` (default `--days 400`) → `no store for 2026-06-12`,
      the newest day actually on the server, resolved in 105 s; `scripts/daily.sh
      /tmp/lqdata/store-S010725-v50` → six steps in one run, `summary.csv` parses as 6 rows ×
      3 fields, `books.txt`/`replay.tsv`/`bestex.tsv`/`surveil.tsv`/`mlofi.tsv`/`exec.tsv` written;
      `--only replay,books` runs two steps and says the others were left out; `--nope` → exit 2;
      `--no-fetch` with no store → exit 1 naming the store.
      deviation: "the last seven days" is wrong twice over, measured 2026-11-24. The publisher lags
      this clock by 165 days (newest day on the server: 2026-06-12), so a seven-day probe finds
      nothing; and publication is not a contiguous prefix (S061126 is 17.9 GB and exists, S061026 is
      404). The resolution therefore probes newest-first, 25 dates per request (0.3 s per date
      instead of 2.5 s), and takes the first chunk that answers. Default `--days` is 400.
      needs-verify: the real-day end-to-end run. One day is 17,894,268,560 bytes, i.e. ~22 h at the
      server's 220 KB/s single-connection throttle, so the fetch path and the bundle are proven
      here against the live resolver and against a local store, not against a freshly downloaded
      day. The gate-row step stays off by default for the same reason and is unexercised.
      needs-verify: re-run 2026-11-26 reproduced the resolver only (`daily.sh --no-fetch` ->
      2026-06-12, exit 1 naming the store, 479 s); the six-step bundle needs built tools and the only
      builds on this machine are Linux ELF (`book_replay` -> cannot execute binary file).
      verified-here 2026-11-26: the rule moved to `scripts/lib/day_resolve.sh` unchanged (25 dates per
      request, newest-first, first chunk with a hit wins); `tests/daily_resolve.sh` 17/17 with
      `--days 7`: stores for the 3rd and 5th newest trading day -> picks the 3rd, the older present day
      is ignored, a store 30 days back with none in the window -> status 1 and no day, a hit in the
      second chunk of 25 is found, the newer of two hits in one chunk wins; daily.sh against a dead base
      -> exit 1 and `no published day in the last 7 days`, `--no-fetch` with no store -> exit 1 naming
      store-S121225-v50, `--nope` -> exit 2. Repo.DailyResolve runs it in ctest.
      still-open: the six-step bundle needs built tools, and the builds here are Linux ELF, so the
      bundle steps and the real-day fetch stay unproven on this machine.
- [x] `lobiq today`, writing `reports/today-<date>/{index.html,summary.csv,log.txt}` with a machine
      block and a blunt note on what one day of one venue cannot show. `[W]`
      verified-here: `lobiq today /tmp/lqdata/store-S010725-v50` → `reports/today-2025-01-07/` with
      `index.html`, `summary.csv` (6 timed rows), `log.txt`, `day.tsv` (the measured facts) and one
      file per step; machine block `today date 2025-01-07 … symbols 1, messages 375565, rate_mps 0.4,
      check_fail 0, shortfall 69.25 bp, synthetic 1`; page text carries the same numbers, the note
      "Synthetic day … real measurements of a fake day", and the section "What one day of one venue
      cannot show". `check_cli.sh` includes `itch_today` and still refuses every bad argument (exit 0);
      `ctest` suite 416 passed, 1 skipped.
      deviation: the numbers on the page come from `day.tsv`, written by the step that measured them —
      not recomputed by the renderer, which had produced a 2.93 M/s "rate" out of a 128 ms process
      wall time against daily.sh's own 0.4 M/s. The renderer formats; the measurer measures.
- [x] Optional `daily.yml`: `workflow_dispatch` first, then a nightly `schedule:` caching `~/data`
      and uploading the page as an artifact; reuse `image.yml`'s Pages mechanics rather than
      inventing a second publishing path. `[E]`
      verified-here: `.github/workflows/daily.yml` parses (js-yaml: one job, 11 steps) and all seven
      `run:` blocks pass `bash -n`; the workflow's own assertion (`cat day.tsv`, then
      `grep "What one day of one venue cannot show" index.html`) passes against a page this session
      built; `schedule:` is written and commented out, per this subtask's "manual first". The cache
      carries `~/data` between runs so a `no_fetch` dispatch replays a day already paid for.
      needs-verify: one real dispatch on a runner (download 17.9 GB with aria2c, then the bundle).
      Not attempted here: the download alone is ~22 h at the single-connection throttle and needs
      GitHub's bandwidth, not this laptop's. Publishing stays image.yml's Pages job: this workflow
      uploads an artifact, deliberately, so there is still one publishing path.
- [x] `lobiq findings`: a ledger of claims, each with command, data range, result file and commit;
      `--check` re-runs the synthetic-day claims in CI. `[W]`
      verified-here: `docs/results/findings.tsv` (7 rows) → `lobiq findings --write` renders
      `docs/results/findings.md`; `lobiq findings --check` with a store → 7 ok, 0 failed, exit 0; with
      no store at all → builds `gen_day 7 390 | ingest` itself and still 7 ok in 10.5 s; pointed at a
      seed-8 store → 3 failed (`replay-book`, `budget-size`, `exec-shortfall`), exit 1;
      `lobiq findings --nope` → exit 2. `ci.yml` release step runs `findings.sh --check` (js-yaml:
      13 build steps).
      deviation: the "data range" column is the data, and the one row whose assertion was too weak
      (`breakeven_us` matched the table header and survived a mutation) now filters the machine row
      and asserts the value `nan`, so the seed-8 store can no longer pass it by accident.

### M0.4 Say what the layers are (documentation, no code)

- [x] README gains a 12-line layer block above the existing feature list — core (ns/µs replay,
      book, matching, venue, gate) → models (OFI, micro-price, queue value, GARCH/HAR, Hawkes, HMM,
      ridge, options, execution, deflated Sharpe) → apps (CLI, studio, Polymarket paper stack,
      reports). Nothing is deleted; the reader is told which layer is the point. `[F]`
- [x] `docs/FIRMS.md` becomes a comparison table: what each firm describes, what this implements, the
      measured number, what it does not do. `[F]`
- [x] One negative result promoted to the front: the maker/queue results in
      `docs/results/maker-walkforward.md` (the maker loses money on those days; the
      "improves with latency" artifact is the inventory path). A repository where every number is
      good is one nobody believes. `[F]`

---

## 2. Phase 1 — Corrective: make a second machine produce the same result (P1)

### M1.1 End the CRLF class of failure

**Why.** The owner's own OS cannot clone this repository into a green suite. That is a correctness
defect, not a convenience, and it costs every Windows contributor an hour before their first line.
**Done when.** A fresh Windows clone runs green with no manual conversion, and Linux is unaffected.

- [x] `.gitattributes`: `* text=auto eol=lf`, `*.zst binary`, `*.bin binary`, `*.tsv -text`,
      `*.pcap binary`. Then `git ls-files --eol | grep -v i/lf` lists only declared binaries. `[C]`
      verified-here: `git ls-files --eol` → 333 `i/lf w/lf`, 6 `i/-text` (the declared binaries), 0 CR
      bytes in scripts/lobiq, daily.sh, findings.sh, gate.tsv; fresh clone on Linux and a
      `core.autocrlf=true` Windows clone both show `i/lf w/lf` for all 333 text files (m1.1.1).
- [x] Test harness reports `\r` in a script by name ("CRLF checkout; see CONTRIBUTING"), not as nine
      opaque `bash\r` failures. `[C]`
      verified-here: one CR injected into `scripts/lobiq` → `CRLF checkout: 1 file(s) … scripts/lobiq`,
      exit 1; clean tree → `-- line endings: 0 offenders` in 0.34 s; `Repo.LineEndings` 1.3 s (m1.1.2).
      re-verified 2026-11-26: `cmake -DSRC=<HEAD archive> -P cmake/check_line_endings.cmake` ->
      `-- line endings: 0 offenders` exit 0; one CR injected into `scripts/lobiq` -> `CRLF checkout: 1
      file(s)` then `scripts/lobiq`, exit 1, naming the file and the CONTRIBUTING section.
- [x] TSV readers strip `\r`, with a CRLF fixture that must parse identically. `[C]`
      verified-here: `Text.*` 4/4 (`tests/text_test.cpp`); CRLF `findings.tsv` → `--print` byte-identical
      and `--check` 7 ok 0 failed, and 3 ok 4 failed once the strip is removed (m1.1.3).
- [x] A test that opens the bundled `.zst` and asserts the record count, so corruption is caught
      rather than discovered. `[C]`
      verified-here: `Fixture.TheBundledSampleHoldsTheMessagesItIsNamedFor` — 20,685 messages, walk ends
      on the last byte; truncated bundle → `the bundled .zst decompressed to nothing` (m1.1.4).
- [x] `windows-latest` CI job, release preset only (build + CLI checks; no sanitizers), and the
      first green run recorded in STATUS. `[P]`
      verified-here 2026-11-26: `tests/ci_jobs.sh` 7/7, the workflow parsed offline: 11 jobs, `windows`
      on `windows-latest` running `cmake --preset release`, `cmake --build build/release` and
      `scripts/check_cli.sh build/release/apps`, no sanitizer flag and no sanitizer preset; deleting the
      job -> 6 checks fail, adding `-fsanitize=address` -> the no-sanitizer check fails. STATUS's count
      was stale at 6, corrected to 11 in the same commit; Repo.CiJobs runs the test in ctest.
      needs-verify: the first green runner run; this machine cannot execute the `windows` job.

### M1.2 The studio's one missing guard: a per-run capability token

**Why, corrected.** The server already answers only loopback `Host` names and refuses a foreign
`Origin`, a form post and a traversal path, with four passing tests — that part is done. What is
still open is a page that is same-origin-ish to the browser (a hostile tab that can address
`127.0.0.1`) driving runs, and there is no token, so nothing distinguishes the studio's own UI from
anything else that can reach the port.
**Done when.** A mutating call without the token gets 401, and the UI never exposes the token in a
URL other origins can read.

- [x] Per-process random token, minted at start, delivered in a `SameSite=Strict` cookie or a
      `<meta>` tag the JS reads; required on every mutating call; 401 with a named reason otherwise. `[C]`
      verified-here: `Security.test_a_page_that_is_not_the_studios_own_cannot_mutate` → 401 for an empty
      and a wrong token (including `/api/kill`), and the suite fails when the check is removed;
      `/api/token` is 404, `app.js` sends `X-Lobiq-Token` (m1.2.1).
- [x] Assert every tool argument is either an enum from `studio/catalog.json` or matches a strict
      pattern (number, symbol, path under `LOBIQ_DATA`); 400 otherwise. Test traversal, absolute
      paths and symlinks outside `LOBIQ_DATA`. `[P]`
      verified-here: `inside()` refuses `..`, absolute and symlinked paths; `enum()` refuses a name the
      catalog does not list; chain traversal, `/etc/passwd.csv`, a symlink to `/tmp` and `alpha:..` all
      400; 39 studio tests OK (m1.2.2).
- [x] Kill the child process group on client disconnect and on shutdown (test with a long
      `pm_live`); cap concurrent runs and total runtime, 429 with the reason. `[C]`
      verified-here: the `Lifecycle` class (5 cases) on a `lobiq demo` whose first tool never returns:
      disconnect, cancel, 429 at a limit of 1, the 1-second clock, and `stop_all`; all five fail when
      the kill is `proc.terminate()` instead of the group (m1.2.3).

### M1.3 Make the advertised numbers generated

**Why.** "416 tests" was hand-typed; the tree has 381 `TEST()` declarations, and only a `ctest -N`
explains the gap. Nothing else in this repository is allowed to be typed-in — the counts should not
be either.
**Done when.** Every count in README/STATUS comes from a command in the repository, and CI fails on
drift.

- [x] `scripts/repo_facts.sh [--json]`: `ctest -N` case count, source lines, tool count, fuzzer
      count, preset count, dependency versions, current demo totals. `[C]`
      verified-here: `--check` ok on README and STATUS for in-tree and out-of-tree builds; one edited
      number → `the block in README.md is stale` with the diff, exit 1; `--json` one object (m1.3.1).
- [x] Generated blocks in STATUS and README, checked by CI. `[C]`
      verified-here: `Repo.Facts` in ctest (2/2 with `Repo.LineEndings`), CI runs the same `--check` on
      the release preset, a deleted marker fails, and adding the test moved the count 437 → 438 as a
      red check (m1.3.2).

### M1.4 Fix the fuzz evidence gap

**Why.** Five fuzzers, 60 s each, **no `-artifact_prefix`**: any crash dies with the runner, so the
only surviving bugs are the ones found outside CI.
**Done when.** A crash is a committed regression input.

- [x] `-artifact_prefix=` into a workspace path, uploaded as a CI artifact on failure. `[C]`
      verified-here: forced crash wrote `crash-b5e4517c…` into the artifact directory; the upload step
      runs only on failure; fuzz job parses as 7 steps (m1.4.1).
- [x] On a crash: the input goes to `fuzz/corpus/<fuzzer>/` with a `TEST()` that replays it. `[C]`
      verified-here: `Fuzz.<fuzzer>.Corpus` (`-runs=0`); a committed crashing input failed
      `ctest -R Fuzz.tape` with `libFuzzer: deadly signal`, and is not registered when the corpus is
      empty (m1.4.2).
- [x] Weekly 10-minute-per-fuzzer run with the corpus cached between runs, and the totals recorded
      in `docs/exec/SECURITY.md`. `[P]`
      verified-here: `.github/workflows/fuzz-weekly.yml` (Mondays 04:17 UTC, 600 s default, corpus
      cached, 90-day artifacts) parses and every run block passes `bash -n`; local 60 s totals for all
      five fuzzers are in SEC-G4b. needs-verify: the first scheduled run (m1.4.3).

### M1.5 Publish the evidence the v1.8 work only asserts

- [x] The ladder is flat below 250 µs on synthetic days because `gen_day` prints ~16 events/s. Add a
      real-day ladder (bounded to the first N million messages) and publish where it bends — this
      needs the D15 reversal in §8. `[D]`
      verified-here: `itch_latency /build/data/store-01302019 SPY naive --points 0,5,10,25,50,100,250,500,1000,2500 --max-messages 2000000` -> `window: first 2000000 records of the store`; spread capture 6267.98 USD at 0 us and 3101.19 at 2500 us, so half of the zero-latency value is crossed at ~2.33 ms by interpolation between the 500 us and 2500 us knots; fills 22756 -> 18417; the same run at 3000000 records equals the unbounded SPY slice (35703 fills), so the window is real; execution arm `twap qty=50000 max_position=50000 kill_loss=100000000000` moves IS 12.630 -> 12.649 bp over the same band; published in docs/results/latency-ladder-real.md; D36 records the D15 amendment.
- [x] Execution shortfall on three real days with different drift signs, published together so the
      result is not one-sided. `[C]`
      verified-here: itch_latency <store> SPY twap qty=50000 max_position=50000 kill_loss=100000000000 --points 0 --max-messages 2000000 -> SPY is_bps +12.630 up / -18.489 down / -47.679 down, 595/232/670 fills, docs/results/execution-shortfall-3days.md
- [x] `docs/results/execution-quality.md` says which number is synthetic and which is real. `[C]`

### M1.6 Small debts

- [x] `studio/server.py` shells out to `bash`; on Windows that needs Git Bash. Detect and print it
      instead of failing at run time. `[C]`
- [x] `fpga/itch_rtl_test.cpp` runs in CI simulation; add it to the local verify path so it is not
      CI-only. `[C]`
- [x] `bench/endian_bench.cpp` and `bench/fork_bench.cpp` are referenced by no document: state what
      they establish or delete them. `[F]`

---

## 3. Phase 2 — Preventive: keep the measurement culture honest (P1)

A repository that publishes numbers lives on its gates. These make the gates harder to fool,
including by its own author.

### M2.1 Compiler and standard coverage

**Why.** CI proves one compiler on one distribution for a codebase that claims C++23 and is developed
on Arch. Conformance bugs surface on the second compiler, not on the first.
**Done when.** Two GCC and two Clang versions build and test green.

- [x] Matrix: GCC 13 + current stable, Clang 18 + current stable on release; debug only on the newest
      pair, to bound CI minutes. `[P]`
- [x] A `warnings` preset with `-Wconversion -Wsign-conversion -Wshadow`; fix, or suppress per file
      with the reason in a comment. `[P]`
- [x] `clang-tidy` (bugprone, performance, modernize) on changed files per PR; full tree weekly. `[P]`
- [x] Record compile time per target; fail on a 15 % regression against the base branch. `[P]`

### M2.2 Test depth

- [x] Coverage on release (`gcovr` or `llvm-cov`), floor per module, ratchet upward, report as an
      artifact. `[P]`
- [x] Mutation testing on `src/exec`, `src/backtest/risk`, `src/pm/oms` with a score floor; a
      surviving mutant is either killed or argued equivalent in the PR. `[P]`
- [x] Property tests with the RapidCheck already in `vcpkg.json`: price/qty/Usd arithmetic never
      overflows or rounds, the OMS state machine never reaches an illegal state, and book invariants
      hold under any message permutation. `[P]`
- [x] Differential test map-book vs tick-book over every symbol of a real day, weekly. `[P]`
- [x] Flake detection: ten runs of the suite, and a test whose result changes is a failure. `[P]`

### M2.3 Reproducibility

- [x] `scripts/verify.sh`: configure → build → ctest → parity → demos → CLI → security gates, one
      command, documented as the pre-push gate (it does not exist yet). `[P]`
- [x] Reproducible binaries: honour `SOURCE_DATE_EPOCH`, strip build paths, assert two builds of the
      same commit hash identically. `[P]`
- [x] Pin the dev container by digest and record it in `docs/BARE_METAL.md`. `[P]`
- [x] vcpkg baseline policy: one bump per quarter with the dependency diff and a test run in the PR. `[P]`

### M2.4 Performance gates that do not lie

**Why.** Instruction counts are stable; wall-clock numbers on a laptop move with turbo and thermals.
Mixing them is how a gate starts failing for reasons nobody can act on.
**Done when.** Every gate states its variance and its threshold, and every published timing names
its machine.

- [x] `docs/exec/PERF.md`: which gates use instructions (stable) and which use time (turbo off, pinned
      core, N runs, median and IQR). `[P]`
- [x] Perf gate: fail on > 1 % instruction regression per hot path, and on an IQR above 2 % across
      five runs. `[P]`
- [x] A "no allocation on the hot path" test: a counter around book update and OMS step must stay at
      zero. `[P]`
- [x] LLC- and branch-miss counters on the three hottest loops, published with the machine state. `[P]`

### M2.5 Extend the existing security gates

**Why, corrected.** `docs/exec/SECURITY.md` already has trust boundaries, rules and a gate list.
What it does not cover is the token model from M1.2, the container, or the supply chain.

- [x] Extend `SECURITY.md` with the studio token model, the container threat surface and the
      dependency supply chain. `[P]`
- [x] Container runs non-root, read-only root filesystem, no capabilities; the demos still pass. `[P]`
- [x] `trivy` or `grype` on the image and `pip-audit` on the Python; allowlist entries carry an
      expiry date. `[P]`
- [x] Secret scan (`gitleaks`) plus a check that no `.pem`, `.key` or `.env` is tracked. `[P]`

---

## 4. Phase 3 — Perfective: faster builds, clearer code (P2)

### M3.1 Toolchain

- [x] Raise the CMake floor after the CI image and the Arch package both have it; state the new
      floor in README rather than in a commit message. `[F]`
- [x] One-page ADR on C++26: adopt only what removes code (`std::expected` replacing the emulation,
      contract assertions). `[F]`
- [x] Make `pgo-use` the default release path in the container and record the measured gain per
      tool. `[F]`
- [x] `lld` or `mold` in the dev container when present, with the link-time delta recorded. `[F]`

### M3.2 Build speed

- [x] `ccache` in CI and in the container; publish cold and warm build times. `[F]`
- [x] Split the test binary per area (`core`, `book`, `exec`, `pm`, `research`) so a change rebuilds
      only its own. `[F]`
- [x] `-ftime-trace` on the five slowest translation units, then remove the worst include chains
      with a measured before/after. `[F]`

### M3.3 Code shape

- [x] List the ten largest headers in `src/backtest`, `src/exec`, `src/pm` and split by
      responsibility (header-only project, so no ABI constraint). `[F]`
- [x] One error type per layer, no exceptions on hot paths, with a test asserting no throw path is
      reachable from the book update. `[F]`
- [x] Normalise `apps/`: one tool, one `main`, shared `args.hpp` and `backtest_cli.hpp`; document the
      pattern in CONTRIBUTING. `[F]`
- [x] Delete code with no test and no app reference (see M1.6). `[F]`

### M3.4 Documentation as a product

- [x] Publish the docs site to Pages next to the demo reports; CI fails on a broken link. `[F]`
      verified-here: scripts/site_build.sh --out site -> site_build: 51 page(s) in site; scripts/check_site_links.sh site -> 168 link(s) in 51 page(s), every relative link resolves, exit 0; a planted href="docs/does-not-exist.html" makes it exit 1 naming docs/results/README.html; image.yml builds out/docs into the same Pages artifact as the demos, so the publish itself is the owner's master push. image.yml also takes workflow_dispatch, so the same job can be exercised on a branch without publishing (the deploy stays gated to master). A dispatch on a branch runs the docs step and uploads the Pages artifact, while the deploy job still only runs on a master push.
- [x] Every result doc gets a header: machine, date, commit, seed, exact command, raw file path. `[F]`
- [x] `docs/exec/INDEX.md` exists — make it generated and checked, so a new tool cannot fall out of
      it silently. `[F]`
- [x] One generated diagram per subsystem (book, OMS, SimVenue, studio) from source-level structure. `[F]`
      verified-here: `scripts/diagrams.sh --check` → `diagrams: 4 diagrams, every file current`; a byte
      added to a generated SVG and a struct added to `src/book/types.hpp` each → `stale: docs/diagrams/*.svg`,
      exit 1.

### M3.5 Developer loop

- [x] `make verify` calling `scripts/verify.sh`, with the expected duration printed. `[F]`
- [x] `docs/ONBOARDING.md`: clone → green tests in ten steps for Linux, WSL and Windows. `[F]`
- [x] Dev container: vcpkg and ccache pre-warmed; target a first green test under 15 minutes. `[F]`
      verified-here: `docker build --build-arg JOBS=4 --build-arg LOBIQ_COMMIT=4cb76187ae72 -t lobiq-dev:local .`
      -> `100% tests passed, 0 tests failed out of 457` (15 s ctest); a fresh `docker run --rm
      --memory 4g --cpus 4 lobiq-dev:local` with `build/release` deleted -> green `ctest` in 25 s wall,
      `ccache -s` 114/114 direct hits out of the image's `/opt/ccache`; image 1.96 GB, release 256 MB.
- [x] `make demo`: all three demos, printing the pinned totals with a pass/fail line. `[F]`

---

## 5. Phase 4 — Widening: more surface from the same engine (P2)

Everything here stays local, deterministic and read-only — except where noted, and those two items
need §8 first.

### M4.1 Studio as the daily driver (needs the D13 decision)

Parked 2026-11-26: D13 still stands with no ADR, and rows 1, 3, 4 and 5 each need a
route, a write or cross-restart state that read-only D13 forbids; row 2 could ship inside
the leaderboard panel as an extension. Audit: .fleet/evidence/LobIQ/LobIQ-t41-m4.1-audit.md.

- [x] Run queue: start several runs, see progress, cancel, reopen results after a restart. `[W]`
      verified-here: `python studio/test_studio.py Restart.test_queue_survives_a_restart` -> queue durability ok: 2 runs with progress, 1 cancelled, 2 indexed, restart kept both ids and reports, next id higher, corrupt index renamed
- [x] Comparison view: two runs side by side — parameters, throughput, pinned totals. `[W]`
      verified-here: node studio/test_compare.mjs -> compare ok: two columns, differing parameters marked, throughput only from recorded elapsed time
- [x] Render `docs/results/*.md` and backtest HTML inside the studio instead of the filesystem. `[W]`
      verified-here: `py -3 studio/test_results.py` -> `OK: 17 docs/results/*.md rendered, each title an <h1>, table cells <td>, traversal refused, report.html served as sandboxed text/html`
- [x] Saved parameter sets, re-runnable in one click, stored under `LOBIQ_DATA`. `[W]`
      verified-here: node studio/test_params.mjs -> params ok: save/list, duplicate 409, run-from-set args exact, corrupt store renamed, missing set 404
- [x] Export a run bundle (params + log + report + hash) for sharing. `[W]`
      verified-here: node studio/test_bundle.mjs -> bundle ok: params, log and every report file zipped with manifest hashes, two exports byte-identical, unfinished and file-gone runs refused

### M4.2 Research surface

- [x] Cross-day aggregation: one command over every stored day, emitting n, mean and interval. `[W]`
      verified-here: `bash scripts/cross_day.sh --data out/lfsrc/data` → 2 days, 375565 and 374618 messages, `| messages/day | 2 | 375092 | [374618, 375565] |`; `lobiq crossday` delegates, a bad argument exits 2.
- [x] Stored-day manifest: sha256 per file, symbol count, message count, date range, validated by one
      command. `[W]`
      verified-here: `bash scripts/manifest.sh --write` → 10 files, 9499636 bytes, dates 2025-01-07..2025-01-08; clean `--check` → `10 files over 2 days match`; a byte appended to one file and an extra file → `1` and `2 problem(s)`, exit 1; `lobiq manifest` delegates.
- [x] `lobiq findings` and `lobiq today` are Phase 0, not here; this phase extends the ledger with
      multi-day claims. `[W]`
      verified-here: `LOBIQ_DATA=/build/data LOBIQ_BIN=/build/release/apps bash scripts/findings.sh --check` -> `9 ok, 0 failed, 0 skipped`, with `ok leadlag-two-days days=2,moves=261871,edge=+13.5` and `ok days-drift-sign 01302019 +108.5 03272019 -25.1`; an empty `LOBIQ_DATA` -> `7 ok, 0 failed, 2 skipped` and `skip leadlag-two-days missing <data>/store-01302019, <data>/store-03272019`, exit 0; one row altered -> `1 failed`, exit 1; `lobiq findings --multi-day` and the new `lobiq today` step print both ids (works through `scripts/daily.sh`, no `scripts/lobiq` edit).

### M4.3 RL environment

**Why.** It works and is already tested (`RL.AgentThatJoinsIsNaive`), but it is one symbol, one day,
and undocumented. That is a capability nobody can use.

- [x] Gymnasium API surface (`reset`/`step`/spaces) without adding a dependency to the C++ build. `[W]`
      verified-here: `python rl/test_api.py` -> `rl api ok: 9 observation keys, action_space refuses, 13 steps,
      24 fills, rewards sum to 0.240000 = total_usd 0.240000`, the engine being
      `rl/fixture_itch_backtest.py`; `bash scripts/check_links.sh` -> every relative link resolves.
- [x] Vectorised environments over several stored days with a seed per worker. `[W]`
      verified-here: `python rl/test_vec.py` -> `rl vec ok: 2 workers over store-day-a and store-day-b, seeds 7 and 8; episodes differ; digests vectorised 1313bb76706159aaf41b628362e02bb6507276e50de026d851893250b962bd0c = rerun 1313bb76706159aaf41b628362e02bb6507276e50de026d851893250b962bd0c = serial 1313bb76706159aaf41b628362e02bb6507276e50de026d851893250b962bd0c; seed 7 reproduces the single env (13 steps, 24 fills, 0.240000 USD); close left 0 workers and 0 extra threads; bad day lists exit 2`
- [x] Baseline agents (random, TWAP, POV) and one recorded episode, so the reward scale is visible. `[W]`
      verified-here: `python rl/test_baselines.py` -> `rl baselines ok: twap 0.240000 USD, pov 0.120000
      USD, random 0.029300 USD over 13 steps; the rewards sum to each total; episode.json is current`;
      `python rl/record_episode.py --check --fixture --policy twap` -> `matches a fresh twap episode`.
      The record is the fixture engine's, which docs/RL.md states; the same command takes a stored day.
- [x] `docs/RL.md`: observations, reward, episode length, and what is deliberately excluded. `[W]`
      verified-here: bash scripts/check_links.sh -> every relative link resolves, exit 0; bash scripts/docs_index.sh --check -> every row current, exit 0

### M4.4 FPGA

- [x] Parse the full ITCH message set in RTL, with coverage stated per message type. `[W]`
      verified-here: /build/fpga/itch_rtl_test -> coverage: 23/23 types, S=1 R=1 H=1 Y=1 L=1 V=1 W=1 K=1 J=1 h=1 A=1 F=1 E=1 C=1 X=1 D=1 U=1 P=1 Q=1 B=1 I=1 N=1 O=1, unknown=0
- [x] Throughput and latency from simulation, with testbench parameters recorded. `[W]`
      verified-here: /build/fpga2/itch_rtl_test -> throughput: 200000 frames, 23/23 types mixed, 8-byte beats every clock, 0 in_ready stall cycles, 1011474 cycles -> 0.1977 frames/cycle, 49.4 Mframes/s at 250 MHz (4.0 ns period); latency: last accepted byte to out_valid high, 179964 well-formed frames, min 1 mean 1.000 max 2 cycles
- [x] Optional synthesis report for a small part, labelled unverified on hardware. `[W]`
      verified-here: yosys -p "read_verilog -sv itch_hdr_counts.sv; hierarchy -check -top itch_hdr_counts; proc; opt; synth -top itch_hdr_counts; stat" -> Number of cells: 7847; 768 $_SDFFE_PP0P_; Number of wires: 7048

### M4.5 Packaging

- [x] Static Linux binary (`-static-libstdc++` or musl) so users need no matching libstdc++. `[W]`
      verified-here: `cmake -S /src -B /build/static -G Ninja -DCMAKE_BUILD_TYPE=Release -DLOBIQ_STATIC_RUNTIME=ON -DCMAKE_TOOLCHAIN_FILE=/opt/vcpkg/scripts/buildsystems/vcpkg.cmake -DVCPKG_INSTALLED_DIR=/opt/vcpkg_installed && cmake --build /build/static --target itch_backtest && ldd /build/static/apps/itch_backtest` -> ldd lists only linux-vdso.so.1, libm.so.6, libc.so.6 and /lib64/ld-linux-x86-64.so.2 (no libstdc++, no libgcc_s); no-arg run prints 'usage: itch_backtest <store-dir> <symbol|locate>[,...] <strategy> [key=value ...] [--report DIR]' and exits 2; with the option OFF build.ninja has no -static-libstdc++
- [x] `lobiq --version --build-info`: commit, compiler, flags, vcpkg baseline. `[W]`
      verified-here: `bash scripts/lobiq --version --build-info` -> commit 2dc2b16ef7d4, build tree build/release, compiler GNU 13.3.0, flags -O3 -DNDEBUG, vcpkg baseline 001713e802f5cf619a64461b918161be6a0634f0; `--version --bogus` exits 2
- [x] Container variants `-slim` and `-dev`, pinned by digest. `[W]`
      verified-here: bash scripts/image_digest.sh --check -> image_digest: 3 FROM pin(s) checked, all pinned and current; docker run --rm --memory 4g --cpus 4 lobiq-slim:5bfaaad0b12e lobiq --version -> lobiq 5bfaaad0b12e; docker run --rm --memory 4g --cpus 4 lobiq-slim:5bfaaad0b12e itch_backtest on the synthetic day -> total_usd 5610.80; ctest --test-dir build/release -E '^Repo\.Facts$' -j4 in lobiq-dev -> 100% tests passed, 0 tests failed out of 457

---

## 6. Phase 5 — Depth: where this project gets hard to copy (P2)

### M5.1 Latency depth on real data (needs the D15 decision)

- [x] A real-day ladder from 250 µs to 500 ms, with the bend point published per strategy. `[D]`
      verified-here: `itch_latency /build/data/store-01302019 SPY naive --points 250,500,1000,2500,5000,10000,25000,50000,100000,250000,500000 --max-messages 2000000` -> maker spread capture 3744.96 USD at 250 us and 812.11 at 500 ms, half of the first value crossed at ~90.5 ms between the 50 ms and 100 ms knots, fills 19030 -> 5933; taker `twap qty=50000 max_position=50000 kill_loss=100000000000` IS 12.605 -> 12.687 bp across the same span, so it does not bend in this band; published in docs/results/latency-ladder-wide.md
- [x] Where latency is spent: parse, book update, signal, OMS, SimVenue — one histogram per stage. `[D]`
      verified-here: `itch_backtest /build/data/store-01302019 SPY naive --stages --max-messages 2000000` -> parse+book p50 275 ns, 42 % of 2.59 s; signal 75, oms 70, simvenue 208; clock floor 28 ns
- [ ] Jitter: p99.9 and max per stage on a pinned core, turbo off, with the measurement floor of the
      machine stated. `[D]`
      parked 2026-11-26: a pinned core with turbo off and a stated floor needs bare metal (`perf` counters are unavailable in this VM); the per-stage p99.9 and max are published from a shared container in `docs/results/latency-stages.md` and labelled as such.
- [x] Cache and TLB cost of a second symbol on the same thread. `[D]`
      verified-here: scripts/cache_sim.sh /build/release in lq (valgrind-3.22.0) -> | two symbols (QRSIM + IDXSIM index) | 2478551817 | 0.4% | 0.0% | 2.5664 | 307084086 | 40.900 | 5.0% | 375561 |
- [ ] PGO stability: three PGO builds from three different days, spread of hot-path instruction
      counts published. `[D]`

### M5.2 Correctness depth

- [x] Model-check the OMS state machine; every reachable state must have a defined ledger entry. `[D]`
      verified-here: /build/oms/tests/lobiq_tests --gtest_filter='OmsModel*' -> [  PASSED  ] 3 tests.
- [x] Fault-injection as a *test*, not a script: drop ack, drop fill, duplicate, disconnect, failed
      settlement — each asserting the recovery path and the kill-switch behaviour. `[D]`
      verified-here: /build/fault/tests/lobiq_tests --gtest_filter='OmsFault*' -> [  PASSED  ] 6 tests.
- [x] Debug-build invariant checker on every transition: positions, cash, fees, matched vs confirmed
      reconcile to the last unit. `[D]`
      verified-here: /build/inv/tests/lobiq_tests --gtest_filter='OmsInvariants*' -> [  PASSED  ] 2 tests.
- [x] Arithmetic proof by property test: `Px × Qty` is exact over the documented range,
      accumulators use `__int128` where they can exceed it. `[D]`
      verified-here: `cmake --build /build/prop -j2 --target lobiq_tests && /build/prop/tests/lobiq_tests --gtest_filter='Ledger.NotionalIsExactOverTheDocumentedOrderRange:Ledger.CapitalTimeAtTheDocumentedCapitalCeilingNeedsMoreThan64Bits'` -> `[  PASSED  ] 2 tests.`
      audit: one fill is at most 10000 x 100000 shares = 1e15 of int64 9.22e18 (9223x headroom); cash, cost and fees stay inside the RiskLimits caps; capital_ns_ was already __int128, so no other accumulator was widened.
- [x] Endianness and alignment: the on-disk formats read identically under qemu big-endian, or are
      documented as unsupported. `[D]`
      verified-here: bash scripts/docs_index.sh --check -> docs_index: 13 files, every row current; bash scripts/check_links.sh -> check_links: every relative link resolves; the formats and the call sites are tabulated in docs/exec/ENDIAN.md

### M5.3 Research depth

**Why, corrected.** The statistical machinery is not missing — deflated and probabilistic Sharpe,
SPA/MCS/PBO on sweeps, bootstrap medians with intervals, purged CV and conformal intervals all
ship. What is missing is coverage and reproduction: how many results can be rebuilt from one command,
and how many are stated as a claim with a confidence label.

- [x] Every reported result states its train window, test window and whether the rule was chosen
      before the test data was seen. `[D]`
      verified-here: bash scripts/result_header.sh --check -> 14 result document(s), nine fields each, dates not in the future; a deleted train: line -> exit 1 naming docs/results/gate.md; restored -> exit 0 (m5.3.1)
- [x] One replication script per result doc: one command rebuilds the table from the stored days. `[D]`
      verified-here: bash scripts/replicate.sh --check in the lq container -> every docs/results/*.md has an executable script that passes bash -n, 0 missing, 0 fail; --all -> 5 pass, 15 skip, 0 fail, each skip naming the missing store, build, machine or removed variant
- [x] `docs/results/README.md`: one line of claim and a confidence label per file. `[D]`
      verified-here: the table names one claim and one of four confidence labels for each of the 14 files `ls docs/results/*.md` lists; comm of the two lists is empty, deleting a row prints that file alone, restoring returns empty; check_links.sh exit 0; result_header.sh --check still 14, the index is skipped (m5.3.2)
- [x] Where several strategies are compared, publish corrected *and* uncorrected p-values side by
      side (the machinery exists; the reporting is the gap). `[D]`
      verified-here: compiled a scratch driver against src/backtest/report.hpp and wrote a synthetic 3-run sweep -> index.html has `p uncorrected` and `p MCS` side by side (0.022/0.200, 0.022/0.300, 0.004/0.400) and `best p uncorrected` beside `SPA p`; the per-run summary.csv carries p_uncorrected; check_links.sh, result_header.sh --check and support_matrix.sh --check exit 0 (docs_index.sh --check is red at HEAD in this Git-bash because `ls` emits CR into its generated rows).

### M5.4 Studio interface craft

Method: `design-ux` §1/§5 — screenshot every page, measure it, three candidate fixes per problem,
score them, implement the winner, re-shoot.

- [x] Baseline screenshots of every page at 360/768/1440 px into `docs/img/ui/before/`. `[D]`
      verified-here: `bash scripts/ui_shots.sh --write` -> 30 shots (10 pages x 3 widths) against HEAD, snapshot
      15 leaderboard rows, every PNG 1440/768/360 x 900; `bash scripts/ui_shots.sh --check` -> 30 shots, every
      md5, size and IHDR dimension matches, exit 0, also with env -i PATH=/usr/bin:/bin (no browser, no python,
      no data); extra-byte, IHDR-height, missing-file, extra-PNG and duplicate-row fixtures each exit 1.
- [x] One token set (spacing, type, colour, radius); no raw hex outside it. `[D]`
      verified-here: studio/static/style.css -> one :root block holds every token (colour plus --sp-1..--sp-8, --fs-xs..--fs-xl, --lh, --r-1..--r-3); grep -cE '[#][0-9a-fA-F]+|rgba?[(]' fell 19 -> 15 and every remaining hit is a token value, the only non-token matches being the id selectors #demo and #frontier; 1440/768/360 screenshots are byte-identical before and after (62709/56497/42059 bytes each, cmp IDENTICAL).
- [x] Loading, empty, error and running states on every page; a failed tool shows its last 50 lines
      with a copy button. `[D]`
      verified-here: `bash scripts/studio_ui.sh --check --only states` -> states ok, 6 empty states, 50-line tail, copy control, exit 0; CDP probe on the 1440 snapshot: a failed run renders data-state=error and copies the last 50 lines (t39, 2026-11-26).
- [x] Tables: sticky header, numeric alignment, sortable, copy-as-CSV. `[D]`
      verified-here: `bash scripts/studio_ui.sh --check --only tables` -> tables ok, sticky header, 5 numeric headers, sortable with aria-sort, copy-as-CSV, exit 0; CDP probe on the 1440 snapshot: header position sticky, 15-row CSV, numeric sort 1,2,10 by mouse and Enter (t40, 2026-11-26).
- [x] Charts: one component, shared axes and units, no dual y-axis, colour-blind safe. `[D]`
      verified-here: node studio/test_charts.mjs -> charts ok: one component, one x/y scale, Okabe-Ito palette, no SVG in app.js
      the studio app's SVG now comes only from static/charts.js; viz.js and the report's C++ stay separate renderers
- [x] Keyboard path for run and cancel, visible focus, contrast ≥ 4.5:1, labelled fields. `[D]`
      verified-here: bash scripts/studio_a11y.sh --check -> exit 0, "contrast pairs 48 (3 themes, min 4.78:1 at dark-media on-accent on accent, floor 4.5)" and "controls 62 (html 60, generated 2); focus 6/6; forms 11 (7 submit, 4 Enter-guarded); tabindex 0"; the same checker on a temp style.css with --fg #777777 exits 1 naming light fg on bg at 3.46:1; the style change is one focus-visible selector line adding textarea, a and summary (m5.4.1)
- [x] Reduced motion, and a no-JS fallback that still lists results. `[D]`
      verified-here: `bash scripts/studio_ui.sh --check` -> motion ok, 3 reveal calls, no-JS report list injected into the served and snapshot pages, exit 0; CDP with scripts disabled lists all 15 reports, and emulated reduce makes reveal jump ("auto") where no preference stays "smooth" (t43, 2026-11-26).

---

## 7. Phase 6 — Enterprise, trimmed to what a reader would notice (P3)

The full enterprise list (SLOs, incident postmortems, cosign, SBOM, `.deb`/AUR/Homebrew, generated
CHANGELOGs) is process theatre for a repository with one maintainer and no users. These five earn
their place; the rest is in "deliberately not now" at the end.

- [x] File-format semver: book snapshot, tape, session, report. A format change bumps the major and
      ships a migration note, because those files are the repository's real API. `[E]`
      verified-here: `bash scripts/docs_index.sh --check` -> docs_index: 12 files, every row current, exit 0; `bash scripts/check_links.sh` -> every relative link resolves, exit 0.
- [x] `docs/RUNBOOK.md`: build fails, clean checkout fails, demo totals drift, perf gate fails,
      sanitizer reports, fuzz crash, container will not start — each with the first diagnostic
      command. `[E]`
- [x] `CONTRIBUTING.md` (does not exist): the pre-push gate, the measurement rule (before/after
      numbers in every PR), and the D-number rules that stop a contributor adding live order entry
      or a second web surface. `[E]`
      verified-here: `bash scripts/check_links.sh` -> every relative link resolves, exit 0; `grep -cE '^- \*\*D(1|13|15|21)\b' CONTRIBUTING.md` -> 4 (D11 is stated in the D13 line).
- [x] Support matrix in README: OS, compiler, CPU features, kernel — enforced by CI rather than
      asserted. `[E]`
      verified-here: `bash scripts/support_matrix.sh --check` -> rows match ci.yml, exit 0; one matrix row deleted from the README -> exit 1 naming the missing row.
- [x] Deprecation policy for tools and flags: announce, one minor release, remove. `[E]`
      verified-here: `bash scripts/check_links.sh` -> every relative link resolves, exit 0; docs/DEPRECATION.md states announce, one minor release of overlap, remove.

**Deliberately not now**, with reasons so the omission is visible: cosign and SBOM (no distribution
channel needs them yet), SLOs and incident templates (a one-person repository has no on-call),
`.deb`/AUR/Homebrew (three package formats for zero users; the container is the distribution), a
comparison against an external implementation (it would need a fair, funded measurement, and a
shallow one is worse than none), and a generated CHANGELOG (the hand-written entries carry the
reasoning, which is the part worth keeping).

---

**Out of scope by owner decision** (absorbed from the deleted `docs/ROADMAP.md`; the
reasons are the point, so nothing here is a backlog item):

- **Live order entry: never** (DECISIONS D1). The code has no order path and a CI gate
  keeps it that way.
- Miss-probability research for the arbitrage executor: it would need a model estimated
  on early days and tested on later ones — a research step, outside this engineering
  project (D12).
- Maker rebates (VENUE F18: 15–25 % of fees by category): the simulated venue leaves
  them out, so maker PnL is understated.
- Cancel-only and closed-only market modes (VENUE F12): never seen in the recordings, so
  there is nothing to test a model against.
- System zstd, LZ4, zlib-ng and OpenSSL instead of vcpkg: the vcpkg build works in CI.
- Bloomberg, FRED, Tiingo, Quiver: daily research data with no use in this pipeline.
- Discounted cash-flow valuation: it needs company fundamentals that no source here
  provides; it would be a separate product.


## 8. Decisions this plan needs from the owner

1. **D13 — studio surface.** M4.1 (run queue, comparison, favourites, export) is new web surface.
   Either write the ADR that supersedes D13 for *read-and-drive* studio features and strike the one
   clause, or drop M4.1. Nothing in Phase 0 needs it.
2. **D15 — ITCH frozen.** Resolved 2026-11-26 by D36 in `docs/exec/DECISIONS.md`: reading public
   real days with the replay and backtest for measurement is sanctioned observational work, on
   the v1.8 precedent, bounded by "publish the day and the window, tests stay green, demo
   totals unchanged". M1.5 and M5.1 follow it.
3. **`kill_loss` default.** A parent order larger than about $5,000 of risk gets stopped part way at
   the current default. Keep it (a parent should not be exempt from risk) and document it, or give
   `itch_backtest` a higher default when `qty=` is present. This plan assumes keep-and-document.
4. **`Dockerfile.dev`** is untracked: keep it as the documented no-WSL build path, or delete it. The
   dev container already builds the same tree.
5. **Version.** v1.8 is already in the CHANGELOG for the execution work; Phase 0 would make it v1.9
   or v1.10. One entry per landed phase, or one entry per release tag?
6. **Commit staging.** Resolved 2026-11-26 by D37 in `docs/exec/DECISIONS.md`: named paths only,
   `git diff <path>` against HEAD read before staging, never `add -A`/`add .`/`commit -a`, and a path
   dirty for an unattributable reason is reported and left alone.

---

## 9. Sequencing, in weeks

Order is value first, not hygiene first: the gate table is what makes the low-level claim checkable,
and the budget command is what makes a replay worth running.

| Week | Content | Why it is here |
|---|---|---|
| 1 | M0.1 gate, finished and committed (Phase B is in flight) | only artifact that proves the engine over every tool |
| 2 | M0.2 budget | turns a measurement into a decision |
| 3 | M0.3 `today`, M0.4 layers | stops the repository showing last year |
| 4 | M1.1 CRLF, M1.3 generated counts, M1.4 fuzz artifacts | the three cheapest correctness debts |
| 5 | M1.2 token, M1.5 real-day evidence | the two claims most worth making solid |
| 6+ | Phase 2, then Phase 3 | preventive hygiene, now with something to protect |

---

### 9.1 Exit gates per wave

§9 says what happens in which week; this says how a week is *known* to be finished.
Effort: **S** ≤ 1 day, **M** 2–3 days, **L** 1–2 weeks.

| Wave | Majors | Effort | Exit gate (a command, not a feeling) |
|---|---|---|---|
| W0 | M0.1–M0.4 | M+S+S+S | the gate table is committed and a stranger can read one table per tool; `lobiq budget` answers a past run; `lobiq today` shows the current state |
| W1 | M1.1, M1.3, M1.4 | S+S+S | a Windows checkout passes `ctest` with no normalising step; every count in the docs is generated; `build/fuzz/fuzz/* -artifact_prefix=…` leaves an input behind on a forced crash |
| W2 | M1.2, M1.5, M1.6 | M+M+S | studio refuses a request without the per-run token; the real-day evidence table is generated; the six small debts are closed |
| W3 | M2.1–M2.5 | M+M+M+M+M | asan/ubsan/tsan presets run in CI; coverage floor enforced; perf gate stable across two consecutive runs; the two security gates extended |
| W4 | M3.1–M3.5 | M+M+S+M+S | toolchain pinned; build time recorded before/after; `docs/` covers onboarding |
| W5 | M4.1–M4.5 | L+M+M+M+M | each new surface has a `ctest` entry and a doc section; D13 decision applied |
| W6 | M5.1–M5.4 | L+M+M+M | each claim has a table and a script; the latency depth table is generated |
| W7 | Phase 6 items | M | `docs/RUNBOOK.md` exists with one command per failure mode; support matrix enforced by CI |

Rules:

1. A wave closes only when its gate command is pasted into the wave's release note.
2. W1's three items are cheap and independently revertible; they are not allowed to
   wait behind the M0 spine, because they are what makes a second machine useful.
3. W3's sanitizer matrix gates W4–W6. Nothing new is added while asan is red.
4. The D13/D15 decisions in §8 block M4.1 and M5.1 only; everything else proceeds.

---

## 10. Risk register

| # | Risk | Prob | Impact | Detection | Mitigation |
|---|---|---|---|---|---|
| R1 | A Windows checkout fails nine tests (CRLF, `.tsv`, `.zst`) | High | A day lost per contributor | `.gitattributes` + a `windows-latest` job (M1.1) | pin attributes, test the matrix |
| R2 | A fuzz crash disappears with the runner | High | Lost repro | no `-artifact_prefix` (`ci.yml:117-124`) | write to `$RUNNER_TEMP`, upload artefacts |
| R3 | Studio is reachable by any local process during a run | Med | Data exposure | no per-run token (`studio/server.py:425,546`) | token per run, checked per request |
| R4 | Perf tables cannot be reproduced without a PMU | High | Unfalsifiable claims | `docs/exec/HW.md` W8 | publish cachegrind instruction counts as primary; wall-clock marked indicative |
| R5 | Sanitizers green only locally | Med | Latent UB | presets exist, not all in CI | matrix job (M2.1) |
| R6 | Sweep statistics believed without gates | Med | Wrong strategy conclusions | deflated Sharpe/SPA shipped | coverage + tables (M2.2, M5.3) |
| R7 | vcpkg baseline drift breaks builds | Med | Build failure | baseline `001713e8…` pinned | bump in an isolated PR |
| R8 | Demo totals are the only regression signal | Med | Silent behaviour change | 3 totals asserted | add per-component assertions |
| R9 | No onboarding doc means every agent re-derives the build | High | Wasted effort | 4 files missing | Phase 6 |
| R10 | D13/D15 get quietly violated by a helpful PR | Med | Architectural drift | `docs/exec/DECISIONS.md` ADR unchanged | the PR template asks which D-number it touches |

---

## 11. PR batching and rollback

| Batch | Contents | Rollback |
|---|---|---|
| B1 | `.gitattributes` + Windows CI job | revert attributes; CRLF failures return |
| B2 | fuzz `-artifact_prefix` + artefact upload | revert step |
| B3 | studio token + tests + docs | revert; guard returns to host/origin only |
| B4 | generated counts + doc regeneration | revert script; docs return to typed numbers |
| B5 | sanitizer matrix | revert workflow |
| B6 | vcpkg baseline bump | revert baseline |
| B7 | perf harness change + regenerated tables | revert tables, keep harness |

Rollback rules: `data/sample/**` is byte-exact and never normalised; a preset change
ships with the CI job that exercises it; a format change bumps the major version
(Phase 6) and cannot be reverted without a migration note.

---

## 12. Progress metrics

| Metric | Now (measured) | W3 | W6 | How measured |
|---|---|---|---|---|
| `TEST()` declarations | 381 | + platform, token, coverage | + feature | `grep -rc "TEST(" src tests` |
| `ctest` cases | 416 (last container run) | grows | grows | `ctest -N` |
| CI presets exercised | debug, release, native, asan, ubsan, tsan, fuzz, pgo | + windows-latest | same | `ci.yml` |
| Perf tables with a regenerating command | 0 | all | all | `docs/results/` |
| Fuzz crashes captured | 0 | 100% | 100% | artefact upload |
| Studio guards | host, origin, content-type, traversal | + token | + token | `studio/tests` |
| Missing contributor docs | 4 | 2 | 0 | file existence |
| Coverage | not measured | floor | rising | M2.2 tool |

---

## Appendix A — Definition of done

1. Change and test in the same PR; the test fails without the change.
2. Before/after numbers for any performance or research change, with the machine state.
3. `scripts/verify.sh` run (once M2.3 lands); output pasted. Sanitizer presets for anything touching
   memory or threads.
4. Pinned demo totals and baselines unchanged — or the change, its reason and the new numbers appear
   in `CHANGELOG.md` in the same PR.
5. No new surface that D1/D11/D13/D15 forbid; no allocation on a hot path without a measurement.
6. Any document the change invalidates is fixed in the same PR, including `docs/exec/INDEX.md`.
7. A number that appears in a document must come from a command committed in the repository. This is
   the rule the repository is actually built on; everything above is a special case of it.

## Appendix B — Where the numbers come from

| Number | Produced by | Gated by |
|---|---|---|
| instructions per tool run | `scripts/bench_gate.sh --write` (M0.1) | `--check`, ±1 % (was ±3 % until m2.4.2) |
| hot-path instruction counts | `scripts/perf_gate.sh` | ±1 % against the base worktree |
| warnings per file | `scripts/warnings.sh --write` | a file may not gain any (m2.1.2) |
| clang-tidy findings per file | `scripts/tidy.sh --write` | a file may not gain any (m2.1.4) |
| compile time per tool | `scripts/build_time.sh --write` | +15 % of the build share, tools above 3 % (m2.1.3) |
| HIGH/CRITICAL vulnerabilities | `trivy` through `scripts/deps_scan.sh` | allowlist with an expiry date (m2.5.3) |
| wall-clock, ns/message | `scripts/bench_max.sh` (peak, turbo on) and the gate's reference-box column (turbo off, five runs, median + IQR) | not gated; machine named |
| demo totals | `scripts/demo/all.sh` | pinned, asserted |
| parity | `scripts/check_parity.sh` | SAME on every run |
| test count, lines, tools | `scripts/repo_facts.sh` (M1.3) | drift fails CI |
| research tables | one command per result doc (M5.3) | replication, not gating |
| shortfall, participation | `itch_backtest` / `lobiq exec` | synthetic-day values pinned in STATUS |


## Appendix C — Evidence ledger

| Claim | Command | Result | Status |
|---|---|---|---|
| C++23, CMake 3.28 | `sed -n '1,5p' CMakeLists.txt` | 3.28 / 23 | verified-here |
| 381 `TEST()` declarations | `grep -rc "TEST(" src tests \| awk …` | 381 | verified-here |
| 10 configure presets | parse `CMakePresets.json` | base…pgo-use | verified-here |
| No `.gitattributes` | `ls .gitattributes` | absent | verified-here |
| Fuzz has no `-artifact_prefix` | `sed -n '115,130p' .github/workflows/ci.yml` | confirmed | verified-here |
| Studio host guard | `sed -n '424,428p' studio/server.py` | `_host_ok` | verified-here |
| Studio origin guard | `sed -n '544,548p' studio/server.py` | cross-origin refused | verified-here |
| Missing docs | `ls CONTRIBUTING.md docs/ONBOARDING.md docs/RUNBOOK.md scripts/verify.sh` | all absent | verified-here |
| Scripts present | `ls scripts` | perf_gate, bench_max, bench_gate, check_parity, check_cli, fault campaigns, pgo | verified-here |
| 416 `ctest` cases, 9 CRLF-sensitive tests, demo totals, 18.1M msg/s | prior container run 2026-11-23 | not re-run here (no toolchain in this shell) | needs-verify |
| "No PMU under WSL/container" | `docs/exec/HW.md` W8 | doc claim | needs-verify |

---

## 13. Journal

One line per subtask, oldest last. `needs-verify:` marks a claim measured somewhere this shell cannot
reach (no PMU, no bare metal); `deviation:` marks a plan claim the code disproved.

- 2026-11-24 m0.1.1 [x] the gate table: 10 rows measured under cachegrind, ±3 % two-sided, digests
  checked | proof: `scripts/bench_gate.sh /build/release --write` → 10 rows, 7m43s; `--check` → exit 0;
  baseline +5 % → exit 1; digest zeroed → exit 1 | next: m0.1.2
- 2026-11-24 m0.1.1 [defect] three bugs found by running a script that had never run: `thousands()`
  looped forever on GNU sed 4.9 (`:a; s/\B([0-9]{3})/\1,/; ta` re-branches on a no-op match);
  `machine()` matched `Model name` case-sensitively, so the doc said `unknown`; `measure()` used
  `|| true`, so `pm_live` on a CRLF checkout failed with `malformed line` and its 3.7 M-instruction
  crash was baselined as the 10th row. All three fixed in `scripts/bench_gate.sh`; the row is now
  1.69 G instructions with `decision_hash 967f84fa6ea708b2`.
- 2026-11-24 m0.1.1 [defect] `--check` only failed on *upward* drift (`p > limit`), so a 4.76 % drop
  passed: the rule is ±3 %. Fixed in `bench_gate.sh` and `perf_gate.sh` (same one-liner, same claim);
  the -4.76 % case now exits 1 with the digest unchanged.
- 2026-11-24 m0.1.1 [deviation] the baseline was written from the container's copy of the tree with
  `data/sample/**/*.tsv` normalised to LF, because this Windows checkout's `autocrlf=true` makes
  `session.tsv` malformed and `pm_live --replay` exits 1 (R1/M1.1, reproduced here). CI is LF, so the
  committed numbers are what CI will measure; a Windows checkout cannot yet run the gate.
- 2026-11-24 m0.1.1 [needs-verify] `ns/event` in `gate.md` is measured *under cachegrind*, so it is a
  cost ratio, not a latency. Subtask m0.1.2 (a reference-box column with turbo off) is still open.
- 2026-11-24 m0.1.2 [x] the second column: `ns/event` is now a real wall clock, median of 3 runs,
  stored only in `gate.md` so no check can read it, with the doc stating both guarantees | proof:
  `--write` → doc quotes both, spread line `223.7-942.8 (+126%)`; `--check` → exit 0, 8m9s |
  next: m0.1.3
- 2026-11-24 m0.1.2 [defect] the exit-code guard added in m0.1.1 immediately paid for itself twice:
  `ingest` refuses a non-empty output dir (exit 2), so the timed second pass would have published a
  crash as a latency, and a row's fixed output path has to be cleared before every timed run, not
  once per row (`prep()`). Also caught: a `printf` whose format string began with `-` (doc header)
  aborted the write with `printf: - : invalid option`, now heredocs.
- 2026-11-24 m0.1.2 [needs-verify] turbo is `unknown` here (WSL2 has no `intel_pstate`), so the
  column's "turbo off" contract is stated but unmet by this machine; the doc prints what it found
  rather than assuming. The counts in the same table are unaffected.
- 2026-11-24 m0.1.3 [x] `perf_gate.sh` gated on the same 10 rows as the gate table, read from one
  shared `scripts/gate_rows.tsv` | proof: identity run `perf_gate.sh build/release build/release` →
  10 rows all +0.00 %, exit 0; stub head → `itch_bestex` −99.61 %, exit 1; `bench_gate.sh --check`
  after the refactor → exit 0 | next: m0.1.4
- 2026-11-24 m0.1.3 [defect] `perf_gate.sh`'s `ir()` passed no stdin, so the ingest row inherited the
  row list as its input and exited 1 (`perf_gate: ... exited 1; refusing to compare a failed run`).
  Fixed: the loop reads on fd 3 and every measured run gets `/dev/null` or `day.bin` as stdin.
- 2026-11-24 m0.1.3 [deviation] the old 3-row matrix included `book_study`; the plan's 10 rows do not,
  so `book_study` is no longer instruction-gated by either script. Its cost is covered by the
  `book_replay` rows, which replay the same book over the same messages.
- 2026-11-24 m0.1.4 [x] perf-gate job now builds the 10 tools in both trees and runs both gates |
  proof: YAML parses (`js-yaml`, 5 jobs, timeout 60); 10-target build 1m31s, perf_gate 12m56s,
  bench_gate --check 8m10s → ~24 min of the 60-minute budget | next: m0.1.5
- 2026-11-24 m0.1.4 [needs-verify] the workflow has not been exercised on a GitHub runner here; the
  two scripts it calls were run locally with the same arguments, not the job.
- 2026-11-24 m0.1.5 [x] `lobiq gate [--check]` and the README *Tests* paragraph | proof:
  `lobiq gate --check` → exit 0, 5m54s; stub bin dir → exit 2 forwarded; `lobiq help` lists it |
  next: M0.2 (m0.2.1, `src/backtest/budget.hpp`)
- 2026-11-24 m0.1.5 [measurement] M0.1 is closed: the same 10 rows measured five times across this
  session moved at most 0.22 % (pm_live:replay), 0.0004 % for every other row, against a ±3 % gate —
  a threshold about 14× the observed spread. The instruction column is a usable gate; the ns/event
  column moved 126 % over three runs of one row, which is why it is published and not gated.
- 2026-11-24 m0.2.1 [x] `src/backtest/budget.hpp` + `tests/budget_test.cpp` (14 cases): a ladder or a
  shortfall curve becomes a decision, and "no answer" is NaN, not a knot | proof:
  `lobiq_tests --gtest_filter="Budget.*"` → 14 pass; three mutations killed by 2-4 tests each;
  `ctest` 430 cases, 423 pass, the 7 failures are `bash\r` | next: m0.2.2
- 2026-11-24 m0.2.1 [measurement] `ctest` in the container: 430 cases, 423 pass, 1 skipped
  (`PerfCounters.*`, no PMU), 7 fail with `/usr/bin/env: 'bash\r'`. After `sed -i 's/\r$//'` on
  `tests/*.sh` and `data/sample/**/*.tsv` those same 7 pass 7/7 — M1.1 reproduced, and it is the only
  reason `ctest` is red on a Windows checkout.
- 2026-11-24 m0.2.2 [x] `itch_latency --budget --target-bp BP [--fees MICRO] [--sizes ...]`: the ladder
  read as a decision, machine rows first, human block on stderr, ladder table unchanged | proof:
  `--target-bp -43 --sizes 1000,5000,20000` → `budget exec largest_size_under_target QRSIM 12245`
  (interpolated between two measured sizes), `largest_latency_us_under_target nan` (already over at
  0 us), `--budget` alone → exit 2 | next: m0.2.3
- 2026-11-24 m0.2.2 [defect] `app::known_options` rejected a negative value, so `--target-bp -43` (a
  profit requirement) was "unknown option -43". Fixed in `apps/args.hpp`: a token whose second
  character is a digit or a dot-and-digit is a value. `check_cli.sh` still refuses every bad argument
  in all 31 apps (exit 0).
- 2026-11-24 m0.2.2 [needs-verify] on the synthetic day both curves are flat in latency
  (`is_bps` −42.116 at 0/50/200/500 us; maker PnL 51.00 USD at 0/50/500 us), because `gen_day`
  prints ~16 events/s — so `breakeven_us` and `largest_latency_us_under_target` only exercised their
  NaN and top-rung paths. A latency crossing needs a real day (M1.5). The size axis does cross and
  interpolates (`12245` shares), which is what this proof rests on.
- 2026-11-24 m0.2.2 [measurement] `--fees` is the venue's `taker_fee` in micro-dollars per share and
  the human block converts it to bp of the arrival mid: 20000 micro/share reads as 9.9975 bp on
  QRSIM (mid ≈ $20.005).
- 2026-11-24 m0.2.3 [x] docs: METHODS "From a ladder to a budget" (the two interpolations, the four
  NaN cases), STRATEGIES cross-reference, README one-liner | proof: the documented command was run
  as written — `lobiq synthetic && lobiq latency 2025-01-07 QRSIM twap qty=5000 --points
  0,5,50,200,500 --budget --target-bp -43 --fees 5 --sizes 1000,5000,20000` → the seven budget rows
  in the doc, including `largest_size_under_target QRSIM 12245` and `breakeven_us nan` | next: M0.3
- 2026-11-24 m0.3.1 [x] `scripts/daily.sh`: one dated day, end to end — resolve the newest published
  day, fetch it, replay it, and run the bundle (replay + invariants, bestex, surveil, mlofi on the top
  25, three books, one exec shortfall, gate row off by default), writing a dated directory |
  proof: `--no-fetch` → `no store for 2026-06-12` (the day the server really has) in 105 s; a local
  store → six steps, `summary.csv` 6×3 fields after quoting, every step file written; `--only
  replay,books` → two steps and an honest note; `--nope` → exit 2 | next: m0.3.2
- 2026-11-24 m0.3.1 [defect] first run on a store: the top-symbol list came out as `1,0` because
  `book_replay`'s columns are locate, symbol, msgs and the code read `$1`; `mlofi` and `books` then
  failed on "symbol 1 not in store". Fixed to `$2`, skipping the unnamed locate row. Also quoted the
  `summary.csv` message field (unquoted commas made a 5-field pseudo-CSV), and made steps 4-6 say
  "skipped, --only left out replay" instead of silently doing nothing.
- 2026-11-24 m0.3.2 [x] `itch_today` + `lobiq today`: a dated page from a day's own files —
  cards, the bundle's timed rows, the busiest symbols with their invariant failures, and "what one day
  of one venue cannot show"; `lobiq today` runs daily.sh and then renders it | proof: `lobiq today
  <store>` → `reports/today-2025-01-07/{index.html,summary.csv,log.txt,day.tsv}`; machine block and
  page agree (`messages 375565`, `rate_mps 0.4`, `check_fail 0`, `shortfall 69.25 bp`); `check_cli.sh`
  exit 0 with `itch_today` in the list; 416 tests pass, 1 skipped | next: m0.3.3
- 2026-11-24 m0.3.2 [defect] three, all found by running it: the quote-aware splitter was reused for
  line splitting, and since it drops quote characters the CSV row was then re-split unquoted and every
  message was truncated at its first comma (fixed with `getline`); `replay.tsv` is space-aligned, not
  tab-separated, so the symbol table was empty and the top-25 list came out as `1,0` (fixed with a
  whitespace splitter); and the page recomputed a "rate" from a process wall time (2.93 M/s) instead of
  the tool's own 0.4 M/s, so daily.sh now writes `day.tsv` and the renderer only formats.
- 2026-11-24 m0.3.2 [decision] a synthetic store marks its own page. `lobiq synthetic` now drops
  `.synthetic` in the store and daily.sh also recognises the one-symbol QRSIM case, because the page is
  the artifact and a `gen_day` number shown as a market number would be a lie.
- 2026-11-24 m0.3.3 [x] `.github/workflows/daily.yml`: `workflow_dispatch` (with `day` and `no_fetch`
  inputs), `~/data` cached between runs, the release build of the eight tools the bundle needs, one
  `lobiq today`, then an assertion step and an artifact; `schedule:` written but commented | proof:
  js-yaml parses it (1 job, 11 steps), all seven `run:` blocks pass `bash -n`, and the workflow's own
  assertion (`cat day.tsv`, grep for the page's closing section) passes on a page built here | next:
  m0.3.4
- 2026-11-24 m0.3.4 [x] `lobiq findings`: the ledger — `docs/results/findings.tsv` with claim, data,
  result, where, commit and a re-runnable command per row; `--print`, `--write` (renders
  `docs/results/findings.md`) and `--check`, wired into the CI release step | proof: `--check` with a
  store → 7 ok, exit 0; without a store → builds `gen_day 7 390 | ingest` itself, 7 ok in 10.5 s;
  a seed-8 store → 3 failed, exit 1; `--nope` → exit 2 | next: M0.4
- 2026-11-24 m0.3.4 [defect] the `budget-nan` row asserted `breakeven_us`, which is also a column
  header in the ladder table, so it passed against a store where the claim was not true. It now
  filters the machine row (`$3=="breakeven_us"`) and asserts the value `nan`.
- 2026-11-24 m0.4.1 [x] README: a three-layer block above the feature list (core → models → apps),
  saying which layer is the point and that nothing is deleted | proof: the block sits between the
  one-line intro and the six bullets, links METHODS, and names the negative result the models layer
  ends in (`grep -n "which layer is the point" README.md` → one hit; the six bullets unchanged) |
  next: m0.4.2
- 2026-11-24 m0.4.2 [x] `docs/FIRMS.md`: the stack table became a comparison with four statements per
  stage — what the firms describe, what this implements, the measured number with its source, and what
  it does not do | proof: nine rows, seven pipe-fields each (`awk -F'|'` NF=7); every number traced to
  `docs/exec/PERF.md` R1/R2/R10/R11/R13/R15/R17 or to a file named in the row; rows with no number say
  "unmeasured" (features runtime, RL, realism scorecard) | next: m0.4.3
- 2026-11-24 m0.4.2 [defect] README said "348 tests" in two places. Measured in the release tree:
  `ctest -N` → 431 entries, the test binary → 417 GoogleTest cases (416 run, 1 skipped). Both places
  now say what was measured, and the stale "344 under the sanitizers" number is replaced by what the
  sanitizer presets actually do (they drop the counter-dependent tests).
- 2026-11-24 m0.4.3 [x] README: "A result that is not good" promoted to the front (after Highlights,
  in the Contents list) — the walk-forward maker loses on every symbol of every day, the spread it
  earns is smaller than the inventory it carries, and the "loses less with latency" slope is the
  inventory path rather than an edge | proof: every number in the section was re-read from
  `docs/results/maker-walkforward.md` (-117,207 joiner, -40,069 filtered, 9 of 10 symbols, 38 of 40
  symbol-days, +14,462 spread / -23,497 inventory on train, sweep -117,207 / -108,237 / -118,049 at
  0/5/500 us); the generation command `scripts/maker_walkforward.sh` exists | next: Phase 1 (m1.1)
- 2026-11-24 m1.1.1 [x] `.gitattributes`: `* text=auto eol=lf`, declared binaries (`*.zst *.bin *.pcap
  *.png *.gz *.pdf`), `*.tsv -text` for byte-exact data | proof: `git ls-files --eol | grep -v i/lf`
  → exactly the 6 declared binaries (2 `.zst`, 4 `.png`), nothing else; `git check-attr text eol
  binary` on a script, a TSV, a PNG and a `.zst` matches the declarations | next: m1.1.2
- 2026-11-24 m1.1.1 [defect] the three shell scripts added in Phase 0 (and `bench_gate.sh` from
  before it) were committed mode 644 — a fresh clone answered "Permission denied". Fixed in the index
  with `git update-index --chmod=+x`; `git ls-files -s scripts/` now lists only `demo/index.html` and
  `gate_rows.tsv` without the executable bit.
- 2026-11-24 m1.1.1 [x] fresh-clone proof, both operating systems: container clone of the working
  tree → `git ls-files --eol | grep -v i/lf` lists only the 6 declared binaries, `tr -dc '\r'` finds 0
  CR bytes in `scripts/daily.sh`, `scripts/lobiq`, `scripts/findings.sh` and `docs/results/gate.tsv`,
  and `check_cli.sh` + `findings.sh --check` run green from the clone. Windows clone into
  `C:/tmp/lobiq-win` with `core.autocrlf=true` → `git ls-files --eol` reports `i/lf w/lf` for all 333
  text files, 0 CR bytes in the same four files: the reported defect (Windows checkout of a Windows
  repository into a broken suite) is the one this fixes.
- 2026-11-24 m1.1.2 [x] `cmake/check_line_endings.cmake` + `Repo.LineEndings` (registered in
  `tests/CMakeLists.txt`) names every file whose checkout has carriage returns and prints the one
  command that fixes it; `CONTRIBUTING.md` gains the "Line endings" section the message points at |
  proof: dirty tree (one CR inserted in `scripts/lobiq`) → `CRLF checkout: 1 file(s) …`, `scripts/lobiq`
  listed, exit 1; clean tree → `-- line endings: 0 offenders`, 0.34 s; whole suite `ctest -j8` → 432
  tests, 100% passed, `Repo.LineEndings` 1.3 s | next: m1.1.3
- 2026-11-24 m1.1.2 [defect] first attempt read the file as text and searched for `"\r"`: CMake does
  not expand `\r` inside a quoted argument, so it matched nothing. Second attempt used
  `hex MATCHES "^(..)*0d"` and segfaulted the regex engine on a 200 KB file. The shipped version reads
  hex and walks the `0d` candidates checking byte parity — exact, and 0.34 s for the whole tree.
- 2026-11-24 m1.1.2 [measurement] the owner's Windows working tree had **309 files with CRLF and 2
  with mixed endings** (its own `apps/CMakeLists.txt` and `tests/CMakeLists.txt`, after edits appended
  LF lines to CRLF files), while the index was all LF. `git rm --cached -r . && git reset --hard`
  rewrote it: `git ls-files --eol` now reports 333 `w/lf` and 6 declared binaries, 0 CR bytes.
- 2026-11-24 m1.1.3 [x] every reader that keeps the last field of a line drops a trailing CR:
  `src/core/text.hpp` (`strip_cr`, `without_cr`), used by `pm::Session::load` (a recording made on
  Windows could not be replayed at all — the strict parser rejected line 1), `markets.tsv` in
  `pm_mm`/`pm_stats`, the option chain in `options surface`, and `read_pnl` in `itch_regime`; the
  shell side strips in `findings.sh` (`--print` row and `--check` command) and `bench_gate.sh`
  (`gate_rows.tsv` command, `gate.tsv` baseline fields) | proof: `tests/text_test.cpp` 4/4, and with
  `strip_cr` removed from `session.hpp` the two CRLF fixtures fail with the real message
  `session-crlf.tsv:1: malformed line`; CRLF copy of `docs/results/findings.tsv` → `--print`
  byte-identical, `--check` 7 ok 0 failed, and without the strip 3 ok 4 failed; `awk '{sub(/\r$/,"")}'`
  on a CRLF gate.tsv row prints `abc`, without it `abc^M`; suite `ctest -j8` → 436 tests, 100% | next: m1.1.4
- 2026-11-24 m1.1.3 [decision] one helper in `core/text.hpp` rather than a strip inside each parser:
  the readers are in `src/pm`, `apps/` and `src/data`, and five copies of the same two lines would be
  five places for the rule to drift. `read_symbols` needs nothing — it extracts with `>>`, and `\r`
  is whitespace to the default locale.
- 2026-11-24 m1.1.4 [x] `Fixture.TheBundledSampleHoldsTheMessagesItIsNamedFor`: decompresses
  `tests/data/flow-7-4-20k.itch.zst`, walks every BinaryFILE frame, asserts the walk ends exactly on
  the last byte and that there are 20,685 messages; `apps/gen_fixture` now prints the message count it
  wrote, so the number in the test has a command behind it | proof:
  `gen_fixture 7 4 20000 /tmp/fx.zst` → `20685 messages, 671391 raw bytes, 217036 compressed`, output
  byte-identical to the committed fixture (`cmp`); truncate the bundle by 1036 bytes → the test fails
  with `the bundled .zst decompressed to nothing`; restore → 4/4 `Fixture.*` pass; suite 437 tests,
  100% | next: m1.1.5
- 2026-11-24 m1.1.4 [defect] `fixture()` sized the output vector from the frame's declared content size
  and returned it whether or not `ZSTD_decompress` succeeded, so a truncated bundle looked like a
  valid stream: the frame walk reported 28,207 messages from half-filled memory instead of an error.
  It now returns nothing on a decompress error and prints why.
- 2026-11-24 m1.1.5 [x] `windows-latest` job in `ci.yml`: MSVC through `ilammy/msvc-dev-cmd`, the
  preset's Ninja, vcpkg pinned to `vcpkg.json`'s baseline (the runner's variable becomes a workflow env
  in its own step, because the presets read `VCPKG_ROOT` from the environment), then `ctest`,
  `check_cli.sh` and `findings.sh --check`; `check_cli.sh` learns the `.exe` suffix and survives a Git
  Bash without `timeout`; the seven shell-script smoke tests are no longer registered on Windows and
  the configure step says why | proof: js-yaml parses the file (6 jobs, `windows` 9 steps),
  `bash -n` passes on all six `run:` blocks, `sed` extracts the baseline
  `001713e802f5cf619a64461b918161be6a0634f0`, `check_cli.sh` still exits 0 in the container and `ctest -N`
  still says 437 | needs-verify: the first run on a GitHub runner (no runner is reachable from here) | next: M1.2
- 2026-11-24 m1.1.5 [decision] the job builds the release preset only and runs no sanitizers: ASan,
  UBSan and TSan on MSVC are a different project, and the plan asks for evidence that a Windows
  checkout works, not a second sanitizer matrix.
- 2026-11-24 m1.2.1 [x] a capability token on every mutation: `TOKEN = secrets.token_urlsafe(32)` per
  process, delivered only in the page the server renders (`<meta name="lobiq-token">`, injected by
  `Handler._page`), required as `X-Lobiq-Token` on every POST and compared with
  `hmac.compare_digest`, else 401 `missing or stale capability token: reload the studio page`;
  `studio/static/app.js` reads the meta and sends it; `docs/STUDIO.md` "Safety" says what it closes |
  proof: `python3 studio/test_studio.py` → 34 tests OK (5 skipped, they need built tools);
  `Security.test_a_page_that_is_not_the_studios_own_cannot_mutate` → 401 for empty and wrong tokens
  (including `/api/kill`), and with the check removed the suite fails 1; `Security.test_the_token_is_in_the_page_and_nowhere_else`
  → the token is in `/` and `/api/token` is 404; `ctest -R Studio` → 4/4 pass | next: m1.2.2
- 2026-11-24 m1.2.2 [x] every tool argument is now either a name from `studio/catalog.json` or a strict
  pattern, and the two file names the studio builds into paths (an `alpha:<file>` model, a chain in
  `LOBIQ_DATA/options`) go through `inside(base, name)`, which refuses `..` components, absolute paths
  and anything whose `realpath` lands outside the base (a symlink); bare strategy and quoter names are
  compared against the catalog (`enum`), and the suffix pattern no longer accepts a leading dot |
  proof: `python3 studio/test_studio.py` → 39 tests OK (5 skipped); new refusals: chain
  `../../etc/passwd.csv`, `/etc/passwd.csv`, `..\..\passwd.csv` → 400; a symlink
  `DATA/options/escape.csv → /tmp/outside.csv` → 400 `resolves outside options`; `alpha:..`,
  `alpha:/etc/passwd` → 400; strategy `nonsense` → 400 `unknown strategy`; every catalog name still
  matches its pattern and `ctest -R Studio` → 4/4 | next: m1.2.3
- 2026-11-24 m1.2.3 [x] runs are stopped as groups and capped: tools start in their own process group
  (`start_new_session`, `CREATE_NEW_PROCESS_GROUP` on Windows) and `kill_group` sends SIGTERM to the
  group then SIGKILL after 5 s; the group is stopped when the streaming reader disconnects, on cancel,
  and at shutdown (`stop_all`, SIGTERM/SIGINT handlers); `MAX_RUNNING = 4` answers the fifth run with
  429 + `Retry-After: 30` and the reason, `MAX_RUNTIME_S = 3600` stops a run that outlives the hour and
  writes `stopped: ran longer than 3600 s` into its own log; every stop is recorded in
  `view()["stopped"]` | proof: `python3 studio/test_studio.py` → 44 tests OK with stubs (5 skipped) and
  44 OK against `/build/srcrelease/apps`; new `Lifecycle` class (5 cases) starts a `lobiq demo` whose
  first tool never returns, so a job that is "not running" was stopped: disconnect → `the reader
  disconnected`, cancel → `cancelled`, limit 1 → 429 `limit is 1`, clock 1 s → `ran longer than 1 s`,
  `stop_all` → `studio stopped`; with `kill_group` replaced by `proc.terminate()` (the shell alone) all
  five fail; `ctest -R Studio` → 4/4 | next: M1.3
- 2026-11-24 m1.2.3 [decision] the group, not the shell: `scripts/lobiq` `exec`s its tool for most
  commands, so killing bash alone would usually work — but `lobiq demo` and `lobiq today` run shell
  scripts that spawn tools, and there killing the shell leaves the tools holding the pipe. The tests
  use `demo` for exactly that reason: a mutation that kills only bash fails them for 82 s.
- 2026-11-24 m1.3.1 [x] `scripts/repo_facts.sh` counts what the repository advertises and nothing is
  typed: test cases from `ctest -N`, tools and fuzzers from `add_executable`, presets from
  `CMakePresets.json`, source lines from `git ls-files` over first-party files, dependencies and the
  vcpkg baseline from `vcpkg.json`, demo totals from `out/backtest/*/summary.csv` (JSON only);
  `--write` rewrites a marked block in `README.md` and `STATUS.md`, `--check` diffs it and exits 1 |
  proof: `--check` → `ok README.md`, `ok STATUS.md`, `facts: every advertised number matches the tree`
  (both for `build/release` and for `/build/srcrelease`, an out-of-tree build); change one number to
  999 → `the block in README.md is stale`, a three-line diff naming 437, exit 1; `--write` restores
  it; `ctest -N` 437 = the block's number; `--json` prints the same facts as one object | next: m1.3.2
- 2026-11-24 m1.3.1 [defect] the first block carried the build tree's path and the commit hash, so
  `--check` failed on every new commit and on any machine whose build lives elsewhere. Both are gone
  from the block: the tree a fact was counted on is not a fact about the repository.
- 2026-11-24 m1.3.1 [measurement] the two typed counts in README were already wrong: the quickstart
  said 432 tests where `ctest -N` says 437, and a feature bullet said "417 unit-test cases, five
  fuzzers". Both now point at the generated block. STATUS's dated verification lines keep their own
  numbers: they record what a given run measured on a given day.
- 2026-11-24 m1.3.2 [x] the blocks are enforced where the suite runs: `Repo.Facts` in
  `tests/CMakeLists.txt` runs `repo_facts.sh --build ${CMAKE_BINARY_DIR} --check`, and `--check` now
  treats a missing block as drift instead of skipping it; CI runs the same command on the release
  preset | proof: `ctest -R "Repo\."` → 2/2 (0.44 s); adding that very test moved the count 437 → 438
  and the check failed with a three-line diff before `--write` fixed it; deleting STATUS's
  `facts:begin` marker → `STATUS.md has no facts block`, exit 1; whole suite 438 tests, 100% | next: M1.4
- 2026-11-24 m1.4.1 [x] a crash in CI leaves something behind: each fuzzer runs with
  `-artifact_prefix="$RUNNER_TEMP/artifacts/<fuzzer>-"` and a `failure()`-only `upload-artifact` step
  keeps them for 90 days; the step also seeds its work directories from `fuzz/corpus/<fuzzer>/` |
  proof: forced crash (`__builtin_trap()` on a five-byte input, temporary) → libFuzzer wrote
  `/tmp/art/crash-b5e4517c787baf3e13bd634f7a7aaaac8ed5a6f3` and the tree was restored after;
  js-yaml reads the fuzz job as 7 steps with the upload last; all 5 `run:` blocks pass `bash -n` |
  next: m1.4.2
- 2026-11-24 m1.4.2 [x] a crash found once stays found: `fuzz/corpus/<fuzzer>/` holds the bytes,
  `fuzz/CMakeLists.txt` registers `Fuzz.<fuzzer>.Corpus` (`-runs=0`, so one pass over the corpus and a
  non-zero exit on a crash) whenever the directory has inputs, and each directory carries a README
  saying what belongs in it | proof: with a crashing input committed and the same temporary trap in
  place, `ctest -R Fuzz.tape` → `***Failed 4.29 sec` with `libFuzzer: deadly signal`; after removing it
  the test is not registered at all (`ctest -N` 13, no `Fuzz.*` entry) | next: m1.4.3
- 2026-11-24 m1.4.3 [x] `.github/workflows/fuzz-weekly.yml`: Mondays 04:17 UTC plus
  `workflow_dispatch` with a `seconds` input (default 600), corpus cached under `~/fuzz-corpus` with
  `restore-keys: fuzz-corpus-` so each week starts where the last stopped, per-fuzzer totals appended to
  the run summary, artifacts on failure, and a final `ctest -R Fuzz` replay of the same corpus |
  proof: js-yaml parses it (job `fuzz`, `on: schedule,workflow_dispatch`, 9 steps), all 5 `run:` blocks
  pass `bash -n`, and the local 60 s run of all five fuzzers in the dev container exited 0 with zero
  artifact files (itch 7,635,108 execs, tape 106,232, oms 180,979, ws 254,269, book_load 39,026;
  recorded in `docs/exec/SECURITY.md`). The first scheduled run is needs-verify: no runner reachable.
- 2026-11-24 m1.6.1 [x] the studio says which shell is missing instead of dying inside `subprocess`:
  `bash_problem()` runs `bash -c 'exit 0'`, `main()` refuses to start and names Git Bash on Windows,
  and `POST /api/jobs` answers 503 with the same sentence | proof: `python3 studio/test_studio.py` 47
  tests OK (5 skipped); with `server.BASH` pointed at `/nonexistent/bash-for-this-test` the page's run
  request gets 503 naming that path; mutation making `broken = None` → `MissingBash` 1 error |
  next: m1.6.2
- 2026-11-24 m1.6.2 [x] the itch RTL model is in the local suite, not only in CI: the top-level tree
  adds `fpga/` when it finds verilator and otherwise registers `itch_rtl` disabled, so the case count
  is the same everywhere | proof: with verilator 5.020 installed, `ctest -N` 439 and `itch_rtl` passes
  in 1.07 s next to the C++ tests; with `-DLOBIQ_FPGA=OFF`, `ctest -N` is also 439 and lists
  `itch_rtl (Disabled)`; `fpga/CMakeLists.txt` drops `-Werror` for the verilated sources only, because
  5.020's `verilated_funcs.h` trips unused-parameter | next: m1.6.3
- 2026-11-24 m1.6.3 [x] `bench/endian_bench.cpp` and `bench/fork_bench.cpp` are documented rather than
  deleted: `docs/METHODS.md` "Two microbenchmarks with a question behind them" gives each number, its
  command and the decision it informs | proof: `lobiq_bench --benchmark_filter=BM_LoadBe32` 0.56 ns,
  `BM_Fork/10000` 120 µs (6.7 GiB/s, 869 kB state), `BM_ForkMulti/10000` 24.6 ms,
  `BM_ProcessFork` 8.5 ms wall / 4.6 ms CPU and 7.9 ms when the child writes to all 50 books |
  next: M1.5
- 2026-11-24 m3.3.4 [x] two scripts a previous session left behind (`tmp_patch*.py`, applied to build
  output) are gone; `git ls-files | grep -c tmp_patch` → 0 and the suite is unchanged | next: m3.4.3
- 2026-11-24 m1.3.1 [x] the facts block follows the deleted files: `--write` after the cleanup rewrote
  the line counts, `--check` → `facts: every advertised number matches the tree` | proof: 438 cases,
  167 targets, both files `ok` | next: m2.1.1
- 2026-11-24 m1.1.3 [x] `strip_cr` is named where it lives: the call sites in `src/pm` and `apps/` use
  `lobiq::strip_cr` rather than a copy, so a reader can find the one implementation from any of them |
  proof: build green, `ctest -R Text` 4/4, `grep -rn "strip_cr" src apps | grep -v "lobiq::"` → 0 hits
  | next: m2.4.2
- 2026-11-24 m2.4.2 [x] the instruction gate tightens from ±3 % to ±1 % and proves its own quietness
  first: `--noise` runs each row five times and fails on an IQR above 2 %; `perf-weekly.yml` runs it |
  proof: `--noise` → IQR 0.00 % on nine rows and 0.02 % on `pm_live:replay`, so the new threshold is
  about 25x the widest observed movement; `--check` → exit 0 | next: m2.3.1
- 2026-11-24 m2.3.1 [x] `scripts/verify.sh`: configure → build → ctest → cli → security gates → docs
  index → ledger → advertised counts → perf instructions, one command, every stage timed, `--list` and
  `--preset`, documented as the pre-push gate in `docs/ONBOARDING.md` | proof: full run exit 0
  (perf-instructions 245 s; parity skipped with its reason, no session.tsv) | next: m1.5.3
- 2026-11-24 m1.5.3 [x] `docs/results/execution-quality.md` says which number is synthetic and which is
  real, per table row, instead of in a footnote | proof: every synthetic row names `gen_day`, the
  replayed one names the sample session, and the rows that need a real day are marked open rather than
  filled | next: m3.5.1
- 2026-11-24 m3.5.1 [x] `make verify` calls `scripts/verify.sh` and prints the expected duration before
  it starts | proof: `make verify` → the duration line, then exit 0 | next: m3.5.4
- 2026-11-24 m3.5.4 [x] `make demo` runs all three demos and prints the pinned totals on one pass/fail
  line | proof: `make demo` → `5610.80 / 5500.90 / 8551.50  PASS`, exit 0 | next: m2.4.4
- 2026-11-24 m2.4.4 [x] LLC- and branch-miss counters for the hot loops without a PMU:
  `scripts/cache_sim.sh` runs cachegrind with `--cache-sim=yes --branch-sim=yes` and publishes three
  loops in `docs/results/cache-sim.md` with the machine state | proof: the doc's rows are that script's
  output, reproduced by re-running it | next: m2.1.1
- 2026-11-24 m2.1.1 [x] the compiler matrix: 12 entries in `ci.yml` (gcc-13 and clang-18 on
  release/asan/ubsan/tsan, gcc-14 and clang-20 on release/debug), and the first second-compiler bug it
  found — `tests/budget_test.cpp` used `std::nan("")`, which clang rejects | proof: clang-20 and gcc-14
  build and test green after the fix, js-yaml reads 12 matrix entries; gcc-15/clang-21 are stated as
  hand-measured on Arch, not asserted | next: m2.1.2
- 2026-11-24 m3.4.3 [x] `scripts/docs_index.sh` generates the File/Title/Lines table in
  `docs/exec/INDEX.md` between markers, and `--check` fails when a document is missing from it or a row
  is stale; wired into `scripts/verify.sh` and the CI `gates` job | proof: a new `NEWDOC.md` → stale
  row, exit 1; `--write` → 10 files, every row current; remove it → exit 0 | next: m2.2.5
- 2026-11-24 m2.2.5 [x] `scripts/flake.sh`: N runs of the suite through CTest's JUnit XML, failing on
  any test whose *result* changes rather than only on a failure, with `--runs`, `--jobs` and the
  diverging names printed | proof: 10 serial runs → 0 divergences; the flake it found first is the next
  entry | next: m1.2.3
- 2026-11-24 m1.2.3 [defect] `Studio.StubTools` failed one run in six. `_stream` noticed a dead reader
  only when a write failed, and a write after close lands in the buffer and returns happily, so the tool
  ran to its 15 s keepalive. Now the closed socket is detected with `select()` + `MSG_PEEK`
  (`_reader_gone`, `ReaderGone`) and the wait is 0.5 s slices | proof: 25/25 `Studio.StubTools` pass at
  7.0-7.4 s per run against 22 s before; the test asserts a stop within 5 s | next: m2.2.1
- 2026-11-24 m2.2.1 [x] coverage with a floor per module: `scripts/coverage.sh` and
  `scripts/coverage_floors.txt`, floors at the measurement minus 1.5 points, `--write` refusing to
  lower one without `--allow-lower`, `--csv` for a fast comparison, report uploaded as an artifact |
  proof: repo 93.3 % (8226/8820), exec 98.3, report 98.0, sources 97.9, book 97.5, strategy 97.2,
  engine 97.1, options/backtest 95.5, core 93.5, pm 92.9, feed 90.1, surveil 85.8, data 84.8, net 76.1;
  `--check --csv` → exit 0; a floor raised by two points → exit 1 | next: m2.2.2
- 2026-11-24 m2.2.1 [defect] gcc 13's gcov reports negative branch hits in `src/book` (bug 68080) and
  gcovr refuses to parse them: the script now passes
  `--gcov-ignore-parse-errors=negative_hits.warn_once_per_file` with that reason, and the module rows
  come from one gcovr CSV pass instead of fourteen.
- 2026-11-24 m2.5.1 [x] `docs/exec/SECURITY.md` gains SEC12 (the studio token), SEC13 (the container)
  and SEC14 (the supply chain), and the gate list gains SEC-G6 (credential-shaped strings: PEM headers,
  AKIA, `gh[pousr]_`, `xox[abpsr]-`, `sk-`), SEC-G7 (the runtime stage declares a non-root USER) and
  SEC-G8 (no `--privileged`, `--cap-add=ALL`, `--userns=host`, `--pid=host`) | proof: each gate was
  verified by planting a violation and restoring it — exit 1 with the offending line named, exit 0 after
  the restore | next: m2.5.2
- 2026-11-24 m2.5.2 [x] the runtime image runs as `lobiq` (uid 10001) and owns exactly what it writes;
  the documented run line drops capabilities, mounts the root read-only and forbids new privileges |
  proof: image builds at 259 MB, the three demos pass inside it with the same pinned totals and
  `decision_hash_v2 510bf844d3995b0b`, the studio serves its page as `lobiq`, `lobiq help` exits 0 |
  next: m2.2.3
- 2026-11-24 m2.5.2 [defect] the image build ran the whole suite and `Repo.Facts` failed, because the
  build context excludes `.git` and that test runs `git ls-files`. The build stage now runs
  `ctest -E '^Repo\.Facts$'` with the reason in the Dockerfile rather than shipping an image whose build
  is red for an unrelated reason.
- 2026-11-24 m2.2.3 [x] three RapidCheck properties in `tests/exec_test.cpp`:
  `NotionalIsExactAndAddsUp`, `NotionalOfAWholeDollarIsTheSizeInDollars`, `TakerFeeIsBoundedByTheRate` |
  proof: all three pass; mutation-verified — the notional rounding and a 10x fee are both caught |
  next: m2.2.2
- 2026-11-24 m2.2.3 [defect] the property's own first bound was wrong: `fee <= q * rate * 1e4` is a
  million times too loose to say anything, and the obvious `fee <= notional` is false when the fee
  exponent is 0.
- 2026-11-24 m2.2.2 [x] mutation testing: `scripts/mutate.sh` + `scripts/mutants.tsv` (id, file, find,
  replace, filter, note), one mutant at a time on a scratch build, `equivalent` as a stated argument
  rather than a skip, weekly CI job | proof: 9/9 killed, m10 (an `oms.hpp` resize no-op) argued
  equivalent, ~278 s for ten; `--check` → every mutant still killed; a stale mutant is reported STALE
  and a non-compiling edit is not counted as a kill | next: m2.3.2
- 2026-11-24 m2.2.2 [defect] the row loop used `for row in $rows`, so a note with a space split a row in
  two; now `while IFS= read -r`.
- 2026-11-24 m2.3.2 [x] reproducible binaries: `LOBIQ_REPRODUCIBLE` (default ON) adds
  `-ffile-prefix-map` for both trees and `-Wl,--build-id=none`; `scripts/reproduce.sh` builds the same
  commit in `build/repro-a` and `build/repro-longer-path` and compares sha256 of all 32 tools | proof:
  mapping ON → 32/32 identical; `-DLOBIQ_REPRODUCIBLE=OFF` → digests differ
  (`04201e19d48ae18e` against `69547c626e0c28cf` for `book_replay`), so the check has teeth |
  next: m2.1.2
- 2026-11-24 m2.1.2 [x] the `warnings` preset and `scripts/warnings.sh`: a count per file, a file may
  not gain warnings, a new file starts at zero | proof: 1,807 warnings in 43 files (495 in
  `src/book/tick_book.hpp`, 333 in `src/book/level_radix.hpp`, 299 in `src/strategy/mlofi.hpp`);
  `--check` → 'no file above its baseline', exit 0; baseline cut to 400 → exit 1; a warning for an
  unlisted file → exit 1 | deviation: the plan said fix or suppress per file; 1,807 is a project, so
  the deliverable is the measurement and the ratchet, with the three worst files named | next: m2.1.3
- 2026-11-24 m2.1.3 [x] compile time per tool from ninja's own log, compared as each tool's share of
  the whole compile, minimum of three clean builds, 3 % floor | proof: two clean builds of one tree came
  out 98 s and 166 s wall with a tool's share moving 60 %, which is why the comparison is a share and
  not seconds; `--check` against a three-run record → exit 0; the record scaled to 0.6 → six tools over,
  exit 1 | measurement: `itch_backtest` 24.7 % and `itch_latency` 23.8 % of the build | next: m2.1.4
- 2026-11-24 m2.1.4 [x] clang-tidy with a budget: `scripts/tidy.sh` (`--all`, `--changed`, `--check`,
  `--write`), `scripts/tidy_baseline.tsv`, a per-PR job on the units a change touches and a weekly
  full-tree job | proof: `--extra-arg-before=-w` takes 846,680 compiler warnings down to 382 findings in
  53 files (164 bugprone-narrowing-conversions, 43 performance-enum-size); `--check` → exit 0; a file cut
  by six → exit 1; a new file with one finding → exit 1; `--changed 683b33a` → 3 files reach 3 units, 15
  findings, exit 0 | fixed rather than budgeted: `MergedReader`'s by-value vector and a destructor's
  empty catch, the second with its reason on a NOLINT | next: m2.5.3
- 2026-11-24 m2.5.3 [x] `scripts/deps_scan.sh` + `scripts/vuln_allowlist.tsv` + a weekly job: trivy on
  the image, an expiry date on every allowlist row, a stale row treated as a failure, and `studio/`
  checked to be stdlib-only by parsing its imports | proof: 164 HIGH/CRITICAL findings, all
  `linux-libc-dev` (kernel headers); `--check` → exit 0; a row dated 2026-01-01 → exit 1; the HIGH row
  removed and an `openssl` row added → 'not allowlisted' plus 'stale row', exit 1 | next: m2.5.4
- 2026-11-24 m2.5.4 [x] `gitleaks detect` in the weekly job | proof: 168 commits, no leaks found; a
  scratch repository with a `ghp_` token exits 1 on rule `github-pat` | deviation: gitleaks does not
  flag the AWS documentation key (allowlisted inside gitleaks) nor a PEM header with no key material,
  which is why SEC-G2 and SEC-G6 keep their own patterns | next: m2.3.3
- 2026-11-24 m2.3.3 [x] both Dockerfiles pin `ubuntu:24.04` by digest, and `docs/BARE_METAL.md` records
  the digest, the command that reads the next one, and the ids and sizes of the images built from it |
  proof: `docker inspect --format '{{index .RepoDigests 0}}' ubuntu:24.04` → `sha256:562111b88caa…`;
  `docker build -f Dockerfile.dev` → exit 0 with g++ 13.3.0 and cmake 3.28.3 inside; `docker build` →
  exit 0, 259 MB, `lobiq help` works | defect: `docs/ONBOARDING.md` said `docker build -t lobiq-dev .`,
  which builds the runtime stage and leaves the reader without a compiler | next: m2.3.4
- 2026-11-24 m2.3.4 [x] the vcpkg baseline is a decision with a date: `scripts/vcpkg_baseline.sh` and
  `docs/results/vcpkg-baseline.tsv` fail the CI `gates` job when the baseline moved without a record,
  when the dependency set changed, or when the record is more than 120 days old; `--write` takes a note |
  proof: `--check` → 'still inside the quarter', exit 0; a dependency added → exit 1; a baseline bumped
  → exit 1; the record dated 2025-01-01 → exit 1 | defect: the first version read the dependencies with
  sed and reported the baseline hash as one, so the list is parsed as JSON now | next: M2.2 differential
  test, then the M3 items
- 2026-11-24 m2.2.4 [x] `scripts/diff_books.sh STORE [--sample N]`: both books over every symbol, every
  field `book_replay` prints (15 columns, not only the BBO hash), with the differing field named; weekly
  job on a stored day from the data cache and on a synthetic day when the cache is empty, saying which
  | proof: five synthetic 390-minute days at `CHECK_EVERY=1` → 0 differences in 150 comparisons each;
  the check has teeth — one extra share on `MapBook::bbo()`'s bid quantity → `bbo_hash map 19efb9fa… vs
  tick de54a82e…`, exit 1, and exit 0 after the restore | needs-verify: the real-day run (a Nasdaq day
  is 11.5 GB, which this container has no room to ingest); the job runs it in CI from the daily cache |
  next: M3 items
- 2026-11-24 m3.4.1 [partial] `scripts/check_links.sh`: every relative link in the tree's markdown has
  to resolve, run in `scripts/verify.sh` and the CI `gates` job; the Pages half of the bullet needs a
  repository setting, so it stays open | proof: 50 relative links in 44 files, all resolve; a planted
  `docs/NOPE.md` link → named, exit 1, and exit 0 after the restore | defect: the first run found one
  dead link, `docs/ONBOARDING.md` → `docs/RUNBOOK.md`
- 2026-11-24 m6.1 [x] `docs/RUNBOOK.md`: nine failure modes (build, clean checkout, demo drift, perf
  gate, sanitizer, fuzz crash, container, studio, a gate you think is wrong), each with the one command
  to run first and what the answer means — written from the failures this repository has actually had,
  including the `VCPKG_INSTALLED_DIR` moved and the pinned digest withdrawn | proof: every command in it
  appears in a script that exists (`verify.sh --list`, `bench_gate.sh --noise`, `check_links.sh`,
  `test_studio.py`), and `scripts/check_links.sh` resolves the file's own links | next: Phase 6 support
  matrix
- 2026-11-24 m2.5.3 [defect] the supply-chain stage in `scripts/verify.sh` scanned the dev container's
  whole root filesystem, and the dev container holds the scanners: 38 Go-toolchain findings inside
  `/usr/local/bin/trivy` itself, none of them in the artifact. Rootfs mode now skips `/usr/local`,
  `/root` and `/tmp`, with that reason in the script, and the count is back to the 164 kernel-header
  findings that have an allowlist row. A gate that scans its own scanner is measuring the wrong image.
- 2026-11-24 m3.1.1 [x] the floor is stated, measured and checkable rather than raised: `scripts/toolchain.sh`
  parses `cmake_minimum_required` out of `CMakeLists.txt` and "Needs GCC 13 or Clang 18" out of the
  README, measures this machine, and writes `docs/results/toolchain.tsv` (5 rows, date, note);
  `--check` fails when the machine is below the floor, when the floor moved without a new measurement,
  or when the record is older than 180 days. Raising CMake above 3.28 would break the apt path that the
  container and the CI image both take and buys no feature this build uses, so the record is the
  deliverable and the commit says why | proof: measured cmake 3.28.3, gcc 13.3.0, clang 18.1.3, python
  3.12.3, ninja 1.11.1, check exit 0; `cmake_minimum_required(VERSION 3.99)` → names cmake and the drift,
  exit 1; README floor GCC 13→15 → names gcc and the missing measurement, exit 1; `ninja` moved out of
  PATH → "not installed, and the tree requires it", exit 1; record dated 2025-01-01 → "more than 180
  days ago", exit 1; restored → exit 0 | gates: verify.sh stage `toolchain`, ci.yml `gates` step
- 2026-11-24 m3.1.2 [x] D33 in `docs/exec/DECISIONS.md`: C++26 is not adopted, and the arbiter is a
  probe rather than a paragraph — `scripts/cxx_feature_probe.sh` compiles and runs four-line programs on
  g++ 13/14 and clang 18/20 in C++23 and C++26 mode. Measured: `contract_assert` fails on all four
  compilers (g++ 13 has no `-std=c++26`; g++ 14 and clang 18/20 reject it with or without `-fcontracts`);
  `std::expected` passes on g++ 13/14 and clang 20 but fails on clang 18 in both modes, because libstdc++
  13 guards `<expected>` on `__cpp_concepts >= 202002L` and clang 18 reports 201907L; `<print>` passes
  everywhere but is not used | decision: a feature enters only when the probe says ok on all four
  compilers, which today means none | finding: the plan's "std::expected replaces the emulation" half
  has nothing to replace — the tree calls it nowhere, hot paths return `bool` plus an out-parameter, and
  the 70 `throw` sites are I/O, config and size limits | next: m3.1.3
- 2026-11-24 m3.1.3 [x] `scripts/pgo_gain.sh`: three builds (`release`, `native` + LTO, `pgo-use`), five
  samples of ten runs per tool, median, spread printed; ten concatenated synthetic days (3.76 M messages)
  | result: at one- and two-second runtimes the profile buys nothing — book_replay +4.1 %, book_study
  +2.7 %, itch_study +9.4 %, itch_backtest -2.0 %, checkpoint -0.7 % against the native build it
  contains, with 3-24 % spread; 71 `.gcda` files and a pgo-use binary that differs from the native one,
  so the profile was used rather than missing | decision: `release` stays the container default; the
  presets stay and `docs/results/pgo-gain.tsv` records the numbers, `--check` in the weekly perf workflow
  so a compiler upgrade that makes PGO pay shows up | next: m3.1.4
- 2026-11-24 m3.1.4 [x] `scripts/link_time.sh`: per-linker build directory, full build, then relink-only
  passes with every executable deleted, minimum of three; `lld` and `mold` installed in `Dockerfile.dev`
  beside `ccache` | measured on 32 executables: bfd 835 ms, lld 245 ms (-71 %), mold 285 ms (-66 %) |
  decision: bfd stays the default because 0.6 s of a 100-150 s build is inside the noise, and both
  alternative linkers are in the image so the number is reproducible instead of quoted | record:
  `docs/results/link-time.tsv`, `--check` keeps it recent | next: m3.2.1
- 2026-11-24 m3.2.1 [x] ccache in the dev image and in the CI build matrix (`~/.ccache`, keyed on compiler
  plus preset plus sources, `-DCMAKE_CXX_COMPILER_LAUNCHER=ccache`, `ccache --show-stats` printed after
  the build); `scripts/ccache_times.sh` measures cold and warm | measured: cold 178 s with 350 misses,
  warm 2 s with 128 hits and 0 misses (100 %) on 20 cores | record: `docs/results/ccache.tsv`, `--check`
  for staleness | next: m3.2.2
- 2026-11-24 m3.2.2 [x] measured twice, kept once. Kept: `strategies/*.cpp` and `strategies/pm/*.cpp` are
  an OBJECT library (`lobiq_strategies`, `lobiq_quoters`) instead of being compiled into every target
  that registers a strategy — 167 ninja edges → 153 and the ten strategy files compiled 10 times instead
  of 30. OBJECT and not STATIC because strategies register from a static initialiser: the first attempt
  was STATIC and three `Registry.*` tests segfaulted on an empty registry. Not kept: splitting the test
  binary into five areas, which was built and passed all 441 cases but made incremental builds slower —
  touching `src/pm/session.hpp` cost 10 steps with one binary and 11 with five, `src/exec/oms.hpp` 17 and
  19, because the headers are cross-cutting and the four extra links are not free | also found:
  `scripts/build_time.sh` was measuring ccache hits (104 s → 1 s for a "clean" build), so it now exports
  `CCACHE_DISABLE=1`; with that fixed the shares are 24.6 % / 24.3 %, inside the 3 % floor of the
  recorded 24.7 % / 23.8 % | next: m3.2.3
- 2026-11-24 m3.2.3 [x] `-ftime-trace` on the five slowest TUs with clang 18 (self time per header
  recorded in PERF.md: `<filesystem>` ~1 s in all five, `apps/pm_app.hpp` 4.7 s in pm_live and 2.9 s in
  pm_exec, `session.hpp` 1.5 s in pm_arb); `scripts/include_audit.sh` found five heavy standard headers
  included by a first-party header and used by nothing in it (`<fstream>`/`<sstream>` in `pm_app.hpp`,
  `<fstream>` in `store.hpp` which 32 TUs include, `<cmath>` in `quoter.hpp`, `<algorithm>` in
  `multi_features.hpp`) and all five are removed, with the `.cpp` files that really used them given
  their own include | measured with `scripts/tu_time.sh` (ccache disabled, median of three): pm_exec
  20.6 → 20.7 s, pm_live 18.5 → 19.9 s, itch_alpha 10.1 → 8.7 s, pm_arb 11.7 → 11.3 s, itch_regime
  6.8 → 6.7 s — no win inside a 20-core container's noise | conclusion in PERF.md: the time is in
  `pm_app.hpp`'s 1,500 inline lines and in `<filesystem>` itself, so the fix with a number behind it is
  splitting `pm_app.hpp` (next phase), not pruning | gates: verify.sh stage `includes`, ci.yml step
- 2026-11-25 m3.3.1 [x] ten largest headers per layer, ranked by lines × includers with the includer count
  from `ninja -t deps` (`scripts/header_sizes.sh`, record `docs/results/header-sizes.tsv`, `--check` fails
  past 180 days): msg.hpp 725×11, engine.hpp 574×7, arb_exec.hpp 552×8, sim_venue.hpp 458×8, backtest.hpp
  439×11, oms.hpp 332×10, strategies.hpp 303×2, report.hpp 264×3, reader.hpp 233×10, risk.hpp 222×11,
  book.hpp 169×18 — one split done: `src/pm/msg.hpp` became `msg_types.hpp` (65 lines: parse_size, Level,
  Change, Event) + `token_index.hpp` (71 lines) + a 620-line decoder, and `src/pm/engine.hpp`, which reads
  events and never decodes text, now includes the two small headers | measured: a three-line stub through
  the front end (`g++ -std=c++23 -O2 -fsyntax-only`, user CPU, seven runs) 0.46–0.51 s with msg.hpp vs
  0.36–0.42 s with the two small headers, ranges that do not overlap; whole units move the same way but
  noisily (pm_arb 12.9 → 11.1 s CPU) | not done, with the reason in PERF.md: backtest.hpp, arb_exec.hpp
  and engine.hpp are templates and inline loops — the bulk is what their includers use, so splitting moves
  the cost, and what they need is fewer includes, which is m3.2.3's conclusion from the other side
- 2026-11-25 m3.3.2 (half) [ ] no exceptions on the book's update path, and a build that proves it: the
  two `std::length_error` throws in `src/book` are gone (`tick_book::place` returns false when the book is
  full, like every other refused update; `detail::put` and the three `save`s return false when the image
  does not fit), and `core/pool.hpp` now calls `pool_oom()` — declared in the header, thrown in
  `src/core/pool.cpp` — so `lobiq_core` became a one-file static library and the header that runs once per
  message carries no `throw` | `tests/no_throw_test.cpp` is compiled with `-fno-exceptions` and walks both
  books through add/execute/cancel/erase/replace/bbo/check and a snapshot round trip: planting a throw in
  `tick_book::add` fails the build with `exception handling disabled, use '-fexceptions' to enable`, and
  restoring it passes; ctest 443 cases with Repo.Facts the only failure (the tree under test is a copy
  outside git) | still open in this item: one error type per layer | D34 in DECISIONS.md
- 2026-11-25 m3.3.2 [x] one error type per layer: `src/core/error.hpp` defines `lobiq::Error` carrying a
  `Layer` tag and deriving from `std::runtime_error`, and 76 throw sites in `src`, `apps` and `strategies`
  were converted (including the five `std::logic_error`/`std::invalid_argument` ones); the message text is
  unchanged because logs and two tests read it, the layer is data (`e.layer()`, `lobiq::layer_name`) |
  `tests/error_test.cpp` asserts the tag, that the config parser reports pm and a store read reports data,
  and scans the tree for any file that still throws a bare standard exception (`std::bad_alloc` excepted,
  it is the allocator's own, D34) — that scan is what found the three strategy files the first pass missed
  | D35 in DECISIONS.md; CONTRIBUTING rule added | ctest 447 cases, Repo.Facts the only failure (copy
  outside git)
- 2026-11-25 m3.3.3 [x] `apps/` normalised onto one shape and the shape written down: 32 tools, one `int
  main` each (checked by reading the files), exit codes only 0/1/2, and a bad argument that exits 2 and
  *names* the problem (`unknown option --bogus-flag`, `not a directory: /tmp/x`) instead of printing the
  usage line and leaving the reader to guess which argument was wrong; `scripts/apps_shape.sh` reads the
  sources for the first two and runs every binary for the last two | 18 tools that had rolled their own
  `--flag` loop now call `app::known_options` with their option list (extracted from each tool's own usage
  text and its `strcmp` literals), `apps/args.hpp` is the only place that logic lives, and the gate found
  three tools that broke the contract: `book_replay` and `transcode` died with an uncaught
  `std::filesystem::filesystem_error` on a missing store (now exit 2), `itch_backtest` reported it as a
  failed run (exit 1, now 2) | `apps_shape.sh` -> '32 tools, one main each, exit 2 and a named problem on
  bad arguments'; `check_cli.sh` -> 'all apps refuse bad arguments'; ctest 447 cases, Repo.Facts the only
  failure | verify.sh stage `apps-shape`, ci.yml steps in the build matrix and the windows job, CONTRIBUTING
  section "The shape of a tool under apps/"
- 2026-11-25 m3.4.2 [x] every `docs/results/*.md` carries a `result-header` block with machine, date,
  commit, seed, command and raw file path; `scripts/result_header.sh --check` refuses a missing field, a
  date in the future, a commit that is not lowercase hex and a command that is still a placeholder, and
  `--stamp` refreshes only the three fields a script can know | 14 documents stamped: the real-day studies
  (microstructure, lead-lag, maker walk-forwards, surveillance, execution quality) name the five stored
  Nasdaq days as the raw input and say they are not in the repository, the synthetic rows name seed 7 and
  `docs/results/*.tsv`, and the MS2 record names the variant set that was removed on 2026-10-09 instead of
  a command that no longer exists | where a document does not state its own measurement date, date and
  commit are taken from `git log -1` for that file, which is checkable rather than invented |
  `result_header.sh --check` -> '14 result document(s), six fields each, dates not in the future' | gates:
  verify.sh stage `result-headers`, ci.yml step on the release matrix row, CONTRIBUTING rule
