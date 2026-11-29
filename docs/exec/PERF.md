# Build and runtime measurements

Machine and conditions: HW.md. Each entry: id, what, before -> after, command or file, commit.

## Which numbers are gated, and how stable each one is (2026-11-24)

Five measurement commands compare against a threshold; two publish and do not compare. The
distinction is the point: a retired-instruction count reproduces to 1e-5, a wall clock on a shared box
does not reproduce to 1e-1, and a threshold on the second one fails for reasons nobody can act on.
Three more gates compare a budget rather than a number: how many warnings, how many clang-tidy
findings, and how much of the compile each tool is. Their thresholds come from the spread measured on
this box, not from a round figure.

| Gate | Measures | Threshold | Runs | Where | Cost |
|---|---|---|---|---|---|
| `scripts/bench_gate.sh --check` | retired instructions per tool run (cachegrind, `--cache-sim=no`) and each tool's own digest | ±1 % per row, digest must not change | every PR (`perf-gate`), `scripts/verify.sh`, `make gate` | 4 min, one thread |
| `scripts/perf_gate.sh <base> <head>` | the same ten hot paths, base worktree against head | +1 % slower per row (a cheaper row passes) | every PR | 13 min |
| `scripts/bench_gate.sh --noise` | the same ten rows, five runs each | interquartile range ≤ 2 % of the median | weekly (`perf-weekly.yml`), `make noise` | 30 min |
| `docs/results/gate.md` ns/event | wall clock per event, median of N runs | **not gated** — published with the machine that produced it | with every `--write` | included above |
| `scripts/bench_max.sh` | peak throughput, turbo on | **not gated** — power and thermal limited | bare metal, by hand | an hour |
| `scripts/warnings.sh --check` | warnings per file under `-Wconversion -Wsign-conversion -Wshadow` | a file may not gain, a new file starts at 0 | every PR (`warnings`) | 4 min, full build |
| `scripts/tidy.sh --check` | clang-tidy findings per file | a file may not gain, a new file starts at 0 | every PR on changed units (`tidy`), weekly on all 34 | 1 min changed, 4 min all |
| `scripts/build_time.sh --check` | each tool's share of the whole compile | +15 % share, tools below 3 % printed only | weekly (`perf-weekly.yml`) | 4 builds |

Measured here (container on WSL2, GCC 13.3, one thread, 2026-11-24):

- The instruction gate's own repeatability, `--noise` over five runs of all ten rows: IQR **0.00 %** on
  nine rows and **0.02 %** on `pm_live:replay` (the one row whose count moves at all, by ~0.04 %
  between sessions). The 1 % threshold is therefore about 25x the widest movement observed, where the
  previous 3 % was about 14x.
- The timed column is not a gate for a measured reason: three runs of `book_replay:tick` on this one
  box spanned 223.7-942.8 ns/event (+126 %). It is in `gate.md` with the governor, turbo and THP state
  printed beside it, and it is absent from `gate.tsv` so no `--check` can read it.
- Turbo-off is a bare-metal requirement. A container has no `intel_pstate`, so the generated header
  says `turbo unknown` rather than claiming a condition it did not meet.

Rule: a threshold on a number that moves by more than half of itself is a flake generator. Re-baseline
with `scripts/bench_gate.sh <build> --write` only with the change, its reason and the before/after in
the same commit, and expect the guard to hold at ±1 % for every other row.

## Build (2026-10-10)

