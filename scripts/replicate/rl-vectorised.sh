#!/usr/bin/env bash
# rebuilds: the day/seed table and trajectory digest of two fixture workers, then measures the
# wall-clock batch the doc publishes from its Windows host.
source "$(dirname "$0")/lib.sh"
need_doc
cmd=$(hdr command)
raw=$(hdr raw)
[ -n "$cmd" ] || fail "the result-header has no command: field"
[ -n "$raw" ] || fail "the result-header has no raw: field"
say "header command: $cmd"
say "header raw: ${raw%%;*}"

case "$cmd" in
*rl/test_vec.py*) ;;
*) fail "the header command no longer runs rl/test_vec.py: $cmd" ;;
esac
for f in rl/test_vec.py rl/vec_env.py rl/fixture_itch_backtest.py; do
    [ -f "$f" ] || skip "needs $f; the doc's command runs it and it is not in this clone"
done
need_cmd python3 python3
[ "$dry" = 1 ] && { say "ready: python3 and the three rl files"; exit 0; }

# The day/seed table and the digest are deterministic: the fixture engine reads no market, so the
# same seeds drive the same trajectories. Rebuild the table with the same RandomPolicy the doc used.
python3 - "$root" >"$work/records.txt" <<'PY'
import os
import sys
import tempfile

root = sys.argv[1]
sys.path.insert(0, os.path.join(root, "rl"))
import test_vec as t
from fixture_itch_backtest import install

with tempfile.TemporaryDirectory() as tmp:
    days = t.fixture_days(tmp)
    bindir = os.path.join(tmp, "bin")
    os.makedirs(bindir)
    install(bindir)
    traj, records, _ = t.drive_vec(days, [7, 8], bindir)
    print("| worker | day | seed | steps | fills | total USD |")
    print("|---|---|---|---|---|---|")
    for r in records:
        print(f"| {r['worker']} | {r['day']} | {r['seed']} | {r['steps']} | {r['fills']} | {r['total_usd']:.4f} |")
    print("digest", t.digest(traj))
PY
sed '$d' "$work/records.txt" >"$work/table.md"
got_digest=$(tail -1 "$work/records.txt" | awk '{ print $2 }')
want_digest=$(grep -oE '[0-9a-f]{64}' "$doc" | head -1)
[ -n "$want_digest" ] || fail "the doc no longer quotes the trajectory digest"
[ "$got_digest" = "$want_digest" ] || fail "trajectory digest: doc says $want_digest, the rebuild gave $got_digest"
compare_block 1 "$work/table.md" 1 "day/seed"
say "trajectory digest: $got_digest"

out=$(python3 rl/test_vec.py 2>&1) || {
    printf '%s\n' "$out" >&2
    fail "rl/test_vec.py exited non-zero"
}
printf '%s\n' "$out" | grep -q "$want_digest" ||
    fail "rl/test_vec.py no longer reports the doc's digest $want_digest"
say "rl/test_vec.py passes and reports the doc's digest"

# The wall clock is best-of-five on the doc's Windows host; the same code in this container is a
# different scheduler. Measure one batch so the skip names the actual gap, not a guessed one.
mkdir -p "$work/days/store-day-a" "$work/days/store-day-b" "$work/bin"
python3 - "$root" "$work/bin" <<'PY'
import os
import sys

root, bindir = sys.argv[1], sys.argv[2]
sys.path.insert(0, os.path.join(root, "rl"))
from fixture_itch_backtest import install
install(bindir)
PY
python3 rl/vec_env.py --day "$work/days/store-day-a" --day "$work/days/store-day-b" \
    --workers 2 --seed 7 --episodes 20 --bin "$work/bin" \
    >"$work/timing.jsonl" 2>"$work/timing.txt" || {
    tail -5 "$work/timing.txt" >&2
    fail "the wall-clock batch exited non-zero"
}
got=$(sed -n 's/^vec: .* parallel, \([0-9.]*\) s$/\1/p' "$work/timing.txt")
want_best=$(awk -F'|' '$2 ~ /^ *2 *$/ && $4 ~ /parallel/ { v = $5; gsub(/[^0-9.]/, "", v); print v; exit }' "$doc")
[ -n "$got" ] || fail "the wall-clock batch printed no elapsed time"
say "2 workers, 20 episodes parallel: $got s (doc best $want_best s)"
skip "the day/seed table and digest $want_digest reproduce, but the wall clock table is best-of-five on the doc's Windows host: this container's 2-worker parallel run is $got s against the doc's ${want_best:-?} s best, and the doc records no tolerance"
