#!/usr/bin/env bash
# rebuilds: nothing: a historical book-variant comparison whose other variants were removed.
source "$(dirname "$0")/lib.sh"
need_doc
cmd=$(hdr command)
raw=$(hdr raw)
[ -n "$cmd" ] || fail "the result-header has no command: field"
[ -n "$raw" ] || fail "the result-header has no raw: field"
say "header command: $cmd"
say "header raw: $raw"

# The doc is labelled record-only for exactly this reason: the doc's own command: field says there
# is no command, and raw: says the data is not stored.
case "$cmd" in
none*) ;;
*) fail "the doc now claims a command, but this script has no way to rerun it; update the script: $cmd" ;;
esac
skip "record-only: the compared book variants were removed on 2026-10-09 (the doc's command: field says so, raw: is 'not stored'); only the tick book and the std::map reference remain, so the table cannot be rebuilt"
