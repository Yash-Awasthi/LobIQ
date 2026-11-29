#!/usr/bin/env bash
# Checks the CI job list against the documentation, offline: the number of jobs is the number
# STATUS.md states, and every job runs on an Ubuntu runner (the tree is POSIX-only).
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

count=$(jobs | wc -l | tr -d ' ')
claimed=$(sed -n 's/.*counts \([0-9][0-9]*\) jobs.*/\1/p' "$status" | head -n 1)
check 1 "$claimed" "$count" "STATUS.md says how many jobs the workflow has"

# The tree is POSIX-only (an mmap pool, an eventfd doorbell, POSIX sockets), so every job has to run
# on an Ubuntu runner; a second OS in the matrix would be a claim the code cannot keep.
other=$(awk '{ sub(/\r$/, "") } /^jobs:/ { f = 1; next } f && /^[^ ]/ { f = 0 }
             f && /^    runs-on:/ { sub(/^ *runs-on: */, ""); if ($0 !~ /^ubuntu-/) print $0 }' "$ci")
check 2 "$other" "" "every job runs on an ubuntu runner"

printf '\n%s\n' "$([ "$fails" = 0 ] && echo "CI job list matches the docs ($count jobs, Linux only)" || echo "$fails check(s) failed")"
[ "$fails" = 0 ]