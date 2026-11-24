#!/usr/bin/env bash
# Shared helpers for scripts/replicate/*.sh. Sourced, never run directly.
#
# A replication script reads its own docs/results/<name>.md at run time: the result-header's
# command: and raw: fields, and the table it prints. Numbers are never copied into the script, so a
# doc edit that changes a number changes what the script compares against. The one exception is a
# store day name in the command's environment (TEST=S101819), which is an input, not a result.
#
# Exit contract, same as the docs: 0 the rebuilt table matches, 77 this host cannot run it (the
# reason names the missing store, binary, tool or machine), 1 it ran and disagreed.
#
# Nothing is written inside the repository: work goes to a mktemp directory, and a synthetic store
# goes to a temporary directory under $LOBIQ_DATA.

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
cd "$root" || exit 1
name=$(basename "$0" .sh)
doc="docs/results/$name.md"
data=${LOBIQ_DATA:-/build/data}
build=${LOBIQ_BUILD:-}
if [ -z "$build" ]; then
    for c in /build/release "$root/build/release" "$root/build/native"; do
        [ -x "$c/apps/gen_day" ] && { build=$c; break; }
    done
fi
dry=${REPLICATE_DRY:-0}
# The helper scripts under scripts/ read these, so a replication and a manual run resolve the same
# stores and binaries.
export LOBIQ_DATA="$data"
[ -n "$build" ] && export LOBIQ_BUILD="$build"

work=$(mktemp -d "${TMPDIR:-/tmp}/lobiq-replicate.XXXXXX") || {
    echo "$name: cannot create a temp dir" >&2
    exit 1
}
made=()
cleanup() { rm -rf "$work" "${made[@]+"${made[@]}"}"; }
trap cleanup EXIT

say() { printf '%s: %s\n' "$name" "$*"; }
skip() { printf '%s: skip 77: %s\n' "$name" "$*" >&2; exit 77; }
fail() { printf '%s: fail: %s\n' "$name" "$*" >&2; exit 1; }

# One field of the result-header HTML comment, verbatim.
hdr() {
    sed -n '/<!-- result-header/,/-->/p' "$doc" 2>/dev/null | sed -n "s/^$1: //p" | tr -d '\r' | head -1
}

need_doc() { [ -f "$doc" ] || fail "no $doc"; }

need_cmd() { # binary [package-name]
    command -v "$1" >/dev/null 2>&1 || skip "$2 ($1) is not installed; the doc's command needs it"
}

need_build() { # tool
    [ -n "$build" ] && [ -x "$build/apps/$1" ] ||
        skip "no built $1 (looked in /build/release, build/release, build/native; set LOBIQ_BUILD)"
}

# Build one commit from git under $work and echo the build directory. The tree, the objects and the
# logs all stay in the temp dir, so a replication never writes a build into the repository. The
# caller names the targets it needs; a build of the wrong tree is worse than a skip.
build_commit() { # commit, target...
    local c=$1
    shift
    local src="$work/src-$c" bld="$work/build-$c"
    local vcpkg=${VCPKG_ROOT:-/opt/vcpkg}
    local installed=${VCPKG_INSTALLED_DIR:-/opt/vcpkg_installed}
    local launcher=()
    need_cmd git git
    need_cmd cmake cmake
    git cat-file -e "$c^{commit}" 2>/dev/null ||
        skip "needs commit $c; it is not in this clone"
    [ -f "$vcpkg/scripts/buildsystems/vcpkg.cmake" ] ||
        skip "needs the vcpkg toolchain at $vcpkg/scripts/buildsystems/vcpkg.cmake to build commit $c"
    [ -d "$installed" ] ||
        skip "needs the installed vcpkg packages at $installed to build commit $c"
    command -v ccache >/dev/null 2>&1 && launcher=(-DCMAKE_CXX_COMPILER_LAUNCHER=ccache)
    printf '%s: building commit %s in %s\n' "$name" "$c" "$src" >&2
    mkdir -p "$src" || skip "cannot create $src"
    git archive "$c" | tar -x -C "$src" ||
        skip "cannot extract commit $c"
    VCPKG_ROOT="$vcpkg" cmake -S "$src" -B "$bld" -G Ninja \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_TOOLCHAIN_FILE="$vcpkg/scripts/buildsystems/vcpkg.cmake" \
        -DVCPKG_INSTALLED_DIR="$installed" -DVCPKG_MANIFEST_MODE=OFF \
        "${launcher[@]}" -DLOBIQ_FPGA=OFF -DLOBIQ_FUZZ=OFF \
        >"$work/configure-$c.log" 2>&1 ||
        skip "cmake configure of commit $c failed (tail: $(tail -3 "$work/configure-$c.log" | tr '\n' ' '))"
    cmake --build "$bld" --target "$@" \
        >"$work/build-$c.log" 2>&1 ||
        skip "the build of commit $c failed (tail: $(tail -3 "$work/build-$c.log" | tr '\n' ' '))"
    printf '%s\n' "$bld"
}

