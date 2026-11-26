# Where the wall clock of one backtest goes

<!-- result-header
machine: x86-64 20-core, Ubuntu 24.04, g++ 13.3.0 (Docker container, WSL2 host)
date: 2026-11-26
commit: c8a59bb
seed: none
train: none
test: none
chosen: none
command: itch_backtest /build/data/store-01302019 SPY naive --stages --max-messages 2000000
raw: public Nasdaq ITCH 5.0 sample day 01302019 (2019-01-30), https://emi.nasdaq.com/ITCH/Nasdaq%20ITCH/01302019.NASDAQ_ITCH50.gz, sha256 8c97b5b13bc451c012c2466fb7e258da134dab29aa47b67fe7b0088c78e870be, not in the repository; window: first 2,000,000 records of the SPY slice, printed by the tool as "window: first 2000000 records of the store"
-->

`itch_backtest --stages` times four stages of the run loop into one HDR-style histogram each
(`src/core/histogram.hpp`, 10-bit sub-buckets, exact below 1024). It is off by default: with no flag
the tool prints the same lines as before, checked by diffing one full-day default run against the
build before the change, all lines but `seconds` byte-identical.

Stages, as the code has them:

| stage | what is inside it |
|---|---|
| `parse+book` | one ITCH message through `ReplayExchange::on_itch` (decode plus the replay book, plus the accounting for our resting orders that fill during the replay) and the same message through `MultiFeatures::on_itch` (the feature book and its features). Two samples per target record, so the count is about twice the records. |
| `signal` | the feature row the strategy reads plus its `decide()` call, or `flatten()` after the quoting window |
| `oms` | queue positions of our working orders, order generation and pre-trade risk, order-arrival bookkeeping, and every report handed back to the strategy |
| `simvenue` | `ReplayExchange::submit` and `cancel`, including the accounting the venue's sink does inline |

Parse and book update are one stage because they are one call: `itch::dispatch` hands each message
straight to the book apply, and splitting them would mean instrumenting inside the decoder and inside
`TickBook`. The two books (replay and features) share the bucket for the same reason, their cost is
not separable without a second histogram.

Each sample reads `std::chrono::steady_clock` twice and records in the destructor, after the second
read, so the histogram update is outside the number it stores. Ten million empty `now()-now()` pairs
are timed first, in the same process, and printed under the table.

Result of the command, one run (stderr):

```
stage          count        p50        p90        p99      p99.9        max (ns)
parse+book      4000000        275        491        829       4431    1996949
signal          1952890         75        109        134        332     890511
oms             4381222         70        138        222        481    1555846
simvenue         136751        208        564       1283       6695    2008058
clock floor    10000000 empty steady_clock::now()-now() pairs, p50 28 ns, p99 43 ns
at floor     none
```

Three runs of the same command, p50 per stage: `parse+book` 275, 275, 270; `signal` 75, 73, 71;
`oms` 70, 69, 67; `simvenue` 208, 212, 204. The floor p50 was 28, 29, 28 ns. Every stage is above the
2x floor line, so none is labelled `at floor`.

Budget, from p50 times count: `parse+book` 1.10 s of the 2.59 s run, `oms` 307 ms, `signal` 147 ms,
`simvenue` 28 ms. A histogram p50 times a count is not an exact partition of the wall clock (the
distribution is skewed), but the ordering is not close: `parse+book` is about 42 % of the run and
7.5x the whole `signal` stage, because it carries two book updates per record while the strategy
decides only on the messages that changed its book. The remaining 39 % is the store reader, the
event queue and the PnL accounting, which are not stages of this row.

Caveat: this is a single-threaded wall-clock measurement in a container on WSL2, so scheduler
descheduling and page faults are in the numbers. They live almost entirely in the tail: `parse+book`
p99.9 is 3.9-4.4 us across the three runs but its max moves from 0.68 ms to 6.81 ms, which is the
host, not the parser. Read p50 for where the time goes and the tail for how noisy the box is. Each
sample also contains the two clock reads of the floor, about 28 ns, so the work under a p50 of 70 ns
is nearer 40 ns.

Reproduce with
`cmake --build /build/release --target itch_backtest` in the container described by the W entries in
`docs/exec/HW.md`, then the command in the header.
