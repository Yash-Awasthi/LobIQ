# The gate

<!-- result-header
machine: Intel(R) Xeon(R) 6975P-C, Linux 7.0.0-1018-aws
date: 2026-11-28
commit: 7750183
seed: none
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

- machine: Intel(R) Xeon(R) 6975P-C
- kernel: Linux 7.0.0-1018-aws, governor unknown, turbo unknown, THP always madvise never
- build: `build/release`, commit 7750183

| workload | instructions | events | instr/event | ns/event† | digest |
|---|---|---|---|---|---|
| book_replay:tick | 198,862,851 | 375565 | 529.50 | 62.7 | 14650fb0739d0383,e18bce12ea55eca3 |
| book_replay:map | 244,409,530 | 375565 | 650.78 | 79.3 | 14650fb0739d0383,e18bce12ea55eca3 |
| ingest | 3,205,286,651 | - | - | - | - |
| itch_backtest:twap | 1,134,008,083 | 375561 | 3019.50 | 249.7 | - |
| itch_backtest:avellaneda_stoikov | 1,506,215,885 | 375561 | 4010.58 | 358.0 | - |
| itch_mlofi | 617,452,367 | - | - | - | - |
| itch_hawkes | 18,192,848,841 | - | - | - | - |
| itch_surveil | 526,915,047 | - | - | - | - |
| itch_bestex | 214,449,308 | - | - | - | - |
| pm_live:replay | 1,693,525,661 | 177910 | 9519.00 | 1126.8 | 967f84fa6ea708b2 |

10 rows, one thread, bounded inputs.

† median of 3 wall-clock runs per row, ungated. Where a tool prints no event
count the column is `-` rather than a fabricated denominator. Peak throughput under
a controlled turbo lives in [max-performance.md](max-performance.md).
The widest spread in this run was `book_replay:tick`: 3 runs spanned 61.0-67.9 (+11%) ns/event. The instruction
count for the same row is reproducible to about 0.01% between runs. A column that moves
like the first number cannot gate anything; that is the whole reason it is here and not
in `gate.tsv`.
