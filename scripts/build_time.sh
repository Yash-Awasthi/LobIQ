#!/usr/bin/env bash
# Compile time per tool, from the build itself.
#
#   scripts/build_time.sh [BUILD_DIR] [--write FILE] [--check FILE] [--top N]
#
#   --write FILE  build from scratch, record the per-target seconds into FILE
#   --check FILE  build from scratch and fail when a target is more than 15 % slower than FILE says
#   --top N       how many targets to print (default: all)
#   --runs N      clean builds to measure and take the minimum of (default 3; see the note in the body)
#   --min-share P only check tools that are at least P percent of the build (default 3)
#
# Where the numbers come from: ninja writes a log line per output (`.ninja_log`: start, end, output),
# and build.ninja says which object files and link make up each executable. So per-tool time is the sum
# of its own translation units plus its link — no timers, no wrapping the compiler, and it is the same
# number a developer sees when `-ftime-report` is not on.
#
# Differences in machine speed are real, so the check compares two measurements of the same machine,
# one of them the base branch (CI does that the way the perf gate does). The tolerance is 15 %, and
# the default is three runs taking the per-tool minimum: on this container two clean builds of the
# same tree came out 98 s and 166 s wall, and no single run can separate a change from the machine's
# mood.
set -uo pipefail
cd "$(dirname "$0")/.."
build=build/release
record=""
check=""
top=0
runs=3
min_share=3
while [ $# -gt 0 ]; do
    case "$1" in
    --write) record=${2:?--write needs a file}; shift ;;
    --check) check=${2:?--check needs a file}; shift ;;
    --top) top=${2:?--top needs a number}; shift ;;
    --runs) runs=${2:?--runs needs a number}; shift ;;
    --min-share) min_share=${2:?--min-share needs a number}; shift ;;
    -h | --help) sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) echo "build_time: unknown flag $1" >&2; exit 2 ;;
    *) build=$1 ;;
    esac
    shift
done

