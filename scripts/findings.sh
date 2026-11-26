#!/usr/bin/env bash
# The ledger: every number this repository asserts, with the command that produces it, the data it
# came from, the file where it is published, and the commit at which it was true.
#
#   findings.sh              print it as a Markdown table
#   findings.sh --write      write docs/results/findings.md from the TSV
#   findings.sh --check      re-run every row that has a command, and fail when one stops reproducing
#   findings.sh --multi-day  the rows that read real stored days: which stores they need, and whether
#                            those stores are under LOBIQ_DATA ($HOME/data)
#
# --check is honest only where the data is deterministic: the synthetic day (gen_day seed 7, lossless
# ingest) replays to the same messages and the same BBO hash every time, so a number moving means the
# code moved. A real-day row begins its command with `@DAYS@ <store>,<store>`: --check runs it when
# every store named is under LOBIQ_DATA, and otherwise prints a skip that names the store it is
# missing - a skip is never a pass and never a failure. A row with no command at all was measured on a
# real day this repository cannot re-download, and says so by carrying none.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
ledger=${LOBIQ_LEDGER:-$root/docs/results/findings.tsv}  # override: a CRLF copy must render the same table
md="$root/docs/results/findings.md"
data=${LOBIQ_DATA:-$HOME/data}  # where the @DAYS@ stores and @DATA@ point
bin=${LOBIQ_BIN:-}
if [ -z "$bin" ]; then
    for c in "$root/bin" "$root/build/native/apps" "$root/build/release/apps"; do
        [ -x "$c/itch_bestex" ] && { bin=$c; break; }
    done
fi
mode=${1:---print}
[ $# -gt 0 ] && shift
case "$mode" in -h | --help) sed -n '2,16p' "$0" | sed 's/^# \?//'; exit 0 ;; esac
[ -f "$ledger" ] || { echo "findings: no ledger at $ledger" >&2; exit 2; }

# A proof that names stored days carries `@DAYS@ store-a,store-b` in front of a command that reads
# them through `@DATA@`. Splitting it here (not inside the command) is what lets --check skip by name.
days_of() {
    case "$1" in
    "@DAYS@ "*) local rest=${1#@DAYS@ }; printf '%s' "${rest%% *}" ;;
    esac
}

render() {
    echo "| claim | data | result | where | commit |"
    echo "|---|---|---|---|---|"
    awk -F'\t' 'NR > 1 {
        sub(/\r$/, "")  # a ledger edited on Windows would otherwise carry CR into the last column
        gsub(/\|/, "\\|", $2)
        printf "| %s | %s | `%s` | %s | `%s` |\n", $2, $3, $4, $5, $6
    }' "$ledger"
}

case "$mode" in
--print)
    render
    ;;
--write)
    header=
    [ -f "$md" ] && header=$(sed -n '/^<!-- result-header$/,/^-->$/p' "$md")
    {
        echo "# The ledger"
        echo
        [ -n "$header" ] && { printf '%s\n\n' "$header"; }
        echo "Every number this repository asserts, and how to check it. \`scripts/findings.sh --check\`"
        echo "re-runs every row that carries a command and fails when one stops reproducing. A synthetic"
        echo "row runs on the day the checker builds. A real-day row begins its command with"
        echo "\`@DAYS@ <store>,<store>\`: the stores live under \`LOBIQ_DATA\` (\`\$HOME/data\` by default),"
        echo "the command reads them, and when one is absent the row is skipped by name - never a pass,"
        echo "and never a failure. A row with no command at all was measured on a real Nasdaq day this"
        echo "repository cannot re-download, and it says so by carrying none. The point of the table is"
        echo "that a claim without a command and a commit is not a claim."
        echo
        render
        echo
        echo "Regenerate with \`scripts/findings.sh --write\` (or \`lobiq findings --write\`)."
    } >"$md"
    echo "findings: wrote $md"
    ;;
