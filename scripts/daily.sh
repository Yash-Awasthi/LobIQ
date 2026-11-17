#!/usr/bin/env bash
# One real day, end to end: resolve the newest day Nasdaq has published, fetch it, replay it, and run
# the report bundle. The output is a dated directory — never "the latest numbers", always a day.
#
# Usage: daily.sh [DAY] [options]
#   DAY            S121225, 2025-12-12 or a store path. Omitted: probe backwards for the newest day.
#   --days N       how far back to probe when DAY is omitted (default 400: the publisher can lag this
#                  clock by months, measured 165 days on 2026-11-24)
#   --no-fetch     never download: fail clearly if the store for that day is not on disk
#   --only LIST    run only these steps (replay,bestex,surveil,mlofi,books,exec)
#   --report DIR   where to write (default $LOBIQ_REPORTS/today-<date>)
#   --gate-row     also measure this day's ingest row under cachegrind (slow; never on by default)
#
# The publisher's clock and this machine's clock disagree, and the difference is not a bug: Nasdaq
# posts a day hours after it closes, and a machine can also be ahead. So the probe walks back week
# by week and then day by day instead of asking for "today", and it prints the window it searched when
# it finds nothing (measured 2026-11-24: this clock read 2026-11-24, the newest day on the server was
# 2026-06-12, so a seven-day probe from today returned nothing at all).
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
data=${LOBIQ_DATA:-$HOME/data}
bin=${LOBIQ_BIN:-}
if [ -z "$bin" ]; then
    for c in "$root/bin" "$root/build/native/apps" "$root/build/release/apps"; do
        [ -x "$c/book_replay" ] && { bin=$c; break; }
    done
fi
base=${LOBIQ_BASE:-"https://emi.nasdaq.com/ITCH/Nasdaq%20ITCH"}
day= days=400 fetch=1 only= report=
while [ $# -gt 0 ]; do
    case $1 in
        --days) days=${2:?--days needs a number}; shift 2 ;;
        --no-fetch) fetch=0; shift ;;
        --only) only=",$2,"; shift 2 ;;
        --report) report=${2:?--report needs a directory}; shift 2 ;;
        --gate-row) gate_row=1; shift ;;
        -h | --help) sed -n '2,18p' "$0" | sed 's/^# \?//'; exit 0 ;;
        -*) echo "daily: unknown option $1" >&2; exit 2 ;;
        *) day=$1; shift ;;
    esac
done
gate_row=${gate_row:-0}
need() { [ -n "$bin" ] || { echo "daily: no built tools (cmake --preset release && cmake --build build/release)" >&2; exit 2; }; }
# Steps 4-6 need a symbol list, and the only honest source of it is step 1.
needs_symbols() {
    [ -n "$symbols" ] && return 0
    say "$1: skipped, --only left out replay and the symbol list comes from it"
    row "$1" 0 "skipped: no replay step"
    return 1
}
say() { printf '%s\n' "$*" | tee -a "$log"; }

# A calendar date as the file name Nasdaq uses: 2025-12-12 -> S121225 (the century two digits).
remote_name() {
    if [[ $1 =~ ^([0-9]{4})-([0-9]{2})-([0-9]{2})$ ]]; then
        echo "S${BASH_REMATCH[2]}${BASH_REMATCH[3]}${BASH_REMATCH[1]:2:2}-v50.txt.gz"
    elif [[ $1 =~ ^S[0-9]{6}$ ]]; then
        echo "$1-v50.txt.gz"
    else
        return 1
    fi
}
date_of() {  # S121225 -> 2025-12-12
    local s=$1
    echo "20${s:5:2}-${s:1:2}-${s:3:2}"
}
store_of() { echo "$data/store-$(remote_name "$1" | sed 's/-v50.txt.gz//')-v50"; }

