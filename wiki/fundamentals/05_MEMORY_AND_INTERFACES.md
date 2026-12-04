# 05 — Memory and Interfaces

> Vision designs are data-hungry: how data moves from sensor to FPGA, through on-chip memory, and out to displays or hosts.

**Contents:** [1 Memory Hierarchy](#1-memory-hierarchy-on-fpgas) · [2 BRAM Deep Dive](#2-block-ram-bram-deep-dive) · [3 External DDR](#3-external-ddr-memory) · [4 AXI4](#4-axi4-bus-protocol) · [5 AXI4-Stream](#5-axi4-stream--pixel-streaming) · [6 DMA](#6-dma-automated-data-movement) · [7 Camera Interfaces](#7-camera-interfaces) · [8 Display Interfaces](#8-display-interfaces) · [9 Host Interfaces](#9-host-interfaces-ethernet-usb-pcie) · [10 Memory Patterns](#10-memory-architecture-patterns-for-vision)

## 1. Memory Hierarchy on FPGAs

| Level | Technology | Capacity | Access latency | Bandwidth |
|-------|-----------|----------|----------------|-----------|
| Registers | FF | Bits–Kb | 1 cycle (0 overhead) | Unlimited (direct wires) |
| Distributed RAM (LUTs) | LUT RAM | Kb | 1–2 cycles | High (parallel reads) |
| Block RAM (BRAM) | On-chip SRAM | Mb (4–8 Mb typical) | 1–2 cycles | ~100 GB/s aggregate |
| UltraRAM (URAM) | On-chip SRAM (UltraScale+) | 10s of Mb | 2–3 cycles | Very high |
| External DRAM (DDR4/LPDDR4) | Off-chip DRAM | GB | 100–300 ns (high variance) | 10–30 GB/s |

**Key insight**: BRAM = enormous bandwidth, tiny capacity; DDR = huge capacity, high latency, limited bandwidth. Good architecture minimizes DDR access. For vision: **line buffers → BRAM** (1–5 rows, low latency); **full frames → DDR** (1920×1080×3 ≈ 6 MB, won't fit in BRAM); **filter weights → BRAM/registers**; **feature maps → DDR/URAM**.

## 2. Block RAM (BRAM) Deep Dive
The Xilinx primitive is `RAMB36E2` (36 Kb):

| Mode | Depth × Width |
|------|--------------|
| Simple Dual Port (SDP) | 32K × 1, 16K × 2, … , 512 × 72 |
| True Dual Port (TDP) | Two independent ports (different addresses, widths) |

**TDP** is most useful for vision: one port writes incoming pixels, the other reads them into the pipeline.

### Line buffer inference pattern (recommended)
```systemverilog
module line_buffer #(parameter WIDTH = 1920, parameter BITS = 8) (
    input  logic             clk, wr_en,
    input  logic [$clog2(WIDTH)-1:0] wr_addr, rd_addr,
    input  logic [BITS-1:0]  wr_data,
    output logic [BITS-1:0]  rd_data
);
logic [BITS-1:0] mem [0:WIDTH-1];
always_ff @(posedge clk) begin
    if (wr_en) mem[wr_addr] <= wr_data;
    rd_data <= mem[rd_addr];   // registered output → infers BRAM
end
endmodule
```

### Line buffering for image processing
A 3×3 convolution needs 3 consecutive rows simultaneously:
```
Row N-2: [ p(n-2,0) | p(n-2,1) | ... ]  ← BRAM line buffer 0
Row N-1: [ p(n-1,0) | p(n-1,1) | ... ]  ← BRAM line buffer 1
Row N:   [ p(n,0)   | p(n,1)   | ... ]  ← current row (live)
```
Shift row N → buffer 1, row N-1 → buffer 0, then read all three at once for the 3×3 window.

| Structure | Config | BRAM 36K used |
|-----------|--------|--------------|
| 1920-pixel 8-bit line buffer | 2048×8 | 1 |
| 3-line buffer, 1920-wide 8-bit | 3×(2048×8) | 3 |
| 256-entry weight LUT | 256×16 | 1 |
| Small frame buffer (320×240 RGB) | 76,800×24 | 15 |

## 3. External DDR Memory
Full-resolution frames live in off-chip DDR. Your RTL never drives DDR pins directly — a memory controller IP (Xilinx **MIG**, Memory Interface Generator) handles all timing, training, refresh, and calibration:
```
Your RTL ──AXI4 (memory-mapped)──► MIG ──physical DDR signals──► DDR4/DDR3/LPDDR chip
```

| Property | Value (DDR4-2400) |
|----------|------------------|
| Burst length | 8 beats (minimum transaction) |
| Latency (first beat) | ~100–150 ns (~30 cycles at 200 MHz) |
| Bandwidth (1 channel, 64-bit) | 19.2 GB/s theoretical |
| Practical bandwidth | 10–14 GB/s (after overhead) |
| Refresh overhead | ~5% of time |

**The 100 ns latency problem**: a pipeline that stalls 100 ns per pixel cannot do real-time video. Solution: **DMA prefetch of entire lines into BRAM** before the pipeline needs them.

**DDR on Zynq SoCs**: the DRAM hangs off the ARM **PS**, not the PL. PL logic reaches it through the PS's **HP (High-Performance) AXI ports** — enable them in the block design, then PL masters issue AXI4 reads/writes to PS-side DDR. (This project's frame buffer uses HP0.)

## 4. AXI4 Bus Protocol
**AXI4** (Advanced eXtensible Interface 4) is the standard bus for Xilinx Zynq and most high-end FPGA SoCs — DMA, PS memory access, and peripherals all speak it. Five independent channels:

| Channel | Direction | Purpose |
|---------|-----------|---------|
| **AW** (Address Write) | Master → Slave | Write address + burst info |
| **W** (Write Data) | Master → Slave | Write data beats |
| **B** (Write Response) | Slave → Master | Write acknowledgment |
| **AR** (Address Read) | Master → Slave | Read address + burst info |
| **R** (Read Data) | Slave → Master | Read data beats |

### Valid/ready handshake (critical)
Every channel uses the same two-signal handshake:
```
Producer ──valid──► Consumer        Transfer occurs when valid AND ready
Producer ◄──ready── Consumer        are BOTH high on the same clock edge.
```
This is **backpressure**: consumer busy (ready=0) → producer holds data; producer empty (valid=0) → consumer waits. No data is ever dropped or corrupted.

### AXI4 flavors

| Variant | Use case |
|---------|----------|
| **AXI4** (full) | Memory-mapped access (DMA read/write, bursts) |
| **AXI4-Lite** | Control registers (single transactions only) |
| **AXI4-Stream** | Pixel/sample streaming (no addresses) |

For vision: **AXI4-Stream** for the pixel path, **AXI4-Lite** for configuration registers, **AXI4** for DMA.

## 5. AXI4-Stream — Pixel Streaming

| Signal | Direction | Description |
|--------|-----------|-------------|
| `TDATA` | Producer → Consumer | Pixel data (8/16/24/32 bits wide) |
| `TVALID` | Producer → Consumer | Data is valid this cycle |
| `TREADY` | Consumer → Producer | Consumer can accept data |
| `TLAST` | Producer → Consumer | Last beat of a packet (end of line) |
| `TUSER` | Producer → Consumer | Sideband: often frame start |
| `TKEEP` | Producer → Consumer | Byte enable (which TDATA bytes are valid) |

```
Camera IP            Filter Module              Display IP
TDATA/TVALID/ ──► s_axis_* ──► m_axis_* ──► TDATA/TVALID/
TLAST/TUSER       (tready flows backward)      TLAST/TUSER
```
**Frame sync convention (Xilinx Video IP)**: `TUSER[0]` = SOF (first pixel of first line); `TLAST` = EOL (last pixel of each line). You can count rows/columns purely from TUSER/TLAST — no separate sync signals needed.

TDATA can carry **multiple pixels per clock**: this project's video chain runs 4 pixels/clock at 100 MHz (pl_clk0) = 400 Mpix/s, comfortably above 1080p60's ~124 Mpix/s.

**CDC / rate matching**: between modules in different clock domains or at different rates, insert an **async FIFO** — Xilinx `axi_data_fifo` (AXI4-Stream Data FIFO) or `axis_clock_converter` (for CDC).

## 6. DMA: Automated Data Movement
**DMA** moves data between memory and streaming interfaces without CPU involvement. 1080p60 RGB capture = 1920×1080×3×60 ≈ **373 MB/s** — a CPU-managed copy would saturate the ARM core; DMA does it with ~0% CPU overhead.

### Xilinx AXI DMA IP (`axi_dma`)
```
DDR ◄─AXI4─► ┌──────────────┐
             │   AXI DMA    │  MM2S (read):  memory → AXI4-Stream → filter/display
             │              │  S2MM (write): camera → AXI4-Stream → memory
             └──────┬───────┘
                    │ AXI4-Lite (control)
                    ▼
             ARM CPU (configures DMA via register writes)
```
**Video DMA (`axi_vdma`)** for continuous capture/playback: automatic double/triple buffering, knows frame dimensions (width/height/stride), handles frame-boundary sync, runs continuously without per-frame CPU intervention.

## 7. Camera Interfaces
### MIPI CSI-2
The most common modern camera interface: 1–4 differential serial lanes, 80 Mbps–2.5 Gbps per lane; encodings RAW8/RAW10/RAW12, YUV422, RGB888. Used by OV5640/OV5647, IMX219/IMX477, AR0330…
```
Sensor ─MIPI CSI-2─► D-PHY receiver (SERDES/LVDS pins) ─► CSI-2 Rx IP
       (e.g. mipi_csi2_rx_subsystem) ─AXI4-Stream─► your pipeline
       (pixels in TDATA, line/frame sync in TLAST/TUSER)
```
Requires LVDS-capable I/O and usually a D-PHY IP — verify board support.

### Parallel camera (legacy)
Older sensors (OV7670, OV2640): 8/10/12 data lines + PCLK + HREF + VSYNC. Simpler RTL, lower speed (~96 Mbps at 12-bit), good for learning without specialized IP.

### USB camera (via ARM/Linux)
UVC camera on the PS's USB port, V4L2 capture, DMA frames from PS DDR to PL. Fine for prototyping; adds latency (not pixel-synchronous real time).

## 8. Display Interfaces
### HDMI
Uses the TMDS physical layer: 3 differential data channels + 1 clock; needs LVDS/SERDES-capable I/O. Xilinx `v_hdmi_tx_ss` IP, or open-source DVI/HDMI cores (Hamsterworks, Digilent).

| Resolution | Frame rate | Pixel clock |
|------------|-----------|-------------|
| 720p | 60 fps | 74.25 MHz |
| 1080p | 60 fps | 148.5 MHz |
| 1080p | 30 fps | 74.25 MHz |
| 4K (UHD) | 30 fps | 297 MHz |

### DisplayPort
Different encoding from HDMI; some Zynq UltraScale+ boards have native DP. The MPSoC **PS** includes a DisplayPort controller whose **DPDMA** engine scans frame buffers straight out of DDR to DP — no PL logic needed (this project's display path).

### VGA (legacy, easy)
Simplest learning interface: analog R/G/B via resistor DAC + digital HSYNC/VSYNC, directly drivable from FPGA I/O (Basys 3, Nexys A7 have VGA connectors). Timing example — 640×480@60 Hz, 25 MHz pixel clock: horizontal 640 visible + 16 front porch + 96 sync + 48 back porch = 800 total; vertical 480 + 11 + 2 + 31 = 524 total.

## 9. Host Interfaces (Ethernet, USB, PCIe)

| Interface | Throughput | Latency | Complexity | Use case |
|-----------|-----------|---------|------------|---------|
| **UART** | 1 Mbps | ~ms | Very simple | Config, debug, tiny images |
| **USB UART** | 10 Mbps | ~ms | Simple | Same as above |
| **Gigabit Ethernet** | 125 MB/s | ~ms | Moderate | Stream images, receive results |
| **10GbE** | 1.25 GB/s | ~ms | High | High-speed data |
| **PCIe Gen3 x4** | ~4 GB/s | ~us | Very high | High-bandwidth host accelerator |
| **USB 3.0** | ~350 MB/s | ~ms | High (needs IP) | Frame transfer |

For learning projects, GigE via UDP is a good choice — most boards have an Ethernet PHY and Xilinx provides the MAC IP.

## 10. Memory Architecture Patterns for Vision
### Pattern 1: Streaming (no frame buffer)
```
Camera → [Filter A] → [Filter B] → [Filter C] → Display   (BRAM line buffers only)
```
Best latency (1–2 lines), no DDR; only for algorithms needing ≤ a few lines of lookahead (edge detection, threshold, color conversion, simple blur).

### Pattern 2: Ping-pong (two frame buffers)
```
Camera → write Buffer A  |  read Buffer B → process → display;  swap A ↔ B each frame
```
One frame of latency, 2× frame size in DDR; enables per-frame (non-streaming) processing: optical flow, background subtraction, JPEG encode.

### Pattern 3: Triple buffer
```
Buffer A: writing (capture)   Buffer B: reading (process)   Buffer C: displaying
```
Fully decouples capture/process/display; 3× frame size in DDR; used in professional video pipelines.

### Pattern 4: Multi-stage pipeline with FIFOs (HLS dataflow)
```
Camera → [Stage 1] →FIFO→ [Stage 2] →FIFO→ [Stage 3] → Display   (BRAM FIFOs)
```
Each stage runs at its own rate; HLS `DATAFLOW` pragma builds this automatically. Good for complex multi-algorithm pipelines.

**Next**: [06 — Vision on FPGAs](../vision/06_VISION_ON_FPGA.md)
