#!/usr/bin/env bash
# Two independent books, one tape: every symbol, every number.
#
#   scripts/diff_books.sh STORE [--sample N] [--top N]
#
#   STORE        a store written by `ingest` (per-locate .idx + chunks)
#   --sample N   replay only the first N symbols (for a fast check while iterating)
#   --top N      how many differing rows to print (default 8)
#
# `book_replay` already carries both implementations: a std::map/std::list reference written to be
# obviously correct, and the tick book the tools actually use. Its own tests compare them on random
# message streams; this compares them on a whole day, symbol by symbol, which is a different claim —
# real days contain the long-tail cases a generator does not think of (a delete for a ref that was
# already erased, a level that empties and refills between two messages, the 65,535th distinct price).
#
# Every column is compared, not only the BBO hash: a hash agrees while `hidden` or `crossed` could
# disagree, and the first question after a mismatch is always "which field".
#
# The weekly CI job runs this over every symbol of one stored day (scripts/ingest_day.sh fetches it).
# Locally it runs on the synthetic day and on whatever store happens to be present, which is enough to
# keep the script honest between those runs.
set -uo pipefail
cd "$(dirname "$0")/.."
store=${1:?usage: scripts/diff_books.sh STORE [--sample N] [--top N]}
shift
sample=0
top=8
while [ $# -gt 0 ]; do
    case "$1" in
    --sample) sample=${2:?--sample needs a number}; shift ;;
    --top) top=${2:?--top needs a number}; shift ;;
    -h | --help) sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "diff_books: unknown argument $1" >&2; exit 2 ;;
    esac
    shift
done
bin=${LOBIQ_BIN:-build/release/apps}
replay=$bin/book_replay
[ -x "$replay" ] || { echo "diff_books: no $replay (build it with the release preset)" >&2; exit 2; }
[ -d "$store" ] || { echo "diff_books: no store at $store" >&2; exit 2; }

locates=()
while IFS= read -r f; do locates+=("$(basename "$f" .idx)"); done < <(ls "$store"/*.idx | sort -V)
[ "${#locates[@]}" -gt 0 ] || { echo "diff_books: no .idx files in $store" >&2; exit 2; }
if [ "$sample" -gt 0 ] && [ "$sample" -lt "${#locates[@]}" ]; then
    locates=("${locates[@]:0:$sample}")
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export CHECK_EVERY=${CHECK_EVERY:-1000}
echo "diff_books: $((${#locates[@]})) symbol(s) from $store, CHECK_EVERY=$CHECK_EVERY"

# The tools take the locate list on the command line, in one go; the column order is the header the
# tool prints, so it is parsed rather than assumed.
"$replay" "$store" map "${locates[@]}" >"$tmp/map.txt" 2>"$tmp/map.err" || {
    echo "diff_books: book_replay map exited non-zero" >&2
    tail -3 "$tmp/map.err" >&2
    exit 1
}
"$replay" "$store" tick "${locates[@]}" >"$tmp/tick.txt" 2>"$tmp/tick.err" || {
    echo "diff_books: book_replay tick exited non-zero" >&2
    tail -3 "$tmp/tick.err" >&2
    exit 1
}

python3 - "$tmp/map.txt" "$tmp/tick.txt" "$top" <<'PY'
import sys

def rows(path):
    out = {}
    header = None
    for line in open(path, encoding="utf-8"):
        parts = line.split()
        if not parts:
            continue
        if parts[0] == "locate":
            header = parts
            continue
        out[parts[0]] = dict(zip(header, parts))
    return header, out

h1, a = rows(sys.argv[1])
h2, b = rows(sys.argv[2])
top = int(sys.argv[3])
if h1 != h2:
    print(f"  the two runs printed different columns: {h1} against {h2}")
    raise SystemExit(1)
bad = 0
shown = 0
for loc in sorted(a, key=int):
    if loc not in b:
        print(f"  locate {loc}: present in map, missing in tick")
        bad += 1
        continue
    diffs = [c for c in h1 if a[loc][c] != b[loc][c]]
    if diffs:
        bad += 1
        if shown < top:
            shown += 1
            sym = a[loc].get("symbol", "?")
            print(f"  locate {loc} ({sym}):")
            for c in diffs:
                print(f"    {c:14s} map {a[loc][c]:>20s}  tick {b[loc][c]:>20s}")
extra = set(b) - set(a)
for loc in sorted(extra):
    print(f"  locate {loc}: present in tick, missing in map")
    bad += 1
cols = len(h1) - 1
print(f"  {len(a)} symbols x {cols} fields = {len(a) * cols} comparisons, {bad} row(s) differ")
raise SystemExit(1 if bad else 0)
PY
rc=$?
if [ "$rc" = 0 ]; then echo "diff_books: the two books agree on every symbol"; else echo "diff_books: the books disagree" >&2; fi
exit "$rc"
