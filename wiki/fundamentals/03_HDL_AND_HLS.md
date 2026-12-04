# 03 — HDL and High-Level Synthesis

> Two ways to describe hardware: **RTL** (write the circuit in Verilog/VHDL) or **HLS** (let a tool compile C++ into circuits). Neither is strictly better — the choice depends on your goal.

**Contents:** [1 Design Entry Landscape](#1-the-design-entry-landscape) · [2 Verilog](#2-verilog--the-dominant-rtl-language) · [3 SystemVerilog](#3-systemverilog--modern-verilog) · [4 VHDL](#4-vhdl--the-other-rtl-language) · [5 HLS](#5-high-level-synthesis-hls) · [6 Choosing Your Path](#6-choosing-your-path) · [7 Simulation](#7-simulation-basics) · [8 Style Guide](#8-hdl-style-guide-for-vision-designs)

## 1. The Design Entry Landscape
```
Python / MATLAB                 ← algorithm prototyping only (not synthesizable)
HLS C++ / OpenCL                ← Vitis HLS / Intel HLS; generates RTL
Verilog / SystemVerilog / VHDL  ← RTL: direct circuit description
Gate-level netlist              ← synthesis output (never hand-written)
FPGA bitstream                  ← loaded onto the device
```
You work at the RTL or HLS level; everything above is algorithmic exploration, everything below is handled by tools.

## 2. Verilog — the Dominant RTL Language
Verilog (IEEE 1364, merged into SystemVerilog IEEE 1800) dominates FPGA/ASIC design. Every design unit is a **module**:
```verilog
module my_module (
    input  wire        clk,
    input  wire        rst_n,       // active-low reset
    input  wire [7:0]  data_in,
    output reg  [7:0]  data_out
);
wire [7:0] shifted;
assign shifted = data_in >> 1;               // combinational
always @(posedge clk or negedge rst_n) begin // sequential (register)
    if (!rst_n) data_out <= 8'h00;
    else        data_out <= shifted;
end
endmodule
```

| Concept | Description |
|---------|-------------|
| `wire` | Combinational connection (no memory) |
| `reg` | Signal assigned in an `always` block (can be FF or latch) |
| `assign` | Continuous assignment — combinational logic |
| `always @(posedge clk)` | Clocked process — sequential logic (FFs) |
| `always @(*)` | Combinational process |
| `<=` (non-blocking) | Clocked blocks — RHS evaluated before updating |
| `=` (blocking) | Combinational blocks — evaluates immediately |
| `parameter` | Compile-time constant (reusable modules) |
| `generate` | Generates repeated hardware (e.g., array of modules) |

### Critical rule: non-blocking vs blocking assignment
```verilog
// CORRECT: clocked logic uses <= — this SWAPS a and b
always @(posedge clk) begin
    a <= b;  // a gets OLD b
    b <= a;  // b gets OLD a
end
// WRONG as a swap: blocking = updates immediately
always @(posedge clk) begin
    a = b;   b = a;   // b gets a — which is now b (no swap!)
end
```
One of the most common Verilog bugs.

**Number literals:** `8'b1010_1010` (binary), `8'hAA` (hex), `12'd42` (decimal), `1'b1` (single bit), `4'bz` (high-impedance/tri-state), `4'bx` (unknown — simulation only).

### Hierarchy and parameterizable modules
```verilog
threshold_filter #(.THRESHOLD(128)) filter_inst (
    .clk(clk), .data_in(pixel_data), .data_out(filtered_pixel));
```
Parameters are essential for reusable vision IP:
```verilog
module rgb_to_gray #(parameter DATA_WIDTH = 8) (
    input  wire [DATA_WIDTH-1:0] r, g, b,
    output wire [DATA_WIDTH-1:0] gray
);
    // 0.299R + 0.587G + 0.114B ≈ (77R + 150G + 29B) >> 8
    wire [DATA_WIDTH+7:0] sum;
    assign sum  = (8'd77 * r) + (8'd150 * g) + (8'd29 * b);
    assign gray = sum[DATA_WIDTH+7:8];   // right shift by 8
endmodule
```

## 3. SystemVerilog — Modern Verilog
SystemVerilog (IEEE 1800) adds `logic` (ends the reg/wire confusion), `always_ff`/`always_comb`/`always_latch` (intent checking), `interface`, `enum`, `struct`, `package`, and powerful testbench features. **Recommendation: write RTL in SystemVerilog** — the `always_ff`/`always_comb` distinction catches a whole class of errors at synthesis time.
```systemverilog
typedef enum logic [1:0] {IDLE, CAPTURE, PROCESS, OUTPUT} state_t;
state_t state, next_state;
always_ff @(posedge clk) begin
    if (rst) state <= IDLE;
    else     state <= next_state;
end
always_comb begin
    next_state = state;              // default: hold state
    case (state)
        IDLE:    if (start)    next_state = CAPTURE;
        CAPTURE: if (captured) next_state = PROCESS;
        PROCESS: if (done)     next_state = OUTPUT;
        OUTPUT:                next_state = IDLE;
    endcase
end
```

## 4. VHDL — the Other RTL Language
VHDL (IEEE 1076) is verbose and strongly typed; common in European academia, aerospace, and defense.
```vhdl
entity my_module is
    port (clk : in std_logic;
          data_in  : in  std_logic_vector(7 downto 0);
          data_out : out std_logic_vector(7 downto 0));
end entity;
architecture rtl of my_module is
begin
    process(clk) begin
        if rising_edge(clk) then
            data_out <= '0' & data_in(7 downto 1);  -- right shift
        end if;
    end process;
end architecture;
```
**Use Verilog/SystemVerilog** unless your institution mandates VHDL — most open-source FPGA cores and community examples are Verilog.

## 5. High-Level Synthesis (HLS)
Write the algorithm in C/C++; the tool generates RTL: `C++ + pragmas → Vitis HLS / Intel HLS → RTL module → normal synthesis/P&R`.
```cpp
#include "hls_stream.h"
#include "ap_int.h"
void gaussian_blur(hls::stream<ap_uint<8>>& pixel_in,
                   hls::stream<ap_uint<8>>& pixel_out, int width, int height) {
#pragma HLS INTERFACE axis port=pixel_in
#pragma HLS INTERFACE axis port=pixel_out
#pragma HLS PIPELINE II=1   // Initiation Interval = 1: new input every cycle
    // HLS generates pipelined hardware from whatever C++ you write here
}
```

| Pragma | Effect |
|--------|--------|
| `#pragma HLS PIPELINE II=1` | Pipeline the loop — accept new input every 1 cycle |
| `#pragma HLS UNROLL factor=4` | Unroll loop 4× — 4 iterations in parallel |
| `#pragma HLS DATAFLOW` | Pipeline functions like an assembly line (producer-consumer) |
| `#pragma HLS ARRAY_PARTITION dim=1 complete` | Split array into registers (parallel access) |
| `#pragma HLS INTERFACE axis` | Generate AXI4-Stream interface |
| `#pragma HLS INTERFACE m_axi` | Generate AXI4 master interface (DMA-capable) |
| `#pragma HLS RESOURCE variable=x core=RAM_2P_BRAM` | Use BRAM for array `x` |

**Arbitrary-width types** map directly to hardware: `ap_uint<10>` (10-bit unsigned), `ap_int<16>` (16-bit signed), `ap_fixed<16,8>` (16-bit fixed-point: 8 integer + 8 fractional bits).

### RTL vs HLS trade-offs

| Aspect | RTL (Verilog) | HLS (C++) |
|--------|--------------|-----------|
| Development speed | Slow | Fast |
| Code understandability | Low (for beginners) | High |
| Generated quality (QoR) | Excellent (you control) | Good (tool decides) |
| Fine-grained control | Full | Limited (via pragmas) |
| Timing closure ease | Manual | Semi-automatic |
| Debugging | Simulation waveforms | C simulation + cosim |
| Learning curve | Steep | Moderate |
| Portability | Pure RTL: high (ASIC-transferable); vendor IP: low | Low (tool/pragma-specific) |

## 6. Choosing Your Path
- **Live video >60 fps or pixel-synchronous output timing** → RTL: guaranteed II=1 pipelines and exact cycle control.
- **Learning FPGA fundamentals** → RTL first; you must understand RTL even if you eventually use HLS.
- **Inherently sequential/iterative algorithms, CNN/ML layers** → HLS (DATAFLOW) or Vitis AI.
- **Fast prototyping of compute blocks** → HLS.

This project's pixel path is hand-written RTL: cycle-exact, signal-level debuggable, and **ASIC-transferable** (pure RTL ports to an ASIC flow; vendor IP and HLS output do not). A sensible learning order: RTL fundamentals (2–4 weeks) → basic image ops in RTL (grayscale, threshold, simple filters) → HLS for complex compute blocks → mix both (RTL pixel-synchronous path, HLS computation).

## 7. Simulation Basics
**Simulation is mandatory** — you cannot test FPGA designs on hardware alone. A testbench is non-synthesizable code that drives your DUT (Device Under Test):
```verilog
module tb_my_filter;
reg clk = 0;
always #5 clk = ~clk;                 // 100 MHz (10 ns period)
reg  [7:0] pixel_in;
wire [7:0] pixel_out;
my_filter dut (.clk(clk), .pixel_in(pixel_in), .pixel_out(pixel_out));
initial begin
    $dumpfile("waveform.vcd"); $dumpvars(0, tb_my_filter);
    pixel_in = 8'd0; #20;  pixel_in = 8'd128; #20;  pixel_in = 8'd255; #20;
    $finish;
end
endmodule
```

| Tool | License | Notes |
|------|---------|-------|
| **ModelSim / Questa** | Vendor lite versions | Industry standard |
| **Vivado Simulator (xsim)** | Free with Vivado | Adequate for most tasks |
| **Icarus Verilog (iverilog)** | Open source | Great for learning |
| **Verilator** | Open source | Fastest; converts to C++ |
| **GHDL** | Open source | VHDL only |

Workflow: testbench → simulate → check waveforms in GTKWave (free) or Vivado. For image/video DUTs, read pixels from a file (`.pgm`/`.csv`/binary), drive them through, write output back, and compare against a Python/MATLAB reference:
```verilog
initial begin
    fd = $fopen("input_image.bin", "rb");
    while (!$feof(fd)) begin
        pixel = $fgetc(fd);
        @(posedge clk); pixel_in = pixel;
    end
    $fclose(fd);
end
```

## 8. HDL Style Guide for Vision Designs
```
src/rtl/{top,pipeline,control,common}/  ← integration, pixel stages, FSMs, reusable primitives
sim/{tb_*.sv, models/}                  ← testbenches, behavioral device models
constraints/*.xdc                       ← timing and pin constraints
```
Naming: `clk_pixel`/`clk_proc` (clock domains), `rst_n` (active-low suffix `_n`), `vsync`/`hsync`, `pixel_valid`, `pixel_data`, `frame_start`/`line_end` (1-cycle pulses), `*_q` (registered FF outputs).

**Parameterize image dimensions — never hardcode magic numbers:**
```verilog
parameter IMG_WIDTH = 1920, IMG_HEIGHT = 1080, PIXEL_BITS = 8;
// BAD: if (col_cnt == 1920)    GOOD: if (col_cnt == IMG_WIDTH)
```
**Reset everything that matters:**
```systemverilog
always_ff @(posedge clk)
    if (rst) begin
        pixel_out <= '0; pixel_valid <= 1'b0; col_cnt <= '0; row_cnt <= '0;
    end else begin /* normal operation */ end
```

**Next**: [04 — Toolchain and Design Flow](./04_TOOLCHAIN_AND_FLOW.md)
