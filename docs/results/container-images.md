# Container images: a `-slim` runtime and a `-dev` image, both from one pinned base

<!-- result-header
machine: x86-64 14-core host (i7-13650HX, 20 threads, 24 GB), Windows 11, Docker Desktop 4.99.0 (engine 29.9.3, linux/amd64); gcc 13.3.0 inside the image
date: 2026-11-26
commit: 5bfaaad0b12e
seed: none
train: none
test: none
chosen: none
command: docker build --build-arg JOBS=4 --build-arg LOBIQ_COMMIT=5bfaaad0b12e -t lobiq-dev:5bfaaad0b12e . && docker build --build-arg JOBS=4 --build-arg LOBIQ_COMMIT=5bfaaad0b12e --target slim -t lobiq-slim:5bfaaad0b12e .
raw: the tree at 5bfaaad unpacked with git archive HEAD; base image ubuntu:24.04@sha256:562111b88caa79c71391c0c4d3c2114a7d5c35915c20561fd893cb1e07929e6b
-->

`Dockerfile` has three stages and both variants come from it: `build` (the compiler, vcpkg and the
release tree whose `ctest` ran during the build), `release` (the runtime) and `dev` (the last stage, so a
plain `docker build` makes it). `slim` is an alias of `release`, so the tag the plans use and the target
CI passes (`--target release`) are the same image. Both tags carry the commit:
`<name>:<commit sha12>`, as in `lobiq-dev:5bfaaad0b12e` and `lobiq-slim:5bfaaad0b12e`.

| variant | stage | what is inside | size |
|---|---|---|---|
| `lobiq-dev:5bfaaad0b12e` | `dev` (default) | g++ 13.3.0, cmake, ninja, git, `/opt/vcpkg` (688 MB), `/opt/vcpkg_installed`, `/opt/ccache` (11 MB), `/src/build/release` (72 MB) with the 457-test suite, and `scripts/lobiq` on `PATH` | 1.95 GB |
| `lobiq-slim:5bfaaad0b12e` | `slim` = `release` | the built tools in `build/release/apps`, `scripts/`, `config/`, `studio/`, `data/sample/`, python3 and `libssl3t64`; no compiler, no cmake, no `/opt/vcpkg`, no `/src`, no tests | 255 MB |

Both were built from the same context and base. The two `docker images` lines, with the header the CLI
prints on this engine (containerd image store, so the size columns are `DISK USAGE` and `CONTENT SIZE`):

```
IMAGE                     ID             DISK USAGE   CONTENT SIZE   EXTRA
lobiq-dev:5bfaaad0b12e    bc50f8318c2c       1.95GB          569MB
lobiq-slim:5bfaaad0b12e   05ef2e4fc564        255MB         70.2MB
```

`docker image inspect --format '{{.Size}}'` gives 1,954,962,849 bytes for the dev image and 255,190,652
bytes for the slim one: the dev image is 7.66 times the size of the runtime, and the runtime runs every
tool the smoke below uses.

## Smoke in a fresh slim container

`docker run --rm -i --memory 4g --cpus 4 lobiq-slim:5bfaaad0b12e bash -s` with this script on stdin
(each run is a new container; the synthetic day is written inside it):

```bash
set -u
echo "== lobiq --version"
lobiq --version
echo "== lobiq --version --build-info"
lobiq --version --build-info
echo "== lobiq synthetic"
lobiq synthetic
echo "== itch_backtest on the synthetic day"
itch_backtest /lobiq/data/store-S010725-v50 QRSIM naive maker_rebate=2000 taker_fee=3000 market_data_ns=50000 order_entry_ns=20000 --report /lobiq/out/smoke
echo "rc=$?"
echo "== toolchain"
for t in g++ c++ cc cmake ctest ninja vcpkg make; do if command -v "$t" >/dev/null 2>&1; then echo "present: $t"; else echo "absent: $t"; fi; done
echo "== /opt and /src"
ls -A /opt 2>/dev/null || echo "/opt empty or absent"
ls -d /src 2>/dev/null || echo "/src absent"
echo "== runtime libraries"
ldd /lobiq/build/release/apps/itch_backtest
```

