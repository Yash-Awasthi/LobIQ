"""The vectorised environment: N workers over N stored days with a seed each.

(a) Two workers on two distinct days with seeds 7 and 8 produce distinct episodes, and the same
    seeds produce byte-identical episodes twice; the same workers, driven serially with the same
    seeds, match the batch worker for worker.
(b) One worker seeded 7 on the fixture day reproduces the single-env episode `rl/test_api.py`
    drives with (0, 0, 100): 13 steps, 24 fills, 0.240000 USD.
(c) Closing the batch leaves no live worker process (on Windows, no descendant either) and no
    thread behind.
(d) A missing day portal, a duplicate day and a missing day directory exit non-zero with a message.

Usage: python rl/test_vec.py   (uses rl/fixture_itch_backtest.py, no built tools needed)
"""

import hashlib
import json
import os
import subprocess
import sys
import tempfile
import threading
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from baselines import RandomPolicy  # noqa: E402
from fixture_itch_backtest import install  # noqa: E402
from lobiq_env import LobiqEnv  # noqa: E402
from vec_env import VecLobiqEnv, discover_days, spawn_seeds  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
VEC_ENV = os.path.join(HERE, "vec_env.py")
PARAMS = ["maker_rebate=2000", "taker_fee=3000"]
PROVENANCE = ("worker", "episode", "day", "store", "seed")
STEPS = 13  # the fixture's 12 quoted steps and the terminal one that carries the summary


def digest(value):
    return hashlib.sha256(json.dumps(value, sort_keys=True).encode("utf-8")).hexdigest()


def strip(info):
    return {k: v for k, v in info.items() if k not in PROVENANCE}


def fixture_days(root):
    names = ("store-day-a", "store-day-b")
    for name in names:
        os.makedirs(os.path.join(root, name), exist_ok=True)
    return discover_days(root)


def drive_vec(days, seeds, bin_dir, action_fn=None, steps=STEPS):
    """Run one episode per worker; `action_fn(worker, obs, step)` overrides the policy."""
    vec = VecLobiqEnv(days, "QRSIM", seeds=seeds, params=PARAMS, bin_dir=bin_dir)
    obs, infos = vec.reset()
    policies = []
    if action_fn is None:  # one RandomPolicy per worker, seeded with that worker's seed
        for seed in seeds:
            policy = RandomPolicy(max_size=100, max_inventory=500)
            policy.reset(seed)
            policies.append(policy)
    trajectory = [[] for _ in seeds]
    for step in range(steps):
        if policies:
            actions = [p.act(o) for p, o in zip(policies, obs)]
        else:
            actions = [action_fn(i, obs[i], step) for i in range(len(seeds))]
        obs, rewards, terminateds, truncateds, infos = vec.step(actions)
        for i in range(len(seeds)):
            trajectory[i].append({"obs": obs[i], "reward": rewards[i], "terminated": terminateds[i],
                                  "truncated": truncateds[i], "info": strip(infos[i])})
    records = vec.records()
    manifest = vec.manifest()
    vec.close()
    return trajectory, records, manifest


def drive_single(day, seed, bin_dir, action_fn=None, steps=STEPS):
    """The serial baseline: one `LobiqEnv`, driven exactly like one worker."""
    env = LobiqEnv(day, "QRSIM", params=PARAMS, bin_dir=bin_dir)
    obs, _ = env.reset(seed=seed)
    policy = None
    if action_fn is None:
        policy = RandomPolicy(max_size=100, max_inventory=500)
        policy.reset(seed)
    rows = []
    for step in range(steps):
        action = policy.act(obs) if policy else action_fn(0, obs, step)
        obs, reward, terminated, truncated, info = env.step(action)
        rows.append({"obs": obs, "reward": reward, "terminated": terminated,
                     "truncated": truncated, "info": strip(info)})
    env.close()
    return rows


def children_of(pids):
    """Live processes whose parent is one of `pids` (Windows only; the POSIX launcher execs)."""
    if os.name != "nt" or not pids:
        return set()
    script = ("Get-CimInstance Win32_Process | ForEach-Object "
              "{ \"$($_.ProcessId) $($_.ParentProcessId)\" }")
    out = subprocess.run(["powershell", "-NoProfile", "-Command", script],
                         capture_output=True, text=True)
    found = set()
    for line in out.stdout.splitlines():
        parts = line.split()
        if len(parts) == 2 and int(parts[1]) in pids:
            found.add(int(parts[0]))
    return found


def wait_gone(pids, timeout=2.0):
    deadline = time.time() + timeout
    while True:
        alive = children_of(pids)
        if not alive or time.time() >= deadline:
            return alive
        time.sleep(0.05)


