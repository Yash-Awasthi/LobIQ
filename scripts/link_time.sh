#!/usr/bin/env bash
# What a faster linker is worth for this tree, measured as link time rather than build time.
#
#   scripts/link_time.sh [--runs N] [--write "note"] [--check] [--list]
#
#   --runs N        relink passes per linker, minimum taken (default 3)
#   --write "note"  record the result in docs/results/link-time.tsv
#   --check         does the record exist, and is it recent (180 days)?
#   --list          print the recorded rows
#
# The measurement isolates the thing being measured: each linker gets its own build directory and a full
# first build, then every executable is deleted and `ninja` is re-run, which relinks all of them and
# compiles nothing. A full-build wall time would bury a 1-second link inside a 100-second compile.
#
# Only linkers that are installed are measured, and a missing one is reported as missing rather than
# skipped silently: "mold is not installed" and "mold does not help" are different answers, and the
# Dockerfile.dev installs both so the comparison is reproducible.
set -uo pipefail
cd "$(dirname "$0")/.."
runs=3
mode=--measure
note=""
while [ $# -gt 0 ]; do
    case "$1" in
    --runs) runs=${2:?--runs needs a number}; shift ;;
    --write) mode=--write; note=${2:?--write needs a note, and the note is the point}; shift ;;
    --check) mode=--check ;;
    --list) mode=--list ;;
    -h | --help) sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "link_time: unknown argument $1" >&2; exit 2 ;;
    esac
    shift
done
record=docs/results/link-time.tsv

if [ "$mode" = --list ] || [ "$mode" = --check ]; then
    [ -f "$record" ] || { echo "link_time: no $record; run with --write once" >&2; exit 2; }
    if [ "$mode" = --list ]; then
        grep -v '^#' "$record"
        exit 0
    fi
    recorded_on=$(grep -v '^#' "$record" | head -1 | cut -f1)
    if [ "$recorded_on" \< "$(date -u -d '-180 days' +%F 2>/dev/null || date -u -v-180d +%F)" ]; then
        echo "link_time: the record is from $recorded_on, more than 180 days ago" >&2
        exit 1
    fi
    echo "link_time: $(grep -vc '^#' "$record") linker row(s) recorded on $recorded_on"
    exit 0
fi

if ! cmake --preset release >/dev/null; then
    echo "link_time: cmake --preset release failed" >&2
    exit 2
fi

linkers=()   # name:flag, in the order they are reported
linkers+=("bfd:")
if command -v ld.lld >/dev/null 2>&1; then linkers+=("lld:-fuse-ld=lld"); else echo "link_time: ld.lld is not installed; skipping lld" >&2; fi
if command -v mold >/dev/null 2>&1; then linkers+=("mold:-fuse-ld=mold"); else echo "link_time: mold is not installed; skipping mold" >&2; fi

rows=()
for entry in "${linkers[@]}"; do
    name=${entry%%:*}
    flag=${entry#*:}
    dir=build/link-$name
    rm -rf "$dir"
    cmake --preset release -B "$dir" -DCMAKE_EXE_LINKER_FLAGS="$flag" >/dev/null || exit 2
    cmake --build "$dir" -j"$(nproc)" >/dev/null || { echo "link_time: the $name build failed" >&2; exit 2; }
    # Relink-only passes: delete every executable, keep every object and archive.
    best=""
    for _ in $(seq "$runs"); do
        find "$dir/apps" -maxdepth 1 -type f -executable -delete
        t0=$(date +%s%N)
        cmake --build "$dir" -j"$(nproc)" >/dev/null || { echo "link_time: relinking with $name failed" >&2; exit 2; }
        t1=$(date +%s%N)
        ms=$(((t1 - t0) / 1000000))
        if [ -z "$best" ] || [ "$ms" -lt "$best" ]; then best=$ms; fi
    done
    built=$(find "$dir/apps" -maxdepth 1 -type f -executable | wc -l | tr -d ' ')
    rows+=("$(printf '%s\t%s\t%s' "$name" "$best" "$built")")
    printf '  %-6s %6s ms to relink %s executables\n' "$name" "$best" "$built"
done

base=$(printf '%s\n' "${rows[@]}" | head -1 | cut -f2)
if [ "$mode" = --write ]; then
    today=$(date -u +%F)
    {
        printf '# Relink time per linker (scripts/link_time.sh). Columns:\n'
        printf '# date<TAB>linker<TAB>relink_ms<TAB>executables<TAB>vs_bfd_pct<TAB>runs<TAB>note\n'
        printf '%s\n' "${rows[@]}" | while IFS=$'\t' read -r name ms built; do
            pct=$(awk -v a="$base" -v b="$ms" 'BEGIN{printf "%.0f", (a > 0) ? (b - a) / a * 100 : 0}')
            printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$today" "$name" "$ms" "$built" "$pct" "$runs" "$note"
        done
    } >"$record"
    echo "link_time: recorded $(printf '%s\n' "${rows[@]}" | wc -l | tr -d ' ') linker(s) in $record"
fi
