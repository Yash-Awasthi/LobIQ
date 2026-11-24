#!/usr/bin/env bash
# Every result document says where its numbers came from, in nine fields, and something checks that it does.
#
#   scripts/result_header.sh --check          verify every result document in docs/results carries a header
#   scripts/result_header.sh --stamp          refresh machine/date/commit from this machine, keep the rest
#   scripts/result_header.sh --list           print one line per document: date, commit, command
#
# The block is an HTML comment so it does not interrupt a reader, and it is machine-readable so it can be
# checked:
#
#   <!-- result-header
#   machine: 20-core x86-64 dev container, Ubuntu 24.04, gcc 13.3.0
#   date: 2026-11-25
#   commit: 6339e56
#   seed: 7
#   train: 2025-12-08, 2025-12-09
#   test: 2025-12-10, 2025-12-11
#   chosen: before-test
#   command: lobiq bestex 2025-12-10
#   raw: ~/data/stores/store-S121025-v50 (not in the repository)
#   -->
#
# `seed: none` and `raw: not stored` are allowed and mean what they say - a tool with no seed, or a day
# this repository does not ship. `train: none` and `test: none` say the document reports a measurement,
# a benchmark or a counter and fits no rule; otherwise they record the windows the document states.
# `chosen:` is one of `before-test` (the rule was chosen on data earlier than the test window),
# `after-test-look` (the rule was chosen on data temporally later than the test window, so the test is a
# look rather than a forecast) and `none` (no rule was chosen). A missing field, a date in the future, a
# commit that is not a hash, a command that is empty and a `chosen:` outside those three values are not
# allowed: a result without them is a number nobody can re-derive.
set -uo pipefail
cd "$(dirname "$0")/.."

mode=--check
case "${1:---check}" in
--check) mode=--check ;;
--stamp) mode=--stamp ;;
--list) mode=--list ;;
-h | --help) sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
*) echo "result_header: unknown argument $1" >&2; exit 2 ;;
esac

here_machine() {
    local cpu cores os
    cpu=$(uname -m)
    cores=$(nproc 2>/dev/null || echo '?')
    os=$(sed -n 's/^PRETTY_NAME="\(.*\)"/\1/p' /etc/os-release 2>/dev/null | head -1)
    [ -n "$os" ] || os=$(uname -s)
    printf '%s %s-core, %s, %s' "$cpu" "$cores" "${os:-unknown}" "$(c++ --version 2>/dev/null | head -1 | sed 's/ (.*//')"
}

today=$(date -u +%F)
commit=$(git rev-parse --short HEAD 2>/dev/null || echo unknown)
machine=$(here_machine)
fail=0
# README.md is the index of this folder, not a result: it has no measurement and no header.
files=($(ls docs/results/*.md | grep -v 'docs/results/README.md$'))

for f in "${files[@]}"; do
    block=$(sed -n '/<!-- result-header/,/-->/p' "$f")
    if [ -z "$block" ]; then
        [ "$mode" = --list ] || echo "result_header: $f has no result-header block" >&2
        fail=1
        continue
    fi
    for key in machine date commit seed train test chosen command raw; do
        line=$(printf '%s\n' "$block" | grep -m1 "^$key: ")
        value=${line#*: }
        if [ -z "$line" ] || [ -z "$value" ] || [ "$value" = TODO ]; then
            echo "result_header: $f: the '$key' field is missing or empty" >&2
            fail=1
            continue
        fi
        case "$key" in
        date)
            case "$value" in
            [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) ;;
            *) echo "result_header: $f: date '$value' is not YYYY-MM-DD" >&2; fail=1 ;;
            esac
            if [ "$value" \> "$today" ]; then
                echo "result_header: $f: date $value is in the future" >&2
                fail=1
            fi
            ;;
        commit)
            case "$value" in
            *[!0-9a-f]*) echo "result_header: $f: commit '$value' is not a lowercase hex hash" >&2; fail=1 ;;
            esac
            if [ "${#value}" -lt 7 ] || [ "${#value}" -gt 40 ]; then
                echo "result_header: $f: commit '$value' is not 7 to 40 hex digits" >&2
                fail=1
            fi
            ;;
        chosen)
            case "$value" in
            before-test | after-test-look | none) ;;
            *) echo "result_header: $f: chosen '$value' is not before-test, after-test-look or none" >&2; fail=1 ;;
            esac
            ;;
        command)
            case "$value" in
            TODO* | *TODO*) echo "result_header: $f: command is a placeholder" >&2; fail=1 ;;
            esac
            ;;
        esac
    done
done

if [ "$mode" = --list ]; then
    for f in "${files[@]}"; do
        sed -n '/<!-- result-header/,/-->/p' "$f" |
            awk -v f="$(basename "$f")" -F': ' '/^date: /{d=$2} /^commit: /{c=$2} /^command: /{print f "\t" d "\t" c "\t" $2}'
    done
    exit 0
fi

if [ "$mode" = --stamp ]; then
    for f in "${files[@]}"; do
        grep -q '<!-- result-header' "$f" || { echo "result_header: $f has no block to stamp; write one first" >&2; fail=1; continue; }
        sed -i -e "s|^machine: .*|machine: $machine|" -e "s|^date: .*|date: $today|" -e "s|^commit: .*|commit: $commit|" \
            "$f"
        echo "result_header: stamped $(basename "$f")"
    done
    exit $fail
fi

if [ "$fail" -eq 0 ]; then
    echo "result_header: ${#files[@]} result document(s), nine fields each, dates not in the future"
fi
exit $fail
