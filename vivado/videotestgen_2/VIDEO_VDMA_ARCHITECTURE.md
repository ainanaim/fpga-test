# videotestgen_v3 (video_vdma) — Block Design Architecture

Source of truth: `video_vdma.tcl` (this directory; header names it
`create_videotestgen_v3.tcl`).
Board: ALINX AXU2CGB-E, part `xczu2cg-sfvc784-1-e`.
Project location: `C:/fpga/videotestgen_v3`, BD `vtg_bd`, top `vtg_bd_wrapper`.
Pin constraints: `create_videotestgen_v2.xdc` (project-wide pin file, shared
with v2). Predecessor design: `ARCHITECTURE.md` (v2, frmbuf + DPDMA).

## 1. Purpose and top-level flow

OV5647 camera (MIPI) → PL capture/ISP chain → DDR frame stores → genlocked
VDMA readout → AXIS-to-native-video + VTC → **PS live-video input** → AVBuf
blender (video layer, LIVE) → DisplayPort → miniDP.

Differences from v2: `v_frmbuf_wr` replaced by **AXI VDMA** (both channels,
genlocked); DPDMA graphics scanout replaced by the **PL live-video path**
(`PSU__USE__VIDEO=1`); a **VTC** generates display timing. DPDMA is PS hard
IP, not in this BD, not programmed, unused.

```
 OV5647 (external, I2C-configured by PS)
   |  2-lane MIPI CSI-2, RAW10, 640x480 capture
   v
 [PL] mipi_csi2_rx_subsystem_0 (incl. D-PHY)   4 px/clk RAW10   (5 B/beat)
   v
 [PL] v_demosaic_0        Bayer->RGB10, 4 ppc                  (15 B/beat)
   v
 [PL] axis_subset_converter_0   RGB10->RGB8, bits [9:2]        (12 B/beat)
   v
 [PL] axis_data_fifo_0          4096 deep, DDR back-pressure
   v
 [PL] axi_vdma_0 S2MM (genlock MASTER)  stream 96-bit, MM 128-bit
   v  M_AXI_S2MM
 [PL] axi_ic_mem (S00) -> [PS] S_AXI_HP0_FPD (128-bit) -> DDR4
   |  4 frame stores, Gray-coded frame-pointer loopback
   v
 [PL] axi_vdma_0 MM2S (genlock SLAVE, repeats frames)  MM 128-bit, stream 24-bit
   v  M_AXI_MM2S (pixel clock)
 [PL] axi_cc_mm2s (axi_clock_converter, pix -> pl_clk0)
   v
 [PL] axi_ic_mem (S01) -> HP0 -> DDR        (read path shares the same xbar)

 [PL] axi_vdma_0 M_AXIS_MM2S (24-bit, 1 px/clk, pixel clock)
   v
 [PL] v_axi4s_vid_out_0  (+ v_tc_0 vtiming_out, vtg_ce -> gen_clken)
   v  vid_data[23:0], de/hsync/vsync, vid_io_out_clk = pixel clock
 [PL] slice_r/g/b + const_zero4 + pix_concat   24-bit RGB -> 36-bit live bus
   v
 [PS] dp_live_video_in_pixel1 / de / hsync / vsync, dp_video_in_clk
   v
 [PS] AVBuf blender (LIVE video layer) -> DisplayPort TX -> miniDP -> monitor
```

Control paths (not pixel paths):
- PS M_AXI_HPM0_FPD (32-bit) → `axi_ic` (4 MI) → CSI / VDMA / demosaic / VTC
  AXI-Lite.
- PS I2C0 (EMIO) → `cam1_i2c` port → OV5647 SCCB.
- VDMA `s2mm_introut`/`mm2s_introut` → `irq_cat` (2-port xlconcat) →
  `pl_ps_irq0[1:0]` → GIC.
- `cam1_clk` 24 MHz (clk_wiz_0 clk_out2); `cam1_gpio` constant 1.
- Live **graphics** input tied to zero (`const_zero36`/`const_zero8`) —
  graphics layer kept free for later use.

## 2. Clocks and resets

| Clock | Source | Frequency | Consumers |
|---|---|---|---|
| pl_clk0 | PS CRL_APB PL0_REF_CTRL | 100 MHz (actual ≈ 99.999) | HPM0/HP0 aclk, both interconnects, CSI lite+video, demosaic, subset converter, FIFO, VDMA lite + S2MM (MM and stream), axi_ic_mem (all ports), axi_cc_mm2s M side, VTC s_axi, rst_pl, both clk_wiz inputs |
| clk_wiz_0 clk_out1 | MMCM from pl_clk0 | 200 MHz | CSI D-PHY (`dphy_clk_200M`) |
| clk_wiz_0 clk_out2 | MMCM from pl_clk0 | 24 MHz | `cam1_clk` port (sensor master clock) |
| clk_wiz_pix clk_out1 | **separate** MMCM from pl_clk0 | 148.5 MHz (actual ≈ 148.503) | VDMA MM2S (MM **and** stream), axi_cc_mm2s S side, vid_out `aclk` + `vid_io_out_clk`, VTC `clk`, PS `dp_video_in_clk`, rst_pix |
| DP_VIDEO_REF | PS VPLL | 148.5 MHz | PS-side video clock only; in LIVE mode the pixel clock comes from PL (`dp_video_in_clk`) |

