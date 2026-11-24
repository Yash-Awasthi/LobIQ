#!/usr/bin/env bash
# rebuilds: the Yosys cell counts for the itch_hdr_counts extract printed in the doc.
source "$(dirname "$0")/lib.sh"
need_doc
# This doc carries no result-header: it quotes the extract and the exact command instead.
cmd=$(awk '/^## Exact command/ { seen = 1; next } seen && /^```/ { if (inb) exit; inb = 1; next } inb && NF' "$doc" | head -1)
[ -n "$cmd" ] || fail "the doc no longer quotes an exact yosys command"
say "doc command: $cmd"
need_cmd yosys "yosys 0.33"
doc_ver=$(sed -n 's/.*Yosys \([0-9.]*\) (git sha1 \([0-9a-f]*\)).*/\1 \2/p' "$doc" | head -1)
here_ver=$(yosys -V 2>/dev/null | sed -n 's/^Yosys \([0-9.]*\) (git sha1 \([0-9a-f]*\)).*/\1 \2/p' | head -1)
[ -n "$doc_ver" ] || fail "the doc no longer names the Yosys version and git sha1"
[ "$doc_ver" = "$here_ver" ] ||
    skip "needs Yosys $doc_ver (the version the doc quotes); this host has '${here_ver:-unknown}'"
[ "$dry" = 1 ] && { say "ready: yosys $here_ver"; exit 0; }

# The extract is in the doc's appendix; write it to the temp dir, never the repository.
awk '/^```systemverilog/ { f = 1; next } /^```/ { f = 0 } f' "$doc" >"$work/itch_hdr_counts.sv"
[ -s "$work/itch_hdr_counts.sv" ] || fail "the doc's systemverilog appendix is empty"
grep -q 'module itch_hdr_counts' "$work/itch_hdr_counts.sv" || fail "the appendix is not itch_hdr_counts"

(
    cd "$work" || exit 1
    bash -o pipefail -c "$cmd"
) >"$work/yosys.log" 2>&1 || {
    tail -20 "$work/yosys.log" >&2
    fail "the doc's yosys command exited non-zero"
}

# The quoted summary fence, compared line by line.
awk '/^The relevant summary/ { seen = 1; next } seen && /^```/ { if (inb) exit; inb = 1; next } inb' \
    "$doc" >"$work/doc-stat.txt"
[ -s "$work/doc-stat.txt" ] || fail "the doc no longer quotes the yosys summary"
awk '/^ +Number of wires:/ { f = 1 } f { print } f && /^     \$_XOR_/ { exit }' \
    "$work/yosys.log" >"$work/run-stat.txt"
[ -s "$work/run-stat.txt" ] || fail "yosys printed no statistics block"
compare_lines "$work/doc-stat.txt" "$work/run-stat.txt" "yosys statistics"
grep -q 'Found and reported 0 problems' "$work/yosys.log" || fail "yosys check reported problems"
say "yosys check: 0 problems"

cells=$(sed -n 's/^ *Number of cells: *\([0-9][0-9]*\).*/\1/p' "$work/run-stat.txt" | head -1)
ff=$(awk '$1 == "$_SDFFE_PP0P_" { print $2; exit }' "$work/run-stat.txt")
wires=$(sed -n 's/^ *Number of wires: *\([0-9][0-9]*\).*/\1/p' "$work/run-stat.txt" | head -1)
bits=$(sed -n 's/^ *Number of wire bits: *\([0-9][0-9]*\).*/\1/p' "$work/run-stat.txt" | head -1)
[ -n "$cells" ] && [ -n "$ff" ] && [ -n "$wires" ] && [ -n "$bits" ] || fail "yosys printed an incomplete statistics block"
if grep -qE '\$dfxt|^\s+\$_DFF' "$work/run-stat.txt"; then
    fail "the mapped result contains a DFF cell; the doc says it contains none"
fi
grep -q '\[767:0\] *out_counts' "$work/itch_hdr_counts.sv" &&
    grep -q 'i < 24' "$work/itch_hdr_counts.sv" &&
    grep -q 'counts\[i\*32' "$work/itch_hdr_counts.sv" ||
    fail "the extract no longer declares 24 x 32 bits of counters"

check_tokens "total cells" "$cells"
# The flip-flop row also names the cell type, whose digits are part of its name ($_SDFFE_PP0P_),
# so compare the count first and then the type and the 24 x 32 declaration separately.
ff_cell=$(row_value "of which flip-flops")
ff_doc=$(printf '%s' "$ff_cell" | tr -d ',' | grep -oE '^[0-9]+')
[ "$ff_doc" = "$ff" ] || fail "'of which flip-flops': doc says $ff_doc, the rebuild produced $ff"
printf '%s' "$ff_cell" | grep -qF '$_SDFFE_PP0P_' ||
    fail "the doc's flip-flop row no longer names \$_SDFFE_PP0P_"
say "'of which flip-flops': $ff matches the doc, all \$_SDFFE_PP0P_"
check_tokens "combinational cells" "$((cells - ff))"
check_tokens "wires" "$wires $bits"
# 'block' and 'target' name the source and the command, not a measurement: the command run above
# is the doc's, and the module name is checked. The commit in the block row is the historical one.
say "'block' and 'target' rows describe the source and the command, not a number this run produces"
say "synthesis table rebuilt with yosys $here_ver"
