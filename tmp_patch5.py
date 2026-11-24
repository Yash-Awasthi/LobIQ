"""One-off patch: make the facts block machine-independent (relative build label, no commit, no demo row)."""
import io

P = "/work/scripts/repo_facts.sh"
s = io.open(P, encoding="utf-8").read()

start = s.index("block_md() {")
end = s.index('case "$mode" in')
new = '''# The tree is named relatively, not absolutely: the block is compared between machines, and a path
# that starts with /build on one and C:/Users on another is not a fact about this repository.
build_label() {
    if [ -z "$build" ]; then echo "no configured tree"; return; fi
    case "$build" in
    "$root"/*) echo "${build#"$root"/}" ;;
    *) echo "$(basename "$build")" ;;
    esac
}

block_md() {
    local ndeps
    ndeps=$(echo "$DEPS" | tr -cd ',' | wc -c | tr -d ' ')
    ndeps=$((ndeps + 1))
    echo "$begin"
    echo "| what | count | how |"
    echo "|---|---|---|"
    echo "| test cases | **$T** | \\`ctest -N\\` on \\`$(build_label)\\` |"
    echo "| tools | **$N_TOOLS** | \\`add_executable\\` in \\`apps/CMakeLists.txt\\` |"
    echo "| fuzzers | **$N_FUZZ** | \\`add_executable\\` in \\`fuzz/CMakeLists.txt\\` |"
    echo "| CMake presets | **$N_PRESETS** | names in \\`CMakePresets.json\\` |"
    echo "| source lines | **$LINES** | \\`git ls-files\\` over first-party sources |"
    echo "| dependencies | **$ndeps** | \\`vcpkg.json\\`: $DEPS, pinned to \\`$BASE\\` |"
    echo
    echo "\\`scripts/repo_facts.sh\\` counted these; no number above is typed by hand. To move one, change the"
    echo "tree and run \\`scripts/repo_facts.sh --build build/release --write\\`."
    echo "$end"
}

block_json() {
    cat <<EOF
{"commit": "$COMMIT", "tests": "$T", "build": "$(build_label)", "tools": $N_TOOLS, "fuzzers": $N_FUZZ,
 "presets": $N_PRESETS, "source_lines": $LINES, "dependencies": "$DEPS", "baseline": "$BASE", "demo_total": "$DEMO"}
EOF
}

'''
s = s[:start] + new + s[end:]
io.open(P, "w", encoding="utf-8", newline="\n").write(s)
print("block rewritten")