- P1 Clean build, ccache off, 20 jobs: release 36.1 s -> 32.6 s; native (LTO) 25.6 s -> 23.7 s (d16c31c).
- P2 Cost is code generation more than parsing: pm_test.cpp alone 16.7 s full vs 4.2 s parse (-fsyntax-only); RapidCheck/gtest templates at -O3 dominate test files.
- P3 Header weight (preprocessed lines on their own): core/spsc.hpp 137k -> 29k (sched_yield and __builtin_ia32_pause instead of <thread> and <immintrin.h>); net/tape.hpp 110k -> 36k (GCC vector types and builtins instead of <immintrin.h>, realloc instead of <memory>); exec/oms.hpp 96k -> 34k (pm/rules.hpp split from pm/gamma.hpp, which pulled OpenSSL, sockets and the JSON reader); core/tsc.hpp: builtins and clock_gettime instead of <x86intrin.h> and <chrono>. apps/pm_live.cpp 224k -> 152k. Measure: build-free script, one header per translation unit, g++ -E | wc -l.
- P4 Heaviest standard headers measured: <chrono> 90k lines / 0.98 s, <filesystem> 80k, <thread> 77k, <fstream>/<sstream>/<iostream> ~70k each, <immintrin.h> 55k, <memory> 56k. Kept out of hot-path headers; still used in file I/O (pm/reader.hpp 104k, pm/session.hpp 142k) and apps.
- P5 Edit loop (touch a header, rebuild, ccache off): exec/oms.hpp 7.8 s; pm/msg.hpp 17.3 s -> 15.0 s after splitting pm_test.cpp (decoder tests to pm_decoder_test.cpp). Bound by the slowest dependent test file.
- P6 Tests at -O1 instead of -O3 (release preset): msg.hpp edit 15.0 -> 11.7 s, oms.hpp 7.8 -> 6.0 s, test run unchanged (2.9 s). Not adopted: release tests would no longer exercise -O3 code generation of header-only product code. Owner can choose.
- P7 Linkers: GCC LTO needs a GCC-plugin linker (bfd/gold); lld is installed but cannot do GCC LTO; mold not installed. Release links are small; native link of lobiq_tests ~10 s is LTO code generation, not linking.
- P8 Dead code removed: Philox AVX2 eight-lane path (no production caller; perf notes found it latency-bound and unused).

## Runtime (2026-10-10)

- R1 pm_live --replay (2.0M msgs, native, vCPUs 2,4): 1.92 s wall, RSS 35 MB, 8.4k minor faults (setup; ~1% of runtime). parse p50 538 ns, engine 177 ns.
- R2 SpscBytes first lap (8 MB ring, 600-byte records, consumer keeping up): p99 1.8 us, p99.9 3.4-6.4 us, max 71-164 us per write (page faults) -> Pool mapping (2 MB pages, pre-faulted): p99 104-136 ns, p99.9 223-244 ns, max mostly < 21 us (7f6a0ad). Affects live feed threads and the recorder ring, not replay.
- R3 C++26 (-std=c++26, GCC 15.2): decoder 517-525 ns/msg either standard (noise). libstdc++ 15 has no <inplace_vector> or <simd>; <experimental/simd> (TS) exists. No reason to switch now.
- R4 simdjson 3.13 On-Demand (haswell kernel) on the same 300k messages, same fields and the same price/size parsers: 430-443 ns/msg (1.41-1.45 GB/s) vs ours 504-516 ns/msg (1.21-1.24 GB/s); simdjson rejected 2 messages ours decodes. ~15% faster, but 7.6 MB of source (compile time on every includer), needs padded buffers, validates only what is read. Not adopted; if parse speed matters more, walk the tape's SIMD structural index in the single pass instead (its technique, not its code). Bench: ~/scratch/sj_bench.cpp.
- R5 Allocators (mimalloc, jemalloc): no effect possible on the trading path; steady state allocates nothing (alloc_test). Not tried.
- R6 Venue-mode engine per message (pm_exec replay, reference recording, arb on, pinned vCPU 2): p50 790 -> 556 ns, p99.9 16.7 -> 14.4 us; 470k -> 514k messages/s. Cause (perf cpu-clock, annotate): the arbitrage executor built a 64-byte leg view for every leg of every group on each book change (store-forwarding stalls); it now sums best prices from the books and builds views only when a window can be taken. Decision hash unchanged (3c8be7fa30920873). Remaining gap to the no-order path (189 ns) is the makers' order traffic.
- R7 Feed thread per WebSocket message (600-byte text frames in 16 kB reads, `lobiq_bench --benchmark_filter=Ws`, pinned vCPU 2): 84.7 -> 44.5 ns, 2 heap allocations -> 0. Before: TLS output to a stack buffer, appended to the parser, copied into a string per message, then into the ring. After: TLS decrypts into the parser's buffer (reserve/commit), each message is a view (unmasked in place), copied once into the ring; fragmented messages still join in a side buffer. Checks: alloc_test (zero in steady state), net tests, ws_fuzz (chunking never changes the messages), live paper run and recorder on the feed.
- R8 Receive time from the kernel (SO_TIMESTAMPNS through a recvmsg BIO under OpenSSL): a message's receive time is now when its bytes reached the kernel, not when the feed thread wrote it to the ring. New measurement, 60 s live paper run (25.6k messages): kernel stamp to ring p50 148 us, p99 410 us, p99.9 532 us, against ring to decision p50 96 us; so wire to decision is about 240 us p50, not the 96 us reported before. Most of it is the feed thread waking from poll(2) under WSL2: with the feed threads spinning it drops to 31 us p50 (R9); the rest (TLS decrypt, framing, the copy) was not split further. Recordings made from now on carry kernel times (replay is unaffected: it uses whatever times were recorded).
- R9 Feed threads spinning (`--spin-feeds`: poll(2) with a zero timeout and a pause, instead of sleeping up to 200 ms), live paper runs of 60 s, alternated to share market conditions (kernel stamp to ring, p50 / p99): sleeping 173 / 434 us and 175 / 409 us; spinning 31 / 174 us and 33 / 236 us (one spinning run had a 23 ms p99.9, likely the hypervisor descheduling a spinning thread). With the trading thread spinning too (`--spin --spin-feeds`): kernel to ring 31 / 209 us, ring to decision 8 / 69 us, so wire to decision about 39 us p50 against about 280 us with both sleeping. Cost: one busy core per connection plus one for the trading thread. Off by default on the laptop; the setting for a dedicated machine with isolated cores.

