# RTL synthesis estimate: ITCH header/length decoder and counter bank

<!-- result-header
machine: x86-64 4-core, Ubuntu 24.04, Yosys 0.33 (Docker container, WSL2 host)
date: 2026-11-25
commit: bda00f5
seed: none
train: none
test: none
chosen: none
command: yosys -p 'read_verilog itch_hdr_counts.v; synth -top itch_hdr_counts; stat'
raw: the synthesis extract in the appendix of this file, not a stored store
-->

**This is an untimed synthesis estimate, not a place-and-route result, and it is unverified on
hardware.** Yosys maps the block to generic gates with `synth`; nothing is placed, routed, timed or
checked against a real FPGA's LUTs, carry chains or I/O. There is no clock constraint, no achieved
frequency, and no claim that the numbers below match any board. They are a cell count for one
extracted sub-block, not an area for `fpga/itch_parser.sv` as a whole.

| item | value |
|---|---|
| tool | Yosys 0.33 (git sha1 2584903a060), Ubuntu 24.04 package |
| block | `itch_hdr_counts`, a synthesis extract of the header/length decoder and the per-type counter bank from `fpga/itch_parser.sv` at commit `7340d82` |
| target | generic gates from yosys `synth` (`-top itch_hdr_counts`, no `-family`, no vendor tool, no liberty file) |
| total cells | 7847 |
| of which flip-flops | 768, all `$_SDFFE_PP0P_` (24 counters x 32 bits) |
| combinational cells | 7079 |
| wires | 7048 (`Number of wires`), 8663 wire bits |

## Exact command

Run in an empty directory containing the extract shown in the appendix:

```
yosys -p "read_verilog -sv itch_hdr_counts.sv; hierarchy -check -top itch_hdr_counts; proc; opt; synth -top itch_hdr_counts; stat"
```

The relevant summary, quoted from the Yosys 0.33 run:

```
   Number of wires:               7048
   Number of wire bits:           8663
   Number of public wires:          13
   Number of public wire bits:    1597
   Number of memories:               0
   Number of memory bits:            0
   Number of processes:              0
   Number of cells:               7847
     $_ANDNOT_                    1803
     $_AND_                         22
     $_MUX_                        845
     $_NAND_                        24
     $_NOR_                         80
     $_NOT_                        610
     $_ORNOT_                      295
     $_OR_                        3228
     $_SDFFE_PP0P_                 768
     $_XNOR_                        21
     $_XOR_                        151
```

`$_SDFFE_PP0P_` is a positive-edge flip-flop with synchronous reset and enable, 768 of them, exactly
one per bit of the 24 x 32-bit counter bank. There are no `$dfxt` or `$_DFF` cells in the mapped
result. Yosys also ran `check` after mapping and reported `Found and reported 0 problems`.

## What was synthesised, and what was not

The block under synthesis contains, copied from the parser:

- `length_of`, the ITCH 5.0 message-length table (six-bit result, 23 known type bytes plus default);
- `type_index`, the type-byte to counter-bank index table (24 slots, index 0 unknown);
- the `len`/`want` status decoder that produces `out_status` (0 ok, 1 truncated, 2 bad length,
  3 unknown type);
- the 24 x 32-bit per-type counter bank with synchronous reset, incremented on announcement exactly
  as the parser's first `always_ff` does for `status == 0` and `status == 3`;
- `out_types_seen`, the count of non-zero known counters.

It deliberately excludes the rest of `fpga/itch_parser.sv`: the 512-bit shift buffer, the 8-byte beat
acceptance and `in_ready`/`skip` logic, the 51-byte frame assembly, and the per-type output field
extraction and muxing. Those are where most of the parser's area would sit, so 7847 generic cells is
not a full-parser figure and must not be quoted as one.

## Why an extract rather than the whole module

Yosys 0.33 cannot parse the module as written. Its frontend rejects the unpacked array port
`output logic [31:0] out_counts [24]` at `fpga/itch_parser.sv:31`:

```
itch_parser.sv:31: ERROR: syntax error, unexpected '[', expecting ',' or '=' or ')'
```

Two smaller frontend adjustments were also needed in the extract: string case items became their
ASCII byte values (`8'h53` for `S`, and so on), and `return <expr>` in the two functions became an
assignment to the function name. Those are syntax-only rewrites of the same tables; the case arms,
widths and values are unchanged. The counter output is a packed 768-bit vector instead of the
unpacked array port. All of this is visible in the appendix.

