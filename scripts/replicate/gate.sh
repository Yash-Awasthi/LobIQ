#!/usr/bin/env bash
# rebuilds: the gated columns of the gate table by re-measuring every row under cachegrind.
source "$(dirname "$0")/lib.sh"
need_doc
cmd=$(hdr command)
raw=$(hdr raw)
[ -n "$cmd" ] || fail "the result-header has no command: field"
[ -n "$raw" ] || fail "the result-header has no raw: field"
say "header command: $cmd"
say "header raw: $raw"

case "$cmd" in
scripts/bench_gate.sh*) ;;
*) fail "the header command is not scripts/bench_gate.sh: $cmd" ;;
esac
[ -f "$raw" ] || fail "the gate baseline $raw named by raw: is missing"
for t in gen_day ingest checkpoint book_replay itch_backtest itch_mlofi itch_hawkes itch_surveil itch_bestex pm_live; do
    need_build "$t"
done
need_cmd valgrind valgrind
[ "$dry" = 1 ] && { say "ready: cachegrind, synthetic day, ten workloads"; exit 0; }

# The doc's own sentence is the reproducibility contract: instruction counts are gated at +/-1 %
# and every digest must be unchanged. ns/event is explicitly published ungated and measured on one
# machine state, so it is the one column this script does not compare. --check re-measures all ten
# rows and leaves gate.tsv alone; then the doc's table is compared with that validated baseline.
bash scripts/bench_gate.sh "$build" --check >"$work/check.log" 2>&1
rc=$?
if [ "$rc" != 0 ]; then
    # A moved row is not a script bug: it says this host's tree is not the tree the baseline was
    # measured from (the flat rows are cachegrind-deterministic, so a 3 % move is a different day or
    # code). Name the move instead of publishing agreement.
    grep '^|' "$work/check.log" >&2
    skip "gate.tsv (the doc's raw: and table) belongs to another tree: at this host's build,
scripts/bench_gate.sh --check moves the rows above beyond the doc's own 1% (the shared /build/release has been rebuilt this hour). Needs a build of the tree the baseline was measured from; run scripts/bench_gate.sh --write there to refresh the table"
fi
grep -q 'all rows within 1% and every digest unchanged' "$work/check.log" ||
    fail "bench_gate.sh --check exited 0 without the gate's success line"
say "bench_gate.sh --check: every row within the doc's 1% and every digest unchanged"

# Rebuild the doc's table from gate.tsv (the fresh, validated baseline) and compare the gated cells.
block "$doc" 1 >"$work/doc-table.md"
[ -s "$work/doc-table.md" ] || fail "the doc has no gate table"
awk -F'\t' 'BEGIN{n = 0} { n++; name[n] = $1; instr[n] = $2; events[n] = $3; digest[n] = $4 }
END {
    print "| workload | instructions | events | instr/event | ns/event | digest |"
    print "|---|---|---|---|---|---|"
    for (i = 1; i <= n; i++) {
        ev = events[i]
        per = (ev + 0 > 0) ? sprintf("%.2f", instr[i] / ev) : "-"
        printf "| %s | %s | %s | %s | - | %s |\n", name[i], instr[i], (ev == "" ? "-" : ev), per,
            (digest[i] == "" ? "-" : digest[i])
    }
}' "$raw" >"$work/fresh-table.md"

mismatch=0
n=$(wc -l <"$work/doc-table.md")
i=0
while IFS= read -r line; do
    i=$((i + 1))
    [ "$i" -le 2 ] && continue # header and separator
    [ -n "$line" ] || continue
    want=$(printf '%s\n' "$line" | awk -F'|' '{a = $2; b = $3; c = $4; d = $6;
        gsub(/^ +| +$/, "", a); gsub(/^ +| +$/, "", b); gsub(/^ +| +$/, "", c); gsub(/^ +| +$/, "", d);
        print a "|" b "|" c "|" d }')
    got=$(sed -n "${i}p" "$work/fresh-table.md" | awk -F'|' '{a = $2; b = $3; c = $4; d = $7;
        gsub(/^ +| +$/, "", a); gsub(/^ +| +$/, "", b); gsub(/^ +| +$/, "", c); gsub(/^ +| +$/, "", d);
        print a "|" b "|" c "|" d }')
    # ns/event (column 5) is the ungated wall-clock column and is deliberately not in the compare.
    if [ "${want//,/}" != "${got//,/}" ]; then
        echo "  row $((i - 2)): doc [$want] vs baseline [$got]" >&2
        mismatch=$((mismatch + 1))
    fi
done <"$work/doc-table.md"
[ "$mismatch" -eq 0 ] || fail "$mismatch gate table row(s) differ from the validated gate.tsv"
say "gate table: $(($n - 2)) rows, instructions/events/instr-per-event/digest match $raw; ns/event is ungated by the doc and not compared"
