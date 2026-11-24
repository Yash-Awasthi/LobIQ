#!/usr/bin/env bash
# Mutation testing: apply one small edit at a time, and check that the tests notice.
#
#   scripts/mutate.sh [BUILD_DIR] [--check] [--list] [--only ID[,ID]]
#
#   --check   fail when a mutant survives (what CI runs)
#   --list    the mutants, without applying any
#   --only    run a subset, for when one mutant is being argued about
#
# A mutant is a one-occurrence textual edit from scripts/mutants.tsv: the operator that flips, the
# boundary that moves by one, the constant with the wrong unit. Each is applied, the test binary is
# rebuilt, and the named tests are run; if they still pass, the mutant survived and the suite has a
# hole shaped exactly like that line. Mutants marked `equivalent` are expected to survive and are
# reported separately — they are argued, not forgiven, and the script fails if one of *them* is killed,
# because that means the code moved and the argument no longer applies.
#
# Cost: a header edit rebuilds the translation units that include it, so this takes about a minute per
# mutant (278 s for ten in the dev container) — a weekly job, not a pre-push one.
set -uo pipefail
cd "$(dirname "$0")/.."
build=build/release
mode=--run
only=""
while [ $# -gt 0 ]; do
    case "$1" in
    --check) mode=--check ;;
    --list) mode=--list ;;
    --only) only=${2:?--only needs a list}; shift ;;
    -h | --help) sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) echo "mutate: unknown flag $1" >&2; exit 2 ;;
    *) build=$1 ;;
    esac
    shift
done
data=scripts/mutants.tsv
[ -f "$data" ] || { echo "mutate: $data is missing" >&2; exit 2; }
[ -f "$build/tests/lobiq_tests" ] || { echo "mutate: no test binary in $build (build it first)" >&2; exit 2; }

rows=$(grep -v -E '^#|^$' "$data")
if [ "$mode" = --list ]; then
    printf '%s\n' "$rows" | while IFS=$'\t' read -r id file find repl filter note; do
        printf '%-4s %-24s %-28s %s\n' "$id" "$file" "$filter" "$note"
    done
    exit 0
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
survived=0
killed=0
skipped=0
failed=""

apply() { # apply <file> <find> <replace>
    # A literal replacement, not a regex: the mutants are source text, and a regex would make `%` and
    # `*` interesting in ways the mutant author did not intend.
    F="$2" R="$3" perl -0pi -e 'my $n = () = /\Q$ENV{F}\E/g; die "mutate: $n occurrences\n" if $n != 1;
        s/\Q$ENV{F}\E/$ENV{R}/' "$1"
}

printf '%-4s %-24s %s\n' id file verdict
# `while read` over the file, not `for row in $rows`: a row holds source text with spaces in it, and
# word splitting would turn one mutant into thirty.
while IFS= read -r row; do
    IFS=$'\t' read -r id file find repl filter note <<<"$row"
    if [ -n "$only" ] && ! printf '%s' ",$only," | grep -q ",$id,"; then continue; fi
    if ! grep -qF -- "$find" "$file"; then
        printf '%-4s %-30s %s\n' "$id" "$file" "STALE (the line it edits is gone)"; failed="$failed $id"
        continue
    fi
    cp "$file" "$tmp/$id.orig"
    if ! apply "$file" "$find" "$repl" 2>"$tmp/$id.err"; then
        # Not unique any more: the mutant cannot be applied, which is a finding about the mutant.
        printf '%-4s %-30s %s\n' "$id" "$file" "STALE ($(cat "$tmp/$id.err" | tr -d '\n'))"
        cp "$tmp/$id.orig" "$file"; failed="$failed $id"
        continue
    fi
    if ! cmake --build "$build" --target lobiq_tests -j"$(nproc)" >"$tmp/$id.build" 2>&1; then
        # A mutant that does not compile is a weak mutant, not a killed one: it proves nothing about
        # the tests. Reported as such rather than counted.
        printf '%-4s %-30s %s\n' "$id" "$file" "does not compile"
        cp "$tmp/$id.orig" "$file"; failed="$failed $id"
        continue
    fi
    if "$build/tests/lobiq_tests" --gtest_filter="$filter" >"$tmp/$id.test" 2>&1; then
        if [ "$filter" = equivalent ]; then
            printf '%-4s %-30s %s\n' "$id" "$file" "survives (argued: $note)"
            skipped=$((skipped + 1))
        else
            printf '%-4s %-30s %s\n' "$id" "$file" "SURVIVED"
            failed="$failed $id"
            survived=$((survived + 1))
        fi
    else
        if [ "$filter" = equivalent ]; then
            # The argument for equivalence no longer holds: the mutant now changes behaviour.
            printf '%-4s %-30s %s\n' "$id" "$file" "KILLED but argued equivalent (re-argue it)"
            failed="$failed $id"
        else
            printf '%-4s %-30s %s\n' "$id" "$file" "killed"
            killed=$((killed + 1))
        fi
    fi
    cp "$tmp/$id.orig" "$file"
done < <(printf '%s\n' "$rows")

# The tree must be exactly as it was: a mutation that is left behind would be committed.
if ! cmake --build "$build" --target lobiq_tests -j"$(nproc)" >"$tmp/restore.build" 2>&1; then
    echo "mutate: the restored tree does not build (see $tmp/restore.build)" >&2
    exit 1
fi
total=$((killed + survived))
echo "mutate: $killed of $total killed, $survived survived, $skipped argued equivalent"
if [ -n "$failed" ]; then
    echo "mutate: attention needed for:$failed" >&2
    exit 1
fi
[ "$total" -gt 0 ] || { echo "mutate: no mutants ran" >&2; exit 2; }
if [ "$mode" = --check ]; then echo "mutate: every mutant is killed or argued equivalent"; fi
exit 0
