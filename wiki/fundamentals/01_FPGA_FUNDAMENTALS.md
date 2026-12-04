# 01 — FPGA Fundamentals

> "An FPGA is not a chip that runs programs. It is a chip that **becomes** a circuit."

**Contents:** [1 What is an FPGA?](#1-what-is-an-fpga) · [2 Inside the Fabric](#2-inside-the-fabric) · [3 Configuration](#3-how-configuration-works) · [4 FPGA vs CPU/GPU/ASIC](#4-fpga-vs-cpu-vs-gpu-vs-asic) · [5 Families](#5-fpga-families-you-will-encounter) · [6 SoC FPGA](#6-the-soc-fpga--best-of-both-worlds) · [7 Resource Counts](#7-how-the-fpga-counts-resources) · [8 Takeaways](#8-key-takeaways)

## 1. What is an FPGA?
**FPGA** = **Field-Programmable Gate Array**: a grid of configurable logic cells and routing, programmed after manufacturing ("in the field") by you, using software tools.

You write **HDL**, the toolchain produces a **bitstream** (binary configuration file), and loading it makes the chip physically implement your circuit. Every processing unit you describe exists as parallel hardware — no instruction fetch, no context switch, no OS jitter. A 1080p60 stream pushes ~3 GB/s of raw data; an FPGA processes it in real time, one clock per pipeline stage.

## 2. Inside the Fabric
### 2.1 Look-Up Tables (LUTs)
A **6-input LUT (LUT6)** implements **any Boolean function of 6 inputs**: a 64-entry truth table in SRAM — the 6 input bits form an address selecting one stored output bit (contents set by the bitstream).

A 3-input AND, a 4-to-1 MUX, one bit of a 4-bit adder, a threshold comparator: one (or two) LUTs each. Modern devices hold 100k–1M+ LUTs (Artix-7 XC7A200T: 134,600).

### 2.2 Flip-Flops (FFs)
A **flip-flop** is a 1-bit D register: captures D on the **rising clock edge**, holds it until the next edge. FFs make circuits **sequential** (stateful) — every pipeline register, counter, FSM state, and shift register is built from them. FPGAs pair one or more FFs with each LUT.

**Rule of thumb**: every `always @(posedge clk)` assignment maps to one FF per bit.

### 2.3 Carry Chains
Dedicated fast carry paths between adjacent LUTs let multi-bit adders and comparators run at nearly single-LUT speed — adders and counters are cheap on FPGAs.

### 2.4 DSP Slices
Multiplication is expensive in LUTs (16×16 ≈ 32+ LUTs), so FPGAs embed hardened **DSP blocks** for multiply-accumulate (MAC):

| Vendor family | DSP primitive | Multiplier width | Accumulator |
|---------------|--------------|-----------------|-------------|
| Xilinx 7-series | DSP48E1 | 25 × 18 → 48-bit | Yes (48-bit) |
| Xilinx UltraScale+ | DSP48E2 | 27 × 18 → 58-bit | Yes (58-bit) |
| Intel Cyclone V | DSP Block | 18 × 18 → 36-bit | Yes |
| Intel Arria 10 | DSP Block | 27 × 27 | Yes |

**For multiply-heavy workloads (filters, convolutions, matrix multiply, FFTs), DSP count is your most precious resource** — plan the architecture around it. (Zynq-7020: 220 DSP48E1 slices.)

### 2.5 Block RAM (BRAM)
On-chip SRAM arrays: 18/36 Kb per block, true dual-port (two independent simultaneous accesses), single-cycle read, deterministic latency, no external memory controller. Bandwidth = 2 × width × freq (32-bit @ 200 MHz = 6.4 GB/s per BRAM). Uses: **line buffers** (one or more frame rows), small frame buffers (640×480 grayscale = 2.3 Mb ≈ 65 BRAMs), weight/storage tables, FIFOs between pipeline stages.

| Board | BRAM count | Total on-chip RAM |
|-------|-----------|-------------------|
| Artix-7 XC7A35T | 50 × 36 Kb | 1.8 Mb |
| Zynq-7020 | 140 × 36 Kb | 4.9 Mb |
| Zynq UltraScale+ ZU3EG | 216 × 36 Kb | 7.6 Mb |

**High-resolution frames do NOT fit in BRAM** — use external DDR + DMA: [05_MEMORY_AND_INTERFACES.md](./05_MEMORY_AND_INTERFACES.md).

### 2.6 Routing Fabric
Programmable wires and switch muxes between cells; place-and-route decides the connections. **Routing usually limits clock frequency** — long routes across the die are slow. You can't control routing directly, but you can help: pipeline long paths into shorter stages, keep related logic local, avoid unnecessarily wide chip-spanning buses, set realistic frequency targets.

### 2.7 Hard IP Blocks
Pre-built hardened silicon, far more efficient than LUT equivalents:

| Hard Block | Purpose |
|-----------|---------|
| **PCIe controller** | High-speed host interface |
| **DDR memory controller** | External LPDDR/DDR4 |
| **Ethernet MAC** (GigE, 10GigE) | Network connectivity |
| **SERDES / transceivers** | High-speed serial I/O (HDMI, DisplayPort, USB3) |
| **ARM Cortex-A core** (SoC FPGAs) | Processor on the same chip |
| **Video codec blocks** | H.264/H.265 encode/decode (some FPGAs) |
| **ADC/DAC** (some families) | Analog I/O |

Most relevant for video/embedded work: DDR controller, SERDES (HDMI/DisplayPort), ARM core.

## 3. How Configuration Works
```
HDL → Synthesis (netlist) → Place & Route → Bitstream → JTAG / QSPI load → running circuit
```
- **JTAG**: loads volatile configuration RAM — lost on power cycle; fast for iteration.
- **QSPI flash**: persistent; FPGA loads the bitstream at power-up.
- Configuration takes 10–500 ms; full compiles take 10 minutes to 2+ hours.

## 4. FPGA vs CPU vs GPU vs ASIC

| Dimension | CPU | GPU | FPGA | ASIC |
|-----------|-----|-----|------|------|
| Flexibility | Highest | High | High | None (fixed forever) |
| Peak throughput | Low–Med | Very high (batched) | Med–High | Highest |
| Latency | ms | ms (batched) | us (deterministic) | us |
| Power efficiency | Low | Med | High | Very high |
| Development time | Hours | Hours–Days | Weeks–Months | Years |
| NRE cost | None | None | None | $1M–$100M+ |
| Custom bit width | No | No (FP16/INT8) | Yes (1-bit to 64-bit) | Yes |
| Real-time guarantee | No | No | Yes | Yes |

**FPGAs win**: real-time streaming (no OS jitter), custom precision (10-bit pixels, 12-bit weights), low-power edge deployment, prototyping vs ASIC tape-out, exotic peripheral timing/protocols.
**FPGAs lose**: irregular hard-to-pipeline algorithms, when a CPU/GPU already meets latency, pervasive IEEE-754 double precision, very high volume (ASIC cheaper per unit at scale).

## 5. FPGA Families You Will Encounter
**Xilinx (now AMD-Xilinx):**

| Family | Target | Common dev boards |
|--------|--------|------------------|
| Artix-7 | Low cost, low power | Nexys A7, Basys 3, Arty A7 |
| Kintex-7 | Mid-range performance | KC705 |
| Zynq-7000 | SoC (ARM + FPGA) | ZedBoard, PYNQ-Z1/Z2, Cora Z7 |
| UltraScale+ | High performance | ZCU104, Alveo |
| Zynq UltraScale+ MPSoC | High-end SoC | ZCU102, KV260 |

**Intel (Altera):**

| Family | Target | Common dev boards |
|--------|--------|------------------|
| Cyclone IV/V | Low cost | DE0-Nano, DE10-Lite |
| Arria 10 | Mid-range | Arria 10 GX dev kit |
| Stratix 10 | High performance | Stratix 10 dev kit |
| Intel SoC FPGA | ARM + FPGA | DE10-Nano (Cyclone V SoC) |

**Lattice**: small, low-power glue logic and simple interfaces; few DSPs. **Microchip (Microsemi)**: radiation-hardened and mixed-signal; rare in academic projects.

## 6. The SoC FPGA — Best of Both Worlds
SoC FPGAs (Xilinx Zynq) put a processor and FPGA fabric on one chip:
- **PS (Processing System)** — ARM cores (dual Cortex-A9 in Zynq-7000; A53 + R5 in UltraScale+ MPSoC), DDR controller, peripherals. Runs Linux/bare-metal: file I/O, Ethernet, USB, display management, application logic.
- **PL (Programmable Logic)** — the LUT/FF/DSP/BRAM fabric: your custom real-time datapath and accelerators.
- **AXI bus** connects PS ↔ PL with high-bandwidth, low-latency transfers.

Example: Zynq-7020 = dual Cortex-A9 + 53,200 LUTs + 220 DSPs + 140 BRAMs. This PS-for-control / PL-for-pixels split is exactly how camera pipelines are built.

## 7. How the FPGA Counts Resources
Synthesis/implementation utilization report:
```
+----------------------------+-------+-------+-------+
| Resource                   |  Used | Avail |  Util |
+----------------------------+-------+-------+-------+
| LUT                        |  8420 | 53200 | 15.8% |
| LUTRAM                     |   312 | 17400 |  1.8% |
| FF                         | 12840 | 106400| 12.1% |
| BRAM 36K                   |    18 |   140 | 12.9% |
| DSP                        |    32 |   220 | 14.5% |
| IO                         |    48 |   200 | 24.0% |
+----------------------------+-------+-------+-------+
```
**Red flags**: LUT > 70% → routing congestion, timing suffers; BRAM > 80% → rethink data storage; DSP > 80% → pipeline DSPs harder or reduce parallelism; IO → check pin count against the physical board.

## 8. Key Takeaways
1. FPGAs implement circuits, not programs — the entire design exists simultaneously in hardware.
2. The fundamental unit is the **LUT** (logic) paired with a **FF** (state).
3. **DSP slices** are the bottleneck for multiply-heavy workloads (filters, convolutions).
4. **BRAM** suits line buffers and small frames; high-resolution frames need DDR.
5. **SoC FPGAs** (Zynq) pair an ARM processor with fabric — ideal for processor + custom real-time logic.
6. Configuration is not instantaneous: compiles take 10 minutes to 2+ hours.
7. Routing determines speed — keep logic close together and pipeline long paths.

**Next**: [02 — Digital Design Prerequisites](./02_DIGITAL_DESIGN_PREREQUISITES.md) · Board-specific numbers and the project learning path: [`../vision/15_LEARNING_PATH.md`](../vision/15_LEARNING_PATH.md)
