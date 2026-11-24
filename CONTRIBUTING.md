# Contributing

The short version: build in the container, run `ctest`, and let the repository's own checks tell you
what is wrong before a reviewer does.

## Build and test

```bash
docker build --build-arg LOBIQ_COMMIT=$(git rev-parse --short=12 HEAD) -t lobiq-dev .  # once
docker run --rm -it -v "$PWD:/work" lobiq-dev bash
# inside, on your mounted tree (the image carries the deps and a warm ccache):
# cd /work && cmake --preset release -DVCPKG_INSTALLED_DIR=/opt/vcpkg_installed \
#   -DCMAKE_CXX_COMPILER_LAUNCHER=ccache && cmake --build build/release && ctest --test-dir build/release
```
The image's own `/src/build/release` is already built and tested, so a quick check is
`docker run --rm lobiq-dev ctest --test-dir /src/build/release -E '^Repo\.Facts$'`.

On a Linux host with the vcpkg dependencies, `cmake --preset native && cmake --build build/native`
works without the container. The presets are in `CMakePresets.json`; CI builds `debug`, `release`,
`asan`, `ubsan` and `tsan`.

## Line endings

Every text file is stored **and checked out** with LF (`.gitattributes`, `* text=auto eol=lf`). If a
checkout has carriage returns, the suite fails with nine copies of

```
/usr/bin/env: 'bash\r': No such file or directory
```

and none of them names the file. `Repo.LineEndings` (`cmake/check_line_endings.cmake`) exists to name
it: it lists every offending file and stops. The fix is one command, from the repository root:

```bash
git config core.autocrlf false
git rm --cached -r --quiet . && git reset --hard
```

That rewrites the working tree from the index, so commit or stash your work first. Set your editor to
write LF for this repository; a `.tsv` is data and is compared byte for byte (`*.tsv -text`).

Windows contributors: `core.autocrlf=false` is the setting this repository expects, and it is what
makes a Windows clone run the same suite as CI. The `windows` CI job builds with MSVC and runs the C++
suite, `scripts/check_cli.sh` and `scripts/findings.sh --check`; seven shell-script smoke tests are not
registered there because the scripts call the tools without the `.exe` suffix (`tests/CMakeLists.txt`
says so at configure time).

## Before you push

One command, in the order that fails fastest, and a summary that says what each stage proved:

```bash
scripts/verify.sh            # build, suite, CLI, security gates, ledger, counts, instructions
scripts/verify.sh --list     # the stages without running them
scripts/verify.sh --demos    # also the demos, which rewrite out/ (slow)
```

Each stage is also runnable alone, and these are the four that catch most changes:

```bash
ctest --test-dir build/release --output-on-failure   # the suite
scripts/check_cli.sh build/release/apps              # every app refuses bad arguments
scripts/findings.sh --check                          # the ledger still reproduces
scripts/bench_gate.sh build/release --check          # no tool's instructions moved ±1%
scripts/coverage.sh --check                          # no module lost coverage (needs gcovr)
scripts/mutate.sh build/release --check              # every mutant is still killed (weekly in CI)
scripts/warnings.sh --check                         # no file gained warnings (needs the warnings preset)
```

Coverage is a floor per module, not one repository number: `scripts/coverage_floors.txt` says what
`src/` subdirectories have to reach, and `--allow-lower` is how a floor is argued down (`--write`
refuses to lower one). The numbers were measured, not chosen — see the header of that file.

Mutation testing is the other half: coverage says a line ran, `scripts/mutate.sh` says whether the
suite would notice if the line were wrong. The mutants live in `scripts/mutants.tsv` — one per line,
with the source text they replace, the tests that should kill them and what would break if they did
not. A mutant marked `equivalent` is expected to survive because it does not change behaviour; if one
of those starts being killed, the argument no longer applies and the row has to be rewritten.

The `warnings` preset counts what `-Wconversion -Wsign-conversion -Wshadow` find (1,807 across 43
files at the last measurement, mostly sign conversions in the tick book and the feature builder) and
`scripts/warnings_baseline.tsv` says what each file is allowed. A file may not gain warnings and a new
file starts at zero; `scripts/warnings.sh --check` enforces that in CI, so the pile cannot grow while
nobody is looking at it.

Compile time per tool comes from the same idea: `scripts/build_time.sh` reads ninja's log rather than
timing the build, and compares each tool's share of the whole compile against the base branch, because
absolute seconds on a shared machine move by a factor of two between two builds of the same tree. The
numbers and the noise that shaped the thresholds are in `docs/exec/PERF.md`.

clang-tidy works the same way: `scripts/tidy.sh --changed` for a pull request, `--all` weekly, against
`scripts/tidy_baseline.tsv` (382 findings in 53 files at the last measurement, mostly
bugprone-narrowing-conversions in the book and performance-enum-size in the apps). A finding in a
template or an inline header is counted against the header, not against the unit that compiled it,
because that is the file somebody has to change.

If a change moves a number that `docs/results/findings.md` asserts, update the ledger
(`docs/results/findings.tsv`) in the same commit — a claim whose command no longer prints it is a bug,
not a stale row.

## Rules that are enforced, not requested

- **No order entry.** `scripts/security_gates.sh` fails on order-entry code, on secrets and on shell
  outs from the hot path. This is a research and paper-trading repository.
