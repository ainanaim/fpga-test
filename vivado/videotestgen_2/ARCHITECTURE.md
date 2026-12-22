# videotestgen_v2 — Block Design Architecture

Source of truth: `create_videotestgen_v2.tcl` (this directory).
Board: ALINX AXU2CGB-E, part `xczu2cg-sfvc784-1-e`. Vivado 2020.1-era IP.
Companion firmware: `vitis_files/vidtest_app` (Vitis Unified / SDT).

## 1. Purpose and top-level flow

OV5647 camera (MIPI1/J23) → PL capture/ISP chain → DDR → PS DPDMA graphics
scanout → PS DisplayPort → miniDP. **No TPG, no VTC, no live-video path, no
VDMA, no scaler.** The PS firmware points DPDMA at a screen buffer in DDR;
the frmbuf writes the camera image into a window of that same buffer
(zero-copy).

```
 OV5647 (external, I2C-configured by PS)
   |  2-lane MIPI CSI-2, RAW10, ~240 Mbps/lane, 640x480 @ ~30 fps
   v
 [PL] mipi_csi2_rx_subsystem_0 (incl. D-PHY)   4 px/clk, RAW10  (5 B/beat)
   v
 [PL] v_demosaic_0        Bayer->RGB10, 4 ppc, phase set by FW  (15 B/beat)
   v
 [PL] axis_subset_converter_0   RGB10->RGB8, bits [9:2]         (12 B/beat)
   v
 [PL] axis_data_fifo_0          4096 deep, DDR back-pressure
   v
 [PL] v_frmbuf_wr_0       RGB8 stream -> RGBX8 memory, 4 ppc    (16 B/beat MM)
   v  m_axi_mm_video (128-bit)
 [PL] axi_ic_mem -> [PS] S_AXI_HP0_FPD (128-bit) -> DDR4
   v
 [PS] DPDMA (graphics chan, circular descriptors) reads screen buffer
   v
 [PS] AVBuf blender (non-live graphics, RGBA8888, global alpha 0xFF)
   v
 [PS] DisplayPort TX (Dual Higher lanes, Ref Clk2 27 MHz) -> miniDP -> monitor
```

Control paths (not pixel paths):
- PS M_AXI_HPM0_FPD (32-bit) → `axi_ic` (3 MI) → CSI / frmbuf / demosaic AXI-Lite.
- PS I2C0 (EMIO) → `cam1_i2c` port → OV5647 SCCB.
- frmbuf `interrupt` → `irq_cat` → `pl_ps_irq0[0]` → GIC (SPI 89 → ID 121).
- PS GPIO EMIO[0] (pin 78) → sensor reset pulse (firmware).
- `cam1_clk` 24 MHz (clk_wiz) → AG13; `cam1_gpio` constant 1 → AH14.

## 2. Clocks and resets

| Clock | Source | Frequency | Consumers |
|---|---|---|---|
| pl_clk0 | PS CRL_APB preset | 100 MHz | HPM0/HP0 aclk, interconnects, CSI lite+video, demosaic, converter, FIFO, frmbuf, clk_wiz input, rst_pl |
| clk_wiz clk_out1 | MMCM from pl_clk0 | 200 MHz | CSI D-PHY (`dphy_clk_200M`) |
| clk_wiz clk_out2 | MMCM from pl_clk0 | 24 MHz | `cam1_clk` port (sensor master clock) |
| DP pixel clock | PS VPLL → DP_VIDEO_REF_CTRL | 148.5 MHz (preset; FW `XAVBuf_SetPixelClock` reprograms) | DP TX non-live video |

- clk_wiz input frequency is set from the **measured** pl_clk0 (`CONFIG.FREQ_HZ`),
  not the requested 100 — the PS cannot hit round numbers exactly.
- `clk_wiz_0/locked → rst_pl/dcm_locked`; single `proc_sys_reset` (rst_pl)
  generates all pl_clk0-domain resets. No video-clock domain exists (no live path).

## 3. Block-by-block

