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
need_build itch_backtest

cpu=$(awk -F: 'tolower($1) ~ /model name/ { sub(/^ +/, "", $2); print $2; exit }' /proc/cpuinfo 2>/dev/null)
# The counts are deterministic; the p50/p90/p99/max columns are wall clock on the machine named in
# the header, and the doc itself says the tail moves between runs on one host. Ask that machine.
[ "$dry" = 1 ] && skip "the ns columns are wall clock on the 20-core container with the 28 ns clock floor recorded in the doc; this host is '${cpu:-unknown}'. Only the stage counts are machine-independent"

(
    cd "$work" || exit 1
    PATH="$build/apps:$build:/usr/local/bin:/usr/bin:/bin${PATH:+:$PATH}"
    export PATH
    bash -o pipefail -c "${cmd//\/build\/data/$data}"
) >"$work/out.txt" 2>"$work/stages.txt" || {
    tail -20 "$work/stages.txt" >&2
    fail "the header command exited non-zero"
}

# The quoted table lives in a fenced block after "Result of the command"; compare its counts, which
# do not depend on the machine, then the floor, which does.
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
skip "the stage counts match but the timing columns cannot: the doc was measured with a ${want_floor} ns clock floor, this host measures ${got_floor} ns (${cpu:-unknown}). The p50/p90/p99/max columns are properties of that box, not of the code"
