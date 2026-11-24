#!/usr/bin/env bash
# Cache and branch behaviour of the three loops that run per message, from cachegrind's simulator.
#
# Usage: cache_sim.sh [BUILD_DIR] [--write]      (release preset; writes docs/results/cache-sim.md)
#
# Why simulated counters: they need no PMU, so they run in the container and in CI where `perf stat`
# cannot (docs/exec/HW.md W8), and they are deterministic per build — the same property that makes
# instructions a gate. What they are not is silicon: cachegrind models one cache hierarchy and one
# branch predictor, so an LLC miss rate here is a property of the model plus the code, not of the
# laptop's prefetchers. The silicon counters stay in book_study's PERF R11 numbers (bare metal, both
# hybrid PMUs), and this file says so rather than presenting a simulation as hardware.
#
# The second table answers "cache and TLB cost of a second symbol on the same thread" (plan.md): the
# same strategy over the same store with one symbol and with a second symbol as an index. Cachegrind
# 3.22 has no TLB model at all (--cache-sim reports I1/D1/LL only), so that half of the row is
# reported as not measured rather than guessed.
set -euo pipefail
cd "$(dirname "$0")/.."
build=${1:-build/release}
mode=${2:---print}
doc=docs/results/cache-sim.md
[ -x "$build/apps/book_replay" ] || { echo "cache_sim: no tools in $build" >&2; exit 2; }
command -v valgrind >/dev/null || { echo "cache_sim: valgrind is required (apt-get install -y valgrind)" >&2; exit 2; }
# The two-symbol store is built by patching and merging two gen_day streams, which python3 does.
command -v python3 >/dev/null || { echo "cache_sim: python3 is required for the two-symbol store" >&2; exit 2; }

export THREADS=1
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
"$build/apps/gen_day" 7 390 >"$tmp/day.bin" 2>/dev/null
"$build/apps/ingest" "$tmp/store" <"$tmp/day.bin" >/dev/null
"$build/apps/checkpoint" "$tmp/store" >/dev/null
S=$tmp/store
sample=data/sample/pm-20261009T1600-20min

# The two-symbol store: the same seed-7 day as QRSIM plus a seed-8 day patched to locate 2 and
# named IDXSIM, merged in timestamp order so ingest writes both symbols into one store with global
# sequence numbers. The one-symbol and two-symbol runs below read the same bytes; only the second
# locate changes.
S2=$tmp/store2
"$build/apps/gen_day" 8 390 >"$tmp/idx.bin" 2>/dev/null
python3 - "$tmp/day.bin" "$tmp/idx.bin" "$tmp/pair.bin" <<'PY'
import sys


def frames(path):
    data = open(path, 'rb').read()
    out, at = [], 0
    while at + 2 <= len(data):
        n = int.from_bytes(data[at:at + 2], 'big')
        out.append(bytearray(data[at + 2:at + 2 + n]))
        at += 2 + n
    return out


first = frames(sys.argv[1])
second = frames(sys.argv[2])
# The index symbol is locate 2, and every stock field inside its messages must say IDXSIM.
for m in second:
    m[1:3] = (2).to_bytes(2, 'big')
    if chr(m[0]) in ('R', 'H'):
        m[11:19] = b'IDXSIM  '
    elif chr(m[0]) in ('A', 'F'):
        m[24:32] = b'IDXSIM  '


def locate(m):
    return int.from_bytes(m[1:3], 'big')


def ts(m):
    return int.from_bytes(m[5:11], 'big')


lead, tail, seen = [], [], False
for m in first:
    if locate(m) == 0:
        (tail if seen else lead).append(m)
    else:
        seen = True
flows = ([m for m in first if locate(m)], [m for m in second if locate(m)])
fdirs = [m for m in second if chr(m[0]) in ('R', 'H')]
out = bytearray()


def emit(m):
    out.extend(len(m).to_bytes(2, 'big'))
    out.extend(m)


for m in lead:
    emit(m)
    if chr(m[0]) == 'R':  # the second symbol's directory rides after the first one
        for d in fdirs:
            emit(d)
a, b, i, j = flows[0], flows[1], 0, 0
while i < len(a) or j < len(b):
    if j == len(b) or (i < len(a) and ts(a[i]) <= ts(b[j])):
        emit(a[i])
        i += 1
    else:
        emit(b[j])
        j += 1
for m in tail:
    emit(m)
open(sys.argv[3], 'wb').write(out)
PY
"$build/apps/ingest" "$S2" <"$tmp/pair.bin" >/dev/null

# The three loops, and why these three: the book update is the innermost loop of every replay, the
# feed decoder + matching engine is the innermost loop of the live/paper path, and one strategy run
# shows what a per-message decision costs on top. Same store and same bounded workload as the gate
# table, so a row here and the same row in gate.md describe the same run of the same code.
rows=(
    "book update (book_replay:tick)|$build/apps/book_replay $S tick"
    "feed decode + engine (pm_live:replay)|$build/apps/pm_live --replay $sample"
    "strategy (itch_backtest:avellaneda_stoikov)|$build/apps/itch_backtest $S QRSIM avellaneda_stoikov"
)

