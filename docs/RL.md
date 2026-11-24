# Reinforcement learning

`rl/lobiq_env.py` wraps the queue-position backtester as an environment with Gymnasium's `reset()` and
`step()` shape and its own space objects (`rl/spaces.py`), standard library only. It does not model
the market in Python: it starts the backtester's `agent` strategy (`strategies/agent.cpp`) as a child
process and exchanges one line of text each way, so a policy quotes in the recorded queues with the
same latency, fees, risk limits and accounting as any other strategy. A run needs a stored day, the
symbol and the built tools.

```
env = LobiqEnv(store, symbol, step_ms=1000, params=(), bin_dir=None)
```

`bin_dir` is found in `$LOBIQ_BIN`, then `bin/`, `build/native/apps` and `build/release/apps` in the
repository, then on `PATH`; the executable inside it is resolved with `shutil.which`, so a Windows
`itch_backtest.exe` and a `itch_backtest.cmd` both work. When none is found the constructor raises
`FileNotFoundError("itch_backtest not found: build LobIQ or set LOBIQ_BIN")`. `reset(seed=None,
options=None)` starts `<bin>/itch_backtest <store> <symbol> agent step_ms=<step_ms> <params...>`,
reads the first `obs ` line and returns `(obs, {})`. `seed` seeds `action_space`; `options` exists fo
the signature and is ignored.

The action is a tuple `(bid_offset, ask_offset, size)`: offsets in ticks behind the best (0 joins the
best, -1 leaves that side empty), size in shares. `None` means flat and is written to the child as the
literal `flat`. `step` writes one line, `"BID_OFFSET ASK_OFFSET SIZE"`. The quotes stay pegged to the
best until the next step and nothing is read between steps, so the replay runs at full speed.

## Gymnasium surface

`env.observation_space`, `env.action_space` and `env.metadata` are the attributes a Gymnasium consume
reads first, and `rl/spaces.py` carries the methods they use: `shape`, `low`, `high`, `contains(x)`
and `sample()`, with a seed on every space.

| attribute | what it is |
|---|---|
| `observation_space` | a `Dict` of the nine observation keys: `Box(0, inf)` for `t`, `Box(0, inf)` for the two sizes, `Box(-inf, inf)` for mid, prices, inventory and PnL, and `Box(shape=None)` for `features`, whose length the model decides |
| `action_space` | a `Tuple` of two `Box(-9, 9, int)` offsets and one `Box(0, 1000000, int)` size, with `allow_none=True` for the flat action |
| `metadata` | `{"render_modes": []}`, because there is nothing to render |

`reset` checks the first observation against `observation_space` and raises instead of returning an
observation no space describes. `step` refuses an action outside `action_space` with a `ValueError`
that names the triple it wanted, so a policy's typo is an error at the call and not a silent `int()`
truncation. `action_space.sample()` is reproducible: `reset(seed=n)` seeds it, and a `Tuple` or a
`Dict` seeds its members, so one seed gives one sample all the way down. The market's own seed is not
this one; it is `seed=<n>` in `params`, read by the backtester.

Not in the surface: wrappers, `render()`, `spec`/registration and `gymnasium.make()`. Each is a
dependency or an abstraction nothing here uses, and the four methods above are what a policy needs.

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
(`total_usd`, `fills` and the rest of its counters). A day that ends is terminated; the environment
has no time limit of its own, so nothing is ever truncated.

## Episode length

One episode is one stored day. Observations arrive once per `step_ms` of market time, and the episode
ends when the replay of that day ends and the backtester writes its summary. There is no fixed numbe
of steps to reach from the environment's side, and no episode spans more than one day.

## Baselines

`rl/baselines.py` holds three schedules, so an episode's reward can be read against something that
does not learn. Each quotes through the same action space and stops adding on a side once
`max_inventory` shares are held (500 by default):

| policy | action every step |
|---|---|
| `random` | uniform offsets 0-2 ticks and a size from 1 to `max_size`, seeded |
| `twap` | the same `size` on both sides at the touch: a time-weighted quote |
| `pov` | `participation` of the thinner side's resting size, capped by `max_size` |

`pov` is participation of the visible touch, not of the day's traded volume: the observation carries
the shares at the best bid and ask and nothing else.