Output; `ls -A /opt` printed nothing, so the section has only its `/src absent` line:

```
== lobiq --version
lobiq 5bfaaad0b12e
== lobiq --version --build-info
lobiq 5bfaaad0b12e
commit          5bfaaad0b12e
build tree      build/release
compiler        unknown
flags           unknown
vcpkg baseline  unknown
== lobiq synthetic
2025-01-07: /lobiq/data/store-S010725-v50 (synthetic, symbol QRSIM)
2025-01-08: /lobiq/data/store-S010825-v50 (synthetic, symbol QRSIM)
== itch_backtest on the synthetic day
symbol	QRSIM
locate	1
strategy	naive
total_usd	5610.80
spread_usd	5207.50
inventory_usd	-1649.50
fees_usd	2052.80
adverse_usd	-976.50
fills	10274
orders	15959
cancels	5688
rejects	0
volume	1027400
rejects_by	killed:0 position:0 size:0 collar:0 throttle:0
end_inventory	0
max_abs_inventory	500
fills_during_cancel	0
diverted_shares	1027000
through_fills	0
hidden_fills	0
events	375561
seconds	0.25
sharpe_annual	530.97
psr	1.0000
max_drawdown_usd	20.40
arrival_px	20.0050
avg_fill_px	20.0763
is_bps	-35.665
vwap_px	20.0783
is_vs_vwap_bps	0.958
participation_pct	27.832
report: /lobiq/out/smoke/report.html
rc=0
== toolchain
absent: g++
absent: c++
absent: cc
absent: cmake
absent: ctest
absent: ninja
absent: vcpkg
absent: make
== /opt and /src
/src absent
== runtime libraries
	linux-vdso.so.1 (0x00007f36ee3d9000)
	libstdc++.so.6 => /lib/x86_64-linux-gnu/libstdc++.so.6 (0x00007f36edf3c000)
	libm.so.6 => /lib/x86_64-linux-gnu/libm.so.6 (0x00007f36ede53000)
	libgcc_s.so.1 => /lib/x86_64-linux-gnu/libgcc_s.so.1 (0x00007f36ede25000)
	libc.so.6 => /lib/x86_64-linux-gnu/libc.so.6 (0x00007f36edc12000)
	/lib64/ld-linux-x86-64.so.2 (0x00007f36ee3db000)
```

The toolchain block printed `absent:` for each of g++, c++, cc, cmake, ctest, ninja, vcpkg and make, and
`/opt` was empty. The binaries need only the base
image's libstdc++, libm, libgcc_s, libc and the dynamic loader, which is why `libssl3t64` is the one
library package the runtime stage adds.

## Smoke in the dev image

`docker run --rm -i --memory 4g --cpus 4 lobiq-dev:5bfaaad0b12e bash -s`, `ctest` on the tree the
image carries (no rebuild), then `lobiq --version --build-info`:

```
== lobiq --version --build-info
lobiq 5bfaaad0b12e
commit          5bfaaad0b12e
build tree      build/release
compiler        GNU 13.3.0 (/usr/bin/c++)
flags           -O3 -DNDEBUG
vcpkg baseline  001713e802f5cf619a64461b918161be6a0634f0
== ctest

100% tests passed, 0 tests failed out of 457

Total Test time (real) =  11.24 sec

The following tests did not run:
	  1 - itch_rtl (Disabled)
	 70 - PerfCounters.CountsInstructionsWhenAvailable (Skipped)
== what the image carries
/opt/ccache
/opt/vcpkg
/opt/vcpkg_installed
build/release
688M	/opt/vcpkg
11M	/opt/ccache
72M	/src/build/release
```

`Repo.Facts` is excluded from the in-image run because `.dockerignore` leaves the history out of the
context and that test counts `git ls-files`; `itch_rtl` and the perf-counter test are the two the
machine cannot run. The build stage ran the same 457 and failed the build had one not passed.

## Base pins

Both files reference the same base, and the pin is the multi-arch index digest, so the same string
resolves to the matching image on amd64, arm64 and the rest:

