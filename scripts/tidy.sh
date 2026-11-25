#!/usr/bin/env bash
# clang-tidy, with a budget instead of a pile.
#
#   scripts/tidy.sh [--all | --changed [BASE]] [--write] [--check] [--jobs N] [--top N]
#
#   --all            every translation unit the build knows about (default)
#   --changed [BASE] only units that compile a file changed against BASE (default: origin/main)
#   --write          record the findings per file into scripts/tidy_baseline.tsv
#   --check          fail when a file has more findings than the baseline allows
#   --jobs N         parallel clang-tidy processes (default: 8)
#   --log FILE       parse an existing clang-tidy output instead of running it (how the budget is tested)
#
# Two things make clang-tidy usable on this tree. The first is `-w`: every unit here includes a
# thousand headers under -Wall -Wextra, and clang-tidy reports all of the compiler's warnings on top of
# its own checks, which came to 846,680 warnings for 24 of 34 units before this flag. The second is that
# findings live in headers as often as in sources, so a file is counted by where the warning points, not
# by which unit produced it.
#
# The checks are the ones in .clang-tidy (bugprone-*, performance-*, minus easily-swappable-parameters).
# modernize-* was in the plan and is not on: on this tree it is mostly a style rewrite of code that is
# three years old and carefully measured, and a 300-line diff of `auto` is not a finding.
#
# The budget is per file, like the warnings budget: a file may not gain findings, a new file starts at
# zero. Anything else turns a gate into a suggestion.
set -uo pipefail
cd "$(dirname "$0")/.."
base=origin/main
scope=all
mode=--run
jobs=8
log=
top=10
while [ $# -gt 0 ]; do
    case "$1" in
    --all) scope=all ;;
    --changed) scope=changed; if [ $# -gt 1 ] && [ "${2#--}" = "$2" ]; then base=$2; shift; fi ;;
    --write) mode=--write ;;
    --check) mode=--check ;;
    --jobs) jobs=${2:?--jobs needs a number}; shift ;;
    --log) log=${2:?--log needs a file}; shift ;;
    --top) top=${2:?--top needs a number}; shift ;;
    -h | --help) sed -n '2,24p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "tidy: unknown argument $1" >&2; exit 2 ;;
    esac
    shift
done

command -v clang-tidy >/dev/null || { echo "tidy: clang-tidy is not installed" >&2; exit 2; }
build=build/release
[ -f "$build/compile_commands.json" ] || {
    cmake --preset release -DVCPKG_INSTALLED_DIR="${VCPKG_INSTALLED_DIR:-/opt/vcpkg_installed}" >/dev/null || exit 1
}

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
python3 - "$build/compile_commands.json" >"$tmp/all-tus.txt" <<'PY'
import json, sys
db = json.load(open(sys.argv[1]))
for f in sorted({e["file"] for e in db}):
    if "/src/src/" in f or "/src/apps/" in f:
        print(f)
PY

tus=$tmp/all-tus.txt
if [ "$scope" = changed ]; then
    if ! git rev-parse --verify --quiet "$base" >/dev/null; then
        echo "tidy: no $base to diff against; pass a base commit" >&2
        exit 2
    fi
    # Only src/ and apps/: the budget is about the library and the tools, and a test file that wants a
    # NOLINT should be told so by a reviewer rather than by this script.
    git diff --name-only "$base"...HEAD -- 'src/**' 'apps/**' >"$tmp/changed.txt"
    if [ ! -s "$tmp/changed.txt" ]; then
        echo "tidy: nothing under src/ or apps/ changed against $base"
        exit 0
    fi
    # A changed header is compiled by whichever units include it; a changed source is its own unit.
    : >"$tmp/tus.txt"
    while IFS= read -r f; do
        [ -f "$f" ] || continue
        case "$f" in
        *.cpp) grep -qxF "$PWD/$f" "$tmp/all-tus.txt" && echo "$PWD/$f" >>"$tmp/tus.txt" ;;
        *)
            # reverse includes, one level: the units that include this header directly.
            for tu in $(cat "$tmp/all-tus.txt"); do
                grep -q "#include \"$f\"" "$tu" 2>/dev/null && echo "$tu" >>"$tmp/tus.txt"
            done
            ;;
        esac
    done <"$tmp/changed.txt"
    sort -u "$tmp/tus.txt" -o "$tmp/tus.txt"
    tus=$tmp/tus.txt
    echo "tidy: $(wc -l <"$tmp/changed.txt" | tr -d ' ') changed file(s) reach $(wc -l <"$tus" | tr -d ' ') unit(s)"
