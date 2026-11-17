#!/usr/bin/env bash
# The ledger: every number this repository asserts, with the command that produces it, the data it
# came from, the file where it is published, and the commit at which it was true.
#
#   findings.sh            print it as a Markdown table
#   findings.sh --write    write docs/results/findings.md from the TSV
#   findings.sh --check    re-run every row that has a command, and fail when one stops reproducing
#
# --check is honest only where the data is deterministic: the synthetic day (gen_day seed 7, lossless
# ingest) replays to the same messages and the same BBO hash every time, so a number moving means the
# code moved. Rows measured on a real Nasdaq day cannot be re-run without the 17.9 GB download, and
# they say so by carrying no command.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
ledger=${LOBIQ_LEDGER:-$root/docs/results/findings.tsv}  # override: a CRLF copy must render the same table
md="$root/docs/results/findings.md"
bin=${LOBIQ_BIN:-}
if [ -z "$bin" ]; then
    for c in "$root/bin" "$root/build/native/apps" "$root/build/release/apps"; do
        [ -x "$c/itch_bestex" ] && { bin=$c; break; }
    done
fi
mode=${1:---print}
[ $# -gt 0 ] && shift
case "$mode" in -h | --help) sed -n '2,12p' "$0" | sed 's/^# \?//'; exit 0 ;; esac
[ -f "$ledger" ] || { echo "findings: no ledger at $ledger" >&2; exit 2; }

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
    {
        echo "# The ledger"
        echo
        echo "Every number this repository asserts, and how to check it. \`scripts/findings.sh --check\`"
        echo "re-runs the rows whose data is the deterministic synthetic day and fails when one stops"
        echo "reproducing; a row with no command in the source TSV (\`docs/results/findings.tsv\`) was"
        echo "measured on a real Nasdaq day and cannot be re-run without the download. The point of the"
        echo "table is that a claim without a command and a commit is not a claim."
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
    while IFS=$'\t' read -r id claim data want where commit proof; do
        [ "$id" = id ] && continue
        [ -n "$id" ] || continue
        proof=${proof%$'\r'}  # CRLF ledger: the last field is the one that carries the CR
        if [ -z "$proof" ] || [ "$proof" = "-" ]; then
            printf 'skip  %-16s no command (measured on a real day)\n' "$id"
            skip=$((skip + 1))
            continue
        fi
        cmd=${proof//@BIN@/$bin}
        cmd=${cmd//@STORE@/$store}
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
*)
    echo "findings: unknown option $mode (try --print, --write or --check)" >&2
    exit 2
    ;;
esac