### 3.1 Zynq PS presets (fixed here, applied by generated psu_init.c)
- `pl_clk0 = 100 MHz`; HPM0 master 32-bit; HP0 slave 128-bit; IRQ0 enabled.
- UART1 MIO 24–25; I2C0 **EMIO**; SD1 MIO 46–51 + CD MIO 45 (BOOT.bin).
- DDR4: `SUBPRESET1 = DDR4_MICRON_MT40A256M16GE_083E`, 64-bit bus, 2400R
  (4 Gbit ×16 components → 2 GB; HP0_DDR_LOW = 0x0–0x7FFFFFFF).
- DisplayPort: enabled, DPAUX MIO 27–30, **`DP__LANE_SEL = Dual Higher`,
  `DP__REF_CLK_SEL = Ref Clk2`, 27 MHz** (board-correct GT routing — PROVEN
  2026-12-18 by psu_init serdes diff + A/B boot tests, see
  vitis_files `DP_NO_SIGNAL_DEBUG_LOG.md` u22–u25; the 2026-12-04
  "Dual Lower / Ref Clk0 user-confirmed" claim was WRONG and caused the
  Dec 4–18 No-Signal issue: Dual Lower leaves DP lane 1 on an unconnected
  GTR lane), `USE__VIDEO = 0` (no PL live-video input),
  DP_VIDEO_REF = 148.5 MHz / VPLL, DP_AUDIO/DP_STC = RPLL.

### 3.2 MIPI CSI-2 Rx subsystem (includes D-PHY)
`CMN_NUM_LANES=2`, `CMN_PXL_FORMAT=RAW10`, `CMN_NUM_PIXELS=4`,
`DPY_LINE_RATE=400`, `SupportLevel=1`. PHY pins via `mipi_phy_if` + `mipi1.xdc`.
Runtime (firmware, raw regs @ 0xA0000000): D-PHY reset/enable (+0x1000),
HS_SETTLE=176 ns (+0x1004), CSI reset/enable (CCR), ISR clear, VC0 word-count
telemetry (expect 800 B/line). No driver instance; no IRQ wired (polled).
Note: `DPY_LINE_RATE=400` vs the ~240 Mbps/lane the sensor table actually
produces is unreconciled; firmware HS_SETTLE override is what makes the link
work (ISR shows sticky PENDWR/SoT margin bits but full frames).

### 3.3 v_demosaic
`SAMPLES_PER_CLOCK=4`, `MAX_DATA_WIDTH=10`, `MAX_COLS=640`, `MAX_ROWS=480`,
`USE_URAM=0` (**required**: CG parts have no UltraRAM). Input connects directly
to CSI video_out (both use per-pixel zero-padded RAW10 fields — no repack RTL).
Runtime (@ 0xA0020000): width/height 640×480, Bayer phase 3 (BGGR),
auto-restart + start. Boundary pixels use edge replication → known 1–3 px
orange fringe at the right edge (no overscan-crop stage in this minimal ISP).

### 3.4 axis_subset_converter
Vivado-only (no runtime regs). 15 B → 12 B; `TDATA_REMAP` takes bits [9:2] of
each 10-bit component, preserving per-pixel {R,B,G} MSB→LSB order (Xilinx RBG
stream convention); TUSER/TLAST passed through.

### 3.5 axis_data_fifo
Vivado-only. `TDATA_NUM_BYTES=12`, `FIFO_DEPTH=4096`, TUSER 1, HAS_TLAST.
Absorbs DDR back-pressure bursts (~25 camera lines of RGB8).

### 3.6 v_frmbuf_wr
`SAMPLES_PER_CLOCK=4`, `MAX_DATA_WIDTH=8`, `MAX_COLS=640`, `MAX_ROWS=480`,
`AXIMM_DATA_WIDTH=128`, `C_M_AXI_MM_VIDEO_DATA_WIDTH=128`,
`HAS_RGB8=1`, **`HAS_RGBX8=1`** (explicit since 2026-12-04; firmware
`SetMemFormat` requests RGBX8), Y8/YUYV8/UYVY8 disabled.
Runtime (@ 0xA0010000): stream {RGB, 8 bpc, 4 ppc, 640×480}, memory RGBX8,
**stride 7680** (= 1920×4 screen stride), buffer addr = screen base +
window origin (normal: 0x10233200; latency mode: 0x10000000), done-IRQ →
GIC 121, auto-restart. RGBX8 at 4 ppc = 16 B/beat = exactly the 128-bit MM width.

