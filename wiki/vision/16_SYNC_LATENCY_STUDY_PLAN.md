---

# 16 — Sync & Latency Study: Experiment Plan

> **Research plan (chosen 2026-12-12)** combining two study directions:
> **(1)** genlock / frame-rate synchronization architecture comparison, and
> **(2)** glass-to-glass latency decomposition, including a DDR-bypass
> cut-through variant. One shared instrumentation base, five design variants,
> one comparison table that the published reference designs do not provide.
>
> **Companion docs:** [Genlock/Vsync Options](../../vivado/videotestgen_2/GENLOCK_VSYNC_OPTIONS.md)
> (architecture research + fps-measurement background + OV5647 register limits),
> [ARCHITECTURE.md](../../vivado/videotestgen_2/ARCHITECTURE.md) (current design),
> [12 — OV5647 MIPI Camera Path](./12_OV5647_MIPI_CAMERA_PATH.md),
> latency method: `vitis_files/vidtest_app/src/docs/latency_measurement_reference.md`.

---

## Table of Contents
1. [Research Questions](#1-research-questions)
2. [Variants Under Test](#2-variants-under-test)
3. [Metrics and Measurement Methods](#3-metrics-and-measurement-methods)
4. [Implementation Notes per Variant](#4-implementation-notes-per-variant)
5. [Experiment Protocol](#5-experiment-protocol)
6. [Expected Results (Hypotheses)](#6-expected-results-hypotheses)
7. [Risks and Mitigations](#7-risks-and-mitigations)
8. [Work Phases](#8-work-phases)
9. [Results Table Template](#9-results-table-template)

---

## 1. Research Questions

**RQ1 (synchronization):** What do exact-frequency-lock vs. nominal-match +
repeat/drop architectures cost in latency, jitter, frame loss, and PL
(Programmable Logic) resources? The OV5647 frame rate and the PS (Processing
System) DisplayPort (DP) refresh come from two independent crystals today —
how large is the drift in ppm (parts per million), and which architecture
removes its visible effects?

**RQ2 (latency):** Where does each millisecond of sensor→display latency go
(exposure/readout, MIPI (Mobile Industry Processor Interface), ISP (Image
Signal Processing), DDR (Double Data Rate memory) write, scanout), and how
much does the DDR frame buffer cost versus a streaming cut-through path?
Current baseline: optical-loopback mean ~47 ms, spread 31–63 ms, of which the
PL capture chain is only ~0.2–0.3 ms — the decomposition of the remaining
~46 ms is the open question.

## 2. Variants Under Test

All variants keep the same sensor mode and scene so numbers are comparable.
"DPDMA" = DisplayPort Direct Memory Access controller (PS graphics scanout);
"VTC" = Video Timing Controller; "live video" = video streamed from PL into
the PS DP transmitter instead of scanned from memory.

| ID | Architecture | Sync mechanism | DDR in video path? | Change scope |
|----|--------------|----------------|--------------------|--------------|
| **V0** | Current: CSI→demosaic→frmbuf_wr→DDR→DPDMA graphics | none (single buffer) | yes | instrumentation only |
| **V1** | V0 + triple buffer + vblank-latched DPDMA flip (Option A) | software genlock, nominal rate match | yes | firmware only |
| **V2** | DP live video + free-running VTC + frmbuf_rd (Option B) | nominal match + frame repeat/drop in HW | yes | BD (Block Design) + firmware |
| **V3** | DP live video + VTC genlocked to camera + shared MMCM (Option C) | **exact frequency lock** (one clock domain) | yes | BD + firmware + sensor timing |
| **V4** | Cut-through: CSI→demosaic→AXIS-to-Video-Out→DP live, no frame buffer | VTC genlocked to camera | **no** | BD + firmware (stretch goal) |

V4 is the latency lower bound of the study; V3 is the synchronization upper
bound. V1 is the pragmatic production candidate.

## 3. Metrics and Measurement Methods

| Metric | Method | Tool |
|--------|--------|------|
| Glass-to-glass latency distribution (mean, p50, p95, max, jitter) | Existing optical loopback: screen patch → camera ROI → GPIO/ISR timestamp (`latency_loopback.c`) | firmware + UART log |
| Stage decomposition | Generic-timer (`XTime_GetTime`) timestamps at: CSI frame-start ISR, frmbuf frame-done ISR, DP vblank IRQ; report per-stage deltas | firmware |
| Hardware-level phase (vsync ↔ frame-done) | GPIO toggle per event + ILA (Integrated Logic Analyzer) capture — needs JTAG cable | Vivado HW manager |
| True input fps | Timestamp-based telemetry (already implemented in `src/main.c`, 2 decimals); 10 s windows for drift work | firmware |
| DP refresh rate | Count DP vblank IRQs over the same generic-timer windows → Hz with 2+ decimals | firmware |
| Crystal drift (ppm) | (input fps − DP Hz) / DP Hz × 1e6, long windows | derived |
| Frame repeat / drop counts | Software counters in V1; frmbuf_rd / VDMA status in V2–V3 | firmware |
| Tearing | Moving vertical-edge test scene; visual + short-exposure photo of the monitor | manual |
| PL cost | Vivado utilization (LUT/FF/BRAM/DSP) + timing report per variant | Vivado |

**Instrumentation rule:** every timestamp uses the A53 generic timer
(`cntvct_el0`), never loop-tick counting — the old fps printout overstated
the rate by ~13% because the telemetry window was longer than 1 s (see
GENLOCK_VSYNC_OPTIONS.md §0).

## 4. Implementation Notes per Variant

### V0 — baseline instrumentation
- Add stage timestamps + DP vblank IRQ counter to the current firmware.
- No BD change. This phase already yields the RQ2 decomposition of the ~47 ms.

### V1 — software genlock (Option A)
- 3 frame buffers in DDR; frmbuf_wr rotates; frame-done ISR publishes the
  latest *completed* buffer; DPDMA graphics base address flips at DP vblank
  (new DMA descriptor per flip — the ZynqMP DRM page-flip model).
- Counters: repeats (no new frame at vblank), drops (writer overwrote an
  unread buffer).
- Sensor nominal rate matched to DP refresh as closely as the register limits
  allow (OV5647: multiplier 4–252, VTS 10-bit ≤1023, VTS > active rows,
  exposure ≤ VTS−4 — see GENLOCK_VSYNC_OPTIONS.md §0.1).

### V2 — DP live video, free-running VTC (Option B)
- BD: `PSU__USE__VIDEO {1}`, `dp_video_in` bridge, add `v_frmbuf_rd`
  (or VDMA read) + VTC + AXIS-to-Video-Out; VTC generates standard
  1080p60 (148.5 MHz) or 720p60 (74.25 MHz) timing, independent of camera.
- Precedent: gtaylormb Ultra96-v2 IMX219→DP design (same device family).
- **Do this as an early spike** — it validates PS DP live video on the ZU2CG
  before investing in V3/V4.

### V3 — true genlock (Option C)
- One clk_wiz/MMCM (Mixed-Mode Clock Manager) derives **both** CAM1_CLK
  24 MHz and the video pixel clock → sensor and display share one frequency
  reference.
- VTC in slave/genlock mode via AXIS-to-Video-Out: output vsync phase- and
  frequency-locks to camera frame sync; tune OV5647 PLL/HTS/VTS so its rate
  equals the VTC rate.
- `v_frmbuf_rd` genlock (PG278) handles buffer-level synchronization.
- HS_SETTLE must be retuned for whatever lane rate the new multiplier implies.

### V4 — cut-through (stretch)
- Remove the frame buffer from the video path: CSI→demosaic→subset
  converter→AXIS-to-Video-Out→DP live, VTC genlocked as in V3.
- Latency drops from frame-level to line-level; the risk is monitor
  acceptance of sensor-derived blanking (see §7).

## 5. Experiment Protocol

1. **Fixed conditions:** same sensor mode, same scene, same monitor, same
   DP mode across variants; log ambient conditions if drift runs are long.
2. **Latency:** ≥1000 loopback samples per variant; report mean/p50/p95/max
   and stddev, not just the mean.
3. **Rates/drift:** 10 × 10 s windows per variant; report input fps, DP Hz,
   ppm difference, repeat/drop totals.
4. **Tearing:** 60 s moving-edge scene per variant, photo evidence.
5. **Resources:** utilization + WNS (Worst Negative Slack) from the same
   Vivado version for every BD variant.
6. **Logging:** UART telemetry in a fixed parseable format (one line per
   event/window) so a host script can aggregate; keep raw logs with the
   results in `vitis_files/vidtest_app/src/docs/`.

## 6. Expected Results (Hypotheses)

- **V0:** tearing under motion; latency variance dominated by scanout phase
  (up to 1 frame period ≈ 16.7 ms at 60 Hz) + buffer age.
- **V1:** no tearing; latency ≈ V0 + up to 1 extra frame of buffer age;
  repeat/drop rate ≈ the crystal drift (tens of ppm → a few frames/hour).
- **V2:** standard monitor timing, latency similar to V1, HW frame repeat.
- **V3:** input fps = DP Hz exactly (0 ppm long-term); lowest jitter of the
  buffered variants; residual phase error from sensor PLL fractional division.
- **V4:** lowest latency (sub-frame, line-level); highest risk of monitor
  rejection; quantifies exactly what the DDR frame buffer costs in ms.

## 7. Risks and Mitigations

| Risk | Mitigation |
|------|------------|
| PS DP live video unsupported/misconfigured on ZU2CG | V2 spike first (Ultra96 ZU3EG precedent exists); check UG1085 DP chapter + `dp_video_in` wiring before V3/V4 |
| Monitor rejects sensor-derived blanking (V3/V4) | Fall back to free-running standard VTC timing + genlocked *buffer* management (V2 + PG278 genlock); report as a finding |
| HS_SETTLE wrong after multiplier changes | Sweep settle values logging CSI WC/CRC errors (already in telemetry); reuse the 240 Mbps proven value as anchor |
| VTS/exposure violations silently change fps | Pin VTS manual (`0x3503=0x07`, `0x350C/D=0`), exposure ≤ VTS−4; verify with the timestamp fps before every run |
| Sensor vsync jitter propagates to display (V3/V4) | Measure jitter with ILA; if excessive, document as the argument for V1/V2 |
| JTAG cable unavailable for ILA | GPIO + firmware timestamps give the same decomposition at lower resolution |

## 8. Work Phases

| Phase | Content | Depends on |
|-------|---------|------------|
| P0 | V0 instrumentation (stage timestamps, vblank counter, long-window fps) | — (fps fix already done) |
| P1 | V1 triple buffer + vblank flip; first full metric set | P0 |
| P2 | V2 live-video spike → full V2 metrics | P0 |
| P3 | V3 shared-MMCM + genlocked VTC; drift = 0 verification | P2 |
| P4 | V4 cut-through (optional, time-boxed) | P3 |
| P5 | Comparison table + write-up (report / wiki progress log) | P1–P4 |

P1 and P2 are independent and can proceed in either order; P2 early is
recommended because it de-risks the whole live-video branch of the study.

## 9. Results Table Template

| Metric | V0 | V1 | V2 | V3 | V4 |
|--------|----|----|----|----|----|
| Latency mean / p95 / max (ms) | | | | | |
| Latency stddev (ms) | | | | | |
| Input fps (true-time) | | | | | |
| DP refresh (Hz) | | | | | |
| Drift (ppm) | | | | | |
| Repeats / drops per hour | | | | | |
| Tearing observed? | | | | | |
| LUT / FF / BRAM / DSP | | | | | |
| WNS (ns) | | | | | |

---

*Created 2026-12-12. Status: plan approved in principle (directions 1+2 chosen); no variant implemented yet beyond the V0 fps fix.*
