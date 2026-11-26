"""A batch of `LobiqEnv` workers, one stored day and one seed per worker.

    days = vec_env.discover_days("~/data")          # every store-* directory under LOBIQ_DATA
    vec = vec_env.VecLobiqEnv(days, "INTC", seeds=vec_env.spawn_seeds(7, 2))
    obs, infos = vec.reset()
    obs, rewards, terminated, truncated, infos = vec.step([(0, 0, 100), None])
    print(vec.records())                            # day, seed and totals per finished episode
    vec.close()

Worker i starts on day i and moves to the next day in the list (cyclically) after every episode,
so N workers over M >= N days spend their episodes round-robin over the days.  The day is named in
every `info` this class returns and in every record `records()` holds, next to the full store path
and the episode's seed, so a result can be traced back to the day that produced it.

The day rule, stated once: a batch takes at most one worker per day.  Two entries that resolve to
the same directory are refused, and so is a batch with more workers than days, because the day is
the unit of provenance in a record; a duplicate is a mistyped list, not an experiment.  Days are
compared by `os.path.realpath`, so a symlink and its target are the same day.

Seeds are explicit, one per worker, with no global state: `spawn_seeds(base, n)` derives a
deterministic, worker-indexed family from one base seed with SHA-256, `reset(seeds)` takes the list
itself, and episode k > 0 of a worker gets a seed derived from the worker's seed and k.  Each worker
owns copies of the spaces, because `lobiq_env` exports module-level space objects shared by every
`LobiqEnv`; without the copies, seeding worker 7 would move worker 8's sample stream.  Each worker
is a separate `LobiqEnv`, and therefore a separate engine process: no observation history, no
random stream and no writable state is shared between workers.

With `parallel=True` the workers are stepped in a thread pool, one task per worker per step; the
results are collected by worker index, so the scheduling order cannot change them.  `parallel=False`
steps the same workers one after another, which is the serial baseline the tests compare against.

This module speaks the fixture engine (`rl/fixture_itch_backtest.py`) in its tests and the real
`itch_backtest` over stored days in use; it learns nothing and chooses no policy.
"""

import argparse
import concurrent.futures
import copy
import hashlib
import json
import os
import subprocess
import sys
import time

try:  # imported as rl.vec_env, or run as a script from rl/ where there is no package
    from .lobiq_env import ACTION_SPACE, OBSERVATION_SPACE, LobiqEnv
    from .spaces import Box, Dict, Tuple  # noqa: F401 - re-exported for callers of this module
except ImportError:  # pragma: no cover - the script path
    from lobiq_env import ACTION_SPACE, OBSERVATION_SPACE, LobiqEnv
    from spaces import Box, Dict, Tuple  # noqa: F401

DAY_PREFIX = "store-"


def discover_days(root):
    """The stored days under `root`: every immediate `store-*` subdirectory, sorted for stable order."""
    root = os.path.abspath(os.path.expanduser(os.fspath(root)))
    if not os.path.isdir(root):
        raise ValueError(f"day directory {root!r} is not a directory")
    days = sorted(os.path.join(root, name) for name in os.listdir(root)
                  if name.startswith(DAY_PREFIX) and os.path.isdir(os.path.join(root, name)))
    if not days:
        raise ValueError(f"no {DAY_PREFIX}* day directories under {root!r}")
    return days


def spawn_seeds(base, n):
    """`n` deterministic seeds from one base seed; seed i depends only on (base, i), not on order."""
    base, out = int(base), []
    for i in range(n):
        digest = hashlib.sha256(f"lobiq-vec/{base}/{i}".encode("ascii")).digest()
        out.append(int.from_bytes(digest[:4], "big") & 0x7FFFFFFF)
    return out


def episode_seed(seed, episode):
    """The seed of one worker's `episode`: the worker's own seed first, then a spawned one per episode."""
    seed, episode = int(seed), int(episode)
    if episode == 0:
        return seed
    return spawn_seeds(seed, episode + 1)[episode]


