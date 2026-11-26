#!/usr/bin/env bash
# rebuilds: the Rule 605-style execution-quality tables for the whole Nasdaq tape of 2025-12-10.
source "$(dirname "$0")/lib.sh"
need_doc
cmd=$(hdr command)
raw=$(hdr raw)
[ -n "$cmd" ] || fail "the result-header has no command: field"
[ -n "$raw" ] || fail "the result-header has no raw: field"
say "header command: $cmd"
say "header raw: $raw"

case "$cmd" in
lobiq\ bestex\ *) ;;
*) fail "the header command is not lobiq bestex: $cmd" ;;
esac
store=$(store_name_in "$raw")
[ -n "$store" ] || fail "raw: names no store"
store="$data/$store"
[ -d "$store" ] ||
    skip "needs $store, the 847M-message full Nasdaq tape of 2025-12-10 (store-S121025-v50, not in the repository); set LOBIQ_DATA to a directory holding it"
need_build itch_bestex
[ "$dry" = 1 ] && { say "ready: $store, itch_bestex"; exit 0; }

run_doc_command "$work/out.md" "$work/err"
compare_all_tables "$work/out.md" "execution quality"
