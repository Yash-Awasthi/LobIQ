#!/usr/bin/env bash
# rebuilds: the maker and execution latency ladders on the first 2,000,000 records of SPY, 2019-01-30.
source "$(dirname "$0")/lib.sh"
need_doc
cmd=$(hdr command)
raw=$(hdr raw)
[ -n "$cmd" ] || fail "the result-header has no command: field"
[ -n "$raw" ] || fail "the result-header has no raw: field"
say "header command: $cmd"
say "header raw: ${raw%%;*}"

case "$cmd" in
itch_latency\ *) ;;
*) fail "the header command is not ich_latency: $cmd" ;;
esac
store=$(store_name_in "$cmd")
[ -n "$store" ] || fail "the header command names no store"
store="$data/$store"
[ -d "$store" ] || skip "needs the stored day $store (public Nasdaq sample day 01302019); set LOBIQ_DATA to a directory holding store-01302019"
need_build itch_latency
[ "$dry" = 1 ] && { say "ready: $store, itch_latency"; exit 0; }

points=$(printf '%s\n' "$cmd" | sed -n 's/.*--points \([^ ]*\).*/\1/p')
bound=$(printf '%s\n' "$cmd" | sed -n 's/.*--max-messages \([^ ]*\).*/\1/p')
[ -n "$points" ] && [ -n "$bound" ] || fail "the header command has no --points/--max-messages: $cmd"

# Maker arm: the header command verbatim (paths rewritten, --report DIR moved into the temp dir).
run_doc_command "$work/maker.tsv" "$work/maker.err"
head -1 "$work/maker.tsv" | grep -q '^one_way_us' ||
    fail "the maker run printed no one_way_us TSV: $(head -3 "$work/maker.tsv")"

# Taker arm: the doc states it in prose rather than in the command, so read it from the doc.
qty=$(sed -n 's/.*for \([0-9][0-9,]*\) shares.*/\1/p' "$doc" | head -1 | tr -d ,)
params=$(tr -d '\r' <"$doc" | tr '\n' ' ' | grep -oE 'max_position=[0-9]+ kill_loss=[0-9]+' | head -1)
[ -n "$qty" ] || fail "the doc no longer names the execution arm's share count"
[ -n "$params" ] || fail "the doc no longer names the execution arm's max_position/kill_loss"
say "execution arm from the doc: twap qty=$qty $params"
(
    cd "$work" || exit 1
    "$build/apps/itch_latency" "$store" SPY twap --points "$points" --max-messages "$bound" \
        "qty=$qty" $params
) >"$work/taker.tsv" 2>"$work/taker.err" || {
    tail -20 "$work/taker.err" >&2
    fail "the execution-arm run exited non-zero"
}
head -1 "$work/taker.tsv" | grep -q '^one_way_us' ||
    fail "the execution-arm run printed no one_way_us TSV"

render_tsv_table 1 "$work/maker.tsv" "$work/maker.md"
render_tsv_table 2 "$work/taker.tsv" "$work/taker.md"
{ cat "$work/maker.md"; printf '\n'; cat "$work/taker.md"; } >"$work/rebuilt.md"
compare_block 1 "$work/rebuilt.md" 1 "maker ladder"
compare_block 2 "$work/rebuilt.md" 2 "execution ladder"
say "both ladders rebuilt from $store"
