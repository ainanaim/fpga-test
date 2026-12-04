# 02 — Digital Design Prerequisites

> Before writing HDL, understand **how digital circuits think** — the foundations under every FPGA design.

**Contents:** [1 Number Systems](#1-number-systems-and-representation) · [2 Combinational Logic](#2-combinational-logic) · [3 Sequential Logic](#3-sequential-logic-and-state) · [4 Clock Domains](#4-clock-domains) · [5 Setup/Hold Timing](#5-timing-setup-hold-and-critical-paths) · [6 Pipelining](#6-pipelining) · [7 FSMs](#7-finite-state-machines-fsms) · [8 CDC](#8-synchronization-clock-domain-crossing) · [9 Reset](#9-reset-strategy) · [10 Fixed-Point](#10-fixed-point-arithmetic) · [11 Software-Engineer Pitfalls](#11-common-pitfalls-for-software-engineers)

## 1. Number Systems and Representation

| Format | Description | Example (decimal 42) |
|--------|-------------|----------------------|
| Binary | Base-2 | `0b00101010` |
| Hex | Base-16 | `0x2A` |
| Unsigned | No sign bit, range [0, 2^N − 1] | 8-bit: 0–255 |
| Signed (two's complement) | MSB is sign; range [−2^(N-1), 2^(N-1)−1] | 8-bit: −128–127 |

**Two's complement** is universal in digital design. Negation: flip all bits, add 1: `42 = 0010 1010` → flip `1101 0101` → +1 = `1101 0110` (−42).

Hardware integers have **fixed width** (unlike Python); overflow wraps silently: 8-bit `255 + 1 = 0`. **Saturation** (clamp instead of wrap) must be explicitly designed — critical for pixel arithmetic, where adding two 8-bit pixels can wrap to 0.

## 2. Combinational Logic
No memory — outputs depend only on current inputs.
```
AND: Y = A & B    OR: Y = A | B    NOT: Y = ~A
XOR: Y = A ^ B    NAND: Y = ~(A & B)    NOR: Y = ~(A | B)
```

| Structure | Description | Vision use |
|-----------|-------------|------------|
| Multiplexer (MUX) | Select one of N inputs | Pixel routing |
| Decoder | 1-of-N output | Address decoding |
| Encoder/Priority Encoder | Compress binary | Feature extraction |
| Comparator | A == B, A > B | Threshold |
| Adder | A + B with carry | Accumulation |
| Shifter | Barrel shift; ×/÷ by power of 2 | Scaling |

**Propagation delay**: each logic level adds ~0.1–0.5 ns; multi-level logic sums them, and routing adds more — this limits maximum clock frequency: `Input → [LUT1] → [LUT2] → [LUT3] → Output ≈ 0.9 ns + routing`.

## 3. Sequential Logic and State
Flip-flops add memory: output depends on **current inputs AND past state**. On each rising clock edge `Q <= D`; between edges Q holds.

**Golden rule**: all state is registers, and registers change only at clock edges. Synchronous design is predictable and analyzable; asynchronous circuits exist but are extremely hard to design correctly.
```
Register:       N FFs in parallel
Shift register: FFs in series — data shifts each cycle
Counter:        register that increments each cycle
Accumulator:    register that adds an input each cycle
```
A W-wide shift register is a **line delay** (one full row of pixels) — extremely useful in image processing.

## 4. Clock Domains
All FFs sharing a clock signal form a **clock domain**. Period 10 ns ↔ frequency 100 MHz. Common clocks in vision designs:
- Pixel clock: 148.5 MHz (1080p60, standard HDMI); 74.25 MHz (1080p30 / 720p60)
- Processing clock: 100–200 MHz fabric clock — this project uses **pl_clk0 = 100 MHz** with a **4 pixels/clock** video chain
- Memory interface: 300–533 MHz (DDR controller, internally doubled)

**Clock skew**: the clock's routing delay varies across the die. FPGA tools distribute clocks through dedicated global/regional **clock buffers** with minimal skew — always use them; never use an ordinary signal as a clock.

## 5. Timing: Setup, Hold, and Critical Paths
- **Setup time (Tsu)**: D must be stable for a minimum time *before* the clock edge.
- **Hold time (Th)**: D must remain stable for a minimum time *after* the edge.
- Violating either risks **metastability** — the FF latches an unpredictable value.
```
            Setup window      Hold window
                |<--Tsu-->|<--Th-->|
D: ════════════XXXXXXXXXXXXXXXXXXX══════════
CLK:          ___↑
```
The **critical path** is the longest combinational path between any two FFs; its delay sets the maximum clock frequency: `Fmax = 1 / (Tsetup + Tcritical_path + Tskew)`. A 7 ns path + 1 ns setup/skew budget → 1/8 ns = 125 MHz max.

**Fixing a failing path**: (1) insert a pipeline register mid-path, (2) restructure to fewer logic levels, (3) tool retiming, (4) lower the frequency target (last resort).

**Timing reports** — learn to read them:
```
Path: FF_A/Q → LUT_1 → LUT_2 → LUT_3 → FF_B/D
Data arrival time:  7.823 ns
Data required time: 7.500 ns
Slack:              -0.323 ns  ← NEGATIVE = FAIL
```
Negative slack = timing violation = your design is wrong. Period.

## 6. Pipelining
**The most important design pattern in FPGA development**: turn a slow multi-cycle computation into a high-throughput streaming operation. Without pipelining:
```
Stage 1 → Stage 2 → Stage 3 → Stage 4
 4 ns      3 ns      5 ns      2 ns      total 14 ns → Fmax ≈ 71 MHz
```
With registers between stages:
```
Stage 1 →[FF]→ Stage 2 →[FF]→ Stage 3 →[FF]→ Stage 4
Fmax = 1 / slowest stage = 1/5 ns = 200 MHz
Latency = 4 cycles;  Throughput = 1 result per cycle (200M/s)
```

| Property | No Pipeline | 4-stage Pipeline |
|----------|------------|-----------------|
| Latency | 14 ns (1 cycle) | 20 ns (4 cycles @ 5 ns) |
| Throughput | 71M/s | 200M/s |
| Resource usage | Low (no extra FFs) | Higher (3 extra FF stages) |

For streaming video, **throughput matters more than latency** — one pixel per clock, every clock.

**Key rule: every pipeline stage must accept new data every cycle.** If a stage stalls, upstream must hold its output (backpressure) — handled with **valid/ready handshaking** (AXI4-Stream): [05_MEMORY_AND_INTERFACES.md](./05_MEMORY_AND_INTERFACES.md).

## 7. Finite State Machines (FSMs)
A discrete set of states and transitions between them:
```
[IDLE] ──start──> [LOAD] ──done──> [PROCESS] ──done──> [OUTPUT] ──> [IDLE]
```
- **Moore**: outputs depend only on current state (cleaner, more stable).
- **Mealy**: outputs depend on state AND inputs (fewer states, but glitchy).

In HDL: encode states as `localparam`/`enum`; use separate `always` blocks for (1) the state register, (2) next-state logic, (3) output logic. FSMs sequence vision systems: frame capture, DMA initiation, processing triggers, result readout.

## 8. Synchronization: Clock Domain Crossing
Never wire a signal directly across clock domains (e.g., 74.25 MHz pixel → 100 MHz processing): the receiving FF may sample mid-transition → **metastability** → unpredictable output.

| Technique | Use when |
|-----------|---------|
| **2-FF synchronizer** | Single-bit control signal crossing |
| **Handshake synchronizer** | Slow control signals |
| **Async FIFO** | Multi-bit data stream crossing |
| **Shared BRAM with Gray-code pointers** | High-bandwidth crossing |

The **async FIFO** (Gray-coded read/write pointers) is the standard solution for video pixel data crossing domains; vendors provide an IP core. **Never** cross multi-bit signals unsynchronized — a common beginner mistake causing intermittent, hard-to-debug failures.

## 9. Reset Strategy

| Style | Synchronous Reset | Asynchronous Reset |
|-------|-------------------|-------------------|
| When applied | Only at clock edge | Immediately, any time |
| Xilinx preferred | Yes | Only if necessary |
| HDL pattern | `if (rst) Q <= 0;` inside `always @(posedge clk)` | `always @(posedge clk or posedge rst)` |
| Risk | Reset may not catch all failures | Glitches on reset line can corrupt state |

**Xilinx best practice**: synchronous, active-high reset in most cases. Reset only FFs that strictly require it — excessive reset logic consumes routing resources.

## 10. Fixed-Point Arithmetic
Floating point is expensive (~200 LUTs and multiple cycles for a single-precision FP adder). Pixels are integers (8/10/12-bit); filter coefficients become fixed-point fractions. **Q-format**: `Qm.n` = m integer bits, n fractional bits. Example — Gaussian coefficient 0.0625 = 1/16: scale by 16, store as integer, shift the result back:
```
Floating point:  128.0 × 0.0625 = 8.0         (expensive)
Fixed point:     128 × 1 = 128, then >> 4 = 8  (free: just a shift)
```
**Bit growth**: M-bit × N-bit multiply produces an (M+N)-bit result. Decide explicitly where to truncate (lose precision) or saturate (prevent overflow) — design datapath widths carefully.

## 11. Common Pitfalls for Software Engineers

| Software assumption | FPGA reality |
|--------------------|-------------|
| Variables hold values | Signals describe connections — assigning in two places creates a conflict |
| Code runs top-to-bottom | All `always` blocks run simultaneously every clock cycle |
| Arrays index into memory | Bit-slicing `[7:0]` selects specific wires |
| `if/else` is branching | Combinational `if/else` generates a MUX, not a branch |
| Loops iterate over time | Unrolled `for` loops generate parallel hardware |
| Division is easy | Hardware division is expensive; multiply by reciprocal instead |
| Floating point is default | Fixed-point is the FPGA default; FP requires explicit IP |
| Functions call and return | Pipelined modules have latency in cycles, not returns |
| Debugging with print() | Synthesis warnings, simulation waveforms, ILA (optional, needs JTAG cable) |

**Next**: [03 — HDL and HLS](./03_HDL_AND_HLS.md)
