#!/usr/bin/env bash
# Spread of hot-path instruction counts across PGO builds trained on different days.
#
#   scripts/pgo_stability.sh [BUILD_ROOT] [DAY_STORE...]
#
# Per training day: wipe the profile directory, configure `pgo-gen`, build the tools `scripts/pgo.sh`
# trains, run `scripts/pgo.sh`'s workload on that day's store, then reconfigure the same tree as
# `pgo-use` and rebuild. The use build reuses the gen build's tree on purpose: gcc writes each
# `.gcda` under a name mangled from the object file's full path, so a profile recorded by a build in
# `build/pgo-gen` is only found by a build whose objects sit at the same paths. A separate
# `build/pgo-use` tree would silently compile without the profile; `-fprofile-prefix-path` would fix
# that, but it is not in the presets. Each day's tree is therefore wiped at the start of its own
# build, and the profile directory is wiped before every day.
#
# Every resulting binary is measured with cachegrind on one fixed workload that no build trained on:
# the first 500,000 records of a seed-7 generated day, symbol QRSIM, strategy avellaneda_stoikov.
# Cachegrind counts retired instructions exactly, so a spread between binaries is code the profile
# changed (inlining, layout, branch weights), not timer noise; every build is measured twice and the
# two totals must agree to within a few instructions (the tool reads the clock, and malloc's paths
# follow the addresses the kernel handed out, so a run is not bit-identical to itself). Set LOBIQ_PGO_TEST_STORE to a store that is not a training day to test on
# real tape instead (LOBIQ_PGO_TEST_SYMBOL defaults to QRSIM).
#
# Output: markdown tables and `pgo_stability:` lines on stdout. It writes nothing else, so the
# result document can quote it verbatim.
set -euo pipefail
cd "$(dirname "$0")/.."

