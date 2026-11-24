#!/usr/bin/env bash
# What ccache is worth here: a cold build and a warm one, timed, with the hit rate beside them.
#
#   scripts/ccache_times.sh [--write "note"] [--check]
#
#   --write "note"  record the two times and the hit rates in docs/results/ccache.tsv
#   --check         does the record exist, and is it recent (180 days)?
#
# The measurement is deliberately the boring one, because a cache's value is not a microbenchmark: the
# build directory is deleted, ccache is cleared, a full build is timed (nothing can hit), then the build
# directory is deleted again with the cache intact and the same build is timed (everything can hit).
# Both builds compile the same 32 tools from the same sources, so the difference is the cache and
# nothing else. `ccache -s` is read after each pass rather than trusted afterwards.
set -uo pipefail
cd "$(dirname "$0")/.."
mode=--measure
note=""
while [ $# -gt 0 ]; do
    case "$1" in
    --write) mode=--write; note=${2:?--write needs a note, and the note is the point}; shift ;;
    --check) mode=--check ;;
    -h | --help) sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "ccache_times: unknown argument $1" >&2; exit 2 ;;
    esac
    shift
done
record=docs/results/ccache.tsv

if [ "$mode" = --check ]; then
    [ -f "$record" ] || { echo "ccache_times: no $record; run with --write once" >&2; exit 2; }
    recorded_on=$(grep -v '^#' "$record" | head -1 | cut -f1)
    if [ "$recorded_on" \< "$(date -u -d '-180 days' +%F 2>/dev/null || date -u -v-180d +%F)" ]; then
        echo "ccache_times: the record is from $recorded_on, more than 180 days ago" >&2
        exit 1
    fi
    echo "ccache_times: $(grep -vc '^#' "$record") row(s) recorded on $recorded_on"
    exit 0
fi

command -v ccache >/dev/null 2>&1 || { echo "ccache_times: ccache is not installed (Dockerfile.dev has it)" >&2; exit 2; }
export CCACHE_DIR=${CCACHE_DIR:-$PWD/build/.ccache}
export CCACHE_MAXSIZE=${CCACHE_MAXSIZE:-5G}
# A hit rate is only meaningful for a compiler whose version is in the record.
cc=$(ccache --version | head -1 | awk '{print $3}')

hits() { ccache --print-stats 2>/dev/null | awk -F'\t' '/direct_cache_hit|preprocessed_cache_hit/{h+=$2} /cache_miss/{m+=$2} END{printf "%d %d", h, m}' 2>/dev/null || echo "0 0"; }

build() { # label -> seconds
    local label=$1 t0 t1
    rm -rf build/ccache
    cmake --preset release -B build/ccache -DCMAKE_CXX_COMPILER_LAUNCHER=ccache >/dev/null || return 2
    t0=$(date +%s)
    cmake --build build/ccache -j"$(nproc)" >/dev/null || return 2
    t1=$(date +%s)
    printf '%s %s' "$label" "$((t1 - t0))"
}

ccache --zero-stats >/dev/null 2>&1 || true
ccache --clear >/dev/null 2>&1 || true
read -r _ cold_seconds <<<"$(build cold)" || { echo "ccache_times: the cold build failed" >&2; exit 2; }
read -r ch cm <<<"$(hits)"
ccache --zero-stats >/dev/null 2>&1 || true
read -r _ warm_seconds <<<"$(build warm)" || { echo "ccache_times: the warm build failed" >&2; exit 2; }
read -r wh wm <<<"$(hits)"
total_hits=$((wh))
total_misses=$((wm))
if [ $((total_hits + total_misses)) -gt 0 ]; then
    rate=$((100 * total_hits / (total_hits + total_misses)))
else
    rate=0
fi
printf '  cold %4s s (cache cleared, %s hits / %s misses)   warm %4s s (%s hits / %s misses, %s%%)\n' \
    "$cold_seconds" "$ch" "$cm" "$warm_seconds" "$wh" "$wm" "$rate"

if [ "$mode" = --write ]; then
    {
        printf '# ccache cold and warm build times (scripts/ccache_times.sh). Columns:\n'
        printf '# date<TAB>ccache<TAB>cold_s<TAB>warm_s<TAB>warm_hit_pct<TAB>note\n'
        printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$(date -u +%F)" "$cc" "$cold_seconds" "$warm_seconds" "$rate" "$note"
    } >"$record"
    echo "ccache_times: recorded in $record"
fi