### 3.7 Interconnects, IRQ, glue
- `axi_ic_mem`: 1 SI/1 MI, frmbuf MM → HP0; all clocks pl_clk0.
- `axi_ic`: 1 SI/3 MI, HPM0 → CSI/frmbuf/demosaic CTRL.
- `irq_cat`: xlconcat 1 port (frmbuf interrupt) → pl_ps_irq0.
- `xlconstant_gpio`: cam1_gpio = 1.
- Constraints: `mipi1.xdc` auto-added from `vivado/src/constraints/`
  (script `repo_root` = `vivado/`); Windows fallback path included.
  cam1_clk/cam1_gpio pin constraints must exist in the XDC set.

## 4. Address map

| Target | Offset | Range |
|---|---|---|
| CSI csirxss_s_axi | 0xA0000000 | 64 K |
| frmbuf s_axi_CTRL | 0xA0010000 | 64 K |
| demosaic s_axi_CTRL | 0xA0020000 | 64 K |
| frmbuf master → HP0_DDR_LOW | 0x00000000 | 2 G |

Firmware buffers (Vitis-side, must stay outside app image and inside
HP0_DDR_LOW): screen 0x10000000 (1920×1080 RGBA8888, stride 7680,
8,294,400 B); camera window 640×480 at row 300/col 640 (normal mode) or
row 0/col 0 (latency-loopback mode, `app.h LATENCY_LOOPBACK_ENABLE`).

## 5. Cross-side contracts (must match firmware)

1. ppc = 4 everywhere; beat widths 5 → 15 → 12 B stream, 16 B memory.
2. Runtime sizes ≤ MAX_COLS/MAX_ROWS; width divisible by ppc.
3. Memory format requested by `SetMemFormat` must be enabled here (RGBX8).
4. Stride 256-B aligned (7680 ✓) for DPDMA; frmbuf addr 16-B aligned ✓.
5. `USE__VIDEO=0` ↔ firmware `InputVideoSelect(NONE, NONLIVE_GFX)`;
   DPDMA + AVBuf graphics format both RGBA8888.
6. Sensor table (2-lane RAW10, ~240 Mbps/lane) ↔ CSI lanes/format;
   coupled HTS=1852/VTS=893/inc 0x35 combo; crop ↔ Bayer phase coupled.
7. DP lane/ref-clk preset must match board GT routing (**Dual Higher / Ref Clk2**,
   proven 2026-12-18; the earlier "Dual Lower / Ref Clk0" note was wrong).

## 6. Design decisions and known characteristics

- **Single-buffer zero-copy**: frmbuf writes directly into the scanned-out
  screen buffer → no copy, lowest per-row latency; cost = tearing with moving
  content (reader 60 Hz laps writer 30 fps). Tear-free double-buffer variant
  would add ~5–12 ms/row.
- **No overscan-crop stage** → demosaic/sensor edge fringe visible (1–3 px,
  right edge); masked in latency measurement (`EDGE_MASK_COLS`).
- **30→60 fps conversion is implicit**: DPDMA 60 Hz circular scanout repeats
  each 30 fps capture frame ~twice (same role as a VDMA frame duplicator in
  live-video designs, without the frame-sync wait).
- Measured end-to-end (optical loopback, incl. monitor): ~47 ms mean,
  31–63 ms spread; PL contribution ~0.2–0.3 ms. See vidtest_app
  `docs/latency_measurement_reference.md`.

## 7. Regeneration

```
vivado -mode batch -source create_videotestgen_v2.tcl
# synth/impl/bitstream, export XSA (include bitstream),
# update Vitis platform, rebuild vidtest_app
```

Caveats: `create_project -force` overwrites `C:/fpga/videotestgen_v2`;
the old TPG Tcl (`../videotestgen/create_videotestgen.tcl`) has the WRONG DP
lane/ref-clk preset for this board — do not copy from it; after any Tcl edit
the bitstream/XSA/platform/app chain must be rebuilt for it to take effect.