root=${1:-build}
shift || true
days=("$@")
if [ ${#days[@]} -eq 0 ]; then
    for c in /build/data/store-01302019 /build/data/store-03272019 /build/data/store-12302019; do
        [ -d "$c" ] && days+=("$c")
    done
fi
[ ${#days[@]} -gt 0 ] || {
    echo "pgo_stability: pass at least one day store: scripts/pgo_stability.sh BUILD_ROOT STORE..." >&2
    exit 2
}
for d in "${days[@]}"; do [ -d "$d" ] || { echo "pgo_stability: no store at $d" >&2; exit 2; }; done
[ ${#days[@]} -ge 2 ] || echo "pgo_stability: one day cannot show a spread" >&2
for t in valgrind python3 cmake ninja; do
    command -v "$t" >/dev/null || { echo "pgo_stability: $t is required" >&2; exit 2; }
done
[ -n "${VCPKG_ROOT:-}" ] || { [ -d /opt/vcpkg ] && export VCPKG_ROOT=/opt/vcpkg; }
[ -n "${VCPKG_ROOT:-}" ] || { echo "pgo_stability: export VCPKG_ROOT (CMakePresets.json needs it)" >&2; exit 2; }
vargs=()
[ -d "${VCPKG_INSTALLED_DIR:-/opt/vcpkg_installed}" ] &&
    vargs+=(-DVCPKG_INSTALLED_DIR="${VCPKG_INSTALLED_DIR:-/opt/vcpkg_installed}")

jobs=2 # the machine is shared with other builds
# Fixed by CMakePresets.json as ${sourceDir}/build/pgo-profile, whatever BUILD_ROOT is.
profile=$PWD/build/pgo-profile
mkdir -p "$root/log" "$root/bin"
: >"$root/log/builds.tsv"

day_of() { # store-01302019 -> 2019-01-30, anything else -> its basename
    local b d
    b=$(basename "$1")
    case "$b" in
    *-[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9])
        d=${b##*-}
        printf '%s-%s-%s' "${d:4:4}" "${d:0:2}" "${d:2:2}" ;;
    *) printf '%s' "$b" ;;
    esac
}

count_ir() { # cachegrind stderr -> retired instructions
    sed -E 's/^==[0-9]+== ?//' "$1" | awk '/^I +refs:/ { gsub(/,/, "", $3); print $3 }'
}

# Per-function split, parsed from the cachegrind output itself. `lobiq::` names are the repository's
# own TUs, which the profile recompiled; everything else (lz4, libm, libc, libstdc++) was built
# without the profile and is the same bytes in all three binaries. gcc's LTO output keeps no file
# names, so the function is the finest attribution there is.
split() { # cachegrind out file -> TSV "function<TAB>self instructions", largest first
    awk '
        /^fn=/ {
            raw = substr($0, 4)
            incall = 0
            if (substr(raw, 1, 1) == "(") {
                id = raw
                sub(/^\(/, "", id)
                sub(/\).*/, "", id)
                nm = raw
                sub(/^\([0-9]+\) ?/, "", nm)
                if (nm != "") names[id] = nm
                fn = names[id]
            } else {
                fn = raw
            }
            next
        }
        /^cfn=/ { incall = 1; next }
        /^calls=/ { next }
        /^fl=/ || /^fi=/ || /^fe=/ { next }
        /^[0-9*+-]+[ \t]+[0-9]+$/ {
            if (!incall && fn != "") ir[fn] += $2
            next
        }
        END { for (f in ir) printf "%s\t%d\n", f, ir[f] }
    ' "$1" | sort -t$'\t' -k2,2nr
}

# Does gcc find the profile? A TU with a .gcda compiles without a -Wmissing-profile warning; a TU
# without one warns and names the file gcc looked for. The preset silences that warning, so this
# check turns it back on for two single-TU compiles: "a profile was recorded" and "the profile
# reached the compiler" are different claims.
profile_reached() { # tree
    python3 - "$1" "$profile" <<'PY'
import json, os, shlex, subprocess, sys

tree, profile = sys.argv[1], sys.argv[2]
entries = json.load(open(os.path.join(tree, 'compile_commands.json')))


def gcda_for(entry):
    out = os.path.join(tree, entry['output'])
    if out.endswith('.o'):
        out = out[:-2]
    return os.path.join(profile, out.replace('/', '#') + '.gcda')


has = [e for e in entries if os.path.exists(gcda_for(e))]
has_not = [e for e in entries if not os.path.exists(gcda_for(e))]
if not has:
    print('no-profile-found')
    sys.exit(0)

found, missing = 0, 0
for group, want_warning in ((has, False), (has_not, True)):
    if not group:
        continue
    # The compile command runs unchanged, from the build directory, because gcc keys the profile
    # file on the -o path exactly as it is passed: a rewritten output path looks for a different
    # .gcda and would report a missing profile that is in fact there.
    cmd = []
    for x in shlex.split(group[0]['command']):
        if x == '-Wno-missing-profile':
            continue
        if x == '-Werror':
            cmd.append('-Wno-error=missing-profile')
            continue
        cmd.append(x)
    cmd.append('-Wmissing-profile')
    err = subprocess.run(cmd, capture_output=True, cwd=tree).stderr.decode()
    if ('profile count data file not found' in err) == want_warning:
        if want_warning:
            missing += 1
        else:
            found += 1
print('%d-tu-with-profile-silent %d-tu-without-profile-warns' % (found, missing))
PY
}

test_store=${LOBIQ_PGO_TEST_STORE:-}
test_symbol=${LOBIQ_PGO_TEST_SYMBOL:-QRSIM}
rows=()
for store in "${days[@]}"; do
    day=$(day_of "$store")
    tree="$root/pgo-$day"
    log="$root/log/pgo-$day.log"
    echo "pgo_stability: $day: wiping the profile dir, configuring pgo-gen in $tree" >&2
    rm -rf "$profile" "$tree"
    : >"$log"
    cmake --preset pgo-gen -B "$tree" "${vargs[@]}" >>"$log" 2>&1 || { tail -20 "$log" >&2; exit 1; }
    cmake --build "$tree" -j"$jobs" --target book_study book_replay checkpoint lobiq_bench pm_stats pm_mm \
        >>"$log" 2>&1 || { tail -20 "$log" >&2; exit 1; }
    # scripts/pgo.sh's training workload, unchanged, on this day's store.
    LOBIQ_LOOKAHEAD=8 LOBIQ_BIGPOOL=1 "$tree/bench/book_study" "$store" replay 50 1 1 >>"$log" 2>&1
    LOBIQ_BIGPOOL=1 "$tree/bench/book_study" "$store" replay-sym 50 1 1 >>"$log" 2>&1
    "$tree/apps/book_replay" "$store" tick >>"$log" 2>&1
    gcda=$(find "$profile" -name '*.gcda' 2>/dev/null | wc -l | tr -d ' ')
    [ "$gcda" -gt 0 ] || { echo "pgo_stability: $day recorded no profile files" >&2; exit 1; }
    echo "pgo_stability: $day: $gcda profile file(s); configuring pgo-use in the same tree" >&2
    cmake --preset pgo-use -B "$tree" "${vargs[@]}" >>"$log" 2>&1 || { tail -20 "$log" >&2; exit 1; }
    cmake --build "$tree" -j"$jobs" --target itch_backtest book_replay gen_day ingest \
        >>"$log" 2>&1 || { tail -20 "$log" >&2; exit 1; }
    mkdir -p "$root/bin/$day"
    cp "$tree/apps/itch_backtest" "$root/bin/$day/itch_backtest"
    if [ -z "$test_store" ]; then
        # One deterministic store for every build: gen_day seed 7, 390 minutes, ingested once.
        test_store=${LOBIQ_PGO_TEST_STORE:-"$root/test-store"}
        test_symbol=${LOBIQ_PGO_TEST_SYMBOL:-QRSIM}
        echo "pgo_stability: building the fixed workload store in $test_store" >&2
        rm -rf "$test_store"
        "$tree/apps/gen_day" 7 390 >"$root/log/test-day.bin" 2>/dev/null
        "$tree/apps/ingest" "$test_store" <"$root/log/test-day.bin" >>"$log" 2>&1
    fi
    reached=$(profile_reached "$tree")
    printf 'pgo_stability: %s: profile lookup %s\n' "$day" "$reached" >&2
    # Two passes, both kept: the second is the repeat proof, and the split comes from the first.
    bin="$root/bin/$day/itch_backtest"
    for pass in 1 2; do
        rc=0
        valgrind --tool=cachegrind --cache-sim=no --branch-sim=no \
            --cachegrind-out-file="$root/log/cg-$day.out.$pass" \
            "$bin" "$test_store" "$test_symbol" avellaneda_stoikov --max-messages 500000 \
            >"$root/log/run-$day.$pass.out" 2>"$root/log/cg-$day.$pass.err" || rc=$?
        [ "$rc" = 0 ] || { echo "pgo_stability: $day pass $pass exited $rc; not publishing it" >&2; exit 1; }
    done
    ir1=$(count_ir "$root/log/cg-$day.1.err")
    ir2=$(count_ir "$root/log/cg-$day.2.err")
    [ -n "$ir1" ] && [ -n "$ir2" ] || { echo "pgo_stability: $day printed no instruction count" >&2; exit 1; }
    # Cachegrind counts the instructions a run executes, so it repeats unless the run itself does
    # something different: the tool prints wall seconds, and malloc's paths follow the addresses the
    # kernel handed out. That floor is a few instructions; a build-to-build spread is millions.
    delta=$((ir1 > ir2 ? ir1 - ir2 : ir2 - ir1))
    [ "$delta" -le 1000 ] || {
        echo "pgo_stability: $day counted $ir1 then $ir2 ($delta apart); above the repeat floor" >&2
        exit 1
    }
    cmp -s "$root/log/cg-$day.out.1" "$root/log/cg-$day.out.2" && same=identical || same="differ by $delta instructions"
    split "$root/log/cg-$day.out.1" >"$root/log/fn-$day.tsv"
    repo=$(awk -F'\t' '$1 ~ /lobiq::/ || $1 == "main" { s += $2 } END { print s + 0 }' "$root/log/fn-$day.tsv")
    other=$(awk -F'\t' '!($1 ~ /lobiq::/ || $1 == "main") { s += $2 } END { print s + 0 }' "$root/log/fn-$day.tsv")
    sha=$(sha256sum "$bin" | cut -c1-12)
    printf '%s\t%s\t%s\t%s\n' "$day" "$store" "$gcda" "$reached" >>"$root/log/builds.tsv"
    rows+=("$(printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s' "$day" "$gcda" "$ir1" "$repo" "$other" "$sha" "$ir2" "$same" "$reached")")
done

[ -d "$test_store" ] || { echo "pgo_stability: no test store at $test_store" >&2; exit 2; }
# A training day cannot also be the fixed workload: say so rather than hide it.
for store in "${days[@]}"; do
    [ "$(cd "$store" && pwd -P)" = "$(cd "$test_store" && pwd -P)" ] &&
        echo "pgo_stability: warning: the test store is also a training day ($store)" >&2
done

spread() { # field number, label
    printf '%s\n' "${rows[@]}" | cut -f"$1" | sort -n | awk -v l="$2" '
        { v[NR] = $1; s += $1 }
        END {
            if (NR < 2 || v[1] == 0) { printf "pgo_stability: spread %s: not computed\n", l; exit }
            mean = s / NR
            printf "pgo_stability: spread %s: max %d, min %d, mean %.0f -> %.3f%%\n", l, v[NR], v[1], mean, (v[NR] - v[1]) / mean * 100
        }'
}

# The fixed workload, stated once, so a reader of the table knows what the count counts.
echo
echo "pgo_stability: fixed workload: itch_backtest TEST $test_symbol avellaneda_stoikov --max-messages 500000"
echo
printf '| Build | Training day | Profile files | Instructions | vs mean | Repository code | Not profiled |\n'
printf '|---|---|---|---|---|---|---|\n'
mean=$(printf '%s\n' "${rows[@]}" | cut -f3 | awk '{ s += $1 } END { printf "%.0f", s / NR }')
for r in "${rows[@]}"; do
    IFS=$'\t' read -r day gcda ir repo other sha ir2 same reached <<<"$r"
    pct=$(awk -v a="$ir" -v m="$mean" 'BEGIN { printf "%+.3f%%", (a - m) / m * 100 }')
    printf '| pgo-%s | %s | %s | %s | %s | %s | %s |\n' "$day" "$day" "$gcda" "$ir" "$pct" "$repo" "$other"
done
echo
spread 3 "instructions"
spread 4 "repository code"
spread 5 "not profiled"
echo
day0=$(printf '%s' "${rows[0]}" | cut -f1)
top_table() { # label, file of function names
    local label=$1 names=$2 r day fn v
    printf '| %s |' "$label"
    for r in "${rows[@]}"; do printf ' %s |' "$(printf '%s' "$r" | cut -f1)"; done
    printf -- '\n|---|'
    for r in "${rows[@]}"; do printf -- '---|'; done
    printf '\n'
    while IFS= read -r fn; do
        printf '| `%s` |' "$fn"
        for r in "${rows[@]}"; do
            day=$(printf '%s' "$r" | cut -f1)
            v=$(awk -F'\t' -v f="$fn" '$1 == f { print $2 }' "$root/log/fn-$day.tsv")
            printf ' %s |' "${v:--}"
        done
        printf '\n'
    done <"$names"
}
head -8 "$root/log/fn-$day0.tsv" | cut -f1 >"$root/log/names-all.txt"
top_table "Function (top 8 of the first build)" "$root/log/names-all.txt"
echo
grep -F 'lobiq::' "$root/log/fn-$day0.tsv" >"$root/log/names-repo-all.txt"
head -6 "$root/log/names-repo-all.txt" | cut -f1 >"$root/log/names-repo.txt"
top_table "Repository function (top 6 of the first build)" "$root/log/names-repo.txt"
echo
for r in "${rows[@]}"; do
    IFS=$'\t' read -r day gcda ir repo other sha ir2 same reached <<<"$r"
    printf 'pgo_stability: %s: %s instructions twice (%s and %s), callgrind output: %s; sha256 %s of itch_backtest; profile lookup %s\n' \
        "$day" "$ir" "$ir" "$ir2" "$same" "$sha" "$reached"
done
