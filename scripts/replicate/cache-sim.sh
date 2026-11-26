#!/usr/bin/env bash
# rebuilds: the cachegrind cache and branch tables for the three hot loops (per build, not silicon).
source "$(dirname "$0")/lib.sh"
need_doc
cmd=$(hdr command)
raw=$(hdr raw)
[ -n "$cmd" ] || fail "the result-header has no command: field"
[ -n "$raw" ] || fail "the result-header has no raw: field"
say "header command: $cmd"
say "header raw: $raw"

case "$cmd" in
scripts/cache_sim.sh*) ;;
*) fail "the header command is not scripts/cache_sim.sh: $cmd" ;;
esac
need_cmd valgrind valgrind
need_cmd python3 python3
need_build book_replay
need_build itch_backtest

# cachegrind's counts are deterministic per build, which is why the doc records the two builds it
# came from; at a different commit they are a different table. Name the builds rather than publish
# numbers from the checked-out tree as if they were the doc's.
builds=$(grep -oE 'commit [0-9a-f]{7,40}' "$doc" | awk '{print $2}' | sort -u | paste -sd, -)
skip "cache-sim.md's counters belong to the builds it records (${builds:-commits not named in the doc}) and valgrind $(valgrind --version 2>/dev/null | sed 's/^valgrind-//'); rebuilding them needs those trees and that cachegrind, not the checked-out $(git rev-parse --short HEAD 2>/dev/null || echo tree). scripts/cache_sim.sh --print would print a third table, not this one"
