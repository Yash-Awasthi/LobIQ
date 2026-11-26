"""A stand-in for `itch_backtest` that speaks the agent protocol, for the Python side's own tests.

It reads no store and models no market: it keeps exactly the accounting the environment's reward
depends on (cash and inventory at the quoted prices, marked to the mid, in integer micro-USD) so
rl/test_api.py can prove the spaces, the seed, the action check and the five-tuple without a built
C++ tree. A real episode is strategies/agent.cpp over a stored day; docs/RL.md says which is which.

usage: fixture_itch_backtest.py STORE SYMBOL STRATEGY [step_ms=MS] [key=value ...]

The fixture accepts and ignores every parameter, because the environment must pass them through
whether or not the engine reads them. 12 observations, one per step, then the summary lines.
"""

import json
import os
import sys

MID = 200000.0  # ticks, 1 tick = 1e-4 USD, so $20.0000
BID, ASK = 199999.0, 200001.0
STEPS = 12
MICRO_PER_TICK_SHARE = 100  # 1e-4 USD


def main(argv):
    if len(argv) < 4:
        return 2
    step_ms = next((int(a.split("=", 1)[1]) for a in argv[4:] if a.startswith("step_ms=")), 1000)
    cash_micro, inventory, fills, t, step = 0, 0, 0, 0, 0

    def state():
        pnl = (cash_micro + inventory * MID * MICRO_PER_TICK_SHARE) / 1e6
        return {"t": float(t), "mid": MID, "bid": BID, "ask": ASK, "bid_qty": 500.0, "ask_qty": 500.0,
                "inventory": float(inventory), "pnl": round(pnl, 6), "features": [0.5, -0.5, 1.0, 0.0]}

    print("obs " + json.dumps(state()), flush=True)
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        if line == "flat":
            pass
        else:
            bid_off, ask_off, size = (int(x) for x in line.split())
            if bid_off == 0 and size:
                cash_micro -= size * int(BID) * MICRO_PER_TICK_SHARE
                inventory, fills = inventory + size, fills + 1
            if ask_off == 0 and size:
                cash_micro += size * int(ASK) * MICRO_PER_TICK_SHARE
                inventory, fills = inventory - size, fills + 1
        step += 1
        t += step_ms * 1_000_000
        print("obs " + json.dumps(state()), flush=True)
        if step >= STEPS:
            break
    total = (cash_micro + inventory * MID * MICRO_PER_TICK_SHARE) / 1e6
    for key, value in (("total_usd", f"{total:.6f}"), ("fills", str(fills)), ("steps", str(step)),
                       ("inventory", str(inventory))):
        print(f"{key}\t{value}", flush=True)
    return 0


def install(bin_dir):
    """An `itch_backtest` in bin_dir that starts this script: a .cmd on Windows, a shebang on POSIX."""
    here = os.path.abspath(__file__)
    if os.name == "nt":
        path = os.path.join(bin_dir, "itch_backtest.cmd")
        with open(path, "w", encoding="utf-8", newline="\r\n") as f:
            f.write('@"%s" "%s" %%*\r\n' % (sys.executable, here))
    else:
        path = os.path.join(bin_dir, "itch_backtest")
        with open(path, "w", encoding="utf-8") as f:
            f.write('#!/bin/sh\nexec "%s" "%s" "$@"\n' % (sys.executable, here))
        os.chmod(path, 0o755)
    return path


if __name__ == "__main__":
    sys.exit(main(sys.argv))