# The newest day the server actually has. HEAD only, no download, and newest-first in chunks of 25
# dates per request (one TLS handshake per chunk; ~1 s each here, against ~2.5 s per single probe), so
# the first chunk that contains a hit answers exactly. Two measured reasons for the chunking: the
# publisher can lag this clock by months (2026-11-24: newest day on the server 2026-06-12, 165 days
# back, so a seven-day probe finds nothing), and publication is not a contiguous prefix (2026-06-11
# exists, 2026-06-10 does not), so "first hit walking backwards" is not the same as "newest day".
trading_day() {  # days ago -> a date, or nothing on a weekend
    local d
    d=$(date -d "-$1 day" +%Y-%m-%d 2>/dev/null) || return 1
    case $(date -d "$d" +%u 2>/dev/null) in 6 | 7) return 1 ;; esac
    echo "$d"
}
resolve_day() {
    local cands=() off d urls out i best
    for ((off = 0; off <= days; off++)); do
        d=$(trading_day "$off") || continue
        cands+=("$d")
    done
    for ((i = 0; i < ${#cands[@]}; i += 25)); do
        urls=()
        for d in "${cands[@]:i:25}"; do urls+=("$base/$(remote_name "$d")"); done
        out=$(curl -s -I --http1.1 -m 30 -o /dev/null -w 'PROBE %{http_code} %{url_effective}\n' "${urls[@]}")
        best=$(printf '%s\n' "$out" | awk '/^PROBE 200 / { print $3; exit }' | sed 's|.*/S||; s|-v50.txt.gz||')
        [ -n "$best" ] && { date_of "S$best"; return 0; }
    done
    return 1
}

if [ -z "$day" ]; then
    day=$(resolve_day) || {
        echo "daily: no published day in the last $days days (checked back from $(date +%Y-%m-%d) against $base)." >&2
        echo "       that is what a missing day looks like: nothing was written, nothing was assumed." >&2
        exit 1
    }
fi
if [ -d "$day" ]; then
    store=$day
    date=$(date_of "$(basename "$store" | cut -d- -f2)")
elif name=$(remote_name "$day"); then
    store=$(store_of "$day")
    date=$day
else
    echo "daily: '$day' is neither a directory, a date, nor an S-name" >&2
    exit 2
fi
out=${report:-${LOBIQ_REPORTS:-$data/reports}/today-$date}
mkdir -p "$out"
log="$out/log.txt"
: >"$log"
say "day $date, store $store"
say "report $out"

if [ ! -d "$store" ]; then
    [ "$fetch" = 1 ] || { echo "daily: no store for $date and --no-fetch was given ($store)" >&2; exit 1; }
    need
    name=$(remote_name "$date") || { echo "daily: cannot name the remote file for $date" >&2; exit 2; }
    say "fetch $name (the server throttles one connection to ~220 KB/s; aria2c opens 16 when installed)"
    t0=$(date +%s)
    LOBIQ_DATA=$data LOBIQ_INGEST=$bin/ingest LOBIQ_CHECKPOINT=$bin/checkpoint \
        "$here/ingest_day.sh" "$name" >>"$log" 2>&1 || { echo "daily: fetch failed, see $log" >&2; exit 1; }
    say "fetch done in $(( $(date +%s) - t0 ))s"
fi

need
# A synthetic day must say so on its own page: `gen_day` writes one symbol, QRSIM, and `lobiq
# synthetic` marks the store when it creates it. A page showing these numbers as a market would be a
# lie, and the page is the artifact.
synthetic=0
[ -e "$store/.synthetic" ] && synthetic=1
if [ "$(wc -l <"$store/symbols.tsv" 2>/dev/null || echo 0)" -eq 1 ] && grep -q 'QRSIM' "$store/symbols.tsv" 2>/dev/null; then
    synthetic=1
fi
[ "$synthetic" = 1 ] && say "synthetic day (gen_day order flow), not a market: the page says so"
nsym=0 day_msgs=0 day_fail=0 day_rate=0 shortfall=unreported
csv="$out/summary.csv"
: >"$csv"
row() { printf '%s,%s,"%s"\n' "$1" "$2" "$3" >>"$csv"; }  # the message has commas; quote it
want() { [ -z "$only" ] || [[ $only == *",$1,"* ]]; }
step_t0=$(date +%s%N)
step_done() {  # name, then what to say about it
    local ms=$(( ($(date +%s%N) - step_t0) / 1000000 ))
    say "$1: $2 (${ms} ms)"
    row "$1" "$ms" "$2"
}

# 1. Replay every book of the day: the rate, and the invariant check that is the real result.
symbols=
if want replay; then
    step_t0=$(date +%s%N)
    THREADS=${THREADS:-$(nproc)} "$bin/book_replay" "$store" tick >"$out/replay.tsv" 2>>"$log"
    read -r nsym nmsg nfail < <(awk 'NR > 1 { m += $3; f += $(NF - 1); if ($2 != "-") n++ } END { print n + 0, m + 0, f + 0 }' "$out/replay.tsv")
    secs=$(awk -v t="$(( ($(date +%s%N) - step_t0) / 1000000000 ))" 'BEGIN { print (t > 0) ? t : 1 }')
    rate=$(awk -v m="$nmsg" -v s="$secs" 'BEGIN { printf "%.1f", m / s / 1e6 }')
    day_msgs=$nmsg day_fail=$nfail day_rate=$rate
    step_done replay "$nsym symbol$( [ "$nsym" = 1 ] || echo s), $nmsg messages at ${rate}M/s, $nfail invariant failures"
    # The 25 busiest symbols, by message count, for every step below that wants a symbol list.
    # book_replay's columns: locate, symbol, msgs, ...; a locate with no symbol in the day is skipped.
    symbols=$(awk 'NR > 1 && $2 != "-" { print $3 "\t" $2 }' "$out/replay.tsv" | sort -rn | head -25 | cut -f2 |
        paste -sd, -)
    say "top symbols: $symbols"
fi

# 2. Execution quality for the whole day, which is a per-symbol table.
if want bestex; then
    step_t0=$(date +%s%N)
    "$bin/itch_bestex" "$store" >"$out/bestex.tsv" 2>>"$log"
    step_done bestex "$(($(wc -l <"$out/bestex.tsv") - 1)) rows in $(basename "$out/bestex.tsv")"
fi

# 3. Surveillance: leads, not findings, but a day has to be looked at.
if want surveil; then
    step_t0=$(date +%s%N)
    "$bin/itch_surveil" "$store" >"$out/surveil.tsv" 2>>"$log"
    step_done surveil "$(($(wc -l <"$out/surveil.tsv") - 1)) rows in $(basename "$out/surveil.tsv")"
fi

# 4. Multi-level OFI on the busiest 25 symbols.
if want mlofi && needs_symbols mlofi; then
    step_t0=$(date +%s%N)
    "$bin/itch_mlofi" "$store" "$symbols" >"$out/mlofi.tsv" 2>>"$log" || say "mlofi: failed, see log"
    step_done mlofi "$(($(wc -l <"$out/mlofi.tsv" 2>/dev/null || echo 1) - 1)) rows in $(basename "$out/mlofi.tsv")"
fi

# 5. Three books, at a fixed moment of the session, from the nearest checkpoint. A book at one
#    instant is the cheapest check that the day replayed into something recognisable.
if want books && needs_symbols books; then
    step_t0=$(date +%s%N)
    : >"$out/books.txt"
    n=0
    for s in ${symbols//,/ }; do
        [ "$n" -ge 3 ] && break
        "$bin/itch_book" "$store" "$s" 12:00:00 >>"$out/books.txt" 2>>"$log" && n=$((n + 1))
    done
    step_done books "$n book$( [ "$n" = 1 ] || echo s) at 12:00:00 in books.txt"
fi

# 6. One parent order, worked through the day's own queues: the cost of participating.
if want exec && needs_symbols exec; then
    s=${symbols%%,*}
    step_t0=$(date +%s%N)
    "$bin/itch_backtest" "$store" "$s" twap qty=50000 max_position=50000 kill_loss=100000000000 \
        >"$out/exec.tsv" 2>>"$log" || say "exec: failed, see log"
    is=$(awk -F'\t' '$1 == "is_bps" { print $2 }' "$out/exec.tsv" | head -1)
    [ -z "$is" ] || shortfall="$is bp"
    step_done exec "twap qty=50000 on $s, implementation shortfall ${is:-unreported} bp"
fi

# 7. This day's gate row, off unless asked: a full day under cachegrind is not a few minutes.
if [ "$gate_row" = 1 ]; then
    step_t0=$(date +%s%N)
    instr=$(valgrind --tool=cachegrind --cache-sim=no --cachegrind-out-file=/dev/null \
        "$bin/ingest" "$out/ingest-store" < <("$bin/gen_day" 7 390 2>/dev/null) 2>&1 >/dev/null |
        grep -oE "I +refs: +[0-9,]+" | tr -dc '0-9' || true)
    rm -rf "$out/ingest-store"
    step_done gate_row "ingest ${instr:-?} instructions (the gate's own row, this machine)"
fi

say "done: $out (summary.csv, log.txt, one file per step)"
# The numbers, in one machine-readable place, written by the step that measured them. itch_today (and
# `lobiq today`) formats these; nothing downstream recomputes a rate from a process wall time.
{
    printf 'date\t%s\nstore\t%s\nsymbols\t%s\nmessages\t%s\nrate_mps\t%s\ncheck_fail\t%s\nshortfall\t%s\nsynthetic\t%s\n' \
        "$date" "$store" "$nsym" "$day_msgs" "$day_rate" "$day_fail" "$shortfall" "$synthetic"
} >"$out/day.tsv"
