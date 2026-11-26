#!/usr/bin/env bash
# What profile-guided optimisation actually buys, per tool, measured on one machine.
#
#   scripts/pgo_gain.sh STORE [--samples N] [--repeat R] [--write "note"] [--check] [--reuse]
#
#   STORE           a store from `ingest`; bigger is better, because start-up must not be the
#                   measurement (ten concatenated synthetic days is the size the record was made on)
#   --samples N     timing samples per tool per build, median reported (default 5)
#   --repeat R      command runs per sample (default 10)
#   --write "note"  record the result in docs/results/pgo-gain.tsv
#   --check         does the record exist, and is it recent (180 days)?
#   --reuse         skip the builds; measure the ones already on disk
#
# Three builds, because "PGO" and "-march=native plus LTO" are two different changes and one number
# cannot tell them apart: `release` (portable), `native` (native plus LTO, no profile), `pgo-use`
# (native plus LTO plus the profile of a pgo-gen build trained on the same store).
#
# A profile that was recorded but not used looks exactly like a profile that was used and did not help,
# so the script prints the gcda count and whether the pgo-use binary differs from the native one. If
# they are byte-identical the profile changed no code generation and there is nothing to discuss.
set -uo pipefail
cd "$(dirname "$0")/.."
store=${1:?store directory}; shift
samples=5
repeat=10
mode=--measure
reuse=0
note=""
while [ $# -gt 0 ]; do
    case "$1" in
    --samples) samples=${2:?--samples needs a number}; shift ;;
    --repeat) repeat=${2:?--repeat needs a number}; shift ;;
    --write) mode=--write; note=${2:?--write needs a note, and the note is the point}; shift ;;
    --check) mode=--check ;;
    --reuse) reuse=1 ;;
    -h | --help) sed -n '2,26p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "pgo_gain: unknown argument $1" >&2; exit 2 ;;
    esac
    shift
done
record=docs/results/pgo-gain.tsv
[ -d "$store" ] || { echo "pgo_gain: no store at $store" >&2; exit 2; }

if [ "$mode" = --check ]; then
    [ -f "$record" ] || { echo "pgo_gain: no $record; run with --write once" >&2; exit 2; }
    recorded_on=$(grep -v '^#' "$record" | head -1 | cut -f1)
    if [ "$recorded_on" \< "$(date -u -d '-180 days' +%F 2>/dev/null || date -u -v-180d +%F)" ]; then
        echo "pgo_gain: the record is from $recorded_on, more than 180 days ago" >&2
        exit 1
    fi
    echo "pgo_gain: $(grep -vc '^#' "$record") row(s) recorded on $recorded_on"
    exit 0
fi

if [ "$reuse" = 0 ]; then
    echo "pgo_gain: building release, native, pgo-gen and pgo-use (this is the slow part)"
    cmake --preset release >/dev/null
    cmake --build build/release -j"$(nproc)" >/dev/null
    cmake --preset native >/dev/null
    cmake --build build/native -j"$(nproc)" >/dev/null
    rm -rf build/pgo-profile build/pgo-gen build/pgo-use
    cmake --preset pgo-gen >/dev/null
    cmake --build build/pgo-gen -j"$(nproc)" >/dev/null
    # Training: the tools whose hot loops the improvement is supposed to reach, run the documented way.
    LOBIQ_LOOKAHEAD=8 LOBIQ_BIGPOOL=1 build/pgo-gen/bench/book_study "$store" replay 32 1 1 >/dev/null 2>&1 || true
    LOBIQ_BIGPOOL=1 build/pgo-gen/bench/book_study "$store" replay-sym 32 1 1 >/dev/null 2>&1 || true
    build/pgo-gen/apps/book_replay "$store" tick >/dev/null 2>&1 || true
    build/pgo-gen/apps/itch_study --train "$store" --test "$store" >/dev/null 2>&1 || true
    cmake --preset pgo-use >/dev/null
    cmake --build build/pgo-use -j"$(nproc)" >/dev/null
