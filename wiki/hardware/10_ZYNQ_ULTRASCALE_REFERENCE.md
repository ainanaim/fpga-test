# 10 — Zynq UltraScale+ Reference Summary

> Condensed from two local PDFs — read them for depth:
> **DS891** (v1.11.1) Selection Guide → [`ds891-zynq-ultrascale-plus-overview.pdf`](../../resources/ds891-zynq-ultrascale-plus-overview.pdf) ·
> **UG1085** (v2.5) TRM → [`ug1085-zynq-ultrascale-trm.pdf`](../../resources/ug1085-zynq-ultrascale-trm.pdf)
>
> **This project:** ALINX AXU2CGB, `xczu2cg-sfvc784-1-e` (**ZU2CG**);
> design truth: [ARCHITECTURE.md](../../vivado/videotestgen_2/ARCHITECTURE.md).

## 1. What is the Zynq UltraScale+ MPSoC?

Hard **Processing System (PS)** (64-bit ARM CPUs, R5F cores, GPU on EG/EV,
DDR, USB3, PCIe, DisplayPort, GigE) + **Programmable Logic (PL)** (UltraScale
fabric: LUTs, FFs, BRAM, UltraRAM, DSP48E2, transceivers). Separate power
domains; dedicated AXI ports. **PS boots first; PL configured after.**

## 2. Device Subfamilies (CG / EG / EV)

| Suffix | APU | GPU | VCU (H.264/H.265) | UltraRAM | Typical use |
|--------|-----|-----|-------------------|----------|-------------|
| **CG** | Dual Cortex-A53 | None | None | **None** | Cost-optimised, control-focused |
| **EG** | Quad Cortex-A53 | Mali-400 MP2 | None | Device-dependent | General SoC, vision processing |
| **EV** | Quad Cortex-A53 | Mali-400 MP2 | Yes | Device-dependent | Video encode/decode |

**CG consequence:** ZU2CG has **no UltraRAM** → `v_demosaic` must use
**`USE_URAM=0`** (the Tcl does). No GPU, no hard codec — all ISP is PL logic.

## 3. Key Device Resource Numbers

From DS891 Tables 1 and 3:

| Device | LUTs | DSP Slices | BRAM (36K) | UltraRAM | Max HP I/O | Used on |
|--------|------|------------|------------|----------|-----------|---------|
| **ZU3EG** | 70,560 | 360 | 216 | 0 | 156 | Cora Z7 (EG variant) |
| **ZU4EG** | 87,840 | 728 | 128 | 48 | 156 | — |
| **ZU5EG** | 117,120 | 1,248 | 144 | 64 | 156 | **Kria K26 SOM** |
| **ZU7EG** | 230,400 | 1,728 | 312 | 96 | 416 | **ZCU104** |
| **ZU9EG** | 274,080 | 2,520 | 912 | 0 | 208 | ZCU102 |
| **ZU11EG** | 298,560 | 2,928 | 600 | 112 | 416 | — |

**This board (ZU2CG):** 47,232 LUTs · 94,464 FFs · 240 DSP48E2 ·
150 × 36 Kb BRAM (5.3 Mb) · **0 UltraRAM** (see [07 — Hardware Selection](./07_HARDWARE_SELECTION.md)).

**HP I/O** = High-Performance (1.0–1.8 V; LVDS/MIPI) · **HD I/O** =
High-Density (1.2–3.3 V; GPIO). AXU2CGB: D-PHY on HP bank 64, camera control
(SCCB/XCLK/GPIO) on HD bank 24.

## 4. Processing System (PS) Architecture

- **APU** — Dual (CG) / Quad (EG/EV) Cortex-A53, ARMv8-A, up to 1.5 GHz;
  32 KB L1 I+D per core, 1 MB shared L2 (ECC); NEON + FPU; TrustZone;
  Linux or bare-metal (this project: bare-metal).
- **RPU** — Dual Cortex-R5F @ up to 600 MHz, lock-step or split, 128 KB TCM
  per core; hard real-time without Linux.
- **GPU** (EG/EV only) — Mali-400 MP2 @ up to 667 MHz, OpenGL ES 1.1/2.0.
- **OCM** — 256 KB ECC RAM in LPD; FSBL loads here; fast shared memory.
- **Hard peripherals** (no PL resources): DDR controller; 4× GigE (1588);
  2× USB 3.0; PCIe Gen2; SATA 3.1; **DisplayPort 1.2a** (4K×2K @ 30 Hz);
  FPD-DMA + LPD-DMA (8 ch each); 2× each I2C/SPI/UART/CAN/SD-eMMC.
- **MIO** — up to 78 PS pins; **EMIO** routes PS signals through PL to
  package pins (here: I2C0 EMIO → SCCB; GPIO EMIO[0] → sensor reset).

## 5. Programmable Logic (PL) Resources

- **CLB**: LUT6 (also 64-bit distributed RAM / 32-bit shift register),
  2 FFs per LUT, fast carry chains.
- **BRAM**: 36 Kb true dual-port (or 2× 18 Kb), ≤ 72 bits wide, FIFO mode,
  ECC options, independent clocks per port.
