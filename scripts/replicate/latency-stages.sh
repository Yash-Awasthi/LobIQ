#!/usr/bin/env bash
# rebuilds: the four-stage wall-clock histogram of one SPY backtest window, and its clock floor.
source "$(dirname "$0")/lib.sh"
need_doc
cmd=$(hdr command)
raw=$(hdr raw)
[ -n "$cmd" ] || fail "the result-header has no command: field"
[ -n "$raw" ] || fail "the result-header has no raw: field"
say "header command: $cmd"
say "header raw: ${raw%%;*}"

case "$cmd" in
itch_backtest\ *) ;;
*) fail "the header command is not itch_backtest: $cmd" ;;
esac
store=$(store_name_in "$cmd")
[ -n "$store" ] || fail "the header command names no store"
store="$data/$store"
[ -d "$store" ] || skip "needs the stored day $store (public Nasdaq sample day 01302019); set LOBIQ_DATA to a directory holding store-01302019"

# The table was written by the commit that last changed this doc. Its header commit predates the
# --stages flag, so a build of the header commit cannot print the table at all.
pinned=$(git log -1 --format='%h' -- "$doc" 2>/dev/null)
[ -n "$pinned" ] || fail "the doc has no commit in this clone"
say "building the table's own tree: commit $pinned"

# The counts are deterministic; the p50/p90/p99/max columns are wall clock on the machine named in
# the header, and the doc itself says the tail moves between runs on one host.
[ "$dry" = 1 ] && skip "the ns columns are one wall-clock run on this shared container; only the stage counts are machine-independent"
gb=$(build_commit "$pinned" itch_backtest) || exit $?

(
    cd "$work" || exit 1
    PATH="$gb/apps:$gb:/usr/local/bin:/usr/bin:/bin${PATH:+:$PATH}"
    export PATH
    bash -o pipefail -c "${cmd//\/build\/data/$data}"
) >"$work/out.txt" 2>"$work/stages.txt" || {
    tail -20 "$work/stages.txt" >&2
    fail "the header command exited non-zero"
}

# The quoted table lives in a fenced block after "Result of the command"; compare its counts, which
# do not depend on the machine, then the floor and the timing columns, which do.
awk '/^Result of the command/ { seen = 1; next } seen && /^```/ { if (inb) exit; inb = 1; next } inb' \
    "$doc" >"$work/doc-table.txt"
[ -s "$work/doc-table.txt" ] || fail "the doc no longer quotes the stage table in a fenced block"
awk '/^stage +count/ { f = 1 } f { print } f && /^at floor/ { exit }' \
    "$work/stages.txt" >"$work/run-table.txt"

for stage in 'parse+book' signal oms simvenue; do
    want=$(awk -v s="$stage" '$1 == s { print $2; exit }' "$work/doc-table.txt")
    got=$(awk -v s="$stage" '$1 == s { print $2; exit }' "$work/stages.txt")
    [ -n "$want" ] || fail "the doc's stage table has no row '$stage'"
    [ "$got" = "$want" ] || fail "stage $stage count: doc says $want, the run printed ${got:-nothing}"
    say "stage $stage: $got samples, as the doc says"
done

want_floor=$(sed -n 's/.*clock floor.*p50 \([0-9]*\) ns.*/\1/p' "$work/doc-table.txt")
got_floor=$(sed -n 's/.*clock floor.*p50 \([0-9]*\) ns.*/\1/p' "$work/stages.txt")
[ -n "$want_floor" ] && [ -n "$got_floor" ] || fail "no clock floor p50 in the doc or the run"
say "clock floor p50: doc $want_floor ns, this host $got_floor ns"
if [ "$want_floor" = "$got_floor" ] &&
    diff -q <(norm <"$work/doc-table.txt") <(norm <"$work/run-table.txt") >/dev/null; then
    say "the stage table matches the doc"
    exit 0
fi
want_p50=$(awk '$1 == "parse+book" { print $3; exit }' "$work/doc-table.txt")
got_p50=$(awk '$1 == "parse+book" { print $3; exit }' "$work/stages.txt")
skip "the stage counts match a build of $pinned, but the p50/p90/p99/max columns are one wall-clock run on this shared container: parse+book p50 is ${got_p50:-?} ns here against ${want_p50:-?} ns in the doc (clock floors $got_floor / $want_floor ns), and the doc records no tolerance"
