# Status

v1.8 (2026-11-23), on bare-metal Arch Linux. Nothing is open ([plan.md](plan.md));
what is deliberately left out is listed there under "Not planned". Changes per version: [CHANGELOG.md](CHANGELOG.md).
The research-phase log is in
[STATUS-research.md](https://github.com/Yash-Awasthi/lobiq/blob/research-archive/archive/docs/STATUS-research.md) at the research-archive tag.

## What runs

Nothing runs on its own: no service, scheduled task or logon hook. The recorders were stopped on
2026-10-11; their recordings stay in `~/data`. To record again, start them by hand (stop with
Ctrl-C or SIGTERM):

    scripts/pm_supervise.sh ~/data/pm --cap-gb 50 --per-tag 8
    scripts/pm_live_supervise.sh ~/data/pm-live --record-cap-gb 20 --port 8088 --seconds 21600

On GitHub, CI builds and tests every pull request; on master it also publishes the container image
(`ghcr.io/yash-awasthi/lobiq`) and the demo reports (https://yash-awasthi.github.io/LobIQ/); a `v*`
tag publishes a release with Linux binaries.

## By the numbers

<!-- facts:begin (scripts/repo_facts.sh --write) -->
| what | count | how |
|---|---|---|
| test cases | **448** | `ctest -N` on the configured tree |
| tools | **32** | `add_executable` in `apps/CMakeLists.txt` |
| fuzzers | **5** | `add_executable` in `fuzz/CMakeLists.txt` |
| CMake presets | **11** | names in `CMakePresets.json` |
| source lines | **41946** | `git ls-files` over first-party sources |
| dependencies | **6** | `vcpkg.json`: gtest, benchmark, zstd, lz4, zlib-ng, rapidcheck, pinned to `001713e` |

`scripts/repo_facts.sh` counted these; no number above is typed by hand. To move one, change the
tree and run `scripts/repo_facts.sh --build build/release --write`.
<!-- facts:end -->

The `windows` job is the owner's own OS: `windows-latest`, the release preset, MSVC through
`ilammy/msvc-dev-cmd`, the vcpkg baseline from `vcpkg.json`, then `ctest`, `scripts/check_cli.sh` and
`scripts/findings.sh --check`. **needs-verify:** the first green run: the job was written and its YAML
and every `run:` block validated offline (`tests/ci_jobs.sh` counts 11 jobs and checks the `windows`
one; `bash -n` passes on every block), but it has not executed on a runner yet. Seven shell-script
smoke tests are not registered on Windows because the scripts name binaries without the `.exe` suffix;
`tests/CMakeLists.txt` prints that at configure time.

## Verification (2026-11-23, container, v1.8 execution work)

Ubuntu 24.04 in the repository's dev container, GCC 13, release preset, `-Werror`: 416 tests pass
(one skip, `PerfCounters` needs a PMU), `Studio.EndToEnd` and `LobiqCli.SyntheticDay` included, and
the pinned demo totals are unchanged: 5610.80 / 5500.90 / 8551.50. `scripts/check_cli.sh` clean with
`itch_latency` added. The tree was verified from an LF copy because a Windows checkout
(`core.autocrlf=true`) makes nine of those tests fail on `bash\r` before any change is involved; the
same CRLF also makes `data/sample/**/*.tsv` parse as malformed, and converting the `.zst` files
corrupts the bundled recording — do not.

Execution numbers on the synthetic day (QRSIM, 20,000 shares, wide `kill_loss`): TWAP 588 children at
1.08% of printed volume, POV and Almgren-Chriss (lambda 0.01) 400 and 401 at the same participation,
all with zero rejects and the parent completed. Their shortfall sign is that day's drift, not a result
about the market. The latency ladder is flat below 250 us on that day because `gen_day` prints about
16 events/s; it needs a real day (~36k events/s) to bend. Six defects were found and fixed by this
verification, three of them in the new code and three latent (the loss kill switch retried 82,501
orders after it had already frozen the run); the record is in [plan.md](plan.md).

## Verification (2026-10-31, CI, master after the forecasting models and the rename)

GitHub Actions on master (491e541): 410 tests under GCC and Clang in the debug and release presets,
406 under ASan, UBSan and TSan (the allocation test is left out under sanitizers), including
`Research.SyntheticDays` (every forecasting tool on full and thirty-minute synthetic days),
`Options.SyntheticChain`, `LobiqCli.SyntheticDay` and `Studio.EndToEnd`; perf gate (instruction counts
on the hot paths within limits), security gates, FPGA simulation, fuzzers 60 s each, and the image
with its pinned demo totals. Hot paths are unchanged, so the bare-metal figures below still stand.

## Verification (2026-10-22, CI, main after lobiq studio and the risk statistics)

GitHub Actions on every pull request and on master: 348 tests under GCC and Clang in the debug,
release, ASan, UBSan and TSan presets (344 under the sanitizers), including `Studio.EndToEnd` with
the built tools; perf gate, security gates, FPGA simulation, fuzzers 60 s each; the container image
builds, runs the demos with their pinned totals and writes the studio snapshot. Not re-run on bare
metal: the latency figures below are unchanged by these changes, which touch reporting and add a
strategy and a UI.

## Verification (2026-10-22, bare metal, v1.6)

Release and native 366 tests, ASan, UBSan and TSan 362 each, `check_parity.sh` SAME on all 14
runs, both fault campaigns with zero illegal reports and zero residual sets, demos with their pinned
hashes (paper `510bf844d3995b0b`), CLI and security gates. The new research tools ran on the stored
days: `itch_mlofi`, `itch_markov` and `itch_realism` on five days (docs/results/book-models.md,
identical on a second run); `itch_lobster` on AAPL, MSFT and NVDA of 2025-12-10 from 00:00, every
orderbook line matched by `tests/lobster_check.py`; the RL environment through a full INTC day
(20,225 steps, 0.9 s). The realism scorecard's total variation was wrong on real days and is fixed
(CHANGELOG). `scripts/perf_gate.sh` against v1.5: book, book_replay and pm_live replay within
0.01% in instructions, so the peak figures of 2026-10-13 stand.

## Verification (2026-10-13, bare metal, v1.5)

Release 340 tests (sanitizer presets 336, ASan, UBSan and TSan run locally as well as in CI),
`check_parity.sh` SAME on all 14 runs, both fault campaigns with zero illegal reports and zero
residual sets (the dropped-fill run ends in the kill switch, as designed), demos with their pinned
hashes (paper `510bf844d3995b0b`), CLI and security gates. `checkpoint --verify` ok on all eight
stores; map and tick books give the same BBO hash on S112825 and S121025 with 0 check failures.
Fuzzers beyond CI's 60 s: book_load 1.1M inputs, oms 2.9M, tape 145k seeded with recorded
messages, no crash. Peak figures re-measured (docs/results/max-performance.md); machine defaults
restored afterwards.

## Verification (2026-10-12, bare metal, before v1.2)

Release and native 314 tests each (sanitizer presets 310, in CI under GCC and Clang),
`check_parity.sh` SAME on all 14 runs, both fault campaigns with zero illegal reports and zero
residual sets, demos, CLI and security gates, both baselines (`6facf575ad8d84bc`,
`dafd558b45dc3a1a`). TSan also run by hand on multi-threaded `book_replay` and `itch_study` over
real days: no reports.

## Every stored day validated (2026-10-13)

All eight stores (2019-10-18, 2025-11-28 to 2025-12-12, 2026-06-12): `checkpoint --verify` ok on
every symbol; `book_replay` with the reference map book and the tick book gives the same BBO hash on
all 94,380 symbol-days, with the tick book's invariant check every 10,000 messages
(`CHECK_EVERY=10000`): 0 hash mismatches, 0 check failures, 0 replay errors.

## Research tools on real data (2026-10-13)

`itch_study` (5 symbols, three days including 2019), `itch_leadlag` and `itch_backtest leader
--index` ran clean under ASan (leak checks on) and UBSan on the stored Nasdaq days; CI's sanitizer
jobs cover them only on synthetic days. clang-tidy (bugprone, performance) on the new code found
nothing beyond intended conversions. Fuzzers, 180 s each beyond CI's 60 s: itch 150M inputs, tape
4.1M, oms 2.3M, ws 5.8M, no crash, leak or timeout.

## Verification (2026-10-12, bare metal, main after the restore)

Same checks as below, all passing: native and release 306 tests each (313 after the later changes; UBSan 309), `check_parity.sh` SAME on
all 14 runs, both fault campaigns with zero illegal reports and zero residual sets (the two
dropped-fill runs end in the kill switch, as designed), demos, CLI and security gates, both
baselines. The PerfCounters test no longer skips: the PMU is present.

## Verification (2026-10-11, WSL2, main before v1.1)

- Tests: release, native and Clang 306 each (alloc_test included), asan, ubsan and tsan 302;
  one test skips without hardware performance counters. The sweeps also ran under TSan.
- `scripts/check_parity.sh`: SAME on all seven recordings. `scripts/fault_campaign.sh` and
  `scripts/arb_fault_campaign.sh`: zero illegal reports, zero residual sets. `scripts/demo/*.sh`
  and `scripts/demo/all.sh`: expected hashes and totals. `scripts/check_cli.sh`,
  `scripts/security_gates.sh`: clean.
- Fuzzers itch, tape, oms and ws, 60 s each: no crash.
- Baselines: `pm_live --replay ~/data/pm-live/20261009T160027Z` gives decision_hash
  6facf575ad8d84bc; `pm_stats ~/data/ref/pm-snap | sha256sum` starts dafd558b45dc3a1a.
- The container image builds and passes the same tests under GCC 13 (Ubuntu 24.04); the dev
  container's setup command builds and runs the demos.

Details: docs/exec/PHASES.md "Wrap-up"; measured results: docs/exec/RESULTS.md.