## Final check (2026-10-11)

- R10 Risk and order-manager micro-benchmarks (`lobiq_bench --benchmark_filter="Risk|Oms"`, pinned vCPU 2, back to back against the E6.1 commit 85f70d8 built the same way): risk check 19.4 -> 25.3 ns, order cycle 57 -> 78 ns. risk.hpp and the benchmark are unchanged; the disassembly shows link-time optimisation inlined `Risk::evaluate` and `Ledger::fill` into the benchmark loop at 85f70d8 and calls them now, after other code in the binary grew. In `pm_exec` both builds call `Risk::evaluate` out of line, and the submit stage is unchanged (p50 167 vs 169 ns); engine p50 546 vs 555 ns and 535k vs 509k messages/s, across the audit and later steps (resolutions, tick changes, stale legs, leg-risk check); not broken down further. Not forced inline: the production path does not inline it either.

## Bare metal (2026-10-12)

Conditions: HW.md H1-H12 (turbo off, CPU 4, no isolation yet). Counters per event come from `book_study` (stderr `counters,` lines, both hybrid PMUs).

- R11 Tick book, `book_study book:tick` (S120825-v50, 5 symbols, 44.6M events): 117.9 cycles, 248 instructions, 1.61 L1d misses, 0.017 LLC misses, 1.66 branch misses per event, so the book is bound by instructions and mispredicts, not memory. Removing an order now selects the head/tail address instead of branching on it, and clearing a window bit is branchless: 113.2 cycles and 1.45 branch misses with the first change, 111.9 and 1.39 with both; batch 2.03-2.05 s -> 1.93 s; p50 48.2 -> 47.4 ns, p99 159-163 -> 161-164 ns (overlapping runs). `book_replay` output is byte-identical before and after on all 12,077 symbols of S112825 and matches the map book.
- R12 Profile-guided build (`scripts/pgo.sh ~/data/store-S112825-v50 ~/data/ref/pm-snap`, measured on data it was not trained on): `pm_live --replay ~/data/pm-live/20261009T160027Z` parse p50 550 -> 500 ns, p99 3053-3065 -> 2979 ns, engine p50 175-178 -> 169-170 ns, same decision hash; tick book unchanged (1.93 s both). Adopted for `pm_live` runs (build/pgo-use); CI keeps the plain presets.
- R13 All five ITCH days through `book_replay ... tick` on one core: S112825 353M frames 31.8 s, S120825 650M 60.7 s, S120925 590M 54.6 s, S121025 847M 81.4 s, S121125 775M 72.6 s (about 11M frames/s); 0 check failures on 12,077-12,139 symbols per day. Stores are lz4 (ingest default). zstd for S112825: 4.58 GB vs 5.17 GB but 46.9 s vs 31.7 s replay, identical output; lz4 stays.
- R14 Prediction-market decoder after R12: IPC 2.83, `Decoder::string` 17% of cycles with the AVX2 quote scan already in place; R4 bounds what a simdjson-style rewrite could gain (about 15%). Not pursued.
- R15 Book worst case. Instrumenting the timed loop showed every event over 5 us (276 on S120825, 5 symbols) was a pool growth (mmap, pre-fault, copy: 115-300 us for 0.5-4 MB), plus two recentres at 44-48 us. `Pool` now grows by mremap into a 2 MB-aligned range, pre-faulting only the new part; a pool that outgrows 4 KB pages keeps its first 2 MB as a separate small-page VMA, because moving 4 KB pages under MADV_HUGEPAGE let khugepaged collapse them later and stall the owner 77-460 us. Recentre walks only the radix levels inside the new window (44-48 -> 30-36 us). `book_study book:tick` max 292-299 -> 36-43 us, p50 42.5 -> 41.0-41.7 ns, p99 unchanged; full-day `book_replay` S120825 59.9 -> 54.6 s; output byte-identical on S112825 and S120825 (uncore pinned, H18).
- R16 Live paper runs on bare metal (Wi-Fi, trading thread on isolated CPU 4, `native` build, per message, p50 / p99). 60 s, default events: sleeping threads kernel to ring 103-106 / 157-168 us, ring to decision 53-86 us, so wire to decision about 190 us (WSL2: about 280); `--spin --spin-feeds` kernel to ring 6.5-7.2 / 82-99 us, ring to decision 2.1-2.2 / 17-18 us, so about 9 us (WSL2: 39). `--feed-cpus 6,7` (new: pins feed threads) against unpinned over four alternating 60 s runs with 1,000 tokens on two connections: kernel to ring p50 5.3-10.3 vs 9.1-9.2 us, no difference measurable over Wi-Fi. Queue p99.9 is about 2 ms in every 60 s run and 0.37 ms over 180 s (27.6k events; wire to decision 2.1 / 10.9 us after the ring): a fixed burst at subscription, when every book snapshot arrives at once.
- R17 Full-day `book_replay` on a thread pool (`THREADS=16`, the 16 non-isolated CPUs: 4 P-cores with SMT and 8 E-cores). Scaling on S112825 before this change: 1 thread 29.3 s, 2 14.9 s, 4 7.7 s, 8 5.4 s, 16 4.5 s; at 16 threads 240k context switches, 5.9 s system time, profile showing TLB-shootdown IPIs and mmap-lock waits: every symbol built a fresh book and unmapped its pools at the end, 12k times a day. Each worker now keeps one book, cleared between symbols and dropped only after a symbol over 65,536 orders: 16 threads 4.5 -> 2.9 s (context switches 1.5k, system 1.3 s), 1 thread 29.2 -> 25.5 s. All five days at 16 threads, against main: S112825 4.6 -> 2.9 s, S120825 7.6 -> 5.6 s, S120925 7.7 -> 5.1 s, S121025 13.4 -> 7.0 s, S121125 9.9 -> 6.8 s, 114-121M messages/s, output byte-identical, 0 check failures.
- R18 Pre-faulting grown pools, revisited. At the first crossing into huge pages the new part does not start on a page, so `MADV_POPULATE_WRITE` failed and those pages faulted on use; making it succeed raised the book max to 225-238 us (several MB zeroed inline). The code now states the rule (pre-fault only from a page boundary) instead of relying on the error. Interleaved against never pre-faulting, with 18 GB of page cache from concurrent downloads: max 39-65 us (one 259 us) vs 44-77 us (one 326 us), within noise; R15's 36-43 us was measured with a cold page cache.
- R18 Full-day replay scheduling. On 16 threads, CPU time over wall time shows 12.6 of 16 threads busy (S061226). Handing symbols out largest first (message counts from the store index) raised that to 13.8 but did not shorten warm runs over all eight days (55.9 s against 56.5 s): the remaining gap is SMT siblings and E-cores, not a straggler. Not adopted. Replaying S061226 also failed `book_replay`'s persistent-cross check on SPCX (IPO): the book stayed crossed 680 ms after the IPO cross while its executions were reported, identically in the map and tick books. Crosses that start within 1 ms of a cross (Q) message are now exempt; all eight days pass, and only the `max_cross_ms` column and that symbol's check change.
- R19 One-hour live paper run on bare metal (2026-10-13, 11:28-12:28 IST, `pm_live --spin --spin-feeds --cpu 4 --feed-cpus 6,7`, 388 tokens on two connections, turbo off, Wi-Fi IRQs off CPUs 4-7 by `scripts/tune.sh`, AC power): 710,680 events, 0 reconnects. After the ring (the trading thread's own path): queue 393 / 13,995 / 25,388 ns, parse 703 / 1,726 / 7,466 ns, engine 218 / 1,074 / 1,983 ns, ring to decision 2.1 / 15.5 / 26.9 us (p50 / p99 / p99.9). Before it, kernel receive to ring: 9.7 us / 17.3 ms / 107 ms: the tail is Wi-Fi and TCP delivery bursts arriving faster than the feed thread drains them, outside the trading thread; over an hour the trading thread's p99.9 stays under 27 us.
- R20 Prediction-market decode on the exchange's own layout. Price changes are 82% of the feed's bytes (93 of 114 MB in the committed 20-minute sample) and every change object arrives with the same seven keys in the same order (302,172 of 302,172), comma-space separated. A fast path matches those keys as literals (two overlapping 8-byte compares each) and scans only the values; any difference rewinds to the general single-pass parser, so results are identical by construction, checked against the tape parser by a property test seeded from the layout and by `tape_fuzz` seeded with recorded messages. Instructions under callgrind, `native` flags, `pm_live --replay` of the sample: decode 787.8M -> 485.6M (-38%, about 4.4k -> 2.7k per message); whole replay in the `release` build 2.170G -> 1.772G (-18%, file reading included); decision hash unchanged (967f84fa6ea708b2). Timed on 2026-10-13 against the commit before (`native` build, no PGO, CPU 4, turbo on, `scripts/tune.sh`, five interleaved replays of the hour-long recording 20261009T160027Z, medians): parse p50 / p99 340 / 2,063 -> 175 / 2,049 ns, engine 109 / 321 -> 111 / 317 ns, decision hash identical (a1f462f6126cf2b5). The median message halves; the p99 is unchanged because the tail is book snapshots and market listings, which keep the general path.
- R21 Prediction-market parse tail. After R20 the p99 was still 2 us: market listings (`new_market`, 1.7% of messages, about 4 KB each) carry escaped text in fields the engine never reads, and any backslash sent the whole message to the tape parser (35k instructions each). Skipped strings may now hold escapes, checked by the tape's own rules (`JsonTape::valid_escapes`), so both paths still accept exactly the same input (property tests and `tape_fuzz` seeded with listings); the escape check jumps between backslashes instead of walking every byte. Listing decode 106.7M -> 30.9M instructions over the sample's 3,036 listings. Timed as R20 (CPU 4, turbo on, five interleaved replays of 20261009T160027Z, medians): parse p50 / p99 / p99.9 155 / 1,818 / 4,064 -> 157 / 691 / 3,978 ns, engine unchanged, decision hash identical. The p99.9 is book snapshots.
- R22 Book snapshot levels. With listings fixed (R21) the parse p99.9 is book snapshots: about 80 levels each, every one a two-key object through the general path at about 700 instructions. Levels now take the same literal-key fast path as price changes (all 44,488 levels in the sample are `{"price":..,"size":..}`), checked against the tape by a new property test. Snapshot decode 31.1M -> 20.7M instructions over the sample's 468 snapshots. Timed as R20: parse p50 / p99 / p99.9 156 / 682 / 3,921 -> 155 / 677 / 2,859 ns, engine unchanged, decision hash identical.
- R23 Replay digest. `book_replay` hashed every BBO change byte by byte with FNV-1a, one dependent multiply per byte: 19% of its instructions on the synthetic day. The digest now mixes a word at a time: instructions 204.6M -> 169.5M, full day S121025 on one thread (CPU 5, untuned, three interleaved runs) 34.9 -> 31.8 s. Every column but `bbo_hash` is identical on all eight days, 0 check failures; `bbo_hash` values from earlier builds are not comparable (new baselines in `~/data/results/replay-2026-10-13`).

## Coverage (2026-11-24)

Measured by `scripts/coverage.sh --write`: Debug, `--coverage -O0`, gcovr 7.0, the full suite green
under instrumentation (438 cases plus the studio). Lines, not branches — branch counts from gcov are
untrustworthy on the hottest templated loops (gcc bug 68080 reports negative taken counts in
`src/book/`), which is why gcovr runs with `--gcov-ignore-parse-errors`.

| module | lines | covered | percent | floor |
|---|---|---|---|---|
| repo | 8,820 | 8,226 | 93.3% | — |
| backtest | 960 | 917 | 95.5% | 94.0 |
| book | 930 | 907 | 97.5% | 96.0 |
| core | 464 | 434 | 93.5% | 92.0 |
| data | 507 | 430 | 84.8% | 83.3 |
| engine | 312 | 303 | 97.1% | 95.6 |
| exec | 1,058 | 1,040 | 98.3% | 96.8 |
| feed | 162 | 146 | 90.1% | 88.6 |
| net | 774 | 586 | 76.1% | 74.6 |
| options | 199 | 190 | 95.5% | 94.0 |
| pm | 1,617 | 1,503 | 92.9% | 91.4 |
| report | 101 | 99 | 98.0% | 96.5 |
| sources | 237 | 232 | 97.9% | 96.4 |
| strategy | 1,316 | 1,279 | 97.2% | 95.7 |
| surveil | 183 | 157 | 85.8% | 84.3 |

The floors are the measurement minus one and a half points, which is roughly the spread between gcov
versions and compilers; `scripts/coverage_floors.txt` holds them and `--check` runs in CI.

Two modules are honestly low rather than overlooked. `net/` is websocket framing and socket
lifecycles, where the interesting states are timeouts, half-closes and reconnects — the tests drive
the framing and the happy path, and the states need a peer that misbehaves. `data/` is file parsing,
and its uncovered lines are the corrupt-input branches: a truncated lz4 frame, a session file whose
last line is half written, a store index naming a day that is not there. Raising either means writing
those peers and fixtures, not adding assertions to code that is already exercised.

## Compile time (2026-11-24)

`scripts/build_time.sh` reads ninja's own log, so the number is what the build did rather than what a
timer wrapped around it: per tool, the sum of its translation units plus its link. The whole release
build is 32 tools and 97–166 s wall on the 20-core dev container; two tools carry a third of it,
because they link the strategy library and every feature it pulls in.

| tool | s | share of the build |
|---|---|---|
| itch_backtest | 193.1 | 24.7 % |
| itch_latency | 186.5 | 23.8 % |
| pm_live | 51.4 | 6.6 % |
| pm_exec | 50.4 | 6.4 % |
| pm_arb | 26.0 | 3.3 % |

The absolute seconds are not a gate and could not be one: two clean builds of the same tree, back to
back in the same container, came out 98 s and 166 s, and a small tool's share moved 60 % between them.
So the check uses each tool's share of the whole compile (a busy machine moves every tool, so the share
mostly cancels), the minimum of three builds, and a 3 % floor below which the noise was 17–21 % for an
unchanged tree. That passes on an unchanged tree and fails when the recorded shares are scaled to 60 %.
The baseline it was measured against is `docs/results/build-time.tsv`; CI measures the base branch
rather than trusting a file, because compile time is a property of the machine as much as of the code.

