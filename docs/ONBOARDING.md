# Onboarding: clone to a green suite

Ten steps, in the order that fails fastest. The numbers after each step are what this repository
measured on 2026-11-24 on a 20-thread machine with the vcpkg dependencies already built (the dev
container); a first run that has to build vcpkg adds 10-20 minutes to step 4 and nothing after it.
CONTRIBUTING.md has the rules; this page has the path.

## 1. What you need

| | Linux / WSL2 | Windows |
|---|---|---|
| Runtime | Docker (or Podman) | Docker Desktop |
| Native toolchain, optional | GCC 13+ or Clang 18+, CMake 3.28+, Ninja, OpenSSL headers | the container (the C++ tools are POSIX-only, not built with MSVC) |
| Scripts | bash, git | git for Windows (Git Bash: `scripts/lobiq` is a bash script) |
| Studio | Python 3.10+ | Python 3.10+ and Git Bash on `PATH` |

You do **not** need a compiler to run the suite: the image the CI uses builds it (step 3). The native
toolchain is for editing C++ with a fast edit-compile loop.

## 2. Get the tree, with LF endings

```bash
git config --global core.autocrlf false      # once per machine; REQUIRED on Windows
git clone https://github.com/Yash-Awasthi/LobIQ.git && cd LobIQ
git ls-files --eol | grep -v i/lf | head     # only the six declared binaries should appear
```

If that last line lists source files, your checkout has carriage returns and nine tests will fail
with `bash\r` and a message that does not name the file. The fix is in CONTRIBUTING.md "Line endings".

## 3. Build in the container (the path CI uses)

```bash
docker build -f Dockerfile.dev -t lobiq-dev .  # 3-6 min cold, once; ~2 GB, the toolchain image
docker run --rm -it -v "$PWD:/work" -w /work lobiq-dev bash
```

Inside it, steps 4-6 run as printed. On Windows and macOS this is the only supported path for the C++
tools: the tree is POSIX-only, so there is no MSVC build.

## 4. Configure (2 s in the container, 1-3 min when vcpkg must build the six dependencies)

```bash
cmake --preset release                       # VCPKG_ROOT must be set; the presets read it
```

The configure step prints one line you should read: `verilator not found: itch_rtl is registered
disabled` on a machine without it. The case count is the same either way; only the RTL simulation is
missing.

## 5. Build (90 s warm, ~4 min cold, 20 threads)

```bash
cmake --build build/release -j"$(nproc)"
```

`debug`, `asan`, `ubsan`, `tsan`, `fuzz`, `native`, `pgo-gen` and `pgo-use` are the other presets
(`CMakePresets.json`). CI builds five of them; you need `release` plus whichever one covers your
change.

## 6. Test (98 s serial, 438 cases, 1 skipped)

```bash
ctest --test-dir build/release --output-on-failure
```

Expected output ends with `100% tests passed`, and the two lines above it say `itch_rtl (Disabled)`
and `PerfCounters.CountsInstructionsWhenAvailable (Skipped)` — the second needs a performance
monitoring unit, which a container does not have. Nothing else should skip.

## 7. Look at something (10 s)

```bash
export PATH="$PWD/scripts:$PATH"
lobiq synthetic            # two synthetic days, symbol QRSIM, into ~/data
lobiq exec 2025-01-07 QRSIM twap qty=50000
lobiq demo                 # every demo, reports in out/index.html
```

`lobiq doctor` says which tools it found, where the data lives and what the machine can measure.
A synthetic day prints about 16 events a second by design, so latency-ladder curves are flat on it:
that is the generator, not a bug (docs/METHODS.md).

## 8. Before you push: one command (about 20 min)

```bash
scripts/verify.sh            # build, suite, CLI, security gates, ledger, counts, instructions
scripts/verify.sh --list     # the stages, in order, without running them
scripts/verify.sh --demos    # also the demos, which rewrite out/ (slow)
```

Every line of its summary says what a stage proved rather than that it "passed". `scripts/verify.sh`
runs `bench_gate.sh --check`, which is the slow one (about 8 min under cachegrind) — that is the gate
that notices a hot path moving by 1%.

## 9. When something fails

| Symptom | First command |
|---|---|
| `bash\r` or malformed `session.tsv` on Windows | `git ls-files --eol \| grep -v i/lf` |
| `vcpkg` refuses the baseline or the build tree disagrees | `git -C "$VCPKG_ROOT" rev-parse --short HEAD` against `vcpkg.json` |
| a hot path moved more than ±1% (or a digest changed) | `scripts/bench_gate.sh build/release --check`; re-baseline only with a measured reason |
| the ledger row no longer reproduces | `scripts/findings.sh --check` |
| a count in README/STATUS is stale | `scripts/repo_facts.sh --build build/release --write` |
| a module dropped below its coverage floor | `scripts/coverage.sh --check` (it prints each module against its floor) |
| `studio` says the shell is missing (Windows) | put Git Bash on `PATH`; `server.py` says which path it tried |

The longer table is in [RUNBOOK.md](RUNBOOK.md).

## 10. Where to read next

`README.md` (what this is), `docs/METHODS.md` (every model and estimator with its source),
`docs/STRATEGIES.md` (how to add one), `docs/exec/INDEX.md` (the execution layer's decision ids),
`plan.md` (what is done, what is next, and the evidence line for each). Then pick a
`- [ ]` in `plan.md` — one subtask, one commit, one command that proves it.
