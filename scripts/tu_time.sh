#!/usr/bin/env bash
# How much work one translation unit is for the compiler, measured the way ninja does it.
#
#   scripts/tu_time.sh [--build DIR] [--runs N] TARGET...
#
#   TARGET  a ninja output, e.g. apps/CMakeFiles/pm_exec.dir/pm_exec.cpp.o
#   --runs  repetitions per target, median reported (default 3)
#   --build build directory (default build/release)
#
# The build_time.sh numbers answer "which tool is expensive"; this answers "is this header expensive",
# which is the question an include change has to be judged by. It touches the source, rebuilds that one
# object, and times it — with CCACHE_DISABLE=1, because a build whose second run comes out of the
# compiler cache measures the cache. That mistake is easy to make twice: the first version of this
# script reported 21 ms for a translation unit that takes 26 s.
set -uo pipefail
cd "$(dirname "$0")/.."
build=build/release
runs=3
targets=()
while [ $# -gt 0 ]; do
    case "$1" in
    --build) build=${2:?--build needs a directory}; shift ;;
    --runs) runs=${2:?--runs needs a number}; shift ;;
    -h | --help) sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) echo "tu_time: unknown flag $1" >&2; exit 2 ;;
    *) targets+=("$1") ;;
    esac
    shift
done
[ "${#targets[@]}" -gt 0 ] || { echo "tu_time: no targets" >&2; exit 2; }
[ -d "$build" ] || { echo "tu_time: no build directory $build" >&2; exit 2; }
export CCACHE_DISABLE=1

for obj in "${targets[@]}"; do
    # apps/CMakeFiles/pm_exec.dir/pm_exec.cpp.o -> apps/pm_exec.cpp
    src=$(printf '%s' "$obj" | sed -e 's|^build/[a-z]*/||' -e 's|CMakeFiles/[A-Za-z0-9_.-]*\.dir/||' -e 's|\.o$||')
    [ -f "$src" ] || { echo "tu_time: cannot work out the source for $obj (tried $src)" >&2; continue; }
    # Wall time alone is not enough on a 20-core box: two runs of the same translation unit differ by
    # seconds when something else is compiling. User CPU seconds are the compiler's own work and move far
    # less, so both are reported and the CPU column is the one an include change is judged by.
    cpus=()
    for _ in $(seq "$runs"); do
        touch "$src"
        # TIMEFORMAT with the shell builtin: no dependency on the `time` package being installed.
        cpu=$( { TIMEFORMAT=%U; time ninja -C "$build" "$obj" >/dev/null; } 2>&1 | tail -1 )
        if [ -z "${cpu:-}" ] || ! printf '%s' "$cpu" | grep -qE '^[0-9]+\.[0-9]+$'; then
            echo "tu_time: building $obj failed" >&2
            continue 2
        fi
        cpus+=("$cpu")
    done
    median=$(printf '%s\n' "${cpus[@]}" | sort -n | awk '{a[NR]=$1} END {print (NR%2) ? a[(NR+1)/2] : (a[NR/2]+a[NR/2+1])/2}')
    printf '%-56s %6s s CPU  (%s runs: %s)\n' "$obj" "$median" "$runs" "$(printf '%s ' "${cpus[@]}" | sed 's/ $//')"
done