- **UltraRAM**: 288 Kb × 72-bit dual-port, ECC — large memories (frame
  buffers); **absent on CG and some EG devices** (table above).
- **DSP48E2**: 27×18 signed multiply → 45-bit product, 48-bit accumulator,
  27-bit pre-adder (symmetric FIR), cascadable.
- **Transceivers**: GTH ≤ 12.5 Gbps/lane, GTY ≤ 32.75 Gbps/lane. This
  project's MIPI Rx uses **SelectIO D-PHY** (no GT); PS DP uses PS-GTR.
- **Hard blocks** (device-dependent): PCIe Gen3, 100G Ethernet, Interlaken,
  VCU (EV only).

## 6. PS–PL AXI Interfaces

All PS↔PL data moves through these named ports (UG1085 Table 35-1):

| Interface | Short name | Width | Direction | Coherency | Description |
|-----------|-----------|-------|-----------|-----------|-------------|
| `S_AXI_HP0_FPD` | HP0 | 32/64/128 | PL → PS | I/O coherent | High-perf, PL accesses DDR via PS |
| `S_AXI_HP1_FPD` | HP1 | 32/64/128 | PL → PS | I/O coherent | Same as HP0 |
| `S_AXI_HP2_FPD` | HP2 | 32/64/128 | PL → PS | I/O coherent | Same |
| `S_AXI_HP3_FPD` | HP3 | 32/64/128 | PL → PS | I/O coherent | Same |
| `S_AXI_HPC0_FPD` | HPC0 | 128 | PL → PS | I/O coherent (CCI) | HP + cache-coherent interconnect |
| `S_AXI_HPC1_FPD` | HPC1 | 128 | PL → PS | I/O coherent (CCI) | Same as HPC0 |
| `S_AXI_ACP_FPD` | ACP | 128 | PL → PS | I/O coherent + L2 alloc | Allocates into A53 L2 — shared CPU data |
| `S_AXI_ACE_FPD` | ACE | 128 | PL → PS | Full two-way coherent | PL and CPU share cache lines |
| `S_AXI_LPD` | LPD | 32/64/128 | PL → PS | Non-coherent | PL → RPU path; works with FPD powered down |
| `M_AXI_HPM0_FPD` | HPM0 | 32/64/128 | PS → PL | — | PS master → PL registers/BRAM |
| `M_AXI_HPM1_FPD` | HPM1 | 32/64/128 | PS → PL | — | Second PS master into PL |
| `M_AXI_HPM0_LPD` | LPD_PL | 32/64/128 | PS LPD → PL | — | Low-latency RPU/LPD path into PL |

**This project:** frmbuf MM (128-bit) → `axi_ic_mem` → **`S_AXI_HP0_FPD`
(128-bit)** → DDR4; **`M_AXI_HPM0_FPD` (32-bit)** → `axi_ic` (1 SI/3 MI) →
AXI-Lite: CSI `0xA0000000`, frmbuf `0xA0010000`, demosaic `0xA0020000`.
Rules of thumb: HP = bulk DMA; HPC = shared CPU/PL memory; ACP = small
coherent buffers; HPM = AXI-Lite control; LPD = RPU paths (FPD-independent).

### PL → PS interrupts

`pl_ps_irq0` lines route to the GIC as Shared Peripheral Interrupts;
**GIC interrupt ID = SPI number + 32**. This project: frmbuf frame-done
`interrupt` → `irq_cat` (xlconcat) → `pl_ps_irq0[0]` → **SPI 89 → GIC ID 121**.

## 7. Clocking Architecture

Two PS clock/reset blocks: **CRL_APB** (LPD: RPU, LPD peripherals, and the
PL fabric clocks `pl_clk0–3` via `PLn_REF_CTRL`) and **CRF_APB** (FPD: APU,
DDR, DisplayPort, top switch). Five PS PLLs feed them:

| PLL | Name | Primary use |
|-----|------|-------------|
| APLL | Application PLL | APU (Cortex-A53) clock |
| RPLL | Real-time PLL | RPU + LPD peripherals |
| DPLL | DDR PLL | DDR memory controller |
| IOPLL | I/O PLL | PS I/O peripherals (UART, SPI, I2C, GEM, USB) |
| VPLL | Video PLL | GPU, DisplayPort, video reference clocks |

The PS delivers up to 4 fabric clocks (`pl_clk0–3` = FCLK0–3), PLL-derived
with programmable dividers (Vivado PS IP → Clock Configuration). For exact
frequencies, feed one into a PL MMCM (`clk_wiz`).

**This project's clocks:**
- `pl_clk0` = **100 MHz** (CRL_APB `PL0_REF_CTRL`) — only PS fabric clock
  used; drives the whole PL pipeline.
- `clk_wiz_0` MMCM ← pl_clk0 → **200 MHz** D-PHY + **24 MHz** CAM1_CLK.
- DisplayPort: **Dual Lower** lanes, **Ref Clk0 = 27 MHz** (board-correct
  GT routing); DP video ref = VPLL **148.5 MHz preset**, reprogrammed at
  runtime by `XAVBuf_SetPixelClock`; audio/STC refs = RPLL.