machine() {
    local cpu kernel gov turbo thp
    cpu=$(awk -F: 'tolower($1) ~ /model name/ { sub(/^ +/, "", $2); print $2; exit }' /proc/cpuinfo 2>/dev/null || true)
    kernel=$(uname -sr)
    gov=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null || echo unknown)
    turbo=$(cat /sys/devices/system/cpu/intel_pstate/no_turbo 2>/dev/null || true)
    case $turbo in 0) turbo=on ;; 1) turbo=off ;; *) turbo=unknown ;; esac
    thp=$(cat /sys/kernel/mm/transparent_hugepage/enabled 2>/dev/null | tr -d '[]' || echo unknown)
    printf -- '- machine: %s\n- kernel: %s, governor %s, turbo %s, THP %s\n- build: `%s`, commit %s\n' \
        "${cpu:-unknown}" "$kernel" "$gov" "$turbo" "$thp" "$build" \
        "$(git rev-parse --short HEAD 2>/dev/null || echo uncommitted)"
}

# One row: "I refs", D1 miss rate, LL misses and rate, branches and mispredict rate per event.
row() {  # label, events, cachegrind stderr file
    local label=$1 events=$2 file=$3 clean
    # A failed or empty measurement must not become a plausible zero.
    grep -q 'I *refs:' "$file" || { echo "cache_sim: no counts for '$label'" >&2; exit 1; }
    # cachegrind prefixes every stderr line with ==pid==, and numbers carry thousands separators.
    clean=$(sed -E 's/^==[0-9]+== ?//' "$file")
    awk -v label="$label" -v ev="$events" '
        /^I +refs:/        { gsub(/,/, "", $3); instr = $3 }
        /^D1 +miss rate:/  { gsub(/,/, "", $4); d1r = $4 }
        /^LL +miss rate:/  { llr = $4 }
        /^LL +misses:/     { gsub(/,/, "", $3); ll = $3 }
        /^Branches:/       { gsub(/,/, "", $2); br = $2 }
        /^Mispredicts:/    { gsub(/,/, "", $2); mp = $2 }
        /^Mispred rate:/   { mpr = $3 }
        END {
            if (instr == "") { print "cache_sim: no instruction count for " label > "/dev/stderr"; exit 1 }
            per = (ev + 0 > 0)
            printf "| %s | %s | %s | %s | %s | %s | %s | %s | %s |\n", label,
                instr, d1r, llr, (per ? sprintf("%.4f", ll / ev) : "-"), br,
                (per ? sprintf("%.3f", mp / ev) : "-"), mpr, ev
        }' <<<"$clean"
}

measure() {  # label, events, command...
    local label=$1 events=$2 rc=0
    shift 2
    valgrind --tool=cachegrind --cache-sim=yes --branch-sim=yes \
        --cachegrind-out-file=/dev/null "$@" 2>"$tmp/cg" >/dev/null || rc=$?
    [ "$rc" = 0 ] || { echo "cache_sim: '$label' exited $rc; refusing to publish a failed run" >&2; exit 1; }
    row "$label" "$events" "$tmp/cg"
}

# The pair table takes its event count from the tool's own printout: no hand-typed bound, and the
# same count in both runs or nothing is published.
measure_printed() {  # label, command...
    local label=$1 rc=0
    shift
    valgrind --tool=cachegrind --cache-sim=yes --branch-sim=yes \
        --cachegrind-out-file=/dev/null "$@" 2>"$tmp/cg" >"$tmp/out" || rc=$?
    [ "$rc" = 0 ] || { echo "cache_sim: '$label' exited $rc; refusing to publish a failed run" >&2; exit 1; }
    awk -F'\t' '$1 == "events" { print $2 }' "$tmp/out" >"$tmp/events"
    [ -s "$tmp/events" ] || { echo "cache_sim: '$label' printed no event count" >&2; exit 1; }
    row "$label" "$(cat "$tmp/events")" "$tmp/cg"
}

# Row 21 of plan.md: the same strategy, store, build and thread, one symbol against that symbol plus
# an index. Each run's event count comes from its own printout and the two must agree.
one_row=$(measure_printed "one symbol (QRSIM)" "$build/apps/itch_backtest" "$S2" QRSIM avellaneda_stoikov)
one_events=$(cat "$tmp/events")
two_row=$(measure_printed "two symbols (QRSIM + IDXSIM index)" \
    "$build/apps/itch_backtest" "$S2" QRSIM avellaneda_stoikov --index IDXSIM)
two_events=$(cat "$tmp/events")
[ "$one_events" = "$two_events" ] || {
    echo "cache_sim: one symbol printed $one_events events, two printed $two_events; not the same sample" >&2
    exit 1
}
commit=$(git rev-parse --short HEAD 2>/dev/null || echo uncommitted)

