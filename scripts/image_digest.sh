#!/usr/bin/env bash
# Base images are pinned by digest and the built images' digests are recorded in the results document.
# This script guards the first and rewrites the second.
#
#   scripts/image_digest.sh --check   every FROM is <name>:<tag>@sha256:..., and that digest is the one the
#                                     registry serves for the tag right now; a floating tag or a stale pin
#                                     fails with exit 1
#   scripts/image_digest.sh --write   replace the built-digest block in docs/results/container-images.md
#                                     with the digest and size of every local lobiq-dev/lobiq-slim tag
#
# Both modes use the docker CLI only (buildx imagetools for the registry, images/inspect for the local
# images); nothing here needs jq, curl or a registry login. Set DOCKER to another CLI to override.
set -uo pipefail
cd "$(dirname "$0")/.."

docker=${DOCKER:-docker}
doc=docs/results/container-images.md
start='<!-- built-digests:start -->'
end='<!-- built-digests:end -->'
repos="lobiq-dev lobiq-slim"

die() { echo "image_digest: $*" >&2; exit 2; }
command -v "$docker" >/dev/null || die "$docker not found on PATH"

pin_check() {  # every FROM line in the two Dockerfiles
    local files=(Dockerfile Dockerfile.dev) f line n=0 bad=0
    local ref stage name pin base remote skip stages=()
    for f in "${files[@]}"; do
        [ -f "$f" ] || die "$f not found"
        stages=()
        while IFS= read -r line; do
            case "$line" in
            FROM\ * | from\ *) ;;
            *) continue ;;
            esac
            # FROM [--platform=...] image [AS name]
            set -- $line
            shift
            while [ $# -gt 0 ] && [ "${1#--}" != "$1" ]; do shift; done
            ref=${1:-}
            name=${3:-}
            # A stage alias (FROM build AS dev) is not an image: skip names declared earlier or scratch.
            skip=0
            for stage in "${stages[@]}"; do [ "$ref" = "$stage" ] && skip=1; done
            [ "$ref" = scratch ] && skip=1
            [ -n "$name" ] && stages+=("$name")
            [ "$skip" = 1 ] && continue
            n=$((n + 1))
            if [ "${ref#*@}" = "$ref" ]; then
                echo "FAIL  $f: $ref is a floating tag, pin it as ${ref}@sha256:<digest>" >&2
                bad=1
                continue
            fi
            base=${ref%@*}
            pin=${ref#*@}
            case "$pin" in
            sha256:*) ;;
            *)
                echo "FAIL  $f: $base is pinned to $pin, not a sha256:<64 hex> digest" >&2
                bad=1
                continue
                ;;
            esac
            if [ "${#pin}" -ne 71 ]; then
                echo "FAIL  $f: $base pin $pin is not 64 hex digits after sha256:" >&2
                bad=1
                continue
            fi
            remote=$("$docker" buildx imagetools inspect "$base" --format '{{.Manifest.Digest}}' 2>/dev/null)
            if [ -z "$remote" ]; then
                echo "FAIL  $f: $base: cannot read the registry digest (network or login)" >&2
                bad=1
                continue
            fi
            if [ "$pin" != "$remote" ]; then
                echo "FAIL  $f: $base is stale: pinned $pin, registry has $remote" >&2
                bad=1
            else
                echo "ok    $f: $base@$pin = registry"
            fi
        done <"$f"
    done
    [ "$n" -gt 0 ] || die "no FROM lines found"
    if [ "$bad" = 1 ]; then
        echo "image_digest: $n FROM pin(s) checked, at least one is floating or stale" >&2
        return 1
    fi
    echo "image_digest: $n FROM pin(s) checked, all pinned and current"
}

local_digest() {  # image ref -> sha256 of the image config, the digest a local-only build has
    "$docker" image inspect "$1" --format '{{.Id}}' 2>/dev/null
}

built_write() {
    local tmp rows repo tag size id
    tmp=$(mktemp)
    rows=$("$docker" images --format '{{.Repository}}|{{.Tag}}|{{.Size}}' |
        awk -F'|' -v r="$repos" 'BEGIN { n = split(r, a, " "); for (i = 1; i <= n; i++) want[a[i]] = 1 }
            want[$1] && $2 ~ /^[0-9a-f]+$/ && length($2) >= 7 && length($2) <= 40 {
                print $1 "\t" $2 "\t" $3 }' | LC_ALL=C sort)
    [ -n "$rows" ] || die "no local $repos image: build one first (see docs/results/container-images.md)"
    {
        echo "| image | local content digest | size |"
        echo "|---|---|---|"
        while IFS=$'\t' read -r repo tag size; do
            [ -n "$repo" ] || continue
            id=$(local_digest "$repo:$tag")
            [ -n "$id" ] || die "$repo:$tag disappeared while writing"
            printf '| %s:%s | %s | %s |\n' "$repo" "$tag" "$id" "$size"
        done <<<"$rows"
    } >"$tmp"
    awk -v s="$start" -v e="$end" -v block="$tmp" '
        $0 == s { print; while ((getline l < block) > 0) print l; inside = 1; next }
        $0 == e { inside = 0; print; next }
        !inside { print }' "$doc" >"$tmp.doc" && mv "$tmp.doc" "$doc"
    rm -f "$tmp"
    echo "image_digest: wrote $(printf '%s\n' "$rows" | grep -c .) local image row(s) to $doc"
}

case "${1:---check}" in
--check)
    if [ ! -f "$doc" ] || ! grep -q -F "$start" "$doc"; then
        echo "image_digest: $doc has no built-digest block yet" >&2
    fi
    pin_check
    ;;
--write)
    [ -f "$doc" ] || die "$doc not found"
    grep -q -F "$start" "$doc" && grep -q -F "$end" "$doc" ||
        die "$doc has no $start ... $end block"
    built_write
    ;;
-h | --help)
    sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'
    ;;
*)
    die "unknown argument $1 (use --check or --write)"
    ;;
esac
