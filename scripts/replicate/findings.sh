#!/usr/bin/env bash
# rebuilds: the ledger table, and re-runs every row whose data is the synthetic seed-7 day.
source "$(dirname "$0")/lib.sh"
need_doc
cmd=$(hdr command)
raw=$(hdr raw)
[ -n "$cmd" ] || fail "the result-header has no command: field"
[ -n "$raw" ] || fail "the result-header has no raw: field"
say "header command: $cmd"
say "header raw: $raw"

case "$cmd" in
scripts/findings.sh*) ;;
*) fail "the header command is not scripts/findings.sh: $cmd" ;;
esac
[ -f "$raw" ] || fail "the ledger $raw named by raw: is missing"
[ "$raw" = docs/results/findings.tsv ] || fail "raw: no longer names the ledger this script reads: $raw"
for t in gen_day ingest book_replay itch_latency itch_bestex itch_surveil itch_mlofi; do
    need_build "$t"
done
[ "$dry" = 1 ] && { say "ready: synthetic store under $data"; exit 0; }

seed=$(hdr seed)
[ -n "$seed" ] && [ "$seed" != none ] || fail "the header must carry the seed the ledger names"
minutes=$(grep -oE 'gen_day" [0-9]+ [0-9]+' scripts/findings.sh | awk '{print $3}' | head -1)
[ -n "$minutes" ] || fail "scripts/findings.sh no longer says how many minutes of synthetic day it builds"
store=$(synthetic_store "$seed" "$minutes")
say "synthetic store: $store (gen_day $seed $minutes)"

LOBIQ_BIN="$build/apps" LOBIQ_STORE="$store" bash scripts/findings.sh --check >"$work/check.log" 2>&1 || {
    cat "$work/check.log" >&2
    fail "a ledger row stopped reproducing"
}
grep -q '^findings: .* 0 failed' "$work/check.log" || {
    cat "$work/check.log" >&2
    fail "findings.sh --check did not report zero failures"
}
say "$(tail -1 "$work/check.log")"

# The table in the doc is what findings.sh renders from the ledger.
bash scripts/findings.sh --print >"$work/table.md" || fail "findings.sh --print failed"
compare_block 1 "$work/table.md" 1 "ledger table"
