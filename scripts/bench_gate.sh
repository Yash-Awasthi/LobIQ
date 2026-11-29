#!/usr/bin/env bash
# The gate: every tool on one bounded workload, with instructions counted under cachegrind.
#
# Cachegrind is deterministic to about 0.002% run to run and does not depend on the machine, which is
# why CI can gate on it while a wall-clock table would be noise there. Each row also carries the
# tool's own digest where it prints one (book_replay's BBO hash per symbol), so a change that keeps the
# count identical but alters behaviour still fails.
#
# Usage: bench_gate.sh [BUILD_DIR] [--write|--check|--noise]   (release preset; LIMIT_PCT=1 by default)
#   --write  rewrite docs/results/gate.tsv (the baseline) and docs/results/gate.md (the table)
#   --check  re-measure and fail if any row moved more than LIMIT_PCT or its digest changed
#   --noise  measure every row RUNS times (default 5) and fail when the interquartile range of a row's
#            instruction counts is wider than IQR_LIMIT % (2): a gate whose own repeatability is worse
#            than its threshold cannot gate anything. Weekly job: .github/workflows/perf-weekly.yml
# CI runs --check in the perf-gate job.
set -euo pipefail
cd "$(dirname "$0")/.."
build=${1:-build/release}
mode=${2:---check}
limit=${LIMIT_PCT:-1}
case $mode in
    --write | --check | --noise) ;;
    *) echo "bench_gate: unknown mode $mode (try --write, --check or --noise)" >&2; exit 2 ;;
esac
# The modes are checked above, so a typo cannot silently become a --check.
base=docs/results/gate.tsv
doc=docs/results/gate.md
[ -x "$build/apps/book_replay" ] || { echo "bench_gate: no tools in $build (build the release preset)" >&2; exit 2; }
command -v valgrind >/dev/null || { echo "bench_gate: valgrind is required (apt-get install -y valgrind)" >&2; exit 2; }

# One thread everywhere: the counts below are per instruction retired, so scheduling must not enter.
export THREADS=1
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
"$build/apps/gen_day" 7 390 >"$tmp/day.bin" 2>/dev/null
"$build/apps/ingest" "$tmp/store" <"$tmp/day.bin" >/dev/null
"$build/apps/checkpoint" "$tmp/store" >/dev/null
S=$tmp/store
sample=data/sample/pm-20261009T1600-20min

# Bounded inputs only: one synthetic day (a few million messages) and the 20-minute bundled recording,
# so the whole matrix stays inside a few minutes of cachegrind and people keep running it. The rows
# themselves live in scripts/gate_rows.tsv, shared with perf_gate.sh so the two matrices cannot drift.
rows=$(dirname "$0")/gate_rows.tsv
ops() {  # name<TAB>command, with the build/store/sample paths filled in
    sed -e "s|@BUILD@|$build|g" -e "s|@STORE@|$S|g" -e "s|@STORE2@|$tmp/store2|g" \
        -e "s|@SAMPLE@|$sample|g" "$rows"
}

prep() {  # a row that writes to a fixed path needs that path clean each time the row is run
    case $1 in ingest) rm -rf "$tmp/store2" ;; esac
}

measure() {  # name, then the command; sets instr, events, hash; refuses a row from a failed run
    local name=$1
    shift
    local rc=0
    if [ "$name" = ingest ]; then
        valgrind --tool=cachegrind --cache-sim=no --cachegrind-out-file=/dev/null \
            "$@" <"$tmp/day.bin" >"$tmp/out" 2>"$tmp/vg" || rc=$?
    else
        valgrind --tool=cachegrind --cache-sim=no --cachegrind-out-file=/dev/null \
            "$@" >"$tmp/out" 2>"$tmp/vg" || rc=$?
    fi
    # A row measured over a run that failed is not a row: it is a fast crash with a plausible count.
    if [ "$rc" != 0 ]; then
        echo "bench_gate: $name exited $rc under cachegrind; refusing to count it" >&2
        tail -3 "$tmp/out" >&2
        exit 1
    fi
    instr=$(grep -oE "I +refs: +[0-9,]+" "$tmp/vg" | tr -dc '0-9')
    events=""
    hash=""
    case $name in
        book_replay:*)
            events=$(awk 'NR > 1 { s += $3 } END { print s + 0 }' "$tmp/out")
            hash=$(awk 'NR > 1 { print $NF }' "$tmp/out" | paste -sd, -)
            ;;
        itch_backtest:*)
            events=$(awk -F'\t' '$1 == "events" { print $2 }' "$tmp/out")
            ;;
        pm_live:*)
            # the tool prints "events <n> ... decision_hash <hex>" on stderr, so read cachegrind's log.
            events=$(awk '$1 == "events" { print $2; exit }' "$tmp/vg")
            hash=$(awk '/decision_hash/ { print $NF; exit }' "$tmp/vg")
            ;;
    esac
    [ -n "$instr" ] || { echo "bench_gate: no instruction count for $name (cachegrind failed)" >&2; exit 1; }
}

