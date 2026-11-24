# How trading firms work, and where LobIQ fits

What electronic market makers and high-frequency firms do, from what they publish themselves, and
which part of LobIQ does the same job at small scale. LobIQ trades on paper only; the comparisons
are about the engineering and the research, not about scale or results.

## The business

Electronic market makers (Citadel Securities, Jane Street, Optiver, IMC, Susquehanna, HRT and
others) quote prices on both sides, on many venues, with their own capital: Optiver, Jane Street,
HRT, Jump and DRW trade only their own money, with no clients ([Pragmatic Engineer][pe]). A maker
earns the spread and exchange rebates, and loses to informed traders (adverse selection) and to
price moves while it holds inventory. Not all of it is microseconds: part of Jane Street's recent
gains came from strategies that hold positions for minutes to days ([Reuters, via search][reuters]).

| What decides a maker's PnL | Where LobIQ measures or models it |
|---|---|
| Spread captured, rebates and fees | Every backtest splits PnL into spread, inventory and fees, checked after every event (`src/backtest/`) |
| Adverse selection | The backtest's adverse-selection term; the Glosten-Milgrom model in the studio's Models tab; VPIN in `itch_study` |
| Inventory risk | Avellaneda-Stoikov and GLFT quoting (`avellaneda_stoikov`), the micro-price maker's inventory skew (`microprice`), risk limits |
| Queue position | Virtual orders join the real queues behind real orders (`src/engine/replay_exchange.hpp`); queue value in `itch_study` |
| Being picked off by a faster trader | Market-data and order-entry latency in every backtest; the latency sweep (`scripts/latency_sweep.sh`) |

## The stack, as a table with the numbers in it

Each row: what a firm publishes about that stage, what LobIQ implements, the measured number with its
source (the R-numbers are records in `docs/exec/PERF.md`, each with its machine and date), and what
it does not do. A stage nobody measured is a stage nobody can claim, and those rows say unmeasured.