## Profile-guided optimisation: measured, and not adopted (2026-11-25)

`scripts/pgo.sh` has run a `pgo-gen` → train → `pgo-use` build end to end for a long time, and the plan
asked for `pgo-use` to become the default release path once the gain was recorded. The gain, measured
per tool on ten concatenated synthetic days (3.76 M messages) with five samples of ten runs each, is
nothing — and on the two longest-running tools the profiled build is slower:

| tool | release | native + LTO | pgo-use | pgo vs native | release spread |
|---|---|---|---|---|---|
| book_replay tick | 2799 ms | 2773 ms | 2888 ms | +4.1 % | 13 % |
| book_study replay-sym | 4792 ms | 4855 ms | 4985 ms | +2.7 % | 12 % |
| itch_backtest | 499 ms | 506 ms | 496 ms | -2.0 % | 3 % |
| itch_study | 3825 ms | 3795 ms | 4151 ms | +9.4 % | 11 % |
| checkpoint | 2286 ms | 2222 ms | 2207 ms | -0.7 % | 24 % |

Three builds are measured because "PGO" and "-march=native plus LTO" are two changes: `release` is
portable, `native` adds the flags, `pgo-use` adds a profile recorded by a training run of the same
tools on the same store (71 `.gcda` files, and the resulting binary is not byte-identical to the native
one, so the profile was used). The pgo-use column is the one the plan asked about, and it does not beat
the native build it contains on any tool outside the noise of its own measurement.

