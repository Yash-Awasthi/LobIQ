# Results

One line of claim and a confidence label for every result file here. One vocabulary, four labels:
`measured`, `measured-with-caveat`, `record-only`, `needs-verify`.

- `measured`: the document reports numbers a command in it produces, on data that exists, and no
  material caveat is stated.
- `measured-with-caveat`: numbers exist, but the document itself states a limitation that changes how
  far they generalise.
- `record-only`: a historical record whose inputs or code were removed, so it cannot be rebuilt today.
- `needs-verify`: a claim the document asserts but does not show evidence for.

A file that honestly earns none of these is not given one. `ls docs/results/*.md` is the authority for
which rows belong here.

| file | one-line claim | confidence |
|---|---|---|
| book-models.md | Multi-level OFI, a Markov chain of the top of book and LOB-Bench realism, fitted on five Nasdaq days' mornings and scored on their afternoons. | measured |
| container-images.md | One Dockerfile builds a 1.95 GB dev image with the tested tree and a 255 MB slim runtime, both from ubuntu:24.04 pinned by digest; the slim image runs the tools with no compiler or vcpkg. | measured-with-caveat |
| cache-sim.md | Cachegrind cache and branch counters for the three hottest loops: reproducible per build, but simulated counters, not silicon. | measured-with-caveat |
| day-stores.md | How the three public Nasdaq sample days were downloaded, checked and ingested, and the 2026-11-26 downloader defect that forced one full re-download. | measured |
| dev-container.md | The dev image carries vcpkg, a warm ccache and a tested release tree; a fresh container reaches a green ctest in 25 s. | measured-with-caveat |
| execution-quality.md | SEC Rule 605-style execution quality for the whole Nasdaq tape of one real day, not for our own orders. | measured-with-caveat |
| execution-shortfall-3days.md | The same 50,000-share TWAP sale on three public Nasdaq sample days, one up window and two down, with drift measured and shortfall following its sign. | measured-with-caveat |
| findings.md | The ledger: every number the repository asserts, with the command and commit that backs it. | measured-with-caveat |
| gate.md | Every tool on one bounded workload, with cachegrind instructions gated in CI and wall-clock ns/event published ungated. | measured-with-caveat |
| latency-ladder-real.md | The maker and execution latency ladders on the first 2,000,000 records of SPY on a public Nasdaq sample day: spread capture halves near 2.33 ms, shortfall is flat at 12.63-12.65 bp. | measured-with-caveat |
| latency-stages.md | Where one SPY window's wall clock goes, in four stages: parse+book update dominates at 275 ns p50 and about 42 % of the run, and the clock floor is 28 ns. | measured-with-caveat |
| lead-lag.md | How often one symbol's mid moves are followed within 1 s by another's, against a 2 s placebo. | measured-with-caveat |
| latency-ladder-wide.md | The maker and execution ladders from 250 us to 500 ms on the same real-day window: maker spread capture halves near 90.5 ms, taker shortfall stays within 0.08 bp. | measured-with-caveat |
| leader-walkforward.md | The maker's leader filter, chosen on train days and scored on test days, with paired bootstrap intervals. | measured-with-caveat |
| maker-walkforward-2019.md | The imbalance maker threshold picked on 2025 train days and scored on the 2019-10-18 test day, under three fee and rebate caps. | measured-with-caveat |
| maker-walkforward.md | The imbalance maker threshold picked on train days and scored on four later test days, with rebate caps, paired intervals and a latency ladder. | measured-with-caveat |
| max-performance.md | Peak throughput with turbo on: order book, prediction-market replay and a full Nasdaq day. | measured-with-caveat |
| microstructure-2019.md | OFI, micro-price, queue position, order lifetimes, trade costs, VPIN and Hawkes, fitted on 2025 train days and scored on the 2019-10-18 test day. | measured-with-caveat |
| microstructure.md | OFI, micro-price, queue position, order lifetimes, trade costs, VPIN and Hawkes, fitted on two train days and scored on four test days. | measured-with-caveat |
| rl-vectorised.md | N workers over stored days with a seed each; fixture episodes reproduce byte-identically serial vs vectorised, with 2/4-worker wall clock and a day/seed table. | measured-with-caveat |
| ms2-book-study.md | Book variants compared against std::map on identical BBO streams, from a study whose other variants were removed on 2026-10-09. | record-only |
| surveillance.md | Spoofing, layering and quote-stuffing candidates per stored day, for review rather than as findings. | measured-with-caveat |