| file | FROM |
|---|---|
| `Dockerfile` (build) | `ubuntu:24.04@sha256:562111b88caa79c71391c0c4d3c2114a7d5c35915c20561fd893cb1e07929e6b` |
| `Dockerfile` (release/slim) | `ubuntu:24.04@sha256:562111b88caa79c71391c0c4d3c2114a7d5c35915c20561fd893cb1e07929e6b` |
| `Dockerfile.dev` | `ubuntu:24.04@sha256:562111b88caa79c71391c0c4d3c2114a7d5c35915c20561fd893cb1e07929e6b` |

`docker buildx imagetools inspect ubuntu:24.04` reports `Digest: sha256:562111b8...e6b` for the index
and lists `sha256:9a04f13b3f80ef056361e30868593b1cfd2279fe19e4081cb93a90bf56819d6a` as the linux/amd64
manifest inside it. The pin names the index, so the same string is correct on every architecture; pinning
the amd64 manifest alone would build on amd64 and fail on arm64. `scripts/image_digest.sh --check` reads
the pins out of the two files and asks the registry for each tag's digest now:

```
ok    Dockerfile: ubuntu:24.04@sha256:562111b88caa79c71391c0c4d3c2114a7d5c35915c20561fd893cb1e07929e6b = registry
ok    Dockerfile: ubuntu:24.04@sha256:562111b88caa79c71391c0c4d3c2114a7d5c35915c20561fd893cb1e07929e6b = registry
ok    Dockerfile.dev: ubuntu:24.04@sha256:562111b88caa79c71391c0c4d3c2114a7d5c35915c20561fd893cb1e07929e6b = registry
image_digest: 3 FROM pin(s) checked, all pinned and current
```

It fails instead of warning. In a scratch copy with one `FROM ubuntu:24.04` (no digest) and one
`FROM ubuntu:24.04@sha256:000...0`:

```
FAIL  Dockerfile: ubuntu:24.04 is a floating tag, pin it as ubuntu:24.04@sha256:<digest>
FAIL  Dockerfile.dev: ubuntu:24.04 is stale: pinned sha256:0000000000000000000000000000000000000000000000000000000000000000, registry has sha256:562111b88caa79c71391c0c4d3c2114a7d5c35915c20561fd893cb1e07929e6b
image_digest: 3 FROM pin(s) checked, at least one is floating or stale
```

exit 1: either failure alone is enough. The script needs the docker CLI only: `buildx imagetools` for
the registry and `image inspect` for the local images.

## Built digests

There is no registry login here, so neither image was pushed and neither has a registry digest. What
`docker image inspect` reports is the digest of the OCI index this build wrote to the local store (the
`RepoDigests` entries carry no registry host, e.g. `lobiq-slim@sha256:05ef2e4f...`); they are local
content digests, and they will differ on another machine that builds the same commit because the
apt and vcpkg layers are rebuilt. `scripts/image_digest.sh --write` refreshes the block below from
`docker images` and `docker image inspect`:

<!-- built-digests:start -->
| image | local content digest | size |
|---|---|---|
| lobiq-dev:5bfaaad0b12e | sha256:bc50f8318c2cd2443456c8fdf812d1c46ddc25f81a7d8475c7ee7306206adb14 | 1.95GB |
| lobiq-slim:5bfaaad0b12e | sha256:05ef2e4fc564d4a1a3c28619d17924b3ac81c4b9a0c742ae169fee43e5e99615 | 255MB |
<!-- built-digests:end -->

## Limits

- `docker build` on this engine (BuildKit, Docker 29) takes no `--memory` or `--cpus`; the build side
  was capped with `--build-arg JOBS=4` (4 compile jobs) on a 24 GB host, and every container run used
  `--memory 4g --cpus 4`. The build-time `ctest` used `-j4` for the same reason.
- Neither image is signed or pushed; the base pins are the only registry-backed digests here.
- Free space on C: was 56.5 GB before the two builds, 57.9 GB after `docker builder prune -f` (426.5 MB
  of cache reclaimed); `docker system df` on the shared daemon then reported 5.50 GB of images, 2.34 GB
  of containers, 17.69 GB of volumes and 5.95 GB of build cache, none of the cache reclaimable by a
  plain prune.
