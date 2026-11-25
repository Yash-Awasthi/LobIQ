#!/usr/bin/env bash
# The toolchain floor is a claim about every machine that builds this tree, so it gets a record.
#
#   scripts/toolchain.sh --check | --write "note" | --list
#
#   --check          fail when a tool here is older than the floor the tree promises, when the floor
#                    moved without a new measurement, or when the record is more than 180 days old
#   --write "note"   measure this machine and record it in docs/results/toolchain.tsv
#   --list           print the record
#
# The floor lives in two documents and both are read here rather than retyped: CMakeLists.txt's
# cmake_minimum_required, and README's "Needs GCC 13 or Clang 18 or newer, CMake 3.28+". A floor stated
# in three places and measured in none is how a reader on Ubuntu 22.04 finds out from a compile error
# instead of from the README.
#
# What this holds: the numbers are in the tree, this machine can meet them, and somebody looked at the
# record recently. What it cannot hold: that the floor is *right*. Raising CMake above 3.28 would break
# the apt path on Ubuntu 24.04 — the path the container and the CI image both take — and neither CMake
# 3.29 nor 3.31 has a feature this build uses, so the useful answer is a floor that is checkable rather
# than a newer number.
set -uo pipefail
cd "$(dirname "$0")/.."
mode=--check
note=""
while [ $# -gt 0 ]; do
    case "$1" in
    --check) mode=--check ;;
    --list) mode=--list ;;
    --write) mode=--write; note=${2:?--write needs a note, and the note is the point}; shift ;;
    -h | --help) sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "toolchain: unknown argument $1" >&2; exit 2 ;;
    esac
    shift
done
record=docs/results/toolchain.tsv

# One python block measures, parses the floor out of the documents, and does the comparison, because
# "3.100 < 3.28" is what a shell string compare says and it is the kind of wrong that hides a real
# failure for a year.
toolchain_py() {
    python3 - "$@" <<'PY'
import re, subprocess, sys

mode, record_path = sys.argv[1], sys.argv[2]


def first_line(*cmd):
    try:
        out = subprocess.run(cmd, capture_output=True, text=True, timeout=60)
    except Exception:
        return ""
    text = (out.stdout or "") + (out.stderr or "")
    return text.splitlines()[0] if text.strip() else ""


def pick(text, pattern):
    m = re.search(pattern, text)
    return m.group(1) if m else ""


cmake_lists = open("CMakeLists.txt", encoding="utf-8").read()
readme = open("README.md", encoding="utf-8").read()
studio = open("studio/test_studio.py", encoding="utf-8").read()

# tool -> (required version or "" for presence-only, where the requirement is written down)
required = {
    "cmake": (pick(cmake_lists, r"cmake_minimum_required\(VERSION\s+([0-9.]+)"), "CMakeLists.txt"),
    "gcc": (pick(readme, r"Needs GCC (\d+)"), "README.md"),
    "clang": (pick(readme, r"Clang (\d+)"), "README.md"),
    "python3": (pick(studio, r"Python (3\.\d+)\+"), "the studio runner"),
    "ninja": ("", "the presets' generator"),
}
measured = {
    "cmake": pick(first_line("cmake", "--version"), r"cmake version ([0-9.]+)"),
    "gcc": pick(first_line("g++", "--version"), r"(\d+\.\d+\.\d+)"),
    "clang": (pick(first_line("clang++", "--version"), r"version ([0-9.]+)")
              or pick(first_line("clang++-18", "--version"), r"version ([0-9.]+)")),
    "python3": pick(first_line("python3", "--version"), r"Python ([0-9.]+)"),
    "ninja": pick(first_line("ninja", "--version"), r"([0-9.]+)"),
}
rows = [(tool, required[tool][0] or "-", measured[tool] or "-", required[tool][1])
        for tool in ("cmake", "gcc", "clang", "python3", "ninja")]


def parts(v):
    return tuple(int(p) for p in re.findall(r"\d+", v))


def below(have, want):
    if not want.strip("-"):
        return have in ("", "-")          # presence-only: missing is the failure
    if have in ("", "-"):
        return True                        # required and not installed
    a, b = list(parts(have)), list(parts(want))
    a += [0] * (len(b) - len(a))
    b += [0] * (len(a) - len(b))
    return tuple(a) < tuple(b)             # 18 satisfies 18.1.3; 3.100 is newer than 3.28


def print_rows():
    for tool, want, have, source in rows:
        print(f"{tool}\t{want}\t{have}\t{source}")


if mode in ("rows", "--list-to-stdout"):
    print_rows()
    raise SystemExit(0)

if mode == "write-rows":
    print_rows()
    raise SystemExit(0)

if mode == "check":
    problems = []
    for tool, want, have, source in rows:
        if below(have, want):
            if want.strip("-"):
                problems.append(f"  {tool}: this machine has {have}, the tree promises {want} ({source})")
            else:
                problems.append(f"  {tool}: not installed, and the tree requires it ({source})")
    if record_path == "-":
        for p in problems:
            print(p)
        raise SystemExit(1 if problems else 0)
    try:
        recorded = [line.split("\t") for line in
                    open(record_path, encoding="utf-8").read().splitlines() if line and not line.startswith("#")]
    except FileNotFoundError:
        print(f"toolchain: no {record_path}; run --write with a note once")
        raise SystemExit(2)
    rec = {r[1]: r for r in recorded if len(r) >= 5}
    for tool, want, have, source in rows:
        if tool in rec and rec[tool][2] != want:
            problems.append(f"  {tool}: the record says {rec[tool][2]}, the tree now asks for {want}"
                            f" — run --write with the version you measured")
    for p in problems:
        print(p)
    raise SystemExit(1 if problems else 0)

print(f"toolchain: unknown mode {mode}", file=sys.stderr)
raise SystemExit(2)
PY
}