## 8. DDR Memory Controller

- DDR4/DDR3/DDR3L/LPDDR4/LPDDR3; 32/64-bit bus; up to 2400 Mb/s (DDR4 −1);
  up to 32 GB; ECC (SECDED); 6 AXI slave ports shared by PS and PL HP.

Port connections (DS891):

```
APU + RPU + LPD ──► Port 0 (128-bit) ──►
HP0 + HP1       ──► Port 1 (128-bit) ──► DDR Memory Controller ──► DDR memory
DisplayPort + HP2──► Port 2 (128-bit) ──►
HP3 + HP4       ──► Port 3 (128-bit) ──►
FPD DMA + HP5   ──► Port 4 (128-bit) ──►
RPU dedicated   ──► Port 5 (64-bit)  ──►
```

**This project:** DDR4 Micron **MT40A256M16GE** (4 Gbit ×16 components),
64-bit bus, **2400R** speed bin, CL17/CWL12 → **2 GB**; PL-visible
`HP0_DDR_LOW` = `0x00000000–0x7FFFFFFF`.

PL frame traffic (HP0) competes with CPU and DPDMA scanout for bandwidth —
QoS registers (UG1085 Ch. 17) prioritise latency-sensitive paths.

## 9. Boot Sequence

The PS boots independently of the PL (UG1085 Ch. 11):

```
[1] PMU ROM      — power domains, voltage/security checks
[2] CSU BootROM  — reads boot mode pins (SD/QSPI/JTAG),
                   loads FSBL into 256 KB OCM (+ optional PMU firmware)
[3] FSBL         — init DDR/clocks/MIO; loads bitstream into PL via PCAP;
                   loads next stage (U-Boot or bare-metal app) into DDR
[4] App runs     — Linux/U-Boot or bare-metal; PL design is live;
                   PS ↔ PL communicate over AXI
```

**This project (SD boot):** SD1 on **MIO 46–51** (CD MIO 45); SD card
**`BOOT.bin`** (Bootgen) = **FSBL + bitstream + bare-metal app**
(`vidtest_app`), no U-Boot/Linux. In development, JTAG programs the PL directly.

## 10. Power Domains

Four independently controllable domains (UG1085 Ch. 1):

| Domain | Abbreviation | Contains | Can be powered down? |
|--------|-------------|---------|----------------------|
| Low-Power Domain | LPD | PMU, CSU, RPU, OCM, LPD-DMA, most PS I/O | No (always on when PS is on) |
| Full-Power Domain | FPD | APU, GPU, DDR, PCIe, SATA, USB3, DisplayPort, FPD-DMA | Yes |
| PL Power Domain | PLPD | All PL fabric, BRAM, UltraRAM, DSPs, PL transceivers | Yes |
| Battery Power Domain | BPD | RTC, BBRAM (key storage) | Battery-backed |

PLPD can power down while the PS (or just RPU/LPD) keeps housekeeping.

## 11. Quick UG1085 Chapter Map

| Chapter | Page | Topic | When to read |
|---------|------|-------|-------------|
| Ch. 1 | 11 | Introduction, system block diagram, power domains | Start here |
| Ch. 3 | ~40 | Application Processing Unit (APU/Cortex-A53) | Setting up Linux on PS |
| Ch. 4 | 68 | Real-Time Processing Unit (RPU/Cortex-R5F) | Adding real-time control |
| Ch. 11 | 219 | Boot and Configuration | Creating BOOT.BIN, SD card boot |
| Ch. 15 | 356 | PS Interconnect | Understanding QoS, bandwidth |
| Ch. 17 | ~440 | DDR Memory Controller | DDR tuning, ECC, bandwidth |
| Ch. 18 | 513 | On-Chip Memory (OCM) | Using the 256 KB fast memory |
| Ch. 19 | 519 | DMA Controller (FPD/LPD-DMA) | PS-side DMA for data movement |
| Ch. 28 | 784 | Multiplexed I/O (MIO) | Assigning PS peripherals to pins |
| Ch. 29 | 806 | PS-GTR Transceivers | PCIe, SATA, USB3, DisplayPort lanes |
| Ch. 33 | 941 | DisplayPort Controller | Video output from PS |
| Ch. 34 | 1014 | GEM Ethernet | Gigabit Ethernet from PS |
| Ch. 35 | 1079 | PS–PL AXI Interfaces | **Most important for PL development** |
| Ch. 36 | ~1115 | PL Peripherals (VCU, RFSoC) | H.264/H.265 hard encoder/decoder |
| Ch. 37 | ~1131 | PS Clock Subsystem | Configuring FCLK, PLLs |
| Ch. 38 | 1151 | Reset System | Handling resets in PS and PL |
| Ch. 39 | 1163 | System Test and Debug (JTAG, CoreSight) | Hardware debugging |

---

**Previous**: [09 — Timing Constraints (XDC) Deep Dive](./09_TIMING_CONSTRAINTS.md)
**Index**: [00 — Wiki Index](../00_INDEX.md)