def _resolve_days(days):
    """Absolute, de-duplicated day paths from a directory of stores or an explicit list."""
    if isinstance(days, (str, bytes, os.PathLike)):
        days = discover_days(days)
    else:
        days = list(days)
    if not days:
        raise ValueError("no days: pass a directory of store-* days or a list of stored days")
    resolved, seen = [], set()
    for day in days:
        path = os.path.realpath(os.path.expanduser(os.fspath(day)))
        if not os.path.isdir(path):
            raise ValueError(f"day {os.fspath(day)!r} is not a stored day directory (looked at {path})")
        if path in seen:
            raise ValueError(f"day {path!r} appears twice in one batch: a batch takes one worker per day")
        seen.add(path)
        resolved.append(path)
    return resolved


class _Worker(LobiqEnv):
    """One `LobiqEnv` with private spaces and a close that takes the whole process tree on Windows.

    The spaces in `lobiq_env` are module-level and shared by every instance, so two workers would
    draw from one random stream; copying them here gives each worker its own.  On Windows the
    fixture engine is installed as a `.cmd` that starts Python, so killing the `.cmd` alone leaves
    the engine alive holding the pipe: `taskkill /T` closes the tree.  The POSIX launcher `exec`s,
    so there is no child to walk.
    """

    def __init__(self, store, symbol, **kw):
        super().__init__(store, symbol, **kw)
        self.observation_space = copy.deepcopy(OBSERVATION_SPACE)
        self.action_space = copy.deepcopy(ACTION_SPACE)

    def close(self):
        proc = self.proc
        if proc is not None and proc.poll() is None and os.name == "nt":
            subprocess.run(["taskkill", "/F", "/T", "/PID", str(proc.pid)],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
        super().close()
        if proc is not None:  # a finished day leaves both pipes open until the Popen object is freed
            for stream in (proc.stdin, proc.stdout):
                try:
                    if stream is not None:
                        stream.close()
                except OSError:
                    pass


class VecLobiqEnv:
    """N `LobiqEnv` workers over N days, each with its own seed; see the module docstring."""

    def __init__(self, days, symbol, seeds=None, step_ms=1000, params=(), bin_dir=None, parallel=True):
        if os.name == "nt" and ".CMD" not in os.environ.get("PATHEXT", "").upper():
            os.environ["PATHEXT"] = os.environ.get("PATHEXT", "") + ";.CMD"
        self.days = _resolve_days(days)
        self.day_names = [os.path.basename(os.path.normpath(d)) for d in self.days]
        self.symbol, self.step_ms, self.params = symbol, step_ms, list(params)
        self.bin_dir, self.parallel = bin_dir, bool(parallel)
        self.seeds = None if seeds is None else [int(s) for s in seeds]
        if self.seeds is not None and len(self.seeds) > len(self.days):
            raise ValueError(f"{len(self.seeds)} workers but {len(self.days)} days: "
                             f"a batch takes one worker per day")
        self.envs, self._records = [], []
        self.episodes, self.steps, self.done, self.reward_sum = [], [], [], []
        self.episode_seeds, self.worker_day = [], []
        self._pool, self._closed = None, False
        if self.seeds is not None:
            self._build(self.seeds)

    # -- construction -------------------------------------------------------

    def _worker_kw(self):
        return {"step_ms": self.step_ms, "params": self.params, "bin_dir": self.bin_dir}

    def _build(self, seeds):
        if len(seeds) > len(self.days):
            raise ValueError(f"{len(seeds)} workers but {len(self.days)} days: "
                             f"a batch takes one worker per day")
        self._close_workers()
        self.envs = [_Worker(self.days[i], self.symbol, **self._worker_kw()) for i in range(len(seeds))]
        self.episodes = [0] * len(seeds)
        self.steps = [0] * len(seeds)
        self.done = [False] * len(seeds)
        self.reward_sum = [0.0] * len(seeds)
        self.episode_seeds = [int(s) for s in seeds]
        self.worker_day = list(range(len(seeds)))

    def _close_workers(self):
        for env in self.envs:
            env.close()
        self.envs = []

    def _check_open(self):
        if self._closed:
            raise RuntimeError("this VecLobiqEnv is closed; build a new one")

    # -- Gymnasium-style batch API ------------------------------------------

    def reset(self, seeds=None):
        """Start one episode per worker; `seeds` is one explicit seed per worker, or None to reuse."""
        self._check_open()
        if seeds is not None:
            seeds = [int(s) for s in seeds]
            if len(seeds) > len(self.days):
                raise ValueError(f"{len(seeds)} workers but {len(self.days)} days: "
                                 f"a batch takes one worker per day")
            if len(self.envs) != len(seeds):
                self._build(seeds)
            self.seeds = seeds
        if self.seeds is None:
            raise ValueError("reset needs one explicit seed per worker: reset([7, 8]) or constructor seeds")
        if len(self.envs) != len(self.seeds):
            self._build(self.seeds)
        self._records = []
        for i, seed in enumerate(self.seeds):
            self.episodes[i], self.steps[i], self.done[i] = 0, 0, False
            self.reward_sum[i] = 0.0
            self.episode_seeds[i] = int(seed)
            self.worker_day[i] = i % len(self.days)
            if self.envs[i].store != self.days[self.worker_day[i]]:  # a later episode moved it
                self.envs[i].close()
                self.envs[i] = _Worker(self.days[self.worker_day[i]], self.symbol, **self._worker_kw())
        results = self._map(lambda i: self._start(i))
        obs, infos = zip(*results)
        return list(obs), list(infos)

    def step(self, actions):
        """One step per worker; `actions` is one action per worker, in worker order."""
        self._check_open()
        if len(actions) != len(self.envs):
            raise ValueError(f"{len(actions)} actions for {len(self.envs)} workers")
        for i, action in enumerate(actions):
            if not self.envs[i].action_space.contains(action):
                raise ValueError(f"worker {i}: action {action!r} is not in action_space: a "
                                 f"(bid_offset, ask_offset, size) triple or None")
        results = self._map(lambda i: self._step_one(i, actions[i]))
        obs, rewards, terminateds, truncateds, infos = zip(*results)
        return list(obs), list(rewards), list(terminateds), list(truncateds), list(infos)

    def records(self):
        """Finished episodes, one record each: worker, episode, day, store, seed, steps, fills, USD."""
        return sorted(self._records, key=lambda r: (r["worker"], r["episode"]))

    def manifest(self):
        """Where each worker is now, for the record: worker, day, store, seed, episode."""
        return [{"worker": i, "day": self.day_names[self.worker_day[i]], "store": self.envs[i].store,
                 "seed": self.episode_seeds[i], "episode": self.episodes[i]}
                for i in range(len(self.envs))]

    # -- one worker's share -------------------------------------------------

    def _provenance(self, i):
        return {"worker": i, "episode": self.episodes[i], "day": self.day_names[self.worker_day[i]],
                "store": self.envs[i].store, "seed": self.episode_seeds[i]}

    def _start(self, i):
        obs, _ = self.envs[i].reset(seed=self.episode_seeds[i])
        return obs, self._provenance(i)

    def _next_episode(self, i):
        """Close episode `episode` and open the next one on the next day, cyclically."""
        day = (self.worker_day[i] + 1) % len(self.days)
        self.episodes[i] += 1
        self.steps[i], self.reward_sum[i], self.done[i] = 0, 0.0, False
        self.episode_seeds[i] = episode_seed(self.seeds[i], self.episodes[i])
        if day != self.worker_day[i]:
            self.envs[i].close()
            self.envs[i] = _Worker(self.days[day], self.symbol, **self._worker_kw())
        self.worker_day[i] = day
        return self._start(i)

    def _step_one(self, i, action):
        if self.done[i]:
            self._next_episode(i)
        obs, reward, terminated, truncated, info = self.envs[i].step(action)
        self.steps[i] += 1
        self.reward_sum[i] += reward
        out = dict(info)
        out.update(self._provenance(i))
        if terminated or truncated:
            total = float(info.get("total_usd", obs["pnl"]))
            self._records.append({
                "worker": i, "episode": self.episodes[i], "day": self.day_names[self.worker_day[i]],
                "store": self.envs[i].store, "seed": self.episode_seeds[i], "steps": self.steps[i],
                "fills": int(info.get("fills", 0)), "total_usd": total,
                "reward_sum": round(self.reward_sum[i], 6),
            })
            self.done[i] = True
            self.envs[i].close()  # the day is over: release the pipes before the next episode
        return obs, reward, terminated, truncated, out

    # -- scheduling ----------------------------------------------------------

    def _map(self, fn):
        """Run fn(i) for every worker, in a thread pool when parallel, and collect by worker index."""
        if self.parallel and len(self.envs) > 1:
            if self._pool is None:
                self._pool = concurrent.futures.ThreadPoolExecutor(
                    max_workers=len(self.envs), thread_name_prefix="lobiq-vec")
            futures = [self._pool.submit(fn, i) for i in range(len(self.envs))]
            return [f.result() for f in futures]
        return [fn(i) for i in range(len(self.envs))]

    # -- teardown ------------------------------------------------------------

    def close(self):
        """Stop every engine and the thread pool; the object cannot be reused afterwards."""
        if self._closed:
            return
        self._closed = True
        if self._pool is not None:
            self._pool.shutdown(wait=True)
            self._pool = None
        self._close_workers()

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.close()


def main(argv=None):
    ap = argparse.ArgumentParser(description="run N fixture or real episodes, one day and seed per worker")
    ap.add_argument("days", nargs="?", help="directory holding store-* day directories")
    ap.add_argument("--day", action="append", default=[], help="one stored day directory, repeatable")
    ap.add_argument("--symbol", default="QRSIM")
    ap.add_argument("--workers", type=int, default=None)
    ap.add_argument("--seeds", default=None, help="comma-separated seeds, one per worker")
    ap.add_argument("--seed", type=int, default=None, help="one base seed; spawn_seeds makes the rest")
    ap.add_argument("--step-ms", type=int, default=1000)
    ap.add_argument("--episodes", type=int, default=1, help="episodes per worker")
    ap.add_argument("--param", action="append", default=[])
    ap.add_argument("--bin", dest="bin_dir")
    ap.add_argument("--serial", action="store_true", help="step workers one after another")
    a = ap.parse_args(argv)

    days = a.day or a.days
    if not days:
        ap.error("pass a directory of stored days or --day STORE at least once")
    try:
        seeds = [int(x) for x in a.seeds.split(",")] if a.seeds else None
        if seeds is None:
            n = a.workers or len(_resolve_days(days))
            seeds = spawn_seeds(0 if a.seed is None else a.seed, n)
        elif a.workers is not None and a.workers != len(seeds):
            raise ValueError(f"--workers {a.workers} but {len(seeds)} seeds")
        vec = VecLobiqEnv(days, a.symbol, seeds=seeds, step_ms=a.step_ms, params=a.param,
                          bin_dir=a.bin_dir, parallel=not a.serial)
    except (ValueError, FileNotFoundError) as e:
        print(f"vec: {e}", file=sys.stderr)
        return 2
    n = len(seeds)
    started = time.perf_counter()
    vec.reset()
    try:
        while True:
            vec.step([(0, 0, 100)] * n)
            finished = {}
            for r in vec.records():
                finished[r["worker"]] = finished.get(r["worker"], 0) + 1
            if all(finished.get(i, 0) >= a.episodes for i in range(n)):
                break
    finally:
        elapsed = time.perf_counter() - started
        vec.close()
    for record in vec.records():
        print(json.dumps(record, sort_keys=True))
    mode = "serial" if a.serial else "parallel"
    print(f"vec: {n} workers, {a.episodes} episodes each, {mode}, {elapsed:.3f} s", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