wall() {  # name, then the command: median ns/event over $RUNS plain runs. Deliberately NOT gated:
          # it is not stored in gate.tsv, so no --check can fail on it. Wall clock on a shared runner
          # is noise; the instruction count is the gate, this column is for the reader.
    local name=$1
    shift
    local i rc t0 t1 times=() med
    for i in $(seq "${RUNS:-3}"); do
        rc=0
        prep "$name"  # every timed run must start from the same state, not from the last run's output
        if [ "$name" = ingest ]; then
            t0=$(date +%s%N); "$@" <"$tmp/day.bin" >/dev/null 2>&1 || rc=$?; t1=$(date +%s%N)
        else
            t0=$(date +%s%N); "$@" >/dev/null 2>&1 || rc=$?; t1=$(date +%s%N)
        fi
        [ "$rc" = 0 ] || { echo "bench_gate: $name exited $rc while timing; refusing to publish it" >&2; exit 1; }
        times+=("$((t1 - t0))")
    done
    med=$(printf '%s\n' "${times[@]}" | sort -n |
        awk '{ a[NR] = $1 } END { print (NR % 2) ? a[(NR + 1) / 2] : int((a[NR / 2] + a[NR / 2 + 1]) / 2) }')
    ns=$(awk -v t="$med" -v e="${events:-0}" 'BEGIN { print (e > 0) ? sprintf("%.1f", t / e) : "-" }')
    # The spread across the timed runs, so the doc can show why this column is not a gate.
    spread="-"
    if [ "${events:-0}" -gt 0 ] 2>/dev/null; then
        spread=$(printf '%s\n' "${times[@]}" | awk -v e="$events" -v m="$med" '
            { v = $1 / e; if (NR == 1 || v < lo) lo = v; if (NR == 1 || v > hi) hi = v }
            END { printf "%.1f-%.1f (%+.0f%%)", lo, hi, (hi - lo) * 100 / (m / e) }')
    fi
}

machine() {  # what a number is only meaningful with; counts do not need it, but readers do
    local cpu kernel gov turbo thp
    cpu=$(awk -F: 'tolower($1) ~ /model name/ { sub(/^ +/, "", $2); print $2; exit }' \
        /proc/cpuinfo 2>/dev/null || true)
    kernel=$(uname -sr)
    gov=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null || echo unknown)
    turbo=$(cat /sys/devices/system/cpu/intel_pstate/no_turbo 2>/dev/null || true)
    case $turbo in 0) turbo=on ;; 1) turbo=off ;; *) turbo=unknown ;; esac
    thp=$(cat /sys/kernel/mm/transparent_hugepage/enabled 2>/dev/null | tr -d '[]' || echo unknown)
    printf -- '- machine: %s\n- kernel: %s, governor %s, turbo %s, THP %s\n- build: `%s`, commit %s\n' \
        "${cpu:-unknown}" "$kernel" "$gov" "$turbo" "$thp" "$build" \
        "$(git rev-parse --short HEAD 2>/dev/null || echo uncommitted)"
}

result_header() {  # the nine fields scripts/result_header.sh --check requires of every result document
    local cpu
    cpu=$(awk -F: 'tolower($1) ~ /model name/ { sub(/^ +/, "", $2); print $2; exit }' /proc/cpuinfo 2>/dev/null || true)
    printf '<!-- result-header\nmachine: %s, %s\ndate: %s\ncommit: %s\n' \
        "${cpu:-unknown}" "$(uname -sr)" "$(date -u +%F)" "$(git rev-parse --short HEAD 2>/dev/null || echo unknown)"
    printf 'seed: none\ntrain: none\ntest: none\nchosen: none\n'
    printf 'command: scripts/bench_gate.sh --write\nraw: docs/results/gate.tsv\n-->\n\n'
}

thousands() {  # 1234567 -> 1,234,567. Not sed: sed -E ':a; s/\B([0-9]{3})/\1,/; ta' loops forever
               # on GNU sed 4.9, because the last no-op match still counts as a substitution.
    awk -v n="$1" 'BEGIN {
        if (n !~ /^[0-9]+$/) { print n; exit }
        out = ""
        while (length(n) > 3) { out = "," substr(n, length(n) - 2) out; n = substr(n, 1, length(n) - 3) }
        print n out
    }'
}

