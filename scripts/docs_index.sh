#!/usr/bin/env bash
# The docs/exec index, generated and checked.
#
#   scripts/docs_index.sh --write     rewrite the block in docs/exec/INDEX.md
#   scripts/docs_index.sh --check     fail when a document is missing from it, or a row is stale
#
# Why: INDEX.md is the map of the execution layer, and a map with a missing road is worse than no map
# because it is trusted. The hand-written table above the block explains what each file is for; the
# block below it is generated from the folder itself, so a new document cannot be added without
# appearing there, and a renamed or expanded one cannot leave a stale row behind.
#
# What is *not* generated: the prose. A title and a line count are facts about a file; what the file
# means is not, and the hand-written table is where that is argued.
set -uo pipefail
cd "$(dirname "$0")/.."
doc=docs/exec/INDEX.md
mode=${1:---check}
case "$mode" in
    --write | --check) ;;
    -h | --help) sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "docs_index: unknown argument $mode (try --write or --check)" >&2; exit 2 ;;
esac
[ -f "$doc" ] || { echo "docs_index: $doc does not exist" >&2; exit 2; }

# One row per file, sorted by name so that a diff is a real change and not a reordering.
rows() {
    local f title lines
    for f in $(ls docs/exec/*.md | grep -v 'docs/exec/INDEX.md$' | sort); do
        title=$(sed -n 's/^# //p' "$f" | head -1)
        [ -n "$title" ] || title="(no heading)"
        lines=$(wc -l <"$f" | tr -d ' ')
        printf '| %s | %s | %s |\n' "${f#docs/exec/}" "$title" "$lines"
    done
}

generated=$(rows)
begin='<!-- index:begin (scripts/docs_index.sh --write) -->'
end='<!-- index:end -->'

if [ "$mode" = --write ]; then
    block=$(printf '%s\n| File | Title | Lines |\n|---|---|---|\n%s\n%s' "$begin" "$generated" "$end")
    if grep -qF "$begin" "$doc" && grep -qF "$end" "$doc"; then
        # Replace between the markers, so the hand-written prose above and below survives.
        awk -v begin="$begin" -v end="$end" -v block="$block" '
            $0 == begin { print block; skip = 1; next }
            $0 == end && skip { skip = 0; next }
            !skip { print }
        ' "$doc" >"$doc.new" && mv "$doc.new" "$doc"
    else
        { cat "$doc"; printf '\n## Every file in this folder, generated\n\n%s\n' "$block"; } >"$doc.new" &&
            mv "$doc.new" "$doc"
    fi
    echo "docs_index: wrote the block in $doc ($(printf '%s\n' "$generated" | grep -c '^|'))"
    exit 0
fi

grep -qF "$begin" "$doc" || { echo "docs_index: $doc has no generated block; run --write" >&2; exit 1; }
current=$(awk -v begin="$begin" -v end="$end" '
    $0 == begin { on = 1; next }
    $0 == end && on { on = 0; next }
    on { print }
' "$doc")
fail=0
while IFS= read -r line; do
    [ -n "$line" ] || continue
    grep -qxF "$line" <<<"$current" || { echo "docs_index: stale or missing row: $line" >&2; fail=1; }
done <<<"$generated"
while IFS= read -r line; do
    case "$line" in '| File'* | '|---'* | '') continue ;; esac
    grep -qxF "$line" <<<"$generated" || { echo "docs_index: row for a file that is not in docs/exec: $line" >&2; fail=1; }
done <<<"$current"
[ "$fail" = 0 ] || { echo "docs_index: run scripts/docs_index.sh --write" >&2; exit 1; }
echo "docs_index: $(printf '%s\n' "$generated" | grep -c '^|') files, every row current"
