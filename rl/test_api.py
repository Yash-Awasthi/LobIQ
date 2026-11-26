"""The Gymnasium surface, without the dependency: a space that describes the observations, an action
space that refuses what the engine cannot take, a seed that makes sample() reproducible, and a
five-tuple whose rewards add up to the run's own total.

Usage: python rl/test_api.py   (starts rl/fixture_itch_backtest.py, no built tools needed)
"""

import math
import os
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from lobiq_env import ACTION_SPACE, OBSERVATION_SPACE, LobiqEnv  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
FIXTURE = os.path.join(HERE, "fixture_itch_backtest.py")


def shim(bin_dir):
    """An `itch_backtest` the environment can start: a .cmd on Windows, a shebang script elsewhere."""
    if os.name == "nt":
        path = os.path.join(bin_dir, "itch_backtest.cmd")
        with open(path, "w", encoding="utf-8", newline="\r\n") as f:
            f.write('@"%s" "%s" %%*\r\n' % (sys.executable, FIXTURE))
    else:
        path = os.path.join(bin_dir, "itch_backtest")
        with open(path, "w", encoding="utf-8") as f:
            f.write('#!/bin/sh\nexec "%s" "%s" "$@"\n' % (sys.executable, FIXTURE))
        os.chmod(path, 0o755)
    return path


def main():
    if os.name == "nt":
        os.environ["PATHEXT"] = os.environ.get("PATHEXT", "") + ";.CMD"

    # The spaces themselves.
    assert OBSERVATION_SPACE.shape is None and len(OBSERVATION_SPACE.spaces) == 9
    assert ACTION_SPACE.contains((0, 0, 100)) and ACTION_SPACE.contains(None)
    assert not ACTION_SPACE.contains((0, 0, -1)), "a negative size is not a quote"
    assert not ACTION_SPACE.contains((10, 0, 1)), "an offset of ten ticks is outside the space"
    assert not ACTION_SPACE.contains((0, 0)), "a short tuple is not an action"
    assert not ACTION_SPACE.contains((0.5, 0, 1)), "an offset is a whole number of ticks"
    assert not OBSERVATION_SPACE.contains({"mid": 1.0}), "every observation key is required"
    assert not OBSERVATION_SPACE.contains({"t": 0, "mid": 1, "bid": 1, "ask": 1, "bid_qty": 1, "ask_qty": 1,
                                           "inventory": 0, "pnl": 0, "features": ["x"]}), "features are numbers"

    ACTION_SPACE.seed(7)
    first = ACTION_SPACE.sample()
    ACTION_SPACE.seed(7)
    assert first == ACTION_SPACE.sample(), "the same seed gives the same sample"
    ACTION_SPACE.seed(8)
    assert first != ACTION_SPACE.sample(), "a different seed gives a different sample"

    with tempfile.TemporaryDirectory() as tmp:
        shim(tmp)
        env = LobiqEnv("no-store-the-fixture-never-reads", "QRSIM", step_ms=1000, bin_dir=tmp,
                       params=["maker_rebate=2000", "taker_fee=3000"])
        assert env.metadata["render_modes"] == []

        obs, info = env.reset(seed=0)
        assert info == {}
        assert set(obs) == set(OBSERVATION_SPACE.spaces)
        assert OBSERVATION_SPACE.contains(obs), obs
        try:
            env.step((0, 0, -5))
            raise AssertionError("a negative size was accepted")
        except ValueError as e:
            assert "not in action_space" in str(e)

        total, steps, fills = obs["pnl"], 0, 0
        while True:
            obs, reward, terminated, truncated, info = env.step((0, 0, 100))
            assert not truncated, "a day that ends is terminated, never truncated"
            assert OBSERVATION_SPACE.contains(obs), obs
            total, steps = total + reward, steps + 1
            if terminated:
                fills = int(info["fills"])
                break
        want = float(info["total_usd"])
        assert steps == 13, steps  # 12 quoted steps and the terminal one that carries the summary
        assert fills == 24, fills
        assert math.isclose(total, want, abs_tol=1e-6), (total, want)

        # A finished episode can be reset; the object is reusable and the summary is per episode.
        obs2, _ = env.reset(seed=0)
        assert obs2["pnl"] == 0.0 and OBSERVATION_SPACE.contains(obs2)
        env.close()

    print(f"rl api ok: {len(OBSERVATION_SPACE.spaces)} observation keys, action_space refuses, "
          f"{steps} steps, {fills} fills, rewards sum to {total:.6f} = total_usd {want:.6f}")


if __name__ == "__main__":
    main()
