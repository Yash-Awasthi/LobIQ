# The dev image: vcpkg and ccache pre-warmed

<!-- result-header
machine: x86-64 20-core, Ubuntu 24.04.5 LTS (WSL2), gcc 13.3.0, Docker 29.9.3
date: 2026-11-26
commit: 4cb7618
seed: none
train: none
test: none
chosen: none
command: docker build --build-arg JOBS=4 --build-arg LOBIQ_COMMIT=4cb76187ae72 -t lobiq-dev:local . && docker run --rm --memory 4g --cpus 4 lobiq-dev:local bash -lc "rm -rf build/release && cmake --preset release -DVCPKG_INSTALLED_DIR=/opt/vcpkg_installed -DCMAKE_CXX_COMPILER_LAUNCHER=ccache && cmake --build build/release -j4 && ctest --test-dir build/release -E '^Repo\.Facts$' -j4"
raw: the source tree at commit 4cb7618, the Docker build context; no external data
-->

The default target of `Dockerfile` is the dev image. It is the build stage: the compiler, vcpkg,
`/opt/vcpkg_installed`, a warm `/opt/ccache` and the `build/release` tree whose `ctest` ran during the
build, all under `/src`. The shipped runtime image is the `release` stage, `--target release`, and CI
builds that target. The build context has no `.git`, so the commit is passed in with
`--build-arg LOBIQ_COMMIT`; `scripts/lobiq --version` reads it when git is absent and reports
`4cb76187ae72` in the image.

What made the suite green in the image:

- `tests/backtest_test.cpp` asserted the sweep row ended `DSR` then `p MCS`, but `src/backtest/report.hpp`
  prints a `p uncorrected` column (`1 - PSR`) between them. The assertion now spells that cell out from
  `b.risk.psr` instead of deleting the column.
- `tests/lobiq_cli.sh` greps `^lobiq [0-9a-f]{7,40}$`. An image has no history, so `scripts/lobiq` fell
  back to `unknown`; it now falls back to `LOBIQ_COMMIT`, which the Dockerfile bakes from the build
  argument. The test is unchanged.

## Cold build

A build with no Docker cache, `-j4`, capped at 4 GB and 4 CPUs:

| stage | seconds |
|---|---|
| apt toolchain (flaky mirror in this run; see the caveat) | 1516 |
| vcpkg clone and bootstrap | 62 |
| vcpkg install, six dependencies | 293 |
| configure, compile 114 translation units, ctest | 480 |
| export the image layers | 94 |

`ctest` inside the build: `100% tests passed, 0 tests failed out of 457`, in 15 s, with `itch_rtl`
disabled (no verilator) and `PerfCounters.CountsInstructionsWhenAvailable` skipped (no `perf`). That is
the test set at HEAD minus `Repo.Facts`, which counts `git ls-files` and is excluded by the Dockerfile
because the history is not in the context.

The final proof build, the exact command in the header with the apt and vcpkg layers still in the Docker
cache, re-ran only the source copy and the configure/compile/ctest step (299 s) and exported in 9 s.

## First green test in a fresh container

From `docker run` to a green `ctest`, with the build directory deleted first so the result does not rest
on the pre-built tree:

| step | seconds |
|---|---|
| container start and `rm -rf build/release` | 1 |
| `cmake --preset release -DVCPKG_INSTALLED_DIR=/opt/vcpkg_installed -DCMAKE_CXX_COMPILER_LAUNCHER=ccache` | 1 |
| `cmake --build build/release -j4` | 4 |
| `ctest --test-dir build/release -E '^Repo\.Facts$' -j4` | 15 |
| wall clock, `docker run` to exit | 25 |

`ccache` in a container from the image, before that rebuild, reported 114 of 114 cacheable calls as
misses and 0 hits, a cache of 0.0 GB of the 2.0 GB cap (0.49 %, about 11 MB): the entries and the
statistics are the image's `/opt/ccache`, not a directory filled by hand. The rebuild in the container
was 114 of 114 direct hits, and `ccache -s` then reported `Hits: 114 / 228 (50.00%)`,
`Direct: 114 / 114 (100.00%)`.

Running `ctest` on the tree the image already carries, without the delete, is 15 s wall.

## Size

`docker images`: `lobiq-dev:local` (`064e48a2a30c`) is 1.96 GB; `lobiq:local`, the `release` target
(`92b56e6235ad`), is 256 MB. Inside the dev image `/opt/vcpkg` is 688 MB (the clone, its downloads and
buildtrees, including the 56 MB installed tree that `/opt/vcpkg_installed/x64-linux` hardlinks),
`/opt/ccache` is 11 MB and `/src/build/release` is 72 MB. The vcpkg checkout appears once: the dev stage
is `FROM build`, so it inherits those layers instead of copying them, and the release stage copies
binaries, not vcpkg. `find / -maxdepth 4 -type d -name 'vcpkg*'` lists `/opt/vcpkg`,
`/opt/vcpkg_installed` and the tool's own `/root/.cache/vcpkg`, and no second checkout.

## Caveat

The wall clock was measured with the build and the container capped at 4 GB and 4 CPUs. The 1516 s apt
step is a CDN serving a `Packages.gz` whose hash did not match twice in a row, not the image; on a
working mirror that step is about two minutes. A different machine changes the seconds, not what is
pre-warmed.
