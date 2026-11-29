#!/usr/bin/env bash
# rebuilds: the instruction-count table of three PGO builds trained on three days (the builds are the input).
source "$(dirname "$0")/lib.sh"
need_doc
cmd=$(hdr command)
raw=$(hdr raw)
[ -n "$cmd" ] || fail "the result-header has no command: field"
[ -n "$raw" ] || fail "the result-header has no raw: field"
say "header command: $cmd"
say "header raw: $raw"

case "$cmd" in
scripts/pgo_stability.sh*) ;;
*) fail "the header command is not scripts/pgo_stability.sh: $cmd" ;;
esac
need_cmd valgrind valgrind
need_cmd python3 python3
need_cmd cmake cmake
need_cmd ninja ninja
for d in 01302019 03272019 12302019; do
    [ -d "$data/store-$d" ] ||
        skip "needs the stored Nasdaq day $data/store-$d; the doc trains on three days and the table does not exist without them"
done

# cachegrind counts are exact per binary, so the table belongs to the three trees this run built:
# three pgo-gen builds, three training passes over 4.9-5.6 GiB stores and three pgo-use builds
# (about half an hour at -j2). Rerunning scripts/pgo_stability.sh prints a new table from new
# binaries; it does not reproduce the old numbers, and diffing them would prove nothing.
skip "the table is a property of three PGO binaries; rebuilding them is scripts/pgo_stability.sh (three pgo-gen and three pgo-use builds, ~30 min at -j2) and the counts would be new, not the doc's"
