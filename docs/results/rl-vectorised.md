# Vectorised environments over stored days

<!-- result-header
machine: Legion15IRX9, 13th Gen Intel(R) Core(TM) i7-13650HX, Windows 11 10.0.26300
date: 2026-11-26
commit: 17e9a1c plus rl/vec_env.py and rl/test_vec.py from this commit
seed: 7, 8
train: none
test: none
chosen: none
command: python rl/test_vec.py; python rl/vec_env.py --day <store-a> --day <store-b> --workers 2 --seed 7 --episodes 20 --bin <fixture-bin> [--serial]
raw: four empty day directories store-day-a..store-day-d under %TEMP%\opencode\vec-days (path form C:\Users\Yash\AppData\Local\Temp\opencode\vec-days\store-day-a); rl/fixture_itch_backtest.py reads no market, so the day name is provenance only. Each record is one JSON line: worker, episode, day, store, seed, steps, fills, total_usd, reward_sum.
-->

`rl/vec_env.py` runs N `LobiqEnv` workers, each over one stored day and each with its own explicit
seed. A batch takes one worker per day: the day list is either a directory of `store-*` directories
(`LOBIQ_DATA`-style, discovered in sorted order) or an explicit list of store paths. Duplicate days
and more workers than days are refused with a message, because the day is the unit of provenance;
worker i starts on day i and advances to the next day cyclically after every episode. The day name
and the full store path are in every `info`, every `manifest()` entry and every `records()` record.

Seeds are explicit and per worker: `spawn_seeds(base, n)` derives worker seeds with SHA-256, and
`reset(seeds)` takes the list itself. Every worker copies the module-level spaces from
`rl/lobiq_env.py`, so seeding one worker cannot move another worker's sample stream; each worker is
a separate engine process, and no observation, random stream or writable state is shared.

The determinism claim is narrow. The fixture engine is a pure function of the action line it is
fed, so a worker's trajectory depends only on its day, its seed and the actions handed to `step`;
two runs with the same seeds and actions produce the same JSON, and the serial baseline produces
the same JSON as the batch. This does not show that a learned policy replays identically, and it
says nothing about the real `itch_backtest` over a stored day, which has no seed: there the seed
only seeds action sampling, and OS scheduling and thread-pool order are not part of the claim
(results are collected by worker index, so ordering cannot change a value).

## Day and seed table

Two fixture workers, one episode each, all steps with a `RandomPolicy` seeded per worker:

| worker | day | seed | steps | fills | total USD |
|---|---|---|---|---|---|
| 0 | store-day-a | 7 | 13 | 13 | 0.0586 |
| 1 | store-day-b | 8 | 13 | 9 | 0.0439 |

The two episodes differ; repeating the batch with the same seeds reproduces both byte for byte.
The trajectory digest (SHA-256 of the sorted-key JSON of both workers' observations, rewards and
termination flags) is
`1313bb76706159aaf41b628362e02bb6507276e50de026d851893250b962bd0c` on the first run, the rerun and
the serial baseline.

## Wall clock

20 episodes per worker, 13 steps each, two and four fixture days on this host, best of five runs;
the host was shared with other work, so the spread is given beside the best. Serial and parallel
are the same code path (`--serial` steps workers one after another, otherwise a thread pool steps
them together).

| workers | episodes | mode | best wall | five runs (s) | episodes/s (best) |
|---|---|---|---|---|---|
| 2 | 40 | serial | 10.180 s | 10.180, 10.938, 14.110, 16.071, 18.853 | 3.9 |
| 2 | 40 | parallel | 8.113 s | 8.113, 8.888, 9.359, 9.810, 10.631 | 4.9 |
| 4 | 80 | serial | 13.394 s | 13.394, 14.408, 19.371, 19.402, 22.654 | 6.0 |
| 4 | 80 | parallel | 5.678 s | 5.678, 5.840, 5.899, 6.148, 6.842 | 14.1 |

Best-of-five speedup is 1.25x for 2 workers and 2.36x for 4. The fixture engine is a tiny Python
process and every episode pays one process start, so these numbers bound worker scheduling, not a
real backtest's throughput.

`python rl/test_api.py` and `python rl/test_baselines.py` still pass after this change. One line
outside the new files changed: `rl/lobiq_env.py` now catches `OSError` on a write to a finished
engine's pipe, because Windows raises `EINVAL` there where POSIX raises `BrokenPipeError`; without
it a second episode in one batch dies on its first write.
