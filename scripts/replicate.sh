#!/usr/bin/env bash
# One replication script per result document: one command rebuilds the table from the stored days.
#
#   scripts/replicate.sh --list          doc, script and what it rebuilds, one line each
#   scripts/replicate.sh --run NAME      run one doc's script (NAME is a doc or script basename)
#   scripts/replicate.sh --all           run every script, continue past skips, print a summary
#   scripts/replicate.sh --check         every docs/results/*.md has an executable script that
#                                        passes `bash -n`, and a dry run of each prerequisite
#
# Each scripts/replicate/<doc>.sh reads its own doc's result-header: the command: field is what it
# runs and the raw: field names the data. It exits 0 when the rebuilt table matches the doc, 77 when
# this host cannot run it (and says exactly what is missing), and 1 when it ran and disagreed.
# --check counts a 77 as a skip, never as a pass. README.md is the index, not a result, and has no
# script.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

dir=scripts/replicate
mode=${1:-}
case "$mode" in
--list | --run | --all | --check) shift || true ;;
-h | --help)
    sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'
    exit 0
    ;;
*)
    echo "replicate: usage: scripts/replicate.sh --list|--run NAME|--all|--check" >&2
    exit 2
    ;;
esac

docs=()
for d in docs/results/*.md; do
    [ "$(basename "$d")" = README.md ] && continue
    [ -f "$d" ] && docs+=("$d")
done

script_for() { printf '%s/%s.sh\n' "$dir" "$(basename "$1" .md)"; }
describe() { sed -n 's/^# rebuilds: //p' "$1" | head -1; }

case "$mode" in
--list)
    for d in "${docs[@]}"; do
        s=$(script_for "$d")
        if [ -f "$s" ]; then
            printf '%-30s %-38s %s\n' "$(basename "$d")" "$s" "$(describe "$s")"
        else
            printf '%-30s %-38s %s\n' "$(basename "$d")" "(missing)" "no replication script"
        fi
    done
    ;;
--run)
    arg=${1:-}
    [ -n "$arg" ] || { echo "replicate: --run needs a doc or script name" >&2; exit 2; }
    arg=${arg%.md}
    arg=${arg%.sh}
    arg=${arg##*/}
    s="$dir/$arg.sh"
    [ -f "$s" ] || { echo "replicate: no such script: $s" >&2; exit 2; }
    bash "$s"
    ;;
--all)
    pass=0 skip=0 fail=0 total=0
    for d in "${docs[@]}"; do
        total=$((total + 1))
        s=$(script_for "$d")
        b=$(basename "$d" .md)
        if [ ! -f "$s" ]; then
            printf 'replicate: FAIL %s (no script)\n' "$b"
            fail=$((fail + 1))
            continue
        fi
        bash "$s"
        rc=$?
        case "$rc" in
        0)
            printf 'replicate: PASS %s\n' "$b"
            pass=$((pass + 1))
            ;;
        77)
            printf 'replicate: SKIP %s (77, cannot run here)\n' "$b"
            skip=$((skip + 1))
            ;;
        *)
            printf 'replicate: FAIL %s (exit %d)\n' "$b" "$rc"
            fail=$((fail + 1))
            ;;
        esac
    done
    printf 'replicate: all: %d doc(s): %d pass, %d skip, %d fail\n' "$total" "$pass" "$skip" "$fail"
    [ "$fail" -eq 0 ]
    ;;
--check)
    missing=0 notexec=0 syntax=0 ready=0 skip=0 fail=0 total=0
    errf=$(mktemp "${TMPDIR:-/tmp}/lobiq-replicate-check.XXXXXX")
    trap 'rm -f "$errf"' EXIT
    for d in "${docs[@]}"; do
        total=$((total + 1))
        s=$(script_for "$d")
        b=$(basename "$d" .md)
        if [ ! -f "$s" ]; then
            echo "replicate: $b: no script at $s" >&2
            missing=$((missing + 1))
            continue
        fi
        if [ ! -x "$s" ]; then
            echo "replicate: $b: $s is not executable" >&2
            notexec=$((notexec + 1))
        fi
        if ! bash -n "$s" 2>"$errf"; then
            echo "replicate: $b: $s fails bash -n: $(cat "$errf")" >&2
            syntax=$((syntax + 1))
            continue
        fi
        out=$(REPLICATE_DRY=1 bash "$s" 2>&1)
        rc=$?
        case "$rc" in
        0) ready=$((ready + 1)) ;;
        77) skip=$((skip + 1)) ;;
        *)
            echo "$out" >&2
            echo "replicate: $b: dry run exited $rc" >&2
            fail=$((fail + 1))
            ;;
        esac
    done
    printf 'replicate: check: %d doc(s), %d script(s), %d missing, %d not executable, %d syntax error(s), %d ready, %d skip, %d fail\n' \
        "$total" "$((total - missing))" "$missing" "$notexec" "$syntax" "$ready" "$skip" "$fail"
    [ "$missing" -eq 0 ] && [ "$notexec" -eq 0 ] && [ "$syntax" -eq 0 ] && [ "$fail" -eq 0 ]
    ;;
esac
