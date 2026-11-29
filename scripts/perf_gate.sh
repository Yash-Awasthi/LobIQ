#!/usr/bin/env bash
# Fails when a change moves a hot path more than LIMIT_PCT % slower than its base.
# Usage: perf_gate.sh <base-build-dir> <head-build-dir>   (both built with the release preset)
# Instruction counts under cachegrind are deterministic to about 0.002% run to run and do not
# depend on the machine, so shared CI runners can gate on them where timings would be noise; the
# threshold is 1% slower, about five times the widest spread measured across sessions (0.22%). The gate's
# own repeatability is proven by `scripts/bench_gate.sh --noise`.
#
# The ten rows are the same ten as scripts/bench_gate.sh — read from scripts/gate_rows.tsv, so a new
# tool is added in one place. The base worktree's binaries are compared with the head's on the same
# store, which the head builds (a store written by one build has to be readable by both).
#
# Bases are compared on the published table (bench_gate's --check against docs/results/gate.tsv) and
# on a worktree pair (this script). Both are instruction counts; neither is a wall clock.
set -euo pipefail
base=${1:?base build dir}
head=${2:?head build dir}
limit=${LIMIT_PCT:-1}
sample=$(dirname "$0")/../data/sample/pm-20261009T1600-20min
rows=$(dirname "$0")/gate_rows.tsv
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
[ -x "$head/apps/book_replay" ] || { echo "perf_gate: no tools in $head" >&2; exit 2; }
[ -x "$base/apps/book_replay" ] || { echo "perf_gate: no tools in $base" >&2; exit 2; }
command -v valgrind >/dev/null || { echo "perf_gate: valgrind is required (apt-get install -y valgrind)" >&2; exit 2; }

export THREADS=1
"$head/apps/gen_day" 7 390 >"$tmp/day.bin" 2>/dev/null
"$head/apps/ingest" "$tmp/store" <"$tmp/day.bin" >/dev/null
S=$tmp/store

ir() {  # one cachegrind run, instructions retired; refuses to return a count for a failed run
    local rc=0
    local out
    local stdin_from=${IR_STDIN:-/dev/null}  # a row must never inherit the row list as its input
    out=$(valgrind --tool=cachegrind --cache-sim=no --cachegrind-out-file=/dev/null "$@" \
          <"$stdin_from" 2>&1 >/dev/null) || rc=$?
    [ "$rc" = 0 ] || { echo "perf_gate: '$*' exited $rc; refusing to compare a failed run" >&2; exit 1; }
    grep -oE "I +refs: +[0-9,]+" <<<"$out" | tr -dc '0-9'
}

expand() {  # build dir, then the row command with placeholders
    local b=$1
    shift
    sed -e "s|@BUILD@|$b|g" -e "s|@STORE@|$S|g" -e "s|@STORE2@|$tmp/store2|g" \
        -e "s|@SAMPLE@|$sample|g" <<<"$*"
}

fail=0
count=0
{
    echo "| Workload | Base instructions | Head instructions | Change |"
    echo "|---|---|---|---|"
    while IFS=$'\t' read -r -u 3 name cmd; do
        [ -n "$name" ] || continue
        bcmd=$(expand "$base" $cmd)
        hcmd=$(expand "$head" $cmd)
        # ingest refuses a non-empty output dir (clear it per side) and reads its day from stdin
        if [ "$name" = ingest ]; then IR_STDIN=$tmp/day.bin; else IR_STDIN=/dev/null; fi
        rm -rf "$tmp/store2"
        # shellcheck disable=SC2086
        b=$(ir $bcmd)
        rm -rf "$tmp/store2"
        # shellcheck disable=SC2086
        h=$(ir $hcmd)
        pct=$(awk -v b="$b" -v h="$h" 'BEGIN{printf "%+.2f", (h - b) * 100 / b}')
        moved=$(awk -v p="$pct" 'BEGIN{printf "%.2f", (p > 0) ? p : 0}')  # only the slow side is a regression
        awk -v p="$moved" -v l="$limit" 'BEGIN{exit !(p > l)}' && fail=1
        echo "| $name | $b | $h | $pct% |"
        count=$((count + 1))
    done 3<"$rows"
    echo
    echo "$count rows, one thread, base \`$base\` against head \`$head\`."
} > "$tmp/table"
tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}" < "$tmp/table"
[ "$fail" = 0 ] || { echo "instruction count grew more than ${limit}% on a hot path" >&2; exit 1; }
echo "perf_gate: all $count rows within +${limit}%"
