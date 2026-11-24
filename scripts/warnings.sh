#!/usr/bin/env bash
# A warning budget that only goes down.
#
#   scripts/warnings.sh [--write] [--check] [--top N] [--log FILE]
#
#   --write  build the `warnings` preset and record the count per file
#   --check  build it and fail when any file has more warnings than it had (what CI runs)
#   --top N  how many offenders to print (default 10)
#   --log FILE  read an existing build log instead of building; this is how the ratchet itself is
#               tested without waiting for a three-minute rebuild
#
# The preset adds -Wconversion -Wsign-conversion -Wshadow on top of -Wall -Wextra and turns -Werror
# off, because the honest answer to the first measurement was "1,807 of them": mostly sign conversions
# in the tick book's bit arithmetic and in the strategy feature builder. Fixing that is a project;
# letting it grow is a decision. This script makes it a decision with a number attached — a file may
# not get worse, and a file that is new starts at zero.
#
# Counts are per file, so a file that gains warnings cannot be hidden by another file that loses them.
set -uo pipefail
cd "$(dirname "$0")/.."
mode=--run
top=10
log=
while [ $# -gt 0 ]; do
    case "$1" in
    --write) mode=--write ;;
    --check) mode=--check ;;
    --top) top=${2:?--top needs a number}; shift ;;
    --log) log=${2:?--log needs a file}; shift ;;
    -h | --help) sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "warnings: unknown argument $1" >&2; exit 2 ;;
    esac
    shift
done
baseline=scripts/warnings_baseline.tsv
build=build/warnings

if [ -z "$log" ]; then
echo "warnings: configuring and building $build from scratch (this is a full build)"
rm -rf "$build"
if ! cmake --preset warnings \
    -DVCPKG_INSTALLED_DIR="${VCPKG_INSTALLED_DIR:-/opt/vcpkg_installed}" >/tmp/warnings-configure.log 2>&1; then
    echo "warnings: configure failed, see /tmp/warnings-configure.log" >&2
    exit 1
fi

# Build with -k 0 so one file's warning does not stop the count early; the build is expected to
# succeed because the preset turns -Werror off.
if ! cmake --build "$build" -j"$(nproc)" -- -k 0 >/tmp/warnings-build.log 2>&1; then
    echo "warnings: the build failed outright, see /tmp/warnings-build.log" >&2
    exit 1
fi
fi
src_log=${log:-/tmp/warnings-build.log}

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
# A warning line looks like "/src/src/book/tick_book.hpp:412:33: warning: ... [-Wsign-conversion]".
# Paths are made relative to the tree so a baseline does not depend on where it was measured.
grep -E '^/.*: warning: ' "$src_log" | sed 's|^'"$PWD"'/||' | cut -d: -f1 |
    sort | uniq -c | awk '{ printf "%s\t%s\n", $2, $1 }' | sort >"$tmp/counts.tsv"
total=$(awk -F'\t' '{ s += $2 } END { print s + 0 }' "$tmp/counts.tsv")
echo "warnings: $total total in $(wc -l <"$tmp/counts.tsv" | tr -d ' ') files; worst:"
sort -t$'\t' -k2,2nr "$tmp/counts.tsv" | head -"$top" | awk -F'\t' '{ printf "  %-44s %s\n", $1, $2 }'

if [ "$mode" = --write ]; then
    {
        printf '# Warnings per file under the `warnings` preset (scripts/warnings.sh --write).\n'
        printf '# Rule: a file may not gain warnings, and a new file starts at zero. Fix a row by fixing\n'
        printf '# the file and re-running --write; never by raising it.\n'
        printf '# format: path<TAB>count\n'
        cat "$tmp/counts.tsv"
    } >"$tmp/baseline.tsv"
    mv "$tmp/baseline.tsv" "$baseline"
    echo "warnings: wrote $baseline ($total total)"
    exit 0
fi

[ -f "$baseline" ] || { echo "warnings: no $baseline; run scripts/warnings.sh --write once" >&2; exit 2; }
fail=0
grew=""
while IFS=$'\t' read -r file was; do
    case "$file" in '' | '#'*) continue ;; esac
    now=$(awk -F'\t' -v f="$file" '$1 == f { print $2 }' "$tmp/counts.tsv")
    was=${was%$'\r'}
    [ -n "$now" ] || now=0
    if [ "$now" -gt "$was" ]; then
        grew="$grew
  $file: $was -> $now"
        fail=1
    fi
done <"$baseline"
# A file with no row in the baseline is new code, and new code starts at zero.
while IFS=$'\t' read -r file now; do
    grep -qE "^$(printf '%s' "$file" | sed 's/[.[\*^$]/\\&/g')"$'\t' "$baseline" || {
        grew="$grew
  $file: new file with $now"
        fail=1
    }
done <"$tmp/counts.tsv"

if [ "$fail" != 0 ]; then
    echo "warnings: a file got worse:$grew" >&2
    echo "warnings: fix the new warnings, or argue the baseline down in a review" >&2
    exit 1
fi
echo "warnings: no file above its baseline ($total total)"
if [ "$mode" = --check ]; then echo "warnings: budget held"; fi
exit 0
