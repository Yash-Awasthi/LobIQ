#!/usr/bin/env bash
# rebuilds: the multi-level OFI, Markov and LOB-Bench realism tables for the five stored Nasdaq days.
source "$(dirname "$0")/lib.sh"
need_doc
cmd=$(hdr command)
raw=$(hdr raw)
[ -n "$cmd" ] || fail "the result-header has no command: field"
[ -n "$raw" ] || fail "the result-header has no raw: field"
say "header command: $cmd"
say "header raw: $raw"

case "$cmd" in
scripts/book_models.sh) ;;
*) fail "the header command is not scripts/book_models.sh: $cmd" ;;
esac
need_stores S101819 S120925 S121025 S121125 S121225
for t in itch_mlofi itch_markov itch_realism; do need_build "$t"; done
[ "$dry" = 1 ] && { say "ready: five stored days"; exit 0; }

bash -c "$cmd" >"$work/out.md" 2>"$work/err" || {
    tail -20 "$work/err" >&2
    fail "the header command exited non-zero"
}
compare_all_tables "$work/out.md" "book models"
