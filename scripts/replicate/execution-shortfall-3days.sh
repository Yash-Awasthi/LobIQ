#!/usr/bin/env bash
# rebuilds: the drift and shortfall tables for one TWAP sale on the three public 2019 sample days.
source "$(dirname "$0")/lib.sh"
need_doc
cmd=$(hdr command)
raw=$(hdr raw)
[ -n "$cmd" ] || fail "the result-header has no command: field"
[ -n "$raw" ] || fail "the result-header has no raw: field"
say "header command: $cmd"
say "header raw: $raw"

case "$cmd" in
itch_latency\ *) ;;
*) fail "the header command does not start with itch_latency: $cmd" ;;
esac
case "$cmd" in
*" drift from itch_book "*) ;;
*) fail "the header command no longer names the itch_book drift reads" ;;
esac

# The days are the three stores named in the doc's own command block, not a list copied into this
# script. The two itch_book endpoints per day are quoted there as well.
grep -oE 'store-[0-9]{8} SPY [0-9]{2}:[0-9]{2}:[0-9]{2}' "$doc" |
    awk '{ d = $1; sub(/^store-/, "", d); if (!(d in open)) open[d] = $3; else end[d] = $3 }
         END { for (d in open) print d, open[d], end[d] }' | sort >"$work/times.txt"
[ -s "$work/times.txt" ] || fail "the doc no longer quotes the itch_book endpoints"
while read -r day open_t end_t; do
    [ -n "$open_t" ] && [ -n "$end_t" ] || fail "the doc quotes only one endpoint for $day"
    [ -d "$data/store-$day" ] ||
        skip "needs the stored day $data/store-$day (public Nasdaq sample day $day); set LOBIQ_DATA to a directory holding it"
done <"$work/times.txt"
need_build itch_latency
need_build itch_book
[ "$dry" = 1 ] && { say "ready: $(wc -l <"$work/times.txt") stored days"; exit 0; }

# The one arm, verbatim from the doc's command: everything before "; drift" is the itch_latency run.
lat_cmd=${cmd%%;*}
book_mid() { # day, time
    "$build/apps/itch_book" "$data/store-$1" SPY "$2" 1 --no-checkpoint 2>"$work/book-$1-$2.err" |
        awk '$1 == "ask" { a = $2 } $1 == "bid" { b = $2 }
             END { if (a == "" || b == "") exit 1; printf "%.4f\n", (a + b) / 2 }'
}

printf '| day | mid at 09:30 | mid at window end | drift bp | drift sign |\n' >"$work/drift.md"
printf '|---|---|---|---|---|\n' >>"$work/drift.md"
printf '| day | drift sign | drift bp | IS bp (`is_bps`) | participation %% | fills | total USD |\n' >"$work/result.md"
printf '|---|---|---|---|---|---|---|\n' >>"$work/result.md"
while read -r day open_t end_t; do
    mid_open=$(book_mid "$day" "$open_t") || fail "itch_book failed at $day $open_t"
    mid_end=$(book_mid "$day" "$end_t") || fail "itch_book failed at $day $end_t"
    drift=$(awk -v a="$mid_open" -v b="$mid_end" 'BEGIN { printf "%+.2f", (b - a) / a * 10000 }')
    sign=$(awk -v v="$drift" 'BEGIN { print (v + 0 < 0) ? "down" : "up" }')
    printf '| %s-%s-%s (%s) | %s | %s | %s | %s |\n' \
        "${day:4:4}" "${day:0:2}" "${day:2:2}" "$day" "$mid_open" "$mid_end" "$drift" "$sign" >>"$work/drift.md"

    run=${lat_cmd//\/build\/data\/store-<day>/$data/store-$day}
    ( cd "$work" && PATH="$build/apps:$build:/usr/local/bin:/usr/bin:/bin${PATH:+:$PATH}" \
        bash -o pipefail -c "$run" ) >"$work/lat-$day.txt" 2>"$work/lat-$day.err" ||
        fail "itch_latency failed on $day: $(tail -2 "$work/lat-$day.err" | tr '\n' ' ')"
    row=$(awk -F'\t' '
        $1 == "one_way_us" { for (i = 1; i <= NF; i++) col[$i] = i; hdr = 1; next }
        hdr && $1 == "0" { print $(col["total_usd"]), $(col["fills"]), $(col["is_bps"]), $(col["participation_pct"]); exit }
    ' "$work/lat-$day.txt")
    read -r total fills is_bps participation <<<"$row"
    [ -n "$total" ] || fail "itch_latency printed no zero-latency row on $day"
    printf '| %s-%s-%s | %s | %s | %s | %s | %s | %s |\n' \
        "${day:4:4}" "${day:0:2}" "${day:2:2}" "$sign" "$drift" \
        "$(awk -v v="$is_bps" 'BEGIN { printf "%+.3f", v }')" \
        "$(awk -v v="$participation" 'BEGIN { printf "%.3f", v }')" \
        "$fills" "$(awk -v v="$total" 'BEGIN { printf "%+.2f", v }')" >>"$work/result.md"
done <"$work/times.txt"

{ cat "$work/drift.md"; echo; cat "$work/result.md"; } >"$work/out.md"
compare_block 1 "$work/out.md" 1 "drift"
compare_block 2 "$work/out.md" 2 "shortfall"
