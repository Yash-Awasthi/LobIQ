#!/usr/bin/env bash
# A shell script that git tracks as 100644 loses its shebang on a Linux checkout: the file is there and
# nothing can run it. The check reads the index, not the worktree, because Windows reports every file
# executable and hides exactly this.
#
#   tests/repo_exec_bits.sh [ROOT]
#
# 77 is `not a git checkout`: the image ships an exported tree with no history, which cannot check a
# mode, and that is a skip rather than a failure.
set -uo pipefail
root=${1:-$(cd "$(dirname "$0")/.." && pwd)}
cd "$root" 2>/dev/null || { echo "repo_exec_bits: no such directory: $root" >&2; exit 2; }
git rev-parse --git-dir >/dev/null 2>&1 || { echo "repo_exec_bits: not a git checkout, skipping"; exit 77; }
bad=$(git ls-files -s '*.sh' | awk '$1 == "100644" { print $4 }')
if [ -n "$bad" ]; then
    echo "repo_exec_bits: tracked shell scripts without the executable bit:" >&2
    printf '  %s\n' "$bad" >&2
    echo "fix: git update-index --chmod=+x $(printf '%s ' $bad)" >&2
    exit 1
fi
total=$(git ls-files '*.sh' | wc -l | tr -d ' ')
echo "repo_exec_bits: $total tracked shell script(s), every one 100755"