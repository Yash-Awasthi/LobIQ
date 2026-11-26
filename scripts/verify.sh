#!/usr/bin/env bash
# The pre-push gate: one command that does what CI does, in the order that fails fastest.
#
#   scripts/verify.sh                    # build/release, all stages
#   scripts/verify.sh --preset native    # another preset (its own build directory)
#   scripts/verify.sh --demos            # also run the demos, which rewrite out/ (slow)
#   scripts/verify.sh --list             # just show the stages
#
# Stages run in the order below and the script stops at the first failure, because a later stage on a
# broken tree reports the same bug in a less useful form. Each line of the summary says what the stage
# proved, not that it "passed": a green tick from a command that did nothing is how a verify script
# starts lying.
set -uo pipefail
cd "$(dirname "$0")/.."

preset=release
demos=0
list=0
while [ $# -gt 0 ]; do
    case "$1" in
    --preset) preset=${2:?--preset needs a name}; shift 2 ;;
    --demos) demos=1; shift ;;
    --list) list=1; shift ;;
    -h | --help) sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "verify: unknown argument $1 (try --help)" >&2; exit 2 ;;
    esac
done

build="build/$preset"
apps="$build/apps"
[ -d "$build" ] || { echo "verify: no $build; run: cmake --preset $preset" >&2; exit 2; }
secs_since() { echo "$(($(date +%s) - $1))s"; }

stages=""
stage() { # stage <name> <command...>
    local name=$1 || true
    shift
    if [ "$list" = 1 ]; then echo "  $name: $*"; return 0; fi
    printf '== %-26s ' "$name"
    local t0
    t0=$(date +%s)
    local log=${TMPDIR:-/tmp}/verify-$preset-$(echo "$name" | tr ' /' '__').log
    if "$@" >"$log" 2>&1; then
        printf 'ok   %s\n' "$(secs_since "$t0")"
        stages="$stages$name|ok|$(secs_since "$t0")|$*\n"
    else
        printf 'FAIL %s\n' "$(secs_since "$t0")"
        echo "---- $name failed, last 30 lines of $log:"
        tail -n 30 "$log"
        stages="$stages$name|FAIL|$(secs_since "$t0")|$*\n"
        summary
        exit 1
    fi
}

summary() {
    [ "$list" = 1 ] && return 0
    echo
    echo "verify: preset $preset"
    printf '%s' "$stages" | while IFS='|' read -r n r t c; do
        [ -n "$n" ] || continue
        printf '  %-4s %-26s %-6s %s\n' "$r" "$n" "$t" "$c"
    done
}

if [ "$list" = 1 ]; then
    stage build true
    stage suite true
    stage cli-arguments true
    stage security-gates true
    stage docs-index true
    stage diagrams true
    stage ledger true
    stage advertised-counts true
    stage perf-instructions true
    stage parity true
    [ "$demos" = 1 ] && stage demos true
    exit 0
fi

stage "build" cmake --build "$build"
stage "suite" ctest --test-dir "$build" --output-on-failure
stage "cli-arguments" scripts/check_cli.sh "$apps"
# The shape of a tool: one main, exit codes 0/1/2, and a bad argument that names what is wrong.
stage "apps-shape" scripts/apps_shape.sh "$apps"
# Every result document carries the nine fields that make it reproducible.
stage "result-headers" scripts/result_header.sh --check
stage "security-gates" scripts/security_gates.sh
# The scanners need network and ~10 minutes of database download; skip them here and say so, rather
# than pretend the local gate covered the supply chain (CI runs them weekly in security-weekly.yml).
if command -v trivy >/dev/null; then stage "supply-chain" scripts/deps_scan.sh --check; else echo "verify: trivy is not installed; the supply-chain stage ran only in CI"; fi
stage "docs-index" scripts/docs_index.sh --check
# A picture of the source, re-read from it: a diagram left behind is worse than none.
stage "diagrams" scripts/diagrams.sh --check
# A link is a command to the reader: follow it before you ship it.
stage "links" scripts/check_links.sh --check
# The toolchain floor is a claim about every machine that builds this; measure it.
stage "toolchain" scripts/toolchain.sh --check
# An unused heavy include in a header is paid for by every translation unit that includes it.
stage "includes" scripts/include_audit.sh
stage "ledger" scripts/findings.sh --check
stage "advertised-counts" scripts/repo_facts.sh --build "$build" --check
stage "perf-instructions" scripts/bench_gate.sh "$build" --check
if [ "$demos" = 1 ]; then
    stage "demos" scripts/demo/all.sh out
fi
# Parity needs a recorded live session, which only exists after `lobiq live`, so it is the one stage
# that can be absent: it says so instead of passing quietly.
if compgen -G "$HOME/data/pm-live/2*/session.tsv" >/dev/null; then
    stage "parity" env PM_LIVE="$PWD/$apps/pm_live" scripts/check_parity.sh
else
    printf '== %-26s skipped (no ~/data/pm-live/2*/session.tsv; run lobiq live once)\n' "parity"
fi

summary