| Stage | What the firms describe | What LobIQ implements | Measured here | What it does not do |
|---|---|---|---|---|
| Market data in hardware | Optiver on FPGAs for low-latency trading ([FPL 2020 talk][optiver-fpga]); Jane Street runs chip-design puzzles and competitions ([blog][js]) | `fpga/itch_parser.sv`: ITCH 5.0 parsed 8 bytes a clock, one message a clock, output one clock after a message's last byte | Field-identical to the C++ decoder on every frame in Verilator (shifting one field offset makes it fail) | No card, no place-and-route: simulated hardware only, and no feed handler to put it in front of |
| Memory and the TLB | HRT: 4 KiB pages cover about 8 MiB; 2 MiB pages cover about 4 GiB and cut a random-access benchmark about 4.5 times ([HRT Beat][hrt]) | Pools that grow by `mremap` into 2 MB-aligned ranges and keep huge pages (`src/core/pool.hpp`) | Ring write p99 1.8 us -> 104-136 ns, p99.9 3.4-6.4 us -> 223-244 ns (R2); book worst case 292-299 us -> 36-43 us (R15) | no 1 GiB page path; no TLB measurement of our own; a laptop, not an isolated host |
| Moving messages between components | Jane Street on scaling a critical message bus ([blog][js]) | Lock-free single-producer single-consumer rings between feed, trading and recording threads (`src/core/spsc.hpp`) | Same R2 numbers as above; steady state allocates nothing (`alloc_test`) | One process on one machine: no cross-host bus, no shared memory between boxes |
| Order books | Every firm rebuilds venues' books from their feeds | `src/book/tick_book.hpp` and a map book that must agree with it | p50 41-48 ns per update, 248 instructions, 1.4-1.7 branch misses (R11); a full day rebuilt and hash-checked at 114-121M messages/s on 16 threads, 5.6-7.0 s for 775-847M messages (R17); one core about 11M frames/s (R13) | One venue (Nasdaq ITCH 5.0). No consolidated cross-venue book, no options or futures feeds |
| Features | Jane Street's event-driven feature engineering for neural networks ("Flex Model", [blog][js]) | Streaming features per event (`src/strategy/features.hpp`); multi-level OFI and the Markov chain of the book (`itch_mlofi`, `itch_markov`) | Unmeasured as a standalone runtime: the features live inside the engine's 177 ns per message (R1) | No neural network, no GPU, no learned feature store |
| Simulation and synthetic data | Jane Street asks whether autoregressive diffusion can generate market data ([blog][js]); academic work does the same (TRADES, LOB-Bench) | A queue-reactive generator (`gen_day`) and a realism scorecard with LOB-Bench's statistics (`itch_realism`); LOBSTER export for the deep-learning benchmarks (`itch_lobster`) | The scorecard runs and is unit-tested, but **no scorecard number is published in this repository** | Not calibrated against any published generator; the synthetic days exercise tools, they do not support research conclusions |
| Learning to trade | Reinforcement learning environments in research (mbt_gym, ABIDES-Gym, JAX-LOB) | A Gymnasium-style environment over the real queues (`rl/lobiq_env.py`) | Unmeasured: no agent trained here, no episode statistics published | No trained agent and no RL result. The environment is plumbing |
| Risk and order management | Pre-trade checks, kill switches, position limits | `src/exec/`: pre-trade risk, an order manager state machine, a ledger, a kill switch, fault injection | Risk check 25.3 ns, order cycle 78 ns (R10); fault campaigns at 20-30% dropped, duplicated and delayed reports with zero illegal order states | No exchange connectivity and no client allocation: it never sends an order, by gate |
| Languages | Jane Street: OCaml from research to trading and monitoring ([search summary][jsocaml]); HRT hires for low-level C++ | C++23 for the engines, Python for the studio and research glue, SystemVerilog for the parser | 417 GoogleTest cases and the end-to-end script runs in `ctest` (`ctest -N`: 431 entries); gate table in `docs/results/gate.tsv` | No kernel modules, no OCaml, no Rust |


## What LobIQ does not do

No live order entry (a CI gate forbids the code), no colocation, no kernel-bypass network cards and
no exchange connectivity. The latency figures are a laptop's, measured with care; a production
stack would add hardware timestamping, custom NICs and much more. The research results are honest
about decay: most edges found on December 2025 days had faded by June 2026, and the walk-forward
maker test in `docs/results/maker-walkforward.md` loses money on every symbol of every day.

The table above is the honest version of this section: every row carries either a number with a
source or the word unmeasured.

## Sources

- [hrt]: Hudson River Trading, "Low Latency Optimization: Understanding Huge Pages (Part 1)", https://www.hudsonrivertrading.com/hrtbeat/low-latency-optimization-part-1/
- [js]: Jane Street blog, https://blog.janestreet.com/ (posts of August to October 2026: message bus, Flex Model, autoregressive diffusion for market data, ASIC puzzles)
- [optiver-fpga]: Williston Hayes (Optiver), "FPGAs and low latency trading", FPL 2020, https://www.youtube.com/watch?v=RCb8PsdipHI
- [pe]: The Pragmatic Engineer on Optiver, https://newsletter.pragmaticengineer.com/p/optiver
- [reuters]: Reuters on Jane Street's medium-frequency strategies, as summarised by a web search of October 2026
- [jsocaml]: Jane Street's technology page, as quoted in job listings found by the same search

[hrt]: https://www.hudsonrivertrading.com/hrtbeat/low-latency-optimization-part-1/
[js]: https://blog.janestreet.com/
[optiver-fpga]: https://www.youtube.com/watch?v=RCb8PsdipHI
[pe]: https://newsletter.pragmaticengineer.com/p/optiver
[reuters]: https://www.reuters.com/
[jsocaml]: https://www.janestreet.com/technology/