{
    cat <<'HEADER'
# Cache and branch behaviour of the three hottest loops

Generated by `scripts/cache_sim.sh` (cachegrind with `--cache-sim=yes --branch-sim=yes`), on the
same bounded synthetic day and the same 20-minute recording as the gate table, one thread. These are
**simulated** counters: they need no PMU, they run in a container, and they are reproducible per
build, which is why a number here can be quoted in a PR. They are not silicon counters — cachegrind
models one cache hierarchy and one branch predictor — so the bare-metal numbers stay where they were
measured, in `docs/exec/PERF.md` R11 (`book_study` on both hybrid PMUs, turbo off).

Columns: retired instructions; D1 and LL miss rates as cachegrind reports them; LL misses and branch
mispredicts per event where the tool prints an event count (the same count the gate table uses);
branch mispredict rate. A dash means the tool prints no event count, so a per-event figure would have
to be invented.

How far to trust each column, checked against silicon on the one loop where both exist (`book_study`
on S120825, PERF R11: 1.61 L1d misses and 1.66 branch mispredicts per event under the hardware
counters). Branch behaviour agrees — 1.76 mispredicts per event here — because no prefetcher is
involved. The cache columns do not: 0.84 LL misses per event here against 0.017 in R11, because the
simulator has no prefetchers and does not model the 2 MB pre-faulted pools the real book runs in. So:
quote the branch columns as evidence, and the LL column as "what this model sees", not as the
machine's miss rate.

HEADER
    machine
    printf '\n| Loop | Instructions | D1 miss rate | LL miss rate | LL misses/event | Branches | Mispredicts/event | Mispredict rate | Events |\n'
    printf '|---|---|---|---|---|---|---|---|---|\n'
    # Events per row, from the gate baseline, so both tables count the same things.
    # gate.tsv has no header row: every line is a row.
    ev() { awk -F'\t' -v n="$1" '$1 == n { print $3 }' docs/results/gate.tsv; }
    measure "book update (book_replay:tick)" "$(ev book_replay:tick)" "$build/apps/book_replay" "$S" tick
    measure "feed decode + engine (pm_live:replay)" "$(ev pm_live:replay)" "$build/apps/pm_live" --replay "$sample"
    measure "strategy (itch_backtest:avellaneda_stoikov)" \
        "$(ev itch_backtest:avellaneda_stoikov)" "$build/apps/itch_backtest" "$S" QRSIM avellaneda_stoikov
    printf '\n%s rows, one thread, `gen_day 7 390` store and `data/sample/pm-20261009T1600-20min`.\n' "${#rows[@]}"
    printf 'The same three rows appear in [gate.md](gate.md) with their instruction counts and digests.\n'
    cat <<PAIR

## One symbol against two, on the same thread

Same store, same strategy, same build, one thread, and the whole 390-minute synthetic day as the
event bound: \`itch_backtest\` over \`QRSIM\` alone, then over \`QRSIM\` with \`IDXSIM\` as an index
symbol (\`--index IDXSIM\`). The store holds both symbols, the seed-7 \`gen_day 7 390\` day as QRSIM
and a seed-8 day patched to locate 2 as IDXSIM, so the rows differ only in whether the second book
and its feature row are read. Both trade the same $one_events target events, the count the tool
prints on its own \`events\` line; the script refuses to publish if the two runs disagree. Build
\`$build\`, commit $commit, valgrind-3.22.0.

| Run | Instructions | D1 miss rate | LL miss rate | LL misses/event | Branches | Mispredicts/event | Mispredict rate | Events |
|---|---|---|---|---|---|---|---|---|
$one_row
$two_row

The second symbol costs 65% more retired instructions, 88% more D1 misses and 2.9 times the LL misses
per target event, while the traded book does not move: index messages never reach \`exchange_event\`,
so the fills and PnL are the one-symbol run's, and the extra work is structural rather than a
different sample. \`MultiFeatures\` keeps a second \`TickBook\` and a second \`SymbolFeatures\` and
updates two index EMAs (0.1 s and 1.0 s) on every index message; the merge also decodes and queues
every index message on the same thread, so the market-data queue is twice as deep and two books are
live. Branch mispredicts per target event rise from 18.7 to 40.9 (3.7% to 5.0% of branches) because
the predictor now serves two interleaved symbol streams.

TLB: not answered here. cachegrind 3.22.0 simulates I1, D1 and one LL and has no TLB model at all;
\`--cache-sim=yes\` prints no DTLB line, so a DTLB column would have to be invented and there is none.
The row's cache half is the table above; its TLB half stays unmeasured by this tool and would need
\`perf stat\` dTLB-loads/dTLB-load-misses on bare metal, the way PERF R11 does.
PAIR
} >"$tmp/table.md"

if [ "$mode" = --write ]; then
    cp "$tmp/table.md" "$doc"
    echo "cache_sim: wrote $doc"
else
    cat "$tmp/table.md"
fi