run_all() {  # writes name<TAB>instr<TAB>events<TAB>hash to $1 and the table to $2
    local out=$1 table=$2 name cmd instr events hash ns nsmed per count=0
    : >"$out"
    printf '| workload | instructions | events | instr/event | ns/event† | digest |\n|---|---|---|---|---|---|\n' >"$table"
    while IFS=$'\t' read -r name cmd; do
        [ -n "$name" ] || continue
        cmd=${cmd%$'\r'}  # CRLF rows file: the command is the last field of the line
        # shellcheck disable=SC2086
        prep "$name"; measure "$name" $cmd
        prep "$name"; wall "$name" $cmd
        # keep the widest wall-clock spread any row showed: the honest reason not to gate that column
        if [ "$spread" != - ]; then
            sw=$(printf '%s' "$spread" | awk -F'[(%]' '{ printf "%.0f", $2 }')
            if [ -z "${worst_row:-}" ] || [ "$sw" -gt "${worst_pct:-0}" ]; then
                worst_row=$name; worst_pct=$sw; worst_spread=$spread
            fi
        fi
        printf '%s\t%s\t%s\t%s\n' "$name" "$instr" "$events" "$hash" >>"$out"
        per=-
        if [ -n "$events" ] && [ "$events" -gt 0 ] 2>/dev/null; then
            per=$(awk -v i="$instr" -v e="$events" 'BEGIN { printf "%.2f", i / e }')
        fi
        printf '| %s | %s | %s | %s | %s | %s |\n' "$name" "$(thousands "$instr")" \
            "${events:--}" "$per" "$ns" "${hash:--}" >>"$table"
        count=$((count + 1))
    done < <(ops)
    printf '\n%d rows, one thread, bounded inputs.\n' "$count" >>"$table"
}

