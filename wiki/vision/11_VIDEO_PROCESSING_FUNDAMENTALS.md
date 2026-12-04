# 11 — Video Processing on FPGA: Step-by-Step Fundamentals

> Builds video processing from zero — what a pixel is in hardware, how a frame flows clock by clock, and how each pipeline stage works. Read before writing RTL. Reference companion: [06 — Vision on FPGAs](./06_VISION_ON_FPGA.md); the working design: [ARCHITECTURE.md](../../vivado/videotestgen_2/ARCHITECTURE.md).

---

## Table of Contents
1. [What a Video Frame Actually Is (in hardware)](#1-what-a-video-frame-actually-is-in-hardware)
2. [Pixel Formats — What the Camera Sends](#2-pixel-formats--what-the-camera-sends)
3. [How a Pixel Moves Through the FPGA](#3-how-a-pixel-moves-through-the-fpga)
4. [Line and Frame Boundaries](#4-line-and-frame-boundaries)
5. [Handshaking and Backpressure](#5-handshaking-and-backpressure)
6. [Storing Pixels — Registers, Shift Registers, Line Buffers](#6-storing-pixels--registers-shift-registers-line-buffers)
7. [The 3×3 Sliding Window](#7-the-33-sliding-window)
8. [Two Worked Operations](#8-two-worked-operations)
9. [Latency vs Throughput](#9-latency-vs-throughput)
10. [When You Need DDR](#10-when-you-need-ddr)
11. [End-to-End Summary](#11-end-to-end-summary)
12. [Common Mistakes](#12-common-mistakes)
13. [Connecting a Real Camera](#13-connecting-a-real-camera)

---

## 1. What a Video Frame Actually Is (in hardware)

A frame is not a 2D grid sitting in memory — it arrives as a **stream of numbers, one per clock cycle**, in **raster scan order**: row 0 left→right, then row 1, … to the last pixel of the last row; then the next frame starts.

```
(0,0) (1,0) (2,0) ... (W-1,0) | (0,1) (1,1) ... (W-1,H-1) | next frame...
```

One pixel in hardware: 8-bit grayscale = one number (0=black, 255=white); RGB = three 8-bit channels packed into 24 bits.

**Key point**: at any clock cycle your design sees exactly **one pixel**. It never sees the whole image. Build everything around this constraint.

---

## 2. Pixel Formats — What the Camera Sends

Know your camera's format before writing RTL — wire width, FSM, and first processing block all depend on it.

### Bayer RAW — what a real sensor produces

A photosite measures only total light, not color. A colored filter over each photosite forms the **Bayer pattern** (Kodak, 1976):

```
R G R G ...
G B G B ...
R G R G ...
```

Green appears twice as often because the eye resolves detail mostly from green. "RAW" = unprocessed photosite readings, one number per site (RAW8/10/12 bits). Each pixel arrives knowing **only one color** — you must estimate the other two from neighbors (**demosaicing**, itself a 3×3/5×5 sliding-window stage). You cannot skip it with a Bayer sensor. Nearly every affordable module (IMX219, OV5647, OV5640) outputs Bayer.

**RAW10 has two layouts — do not confuse them** (this project hit exactly this):
- **MIPI wire**: 4 pixels per 5 bytes — bytes 0–3 = P0–P3[9:2], byte 4 = the four 2-bit LSBs.
- **AXI4-Stream** (CSI-2 Rx `video_out`, `v_demosaic` input): per-pixel **zero-padded 10-bit fields** — at 4 px/clk `[9:0]=P0, [19:10]=P1, [29:20]=P2, [39:30]=P3`.

At 4 px/clk both are 5 bytes/beat, so a width check passes either way — **width match ≠ format match**. Rx and demosaic share the per-pixel convention, so they connect directly with no repack RTL.

### RGB24 — every pixel already has all three colors

The camera's internal ISP already demosaiced. AXI packs `{R,G,B}` with R in the MSB:

```
R=200=8'hC8, G=100=8'h64, B=50=8'h32 → TDATA = 24'hC8_6432
wire [7:0] r = s_tdata[23:16];  g = s_tdata[15:8];  b = s_tdata[7:0];
```

Cost: 3× the wire bandwidth of RAW8 for the same resolution/fps.

### YUV 4:2:2 — half the color, eyes don't notice

The eye resolves brightness far better than color, so luma **Y** is sent every pixel while chroma is shared between pixel pairs: even columns carry **Cr**, odd columns **Cb** (16 bits/pixel average vs 24 for RGB).

**Wiring rule**: use the column counter's LSB to know which chroma is on the wire (`col_cnt[0]==0` → Cr), and register/hold each chroma sample for its paired neighbor. If you only process brightness (edges, motion), use Y and ignore chroma entirely. HDMI and the UltraScale+ DisplayPort controller accept YCbCr natively.

### Module boundary summary

```
Bayer RAW ─► [Demosaic] ─► RGB24 ─► [Color convert] ─► YUV422 ─► HDMI/DP
             2 line bufs            3 DSPs, matrix
```

Input side must match the camera; output side must match the display/encoder. Convert only when the next stage needs it — every conversion costs hardware and latency.

---

## 3. How a Pixel Moves Through the FPGA

A pipeline is an assembly line: each stage does one thing, then passes the pixel on.

```
cycle N:   pixel A enters stage 1
cycle N+1: pixel A in stage 2, pixel B enters stage 1
cycle N+2: pixel A in stage 3, pixel B in stage 2, pixel C enters
cycle N+3: pixel A EXITS — and one result exits every cycle thereafter
```

**Latency** = number of stages (cycles until the first result). **Throughput** = 1 pixel/clock once full.

At every clock rising edge, all flip-flops sample their inputs simultaneously:

```verilog
always @(posedge clk) begin
    output_pixel <= some_operation(input_pixel);  // non-blocking: all at once
end
```

**Clock math** (100 MHz → 10 ns/cycle): a 1920×1080 frame = 2,073,600 pixels → 20.7 ms ≈ 48 fps at 1 px/clock. For 60 fps you need ≥148.5 MHz — this is why pixel clocks matter.

---

## 4. Line and Frame Boundaries

Three AXI4-Stream control signals travel with the data:

```
TVALID — this cycle carries a real pixel
TLAST  — last pixel of the current row (end of line)
TUSER  — first pixel of a new frame (start of frame, SOF)
```

A 4×3 frame on the stream:

```
Cycle:   1    2    3    4    5    6    7    8    9    10   11   12
TDATA: [0,0][1,0][2,0][3,0][0,1][1,1][2,1][3,1][0,2][1,2][2,2][3,2]
TLAST:   0    0    0    1    0    0    0    1    0    0    0    1
TUSER:   1    0    0    0    0    0    0    0    0    0    0    0
```

**Rule**: every stage must delay TLAST/TUSER/TVALID by the **same number of register stages as the data**. Data delayed 3 cycles → control delayed 3 cycles:

```verilog
reg [2:0] tlast_sr, tuser_sr, tvalid_sr;
always @(posedge clk) begin
    tlast_sr  <= {tlast_sr[1:0],  s_tlast};
    tuser_sr  <= {tuser_sr[1:0],  s_tuser};
    tvalid_sr <= {tvalid_sr[1:0], s_tvalid};
end
assign m_tlast = tlast_sr[2];  // m_tuser, m_tvalid likewise
```

**Blanking**: real streams have gaps — H-blank between rows (hundreds of idle clocks), V-blank between frames (thousands). TVALID=0 during blanking is normal, not a bug. Your pixel clock must exceed the active-pixel rate. Do **not** reset line buffers in H-blank (they wrap at TLAST); V-blank is free time for per-frame housekeeping.

**Position counters** — column counts valid pixels, resets at TLAST; row increments at TLAST, resets at TUSER:

```verilog
always @(posedge clk) begin
    if (!rst_n) begin col_cnt <= 0; row_cnt <= 0; end
    else if (s_tvalid && s_tready) begin
        if (s_tuser)      begin col_cnt <= 1; row_cnt <= 0; end
        else if (s_tlast) begin col_cnt <= 0; row_cnt <= row_cnt + 1; end
        else              col_cnt <= col_cnt + 1;
    end
end
```

These feed the sliding window, the Bayer phase logic, and any per-row/per-column behavior.

---

## 5. Handshaking and Backpressure

**TREADY** goes backwards from consumer to producer. A transfer happens **only when TVALID && TREADY** at the same clock edge:

```
TVALID: 1 1 1 1 1 1
TREADY: 1 1 0 0 1 1
Transfer: Y Y N N Y Y   ← producer must HOLD data stable while TREADY=0
```

Simple always-running pixel pipelines tie TREADY=1; full backpressure matters when connecting to variable-latency things (DDR, FIFOs).

**A MIPI source cannot be paused.** A camera sensor — and the MIPI CSI-2 link feeding the Rx subsystem — emits pixels at its own fixed rate with **no TREADY input**. If a downstream stage stalls, pixels are **silently dropped**, not held. Always place a FIFO right after the camera receive path to decouple the locked-rate source from any downstream backpressure (details and FIFO sizing in [06 §13](./06_VISION_ON_FPGA.md)).

---

## 6. Storing Pixels — Registers, Shift Registers, Line Buffers

**One pixel → flip-flops.** An 8-bit register = 8 FFs, essentially free. Use it to buffer a pixel while a 1-cycle computation runs.

**Previous pixels on the same row → shift register:**

```verilog
reg [7:0] pixel_d1, pixel_d2;
always @(posedge clk) begin
    pixel_d1 <= pixel_in;   // (x-1, y)
    pixel_d2 <= pixel_d1;   // (x-2, y)
end
```

Limitation: current row only. For rows above, you need line buffers.

**A full line → BRAM line buffer.** 1920 pixels × 8 bits = 15,360 bits — too many for FFs, but fits one 18 Kb BRAM. While row N+1 is written in, row N is read back out at the same column address:

```verilog
reg [7:0] line_buf [0:1919];        // synthesis infers BRAM
always @(posedge clk)
    if (tvalid) line_buf[col_cnt] <= pixel_in;   // write current row
assign previous_row_pixel = line_buf[col_cnt];   // read previous row
```

Now `pixel_in` = (x, y) and `previous_row_pixel` = (x, y−1) are available in the same cycle. Size the buffer to the **actual** image width (640, not 1920, for a VGA camera).

---

## 7. The 3×3 Sliding Window

Stack shift registers on line buffers to get all 9 neighbors every cycle:

```
pixel stream → [2-FF shift reg]  → row y   : (x-1,y)   (x,y)   (x+1,y)
                    ↓ write
               [Line buffer 0]   → row y-1 : (x-1,y-1) (x,y-1) (x+1,y-1)
                    ↓ [2-FF shift reg] + write
               [Line buffer 1]   → row y-2 : (x-1,y-2) (x,y-2) (x+1,y-2)
                    ↓ [2-FF shift reg]
```

Cost: 2 BRAMs + 6 FFs. After fill (2 full rows + 1 pixel), all 9 pixels `p00…p22` are simultaneous wires feeding your kernel logic.

**Warm-up**: rows 0 and 1 have no complete window — output is invalid until `row_cnt >= 2`:

```verilog
assign output_tvalid = input_tvalid & (row_cnt >= 12'd2);
```

**Edge handling** — at column 0 / row 0 some neighbors don't exist:

| Strategy | Logic | Artifact |
|----------|-------|----------|
| Zero pad | missing = 0 | Dark border on bright edges |
| Clamp to edge | replicate nearest valid pixel | Small border smearing |
| Skip output | TVALID=0 at borders | Frame shrinks (W−2 × H−2) |
| None | let it wrap | Corrupted border pixels |

Clamp example: `wire [7:0] p10 = (x_pos == 0) ? p11 : p10_raw;`

---

## 8. Two Worked Operations

### Brightness (point op, 1 cycle)

```verilog
wire [8:0] sum = {1'b0, pixel_in} + {1'b0, offset};  // 9-bit catches overflow
always @(posedge clk) begin
    tvalid_out <= tvalid;
    pixel_out  <= sum[8] ? 8'hFF : sum[7:0];         // saturate at 255
end
```

| pixel_in | offset | sum | pixel_out |
|----------|--------|-----|-----------|
| 200 | 100 | 300 → overflow | 255 (clamped) |
| 50 | 100 | 150 | 150 |

Latency 1 cycle, throughput 1 px/clk, cost: 1 adder (carry chain, no DSP) + 8 FFs. Offset comes from an AXI-Lite register the ARM writes.

### 3×3 box blur (neighborhood op, 5 cycles)

`result = (p00+p01+p02+p10+p11+p12+p20+p21+p22) / 9` — divide by 8 instead (`>>3`): free in hardware, close enough for a blur.

Pipeline the addition as a **tree**, not a chain:

```
Stage 1: register the 9 inputs
Stage 2: add pairs      → 5 values (9-bit each)
Stage 3: add pairs again → 3 values (10-bit)
Stage 4: final sum       (12-bit)
Stage 5: result <= sum[10:3]   // >>3, take 8 bits
```

A left-to-right chain is 8 adders deep (long critical path, low Fmax); the tree is 3 levels deep. Latency 5 cycles, throughput 1 px/clk, ~20 LUTs + 2 BRAMs (line buffers), 0 DSPs. Accumulator width: 9×255 = 2295 needs 12 bits — size it before you write the adders.

---

## 9. Latency vs Throughput

These are independent:

- **Latency** = stages a pixel passes through = cycles until its result appears. Matters for control-signal alignment (§4), warm-up, and closed-loop round-trip time.
- **Throughput** = results per clock once running = **1 px/clk** for any fully pipelined, never-stalled design, regardless of depth.

**The rule**: `clock_frequency ≥ pixels_per_frame × target_fps`. 1080p60 → ≥124.4 MHz active (148.5 MHz with blanking).

**Beyond 1 px/clk — multilane**: when the target exceeds fabric timing limits (~250 MHz on 7-series, ~350 MHz on UltraScale+; 4K60 needs ~497 MHz at 1×), process **2 or 4 pixels per clock**: TDATA widens (24→48/96 bits), line buffers get wider banks, the window logic replicates per lane, DSP count scales. The Xilinx Video Processing Subsystem supports 1×/2×/4× modes — the recommended route for high-throughput video.

---

## 10. When You Need DDR

Some operations cannot stream:

| Algorithm | Why | Streams? |
|-----------|-----|----------|
| Gaussian blur / Sobel | 3 rows only | YES (2 line buffers) |
| Histogram equalization | Full-frame CDF | NO |
| Optical flow | Previous full frame | NO (2 frames) |
| JPEG compression | 8×8 DCT blocks | PARTIAL (8-row buffer) |
| Background subtraction | Background model frame | NO |

Workflow: stream → **VDMA/frmbuf write** → DDR frame buffer → (frame complete) → **VDMA read** → algorithm (now with random access). Bandwidth check, 1080p 8-bit @60: 2.07 MB × 60 = 124 MB/s write + 124 read = 248 MB/s ≈ 2.5% of DDR4 — comfortable; RGB ×3 still <10%.

### Rate mismatch: 30 fps source vs 60 Hz sink

A frame buffer is also required when **source and sink rates differ** — even with zero processing. This project captures 640×480 @ ~30 fps but scans out 1080p60: each captured frame is simply **displayed twice** (frame duplication). The DPDMA graphics channel uses a circular descriptor chain — one trigger repeats scanout of the same buffer forever, so the 60 Hz sink re-reads whatever the 30 fps writer last left there. No rate-matching logic is needed; the buffer absorbs the mismatch.

### Tearing: one buffer, unsynchronized writer and reader

With a **single** DDR buffer, the writer (frmbuf, ~30 fps) and reader (DPDMA, 60 Hz) are not synchronized. If scanout crosses the row currently being rewritten, the top of the screen shows the new frame and the bottom the old one — a horizontal **tear seam**. This project exhibits exactly that: a static scene is tear-free (successive frames are identical, so the seam is invisible); the tear appears **only when the camera or scene moves**. Fixes: double/triple buffering with buffer swap synchronized to vsync — at the cost of up to one extra frame of latency (this project's ~47 ms end-to-end is dominated by such frame waits, while the PL itself adds only ~0.2–0.3 ms).

### Cache coherency with DMA-written buffers

The PL writes frames through **HP ports, which are not cache-coherent** with the PS caches. If the CPU reads a DMA-written buffer while stale lines sit in its cache, it sees old pixels; if the CPU writes a buffer the DMA will read, dirty cache lines may not have reached DDR yet. Rules:
- Before CPU **reads** DMA-written data: `Xil_DCacheInvalidateRange(addr, len)`.
- Before DMA **reads** CPU-written data: `Xil_DCacheFlushRange(addr, len)`.
- Or map the frame buffer **non-cacheable** (simplest for scanout buffers the CPU rarely touches), or use the coherent ACP/CCI path if available.

---

## 11. End-to-End Summary

```
CAMERA (Bayer RAW, own PCLK domain)
  → [Async FIFO]  CDC: camera clock → fabric clock; TVALID/TLAST/TUSER
  → [Demosaic]    2 line buffers + window; latency 2 rows + 1 px
  → [Color conv]  3 DSPs; latency ~2 cycles (optional)
  → [Your op]     point: 1 cycle / neighborhood: 2 rows + kernel stages
  → [Video Out IP → display]  or  [frmbuf/DMA → DDR → PS]
```

**Checklist before writing RTL:**
- [ ] Camera output format known (Bayer RAW8/10? RGB? YUV422?) — and RAW10 *layout* (§2)
- [ ] Camera clock ≠ fabric clock → async FIFO between domains
- [ ] Every stage delays TLAST/TUSER to match its data latency
- [ ] Line buffers sized to the actual width (640, not hardcoded 1920)
- [ ] Accumulator widths checked (blur: 12 bits)
- [ ] No floating point in the pixel path
- [ ] `clock ≥ pixels_per_frame × fps`
- [ ] Source/sink rate mismatch and tearing handled deliberately (§10)

---

## 12. Common Mistakes

1. **TUSER fires more than once per frame** — row counter resets twice; Bayer phase slips → staircase color pattern. Must pulse exactly once, on the first pixel.
2. **TLAST on the wrong pixel** — must be the *last* pixel of each row; count TVALID pulses between TLAST edges (exactly W). Wrong → horizontal shift/ghost echo.
3. **Control not latency-matched** — data 5 stages, control 3 → metadata unlocks from pixels, counters corrupt.
4. **Borders unhandled** — column −1 wraps to the previous row's end → smearing. Clamp or gate (§7).
5. **Clock too slow for 1× mode** — e.g. 4K60 ≈ 497 MHz is unreachable; switch to 2×/4× lanes (§9).
6. **Using tvalid as a clock enable** — it is data, not a clock. Always `if (tvalid && tready)` inside `always @(posedge clk)`.
7. **YUV422 chroma parity ignored** — Cr/Cb alternate per column; assuming both every pixel shifts colors (§2).

ILA debugging is optional here (no JTAG cable yet) — UART logging and simulation cover bring-up; see [06 §15](./06_VISION_ON_FPGA.md).

---

## 13. Connecting a Real Camera

**Parallel (DVP) cameras** deliver DATA[7:0/9:0] plus PCLK (pixel clock), HREF (active row), VSYNC (frame in progress). Minimum receiver FSM:

```
IDLE:   VSYNC rises → assert TUSER (SOF), go ACTIVE
ACTIVE: HREF=1 → sample DATA, TVALID=1, TLAST at row end
        VSYNC falls → back to IDLE
```

**CDC is mandatory**: the receiver runs in the PCLK domain; everything downstream runs on the fabric clock. Cross via an async FIFO (`xpm_fifo_async` recommended) carrying data + TVALID/TLAST/TUSER:

```
PCLK domain: [Receiver FSM] → [Async FIFO] → fabric domain: [Your pipeline]
```

**MIPI CSI-2 cameras** (this project's OV5647): use the Vivado **MIPI CSI-2 Receiver Subsystem** — it handles D-PHY lanes and outputs AXI4-Stream directly. Remember the source cannot be paused (§5): FIFO immediately after the Rx, and the RAW10 output uses per-pixel padded fields, not wire packing (§2).

---

**Previous**: [10 — Zynq UltraScale+ Reference](../hardware/10_ZYNQ_ULTRASCALE_REFERENCE.md)
**Next**: [12 — OV5647 MIPI Camera Path on the AXU2CGB](./12_OV5647_MIPI_CAMERA_PATH.md)
**Back to index**: [00 — Wiki Index](../00_INDEX.md)
