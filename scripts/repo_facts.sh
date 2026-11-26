#!/usr/bin/env bash
# The numbers this repository advertises, counted instead of typed.
#
#   repo_facts.sh                 print them (Markdown)
#   repo_facts.sh --json          the same facts as JSON
#   repo_facts.sh --write         rewrite the facts block in README.md and STATUS.md
#   repo_facts.sh --check         fail when a committed block no longer matches the tree
#
# The test count comes from `ctest -N` on a configured tree, so it counts what the suite will actually
# run (GoogleTest cases plus the script, renderer and repository tests), not what a grep finds. Point
# it at a tree with --build DIR or LOBIQ_BUILD; without one the count is a question mark and --check
# refuses to answer rather than inventing a number.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)

mode=print
build=""
while [ $# -gt 0 ]; do
    case "$1" in
    --json) mode=json ;;
    --write) mode=write ;;
    --check) mode=check ;;
    --build) build=${2:-}; shift ;;
    -h | --help) sed -n '2,12p' "$0" | sed 's/^# \?//'; exit 0 ;;
    *) echo "repo_facts: unknown argument $1" >&2; exit 2 ;;
    esac
    shift
done
cd "$root" || exit 2

# The counts are counted over `git ls-files`, so outside a checkout there is nothing to check them
# against. 77 is ctest's "not run" code, and the test sets SKIP_RETURN_CODE to it, so an exported tree
# says why instead of reporting a failure it cannot investigate.
if ! git rev-parse --git-dir >/dev/null 2>&1; then
    echo "repo_facts: this tree is not a git checkout, so the advertised counts have no oracle here" >&2
    exit 77
fi

if [ -z "$build" ]; then
    for c in "${LOBIQ_BUILD:-}" build/release build/native build/debug; do
        [ -n "$c" ] && [ -f "$c/CTestTestfile.cmake" ] && { build=$c; break; }
    done
fi

