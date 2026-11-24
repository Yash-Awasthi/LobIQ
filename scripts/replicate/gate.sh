#!/usr/bin/env bash
# rebuilds: the gate table's instruction, event and digest columns by building the doc's commit and
# re-measuring every row under cachegrind, as the doc's own +/-1 % gate defines them.
source "$(dirname "$0")/lib.sh"
need_doc
cmd=$(hdr command)
raw=$(hdr raw)
[ -n "$cmd" ] || fail "the result-header has no command: field"
[ -n "$raw" ] || fail "the result-header has no raw: field"
say "header command: $cmd"
say "header raw: $raw"

case "$cmd" in
scripts/bench_gate.sh*) ;;
*) fail "the header command is not scripts/bench_gate.sh: $cmd" ;;
esac
[ -f "$raw" ] || fail "the gate baseline $raw named by raw: is missing"

# The table is the baseline snapshot, so the tree to build is the tree that wrote it. The header
# commit is the doc's own statement of that tree; the raw file's last commit is the fallback. The
# doc's "- build:" line is the last fallback: in gate.md it still names an earlier commit whose
# gate.tsv differs from the published baseline, so preferring it would re-measure the wrong table.
pinned=$(hdr commit)
[ -n "$pinned" ] || pinned=$(git log -1 --format='%h' -- "$raw" 2>/dev/null)
[ -n "$pinned" ] || pinned=$(sed -n 's/^- build: .*commit \([0-9a-f]\{7,40\}\).*/\1/p' "$doc" | head -1)
[ -n "$pinned" ] || fail "the doc names neither a header commit, a raw: commit nor a build commit"
say "building the table's own tree: commit $pinned"

# The doc's table is the baseline: workloads, instructions, events, instr/event and digest. The
# ns/event column is published and explicitly never gated, so it is the one column not compared.
rows=0
while IFS=$'\t' read -r name instr ev digest; do
    [ -n "$name" ] || continue
    rows=$((rows + 1))
    line=$(block "$doc" 1 | awk -F'|' -v n="$name" '
        { c = $2; gsub(/^ +| +$/, "", c) }
        c == n { print; exit }')
    [ -n "$line" ] || fail "the doc's gate table has no row '$name'"
    cell() { printf '%s\n' "$line" | awk -F'|' -v k="$1" '{ v = $k; gsub(/^ +| +$/, "", v); print v }'; }
    d_instr=$(cell 3 | tr -d ',')
    d_ev=$(cell 4)
    d_per=$(cell 5)
    d_digest=$(cell 7)
    [ "$d_instr" = "$instr" ] || fail "'$name' instructions: doc says $d_instr, $raw says $instr"
    if [ -z "$ev" ]; then
        [ "$d_ev" = "-" ] && [ "$d_per" = "-" ] ||
            fail "'$name' has no event count in $raw but the doc prints $d_ev / $d_per"
    else
        [ "$d_ev" = "$ev" ] || fail "'$name' events: doc says $d_ev, $raw says $ev"
        per=$(awk -v i="$instr" -v e="$ev" 'BEGIN { printf "%.2f", i / e }')
        [ "$d_per" = "$per" ] || fail "'$name' instr/event: doc says $d_per, $raw gives $per"
    fi
    if [ -z "$digest" ]; then
        [ "$d_digest" = "-" ] || fail "'$name' has no digest in $raw but the doc prints $d_digest"
    else
        [ "$d_digest" = "$digest" ] || fail "'$name' digest: doc says $d_digest, $raw says $digest"
    fi
done <"$raw"
say "gate table: $rows rows match $raw (instructions, events, instr/event, digest); ns/event is ungated by the doc and not compared"

if [ "$dry" = 1 ]; then
    git cat-file -e "$pinned^{commit}" 2>/dev/null ||
        skip "needs commit $pinned (the tree that wrote $raw); it is not in this clone"
    vcpkg=${VCPKG_ROOT:-/opt/vcpkg}
    installed=${VCPKG_INSTALLED_DIR:-/opt/vcpkg_installed}
    [ -f "$vcpkg/scripts/buildsystems/vcpkg.cmake" ] ||
        skip "needs the vcpkg toolchain at $vcpkg/scripts/buildsystems/vcpkg.cmake to build commit $pinned"
    [ -d "$installed" ] ||
        skip "needs the installed vcpkg packages at $installed to build commit $pinned"
    say "ready: baseline $raw and a build of $pinned"
    exit 0
fi

need_cmd valgrind valgrind
gb=$(build_commit "$pinned" gen_day ingest checkpoint book_replay itch_backtest \
    itch_mlofi itch_hawkes itch_surveil itch_bestex pm_live) || exit $?
src=$work/src-$pinned
cmp -s "$src/$raw" "$raw" ||
    fail "commit $pinned's $raw is not the doc's baseline; the table and the build do not belong together"

# The store bench_gate.sh builds is a gen_day/ingest store: keep it under LOBIQ_DATA, never the
# repository and never the shared /build/data.
[ -d "$data" ] || skip "no data directory $data to hold the synthetic store"
sig=$(mktemp -d "$data/.replicate-tmp.XXXXXX") || skip "cannot create a temp dir under $data"
made+=("$sig")

# Run the pinned tree's own script against the pinned build: its gate_rows.tsv and gate.tsv are the
# ones the table was made with, so a row added or reordered after the doc cannot pass silently.
(
    cd "$src" || exit 1
    TMPDIR="$sig" bash scripts/bench_gate.sh "$gb" --check
) >"$work/check.log" 2>&1
rc=$?
if [ "$rc" != 0 ]; then
    cat "$work/check.log" >&2
    fail "bench_gate.sh --check on a build of $pinned moved a row beyond the doc's 1% or changed a digest"
fi
grep -q 'all rows within .*% and every digest unchanged' "$work/check.log" ||
    fail "bench_gate.sh --check exited 0 without the gate's success line"
say "a build of $pinned re-measured every row within the doc's 1% and every digest unchanged"
say "gate table rebuilt from commit $pinned and $raw"
