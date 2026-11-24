#!/usr/bin/env bash
# rebuilds: the microstructure tables fitted on two train days and scored on four test days.
source "$(dirname "$0")/lib.sh"
need_doc
cmd=$(hdr command)
raw=$(hdr raw)
[ -n "$cmd" ] || fail "the result-header has no command: field"
[ -n "$raw" ] || fail "the result-header has no raw: field"
say "header command: $cmd"
say "header raw: $raw"

case "$cmd" in
scripts/study.sh) ;;
*) fail "the header command is not scripts/study.sh: $cmd" ;;
esac
need_stores S120825 S120925 S121025 S121125 S121225 S061226
need_build itch_study
[ "$dry" = 1 ] && { say "ready: two train and four test days"; exit 0; }

bash -c "$cmd" >"$work/out.md" 2>"$work/err" || {
    tail -20 "$work/err" >&2
    fail "the header command exited non-zero"
}
compare_all_tables "$work/out.md" "microstructure"
