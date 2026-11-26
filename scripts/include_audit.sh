#!/usr/bin/env bash
# Heavy standard headers that a first-party header includes but does not use.
#
#   scripts/include_audit.sh [--list] [DIR ...]
#
# The five slowest translation units in this tree spend most of their front-end time inside the standard
# library's own include trees — `-ftime-trace` on pm_live.cpp, pm_exec.cpp, itch_alpha.cpp, pm_arb.cpp
# and itch_regime.cpp puts <filesystem> at about a second of self time in each of them, followed by
# <iomanip>, <sstream>, <chrono> and <cmath>. A header that pulls one of those into thirty translation
# units it does not need is the cheapest compiler-time bug there is, and it is invisible in review
# because nobody reads the include list of a file they did not change.
#
# This is not a general include-what-you-use: it flags only the expensive headers, only when no symbol
# from that header appears anywhere in the file, and only in first-party headers (a .cpp that includes
# <fstream> and never uses it costs one translation unit; a header costs every one that includes it).
#
# Exit status: 0 when every heavy include is used, 1 when at least one is not.
set -uo pipefail
cd "$(dirname "$0")/.."
list_only=0
dirs=()
for arg in "$@"; do
    case "$arg" in
    --list) list_only=1 ;;
    -h | --help) sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) dirs+=("$arg") ;;
    esac
done
[ "${#dirs[@]}" -gt 0 ] || dirs=(src apps)

python3 - "${dirs[@]}" "$list_only" <<'PY'
import os, re, sys

dirs, list_only = sys.argv[1:-1], sys.argv[-1] == "1"
# header -> symbols that mean it is used. Chosen to be the things people actually write, not everything
# the header declares: a false "unused" that breaks the build is worse than a missed saving.
HEAVY = {
    "filesystem": [r"std::filesystem", r"\bfilesystem::", r"\bcreate_director", r"\bremove_all"],
    "fstream": [r"\bifstream\b", r"\bofstream\b", r"\bfstream\b"],
    "sstream": [r"\bstringstream\b", r"\bostringstream\b", r"\bistringstream\b"],
    "iostream": [r"std::cout", r"std::cerr", r"std::cin\b"],
    "chrono": [r"std::chrono", r"\bchrono::"],
    "thread": [r"std::thread\b", r"std::jthread", r"\bthis_thread"],
    "mutex": [r"std::mutex\b", r"lock_guard", r"unique_lock", r"shared_mutex", r"condition_variable"],
    "regex": [r"std::regex", r"regex_match", r"regex_search", r"regex_replace"],
    "random": [r"\bmt19937", r"uniform_int", r"uniform_real", r"normal_distribution"],
    "format": [r"std::format", r"std::vformat"],
    "iomanip": [r"\bsetw\b", r"\bsetprecision", r"\bsetfill", r"\bsetiosflags"],
    "numeric": [r"std::accumulate", r"std::iota\b", r"inner_product", r"partial_sum"],
    "complex": [r"std::complex"],
    "cmath": [r"std::(isnan|isfinite|sqrt|pow|exp|log|floor|ceil|abs|fabs|round|hypot|erf|tgamma)\b",
              r"\bstd::(min|max)\("],
    "algorithm": [r"std::(sort|find|count|lower_bound|upper_bound|stable_sort|partial_sort|transform|"
                  r"accumulate|clamp|min_element|max_element|unique|reverse|fill|copy|remove_if|any_of|"
                  r"all_of|none_of|min|max|swap|exchange|equal_range|rotate|partition|includes|"
                  r"set_intersection|set_union|merge|shuffle|next_permutation)\b"],
    "map": [r"std::map\b", r"std::multimap"],
    "unordered_map": [r"std::unordered_map", r"std::unordered_multimap"],
    "set": [r"std::set\b", r"std::multiset"],
    "deque": [r"std::deque\b"],
    "list": [r"std::list\b"],
}

findings = []
for root in dirs:
    for base, _, files in os.walk(root):
        for name in sorted(files):
            if not name.endswith((".hpp", ".h")):
                continue
            path = os.path.join(base, name)
            text = open(path, encoding="utf-8", errors="replace").read()
            # Comments and the include lines themselves do not use a header: without this, `#include
            # <fstream>` counts as a use of `fstream` and the audit stays silent about the files it is
            # supposed to find.
            body = re.sub(r"^\s*//.*$", "", text, flags=re.M)
            body = re.sub(r"^\s*#\s*include.*$", "", body, flags=re.M)
            for header, symbols in HEAVY.items():
                # The include has to be looked for in the whole file; it was just stripped from body.
                if not re.search(r"#include\s*<" + header + r">", text):
                    continue
                if not any(re.search(sym, body) for sym in symbols):
                    findings.append((path, header))

for path in sorted({p for p, _ in findings}):
    headers = ", ".join(f"<{h}>" for p, h in findings if p == path)
    print(f"  {path}: includes {headers} and uses nothing from it")
if not findings:
    print("include_audit: every heavy include in a first-party header is used")
    raise SystemExit(0)
print(f"include_audit: {len(findings)} unused heavy include(s) in {len({p for p, _ in findings})} header(s)")
raise SystemExit(1)
PY
