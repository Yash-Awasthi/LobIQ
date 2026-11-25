#!/usr/bin/env bash
# Checks the CI job list against the documentation, offline: the `windows` job exists on
# windows-latest, builds the release preset, runs the CLI checks, carries no sanitizer, and the
# number of jobs is the number STATUS.md states.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
ci=$root/.github/workflows/ci.yml
status=$root/STATUS.md

fails=0
ok() { printf 'ok %d - %s\n' "$1" "$2"; }
bad() { printf 'not ok %d - %s\n' "$1" "$2"; fails=$((fails + 1)); }
check() { if [ "$2" = "$3" ]; then ok "$1" "$4"; else bad "$1" "$4 (want [$3], got [$2])"; fi; }

jobs() {
    awk '{ sub(/\r$/, "") } /^jobs:/ { f = 1; next } f && /^[^ ]/ { f = 0 }
         f && /^  [A-Za-z0-9_-]+:$/ { sub(/:$/, ""); print $1 }' "$ci"
}
block() {  # job -> its lines, without the header
    awk -v k="  $1:" '{ sub(/\r$/, "") } $0 == k { f = 1; next }
         f && /^  [A-Za-z0-9_-]+:$/ { f = 0 } f' "$ci"
}

count=$(jobs | wc -l | tr -d ' ')
claimed=$(sed -n 's/.*counts \([0-9][0-9]*\) jobs.*/\1/p' "$status" | head -n 1)
check 1 "$claimed" "$count" "STATUS.md says how many jobs the workflow has"

check 2 "$(jobs | grep -cx windows)" "1" "there is a job named windows"
win=$(block windows)
check 3 "$(printf '%s\n' "$win" | sed -n 's/^ *runs-on: *//p')" "windows-latest" "windows runs on windows-latest"
check 4 "$(printf '%s\n' "$win" | grep -c 'run: cmake --preset release$')" "1" "it configures the release preset"
check 5 "$(printf '%s\n' "$win" | grep -c 'run: cmake --build build/release$')" "1" "and builds that tree"
check 6 "$(printf '%s\n' "$win" | grep -c 'scripts/check_cli.sh build/release/apps')" "1" "and runs the CLI checks against it"
san=$(printf '%s\n' "$win" | grep -inE 'sanitize|preset *(asan|ubsan|tsan)|-(fsanitize|fno-sanitize)' | grep -v '^ *#' | grep -v '# ' || true)
check 7 "$san" "" "with no sanitizer flag and no sanitizer preset"

printf '\n%s\n' "$([ "$fails" = 0 ] && echo "CI job list matches the docs ($count jobs, windows release only)" || echo "$fails check(s) failed")"
[ "$fails" = 0 ]