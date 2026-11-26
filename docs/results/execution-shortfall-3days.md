# Execution shortfall on three real Nasdaq days

<!-- result-header
machine: x86-64 20-core, Ubuntu 24.04.5 LTS, g++ 13.3.0 (Docker container, WSL2 host)
date: 2026-11-26
commit: 5bfaaad
seed: none
train: none
test: none
chosen: none
command: itch_latency /build/data/store-<day> SPY twap qty=50000 max_position=50000 kill_loss=100000000000 --points 0 --max-messages 2000000; drift from itch_book /build/data/store-<day> SPY <HH:MM:SS> 1 --no-checkpoint
raw: public Nasdaq ITCH 5.0 sample days 01302019, 03272019, 12302019 (sizes and sha256 below), not in the repository
-->

One execution arm, run unchanged on three public Nasdaq sample days and published together, because a
single day's shortfall is mostly that day's drift: a seller is helped by a rising window and hurt by a
falling one. The set below has one up window and two down windows, so the sign of the result is not
chosen by the data set.

## The run

The same command on each day, with only the store changed:

```
itch_latency /build/data/store-01302019 SPY twap qty=50000 max_position=50000 kill_loss=100000000000 --points 0 --max-messages 2000000
itch_latency /build/data/store-03272019 SPY twap qty=50000 max_position=50000 kill_loss=100000000000 --points 0 --max-messages 2000000
itch_latency /build/data/store-12302019 SPY twap qty=50000 max_position=50000 kill_loss=100000000000 --points 0 --max-messages 2000000
```

The parent is a net sale of 50,000 SPY shares (the execution strategies' default `side=-1`), worked
by TWAP on a straight line from 09:30 to 15:59 with 500-share children, against the store's own book
and the tool's fill rule. `max_position=50000` lets the parent reach full size and `kill_loss` is lifted
above any loss the window can produce, so no day is stopped by the risk layer.

## The window

`--max-messages 2000000` bounds every run to the first 2,000,000 records of that day's SPY slice, and
the tool prints `window: first 2000000 records of the store` on each run. The bound is real rather than
decorative: on 2019-01-30 the same arm without `--max-messages` reproduces the whole SPY slice with
687 fills, 22.604 bp and 0.235 % participation, against 595 fills, 12.630 bp and 0.402 % inside the
window. So every number below is about that window, not the whole day.

The window's last whole minute is read from the same run's `--minutes` file (one row per minute of the
window): 281 minutes on 2019-01-30 (to 14:11), 120 on 2019-03-27 (to 11:30) and 380 on 2019-12-30 (to
15:50). These windows are about two thirds, a third and nearly all of the respective trading day, which
is why the drift below is measured over the window and not assumed to be the whole day's move.

## Drift, measured

Drift is the window's own move in the mid, read from the same store with `itch_book` at the window's
first and last whole minute (the end read replayed fewer than 2,000,000 SPY messages on every day, so
each endpoint is inside the window):

```
itch_book /build/data/store-01302019 SPY 09:30:00 1 --no-checkpoint
itch_book /build/data/store-01302019 SPY 14:11:00 1 --no-checkpoint
itch_book /build/data/store-03272019 SPY 09:30:00 1 --no-checkpoint
itch_book /build/data/store-03272019 SPY 11:30:00 1 --no-checkpoint
itch_book /build/data/store-12302019 SPY 09:30:00 1 --no-checkpoint
itch_book /build/data/store-12302019 SPY 15:50:00 1 --no-checkpoint
```

| day | mid at 09:30 | mid at window end | drift bp | drift sign |
|---|---|---|---|---|
| 2019-01-30 (01302019) | 265.0950 | 266.8950 | +67.90 | up |
| 2019-03-27 (03272019) | 281.1150 | 278.8950 | -78.97 | down |
| 2019-12-30 (12302019) | 322.9650 | 321.0850 | -58.21 | down |

The 09:30 reads replayed 47,110 to 101,334 messages from the open and the end reads 1,989,876 to
1,996,287, so both endpoints sit on the same stream the backtest replayed.

## Result

Shortfall is the tool's `is_bps`: the quantity-weighted average fill against the arrival mid (the mid
at the first event at or after 09:30), in basis points. The arm sells, and the tool prints the value so
that a positive number means the average fill beat the arrival mid; read as a cost, negate it. The two
down days are costs for a seller and the up day is a gain, which is the point of publishing the three
together.

| day | drift sign | drift bp | IS bp (`is_bps`) | participation % | fills | total USD |
|---|---|---|---|---|---|---|
| 2019-01-30 | up | +67.90 | +12.630 | 0.402 | 595 | -61108.71 |
| 2019-03-27 | down | -78.97 | -18.489 | 0.323 | 232 | +26853.63 |
| 2019-12-30 | down | -58.21 | -47.679 | 0.826 | 670 | +20491.24 |

## What the three days say together

The sign of the shortfall is the sign of the window's drift on all three days, and the size is not a
constant share of it: 12.630 bp of a +67.90 bp move, -18.489 of -78.97, -47.679 of -58.21. A 50,000-share
TWAP at 0.3 to 0.8 % of printed volume does not move the price much itself, so what it pays or earns is
mostly the market's move while it works; the day worth publishing alone would have decided the sign.
Two things follow that a single-day number hides. First, a positive shortfall is not evidence of bad
execution and a negative one is not evidence of skill: the arm is the same on all three days. Second,
the total PnL column disagrees in sign with the shortfall on all three days: -61,108.71 USD on
2019-01-30 while the fills beat the arrival mid by 12.630 bp, and +26,853.63 and +20,491.24 USD on the
two down days where the fills cost 18.489 and 47.679 bp. Total PnL is the drift on the whole surviving
inventory, shortfall is only the fills against the arrival mid; they answer different questions.

## Limits

Public Nasdaq sample days, not a licensed tape, and not the days any of these orders traded on. One
symbol, one size, one arm and one benchmark (the arrival mid; the VWAP benchmark is printed by the same
tool but not tabulated here). Windows bounded to the first 2,000,000 records, which cover about two
thirds, a third and nearly all of the day rather than a fixed time band. Fees and rebates are zero and
the fill rule is the tool's own, so the numbers are a measurement of this arm on these windows, not a
forecast of a production schedule's cost.
