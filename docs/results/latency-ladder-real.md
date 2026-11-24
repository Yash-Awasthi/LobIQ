# The latency ladder on a real Nasdaq day

<!-- result-header
machine: x86-64 4-core, Ubuntu 24.04, g++ 13.3.0 (Docker container, WSL2 host)
date: 2026-11-26
commit: 173ea5b
seed: none
train: none
test: none
chosen: none
command: itch_latency /build/data/store-01302019 SPY naive --points 0,5,10,25,50,100,250,500,1000,2500 --max-messages 2000000 --report DIR
raw: public Nasdaq ITCH 5.0 sample day 01302019 (2019-01-30), https://emi.nasdaq.com/ITCH/Nasdaq%20ITCH/01302019.NASDAQ_ITCH50.gz, sha256 8c97b5b13bc451c012c2466fb7e258da134dab29aa47b67fe7b0088c78e870be, not in the repository
-->

On the synthetic day the ladder is flat below 250 microseconds, because `gen_day` prints about 16
events per second and a sub-millisecond ladder cannot bend on a day that quiet. This document is the
same ladder on a real day, bounded to a window the tool prints.

Data: Nasdaq's public ITCH 5.0 sample day `01302019` (2019-01-30). It is a public sample published
by Nasdaq for testing, not production data and not a tape anyone traded against here. The download is
4,764,426,091 bytes, `gzip -t` passes, its SHA-256 is
`8c97b5b13bc451c012c2466fb7e258da134dab29aa47b67fe7b0088c78e870be`, and `ingest` read 14,192,816,164
raw bytes into a 4.9 GiB store covering 8,713 symbols in 1,286 s.

Window: the first 2,000,000 records of the SPY slice of that store, printed by the tool as
`window: first 2000000 records of the store`. The bound is real rather than decorative: at 3,000,000
records the same run reproduces the whole SPY slice (35,703 fills, -2,202.05 USD), so the window is
about two thirds of the symbol's day. Every number below is about that window, not the whole day.

One-way latency is applied to market data and to order entry alike, so a rung is a round trip of twice
the value. Strategy `naive` joins the best bid and ask; the execution arm is `twap` for 50,000 shares
with the parent size lifted above the default loss stop (`max_position=50000
kill_loss=100000000000`).

| one-way us | total USD | spread USD | fills | IS bp | participation % |
|---|---|---|---|---|---|
| 0 | -641.75 | 6267.98 | 22756 | 11.237 | 13.187 |
| 5 | -818.07 | 6045.63 | 22385 | 11.300 | 12.853 |
| 10 | -1042.75 | 5752.25 | 21703 | 11.309 | 12.256 |
| 25 | -1264.39 | 4750.86 | 20059 | 12.424 | 10.175 |
| 50 | -1095.50 | 4276.40 | 19421 | 12.725 | 9.275 |
| 100 | -1060.45 | 4013.57 | 19231 | 12.677 | 8.904 |
| 250 | -952.84 | 3744.96 | 19030 | 12.992 | 8.507 |
| 500 | -1217.91 | 3491.15 | 18850 | 13.044 | 8.254 |
| 1000 | -1240.20 | 3299.96 | 18661 | 13.016 | 8.107 |
| 2500 | -1340.93 | 3101.19 | 18417 | 12.940 | 7.894 |

| one-way us | total USD | fills | IS bp | participation % |
|---|---|---|---|---|
| 0 | -61108.71 | 595 | 12.630 | 0.402 |
| 5 | -61137.15 | 597 | 12.600 | 0.402 |
| 10 | -61137.15 | 597 | 12.600 | 0.402 |
| 25 | -61136.16 | 597 | 12.601 | 0.402 |
| 50 | -61135.44 | 598 | 12.602 | 0.402 |
| 100 | -61134.15 | 597 | 12.603 | 0.402 |
| 250 | -61132.64 | 599 | 12.605 | 0.402 |
| 500 | -61131.64 | 599 | 12.606 | 0.402 |
| 1000 | -61129.17 | 597 | 12.609 | 0.402 |
| 2500 | -61090.08 | 597 | 12.649 | 0.402 |

Where it bends. The maker has no edge to lose on this window: it loses 641.75 USD at zero latency,
so the tool reports the execution curve rather than naming a breakeven that the ladder never crossed.
What does bend is the spread capture that the edge is made of: 6,267.98 USD at zero latency, 3,101.19
at 2.5 ms, and half of the first value (3,133.99) falls between the measured 500 us (3,491.15) and
2,500 us (3,101.19) knots, which interpolates to about 2.33 ms. Fills fall with it, 22,756 to 18,417,
and participation 13.19 % to 7.89 %.

The execution curve does not bend in the same band: shortfall against the arrival mid is 12.630 bp at
zero latency and 12.649 bp at 2.5 ms, a 0.02 bp move inside the same window. A 50,000-share TWAP on
this window trades 0.4 % of the printed volume, so the wire is not what sets its cost; the schedule
is. Saying the ladder is flat for a taker is a statement about that schedule on this window, not a
claim that latency is free.

Limits of the measurement: one symbol, one public sample day, one window of about 2.0 million
records; the maker arm has no positive edge at any rung, so the "bend" reported for it is the decay of
spread capture rather than a PnL breakeven; and the two interpolation points are linear between
measured knots, as `src/backtest/budget.hpp` does for the budget command.