fi
for b in release native pgo-use; do
    [ -x "build/$b/apps/book_replay" ] || { echo "pgo_gain: build/$b is missing; drop --reuse" >&2; exit 2; }
done
gcda=$(find build/pgo-profile -name '*.gcda' 2>/dev/null | wc -l | tr -d ' ')
if cmp -s build/native/apps/book_replay build/pgo-use/apps/book_replay; then
    echo "pgo_gain: the pgo-use binary is byte-identical to the native one: the profile changed no code"
else
    echo "pgo_gain: $gcda profile file(s); the pgo-use binary differs from the native one"
fi

symbol=$(build/release/apps/book_replay "$store" tick 2>/dev/null | head -1 | awk '{print $2}')
symbol=${symbol:-QRSIM}
workloads=(
    "book_replay tick|apps/book_replay $store tick"
    "book_study replay-sym|bench/book_study $store replay-sym 4 1 1"
    "itch_backtest|apps/itch_backtest $store $symbol avellaneda_stoikov"
    "itch_study|apps/itch_study --train $store --test $store --symbols 2"
    "checkpoint|apps/checkpoint $store"
)

median() { sort -n | awk '{a[NR]=$1} END {print (NR%2) ? a[(NR+1)/2] : (a[NR/2]+a[NR/2+1])/2}'; }
time_one() { # binary path and args -> milliseconds for `repeat` runs
    local t0 t1 i
    t0=$(date +%s%N)
    for ((i = 0; i < repeat; i++)); do "$@" >/dev/null 2>&1; done
    t1=$(date +%s%N)
    echo $(((t1 - t0) / 1000000))
}
pct() { awk -v a="$1" -v b="$2" 'BEGIN{printf "%.1f", (a > 0) ? (b - a) / a * 100 : 0}'; }

rows=()
for entry in "${workloads[@]}"; do
    name=${entry%%|*}
    cmd=${entry#*|}
    declare -A t
    for build in release native pgo-use; do
        samples_of=()
        for _ in $(seq "$samples"); do
            # shellcheck disable=SC2086
            samples_of+=("$(time_one build/$build/$cmd)")
        done
        t[$build]=$(printf '%s\n' "${samples_of[@]}" | median)
        if [ "$build" = release ]; then
            lo=$(printf '%s\n' "${samples_of[@]}" | sort -n | head -1)
            hi=$(printf '%s\n' "${samples_of[@]}" | sort -n | tail -1)
            spread=$(awk -v a="$lo" -v b="$hi" 'BEGIN{printf "%.0f", (a > 0) ? (b - a) / a * 100 : 0}')
        fi
    done
    r=${t[release]}; n=${t[native]}; p=${t[pgo-use]}
    vs_native=$(pct "$n" "$p")
    vs_release=$(pct "$r" "$n")
    rows+=("$(printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s' \
        "$name" "$r" "$n" "$p" "$vs_release" "$vs_native" "$spread" "$samples" "$repeat")")
    printf '  %-22s release %6s  native %6s  pgo-use %6s ms | native %+5s%% vs release, pgo %+5s%% vs native (spread %s%%)\n' \
        "$name" "$r" "$n" "$p" "$vs_release" "$vs_native" "$spread"
done

if [ "$mode" = --write ]; then
    today=$(date -u +%F)
    {
        printf '# Profile-guided gain per tool (scripts/pgo_gain.sh). Columns:\n'
        printf '# date<TAB>tool<TAB>release_ms<TAB>native_ms<TAB>pgo_ms<TAB>native_vs_release_pct'
        printf '<TAB>pgo_vs_native_pct<TAB>release_spread_pct<TAB>samples<TAB>runs_per_sample<TAB>note\n'
        printf '%s\n' "${rows[@]}" | while IFS=$'\t' read -r name r n p vr vn spread s rep; do
            printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
                "$today" "$name" "$r" "$n" "$p" "$vr" "$vn" "$spread" "$s" "$rep" "$note"
        done
    } >"$record"
    echo "pgo_gain: recorded $(printf '%s\n' "${rows[@]}" | wc -l | tr -d ' ') rows in $record"
fi
