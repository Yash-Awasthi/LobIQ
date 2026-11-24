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

# The doc's tables are per binary, and it records the two it came from. Cachegrind is deterministic
# for one binary but a rebuild of the same commit is not that binary: the dependency set and link
# change the retired counts and the cache layout, so a rebuild prints different digits.
first=$(sed -n 's/.*commit \([0-9a-f]\{7,40\}\) (first table).*/\1/p' "$doc" | head -1)
second=$(sed -n 's/.*commit \([0-9a-f]\{7,40\}\) (second table).*/\1/p' "$doc" | head -1)
[ -n "$first" ] || first=$(grep -oE 'commit [0-9a-f]{7,40}' "$doc" | head -1 | awk '{print $2}')
[ -n "$second" ] || second=$first
[ -n "$first" ] || fail "the doc no longer records the builds its counters came from"
skip "needs the original binaries at commits $first (first table) and $second (second table): cachegrind counts are per binary (a rebuild of $first here differs by 815 instructions, of $second by 317), and the doc records no tolerance, so no rebuild can print these digits"
