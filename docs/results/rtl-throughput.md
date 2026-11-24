# RTL parser throughput and latency

<!-- result-header
machine: x86-64 4-core, Ubuntu 24.04, Verilator 5.020 (Docker container, WSL2 host)
date: 2026-11-25
commit: 908b6dd
seed: none
train: none
test: none
chosen: none
command: cmake -S fpga -B build/fpga -G Ninja -DCMAKE_BUILD_TYPE=Release && cmake --build build/fpga && build/fpga/itch_rtl_test
raw: the testbench's own 200,000-frame stream, generated at run time, not stored
-->

| parameter or value | value |
|---|---|
| testbench | `fpga/itch_rtl_test.cpp`, Verilator 5.020, Release build |
| stream | 200,000 frames, 8,091,784 bytes: 179,964 well-formed and 20,036 malformed frames |
| types mixed | 23 of 23 ITCH 5.0 types |
| input width | 8 bytes per beat (64-bit `in_data`, `in_bytes` 1..8) |
| clock | 250 MHz nominal, 4.0 ns period |
| backpressure | none: an 8-byte beat offered every clock, `in_ready` high throughout, 0 stall cycles |
| cycles driven | 1,011,474 |
| throughput | 0.1977 frames/cycle |
| throughput at 250 MHz | 49.4 Mframes/s |
| latency, last byte accepted to `out_valid` high | min 1, mean 1.000, max 2 cycles over the 179,964 well-formed frames |
| latency method | cycle counter incremented at every rising edge; the accepting edge is the one where accepted bytes first cover the frame's last byte, and the sample is taken after the edge where `out_valid` is high |

These numbers come from a Verilator simulation of `fpga/itch_parser.sv`, not from silicon: the clock
period is a recorded nominal for converting cycles to time, and the simulation says nothing about
achievable frequency, timing closure or I/O on a real FPGA. Reproduce with
`cmake -S fpga -B build/fpga -G Ninja -DCMAKE_BUILD_TYPE=Release`, `cmake --build build/fpga`, and
`build/fpga/itch_rtl_test`.
