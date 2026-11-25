# Reinforcement learning

`rl/lobiq_env.py` wraps the queue-position backtester as an environment with Gymnasium's `reset()` and
`step()` shape, standard library only. It does not model the market in Python: it starts the
backtester's `agent` strategy (`strategies/agent.cpp`) as a child process and exchanges one line of
text each way, so a policy quotes in the recorded queues with the same latency, fees, risk limits and
accounting as any other strategy. A run needs a stored day, the symbol and the built tools.

```
env = LobiqEnv(store, symbol, step_ms=1000, params=(), bin_dir=None)
```

`bin_dir` is found in `$LOBIQ_BIN`, then `bin/`, `build/native/apps` and `build/release/apps` in the
repository, then `shutil.which("itch_backtest")`; when none of them holds the binary the constructor
raises `FileNotFoundError("itch_backtest not found: build LobIQ or set LOBIQ_BIN")`. `reset(seed=None,
options=None)` starts `itch_backtest <store> <symbol> agent step_ms=<step_ms> <params...>`, reads the
first `obs ` line and returns `(obs, {})`. `seed` and `options` exist for the signature and are ignored.

The action is a tuple `(bid_offset, ask_offset, size)`: offsets in ticks behind the best (0 joins the
best, -1 leaves that side empty), size in shares. `None` means flat and is written to the child as the
literal `flat`. `step` writes one line, `"BID_OFFSET ASK_OFFSET SIZE"`. The quotes stay pegged to the
best until the next step and nothing is read between steps, so the replay runs at full speed.

## Observations

`obs` is a dictionary with the keys `t`, `mid`, `bid`, `ask`, `bid_qty`, `ask_qty`, `inventory`,
`pnl` and `features`, emitted once per `step_ms` of market time. `strategies/agent.cpp` fills it:

| key | value |
|---|---|
| `t` | `v.now`, the strategy clock in nanoseconds |
| `mid` | mid price in ticks, `-1.0` when `v.mid` is NaN |
| `bid`, `ask` | best bid and ask, `b.bid_px` and `b.ask_px`, raw Px units of 1e-4 USD per share |
| `bid_qty`, `ask_qty` | sizes resting at those prices, `b.bid_qty` and `b.ask_qty` |
| `inventory` | `v.inventory`, shares, signed |
| `pnl` | `v.pnl * 1e-6`, USD for the run so far |
| `features` | the backtester's streaming feature vector, `v.features[0..v.n_features)`, serialised with `%.6g` |

## Reward

`step` returns `(obs, reward, terminated, truncated, info)`. During the day `reward` is
`obs["pnl"] - last_pnl`: the change in the run's total PnL, in USD, since the previous observation.
`truncated` is False throughout and `info` is `{}`.

At the end of the day `step` returns `(last_obs, total_usd - last_pnl, True, False, summary)`, where
`total_usd` is read from the backtester's tab-separated summary line. That total is taken after the
end-of-day flatten, so the last reward includes the flatten. `info` on that step is the run's summary
(`total_usd`, `fills` and the rest of its counters).

## Episode length

One episode is one stored day. Observations arrive once per `step_ms` of market time, and the episode
ends when the replay of that day ends and the backtester writes its summary. There is no fixed number
of steps to reach from the environment's side, and no episode spans more than one day.

## What is deliberately excluded

- Live order entry. Decision D1 in [DECISIONS.md](exec/DECISIONS.md) is "never": no live venue, no
  order endpoint, no keys, no signing code. The environment talks to a replay.
- Any new dependency on the C++ build. The wrapper is standard library Python; the `agent` strategy
  already ships with the backtester.
- GPU execution and vectorisation. One environment, one symbol, one policy.
- Reward shaping. The reward is the change in PnL, nothing else; shaping is the policy's business.
- Multi-day episodes. An episode is the stored day.
- A training loop. The repository ships the environment and its test, not an algorithm or a set of
  hyperparameters.

## Proof

`rl/test_env.py` is the end-to-end check. It builds a synthetic day by piping `gen_day 7 60` into
`ingest`, asserts the observation keys are a superset of `{t, mid, bid, ask, inventory, pnl,
features}`, then runs a 100-share episode that joins both sides with `maker_rebate=2000`,
`taker_fee=3000` and `step_ms=5000`. It asserts the episode took more than 100 steps and at least one
fill, that the summary's `total_usd` is the same value as `itch_backtest <store> QRSIM naive
max_inventory=1000000000 ...` writes for the same day, and that the summed rewards come within 1e-6
of it. The test is registered as `RL.AgentThatJoinsIsNaive` at `tests/CMakeLists.txt` line 55,
inside `if(Python3_FOUND)`; it needs `gen_day`, `ingest` and `itch_backtest`, so the C++ build is its
dependency. The C++ side cannot be built in this environment, so the test is registered but not run
here.

See also [STRATEGIES.md](STRATEGIES.md) for the strategy catalogue and the backtester's model, and
[DECISIONS.md](exec/DECISIONS.md) for the decision record.
