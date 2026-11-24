# The ledger

<!-- result-header
machine: Lenovo 83JJ, i7-13650HX 14C/20T, Arch Linux (docs/exec/HW.md)
date: 2026-11-26
commit: 4cb7618
seed: 7
train: none
test: none
chosen: none
command: scripts/findings.sh --check
raw: docs/results/findings.tsv
-->

Every number this repository asserts, and how to check it. `scripts/findings.sh --check`
re-runs every row that carries a command and fails when one stops reproducing. A synthetic
row runs on the day the checker builds. A real-day row begins its command with
`@DAYS@ <store>,<store>`: the stores live under `LOBIQ_DATA` (`$HOME/data` by default),
the command reads them, and when one is absent the row is skipped by name - never a pass,
and never a failure. A row with no command at all was measured on a real Nasdaq day this
repository cannot re-download, and it says so by carrying none. The point of the table is
that a claim without a command and a commit is not a claim.

| claim | data | result | where | commit |
|---|---|---|---|---|
| The synthetic QRSIM day replays 375,561 messages and ends on BBO hash e18bce12ea55eca3, every run | synthetic S010725 (gen_day seed 7) | `e18bce12ea55eca3` | docs/results/gate.tsv | `854f8b2` |
| With a -43 bp target and 5 micro-dollars a share the largest order still under the target is 12,245 shares, interpolated between the measured 5,000 and 20,000 | synthetic S010725 | `12245` | docs/METHODS.md | `0f3a388` |
| The same run reports no maker breakeven: the PnL curve is flat in latency, so the tool answers NaN instead of naming a crossing the ladder never made | synthetic S010725 | `nan` | docs/METHODS.md | `0f3a388` |
| TWAP of 50,000 shares with the loss limit lifted measures 69.255 bp against the arrival mid | synthetic S010725 | `69.255` | docs/STRATEGIES.md | `c9bdca2` |
| The execution-quality report prints 6 table rows for that day (its header and separator excluded here) | synthetic S010725 | `6` | docs/results/execution-quality.md | `c9bdca2` |
| The surveillance report prints 11 table rows: leads for a reviewer, not findings | synthetic S010725 | `11` | docs/results/surveillance.md | `c9bdca2` |
| The multi-level OFI report prints 4 table rows on the one-symbol synthetic day | synthetic S010725 | `4` | docs/exec/INDEX.md | `c9bdca2` |
| SPY leads IVV on both stored Nasdaq sample days: 261,871 SPY mid moves, 63.9% answered the same way within 1 s against a 50.3% placebo, an edge of +13.5 pp | stored Nasdaq days 2019-01-30 (SPY mid +108.5 bp) and 2019-03-27 (SPY mid -25.1 bp), read together | `days=2,moves=261871,edge=+13.5` | docs/results/findings.md | `4cb7618` |
| The same two days disagree on direction: SPY's mid over 10:00:00-15:30:00 rose 108.5 bp on 2019-01-30 and fell 25.1 bp on 2019-03-27 | Nasdaq 2019-01-30 (SPY mid 264.5550 -> 267.4250) and 2019-03-27 (SPY mid 280.6900 -> 279.9850) | `01302019 +108.5 03272019 -25.1` | docs/results/findings.md | `4cb7618` |

Regenerate with `scripts/findings.sh --write` (or `lobiq findings --write`).