So the container keeps `release` as its default path. The presets stay, `docs/results/pgo-gain.tsv`
records the numbers with their spread, and `scripts/pgo_gain.sh --check` runs in the weekly performance
workflow: if a compiler upgrade makes the profile pay, the record is where it will show. The honest
summary is that these workloads are I/O- and memory-bound enough that better branch layout buys
nothing measurable, and a 4 % slower binary shipped as the default would be a loss dressed as an
optimisation.

## Linkers (2026-11-25)

Relinking all 32 executables, minimum of three relink-only passes (objects cached, executables deleted,
nothing compiled): bfd 835 ms, lld 18.1.3 245 ms, mold 2.30.0 285 ms. lld is 71 % faster than the
default and 0.6 s of a 100–150 s build, which is inside the noise `scripts/build_time.sh` measures and
therefore not a default worth changing. Both are in the dev image so the comparison can be reproduced
rather than quoted; `docs/results/link-time.tsv` is the record and `scripts/link_time.sh --check` keeps
it recent.

## ccache: 178 s cold, 2 s warm (2026-11-25)

`scripts/ccache_times.sh` deletes the build directory twice: once with the cache cleared (a full compile
of the 32 tools, 178 s and 350 misses), then again with the cache intact (128 hits, 0 misses, 2 s — the
objects are copied, nothing is compiled). The CI build matrix installs ccache, caches `~/.ccache` keyed
on the compiler and the sources, and configures with `-DCMAKE_CXX_COMPILER_LAUNCHER=ccache`; a pull
request that touches one header reuses every translation unit it did not change. The dev image has
ccache in it for the same reason, and `docs/results/ccache.tsv` is the record.

