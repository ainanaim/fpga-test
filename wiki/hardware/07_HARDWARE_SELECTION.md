# 07 — Hardware Selection (Board Decision Note)

> Compressed 2026-12-04. The board decision is **made and proven on
> hardware**: the ALINX **AXU2CGB** runs the full OV5647 MIPI → PL ISP →
> DDR → PS DisplayPort → miniDP pipeline. The earlier two-board
> comparison and undecided-selection guidance are retired.

## Why AXU2CGB was chosen

- **ZU2CG fabric + PS on one chip** — PL pixel pipeline (CSI-2 Rx,
  demosaic, frmbuf) plus a Cortex-A53 PS for sensor I2C/SCCB config,
  buffer management, and display control; Cortex-R5F available for
  real-time tasks.
- **Two MIPI CSI-2 connectors (J23/J24)** — OV5647 on MIPI1/J23,
  2-lane RAW10; lanes land on HP banks (1.2 V), board-correct for D-PHY.
- **miniDP via the PS hard DisplayPort controller** — DPDMA graphics
  scanout from DDR, no PL video-output IP or TMDS wiring needed
  (Dual Lower lanes, Ref Clk0 27 MHz on this board).
- **2 GB DDR4** — ample frame-buffer space (screen buffer @ `0x10000000`).
- **SD boot** — SD1 on MIO 46–51; `BOOT.bin` flow matches the Vitis
  bare-metal app.

## Key specs

| Item | Value |
|------|-------|
| Device / part | Zynq UltraScale+ ZU2CG, `xczu2cg-sfvc784-1-e` (CG: no GPU, no VCU, no UltraRAM) |
| PS | Dual Cortex-A53 @ up to 1.5 GHz + dual Cortex-R5F @ up to 600 MHz |
| PL | 47,232 LUTs · 94,464 FFs · 240 DSP48E2 · 150 × 36 Kb BRAM (5.3 Mb) |
| DDR4 | 2 GB, 64-bit, 2400 Mbps (PS-side) |
| Camera | 2× MIPI CSI-2 connectors: J23 (MIPI1, active), J24 (MIPI2, spare) |
| Display | miniDP driven by PS DisplayPort (DPDMA graphics path) |
| PL design clock | pl_clk0 = 100 MHz (PS preset) |
| Debug / boot | USB-JTAG + USB-UART (UART1, MIO 24–25); SD boot (SD1, MIO 46–51) |

CG consequences in the working design: demosaic must run with
`USE_URAM=0`, and there is no hardware video codec — all ISP is PL logic.

## Pointers

- Device detail (subfamilies, PS/PL resources, AXI, clocking, boot):
  [`10_ZYNQ_ULTRASCALE_REFERENCE.md`](./10_ZYNQ_ULTRASCALE_REFERENCE.md).
- Pins, SCCB, boot-mode switches, board clocks:
  [`15_LEARNING_PATH.md`](../vision/15_LEARNING_PATH.md) — "Key Numbers
  for Your Board" table.
- PS presets actually used by the design:
  [`ARCHITECTURE.md`](../../vivado/videotestgen_2/ARCHITECTURE.md).

---

**Previous**: [06 — Vision on FPGAs](../vision/06_VISION_ON_FPGA.md)
**Next**: [15 — Learning Path](../vision/15_LEARNING_PATH.md)