def cli(*args):
    return subprocess.run([sys.executable, VEC_ENV, *args], capture_output=True, text=True)


def main():
    if os.name == "nt":
        os.environ["PATHEXT"] = os.environ.get("PATHEXT", "") + ";.CMD"

    with tempfile.TemporaryDirectory() as tmp:
        days = fixture_days(tmp)
        assert len(days) == 2 and [os.path.basename(d) for d in days] == ["store-day-a", "store-day-b"]
        bindir = os.path.join(tmp, "bin")
        os.makedirs(bindir)
        install(bindir)
        seeds = [7, 8]

        # (a) distinct days and seeds: distinct episodes, reproducible twice, equal to serial.
        first, records1, manifest1 = drive_vec(days, seeds, bindir)
        second, records2, manifest2 = drive_vec(days, seeds, bindir)
        assert json.dumps(first[0]) != json.dumps(first[1]), "seeds 7 and 8 made the same episode"
        assert json.dumps(first) == json.dumps(second), "the same seeds did not reproduce the batch"
        assert manifest1 == manifest2, manifest1
        assert [m["day"] for m in manifest1] == ["store-day-a", "store-day-b"], manifest1
        assert [m["seed"] for m in manifest1] == seeds, manifest1
        serial = [drive_single(day, seed, bindir) for day, seed in zip(days, seeds)]
        assert json.dumps(serial) == json.dumps(first), "serial and vectorised trajectories differ"
        assert [r["day"] for r in records1] == ["store-day-a", "store-day-b"], records1
        assert [r["seed"] for r in records1] == seeds, records1
        assert records1 == records2, records1

        # (b) one worker, seed 7, the same actions as rl/test_api.py: the same single-env episode.
        fixed = lambda worker, obs, step: (0, 0, 100)
        batch, batch_records, _ = drive_vec([days[0]], [7], bindir, action_fn=fixed)
        single = drive_single(days[0], 7, bindir, action_fn=fixed)
        assert json.dumps(batch[0]) == json.dumps(single), "the batch worker is not the single env"
        assert batch_records[0]["steps"] == 13 and batch_records[0]["fills"] == 24, batch_records
        assert batch_records[0]["total_usd"] == 0.24, batch_records
        assert single[-1]["terminated"] and not single[-1]["truncated"], single[-1]

        # (c) close: no live engine, no descendant, no thread left behind.
        before = threading.active_count()
        vec = VecLobiqEnv(days, "QRSIM", seeds=seeds, params=PARAMS, bin_dir=bindir, parallel=True)
        vec.reset()
        for _ in range(3):
            vec.step([(0, 0, 100), (0, 0, 100)])
        handles, pids = [env.proc for env in vec.envs], [env.proc.pid for env in vec.envs]
        assert all(handle.poll() is None for handle in handles), "a worker was already gone"
        vec.close()
        assert all(handle.poll() is not None for handle in handles), "a worker process is still live"
        assert all(env.proc is None for env in vec.envs), "close left a process handle"
        alive = wait_gone(set(pids))
        assert not alive, f"descendant processes are still live: {sorted(alive)}"
        after = threading.active_count()
        assert after == before, (before, after)

        # (d) bad day lists exit non-zero with a message.
        missing_root = cli(os.path.join(tmp, "no-such-day-root"))
        assert missing_root.returncode != 0, missing_root
        assert "not a directory" in missing_root.stderr, missing_root.stderr
        duplicate = cli("--day", days[0], "--day", days[0], "--bin", bindir)
        assert duplicate.returncode != 0, duplicate
        assert "appears twice" in duplicate.stderr, duplicate.stderr
        missing_day = cli("--day", os.path.join(tmp, "store-missing"), "--bin", bindir)
        assert missing_day.returncode != 0, missing_day
        assert "not a stored day directory" in missing_day.stderr, missing_day.stderr
        good = cli("--day", days[0], "--day", days[1], "--seeds", "7,8", "--bin", bindir)
        assert good.returncode == 0, good.stderr
        assert len(good.stdout.splitlines()) == 2, good.stdout

    vec_digest, run_digest = digest(first), digest(second)
    serial_digest = digest(serial)
    print(f"rl vec ok: 2 workers over store-day-a and store-day-b, seeds 7 and 8; episodes differ; "
          f"digests vectorised {vec_digest} = rerun {run_digest} = serial {serial_digest}; "
          f"seed 7 reproduces the single env (13 steps, 24 fills, 0.240000 USD); "
          f"close left 0 workers and 0 extra threads; bad day lists exit 2")


if __name__ == "__main__":
    main()