## The strategy archive, and why the test suite is still one binary (2026-11-25)

Two changes were tried together and only one survived measurement.

The survivor: the ten files under `strategies/` (and the quoter files under `strategies/pm/`) are now an
OBJECT library, `lobiq_strategies`, instead of being compiled into every target that registers a
strategy. The tree went from 167 ninja edges to 153, and the strategy files are compiled 10 times
instead of 30 — `itch_backtest`, `itch_latency` and the test binary each used to build their own copy of
the same code. OBJECT rather than STATIC on purpose: strategies register themselves from a static
initialiser, and a static archive drops every object nobody references, which at link time is every
strategy. The first attempt was STATIC and three `Registry.*` tests segfaulted on an empty registry.

The casualty: splitting the test binary into five (`core`, `book`, `exec`, `pm`, `research`) so a change
rebuilds only its own area. It was built, it kept all 441 case names, and it passed — and it made
incremental builds *slower*, because the headers here are cross-cutting. Touching `src/pm/session.hpp`
cost 10 build steps with one binary and 11 with five; touching `src/exec/oms.hpp` cost 17 and 19. The
extra steps are the four additional links against the same archives. So the suite stays one binary and
the plan's item is closed with that measurement rather than with the change it asked for.

The compile-time shares in the table above do not move: `itch_backtest` 24.7 % → 24.6 % and `itch_latency`
23.8 % → 24.3 %, because those two are dominated by their own translation units, not by the strategy
copies. The strategy saving shows up in the edge count and in the 20-odd seconds of CPU that used to be
spent compiling the same ten files twice more.

