#!/usr/bin/env bash
# Line coverage per module, with a floor that can only go up.
#
#   scripts/coverage.sh [BUILD_DIR] [--write] [--check] [--csv FILE]
#
#   --write   measure, then rewrite scripts/coverage_floors.txt with the numbers just measured
#   --check   measure and fail when a module is below its floor (what CI runs)
#   (default: measure and print)
#
#   --csv FILE  aggregate an existing gcovr --csv file instead of building and running the suite.
#               This is how the floor comparison is tested in seconds rather than by waiting for a
#               ten-minute rebuild, and how a CI job could keep the CSV as an artifact.
#
# It configures its own tree: coverage needs the objects built with --coverage and kept, which is a
# different build from any preset, so `build/coverage` is thrown away and rebuilt each time (about
# four minutes on 20 threads, plus the suite). Floors live in a file rather than in this script so a
# change to one is a reviewable line, and --write refuses to lower a floor unless --allow-lower is
# passed: a ratchet that can be turned backwards without saying so is not a ratchet.
set -uo pipefail
cd "$(dirname "$0")/.."
build=build/coverage
mode=--print
allow_lower=0
csv=
while [ $# -gt 0 ]; do
    case "$1" in
    --write) mode=--write ;;
    --check) mode=--check ;;
    --allow-lower) allow_lower=1 ;;
    --csv) csv=${2:?--csv needs a file}; shift ;;
    -h | --help) sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*)
        echo "coverage: unknown flag $1" >&2
        exit 2
        ;;
    *) build=$1 ;;
    esac
    shift
done
floors=scripts/coverage_floors.txt
[ -n "$csv" ] || command -v gcovr >/dev/null || { echo "coverage: gcovr is required (apt-get install -y gcovr / pip install gcovr)" >&2; exit 2; }

# Modules are the directories under src/: each is a responsibility, so a floor per module says which
# one is under-tested rather than hiding it in a repository-wide average.
modules=$(cd src && ls -d */ | tr -d /)

if [ -z "$csv" ]; then
echo "coverage: configuring $build (Debug, --coverage)"
rm -rf "$build"
if ! cmake -S . -B "$build" -G Ninja \
    -DCMAKE_BUILD_TYPE=Debug \
    -DCMAKE_CXX_FLAGS="--coverage -O0 -g" \
    -DCMAKE_EXE_LINKER_FLAGS="--coverage" \
    -DCMAKE_TOOLCHAIN_FILE="${VCPKG_ROOT:-/opt/vcpkg}/scripts/buildsystems/vcpkg.cmake" \
    -DVCPKG_INSTALLED_DIR="${VCPKG_INSTALLED_DIR:-/opt/vcpkg_installed}" \
    -DVCPKG_MANIFEST_INSTALL=OFF >/tmp/coverage-configure.log 2>&1; then
    echo "coverage: configure failed, see /tmp/coverage-configure.log" >&2
    exit 1
fi
if ! cmake --build "$build" -j"$(nproc)" >/tmp/coverage-build.log 2>&1; then
    echo "coverage: build failed, see /tmp/coverage-build.log" >&2
    exit 1
fi

echo "coverage: running the suite (now with instrumentation, so slower)"
if ! ctest --test-dir "$build" -j"$(nproc)" --output-on-failure >/tmp/coverage-ctest.log 2>&1; then
    # Tests that fail under instrumentation are a finding, not a coverage number. Name them.
    echo "coverage: the suite is not green under --coverage; refusing to publish numbers from it" >&2
    grep -A20 "The following tests FAILED" /tmp/coverage-ctest.log >&2
    exit 1
fi
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# One gcovr pass, then sum by module. Per-module filters meant one pass per module (about 20 s each,
# because gcovr walks every .gcda every time); the CSV has one row per file, and a directory is
# everything up to the second path component, so the sum is exact and the pass is single.
#
# --gcov-ignore-parse-errors: gcov itself reports negative branch counts on the hottest templated
# loops (gcc bug 68080, "branch 1 taken -1356" in src/book/), which would otherwise abort gcovr on
# exactly the modules this repository cares most about. Line counts are unaffected.
if [ -n "$csv" ]; then
    cp "$csv" "$tmp/cov.csv"