- **No hand-typed counts.** Numbers in the README and in `docs/results/` come from a command.
- **One subtask, one commit, one command that proves it.** The commit message ends with the proof.
- **A pin with no date is a pin nobody re-reads.** `scripts/vcpkg_baseline.sh --check` fails when the
  vcpkg baseline in `vcpkg.json` is not the recorded one, when the dependency set moved without a
  record, and when the record is more than 120 days old: one bump a quarter, with the diff in the PR.
- **A scanner needs a decision, not a count.** `scripts/deps_scan.sh` refuses a HIGH or CRITICAL
  vulnerability that is not in `scripts/vuln_allowlist.tsv`, refuses an allowlist row past its expiry,
  and refuses a row whose finding has gone. The first scan found 164, all of them kernel headers.
- **A floor stated in three documents and measured in none is a guess.** `scripts/toolchain.sh --check`
  parses the CMake floor out of `CMakeLists.txt` and the compiler floor out of the README, fails when
  this machine is older than either, and fails when the floor moved without a new measurement in
  `docs/results/toolchain.tsv`. Raising the floor above CMake 3.28 breaks the apt path the container
  and CI both use, and nothing in the build needs a newer one, so the record is the deliverable.
- **A result without its nine fields is a number nobody can re-derive.** Every `docs/results/*.md` carries a
  `result-header` block: machine, date, commit, seed, the train window, the test window, whether the
  rule was chosen before the test data was seen, command and the raw file the numbers came from.
  `scripts/result_header.sh --check` fails on a missing field, a date in the future, a commit that is not
  a hash and a command that is still a placeholder; `--stamp` refreshes machine/date/commit from the
  machine doing the work and leaves the six fields only an author knows.
- **An error says which layer raised it.** Throw `lobiq::Error(lobiq::Layer::X, "...")` from
  `src/core/error.hpp`; `tests/error_test.cpp` fails when any file under `src`, `apps` or `strategies`
  throws a bare standard exception, and checks that real throw sites carry their own layer. The book set's
  update path does not throw at all: it returns false, and `tests/no_throw_test.cpp` is compiled with
  `-fno-exceptions`, so a `throw` that creeps into the loop fails the build instead of the run (D34, D35).

## Decisions that bound a pull request

`docs/exec/DECISIONS.md` records what this repository has decided not to do, and a pull request meets
those entries before a reviewer does: changing one needs a new id that supersedes it, not an argument
in the diff.

- **D1 - No live order entry.** No live venue, no order endpoint, no keys, no signing code;
  `scripts/security_gates.sh` fails on all three. See [D1](docs/exec/DECISIONS.md).
- **D13 - No new web surface.** HTTP stays read-only metrics plus the existing dashboard, with no `POST`
  endpoint; a kill is tripped by a file in the run directory, so a killed run is reset only by hand
  (D11). See [D13](docs/exec/DECISIONS.md).
- **D15 - The ITCH side is frozen.** No further work on ITCH replay, book or backtest beyond keeping the
  tests green. See [D15](docs/exec/DECISIONS.md).
- **D21 - A paper fill is decided by the trade price, not by the feed's side.** A trade at p fills our
  bid only if `p <= bid` and our ask only if `p >= ask`. See [D21](docs/exec/DECISIONS.md).

## The shape of a tool under apps/

Thirty-two tools share one shape, and `scripts/apps_shape.sh` reads the source and runs the binaries to
check it:

- **One tool, one file, one `int main`.** No second entry point, no library code parked in `apps/` that a
  test has to link — that goes in `src/`.
- **Arguments through `apps/args.hpp`.** `app::known_options(argc, argv, {"--top", "--json"}, usage)`
  refuses an unknown option *by name* (a leading `-` is an option only if it is in the list, and `-43` is a
  value, because `--target-bp -43` has to mean what it says); `app::is_dir(arg, usage)` refuses a missing
  input directory. A tool with no options passes an empty list, which is how `--bogus-flag` gets refused
  instead of being read as a positional argument.
- **Exit codes mean one thing.** 0 success, 1 the run failed for a data or environment reason, 2 the
  arguments were wrong. Nothing returns 3, and nothing aborts: a missing directory is a 2 with a message,
  not an uncaught `std::filesystem::filesystem_error`.
- **A bad argument says what is wrong.** `unknown option --bogus-flag` or `not a directory: /tmp/x`, on
  stderr, then the usage line. The usage line alone does not tell the reader which argument was refused.
- **A backtest-shaped tool takes its run spec from `apps/backtest_cli.hpp`**, so `--sweep`, `--report`,
  `key=value` strategy arguments and the report directory mean the same thing in every tool that has them.

The normalisation of 2026-11-25 brought the eighteen tools that had rolled their own loop onto
`known_options`, and it found two tools that aborted on a missing store (`book_replay`, `transcode`) and one
that reported it as a run failure (`itch_backtest`); all three now exit 2.

## Where things are

`plan.md` is the plan and the journal; `STATUS.md` is the current state; `docs/METHODS.md` has every
model and estimator with its source; `docs/exec/` has the design decisions.
Tools and flags are removed on a schedule, not without warning: [docs/DEPRECATION.md](docs/DEPRECATION.md).
