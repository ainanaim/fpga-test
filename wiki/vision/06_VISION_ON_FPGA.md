# 06 — Vision on FPGAs

> The practical guide to image and video pipelines on FPGA hardware — pixel formats, video timing, streaming architecture, ISP stages, and the arithmetic that makes them fit. Companion to the working design in [ARCHITECTURE.md](../../vivado/videotestgen_2/ARCHITECTURE.md); clock-by-clock RTL fundamentals are in [11 — Video Processing Fundamentals](./11_VIDEO_PROCESSING_FUNDAMENTALS.md).

---

## Table of Contents
1. [How Images are Represented Digitally](#1-how-images-are-represented-digitally)
2. [Video Timing Signals](#2-video-timing-signals)
3. [The FPGA Vision Pipeline Architecture](#3-the-fpga-vision-pipeline-architecture)
4. [Core Image Processing Operations](#4-core-image-processing-operations)
5. [Spatial Filtering and Convolution](#5-spatial-filtering-and-convolution)
6. [Color Space Conversions](#6-color-space-conversions)
7. [Algorithm Survey — What Maps Well to FPGA](#7-algorithm-survey--what-maps-well-to-fpga)
8. [Algorithm Complexity vs FPGA Resources](#8-algorithm-complexity-vs-fpga-resources)
9. [Open-Source and Xilinx Video IP](#9-open-source-and-xilinx-video-ip)
10. [Fixed-Point Arithmetic](#10-fixed-point-arithmetic)
11. [ISP Pipeline — Camera RAW to Displayable Output](#11-isp-pipeline--camera-raw-to-displayable-output)
12. [Real-Time Timing Budget Analysis](#12-real-time-timing-budget-analysis)
13. [Pipeline Flow Control and Backpressure](#13-pipeline-flow-control-and-backpressure)
14. [Histogram and Statistics Operations](#14-histogram-and-statistics-operations)
15. [Debugging Vision Pipelines on FPGA](#15-debugging-vision-pipelines-on-fpga)
16. [Worked Example — One Pixel Through the Chain](#16-worked-example--one-pixel-through-the-chain)

---

## 1. How Images are Represented Digitally

### Pixel Formats

| Format | Bits/pixel | Channel layout | FPGA use |
|--------|-----------|----------------|---------|
| Grayscale (Y) | 8 or 10 | Single channel | Most processing algorithms |
| RGB888 | 24 | R[7:0] G[7:0] B[7:0] | Display output |
| BGR | 24 | B, G, R order | OpenCV default (not relevant on FPGA) |
| YCbCr 4:4:4 | 24 | Y[8] Cb[8] Cr[8] | Professional video |
| YCbCr 4:2:2 | 16 | Y0 Cb Y1 Cr interleaved | HDMI, compressed |
| RAW Bayer | 8/10/12 | RGGB pattern | Direct from camera sensor |
| RGB565 | 16 | R[4:0] G[5:0] B[4:0] | Embedded displays |
| RGB1010102 | 32 | R[10] G[10] B[10] | HDR |

### Bayer Pattern and Phase

Most camera sensors use a **Bayer color filter array** — each photosite measures only ONE color:

```
R  G  R  G
G  B  G  B
R  G  R  G
G  B  G  B
```

The other two colors must be **interpolated** from neighbors — **demosaicing**, typically the first processing step in a camera pipeline. The 2×2 tile can start at four offsets: **RGGB, BGGR, GRBG, GBRG** (the four *phases*). The correct phase depends on the sensor's flip/mirror and crop registers. This project runs the OV5647 with hmirror off and `v_demosaic` set to **BGGR (phase 3)**; a wrong phase produces a global color cast, and changing the sensor crop can re-anchor the Bayer grid — re-check the phase after any crop change.

### RAW10: Wire Packing vs AXI Pixel Fields

RAW10 exists in **two different layouts** — this project hit exactly this distinction:

- **MIPI CSI-2 wire** (PG232 packet payload): 4 pixels per 5 bytes. Bytes 0–3 carry P0–P3[9:2]; byte 4 packs the four 2-bit LSBs.
- **AXI4-Stream video** (CSI-2 Rx `video_out` and `v_demosaic` input): **per-pixel zero-padded 10-bit fields**. At 4 px/clk: `[9:0]=P0, [19:10]=P1, [29:20]=P2, [39:30]=P3`. At 2 px/clk: 24-bit beat with `[23:20]` padding.

**Trap**: at 4 px/clk both layouts are 5 bytes per beat — `TDATA_NUM_BYTES` validation passes either way. **Width match ≠ format match.** Because the Rx output and the demosaic input share the per-pixel convention, they connect **directly** — no repack RTL is needed.

### RGB Memory Orders

| Format | Bytes/pixel | Layout |
|--------|------------|--------|
| RGB888 | 3 | R, G, B packed |
| RGBX8 | 4 | R, G, B + padding byte X (ignored) |
| RGBA8888 | 4 | R, G, B + alpha |

Byte-order pitfalls:
- **Stream component order ≠ memory byte order.** A packed 24-bit stream `{R,G,B}` puts R in the MSB; a little-endian memory write may place B at the lowest address. Check the IP's memory-format table, never assume.
- `v_demosaic` RGB output is **G,B,R per pixel** (2 px/clk, 10-bit: `[9:0]=G0, [19:10]=B0, [29:20]=R0`) — the `v_frmbuf_wr` stream configuration must match this exactly.
- This project writes **RGBX8** via frmbuf into a **DPDMA RGBA8888** graphics buffer (X byte ignored; global alpha 0xFF). The 24bpp RGB888 DPDMA path never drained on this board — the 32bpp path works. Padding to 32 bpp also gives aligned DMA bursts and removes 3-byte packing logic.

### Common Image Resolutions

| Name | Width × Height | Pixels | Frame size (RGB24) |
|------|----------------|--------|--------------------|
| QVGA | 320 × 240 | 76.8K | 230 KB |
| VGA | 640 × 480 | 307K | 922 KB |
| 720p | 1280 × 720 | 921K | 2.76 MB |
| 1080p (FHD) | 1920 × 1080 | 2.07M | 6.22 MB |
| 4K (UHD) | 3840 × 2160 | 8.29M | 24.9 MB |

Even a 720p frame (~2.76 MB) does not fit in BRAM (most FPGAs have 2–8 Mb = 0.25–1 MB). **DDR is required for full-frame buffering.**

---

## 2. Video Timing Signals

Video includes visible and blanking periods:

```
Horizontal (one line): |<── Active ──>|<─ Front ─>|< Sync >|<─ Back ─>|
Vertical (one frame):  |<── Active ──>|<─ Front ─>|< Sync >|<─ Back ─>|
                          visible pixels/lines      porch            porch
```

**The fps formula** — total timing (HTS × VTS), not just active pixels, sets the frame rate:

```
fps = pixel_clock / (HTS × VTS)
1080p60: HTS = 2200 (1920 + 280 blanking), VTS = 1125 (1080 + 45)
         2200 × 1125 × 60 = 148.5 MHz pixel clock
```

The same math applies inside the sensor: its HTS/VTS registers set the frame rate. This project's OV5647 table (HTS=1852, VTS=893) yields ~30 fps at 640×480.

| Signal | Description |
|--------|-------------|
| `pclk` | Pixel clock — one rising edge per pixel |
| `vsync` / `hsync` | Frame / line sync pulses |
| `de` (active) | High during visible pixels only |

**AXI4-Stream Video convention (Xilinx)** replaces raw syncs: `TVALID` = DE, `TLAST` = end of line, `TUSER[0]` = start of frame (first pixel only).

---

## 3. The FPGA Vision Pipeline Architecture

### Streaming vs Frame-Buffer

| | Streaming | Frame-buffer |
|---|-----------|--------------|
| State | A few BRAM line buffers | Whole frame(s) in DDR |
| Latency | ~rows (µs) | ≥ 1 frame period (ms) |
| Needs DDR | No | Yes |
| Works when | Output depends on a small neighborhood; source/sink rates match | Random access, full-frame algorithms, rate mismatch, PS software access |

```
Camera → [Sensor IF] → [Demosaic] → [Processing stages] → ┬→ [Video Out] → Display
                                                          └→ [AXI DMA/VDMA] → DDR → PS
```

| Concern | Still image | Live video |
|---------|------------|-----------|
| Timing | Relaxed | Must finish before next frame |
| Memory | 1–2 buffers | 2–3 (ping-pong) if tear-free |
| Algorithms | Anything | Must be pipelined/streamable |
| ARM role | Load, trigger, readback | Configure once, then hands-off |

### This Project's Pipeline (working)

```
OV5647 (Bayer RAW10, MIPI CSI-2, 640×480 @ ~30 fps)
  → CSI-2 Rx Subsystem (D-PHY → AXI4-Stream, per-pixel RAW10 fields)
  → v_demosaic (BGGR phase → RGB) → subset converter (RGB8) → FIFO
  → v_frmbuf_wr (RGBX8) → HP0 → DDR   [single 1920×1080 RGBA8888 screen
                                       buffer, stride 7680 B, 640×480 window]
  → PS DPDMA graphics (circular descriptors, 1080p60 scanout) → miniDP
```

DDR here is required by the **rate mismatch** (30 fps capture vs 60 Hz scanout) and PS ownership of the screen buffer — not by the processing algorithms, which all stream. See [12 — OV5647 MIPI Camera Path](./12_OV5647_MIPI_CAMERA_PATH.md) and [ARCHITECTURE.md](../../vivado/videotestgen_2/ARCHITECTURE.md).

### Latency vs Throughput in This Chain

- The PL streaming chain adds only **~0.2–0.3 ms** (line-buffer fill dominates).
- Measured end-to-end latency is **~47 ms**: store-and-forward costs up to one capture frame period (33 ms) waiting for the frame to land in DDR, plus up to one scanout period (16.7 ms) before DPDMA reads those lines.
- One buffer, unsynchronized writer/reader → **tearing, visible only with motion** (see [11 §10](./11_VIDEO_PROCESSING_FUNDAMENTALS.md)). Throughput is unaffected: 1 pixel/clock in the PL, 30 fps in / 60 Hz out.

Every streaming module tracks its position with column/row counters reset by `TUSER`/`TLAST` — RTL pattern in [11 §4](./11_VIDEO_PROCESSING_FUNDAMENTALS.md).

---

## 4. Core Image Processing Operations

### A. Point Operations (1 pixel → 1 pixel, no line buffers)

| Operation | Description | FPGA cost |
|-----------|-------------|-----------|
| Threshold | pixel > T → 255 else 0 | 1 comparator |
| Gamma correction | LUT-based tone curve | 1 BRAM |
| Brightness/Contrast | pixel × gain + offset | 1 DSP |
| Clamp/Saturate | min/max limit | 2 comparators |
| Bit-depth conversion | 10-bit → 8-bit (shift) | 0 LUTs |

(Histogram equalization is **not** a point op — it needs a full-frame CDF; see tier D.)

### B. Geometric Operations (full frame, random access)

| Operation | Description | FPGA cost |
|-----------|-------------|-----------|
| Flip (H/V) | Mirror address computation | Minimal |
| Crop/Scale down | Drop pixels | Counter |
| Bilinear scaling | Interpolated resize | 4 multipliers + BRAM |
| Affine transform | Rotate/shear/scale | 6 multipliers + 2D address |
| Warp/undistort | Lens distortion correction | LUT or polynomial |

Out-of-order reads require random access to the full frame → **DDR required**.

### C. Neighborhood Operations (line buffers required)

| Operation | Kernel | Line buffers | DSPs |
|-----------|--------|--------------|------|
| 3×3 convolution | 3×3 | 2 | 9 |
| 5×5 convolution | 5×5 | 4 | 25 |
| Median filter 3×3 | 3×3 | 2 | ~0 (sort network) |
| Gaussian blur | 3×3 / 5×5 | 2 / 4 | 4–8 (separable) |
| Sobel | 3×3 | 2 | 0 (±1/±2 → shifts/adds) |
| Box filter | N×N | N−1 | 0 (running sum) |

### D. Global Operations (full frame — DDR required)

| Operation | Why full frame | PL role | PS role |
|-----------|----------------|---------|---------|
| Histogram equalization | CDF across all pixels first | Write frame / accumulate hist | Compute CDF + remap LUT |
| Optical flow | Compares two frames | Write both frames | Motion vectors |
| Background subtraction | Background model | Write frames | Update model, foreground mask |
| Canny hysteresis | Edge connectivity traversal | Stream steps 1–3 | Hysteresis on full edge map |
| Auto-exposure / AWB | Whole-frame averages | Accumulate sums in BRAM | Compute gains/exposure, write back (I2C / AXI-Lite) |

---

## 5. Spatial Filtering and Convolution

A 3×3 filter needs 9 pixels simultaneously: **2 BRAM line buffers + 3 two-element shift registers** (full structure and RTL in [11 §6–7](./11_VIDEO_PROCESSING_FUNDAMENTALS.md)).

- **Pipeline latency** = `2 × image_width + 2` cycles (line-buffer fill); **throughput** = 1 pixel/clock once full.
- **Separable filters** (Gaussian, box, Sobel): a 2D kernel decomposes into horizontal + vertical 1D passes. 5×5 Gaussian: 25 multiplies → 5 + 5 = 10.
- Fully parallel 3×3 int8 convolution: 9 DSPs (8×8 multiplies), adder tree (~8–16 LUTs or DSP cascade), 2 BRAMs.

---

## 6. Color Space Conversions

**RGB → Grayscale**: `Y = 0.299R + 0.587G + 0.114B`. Fixed-point: `Y = (77R + 150G + 29B) >> 8` (77+150+29 = 256). 3 DSPs + 2 adders, 1 pixel/cycle.

**YCbCr ↔ RGB**: 3×3 matrix multiply, 9 multiplications. Xilinx IP: `v_rgb2ycrcb`, `v_ycrcb2rgb`.

**RGB → HSV**: nonlinear (max/min + division) — expensive; use LUTs for the division or HLS. Useful for hue-based segmentation.

**Bayer demosaic**: bilinear needs a 3×3/5×5 neighborhood (≥2 line buffers), fixed weights → sum. Xilinx IP: `v_demosaic` (configurable phase).

---

## 7. Algorithm Survey — What Maps Well to FPGA

| Algorithm | FPGA fit | Why |
|-----------|----------|-----|
| Sobel edges | Excellent | Coefficients ±1/±2 → shifts/adds, 0 DSPs, 2 line buffers, 1 px/clk |
| Canny steps 1–3 | Good | Streaming (Gaussian → gradient → non-max suppression); step 4 hysteresis needs full-frame connectivity → DDR/PS |
| Harris corners | Good | Gradients + 3 smoothing filters stream; ~4 rows latency |
| Morphology: erosion / dilation | Excellent | Binary AND / OR over the 3×3 window: ~2 LUTs + 2 BRAMs, 0 DSPs |
| Opening / closing | Excellent | Erosion→dilation / dilation→erosion: two streaming stages in sequence |
| Grayscale min/max filters | Good | Comparator trees, 0 DSPs; opening removes impulse noise without blurring edges |
| Median filter | Good | Sorting network, 0 DSPs |
| Optical flow, background subtraction | Poor in PL | Need ≥2 full frames → DDR + PS/HLS |
| Histogram eq., Otsu, AWB | Split PL/PS | PL accumulates statistics; PS computes CDF/threshold/gains; PL applies next frame (§14) |
| CNN inference | Good (DPU) | Batch-1 real-time, INT8/custom precision, deterministic latency, 5–50 W vs GPU 150–400 W |

**CNN options**: Xilinx **Vitis AI DPU** — pre-built INT8 systolic-array engine (`Camera → preprocess → DMA → DPU → post-process`, frames/weights in DDR); **hls4ml** (Keras → HLS, small nets only); **finn** (binary/ternary nets). Large CNNs (ResNet-50) need UltraScale+; a Zynq-7020 fits a tiny INT8 model at best.

---

## 8. Algorithm Complexity vs FPGA Resources

Resource estimates for Zynq-7020 (220 DSPs, 140 BRAMs):

| Algorithm | DSPs | BRAMs | LUTs | FFs |
|-----------|------|-------|------|-----|
| RGB→Grayscale | 3 | 0 | 20 | 10 |
| 3×3 Sobel | 0 | 2 | 60 | 100 |
| 3×3 Gaussian (separable) | 4 | 2 | 80 | 150 |
| Canny (all stages) | 10 | 6 | 500 | 800 |
| Bayer demosaic (bilinear) | 6 | 3 | 150 | 200 |
| Color matrix convert | 9 | 0 | 30 | 40 |
| Small CNN layer (3×3, 64 ch) | 50–100 | 20 | 2000 | 3000 |
| YOLO-tiny (full) | 200+ | 100+ | 30K+ | 50K+ |

**Rule of thumb**: a Zynq-7020 runs an entire classical CV pipeline comfortably, a tiny INT8 CNN with care, and not a large CNN.

---

## 9. Open-Source and Xilinx Video IP

**Xilinx Video IP suite** (free with Vivado): `v_vid_in_axi4s` (video→AXIS), `v_axi4s_vid_out` (AXIS→video), `v_demosaic`, `v_gamma_lut`, `v_rgb2ycrcb`, `v_resize`, `v_osd` (overlay), `v_tpg` (test patterns), MIPI CSI-2 Rx Subsystem, `v_frmbuf_wr/rd`, Video Processing Subsystem (1×/2×/4× pixels-per-clock).

**Community cores**: ZipCPU video (zipcpu.com), Hamsterworks HDMI (Mike Field, 7-series), Digilent HDMIout, PYNQ camera pipelines, various `axis_sobel` / VGA timing generators on GitHub.

---

## 10. Fixed-Point Arithmetic

A float multiply costs ~200 LUTs + 3 DSPs with 5+ cycle latency; an 8×8 fixed-point multiply is 1 DSP, 1 cycle. Pixel pipelines never use floating point.

**Q notation** — Qm.n: m integer bits, n fractional bits (UQ = unsigned):

| Notation | Bits | Range (signed) | Resolution |
|----------|------|----------------|------------|
| Q8.0 | 8 | −128…+127 | 1.0 |
| Q8.8 | 16 | −128…+127.996 | 1/256 |
| Q1.15 | 16 | −1.0…+0.9999 | 1/32768 |
| UQ8.0 | 8 | 0…255 | 1.0 |

Pixels are naturally UQ8.0. **Worked conversion** — `Y = 0.299R + 0.587G + 0.114B`:

```
Scale = 2^8 = 256 (division becomes a free right-shift)
0.299×256 → 77,  0.587×256 → 150,  0.114×256 → 29   (sum = 256 ✓)
Y = (77R + 150G + 29B) >> 8      max: 256×255 = 65280 → >>8 = 255 ✓
```

**Width growth**: N-bit × N-bit = 2N-bit result — declare the full width or bits silently truncate:

```systemverilog
logic [15:0] product = pixel * coeff;   // 8×8 → 16-bit UQ8.8
assign result = product[15:8];          // upper byte = ÷256
```

**Accumulator sizing**: `bits = ceil(log2(N × max_product))`. 3×3 filter, 8-bit × 8-bit: 9 × 65025 = 585225 → 20 bits minimum, use 24. Accumulate wide, truncate at the output.

**Saturation** — wrapping overflow turns bright pixels black; clamp instead:

```systemverilog
logic [8:0] wide = {1'b0, a} + {1'b0, b};      // 9-bit catches carry
assign sat = wide[8] ? 8'hFF : wide[7:0];
```

DSP48 slices have built-in saturation/rounding modes. **Rounding**: truncation biases dark; round-to-nearest costs one add: `(accum + 128) >> 8` for 8 fractional bits.

---

## 11. ISP Pipeline — Camera RAW to Displayable Output

Raw sensor data looks grey, noisy, and colour-shifted without correction. The ISP stage order:

```
RAW Bayer → ① Black level → ② Lens shading (optional) → ③ Demosaic
          → ④ White balance → ⑤ CCM → ⑥ Gamma → ⑦ Noise reduction → RGB out
```

- **① Black level**: `corrected = max(raw − black_level, 0)`. Constant from sensor registers (typ. 64 for 10-bit). 1 subtractor + clamp, 0 DSPs.
- **③ Demosaic**: `v_demosaic`, bilinear, ≥2 line buffers, configurable Bayer phase. Edge pixels are interpolated from *missing* neighbors — this project's ~1-pixel orange fringe on the camera window's right edge is inherent boundary interpolation (PG286 has no edge-correction knob); a post-demosaic crop removes it.
- **④ White balance**: per-channel gains remove the light-source color cast. Gray-world AWB: PS computes frame means → `Gr = mean_G/mean_R`, `Gb = mean_G/mean_B` → writes gains via AXI-Lite; PL applies `R×Gr, G, B×Gb` (3 DSPs, saturating).
- **⑤ CCM**: 3×3 matrix maps sensor RGB to calibrated sRGB. Coefficients include negative cross-terms → **signed arithmetic**, 20-bit accumulators, clip to [0,255]. 9 DSPs; coefficients in AXI-Lite registers.
- **⑥ Gamma**: `out = (in/255)^(1/2.2) × 255` — cannot be done with multipliers. Precompute 256 values into a BRAM LUT; the pixel value is the address:

```systemverilog
logic [7:0] gamma_lut [0:255];
initial $readmemh("gamma_lut.hex", gamma_lut);
always_ff @(posedge clk) pixel_out <= gamma_lut[pixel_in];
```

  1 BRAM/channel, 1-cycle latency, 0 DSPs. Xilinx `v_gamma_lut` adds runtime AXI-Lite updates.
- **⑦ Noise reduction**: 3×3/5×5 Gaussian (bilateral preserves edges but needs an exponential — expensive).

### ISP Resource Estimate (1080p)

| Stage | DSPs | BRAMs | LUTs |
|-------|------|-------|------|
| Black level subtract | 0 | 0 | 6 |
| Demosaic (bilinear) | 6 | 3 | 150 |
| White balance | 3 | 0 | 20 |
| CCM (3×3) | 9 | 0 | 50 |
| Gamma LUT | 0 | 3 | 10 |
| Noise reduce (Gauss 3×3) | 4 | 2 | 80 |
| **Total** | **22** | **8** | **316** |

≈10% of a Zynq-7020 — the full ISP fits alongside other processing.

---

## 12. Real-Time Timing Budget Analysis

A design that cannot process one pixel per clock **drops pixels** — there is no second chance.

```
1080p60: active = 1920×1080 = 2,073,600 px/frame
         total  = 2200×1125 = 2,475,000 clocks/frame (incl. blanking)
         pixel clock = 2,475,000 × 60 = 148.5 MHz
```

**Initiation Interval (II)** — cycles between accepting consecutive inputs. II=1 is the target for every streaming stage (`#pragma HLS PIPELINE II=1`; automatic in RTL when logic fits one clock period):

| Stage II | Throughput @ 148.5 MHz | Meets 1080p60? |
|----------|------------------------|----------------|
| 1 | 148.5 Mpx/s | Yes |
| 2 | 74.25 Mpx/s | No |
| 1 @ 100 MHz clock | 100 Mpx/s | No |

**Latency vs throughput are independent**: a 3×3 convolution has latency ≈ 2×1920+2 ≈ 3842 cycles (~25 µs) but still outputs 1 pixel/clock. For a chain of K stages:

```
Total latency = Σ latency_i        (adds up)
Throughput    = min(1 / II_i)      (bottleneck stage sets the limit)
```

**Blanking budget**: 16.2% of 1080p60 clocks carry no pixels — (2,475,000 − 2,073,600)/148.5 MHz ≈ **2.7 ms/frame** of free time for pipeline flush, PS per-frame computation, and DMA descriptor setup.

**Timing closure** at the pixel clock: pipeline long combinational paths (add a register mid-chain), reduce fan-out (register + duplicate), or time-multiplex parallel hardware. Simple pixel pipelines typically close at 160–200 MHz on Zynq — comfortable margin over 148.5 MHz.

---

## 13. Pipeline Flow Control and Backpressure

Transfer happens only when **TVALID && TREADY** on the same rising edge. If the consumer deasserts TREADY, the producer must **hold** TDATA/TVALID stable — nothing is dropped.

- **Lock-step model**: all stages at the pixel clock, II=1, no FIFOs between stages — ideal for pure streaming chains.
- **Rate-mismatched model**: variable-latency stages (DDR, arbitration) need FIFOs to absorb bursts.

**Critical rule — a camera cannot be backpressured.** A sensor (and a MIPI CSI-2 source) emits pixels at its own rate with **no TREADY input**. Any downstream stall silently drops pixels:

```
Wrong:   Camera Rx → Filter (may assert TREADY=0) → ...
Correct: Camera Rx → FIFO → Filter (may assert TREADY=0) → ...
```

**FIFO sizing** — absorb worst-case DDR unavailability (~1000 ns for refresh/arbitration):

```
depth ≥ DDR_latency_ns × pixel_clock_MHz / 1000
      = 1000 × 148.5 / 1000 ≈ 148 → round to 256 entries
```

| Event | Cause | Effect |
|-------|-------|--------|
| Bubble | TVALID=0 upstream (blanking) | Empty slot flows through — harmless |
| Stall | TREADY=0 downstream | Upstream halts, data held in registers |

Each stage must propagate backpressure upstream and pass bubbles transparently.

---

## 14. Histogram and Statistics Operations

A histogram increments `hist[pixel]` per pixel — the canonical operation that **cannot be trivially pipelined**:

```systemverilog
always_ff @(posedge clk) hist[pixel_in] <= hist[pixel_in] + 1;  // BROKEN
```

**Read-after-write hazard**: the BRAM read has 1–2 cycle latency; two consecutive equal pixels read the same stale count and one increment is lost. Fixes:
- **Forwarding**: if this pixel equals the previous one, add 2 instead of 1 (handles pairs; deeper chains need more logic).
- **Interleaved dual histograms** (clean): even pixels → hist A, odd pixels → hist B. Consecutive pixels never hit the same array → no hazard, 1 px/clk. PS merges: `hist[i] = A[i] + B[i]` (256 adds, µs).

**PL/PS split for adaptive operations** (equalization, Otsu threshold, AWB):
1. PL accumulates the histogram during frame N.
2. PS computes the CDF remap LUT / Otsu threshold / gains (<1 ms).
3. PS writes the 256-entry LUT or threshold via AXI-Lite.
4. PL applies it during frame N+1 — one frame of latency, fully automatic.

---

## 15. Debugging Vision Pipelines on FPGA

You cannot print or pause. **Build incrementally** — isolate each failure to one added component:

```
1: v_tpg → Display            (verify timing/sync)
2: v_tpg → Your filter → Display   (known deterministic input)
3: Camera → passthrough → Display  (verify camera interface)
4: Camera → Your filter → Display  (full live pipeline)
```

**ILA** (on-chip logic analyzer → JTAG → Vivado waveforms) is **optional for this project** — no JTAG cable yet; UART logging and RTL simulation cover bring-up. Probe: TVALID/TREADY/TLAST/TUSER, pixel data in/out, FSM states, FIFO flags, DMA error signals. ~2 BRAMs per 1024-sample depth.

**v_tpg patterns**: colour bars (color pipeline), ramp (bit depth/ordering), checkerboard (edge detectors), solid R/G/B (isolate channels). Selected via AXI-Lite.

**RTL simulation**: load a real image as hex (`$readmemh`), stream it with correct TLAST/TUSER timing, capture the output, compare against a Python/OpenCV reference within rounding error.

| Symptom | Likely cause | Diagnose |
|---------|-------------|----------|
| Blank/black display | No TVALID, or clock missing at display IP | Check TVALID at display input |
| Image shifted H/V | TLAST/TUSER on wrong pixel | Count TVALID pulses between TLAST edges |
| Checkerboard/tearing | CDC without synchroniser; FIFO overflow | Add CDC sync; check almost-full |
| Colour bleed | Wrong packing / byte order (§1) | Probe raw values with colour bars |
| Intermittent glitches | Timing violation | Timing report; pipeline critical path |
| Sim OK, hardware wrong | Uninitialised BRAM, reset, timing closure | Implementation timing report |

---

## 16. Worked Example — One Pixel Through the Chain

Setup: RAW8 camera → demosaic → grayscale → brightness `clamp(pixel+50, 255)` → video out, 640-wide frame, 100 MHz fabric. Trace the first pixel (a Red site, value 180):

| Stage | What happens | Latency added |
|-------|--------------|---------------|
| Async FIFO (CDC) | Camera PCLK domain → fabric clock; TUSER marks SOF | ~2 cycles |
| Demosaic | Waits for 2 line buffers to fill (2×640 = 1280 cycles), then interpolates G, B from neighbors → RGB out, 1 px/clk | **1280 cycles** |
| Grayscale | `(77×180 + 150×95 + 29×40) >> 8 = 114` | 2 cycles |
| Brightness | `114 + 50 = 164`, no overflow | 1 cycle |
| Video out IP | AXIS → DE/HSYNC/VSYNC timing | ~2 cycles |
| **Total startup** | | **~1287 cycles = 12.9 µs** |

After the fill, every clock produces one processed pixel; TLAST/TUSER travel through matching delay stages alongside the data. The PS writes the offset once via AXI-Lite at boot, then sleeps (<1% CPU).

**Two takeaways**:
1. The 1280-cycle startup cost is **line-buffer fill, not your algorithm** — neighborhood operations dominate startup latency; the point op added 1 cycle.
2. **AXI-Lite and AXI4-Stream never interfere** — slow addressed control writes and the fast pixel stream are separate buses; a register write does not stall pixels.

---

**Previous**: [05 — Memory and Interfaces](../fundamentals/05_MEMORY_AND_INTERFACES.md)
**Next**: [07 — Hardware Selection Guide](../hardware/07_HARDWARE_SELECTION.md)
**Back to index**: [00 — Wiki Index](../00_INDEX.md)
