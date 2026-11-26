#!/usr/bin/env bash
# The vcpkg baseline is a decision with a date on it.
#
#   scripts/vcpkg_baseline.sh --check | --write "why the bump" | --list
#
#   --check            fail when vcpkg.json's baseline is not the recorded one, when the dependency set
#                      moved without a record, or when the record is more than 120 days old
#   --write "note"     record the baseline in vcpkg.json together with today's date and the note
#   --list             print the record
#
# vcpkg.json pins `builtin-baseline`, so a build either gets audited dependency versions or fails. That
# is the strong half. The weak half is that the pin quietly ages: the C++ dependencies are third-party
# code compiled into every tool, and "we pinned it two years ago" is not the same claim as "we looked at
# it this quarter".
#
# The policy: one bump per quarter, with the dependency diff in the pull request and a full test run
# before it lands. This script is the part of that policy a machine can hold: the record has to exist,
# it has to match vcpkg.json, and it has to be recent enough to have been a decision rather than an
# accident. The rest — reading the diff — is the reviewer's.
set -uo pipefail
cd "$(dirname "$0")/.."
mode=--check
note=""
while [ $# -gt 0 ]; do
    case "$1" in
    --check) mode=--check ;;
    --list) mode=--list ;;
    --write) mode=--write; note=${2:?--write needs a note, and the note is the point}; shift ;;
    -h | --help) sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "vcpkg_baseline: unknown argument $1" >&2; exit 2 ;;
    esac
    shift
done
record=docs/results/vcpkg-baseline.tsv
# python3 rather than sed: vcpkg.json is JSON, and a parser cannot be fooled by a reordering or by a
# dependency that moved onto its own line.
read -r baseline deps < <(python3 - <<'PY'
import json
manifest = json.load(open("vcpkg.json"))
deps = sorted(d.get("name") if isinstance(d, dict) else d for d in manifest["dependencies"])
print(manifest["builtin-baseline"], " ".join(deps))
PY
)
[ -n "$baseline" ] || { echo "vcpkg_baseline: no builtin-baseline in vcpkg.json" >&2; exit 2; }
today=$(date -u +%F)

if [ "$mode" = --list ]; then
    [ -f "$record" ] || { echo "vcpkg_baseline: no $record" >&2; exit 2; }
    grep -v '^#' "$record"
    exit 0
fi

if [ "$mode" = --write ]; then
    {
        printf '# The recorded vcpkg baseline (scripts/vcpkg_baseline.sh). Columns:\n'
        printf '# date<TAB>builtin-baseline<TAB>dependency set<TAB>note\n'
        printf '%s\t%s\t%s\t%s\n' "$today" "$baseline" "$deps" "$note"
    } >"$record"
    echo "vcpkg_baseline: recorded $baseline, ${#deps} characters of dependency list, note: $note"
    exit 0
fi

[ -f "$record" ] || { echo "vcpkg_baseline: no $record; run --write with a note once" >&2; exit 2; }
row=$(grep -v '^#' "$record" | head -1)
rec_date=$(printf '%s' "$row" | cut -f1)
rec_base=$(printf '%s' "$row" | cut -f2)
rec_deps=$(printf '%s' "$row" | cut -f3)
fail=0
if [ "$rec_base" != "$baseline" ]; then
    echo "vcpkg_baseline: vcpkg.json is at $baseline but $record says $rec_base" >&2
    echo "vcpkg_baseline: a bump needs the dependency diff in the PR and 'scripts/vcpkg_baseline.sh --write \"why\"'" >&2
    fail=1
fi
if [ "$rec_deps" != "$deps" ]; then
    echo "vcpkg_baseline: the dependency set changed (recorded: $rec_deps / now: $deps)" >&2
    fail=1
fi
if [ "$rec_date" \< "$(date -u -d '-120 days' +%F 2>/dev/null || date -u -v-120d +%F)" ]; then
    echo "vcpkg_baseline: the record is from $rec_date, more than 120 days ago" >&2
    echo "vcpkg_baseline: the policy is one bump per quarter; bump the baseline and record why" >&2
    fail=1
fi
[ "$fail" = 0 ] || exit 1
echo "vcpkg_baseline: $baseline recorded on $rec_date ($(printf '%s' "$deps" | wc -w | tr -d ' ') dependencies), still inside the quarter"
exit 0
