#!/usr/bin/env bash
# rebuilds: the peak-throughput tables: order book, prediction-market replay and a full Nasdaq day.
source "$(dirname "$0")/lib.sh"
need_doc
cmd=$(hdr command)
raw=$(hdr raw)
[ -n "$cmd" ] || fail "the result-header has no command: field"
[ -n "$raw" ] || fail "the result-header has no raw: field"
say "header command: $cmd"
say "header raw: $raw"

case "$cmd" in
scripts/bench_max.sh) ;;
*) fail "the header command is not scripts/bench_max.sh: $cmd" ;;
esac
days=$(grep -oE 'S[0-9]{6}-v50' "$doc" | sed 's/-v50//' | sort -u | paste -sd, -)
[ -n "$days" ] || fail "the doc no longer names the Nasdaq days its tables replay"
turbo=unknown
[ -r /sys/devices/system/cpu/intel_pstate/no_turbo ] &&
    { [ "$(cat /sys/devices/system/cpu/intel_pstate/no_turbo)" = 0 ] && turbo=on || turbo=off; }
missing=""
for d in ${days//,/ }; do
    [ -d "$data/store-$d-v50" ] || missing+="${missing:+, }$data/store-$d-v50"
done
skip "peak throughput needs the stores it replays (${missing:-$days}) and the two builds the doc names (build/native, build/pgo-use, both absent here), on the i7-13650HX laptop with turbo on, AC power and P/E cores pinned (docs/exec/HW.md). This container exposes no turbo control (turbo ${turbo}) and has no P/E split to pin"
