#!/usr/bin/env bash
# rebuilds: the microstructure tables fitted on two 2025 days and scored on the 2019-10-18 day.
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
scripts/study.sh) ;;
*) fail "the header command is not scripts/study.sh: $cmd" ;;
esac
# The header command is the study script; the doc's test: field is what makes this the 2019 run.
test_day=$(day_from_date "$test")
say "doc test day: $test -> $test_day"
need_stores S120825 S120925 "$test_day"
need_build itch_study
[ "$dry" = 1 ] && { say "ready: $test_day and two train days"; exit 0; }

TEST="$test_day" bash -c "$cmd" >"$work/out.md" 2>"$work/err" || {
    tail -20 "$work/err" >&2
    fail "the header command exited non-zero"
}
compare_all_tables "$work/out.md" "microstructure 2019"