### Where the front end spends its time, and why pruning includes did not help (2026-11-25)

`-ftime-trace` (clang 18, same flags as the build) on the five slowest translation units, self time per
header:

| header | pm_exec | pm_live | itch_alpha | pm_arb | itch_regime |
|---|---|---|---|---|---|
| `<filesystem>` | 1.0 s | 0.6 s | 1.0 s | 0.9 s | 1.1 s |
| `apps/pm_app.hpp` | 2.9 s | 4.7 s | — | — | — |
| `<chrono>` | 0.5 s | 1.3 s | — | — | — |
| `<cmath>` | 1.0 s | 1.1 s | — | — | — |
| `<sstream>` | — | 0.8 s | 0.3 s | — | 0.4 s |
| `src/pm/session.hpp` | — | — | — | 1.5 s | — |

`scripts/include_audit.sh` then looked for heavy standard headers included by a first-party header and
used by nothing in it: five, in four files — `<fstream>` and `<sstream>` in `apps/pm_app.hpp`,
`<fstream>` in `src/data/store.hpp` (which thirty-two translation units include), `<cmath>` in
`src/pm/quoter.hpp`, `<algorithm>` in `src/strategy/multi_features.hpp`. All five were removed, the
`.cpp` files that genuinely used them got their own include, and the five slowest translation units were
re-timed (`scripts/tu_time.sh`, ccache disabled, median of three):