today=$(date -u +%F)
if [ "$mode" = --list ]; then
    [ -f "$record" ] || { echo "toolchain: no $record; run --write once" >&2; exit 2; }
    toolchain_py rows -
    exit 0
fi

if [ "$mode" = --write ]; then
    rows=$(toolchain_py rows -) || exit 2
    [ -n "$rows" ] || { echo "toolchain: could not measure this machine" >&2; exit 2; }
    {
        printf '# The measured toolchain and the floor the tree promises (scripts/toolchain.sh). Columns:\n'
        printf '# date<TAB>tool<TAB>required<TAB>measured<TAB>where the requirement lives<TAB>note\n'
        printf '%s\n' "$rows" | while IFS=$'\t' read -r tool want have source; do
            printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$today" "$tool" "$want" "$have" "$source" "$note"
        done
    } >"$record"
    printf '%s\n' "$rows" | while IFS=$'\t' read -r tool want have source; do
        printf '  %-8s required %-6s measured %s\n' "$tool" "$want" "$have"
    done
    echo "toolchain: recorded in $record ($note)"
    exit 0
fi

problems=$(toolchain_py check "$record")
status=$?
if [ "$status" != 0 ]; then
    if [ "$status" = 2 ]; then
        echo "toolchain: $problems" >&2
        exit 2
    fi
    echo "toolchain: this machine is below the floor the tree states" >&2
    printf '%s\n' "$problems" >&2
    exit 1
fi
rec_date=$(grep -v '^#' "$record" | head -1 | cut -f1)
if [ "$rec_date" \< "$(date -u -d '-180 days' +%F 2>/dev/null || date -u -v-180d +%F)" ]; then
    echo "toolchain: the record is from $rec_date, more than 180 days ago" >&2
    exit 1
fi
n=$(grep -vc '^#' "$record")
echo "toolchain: $n tools meet the floor the tree states (measured $rec_date, cmake $(grep -v '^#' "$record" | awk -F'\t' '$2=="cmake"{print $4}'))"
exit 0