- **Two MMCMs on purpose**: 200 / 24 / 148.5 MHz cannot share one VCO (only
  CLKOUT0 has the fractional divider), so the pixel clock gets `clk_wiz_pix`.
- clk_wiz input frequency is set from the **measured** pl_clk0
  (`CONFIG.FREQ_HZ`), not the requested 100.
- Resets: `rst_pl` (pl_clk0 domain, `clk_wiz_0/locked → dcm_locked`) and
  `rst_pix` (pixel domain, `clk_wiz_pix/locked → dcm_locked`). Both take
  `pl_resetn0` as ext_reset_in. vid_out `vid_io_out_reset` uses the
  active-high `rst_pix/peripheral_reset`.
- **Clock-ordering trap (fixed 2026-12-22)**: applying `SUBPRESET1` (DDR4
  preset) silently resets `PL0_REF_CTRL__FREQMHZ` to default. The script
  re-asserts `$pl_mhz` immediately after the preset line; without this,
  clk_wiz_pix never locks at 148.5 and the monitor shows No Signal.

## 3. Block-by-block

### 3.1 Zynq PS
- Same base as v2 (see `ARCHITECTURE.md` §3.1): PL0 100 MHz, HPM0 32-bit
  master, HP0 128-bit slave, IRQ0, UART1 MIO 24–25, I2C0 EMIO, SD1 MIO 46–51
  + CD MIO 45, DDR4 Micron preset, banks LVCMOS18.
- DisplayPort: **Dual Higher lanes, Ref Clk2 27 MHz** (board-correct GT
  routing, proven 2026-12-18), DPAUX MIO 27–30.
- **`PSU__USE__VIDEO=1`** — enables the `dp_live_video_in_*` pins (v2 had 0).
  Script errors out if the pins are missing.

### 3.2 Capture chain (unchanged from v2, 4 px/clk)
- `mipi_csi2_rx_subsystem_0`: 2 lanes, RAW10, 4 px/clk, `DPY_LINE_RATE=400`,
  `SupportLevel=1`; `mipi_phy_if` external port.
- `v_demosaic_0`: 4 ppc, 10-bit, MAX 640×480, `USE_URAM=0` (CG part has no
  UltraRAM).
- `axis_subset_converter_0`: 15 B → 12 B, takes bits [9:2] of each component;
  **`swap_gb=0`** (keep remap). Demosaic and vid_out share the Xilinx RBG
  stream convention and the VDMA is byte-transparent, so no swap is needed.
  Option B (`swap_gb=1`, G/B-swapped remap) was tried and reverted
  2026-12-22 — it scrambled colors (pink↔green). If a G/B swap ever shows
  up, fix it at the slice_g/slice_b live-bus mapping, not in the remap.
- `axis_data_fifo_0`: 12 B wide, depth 4096, TUSER/TLAST.

### 3.3 AXI VDMA (the v3 centerpiece)
`axi_vdma_0`, no SG, both channels, **4 frame stores**, line buffers 2048.

| Interface | Width | Clock |
|---|---|---|
| S_AXIS_S2MM | 96-bit (RGB8 × 4 ppc = 12 B) | pl_clk0 |
| M_AXI_S2MM | 128-bit | pl_clk0 |
| M_AXI_MM2S | 128-bit | **clk_wiz_pix** |
| M_AXIS_MM2S | 24-bit (RGB8 × 1 ppc) | **clk_wiz_pix** |
| S_AXI_LITE | 32-bit | pl_clk0 |

- **Genlock**: S2MM = master (enum 0), MM2S = slave (enum 1) → display side
  never reads a half-written frame; at 30 fps capture / 60 Hz display it
  repeats frames. Frame-pointer loopback wired both directions
  (`s2mm_frame_ptr_out → mm2s_frame_ptr_in`,
  `mm2s_frame_ptr_out → s2mm_frame_ptr_in`); Gray-coded, CDC-safe.
  Both fsyncs disabled.
- **MM ≥ stream clock rule**: MM2S memory side runs on the pixel clock so
  148.5 ≥ 148.5 (a 100 MHz MM clock would violate the rule). S2MM side is
  100 = 100. VDMA reports "ASYNC mode" — expected, its internal FIFOs cross
  the domains.
- Single `axi_resetn` from `rst_pl/peripheral_aresetn`.

### 3.4 Memory interconnect + explicit CDC
- `axi_ic_mem`: 2 SI / 1 MI → HP0. S00 = S2MM (pl_clk0, direct). S01 = MM2S
  **through `axi_cc_mm2s`** (`axi_clock_converter`): S side on
  clk_wiz_pix/rst_pix, M side on pl_clk0/rst_pl.
- The converter is **explicit because the scripted interconnect did not
  auto-insert CDC on S01** — validate_bd_design failed with BD 41-237
  FREQ_HZ/CLK_DOMAIN mismatch (2026-12-22). It is transparent to addressing.