need_stores() { # day names, e.g. S121025
    local d missing=()
    for d in "$@"; do
        [ -d "$data/store-$d-v50" ] || missing+=("$data/store-$d-v50")
    done
    [ "${#missing[@]}" -eq 0 ] ||
        skip "needs stored Nasdaq day(s) not on this host: ${missing[*]} (set LOBIQ_DATA to a directory holding store-<day>-v50 archives)"
}

# A store path named in a command or a raw: field, e.g. /build/data/store-01302019.
store_name_in() { printf '%s\n' "$1" | grep -oE 'store-[A-Za-z0-9._-]+' | head -1; }

# The store day naming: 2019-10-18 -> S101819, 2025-12-08 -> S120825.
day_from_date() {
    local d=$1
    printf 'S%s%s%s\n' "${d:5:2}" "${d:8:2}" "${d:2:2}"
}

# Paths in the doc's command are rewritten to this host's data/build roots.
doc_command() {
    local c
    c=$(hdr command)
    [ -n "$c" ] || fail "the result-header has no command: field"
    c=${c//\/build\/data/$data}
    c=${c//\/build\/release/$build}
    case " $c " in
    *" DIR "*) c=${c// DIR/ $work/report} ;;
    esac
    printf '%s\n' "$c"
}

run_doc_command() { # out, err -- runs the header command from a temp cwd
    local out=$1 err=$2 c
    c=$(doc_command)
    mkdir -p "$work/report"
    (
        cd "$work" || exit 1
        PATH="$build/apps:$build:$root/scripts:/usr/local/bin:/usr/bin:/bin${PATH:+:$PATH}"
        export PATH
        bash -o pipefail -c "$c"
    ) >"$out" 2>"$err" || {
        tail -20 "$err" >&2
        fail "the header command exited non-zero: $(hdr command)"
    }
}

# A contiguous block of Markdown table lines (1-based block number).
block() {
    awk -v n="$2" 'BEGIN{b=0;i=0} /^\|/{ if(!i){i=1;b++} if(b==n) print; next } {i=0}' "$1" | tr -d '\r'
}

count_blocks() { awk 'BEGIN{b=0;i=0} /^\|/{ if(!i){i=1;b++} next } {i=0} END{print b+0}' "$1"; }

norm() { sed -E 's/[[:space:]]+/ /g; s/^ //; s/ $//; s/,//g'; }

compare_block() { # doc block-no, produced file, produced block-no, label
    local n=$1 pf=$2 pn=$3 label=$4
    block "$doc" "$n" | norm >"$work/expected.md"
    block "$pf" "$pn" | norm >"$work/produced.md"
    [ -s "$work/expected.md" ] || fail "$label: $doc has no table $n"
    [ -s "$work/produced.md" ] || fail "$label: the rebuild produced no table $n"
    if ! diff -u --label "$doc table $n" --label "rebuilt table $n" \
        "$work/expected.md" "$work/produced.md" >"$work/diff"; then
        cat "$work/diff" >&2
        fail "$label: rebuilt table $n differs from $doc"
    fi
    say "$label: table $n matches $doc ($(wc -l <"$work/produced.md") lines)"
}

compare_all_tables() { # produced markdown, label
    local pf=$1 label=$2 n d p i
    n=$(count_blocks "$doc")
    d=$(count_blocks "$pf")
    [ "$d" -eq "$n" ] || fail "$label: $doc has $n tables, the rebuild produced $d"
    for i in $(seq 1 "$n"); do
        compare_block "$i" "$pf" "$i" "$label"
    done
}

compare_lines() { # expected file, produced file, label
    norm <"$1" >"$work/expected.md"
    norm <"$2" >"$work/produced.md"
    if ! diff -u --label doc --label rebuilt "$work/expected.md" "$work/produced.md" >"$work/diff"; then
        cat "$work/diff" >&2
        fail "$3: the quoted output differs from $doc"
    fi
    say "$3: matches $doc"
}

# A table row's second cell, by first-cell label.
row_value() { # label
    block "$doc" 1 | awk -F'|' -v want="$1" '
        { label = $2; value = $3; gsub(/^ +| +$/, "", label); gsub(/^ +| +$/, "", value) }
        label == want { print value; exit }'
}

# Compare the numeric tokens of a doc table cell against the numbers the tool printed. Commas
# (thousand separators) are removed before tokenising, and so are units and prose.
check_tokens() { # label, produced tokens
    local v got want
    v=$(row_value "$1")
    [ -n "$v" ] || fail "$doc has no table row '$1'"
    want=$(printf '%s' "$v" | tr -d ',' | grep -oE '[0-9]+(\.[0-9]+)?' | paste -sd' ' -)
    got=$(printf '%s' "$2" | paste -sd' ' -)
    [ "$want" = "$got" ] || fail "'$1': doc says [$want], the rebuild produced [$got]"
    say "'$1': $got matches the doc"
}

# Build the synthetic day's store under $LOBIQ_DATA, never in the repository. Echoes its path.
synthetic_store() { # seed, minutes
    local seed=$1 mins=$2 store
    [ -d "$data" ] || skip "no data directory $data (set LOBIQ_DATA to a writable directory)"
    store=$(mktemp -d "$data/.replicate-store.XXXXXX") || skip "cannot create a temp store under $data"
    made+=("$store")
    "$build/apps/gen_day" "$seed" "$mins" 2>/dev/null |
        "$build/apps/ingest" "$store" >/dev/null 2>&1 ||
        skip "gen_day/ingest could not build the synthetic store in $store"
    printf '%s\n' "$store"
}

# A latency value the way the doc prints it: raw microseconds, or a unit when the doc uses one.
render_tsv_table() { # doc block-no, tsv, out
    local n=$1 tsv=$2 out=$3 h s unit=0 names col idx line
    block "$doc" "$n" >"$work/block.md"
    h=$(sed -n 1p "$work/block.md")
    s=$(sed -n 2p "$work/block.md")
    [ -n "$h" ] && [ -n "$s" ] || fail "$doc has no table $n"
    printf '%s\n%s\n' "$h" "$s" >"$out"
    case $(block "$doc" "$n" | sed -n 3p | cut -d'|' -f2 | tr -d ' \r') in
    *us | *ms) unit=1 ;;
    esac
    names=$(printf '%s\n' "$h" | awk -F'|' '{for (i=2; i<NF; i++) { gsub(/^ +| +$/, "", $i); print $i }}')
    idx=""
    while IFS= read -r line; do
        col=$(tsv_column "$line" "$tsv") || fail "no tool column for '$line' in $doc"
        idx+="${idx:+,}$col"
    done <<<"$names"
    awk -F'\t' -v cols="$idx" -v unit="$unit" '
        function fmt_us(v, ms) {
            if (v + 0 < 1000) return sprintf("%d us", v + 0)
            ms = (v + 0) / 1000
            if (ms == int(ms)) return sprintf("%d ms", ms)
            return sprintf("%g ms", ms)
        }
        NR > 1 {
            n = split(cols, c, ",")
            row = "|"
            for (k = 1; k <= n; k++) {
                v = $c[k]
                if (unit && k == 1) v = fmt_us(v)
                row = row " " v " |"
            }
            print row
        }' "$tsv" >>"$out"
}

tsv_column() { # doc column header, tsv
    local want h
    want=$(printf '%s' "$1" | tr 'A-Z' 'a-z' | sed -E 's/^(maker|taker) //; s/ +$//')
    case "$want" in
    "one-way us" | "one-way" | "one-way latency (us)") want=one_way_us ;;
    "total usd") want=total_usd ;;
    "spread usd") want=spread_usd ;;
    "fees usd") want=fees_usd ;;
    fills) want=fills ;;
    "is bp" | "implementation shortfall (bp)" | "shortfall (bp)") want=is_bps ;;
    "participation %" | "part. %" | participation) want=participation_pct ;;
    "sharpe (annualised)") want=sharpe_annual ;;
    *) return 1 ;;
    esac
    h=$(awk -F'\t' -v w="$want" '{ for (i = 1; i <= NF; i++) if ($i == w) { print i; exit } }' "$2")
    [ -n "$h" ] || return 1
    printf '%s\n' "$h"
}
