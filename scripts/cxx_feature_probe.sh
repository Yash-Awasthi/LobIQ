#!/usr/bin/env bash
# Which C++26 features the floor compilers actually have, asked rather than remembered.
#
#   scripts/cxx_feature_probe.sh [COMPILER ...]
#
# Default compilers: g++-13 g++-14 clang++-18 clang++-20 — the floor pair and the newest pair the CI
# matrix builds. A probe passes only when the program compiles *and* runs with exit 0, so a header that
# compiles into nothing does not count.
#
# This exists because the answer is not what the documentation suggests. libstdc++ 13's <expected> is
# guarded by `__cplusplus > 202002L && __cpp_concepts >= 202002L`, and clang 18 reports
# `__cpp_concepts 201907L` — so on the floor clang, std::expected is not there even in C++23 mode.
# Reading that off a feature table is not possible; running it takes ten seconds.
#
# The output is the table in docs/exec/DECISIONS.md D33. When a compiler joins the matrix, add it here.
set -uo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

cat >"$tmp/expected.cpp" <<'EOF'
#include <expected>
int main() {
    std::expected<int, int> e = 1;
    return *e - 1;
}
EOF
cat >"$tmp/contracts.cpp" <<'EOF'
int f(int x) {
    contract_assert(x > 0);
    return x;
}
int main() { return f(1) - 1; }
EOF
cat >"$tmp/print.cpp" <<'EOF'
#include <print>
int main() {
    std::print("{}\n", 1);
}
EOF

probe() { # compiler standard source -> ok | no
    local cc=$1 std=$2 src=$3
    if "$cc" "-std=$std" "$src" -o "$tmp/out" 2>/dev/null && "$tmp/out" >/dev/null 2>&1; then
        printf 'ok'
    else
        printf 'no'
    fi
}

mode_exists() { # a -std= value the compiler actually knows, which is not the same as C++26 features
    "$1" "-std=$2" -x c++ -c /dev/null -o "$tmp/null.o" 2>/dev/null
}

compilers=("$@")
if [ "${#compilers[@]}" = 0 ]; then
    compilers=(g++-13 g++-14 clang++-18 clang++-20)
fi
printf '%-12s %-7s %-9s %-10s %-6s\n' compiler std expected contracts print
for cc in "${compilers[@]}"; do
    if ! command -v "$cc" >/dev/null 2>&1; then
        printf '%-12s %s\n' "$cc" 'not installed'
        continue
    fi
    for std in c++23 c++26; do
        if ! mode_exists "$cc" "$std"; then
            printf '%-12s %-7s %-9s %-10s %-6s\n' "$cc" "$std" 'no mode' '-' '-'
            continue
        fi
        # Contracts are C++26 syntax: probe C++26 mode, then the experimental flag GCC 13/14 offer.
        contracts=$(probe "$cc" "$std" "$tmp/contracts.cpp")
        if [ "$contracts" = no ] && [ "$std" = c++23 ]; then
            if "$cc" -std=c++2b -fcontracts "$tmp/contracts.cpp" -o "$tmp/out" 2>/dev/null &&
                "$tmp/out" >/dev/null 2>&1; then
                contracts='ok*'
            fi
        fi
        printf '%-12s %-7s %-9s %-10s %-6s\n' "$cc" "$std" \
            "$(probe "$cc" "$std" "$tmp/expected.cpp")" "$contracts" "$(probe "$cc" "$std" "$tmp/print.cpp")"
    done
done
cat <<'EOF'

expected  = std::expected<int,int> compiles and runs
contracts = contract_assert in this mode, or ok* with -fcontracts in C++2b
print     = <print>; not adopted, listed because it is the other 2023 header people ask about
EOF
