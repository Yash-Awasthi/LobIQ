#!/usr/bin/env bash
# support_matrix.sh -- assert the README support matrix matches the CI matrix.
#
# Usage:
#   scripts/support_matrix.sh [--check]   default: --check
#   scripts/support_matrix.sh -h|--help
#
# Reads the build and windows jobs in .github/workflows/ci.yml and the
# "### Support matrix" table in README.md. Both sides are reduced to one
# line per OS/compiler/preset triple:
#
#   ci|ubuntu-24.04|gcc-13|release
#   readme|ubuntu-24.04|gcc-13|release
#
# Exit 0 when the two lists match, 1 on drift (each missing triple is
# named), 2 when the inputs cannot be parsed or the arguments are wrong.
# Only the CI rows of the README table count: a "Where it is checked" cell
# must start with .github/workflows/ci.yml, so the floor, CPU and kernel
# rows are ignored by construction.
set -uo pipefail

usage() {
    cat <<'EOF'
Usage: scripts/support_matrix.sh [--check]
       scripts/support_matrix.sh -h|--help

Compares the README "### Support matrix" table with the CI matrix in
.github/workflows/ci.yml, one OS/compiler/preset triple per line.

  --check   assert the two match (the default); exit 1 on drift, 2 when a
            file cannot be parsed
  -h, --help  print this text
EOF
}

mode=check
case "${1-}" in
    ""|--check) mode=check ;;
    -h|--help) usage; exit 0 ;;
    *)
        printf 'support_matrix: unknown argument: %s\n' "$1" >&2
        usage >&2
        exit 2
        ;;
esac

root=$(cd "$(dirname "$0")/.." && pwd)
ci="$root/.github/workflows/ci.yml"
readme="$root/README.md"

for f in "$ci" "$readme"; do
    if [ ! -f "$f" ]; then
        printf 'support_matrix: missing file: %s\n' "$f" >&2
        exit 2
    fi
done

for tool in awk; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        printf 'support_matrix: missing tool: %s\n' "$tool" >&2
        exit 2
    fi
done

# One awk pass over both files: ci.yml first (NR==FNR), README second.
awk '
function trim(s) {
    gsub(/^[ \t\r]+/, "", s)
    gsub(/[ \t\r]+$/, "", s)
    return s
}

NR == FNR {
    # jobs live at two-space indent under "jobs:"; anything at column 0 ends them
    if ($0 ~ /^[A-Za-z_]/) { job = ""; next }
    if ($0 ~ /^  [A-Za-z0-9_-]+:/) {
        job = $0
        sub(/^  /, "", job)
        sub(/:.*/, "", job)
        next
    }
    if (job == "build") {
        if ($0 ~ /^    runs-on:/) {
            v = $0
            sub(/^    runs-on:[ \t]*/, "", v)
            gsub(/["\047]/, "", v)
            build_runs = trim(v)
        } else if ($0 ~ /\{/ && $0 ~ /name:/ && $0 ~ /preset:/) {
            n = ""
            p = ""
            if (match($0, /name:[ \t]*[^,}]+/)) {
                n = substr($0, RSTART, RLENGTH)
                sub(/^name:[ \t]*/, "", n)
                n = trim(n)
            }
            if (match($0, /preset:[ \t]*[^,}]+/)) {
                p = substr($0, RSTART, RLENGTH)
                sub(/^preset:[ \t]*/, "", p)
                p = trim(p)
            }
            if (n != "" && p != "") {
                nrows++
                row_name[nrows] = n
                row_preset[nrows] = p
            }
        }
    } else if (job == "windows") {
        if ($0 ~ /^    runs-on:/) {
            v = $0
            sub(/^    runs-on:[ \t]*/, "", v)
            gsub(/["\047]/, "", v)
            win_runs = trim(v)
        }
        if ($0 ~ /cmake --preset release/) { win_preset = "release" }
    }
    next
}

# README: rows between the "### Support matrix" heading and the next blank line
{
    if ($0 ~ /^### Support matrix[ \t\r]*$/) { in_table = 1; seen = 0; next }
    if (in_table && $0 ~ /^[ \t\r]*$/) { if (seen) in_table = 0; next }
    if (!in_table) next
    if ($0 !~ /^[ \t]*\|/) next
    nc = split($0, cell, "|")
    if (nc < 6) next
    seen = 1
    os = trim(cell[2])
    cc = trim(cell[3])
    ps = trim(cell[4])
    wh = trim(cell[5])
    if (os == "OS" || os ~ /^-+$/) next
    if (wh !~ /^\.github\/workflows\/ci\.yml/) next
    if (os == "" || cc == "" || ps == "") next
    np = split(ps, preset, ",")
    for (i = 1; i <= np; i++) {
        p = trim(preset[i])
        if (p != "") { rd[os "|" cc "|" p] = 1 }
    }
}

END {
    if (nrows == 0 || build_runs == "") {
        print "support_matrix: cannot parse the build matrix in .github/workflows/ci.yml" > "/dev/stderr"
        exit 2
    }
    if (win_runs == "" || win_preset == "") {
        print "support_matrix: cannot parse the windows job in .github/workflows/ci.yml" > "/dev/stderr"
        exit 2
    }
    for (i = 1; i <= nrows; i++) {
        ci[build_runs "|" row_name[i] "|" row_preset[i]] = 1
    }
    ci[win_runs "|msvc|" win_preset] = 1

    nk = 0
    for (t in ci) { keys[++nk] = t }
    for (t in rd) { if (!(t in ci)) keys[++nk] = t }

    # insertion sort, so the output needs no external sort
    for (i = 2; i <= nk; i++) {
        v = keys[i]
        j = i - 1
        while (j >= 1 && keys[j] > v) { keys[j + 1] = keys[j]; j-- }
        keys[j + 1] = v
    }

    for (i = 1; i <= nk; i++) { if (keys[i] in ci) print "ci|" keys[i] }
    for (i = 1; i <= nk; i++) { if (keys[i] in rd) print "readme|" keys[i] }

    drift = 0
    matched = 0
    for (i = 1; i <= nk; i++) {
        t = keys[i]
        if ((t in ci) && (t in rd)) {
            matched++
        } else if (!(t in rd)) {
            print "support_matrix: missing from README: " t
            drift = 1
        } else {
            print "support_matrix: missing from CI: " t
            drift = 1
        }
    }
    if (drift) { exit 1 }
    print "support_matrix: " matched " rows match .github/workflows/ci.yml"
    exit 0
}
' "$ci" "$readme"