## Appendix: the exact extract

```systemverilog
// Temporary synthesis extract of fpga/itch_parser.sv, kept outside the repository.
// length_of and type_index are copied from the parser with string case items written as
// their ASCII byte values, and the function result assigned to its own name, both forms
// that the yosys 0.33 frontend accepts. The status decoder mirrors the len/want branches
// of the parser's first always_comb, and the counter bank mirrors the announce &&
// status == 0 / status == 3 branches of its first always_ff. out_counts is 24 x 32 packed
// so yosys can elaborate it (the parser's unpacked array port is rejected by that frontend).
module itch_hdr_counts (
    input  logic         clk,
    input  logic         rst,
    input  logic         announce,
    input  logic [ 7:0]  typ,
    input  logic [15:0]  len,
    output logic [ 1:0]  status,
    output logic [ 5:0]  want,
    output logic [767:0] out_counts,
    output logic [ 4:0]  out_types_seen
);

  function automatic logic [5:0] length_of(input logic [7:0] t);
    case (t)
      8'h53, 8'h57: length_of = 12;            // S W
      8'h52: length_of = 39;                   // R
      8'h48: length_of = 25;                   // H
      8'h59, 8'h4E: length_of = 20;            // Y N
      8'h4C: length_of = 26;                   // L
      8'h56, 8'h4A, 8'h55: length_of = 35;     // V J U
      8'h4B: length_of = 28;                   // K
      8'h68: length_of = 21;                   // h
      8'h41, 8'h43: length_of = 36;            // A C
      8'h46, 8'h51: length_of = 40;            // F Q
      8'h45: length_of = 31;                   // E
      8'h58: length_of = 23;                   // X
      8'h44, 8'h42: length_of = 19;            // D B
      8'h50: length_of = 44;                   // P
      8'h49: length_of = 50;                   // I
      8'h4F: length_of = 48;                   // O
      default: length_of = 0;
    endcase
  endfunction

  function automatic logic [4:0] type_index(input logic [7:0] t);
    case (t)
      8'h53: type_index = 1;   // S
      8'h52: type_index = 2;   // R
      8'h48: type_index = 3;   // H
      8'h59: type_index = 4;   // Y
      8'h4C: type_index = 5;   // L
      8'h56: type_index = 6;   // V
      8'h57: type_index = 7;   // W
      8'h4B: type_index = 8;   // K
      8'h4A: type_index = 9;   // J
      8'h68: type_index = 10;  // h
      8'h41: type_index = 11;  // A
      8'h46: type_index = 12;  // F
      8'h45: type_index = 13;  // E
      8'h43: type_index = 14;  // C
      8'h58: type_index = 15;  // X
      8'h44: type_index = 16;  // D
      8'h55: type_index = 17;  // U
      8'h50: type_index = 18;  // P
      8'h51: type_index = 19;  // Q
      8'h42: type_index = 20;  // B
      8'h49: type_index = 21;  // I
      8'h4E: type_index = 22;  // N
      8'h4F: type_index = 23;  // O
      default: type_index = 0;
    endcase
  endfunction

  logic [4:0]   idx;
  logic [767:0] counts;
  logic [4:0]   seen;

  always_comb begin
    want = length_of(typ);
    if (len == 0) status = 2'd1;
    else if (want == 0) status = 2'd3;
    else if (len < {10'b0, want}) status = 2'd1;
    else if (len > {10'b0, want}) status = 2'd2;
    else status = 2'd0;
    idx = type_index(typ);
  end

  always_comb begin
    seen = '0;
    for (int i = 1; i < 24; i++)
      if (counts[i*32 +: 32] != 0) seen = seen + 5'd1;
  end

  always_ff @(posedge clk) begin
    if (rst) begin
      counts <= '0;
    end else if (announce) begin
      if (status == 0)
        counts[idx*32 +: 32] <= counts[idx*32 +: 32] + 32'd1;
      else if (status == 3)
        counts[0 +: 32] <= counts[0 +: 32] + 32'd1;
    end
  end

  assign out_counts = counts;
  assign out_types_seen = seen;
endmodule
```
