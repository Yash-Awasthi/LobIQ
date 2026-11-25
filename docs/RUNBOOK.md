# Runbook: the first command for eight failures

Each entry is one symptom, one command to run first, and what its answer means. The rule is the same
everywhere: run the cheapest thing that separates "the tree is wrong" from "the machine is wrong" before
reading code.

## Build fails

```bash
scripts/verify.sh --list            # what the gate will run, and in what order
cmake --preset release && cmake --build build/release -j"$(nproc)"
```

A missing header usually means vcpkg was not configured: check `VCPKG_ROOT` is set and
`scripts/vcpkg_baseline.sh --check` passes. A `fatal error: 'gtest/gtest.h' file not found` on a machine
that worked yesterday is a `VCPKG_INSTALLED_DIR` that moved, not a code change.

## A clean checkout fails where the working tree passed

```bash
git status --porcelain                 # anything modified is a difference between the two
git ls-files --eol | grep -v i/lf      # should list only the six declared binaries
ctest --test-dir build/release -R "Repo\."
```

`Repo.LineEndings` names every file whose checkout has carriage returns and prints the one command that
fixes it; `Repo.Facts` says which advertised number no longer matches the tree. Both are in the suite
because both have failed silently before.

## Demo totals drift

```bash
scripts/demo/all.sh out && make demo
```

The pinned totals are 5610.80, 5500.90 and 8551.50 with `decision_hash_v2 510bf844d3995b0b` for the
paper run. If one moved, the change is behaviour, not formatting: run `git log -p -- src/exec src/pm`
and treat the diff as a semantic change that needs its own commit, its reason and a new pinned number in
the same PR.

## The performance gate fails

```bash
scripts/bench_gate.sh build/release --check
scripts/bench_gate.sh build/release --noise      # is the gate quieter than its own threshold?
```

`--check` failing by more than 1 % on a row whose digest did not change is either a real instruction
change or a build that did not rebuild; delete the build directory before believing the first. `--noise`
prints the interquartile range over five runs per row: above 2 %, the machine is the problem and the
answer is "do not quote this box", not "tune the threshold".

## A sanitizer reports something

```bash
cmake --preset asan && cmake --build build/asan -j"$(nproc)" && ctest --test-dir build/asan --output-on-failure
```

The report names the first frame in `src/`; that file is the change to look at, not the test that
happened to run first. Reproduce with `-DLOBIQ_SANITIZER_STOP_ON_ERROR=ON` if the process continues
after the report.

## The fuzzer found a crash

```bash
ls fuzz/corpus/*/crash-*            # a committed input replays through ctest
ctest --test-dir build/release -R Fuzz
```

A crash that only exists in a CI artifact is fixed when the bytes are in `fuzz/corpus/<fuzzer>/`. The
`Fuzz.<fuzzer>.Corpus` case replays the directory with `-runs=0`, so the crash becomes a test rather than
a story.

## The container will not start

```bash
docker build -t lobiq:local .
docker run --rm lobiq:local lobiq help
docker inspect --format '{{index .RepoDigests 0}}' ubuntu:24.04
```

The runtime image runs as uid 10001 and expects to write only what is mounted: a `--read-only` run
without `-v "$PWD/out:/lobiq/out"` fails on the first report with a permission error, which is the mount
missing, not the image. If `docker build` fails at `FROM ubuntu:24.04@sha256:…`, the pinned digest was
withdrawn from the registry; read the current digest and change both Dockerfiles and
`docs/BARE_METAL.md` together.

## The studio page will not run a tool

```bash
python3 studio/test_studio.py       # 47 cases, five skipped when the tools are not built
```

A page that loads but refuses every run is usually one of three things, in this order: no bash on the
path (the server says so in its own message), a stale capability token after a restart (reload the page),
or a tool binary that is not in `build/release/apps` (the run's log names the missing path).

## A gate fails and you think it is wrong

```bash
scripts/verify.sh                   # every stage, with its duration, in one run
```

Stages after the first failure are skipped, so the summary at the end is the list of what did not run.
Each gate has a script you can run alone — `security_gates.sh`, `docs_index.sh --check`,
`diagrams.sh --check`, `findings.sh --check`, `repo_facts.sh --check`, `deps_scan.sh --check` — and
none of them needs a rebuild.
