"""The three baselines and the recorded episode: the policies' actions are in the action space, the
inventory cap blocks a side, the participation policy follows the touch, one seed gives one episode,
and rl/episode.json is what today's code produces.

Usage: python rl/test_baselines.py   (starts rl/fixture_itch_backtest.py, no built tools needed)
"""

import json
import math
import os
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from baselines import PovPolicy, RandomPolicy, TwapPolicy, make  # noqa: E402
from fixture_itch_backtest import install  # noqa: E402
from lobiq_env import ACTION_SPACE, LobiqEnv  # noqa: E402
from record_episode import record  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))


def obs(inventory=0, bid_qty=500.0, ask_qty=500.0):
    return {"t": 0.0, "mid": 200000.0, "bid": 199999.0, "ask": 200001.0, "bid_qty": bid_qty,
            "ask_qty": ask_qty, "inventory": float(inventory), "pnl": 0.0, "features": []}


def main():
    try:
        make("nope")
        raise AssertionError("an unknown policy was accepted")
    except ValueError as e:
        assert "unknown policy" in str(e)

    # TWAP: the same quote every step, and one side at a time once the cap is reached.
    twap = TwapPolicy(size=100)
    assert twap.act(obs()) == (0, 0, 100)
    assert twap.act(obs(inventory=500)) == (-1, 0, 100), "at the cap the bid is withdrawn, the ask stays"
    assert twap.act(obs(inventory=-500)) == (0, -1, 100), "at the -cap the ask is withdrawn"

    # POV: a participation of the thinner resting side, clamped by its own ceiling.
    pov = PovPolicy(participation=0.1, max_size=500)
    assert pov.act(obs(bid_qty=1000, ask_qty=500)) == (0, 0, 50), "10 % of the thinner side"
    assert pov.act(obs(bid_qty=1_000_000, ask_qty=1_000_000)) == (0, 0, 500), "clamped to max_size"

    # Random: one seed, one sequence; a different seed, a different one; every action legal.
    a, b, c = RandomPolicy(max_size=10), RandomPolicy(max_size=10), RandomPolicy(max_size=10)
    a.reset(3), b.reset(3), c.reset(4)
    seq_a, seq_b, seq_c = [a.act(obs()) for _ in range(20)], [b.act(obs()) for _ in range(20)], [c.act(obs()) for _ in range(20)]
    assert seq_a == seq_b, "the same seed gives the same episode"
    assert seq_a != seq_c, "a different seed gives a different episode"
    assert all(ACTION_SPACE.contains(x) for x in seq_a + seq_c)

    with tempfile.TemporaryDirectory() as tmp:
        install(tmp)
        totals = {}
        for name in ("random", "twap", "pov"):
            made = record(name, "fixture-store", "QRSIM", 1000, ["maker_rebate=2000", "taker_fee=3000"], tmp, seed=0,
                          policy_kw={"max_inventory": 500}, engine="fixture_itch_backtest.py")
            assert made["steps"] == 13, (name, made["steps"])
            assert made["total_usd"] > 0, (name, made)
            assert math.isclose(made["reward_usd"]["sum"], made["total_usd"], abs_tol=1e-6), (name, made["reward_usd"])
            assert all(ACTION_SPACE.contains(None if x is None else tuple(x)) for x in made["actions"]), name
            totals[name] = made["total_usd"]
            made2 = record(name, "fixture-store", "QRSIM", 1000, ["maker_rebate=2000", "taker_fee=3000"], tmp, seed=0,
                           policy_kw={"max_inventory": 500}, engine="fixture_itch_backtest.py")
            assert made2 == made, f"{name} is not reproducible"
        assert totals["twap"] == 0.24 and totals["pov"] == 0.12, totals
        assert 0 < totals["random"] < 0.24, totals

        with open(os.path.join(HERE, "episode.json"), encoding="utf-8") as f:
            committed = json.load(f)
        fresh = record(committed["policy"], committed["store"], committed["symbol"], committed["step_ms"],
                       committed["params"], tmp, seed=committed["seed"], policy_kw=committed["policy_args"],
                       engine=committed["engine"])
        assert fresh == committed, "rl/episode.json is stale: rerun rl/record_episode.py"

    print(f"rl baselines ok: twap {totals['twap']:.6f} USD, pov {totals['pov']:.6f} USD, random "
          f"{totals['random']:.6f} USD over 13 steps; the rewards sum to each total; episode.json is current")


if __name__ == "__main__":
    main()