tests() {
    [ -n "$build" ] || { echo "?"; return; }
    ctest --test-dir "$build" -N 2>/dev/null | sed -n 's/^Total Tests: *//p'
}
tools() { grep -c 'add_executable' apps/CMakeLists.txt; }
fuzzers() { grep -c 'add_executable' fuzz/CMakeLists.txt; }
presets() { grep -c '"name"' CMakePresets.json; }
source_lines() {
    # First-party code only: this repository's own .cpp/.hpp/.py/.js/.sh, no third party, no build.
    git ls-files '*.cpp' '*.hpp' '*.py' '*.js' '*.sh' 'fpga/*.sv' | grep -v '^fpga/third_party/' |
        xargs -r cat 2>/dev/null | wc -l | tr -d ' '
}
deps() {
    sed -n 's/.*"dependencies": \[\(.*\)\].*/\1/p' vcpkg.json | tr -d '"' | tr ',' '\n' |
        sed 's/^ *//; s/ *$//' | grep -v '^$' | paste -sd, - | sed 's/,/, /g'
}
baseline() { sed -n 's/.*"builtin-baseline": *"\([^"]*\)".*/\1/p' vcpkg.json | cut -c1-7; }
# The demo totals, when the demos have been run: sum of total_usd across the backtest strategies.
demo_total() {
    local sum=0 found=0 f v
    for f in out/backtest/*/summary.csv; do
        [ -f "$f" ] || continue
        v=$(awk -F, '$1 == "total_usd" { gsub(/"/, "", $2); print $2 }' "$f")
        [ -n "$v" ] && { sum=$(awk -v a="$sum" -v b="$v" 'BEGIN { printf "%.2f", a + b }'); found=$((found + 1)); }
    done
    [ "$found" -gt 0 ] && echo "$sum" || echo "-"
}

T=$(tests)
N_TOOLS=$(tools)
N_FUZZ=$(fuzzers)
N_PRESETS=$(presets)
LINES=$(source_lines)
DEPS=$(deps)
BASE=$(baseline)
DEMO=$(demo_total)
COMMIT=$(git rev-parse --short HEAD 2>/dev/null || echo unknown)

begin='<!-- facts:begin (scripts/repo_facts.sh --write) -->'
end='<!-- facts:end -->'

# The tree is named relatively, not absolutely: the block is compared between machines, and a path
# that starts with /build on one and C:/Users on another is not a fact about this repository.
build_label() {
    if [ -z "$build" ]; then echo "no configured tree"; return; fi
    case "$build" in
    "$root"/*) echo "${build#"$root"/}" ;;  # absolute inside the repository
    /*) echo "$(basename "$build")" ;;      # absolute elsewhere: the name is all a reader needs
    *) echo "$build" ;;                     # already relative, like build/release
    esac
}

block_md() {
    local ndeps
    ndeps=$(echo "$DEPS" | tr -cd ',' | wc -c | tr -d ' ')
    ndeps=$((ndeps + 1))
    echo "$begin"
    echo "| what | count | how |"
    echo "|---|---|---|"
    echo "| test cases | **$T** | \`ctest -N\` on the configured tree |"
    echo "| tools | **$N_TOOLS** | \`add_executable\` in \`apps/CMakeLists.txt\` |"
    echo "| fuzzers | **$N_FUZZ** | \`add_executable\` in \`fuzz/CMakeLists.txt\` |"
    echo "| CMake presets | **$N_PRESETS** | names in \`CMakePresets.json\` |"
    echo "| source lines | **$LINES** | \`git ls-files\` over first-party sources |"
    echo "| dependencies | **$ndeps** | \`vcpkg.json\`: $DEPS, pinned to \`$BASE\` |"
    echo
    echo "\`scripts/repo_facts.sh\` counted these; no number above is typed by hand. To move one, change the"
    echo "tree and run \`scripts/repo_facts.sh --build build/release --write\`."
    echo "$end"
}

block_json() {
    cat <<EOF
{"commit": "$COMMIT", "tests": "$T", "build": "$(build_label)", "tools": $N_TOOLS, "fuzzers": $N_FUZZ,
 "presets": $N_PRESETS, "source_lines": $LINES, "dependencies": "$DEPS", "baseline": "$BASE", "demo_total": "$DEMO"}
EOF
}

case "$mode" in
print) block_md ;;
json) block_json ;;
write)
    for f in README.md STATUS.md; do
        [ -f "$f" ] || continue
        grep -q "$begin" "$f" || { echo "repo_facts: $f has no facts block (add $begin ... $end once)" >&2; exit 2; }
        block_md >"$f.facts.tmp"
        awk -v b="$begin" -v e="$end" -v repl="$f.facts.tmp" '
            index($0, b) { while ((getline line < repl) > 0) print line; skip = 1; next }
            index($0, e) { skip = 0; next }
            !skip { print }
        ' "$f" >"$f.tmp" && mv "$f.tmp" "$f"
        rm -f "$f.facts.tmp"
        echo "repo_facts: rewrote the block in $f"
    done
    ;;
check)
    [ "$T" != "?" ] || { echo "repo_facts: no configured build tree; pass --build DIR (--check needs the real count)" >&2; exit 2; }
    block_md >"$root/.facts.want"
    fail=0
    for f in README.md STATUS.md; do
        # A missing block is drift too: deleting the markers would otherwise pass by being unchecked.
        grep -q "$begin" "$f" || { echo "repo_facts: $f has no facts block" >&2; fail=1; continue; }
        awk -v b="$begin" -v e="$end" 'index($0, b) { on = 1 } on { print } index($0, e) { on = 0 }' "$f" >"$root/.facts.have"
        if ! diff -q "$root/.facts.want" "$root/.facts.have" >/dev/null; then
            echo "repo_facts: the block in $f is stale:" >&2
            diff -u "$root/.facts.have" "$root/.facts.want" | sed -n '3,20p' >&2
            fail=1
        else
            echo "ok    $f"
        fi
    done
    rm -f "$root/.facts.want" "$root/.facts.have"
    if [ $fail -eq 0 ]; then echo "facts: every advertised number matches the tree"; fi
    exit $fail
    ;;
esac