fi
[ -s "$tus" ] || { echo "tidy: nothing to check"; exit 0; }

if [ -n "$log" ]; then
    echo "tidy: reading findings from $log"
    grep -E ': warning: ' "$log" >"$tmp/tidy.log"
else
echo "tidy: checking $(wc -l <"$tus" | tr -d ' ') unit(s) with $jobs job(s)"
# clang-tidy exits 0 for findings unless --warnings-as-errors, which is deliberate: this script decides
# what fails, not clang-tidy. xargs keeps every unit in the count even when one has findings.
xargs -a "$tus" -P "$jobs" -I{} \
    clang-tidy -p "$build" --quiet --extra-arg-before=-w {} 2>&1 |
    grep -E ': warning: ' >"$tmp/tidy.log"
cp "$tmp/tidy.log" /tmp/tidy-last.log
fi
# The file a finding is in: for a template or an inline header that is often not the unit's own file.
sed 's|^'"$PWD"'/||' "$tmp/tidy.log" | cut -d: -f1 | sort | uniq -c |
    awk '{ printf "%s\t%s\n", $2, $1 }' | sort >"$tmp/counts.tsv"
total=$(awk -F'\t' '{ s += $2 } END { print s + 0 }' "$tmp/counts.tsv")
echo "tidy: $total finding(s) in $(wc -l <"$tmp/counts.tsv" | tr -d ' ') file(s); most:"
sort -t$'\t' -k2,2nr "$tmp/counts.tsv" | head -"$top" | awk -F'\t' '{ printf "  %-40s %s\n", $1, $2 }'
if [ "$total" -gt 0 ] && [ "$top" -gt 0 ]; then
    echo "tidy: by check:"
    grep -oE '\[[a-z0-9.,-]+\]$' "$tmp/tidy.log" | sort | uniq -c | sort -rn |
        head -"$top" | awk '{ printf "  %-46s %s\n", $2, $1 }'
fi

if [ "$mode" = --write ]; then
    {
        printf '# clang-tidy findings per file under .clang-tidy, from scripts/tidy.sh --write.\n'
        printf '# Rule: a file may not gain findings, and a new file starts at zero.\n'
        printf '# format: path<TAB>count\n'
        cat "$tmp/counts.tsv"
    } >scripts/tidy_baseline.tsv
    echo "tidy: wrote scripts/tidy_baseline.tsv ($total findings)"
    exit 0
fi

baseline=scripts/tidy_baseline.tsv
[ -f "$baseline" ] || { echo "tidy: no $baseline; run scripts/tidy.sh --write once" >&2; exit 2; }
fail=0
grew=""
while IFS=$'\t' read -r file was; do
    case "$file" in '' | '#'*) continue ;; esac
    was=${was%$'\r'}
    now=$(awk -F'\t' -v f="$file" '$1 == f { print $2 }' "$tmp/counts.tsv")
    [ -n "$now" ] || now=0
    if [ "$now" -gt "$was" ]; then
        grew="$grew
  $file: $was -> $now"
        fail=1
    fi
done <"$baseline"
while IFS=$'\t' read -r file now; do
    grep -qF "$file"$'\t' "$baseline" || {
        grew="$grew
  $file: new file with $now"
        fail=1
    }
done <"$tmp/counts.tsv"
if [ "$fail" != 0 ]; then
    echo "tidy: a file got worse:$grew" >&2
    exit 1
fi
echo "tidy: no file above its baseline ($total findings)"
exit 0
