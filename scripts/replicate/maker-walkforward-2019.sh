#!/usr/bin/env bash
# rebuilds: the imbalance-maker walk-forward on the 2019-10-18 test day, under three fee caps.
source "$(dirname "$0")/lib.sh"
need_doc
cmd=$(hdr command)
raw=$(hdr raw)
test=$(hdr test)
[ -n "$cmd" ] || fail "the result-header has no command: field"
[ -n "$raw" ] || fail "the result-header has no raw: field"
[ -n "$test" ] || fail "the result-header has no test: field"
say "header command: $cmd"
say "header raw: $raw"

case "$cmd" in
scripts/maker_walkforward.sh) ;;
*) fail "the header command is not scripts/maker_walkforward.sh: $cmd" ;;
esac
# The header command carries no environment, but the doc's test: field fixes the test day and the
# body fixes the symbol list; pass both so the command reproduces this doc and not the 2025 one.
test_day=$(day_from_date "$test")
syms=$(grep -oE 'Symbols: [A-Z, ]+' "$doc" | head -1 | sed 's/^Symbols: //; s/ *$//; s/, /,/g')
[ -n "$syms" ] || fail "the doc no longer names its symbol list"
say "doc test day: $test -> $test_day; symbols: $syms"
need_stores S120825 S120925 "$test_day"
need_build itch_backtest
[ "$dry" = 1 ] && { say "ready: $test_day and two train days"; exit 0; }

TEST="$test_day" SYMBOLS="$syms" bash -c "$cmd" >"$work/out.md" 2>"$work/err" || {
    tail -20 "$work/err" >&2
    fail "the header command exited non-zero"
}
compare_all_tables "$work/out.md" "maker walk-forward 2019"
