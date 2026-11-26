# The wide latency ladder: 250 microseconds to 500 milliseconds

<!-- result-header
machine: x86-64 4-core, Ubuntu 24.04, g++ 13.3.0 (Docker container, WSL2 host)
date: 2026-11-26
commit: 1529241
seed: none
train: none
test: none
chosen: none
command: itch_latency /build/data/store-01302019 SPY naive --points 250,500,1000,2500,5000,10000,25000,50000,100000,250000,500000 --max-messages 2000000 --report DIR
raw: public Nasdaq ITCH 5.0 sample day 01302019 (2019-01-30), https://emi.nasdaq.com/ITCH/Nasdaq%20ITCH/01302019.NASDAQ_ITCH50.gz, sha256 8c97b5b13bc451c012c2466fb7e258da134dab29aa47b67fe7b0088c78e870be, not in the repository
-->

The narrow ladder stops at 2.5 ms, which is where a colocated box lives. This one runs the same window
from 250 microseconds to 500 milliseconds, so the far end covers a slow path and a shared machine. Same
data as `docs/results/latency-ladder-real.md`: Nasdaq's public ITCH 5.0 sample day `01302019`
(2019-01-30), 8,713 symbols, gzip `gzip -t` clean, SHA-256
`8c97b5b13bc451c012c2466fb7e258da134dab29aa47b67fe7b0088c78e870be`, ingested to a 4.9 GiB store. Same
window: the first 2,000,000 records of the SPY slice, printed by the tool as `window: first 2000000
records of the store`, about two thirds of that symbol's day.

Latency is applied to market data and to order entry alike, so a rung is a round trip of twice the
value. `naive` is the maker arm (it joins the best bid and ask); `twap` for 50,000 shares with
`max_position=50000 kill_loss=100000000000` is the execution arm.

| one-way | maker total USD | maker spread USD | maker fills | maker IS bp | maker part. % |
|---|---|---|---|---|---|
| 250 us | -952.84 | 3744.96 | 19030 | 12.992 | 8.507 |
| 500 us | -1217.91 | 3491.15 | 18850 | 13.044 | 8.254 |
| 1 ms | -1240.20 | 3299.96 | 18661 | 13.016 | 8.107 |
| 2.5 ms | -1340.93 | 3101.19 | 18417 | 12.940 | 7.894 |
| 5 ms | -1909.65 | 2947.57 | 18147 | 12.981 | 7.703 |
| 10 ms | -2184.58 | 2738.55 | 17925 | 12.960 | 7.547 |
| 25 ms | -1922.37 | 2489.95 | 16954 | 12.949 | 7.193 |
| 50 ms | -1900.69 | 2136.47 | 15729 | 12.695 | 6.899 |
| 100 ms | -2612.35 | 1810.45 | 13998 | 12.334 | 6.509 |
| 250 ms | -2265.47 | 1236.88 | 10042 | 11.607 | 5.414 |
| 500 ms | -1600.97 | 812.11 | 5933 | 10.613 | 4.220 |

| one-way | taker total USD | taker fills | taker IS bp | taker part. % |
|---|---|---|---|---|
| 250 us | -61132.64 | 599 | 12.605 | 0.402 |
| 500 us | -61131.64 | 599 | 12.606 | 0.402 |
| 1 ms | -61129.17 | 597 | 12.609 | 0.402 |
| 2.5 ms | -61090.08 | 597 | 12.649 | 0.402 |
| 5 ms | -61104.32 | 593 | 12.635 | 0.402 |
| 10 ms | -61059.78 | 591 | 12.681 | 0.402 |
| 25 ms | -61068.60 | 593 | 12.672 | 0.402 |
| 50 ms | -61046.98 | 589 | 12.694 | 0.402 |
| 100 ms | -61028.99 | 585 | 12.715 | 0.402 |
| 250 ms | -61073.19 | 575 | 12.669 | 0.402 |
| 500 ms | -61055.35 | 568 | 12.687 | 0.402 |

Where each strategy bends.

The maker bends late and hard, and it is the spread capture that bends, not a positive PnL: the run
loses money at every rung, so there is no breakeven for the tool to name. Spread capture starts at
3,744.96 USD at 250 us and ends at 812.11 at 500 ms, a 78 % loss; half of the first value (1,872.48)
falls between the measured 50 ms (2,136.47) and 100 ms (1,810.45) knots, which interpolates to about
90.5 ms. Fills fall 19,030 to 5,933 and participation 8.51 % to 4.22 % over the same span, so most of
the decay after 100 ms is orders that no longer arrive in time rather than a worse price on the ones
that do.

The execution arm does not bend in this band at all: shortfall against the arrival mid is 12.605 bp at
250 us and 12.687 bp at 500 ms, a 0.08 bp rise across a 2,000x change in latency, with participation
pinned at 0.402 % and fills drifting 599 to 568. A 50,000-share TWAP on this window trades four parts
in a thousand of the printed volume; the wire is not what sets its cost, the child schedule is. That is
a statement about this schedule on this window, not a claim that latency is free for a taker: a
participation-heavy parent would meet the queue instead of the clock.

Limits: one symbol, one public sample day, one 2-million-record window. At 500 ms one-way, a rung of
the ladder spans fewer round trips than the window has minutes, so the top two rungs are coarse
measurements rather than a curve; the crossing reported above (about 90.5 ms) is a linear interpolation
between two measured knots, made with the same rule as `src/backtest/budget.hpp`.
