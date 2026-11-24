# The gate

<!-- result-header
machine: Lenovo 83JJ, i7-13650HX 14C/20T, Arch Linux (docs/exec/HW.md)
date: 2026-11-25
commit: a5808a8
seed: 7
train: none
test: none
chosen: none
command: scripts/bench_gate.sh --write
raw: docs/results/gate.tsv
-->

Every tool on one bounded workload, two columns with two different guarantees.

**instructions** — cachegrind counts retired instructions, which do not depend on the machine,
the governor or the neighbour processes. This is the column CI gates: `scripts/bench_gate.sh
--check` fails when a row moves more than the tolerance below or its digest changes, and it is the
only column stored in `gate.tsv`.

Tolerance: **±1 % per row**, and every digest unchanged. The gate is checked for its own
repeatability separately (`--noise`, 5 runs per row, fail above a 2 % IQR).

**ns/event** — wall clock over events, median of 3 runs, on the machine named below.
Published, **never gated**: it is not in `gate.tsv`, so no check can read it, and on a shared
runner it is noise. Compare it only with a run on the same machine in the same state; turbo,
governor and THP are printed for that reason.

- machine: 13th Gen Intel(R) Core(TM) i7-13650HX
- kernel: Linux 6.18.58.1-microsoft-standard-WSL2, governor unknown, turbo unknown, THP always madvise never
- build: `build/release`, commit 10ccddb

| workload | instructions | events | instr/event | ns/event† | digest |
|---|---|---|---|---|---|
| book_replay:tick | 197,813,712 | 375565 | 526.71 | 129.1 | 14650fb0739d0383,e18bce12ea55eca3 |
| book_replay:map | 244,336,266 | 375565 | 650.58 | 161.8 | 14650fb0739d0383,e18bce12ea55eca3 |
| ingest | 3,205,213,100 | - | - | - | - |
| itch_backtest:twap | 1,115,043,311 | 375561 | 2969.01 | 516.0 | - |
| itch_backtest:avellaneda_stoikov | 1,499,857,217 | 375561 | 3993.64 | 720.2 | - |
| itch_mlofi | 617,392,392 | - | - | - | - |
| itch_hawkes | 18,192,777,095 | - | - | - | - |
| itch_surveil | 526,469,845 | - | - | - | - |
| itch_bestex | 214,189,006 | - | - | - | - |
| pm_live:replay | 1,690,700,261 | 177910 | 9503.12 | 1854.2 | 967f84fa6ea708b2 |

10 rows, one thread, bounded inputs.

† median of 3 wall-clock runs per row, ungated. Where a tool prints no event
count the column is `-` rather than a fabricated denominator. Peak throughput under
a controlled turbo lives in [max-performance.md](max-performance.md).
The widest spread in this run was `itch_backtest:avellaneda_stoikov`: 3 runs spanned 657.5-746.1 (+12%) ns/event. The instruction
count for the same row is reproducible to about 0.01% between runs. A column that moves
like the first number cannot gate anything; that is the whole reason it is here and not
in `gate.tsv`.