- `saxihp0_fpd_aclk` = pl_clk0.

### 3.5 Display timing + AXIS → native video
- `v_tc_0`: `VIDEO_MODE=1080p` (generator; verify in GUI: Generator ON,
  Detector OFF, fsync off). Pixel-side `clk` = clk_wiz_pix; AXI-Lite on
  pl_clk0. `gen_clken` driven by vid_out `vtg_ce` (timing generator only
  advances when the video pipeline can accept pixels).
- `v_axi4s_vid_out_0`: 1 px/clk, 8-bit components, async-clock mode,
  VTG master. **`aclk` = pixel clock** — the stream input must share the
  VDMA MM2S stream domain, and at 1 px/clk it must sustain 148.5 Mpix/s;
  `C_HAS_ASYNC_CLK` only decouples the *native output* clock, not the AXIS
  input (this was the first BD 41-237 failure, fixed 2026-12-22).
  `aresetn` from rst_pix; `aclken`/`vid_io_out_ce` tied 1.

### 3.6 24-bit RGB → PS 36-bit live bus
UG1085 live format RGB 8/24: R=[35:28], G=[23:16], B=[11:4], low 4 bits of
each byte zero. Three `xlslice` cells split `vid_data[23:0]`; `pix_concat`
(6 ports, In0 = LSB) builds {R,0000,G,0000,B,0000}. Also wired:
`vid_active_video → dp_live_video_in_de`, hsync, vsync, and
`clk_wiz_pix → dp_video_in_clk`.

## 4. Address map

| Target | Offset | Range |
|---|---|---|
| CSI csirxss_s_axi | 0xA0000000 | 64 K |
| VDMA S_AXI_LITE | 0xA0010000 | 64 K |
| demosaic s_axi_CTRL | 0xA0020000 | 64 K |
| VTC ctrl | 0xA0030000 | 64 K |
| VDMA Data_S2MM / Data_MM2S → HP0_DDR_LOW | 0x00000000 | 2 G |

Note vs v2: 0xA0010000 is now the **VDMA**, not frmbuf; VTC is new at
0xA0030000. Firmware written for v2 must be reworked, not just relinked.

## 5. Cross-side contracts (must match firmware)

1. Capture geometry 640×480 ≤ demosaic MAX_COLS/ROWS; S2MM hsize = 640×3 B,
   stride per firmware buffer layout; 4 frame-store base addresses.
2. **Display geometry coupling (open item)**: VTC is 1080p, so vid_out
   expects 1920×1080 active pixels per frame, but capture is 640×480.
   As-is there is no scaler/padder — either program the display side for
   640×480 timing (script offers `pix_mhz 25.175` for 640×480@60) or add
   scaling/padding before vid_out; otherwise the output underflows.
3. Genlock: MM2S must be started as slave with frame pointers wired (done
   in BD); firmware enables both channels, S2MM first.
4. VTC generator must be enabled via ctrl (0xA0030000); vid_out locked
   status depends on it.
5. DP preset must stay **Dual Higher / Ref Clk2 27 MHz** (board GT routing).
6. PL0 frequency must survive the DDR preset — keep the re-assert line
   after `SUBPRESET1` in any future edit.
7. Sensor I2C table / CSI raw-register sequence: same as v2
   (`ARCHITECTURE.md` §3.2, §5).

## 6. Design decisions and known characteristics

- **Genlocked triple-buffer+ (4 stores)** instead of v2's single-buffer
  zero-copy: tear-free display, frame repetition 30→60 fps handled by the
  VDMA slave; cost is up to one frame of extra latency vs v2.
- **Live video, not DPDMA**: pixel data enters the PS through the dedicated
  live-video pins; the graphics layer is tied off and remains available
  (e.g. for overlays later). DPDMA unused.
- **Capture stays 4 px/clk @ 100 MHz; display is 1 px/clk @ 148.5 MHz** —
  the VDMA's asymmetric stream widths (96-bit in, 24-bit out) do the
  conversion; no ppc-matching logic needed in the pipeline.
- Bandwidth: capture ≈ 28 MB/s write; display ≈ 373 MB/s read (active
  1080p60 × 3 B). MM2S MM 128-bit @ 148.5 MHz ≈ 2.4 GB/s — ample headroom;
  HP0/DDR shared with S2MM via the same xbar.
- AWUSER/ARUSER_WIDTH BD 41-237 **warnings** from auto protocol converters
  are benign (USER sideband unused).
- `set_if` warns instead of failing on renamed IP params; after any WARN,
  set that property in the GUI (notably VDMA genlock enums and VTC mode).

## 7. Regeneration

```
vivado -mode batch -source video_vdma.tcl
# synth/impl/bitstream, export XSA (include bitstream),
# re-import into the Vitis platform, rebuild app, run over JTAG
```

Caveats: `create_project -force` overwrites `C:/fpga/videotestgen_v3`;
requires `create_videotestgen_v2.xdc` next to the script (errors if absent);
after any Tcl edit the bitstream → XSA → platform → app chain must be
rebuilt for it to take effect.