| unit | before | after |
|---|---|---|
| pm_exec.cpp | 20.6 s | 20.7 s |
| pm_live.cpp | 18.5 s | 19.9 s |
| itch_alpha.cpp | 10.1 s | 8.7 s |
| pm_arb.cpp | 11.7 s | 11.3 s |
| itch_regime.cpp | 6.8 s | 6.7 s |

Nothing, inside the noise of a 20-core container. The pruning was still right — an unused include is a
promise to every future includer — but the time is not in unused headers. It is in `apps/pm_app.hpp`,
which costs 4.7 s of self time in pm_live and 2.9 s in pm_exec because it is a 1,500-line header with the
whole live loop inline, and in `<filesystem>`, which those units genuinely use. Splitting `pm_app.hpp` is
the fix with a number behind it; it is the next phase's work, not a one-line change, and this item is
closed with the measurement that says so.

### The ten largest headers per layer, and the one split that paid (2026-11-25)

`scripts/header_sizes.sh` ranks a header by lines × translation units that include it, with the includer
count taken from ninja's own dependency database rather than a grep for `#include`. Line count alone puts
`src/pm/msg.hpp` (725 lines, 11 units) and `src/backtest/backtest.hpp` (439 lines, 11 units) at the top;
the product says the same thing but also why: `src/pm/book.hpp` is only 169 lines and reaches 18 units, so
it is a third of the cost of `backtest.hpp`.

The record is `docs/results/header-sizes.tsv` (`--write "note"`, `--check` fails when it is older than 180
days). The three splits the plan asked for were considered on the same rule — a split has to leave a
consumer that no longer needs the expensive part:

**Done — `src/pm/msg.hpp` (725 lines, 11 units).** The decoder is the bulk; the event shapes
(`parse_size`, `Level`, `Change`, `Event`) and the dense token index are what most consumers actually use.
They are now `src/pm/msg_types.hpp` (65 lines) and `src/pm/token_index.hpp` (71 lines), `msg.hpp` is 620
lines of decoder, and `src/pm/engine.hpp` — which reads events and holds a `TokenIndex` and never decodes
text — includes the two small headers instead. Measured on a three-line stub through the front end
(`g++ -std=c++23 -O2 -fsyntax-only`, user CPU, seven runs):

| a unit that needs the event shapes and the index | user CPU |
|---|---|
| `#include "pm/msg.hpp"` (before) | 0.46–0.51 s |
| `#include "pm/msg_types.hpp"` + `"pm/token_index.hpp"` | 0.36–0.42 s |

About a quarter of the front end of every unit that only handles events, and it does not drift: the two
ranges do not overlap. Full units move in the same direction but noisily: `pm_arb.cpp` 12.9 → 11.1 s CPU
(median of three), `pm_stats.cpp` 5.5 → 5.2 s, `pm_mm.cpp` 5.7 → 6.4 s — that last one is the container,
not the header, which is why the stub measurement is the one quoted.

**Not done, with the reason.** `src/backtest/backtest.hpp` and `src/exec/arb_exec.hpp` are templates and
inline loop bodies: the 400-plus lines *are* the thing their eleven and eight units use, so a split would
move the cost from one header to another rather than remove it. `src/pm/engine.hpp` is in the same
position. What those three need is fewer includes in the class, not a second file — the same conclusion
m3.2.3 reached from the other direction.
