#!/usr/bin/env bash
# rebuilds: the Verilator throughput and latency table for fpga/itch_parser.sv.
source "$(dirname "$0")/lib.sh"
need_doc
# This doc carries no result-header: it states its reproduce command in prose.
[ -f fpga/itch_rtl_test.cpp ] || fail "the testbench fpga/itch_rtl_test.cpp is missing"
need_cmd verilator "Verilator 5.020"
need_cmd cmake cmake
here_ver=$(verilator --version 2>/dev/null | awk '{print $2}')
doc_ver=$(sed -n 's/.*Verilator \([0-9][0-9.]*\).*/\1/p' "$doc" | head -1)
[ -n "$doc_ver" ] || fail "the doc no longer names the Verilator version"
[ "$doc_ver" = "$here_ver" ] ||
    skip "needs Verilator $doc_ver (the version the doc names); this host has '${here_ver:-unknown}'"
[ "$dry" = 1 ] && { say "ready: verilator $here_ver"; exit 0; }

# The build goes outside the repository, in the temp dir the doc's reproduce steps describe.
gen=()
command -v ninja >/dev/null 2>&1 && gen=(-G Ninja)
cmake -S fpga -B "$work/fpga" "${gen[@]+"${gen[@]}"}" -DCMAKE_BUILD_TYPE=Release >"$work/conf.log" 2>&1 || {
    tail -20 "$work/conf.log" >&2
    fail "cmake configure of fpga/ failed"
}
cmake --build "$work/fpga" >"$work/build.log" 2>&1 || {
    tail -20 "$work/build.log" >&2
    fail "the Verilator testbench did not build"
}
"$work/fpga/itch_rtl_test" >"$work/out.txt" 2>"$work/err.txt" || {
    tail -20 "$work/err.txt" >&2
    fail "itch_rtl_test exited non-zero"
}

frames=$(sed -n 's/^throughput: \([0-9][0-9]*\) frames.*/\1/p' "$work/out.txt")
bytes=$(sed -n 's/^full rate:.* \([0-9][0-9]*\) bytes in [0-9][0-9]* cycles.*/\1/p' "$work/out.txt")
ok=$(sed -n 's/^full rate: frames [0-9][0-9]* ok \([0-9][0-9]*\),.*/\1/p' "$work/out.txt")
cycles=$(sed -n 's/^throughput:.* \([0-9][0-9]*\) cycles ->.*/\1/p' "$work/out.txt")
rate=$(sed -n 's/^throughput:.*-> \([0-9][0-9.]*\) frames\/cycle.*/\1/p' "$work/out.txt")
mfps=$(sed -n 's/^throughput:.* \([0-9][0-9.]*\) Mframes\/s.*/\1/p' "$work/out.txt")
mhz=$(sed -n 's/^throughput:.* at \([0-9][0-9]*\) MHz.*/\1/p' "$work/out.txt")
period=$(sed -n 's/^throughput:.*(\([0-9][0-9.]*\) ns period).*/\1/p' "$work/out.txt")
types=$(grep -oE '[0-9]+/[0-9]+' "$work/out.txt" | head -1 | tr '/' ' ')
lat_min=$(sed -n 's/^latency:.* min \([0-9][0-9]*\) mean [0-9.]* max [0-9][0-9]* cycles.*/\1/p' "$work/out.txt")
lat_mean=$(sed -n 's/^latency:.* min [0-9][0-9]* mean \([0-9][0-9.]*\) max [0-9][0-9]* cycles.*/\1/p' "$work/out.txt")
lat_max=$(sed -n 's/^latency:.* min [0-9][0-9]* mean [0-9.]* max \([0-9][0-9]*\) cycles.*/\1/p' "$work/out.txt")
backpressure=$(sed -n 's/^throughput:.* \([0-9][0-9]*\) in_ready stall cycles.*/\1/p' "$work/out.txt")
[ -n "$frames" ] && [ -n "$bytes" ] && [ -n "$ok" ] && [ -n "$cycles" ] && [ -n "$rate" ] &&
    [ -n "$mfps" ] && [ -n "$mhz" ] && [ -n "$period" ] && [ -n "$types" ] &&
    [ -n "$lat_min" ] && [ -n "$lat_mean" ] && [ -n "$lat_max" ] || {
    tail -20 "$work/out.txt" >&2
    fail "could not parse the testbench output"
}

check_tokens "testbench" "$doc_ver"
check_tokens "stream" "$frames $bytes $ok $((frames - ok))"
# The row reads "23 of 23 ITCH 5.0 types": the two counts are the measurement, 5.0 is the protocol.
got_types=$(printf '%s' "$types" | grep -oE '^[0-9]+ [0-9]+')
want_types=$(row_value "types mixed" | grep -oE '[0-9]+ of [0-9]+' | sed 's/ of / /')
[ "$want_types" = "$got_types" ] || fail "'types mixed': doc says $want_types, the rebuild produced $got_types"
say "'types mixed': $got_types matches the doc"
grep -qE 'input +logic +\[ *63: *0\] +in_data' fpga/itch_parser.sv &&
    grep -q 'in_bytes' fpga/itch_parser.sv ||
    fail "fpga/itch_parser.sv no longer takes 64-bit beats with an in_bytes count"
check_tokens "input width" "8 64 1 8"
check_tokens "clock" "$mhz $period"
check_tokens "backpressure" "8 $backpressure"
check_tokens "cycles driven" "$cycles"
check_tokens "throughput" "$rate"
check_tokens "throughput at 250 MHz" "$mfps"
check_tokens "latency, last byte accepted to \`out_valid\` high" "$lat_min $lat_mean $lat_max $ok"
# The 'latency method' row is prose about how the counter works, not a measurement.
say "'latency method' describes the counter, not a number this run produces"
say "RTL table rebuilt with verilator $here_ver"
