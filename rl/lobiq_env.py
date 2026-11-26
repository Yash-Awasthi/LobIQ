"""A Gymnasium-style environment over LobIQ's queue-position backtester (the `agent` strategy,
strategies/agent.cpp): an agent quotes in the real Nasdaq queues of a stored day, with the
backtester's latency, fees, risk limits and accounting. Standard library only; the API follows
Gymnasium's reset() / step() and carries its own space objects (rl/spaces.py), like mbt_gym and
ABIDES-Gym.

    env = LobiqEnv("~/data/store-S121025-v50", "INTC", step_ms=1000,
                   params=["maker_rebate=2000", "taker_fee=3000", "market_data_ns=50000", "order_entry_ns=20000"])
    obs, info = env.reset(seed=0)
    while True:
        obs, reward, terminated, truncated, info = env.step(env.action_space.sample())
        if terminated or truncated:
            break

Action: (bid_offset, ask_offset, size), offsets in ticks behind the best (0 joins it, -1 leaves that
side empty), or None for no quotes. Observation: a dict with the strategy's clock, mid, best prices
and sizes, inventory, PnL and the backtester's streaming features. Reward: the change in total PnL
(USD) over the step. The episode ends with the day; the last step's info holds the run's summary.
"""

import json
import math
import os
import shutil
import subprocess

try:  # imported as rl.lobiq_env, or run as a script from rl/ where there is no package
    from .spaces import Box, Dict, Tuple
except ImportError:  # pragma: no cover - the script path
    from spaces import Box, Dict, Tuple

MAX_SIZE = 1_000_000  # shares in one quote: above the largest stored day's resting size by an orde

OBSERVATION_SPACE = Dict({
    "t": Box(0, math.inf, name="t"),  # strategy clock, nanoseconds
    "mid": Box(-math.inf, math.inf, name="mid"),  # ticks; -1.0 when the book has no mid
    "bid": Box(-math.inf, math.inf, name="bid"), "ask": Box(-math.inf, math.inf, name="ask"),
    "bid_qty": Box(0, math.inf, name="bid_qty"), "ask_qty": Box(0, math.inf, name="ask_qty"),
    "inventory": Box(-math.inf, math.inf, name="inventory"),  # shares, signed
    "pnl": Box(-math.inf, math.inf, name="pnl"),  # USD so fa
    "features": Box(-math.inf, math.inf, shape=None, name="features"),  # the model's vector, any length
}, name="observation")

ACTION_SPACE = Tuple([Box(-9, 9, dtype=int, name="offset"), Box(-9, 9, dtype=int, name="offset"),
                      Box(0, MAX_SIZE, dtype=int, name="size")], allow_none=True, name="quote")


def find_bin():
    here = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    for d in (os.environ.get("LOBIQ_BIN"), os.path.join(here, "bin"), os.path.join(here, "build/native/apps"),
              os.path.join(here, "build/release/apps")):
        if d and os.path.isfile(os.path.join(d, "itch_backtest")):
            return d
    found = shutil.which("itch_backtest")
    return os.path.dirname(found) if found else None


class LobiqEnv:
    metadata = {"render_modes": []}

    def __init__(self, store, symbol, step_ms=1000, params=(), bin_dir=None):
        self.store, self.symbol, self.step_ms, self.params = os.path.expanduser(store), symbol, step_ms, list(params)
        self.bin_dir = bin_dir or find_bin()
        # which() appends .exe and .cmd on Windows, so a built itch_backtest.exe and the fixture
        # engine in rl/fixture_itch_backtest.py are both found by the name the C++ tools use.
        self.tool = shutil.which("itch_backtest", path=self.bin_dir) if self.bin_dir else None
        if not self.tool:
            raise FileNotFoundError("itch_backtest not found: build LobIQ or set LOBIQ_BIN")
        self.observation_space, self.action_space = OBSERVATION_SPACE, ACTION_SPACE
        self.action_space.seed(0)
        self.proc, self.last_obs, self.last_pnl, self.summary = None, None, 0.0, {}

    def _read_obs(self):
        """Next observation, or None at the end of the day (then self.summary holds the run's totals)."""
        for line in self.proc.stdout:
            if line.startswith("obs "):
                return json.loads(line[4:])
            if "\t" in line:
                k, v = line.rstrip("\n").split("\t", 1)
                self.summary[k] = v
        return None

    def reset(self, seed=None, options=None):
        """Start a new episode. `seed` seeds action_space.sample(); `options` is accepted and ignored."""
        self.close()
        self.action_space.seed(seed)
        cmd = [self.tool, self.store, self.symbol, "agent", f"step_ms={self.step_ms}", *self.params]
        self.proc = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                                     text=True, bufsize=1)
        self.summary = {}
        self.last_obs = self._read_obs()
        if self.last_obs is None:
            raise RuntimeError("the backtest produced no observation: " + json.dumps(self.summary))
        if not self.observation_space.contains(self.last_obs):
            raise RuntimeError("the backtest's observation is not in observation_space: " + json.dumps(self.last_obs))
        self.last_pnl = self.last_obs["pnl"]
        return self.last_obs, {}

    def step(self, action):
        if not self.action_space.contains(action):
            raise ValueError(f"action {action!r} is not in action_space: a (bid_offset, ask_offset, size) triple "
                             f"of integers with offsets in [-9, 9] and size in [0, {MAX_SIZE}], or None")
        line = "flat" if action is None else "%d %d %d" % tuple(int(x) for x in action)
        try:
            self.proc.stdin.write(line + "\n")
            self.proc.stdin.flush()
        except OSError:  # the day ended: Windows raises EINVAL here where POSIX raises BrokenPipeError
            pass
        obs = self._read_obs()
        if obs is None:  # the day is over: the final total, after the end-of-day flatten, closes the episode
            self.proc.wait()
            total = float(self.summary.get("total_usd", self.last_pnl))
            reward, self.last_pnl = total - self.last_pnl, total
            return self.last_obs, reward, True, False, dict(self.summary)
        reward = obs["pnl"] - self.last_pnl
        self.last_obs, self.last_pnl = obs, obs["pnl"]
        return obs, reward, False, False, {}

    def close(self):
        if self.proc and self.proc.poll() is None:
            self.proc.kill()
            self.proc.wait()
        self.proc = None


if __name__ == "__main__":
    import sys
    if len(sys.argv) < 3:
        sys.exit("usage: python3 rl/lobiq_env.py <store> <SYMBOL> [key=value ...]   (runs a joining policy)")
    env = LobiqEnv(sys.argv[1], sys.argv[2], params=sys.argv[3:])
    obs, _ = env.reset()
    total, steps = 0.0, 0
    while True:
        side = -1 if obs["inventory"] > 300 else 0, -1 if obs["inventory"] < -300 else 0  # stop adding past 300 shares
        obs, reward, done, _, info = env.step((side[0], side[1], 100))
        total, steps = total + reward, steps + 1
        if done:
            break
    print(f"{steps} steps, total reward {total:.2f} USD, backtester total {info.get('total_usd')} USD")