noise_all() {  # every row RUNS times: is this gate quieter than its own threshold?
    local name cmd i n med iqr digest_bad=0 count=0 fail=0
    printf '| workload | runs | instructions (median) | IQR | digest |\n|---|---|---|---|---|\n'
    while IFS=$'\t' read -u 3 -r name cmd; do
        [ -n "$name" ] || continue
        cmd=${cmd%$'\r'}
        local counts=() hashes=()
        for i in $(seq "${RUNS:-5}"); do
            prep "$name"
            # shellcheck disable=SC2086
            measure "$name" $cmd
            counts+=("$instr")
            hashes+=("${hash:--}")
        done
        # Quartiles by nearest rank on the sorted counts: with five runs, Q1 is the 2nd and Q3 the 4th,
        # so one outlier cannot move either. IQR as a percentage of the median is the gate's own noise.
        read -r med iqr < <(printf '%s\n' "${counts[@]}" | sort -n | awk '
            { a[NR] = $1 }
            END {
                n = NR
                med = (n % 2) ? a[(n + 1) / 2] : (a[n / 2] + a[n / 2 + 1]) / 2
                k = int((n + 1) / 4); if (k < 1) k = 1
                q1 = a[k]
                q3 = a[n + 1 - k]
                printf "%.0f %.2f\n", med, (med > 0) ? (q3 - q1) * 100 / med : 0
            }')
        local digest=ok
        for i in "${hashes[@]:1}"; do [ "$i" = "${hashes[0]}" ] || digest=CHANGED; done
        [ "$digest" = ok ] || digest_bad=1
        if awk -v v="$iqr" -v l="${IQR_LIMIT:-2}" 'BEGIN { exit !(v > l) }'; then fail=1; digest="$digest; NOISY"; fi
        printf '| %s | %s | %s | %.2f%% | %s |\n' "$name" "${RUNS:-5}" "$(thousands "$med")" "$iqr" "$digest"
        count=$((count + 1))
    done 3< <(ops)
    printf '\n%s rows, %s runs each, one thread. Fail above a %s %% interquartile range or a digest that\n' \
        "$count" "${RUNS:-5}" "${IQR_LIMIT:-2}"
    printf 'moves between runs.\n'
    if [ "$fail" != 0 ]; then
        echo "bench_gate: this machine's own noise is wider than the gate's threshold: no row above can be" >&2
        echo "gated there. Move the measurement to a quieter box (turbo off, pinned core) or state the noise." >&2
        return 1
    fi
    [ "$digest_bad" = 0 ] || { echo "bench_gate: a digest changed between runs of one row" >&2; return 1; }
    return 0
}

if [ "$mode" = --noise ]; then
    noise_all && echo "bench_gate: every row reproduced within a ${IQR_LIMIT:-2}% IQR over ${RUNS:-5} runs"
    exit $?
fi

run_all "$tmp/measured.tsv" "$tmp/table.md"

if [ "$mode" = --write ]; then
    {
        cat <<'TITLE'
# The gate

TITLE
        result_header
        cat <<'HEADER'
Every tool on one bounded workload, two columns with two different guarantees.

**instructions** — cachegrind counts retired instructions, which do not depend on the machine,
the governor or the neighbour processes. This is the column CI gates: `scripts/bench_gate.sh
--check` fails when a row moves more than the tolerance below or its digest changes, and it is the
only column stored in `gate.tsv`.

HEADER
        printf 'Tolerance: **±%s %% per row**, and every digest unchanged. The gate is checked for its own\n' "$limit"
        printf 'repeatability separately (`--noise`, %s runs per row, fail above a %s %% IQR).\n\n' \
            "${RUNS:-5}" "${IQR_LIMIT:-2}"
        printf '**ns/event** — wall clock over events, median of %s runs, on the machine named below.\n' "${RUNS:-3}"
        cat <<'HEADER2'
Published, **never gated**: it is not in `gate.tsv`, so no check can read it, and on a shared
runner it is noise. Compare it only with a run on the same machine in the same state; turbo,
governor and THP are printed for that reason.

HEADER2
        machine
        printf '\n'
        cat "$tmp/table.md"
        printf '\n† median of %s wall-clock runs per row, ungated. Where a tool prints no event\n' "${RUNS:-3}"
        printf 'count the column is `-` rather than a fabricated denominator. Peak throughput under\n'
        printf 'a controlled turbo lives in [max-performance.md](max-performance.md).\n'
        if [ -n "${worst_row:-}" ]; then
            printf 'The widest spread in this run was `%s`: %s runs spanned %s ns/event. The instruction\n' \
                "$worst_row" "${RUNS:-3}" "$worst_spread"
            printf 'count for the same row is reproducible to about 0.01%% between runs. A column that moves\n'
            printf 'like the first number cannot gate anything; that is the whole reason it is here and not\n'
            printf 'in `gate.tsv`.\n'
        fi
    } >"$doc"
    cp "$tmp/measured.tsv" "$base"
    echo "bench_gate: wrote $base and $doc"
    exit 0
fi

[ -f "$base" ] || { echo "bench_gate: no baseline at $base; run: scripts/bench_gate.sh $build --write" >&2; exit 2; }
fail=0
printf '| workload | baseline | now | change | digest |\n|---|---|---|---|---|\n' >"$tmp/diff.md"
while IFS=$'\t' read -r name instr events hash; do
    old=$(awk -F'\t' -v n="$name" '{ sub(/\r$/, "") } $1 == n { print $2 }' "$base")
    if [ -z "$old" ]; then
        echo "bench_gate: no baseline row for $name" >&2
        fail=1
        continue
    fi
    old_hash=$(awk -F'\t' -v n="$name" '{ sub(/\r$/, "") } $1 == n { print $4 }' "$base")
    pct=$(awk -v b="$old" -v h="$instr" 'BEGIN { printf "%+.2f", (h - b) * 100 / b }')
    moved=$(awk -v p="$pct" 'BEGIN { printf "%.2f", (p < 0) ? -p : p }')  # the rule is ±3 %, not "up 3 %"
    digest=ok
    [ "$old_hash" = "$hash" ] || digest=CHANGED
    [ "$digest" = ok ] || fail=1
    awk -v p="$moved" -v l="$limit" 'BEGIN { exit !(p > l) }' && fail=1
    printf '| %s | %s | %s | %s%% | %s |\n' "$name" "$old" "$instr" "$pct" "$digest" >>"$tmp/diff.md"
done <"$tmp/measured.tsv"
cat "$tmp/diff.md"
[ -n "${GITHUB_STEP_SUMMARY:-}" ] && cat "$tmp/diff.md" >>"$GITHUB_STEP_SUMMARY"
if [ "$fail" != 0 ]; then
    echo "bench_gate: a row moved more than ±${limit}% or its digest changed" >&2
    echo "if the change is intended: scripts/bench_gate.sh $build --write, then review $doc" >&2
    exit 1
fi
echo "bench_gate: all rows within ${limit}% and every digest unchanged"
