#!/usr/bin/env bash
# Flake detection: run the suite N times and fail if any test's result changes. A test that passes
# sometimes is not a test; it is a coin flip that will eventually land on a red main.
#
# Usage: flake.sh [BUILD_DIR] [--runs N] [--jobs N]
#        (default build/release, 10 runs, one job at a time — a flaky result under -j is usually a
#         missing dependency between tests, which this is not trying to measure; pass --jobs if you
#         want to look for that too)
#
# Exit 1 lists the tests that changed result, with the results they took across the runs. CTest's own
# JUnit output is the input: it records one <testcase> per run, including the disabled and skipped
# ones, so "0 tests ran and all of them passed" cannot masquerade as a green run.
set -uo pipefail
cd "$(dirname "$0")/.."
build=${1:-build/release}
[ "${build#--}" = "$build" ] || { echo "flake: the first argument is a build directory, not a flag" >&2; exit 2; }
shift || true
runs=10
jobs=1
while [ $# -gt 0 ]; do
    case "$1" in
    --runs) runs=${2:?--runs needs a number}; shift 2 ;;
    --jobs) jobs=${2:?--jobs needs a number}; shift 2 ;;
    -h | --help) sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "flake: unknown argument $1" >&2; exit 2 ;;
    esac
done
[ -f "$build/CTestTestfile.cmake" ] || { echo "flake: no test tree in $build" >&2; exit 2; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# One line per test per run: "<name>\t<pass|fail|skip>". CTest writes a <testcase> element per test;
# a failure has a <failure> child, and a disabled or skipped test says so on the element.
parse() {
    awk '
        /<testcase / {
            name = "?"; res = "pass"
            if (match($0, /name="[^"]*"/)) name = substr($0, RSTART + 6, RLENGTH - 7)
            if (/disabled="true"/) res = "skip"
        }
        /<failure/ { res = "fail" }
        /<skipped/ { if (res == "pass") res = "skip" }
        /<\/testcase>/ { print name "\t" res }
    ' "$1"
}

echo "flake: $runs runs of $build, jobs=$jobs"
i=1
while [ "$i" -le "$runs" ]; do
    junit="$tmp/run-$i.xml"
    if ! ctest --test-dir "$build" -j "$jobs" --output-on-failure --output-junit "$junit" >"$tmp/run-$i.log" 2>&1; then
        # A failing run is not a flake: it is a red suite, and the first run's log is the useful one.
        echo "flake: run $i failed the suite; that is not a flake, here is the log:" >&2
        tail -n 40 "$tmp/run-$i.log" >&2
        exit 1
    fi
    parse "$junit" | sed "s/\$/\t$i/" >>"$tmp/results.tsv"
    printf '  run %s: ' "$i"
    awk -F'\t' '{ c[$2]++ } END { printf "%d pass, %d skip, %d fail\n", c["pass"] + 0, c["skip"] + 0, c["fail"] + 0 }' "$junit" >/dev/null
    parse "$junit" | awk -F'\t' '{ c[$2]++ } END { printf "%d pass, %d skip, %d fail\n", c["pass"] + 0, c["skip"] + 0, c["fail"] + 0 }'
    i=$((i + 1))
done

# A test is stable when every run gave it the same result.
awk -F'\t' '
    { key = $1; seen[key"|"$2] = 1; names[key] = 1; runs[key]++ }
    END {
        bad = 0
        for (n in names) {
            kinds = 0; detail = ""
            for (k in seen) {
                split(k, p, "|")
                if (p[1] == n) { kinds++; detail = detail (detail == "" ? "" : ", ") p[2] }
            }
            if (kinds > 1) { printf "%-70s %s\n", n, detail; bad = 1 }
        }
        if (bad) { print ""; print "A test that changes result between runs is a failure, not a warning."; exit 1 }
    }' "$tmp/results.tsv"
status=$?
if [ "$status" = 0 ]; then
    total=$(awk -F'\t' '{ print $1 }' "$tmp/results.tsv" | sort -u | wc -l | tr -d ' ')
    echo "flake: $total tests, $runs runs each, every result identical"
fi
exit "$status"