elif ! gcovr --root . --filter "^src/" --csv --gcov-ignore-parse-errors=negative_hits.warn_once_per_file \
    "$build" >"$tmp/cov.csv" 2>/dev/null; then
    echo "coverage: gcovr failed; see it run by hand against $build" >&2
    exit 1
fi
# Keep the raw per-file rows: a floor that fails without the rows behind it is a number to argue with
# rather than to fix. CI uploads this file with the run.
mkdir -p build && cp "$tmp/cov.csv" build/coverage.csv
: >"$tmp/measured.txt"
for m in $modules; do
    awk -F, -v m="$m" '
        NR > 1 && index($1, "src/" m "/") == 1 { lines += $2; covered += $3 }
        END {
            if (lines > 0) printf "%s %.1f\n", m, 100 * covered / lines
            else printf "%s none\n", m
        }
    ' "$tmp/cov.csv" >>"$tmp/measured.txt"
done
# A module with no instrumented lines at all is a module the suite never touches, which is a finding
# rather than a zero to divide by.
if grep -q ' none$' "$tmp/measured.txt"; then
    echo "coverage: gcovr saw no instrumented lines in: $(awk '$2 == "none" { printf "%s ", $1 }' "$tmp/measured.txt")" >&2
    exit 1
fi
printf '%-12s %8s\n' module percent
while read -r m pct; do printf '%-12s %7.1f%%\n' "$m" "$pct"; done <"$tmp/measured.txt"

if [ "$mode" = --write ]; then
    {
        printf '# Line-coverage floors per module, measured by scripts/coverage.sh --write.\n'
        printf '# Rule: raise a floor when the measurement rises; lower one only with --allow-lower and a\n'
        printf '# reason in the commit, because a floor that can slide quietly protects nothing.\n'
        printf '# format: module<TAB>floor_percent\n'
        while read -r m pct; do
            # A floor slightly below the measurement: gcov counts differ by a line or two between
            # compilers and gcovr versions, and a floor that fails on that is a flake with extra steps.
            awk -v m="$m" -v p="$pct" 'BEGIN { f = p - 1.5; if (f < 0) f = 0; printf "%s\t%.1f\n", m, f }'
        done <"$tmp/measured.txt"
    } >"$tmp/floors.txt"
    if [ -f "$floors" ] && [ "$allow_lower" = 0 ]; then
        while IFS=$'\t' read -r m old; do
            new=$(awk -F'\t' -v m="$m" '$1 == m { print $2 }' "$tmp/floors.txt")
            [ -n "$new" ] || continue
            if awk -v o="$old" -v n="$new" 'BEGIN { exit !(n < o) }'; then
                echo "coverage: $m would drop from $old to $new; refusing (--allow-lower says you mean it)" >&2
                exit 1
            fi
        done <"$floors"
    fi
    cp "$tmp/floors.txt" "$floors"
    echo "coverage: wrote $floors"
    exit 0
fi

[ -f "$floors" ] || { echo "coverage: no $floors; run scripts/coverage.sh --write once" >&2; exit 2; }
fail=0
while IFS=$'\t' read -r m floor; do
    case "$m" in '' | '#'*) continue ;; esac
    measured=$(awk -v m="$m" '$1 == m { print $2 }' "$tmp/measured.txt")
    [ -n "$measured" ] || { echo "coverage: $m has a floor but gcovr reported no lines for it" >&2; fail=1; continue; }
    if awk -v v="$measured" -v f="$floor" 'BEGIN { exit !(v + 0 < f + 0) }'; then
        echo "coverage: $m at ${measured}% is below its floor of ${floor}%" >&2
        fail=1
    fi
done <"$floors"
[ "$fail" = 0 ] || { echo "coverage: a module lost coverage; add tests, or argue the floor down with --allow-lower" >&2; exit 1; }
if [ "$mode" = --check ]; then echo "coverage: every module at or above its floor"; fi
exit 0
