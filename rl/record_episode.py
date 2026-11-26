"""One recorded episode of a baseline policy, as JSON, so the reward scale is on disk.

    python rl/record_episode.py --fixture --policy twap --out rl/episode.json
    python rl/record_episode.py --check --fixture --policy twap --out rl/episode.json
    python rl/record_episode.py --bin build/release/apps --policy pov ~/data/store-S121025-v50 INTC

`--fixture` runs `rl/fixture_itch_backtest.py`, a stand-in engine that reads no market, because the
C++ tools cannot be built on every machine; a real record is the same command pointed at a stored
day. The record says which engine made it, and `--check` recomputes the file and fails on any
difference, so a record cannot drift away from the code that produced it.
"""

import argparse
import json
import math
import os
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from baselines import make  # noqa: E402
from lobiq_env import LobiqEnv  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))


def record(policy_name, store, symbol, step_ms=1000, params=(), bin_dir=None, seed=0, policy_kw=None,
           engine="itch_backtest"):
    """Run one episode and return everything worth recording, rounded so the JSON is stable."""
    policy = make(policy_name, **(policy_kw or {}))
    policy.reset(seed)
    env = LobiqEnv(store, symbol, step_ms=step_ms, params=params, bin_dir=bin_dir)
    obs, _ = env.reset(seed=seed)
    rows, actions, info = [], [], {}
    while True:
        action = policy.act(obs)
        actions.append(None if action is None else [int(x) for x in action])
        obs, reward, terminated, truncated, info = env.step(action)
        rows.append([round(float(obs["t"]), 3), round(float(obs["mid"]), 4), round(float(obs["inventory"]), 6),
                     round(float(obs["pnl"]), 6), round(float(reward), 6)])
        if terminated or truncated:
            break
    env.close()
    rewards = [r[4] for r in rows]
    total = round(float(info.get("total_usd", rows[-1][3])), 6)
    return {
        "policy": policy_name,
        "policy_args": dict(policy_kw or {}),
        "engine": engine,
        "store": store,
        "symbol": symbol,
        "step_ms": step_ms,
        "params": list(params),
        "seed": seed,
        "steps": len(rows),
        "fills": int(info.get("fills", 0)),
        "total_usd": total,
        "reward_usd": {"sum": round(sum(rewards), 6), "min": min(rewards), "max": max(rewards)},
        "columns": ["t_ns", "mid_ticks", "inventory_shares", "pnl_usd", "reward_usd"],
        "rows": rows,
        "actions": actions,
    }


def main(argv=None):
    ap = argparse.ArgumentParser(description="record one episode of a baseline policy")
    ap.add_argument("store", nargs="?", default="fixture-store", help="stored day directory")
    ap.add_argument("symbol", nargs="?", default="QRSIM")
    ap.add_argument("--fixture", action="store_true", help="use rl/fixture_itch_backtest.py, which reads no market")
    ap.add_argument("--bin", dest="bin_dir", help="directory holding itch_backtest")
    ap.add_argument("--policy", default="twap", help="random, twap or pov")
    ap.add_argument("--out", default=os.path.join(HERE, "episode.json"))
    ap.add_argument("--check", action="store_true", help="recompute and compare with the file")
    ap.add_argument("--seed", type=int, default=0)
    ap.add_argument("--step-ms", type=int, default=1000)
    ap.add_argument("--param", action="append", default=[], help="a backtester parameter, repeatable")
    ap.add_argument("--set", action="append", default=[], help="a policy argument, key=value, repeatable")
    a = ap.parse_args(argv)

    policy_kw = {}
    for item in a.set:
        k, _, v = item.partition("=")
        policy_kw[k] = float(v) if "." in v else int(v)

    ctx = tempfile.TemporaryDirectory()
    bin_dir, engine, store = a.bin_dir, "itch_backtest", a.store
    if a.fixture:
        from fixture_itch_backtest import install
        install(ctx.name)
        bin_dir, engine, store = ctx.name, "fixture_itch_backtest.py", "fixture-store"

    try:
        made = record(a.policy, store, a.symbol, a.step_ms, a.param, bin_dir, a.seed, policy_kw, engine)
    finally:
        ctx.cleanup()
    if not math.isclose(made["reward_usd"]["sum"], made["total_usd"], abs_tol=1e-5):
        sys.exit(f"record: the rewards sum to {made['reward_usd']['sum']} but the run's total is {made['total_usd']}")

    text = json.dumps(made, indent=1) + "\n"
    if a.check:
        try:
            with open(a.out, encoding="utf-8") as f:
                have = json.load(f)
        except OSError as e:
            sys.exit(f"record: cannot read {a.out}: {e}")
        if have == made:
            print(f"record: {a.out} matches a fresh {a.policy} episode ({made['steps']} steps, "
                  f"{made['total_usd']:.6f} USD)")
            return 0
        for key in sorted(set(have) | set(made)):
            if have.get(key) != made.get(key):
                sys.exit(f"record: {a.out} is stale at {key}: {have.get(key)!r} != {made.get(key)!r}")
        sys.exit(f"record: {a.out} is stale")
    with open(a.out, "w", encoding="utf-8", newline="\n") as f:
        f.write(text)
    print(f"record: wrote {a.out}: {a.policy}, {made['steps']} steps, {made['fills']} fills, "
          f"{made['total_usd']:.6f} USD total, rewards {made['reward_usd']['min']:+.6f} to "
          f"{made['reward_usd']['max']:+.6f} USD per step")
    return 0


if __name__ == "__main__":
    sys.exit(main())