--check)
    [ -n "$bin" ] || { echo "findings: no built tools (cmake --preset release && cmake --build build/release)" >&2; exit 2; }
    store=${LOBIQ_STORE:-}
    tmp=
    if [ -z "$store" ] || [ ! -d "$store" ]; then
        tmp=$(mktemp -d)
        store="$tmp/store-S010725-v50"
        echo "findings: building the synthetic day for the check (gen_day seed 7, 390 minutes)"
        "$bin/gen_day" 7 390 2>/dev/null | "$bin/ingest" "$store" >/dev/null 2>&1 || {
            echo "findings: could not build $store" >&2
            exit 2
        }
    fi
    pass=0 fail=0 skip=0
    while IFS=$'\t' read -r id claim daysrc want where commit proof; do
        [ "$id" = id ] && continue
        [ -n "$id" ] || continue
        proof=${proof%$'\r'}  # CRLF ledger: the last field is the one that carries the CR
        if [ -z "$proof" ] || [ "$proof" = "-" ]; then
            printf 'skip  %-16s no command (measured on a real day)\n' "$id"
            skip=$((skip + 1))
            continue
        fi
        need=$(days_of "$proof")
        if [ -n "$need" ]; then
            prefix="@DAYS@ $need"
            proof=${proof#"$prefix"}
            proof=${proof# }
            missing=
            IFS=, read -r -a stores <<<"$need"
            for s in "${stores[@]}"; do
                [ -d "$data/$s" ] || missing="$missing${missing:+, }$data/$s"
            done
            if [ -n "$missing" ]; then
                printf 'skip  %-16s missing %s\n' "$id" "$missing"
                skip=$((skip + 1))
                continue
            fi
        fi
        cmd=${proof//@BIN@/$bin}
        cmd=${cmd//@STORE@/$store}
        cmd=${cmd//@DATA@/$data}
        out=$(bash -c "$cmd" 2>/dev/null)
        if printf '%s\n' "$out" | grep -qF -- "$want"; then
            printf 'ok    %-16s %s\n' "$id" "$want"
            pass=$((pass + 1))
        else
            printf 'FAIL  %-16s want %s, got: %s\n' "$id" "$want" "$(printf '%s' "$out" | head -2 | tr '\n' ' ')"
            fail=$((fail + 1))
        fi
    done <"$ledger"
    echo "findings: $pass ok, $fail failed, $skip skipped"
    [ "$fail" -eq 0 ] || exit 1
    ;;
--multi-day)
    rows=0 absent=0 ids= missing=
    while IFS=$'\t' read -r id claim daysrc result where commit proof; do
        [ "$id" = id ] && continue
        [ -n "$id" ] || continue
        need=$(days_of "${proof%$'\r'}")
        [ -n "$need" ] || continue
        rows=$((rows + 1))
        ids="$ids${ids:+, }$id"
        gone=
        IFS=, read -r -a stores <<<"$need"
        for s in "${stores[@]}"; do
            [ -d "$data/$s" ] || gone="$gone${gone:+, }$data/$s"
        done
        if [ -n "$gone" ]; then
            absent=$((absent + 1))
            case ", $missing, " in
            *", $gone, "*) ;;
            *) missing="$missing${missing:+, }$gone" ;;
            esac
            printf 'multi-day  %-16s stores %s, missing %s\n' "$id" "$need" "$gone"
        else
            printf 'multi-day  %-16s stores %s, present\n' "$id" "$need"
        fi
    done <"$ledger"
    if [ "$rows" -eq 0 ]; then
        echo "findings: no multi-day rows in the ledger"
    elif [ "$absent" -gt 0 ]; then
        echo "findings: $rows multi-day rows: $ids; missing $missing"
    else
        echo "findings: $rows multi-day rows: $ids; every store present under $data"
    fi
    ;;
*)
    echo "findings: unknown option $mode (try --print, --write, --check or --multi-day)" >&2
    exit 2
    ;;
esac