echo "build_time: clean build in $build"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# Why --runs: two clean builds of the same tree on this container, back to back, came out 98 s and 166 s
# wall, and a small tool's share of the build moved by 60 % between them. A single run cannot tell a
# change from the machine's mood, so the default is three runs and the per-tool minimum: the least
# contended run is the closest thing to a quiet machine, which is what a timing threshold assumes.
#
# CCACHE_DISABLE because the second and third runs would otherwise be served out of the compiler cache —
# a "clean build" of this tree went from 104 s to 1 s once ccache was in the image, and three runs that
# measure a cache hit tell you nothing about how long the code takes to compile.
export CCACHE_DISABLE=1
for r in $(seq 1 "$runs"); do
    rm -rf "$build"
    if ! cmake --preset release -B "$build" \
        -DVCPKG_INSTALLED_DIR="${VCPKG_INSTALLED_DIR:-/opt/vcpkg_installed}" >/tmp/build_time-configure.log 2>&1; then
        echo "build_time: configure failed, see /tmp/build_time-configure.log" >&2
        exit 1
    fi
    start=$(date +%s)
    if ! cmake --build "$build" -j"$(nproc)" >/tmp/build_time-build.log 2>&1; then
        echo "build_time: build failed, see /tmp/build_time-build.log" >&2
        exit 1
    fi
    wall=$(( $(date +%s) - start ))
    log=$build/.ninja_log
    [ -f "$log" ] || { echo "build_time: no $log; is this a ninja build?" >&2; exit 2; }

    # One row per executable: its objects and its link, in seconds. The join is two files and a thousand
    # lines, which is what awk is for.
    awk '
        FNR == NR {
            # .ninja_log: "<start>\t<end>\t<mtime>\t<output>\t<hash>". Milliseconds.
            if ($1 ~ /^#/) next
            dur[$4] = ($2 - $1) / 1000.0
            next
        }
        /^build / {
            line = $0
            if (line !~ /CXX_EXECUTABLE_LINKER/) next
            split(line, parts, ":")
            outs = parts[1]; sub(/^build /, "", outs)
            rest = parts[2]
            n = split(outs, out_list, " ")
            for (i = 1; i <= n; i++) {
                target = out_list[i]
                if (target !~ /^apps\//) continue
                secs = dur[target] + 0
                inputs = rest
                sub(/^CXX_EXECUTABLE_LINKER[^ ]* /, "", inputs)
                m = split(inputs, objs, " ")
                for (j = 1; j <= m; j++) secs += dur[objs[j]] + 0
                name = target; sub(/^apps\//, "", name)
                printf "%s\t%.1f\n", name, secs
            }
        }
    ' "$log" "$build/build.ninja" | sort >"$tmp/run-$r.tsv"
    echo "build_time: run $r of $runs, ${wall}s wall"
done

# The minimum per tool across the runs.
awk -F'\t' '
    { if (!($1 in best) || $2 < best[$1]) best[$1] = $2 }
    END { for (t in best) printf "%s\t%.1f\n", t, best[t] }
' "$tmp"/run-*.tsv | sort >"$tmp/seconds.tsv"


# Two runs of the same clean build on a shared machine differed by up to 2.8x in absolute seconds
# (97 s against 144 s wall, itch_latency 198 s against 288 s) because the container was doing something
# else. Wall time cancels out of a share, so the check compares each tool's slice of the whole
# compile: a change that adds work to one tool still moves its share, while a busy machine does not.
total=$(awk -F'\t' '{ s += $2 } END { print s + 0 }' "$tmp/seconds.tsv")
awk -F'\t' -v total="$total" '{ printf "%s\t%.1f\t%.2f\n", $1, $2, 100 * $2 / total }' \
    "$tmp/seconds.tsv" >"$tmp/table.tsv"

count=$(wc -l <"$tmp/seconds.tsv" | tr -d ' ')
[ "$count" -gt 0 ] || { echo "build_time: no executables found in build.ninja" >&2; exit 2; }
echo "build_time: $count tools, whole build ${wall}s on $(nproc) cores; slowest:"
if [ "$top" -gt 0 ]; then
    sort -t$'\t' -k2,2nr "$tmp/table.tsv" | head -"$top" | awk -F'\t' '{ printf "  %-24s %6.1f s  %5.1f%% of the build\n", $1, $2, $3 }'
else
    sort -t$'\t' -k2,2nr "$tmp/table.tsv" | awk -F'\t' '{ printf "  %-24s %6.1f s  %5.1f%% of the build\n", $1, $2, $3 }'
fi

if [ -n "$record" ]; then
    {
        printf '# Per-tool compile time, measured by scripts/build_time.sh --write on a clean build: seconds\n'
        printf '# and the share of the whole compile. The share is what --check compares, because absolute\n'
        printf '# seconds move by a factor of two between two runs on a busy machine.\n'
        printf '# format: tool<TAB>seconds<TAB>share_percent\n'
        cat "$tmp/table.tsv"
    } >"$record"
    echo "build_time: wrote $record"
    exit 0
fi

[ -n "$check" ] || exit 0
[ -f "$check" ] || { echo "build_time: no $check to compare against" >&2; exit 2; }
fail=0
while IFS=$'\t' read -r tool was_secs was_share; do
    case "$tool" in '' | '#'*) continue ;; esac
    was_share=${was_share%$'\r'}
    now=$(awk -F'\t' -v t="$tool" '$1 == t { print $3 }' "$tmp/table.tsv")
    [ -n "$now" ] || continue
    # Only tools that are a real slice of the build are checked: below $min_share percent, the same tree
    # measured twice moved by 17-21 % on this container, so a threshold there would fire on noise
    # rather than on a change.
    awk -v s="$now" -v floor="$min_share" 'BEGIN { exit !(s >= floor) }' || continue
    # 15 % on the share, which is a claim about the code: the same machine's noise moves every tool
    # together, so it largely cancels out of a share.
    if awk -v a="$was_share" -v b="$now" 'BEGIN { exit !(b > a * 1.15) }'; then
        printf 'build_time: %s is %.1f%% of the build against %.1f%% (%.0f%% more of it)\n' "$tool" \
            "$now" "$was_share" "$(awk -v a="$was_share" -v b="$now" 'BEGIN { print 100 * (b - a) / a }')" >&2
        fail=1
    fi
done <"$check"
[ "$fail" = 0 ] || { echo "build_time: a tool grew by more than 15 % of the build" >&2; exit 1; }
echo "build_time: no tool more than 15 % above its share in $check"
exit 0
