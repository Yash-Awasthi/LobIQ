#!/usr/bin/env bash
# The ten largest headers in each layer, ranked by what they cost rather than by line count alone.
#
#   scripts/header_sizes.sh [--write "note"] [--check] [--top N]
#
# A header costs its own parse time in every translation unit that includes it, so the number that
# matters is lines × includers. Line count alone ranks a 700-line header nobody includes above a 200-line
# header thirty units pull in; the two together say which file a split would actually pay for. The
# includer count comes from ninja's own dependency database (`ninja -t deps`), so it is the build's
# answer and not a grep of `#include` lines.
#
# This is the list the plan asks for; the split is separate work and is judged by `scripts/tu_time.sh`
# before and after.
set -uo pipefail
cd "$(dirname "$0")/.."
mode=--measure
top=10
note=""
while [ $# -gt 0 ]; do
    case "$1" in
    --write) mode=--write; note=${2:?--write needs a note, and the note is the point}; shift ;;
    --check) mode=--check ;;
    --top) top=${2:?--top needs a number}; shift ;;
    -h | --help) sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "header_sizes: unknown argument $1" >&2; exit 2 ;;
    esac
    shift
done
record=docs/results/header-sizes.tsv
build=build/release

if [ "$mode" = --check ]; then
    [ -f "$record" ] || { echo "header_sizes: no $record; run with --write once" >&2; exit 2; }
    recorded_on=$(grep -v '^#' "$record" | head -1 | cut -f1)
    if [ "$recorded_on" \< "$(date -u -d '-180 days' +%F 2>/dev/null || date -u -v-180d +%F)" ]; then
        echo "header_sizes: the record is from $recorded_on, more than 180 days ago" >&2
        exit 1
    fi
    echo "header_sizes: $(grep -vc '^#' "$record") row(s) recorded on $recorded_on"
    exit 0
fi

[ -f "$build/build.ninja" ] || { echo "header_sizes: no build in $build; configure and build first" >&2; exit 2; }
ninja -C "$build" -t deps >/tmp/header_sizes-deps.txt 2>/dev/null || {
    echo "header_sizes: ninja -t deps failed" >&2
    exit 2
}

python3 - "$top" <<'PY' >/tmp/header_sizes-rows.txt
import collections, os, sys

top = int(sys.argv[1])
LAYERS = ("src/backtest", "src/exec", "src/pm")
# target -> its source file, so two objects built from the same source (five test binaries used to be
# one) cannot be counted twice for the same header.
includers = collections.defaultdict(set)
target = None
for line in open("/tmp/header_sizes-deps.txt"):
    if line and not line.startswith(" "):
        target = line.split(":")[0]
    elif target:
        dep = line.split()[0] if line.split() else ""
        # ninja records absolute paths; strip the source root so the key matches the walk below.
        marker = "/src/"
        if marker in dep:
            dep = dep.split(marker, 1)[1]
        if dep.startswith("src/"):
            includers[dep].add(target)

rows = []
for layer in LAYERS:
    for name in sorted(os.listdir(layer)):
        if not name.endswith(".hpp"):
            continue
        path = os.path.join(layer, name)
        lines = sum(1 for _ in open(path, encoding="utf-8", errors="replace"))
        users = len(includers.get(path, ()))
        rows.append((layer, path, lines, users, lines * users))

for layer in LAYERS:
    group = sorted((r for r in rows if r[0] == layer), key=lambda r: -r[4])[:top]
    print(f"# {layer}: {len(group)} largest by lines × includers")
    for _, path, lines, users, cost in group:
        print(f"{layer}\t{path}\t{lines}\t{users}\t{cost}")
PY

sed -n '/^# /p' /tmp/header_sizes-rows.txt
awk -F'\t' '!/^#/ {printf "  %-34s %5s lines %3s TU  %7s\n", $2, $3, $4, $5}' /tmp/header_sizes-rows.txt | head -20

if [ "$mode" = --write ]; then
    {
        printf '# Header sizes per layer, ranked by lines × translation units (scripts/header_sizes.sh).\n'
        printf '# date<TAB>layer<TAB>header<TAB>lines<TAB>includers<TAB>lines_x_includers<TAB>note\n'
        grep -v '^#' /tmp/header_sizes-rows.txt | while IFS=$'\t' read -r layer path lines users cost; do
            printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$(date -u +%F)" "$layer" "$path" "$lines" "$users" "$cost" "$note"
        done
    } >"$record"
    echo "header_sizes: recorded $(grep -vc '^#' "$record") row(s) in $record"
fi