`rl/record_episode.py` writes one episode as JSON (`rl/episode.json` is the committed one) with the
policy, the engine, the seed, the parameters, one row per step (`t`, `mid`, `inventory`, `pnl`,
`reward`) and the actions, so the reward scale is a file and not a claim. `--check` recomputes the
episode and fails on any difference, which keeps the file tied to the code that produced it.

The committed episode comes from `rl/fixture_itch_backtest.py`, the stand-in engine, because the C++
tools cannot be built on this machine. It shows the units a learner sees -- 0.00 to 0.02 USD per step,
0.03 (random) to 0.24 (twap) USD over the episode -- and it is not a market result. The same command
pointed at a stored day and built tools (`python rl/record_episode.py --bin build/release/apps
--policy twap ~/data/store-S121025-v50 INTC`) writes numbers that are.

| policy | total USD, fixture episode | fills |
|---|---|---|
| twap, size 100 | 0.240000 | 24 |
| pov, participation 0.1 | 0.120000 | 24 |
| random, size 1-100 | 0.029300 | 6 |

## What is deliberately excluded

- Live order entry. Decision D1 in [DECISIONS.md](exec/DECISIONS.md) is "never": no live venue, no
  order endpoint, no keys, no signing code. The environment talks to a replay.
- Any new dependency on the C++ build. The wrapper is standard library Python; the `agent` strategy
  already ships with the backtester.
- GPU execution and vectorised environments. One environment, one symbol, one policy; the space
  objects are this repository's, not Gymnasium's, and there is no wrapper table.
- Reward shaping. The reward is the change in PnL, nothing else; shaping is the policy's business.
- Multi-day episodes. An episode is the stored day.
- A training loop. The repository ships the environment and its test, not an algorithm or a set of
  hyperparameters.

## Proof

`rl/test_api.py` proves the surface without a built tree. It starts `rl/fixture_itch_backtest.py` -- a
stand-in that speaks the same protocol and keeps the same accounting, and reads no market -- and
asserts the nine observation keys and their space, that `action_space` refuses a negative size, a
ten-tick offset, a short tuple and a fractional offset, that `step` raises `ValueError` on a refused
action, that one seed gives one sample and another seed another, that a completed episode is 13 steps
with 24 fills, that `truncated` is never true, and that the rewards add up to the summary's
`total_usd`. `python rl/test_api.py` prints
`rl api ok: 9 observation keys, action_space refuses, 13 steps, 24 fills, rewards sum to 0.240000 =
total_usd 0.240000`.

`rl/test_baselines.py` proves the baselines and the record: an unknown policy name is refused, the
ten-tick offset refused, the withdrawn side at the inventory cap, `pov` at 10 % of a 500-share
touch and at its own ceiling, one seed giving one random sequence and another seed another, every
action inside `action_space`, the three totals above from the fixture engine, each policy's rewards
summing to its own total, and `rl/episode.json` equal to a fresh record.
`python rl/test_baselines.py` prints `rl baselines ok: twap 0.240000 USD, pov 0.120000 USD, random
0.029300 USD over 13 steps; the rewards sum to each total; episode.json is current`.

`rl/test_env.py` is the end-to-end check against the real engine. It builds a synthetic day by piping
`gen_day 7 60` into `ingest`, asserts the observation keys are a superset of `{t, mid, bid, ask,
inventory, pnl, features}`, then runs a 100-share episode that joins both sides with
`maker_rebate=2000`, `taker_fee=3000` and `step_ms=5000`. It asserts the episode took more than 100
steps and at least one fill, that the summary's `total_usd` is the same value as `itch_backtest
<store> QRSIM naive max_inventory=1000000000 ...` writes for the same day, and that the summed rewards
come within 1e-6 of it. The test is registered as `RL.AgentThatJoinsIsNaive` at
`tests/CMakeLists.txt` line 55, inside `if(Python3_FOUND)`; it needs `gen_day`, `ingest` and
`itch_backtest`, so the C++ build is its dependency. The C++ side cannot be built in this environment,
so the test is registered but not run here.

See also [STRATEGIES.md](STRATEGIES.md) for the strategy catalogue and the backtester's model, and
[DECISIONS.md](exec/DECISIONS.md) for the decision record.
