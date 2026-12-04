# 13 — Getting Started with Vitis on the ALINX ZYNQ MPSoC Board

> **Condensed translation** of Chapter 1 ("Experience ARM — Bare-metal Hello World") of the *ALINX ZYNQ MPSoC
> Development Platform Vitis Application Tutorial V1.06* (Chinese, 388 pages, author 梅士清). The full
> click-by-click text and screenshots remain in the PDF:
> [`course_s2_ALINX_ZYNQ_MPSoC开发平台Vitis应用教程V1.06.pdf`](../../resources/tutorial(cn)/course_s2_ALINX_ZYNQ_MPSoC开发平台Vitis应用教程V1.06.pdf)
>
> Canonical first-Vitis-project flow for AXU2CGA/B: **Vivado BD → bitstream → `.xsa` → Vitis platform + app →
> JTAG run → `BOOT.bin` → SD boot.** The tutorial demo is PS-only (UART Hello World); this project's camera BD
> adds PL logic, so the bitstream steps below apply.

---

## 1. Environment & Roles

| Item | Value |
|------|-------|
| Software | Vivado / Vitis **2020.1** (tutorial reference version) |
| Board / part | AXU2CGA or AXU2CGB — `xczu2cg-sfvc784-1-e` (Zynq UltraScale+ ZU2CG) |
| Cables / terminal | JTAG + USB-UART; PuTTY serial, **115200 baud** |

- **FPGA engineer**: Vivado block design + ZYNQ PS config (MIO, clocks, DDR, peripherals) → bitstream (if PL
  used) → export hardware description **`.xsa`**.
- **Software engineer**: `.xsa` → Vitis **Platform** + **Application** projects → C app → `.elf` → `BOOT.bin`.
- **Fast path**: each ALINX demo ships `bootimage/BOOT.bin` plus `vitis/auto_create_vitis/build_vitis.bat` —
  edit the `xsct.bat` path inside, double-click, and `xsct` auto-creates the platform + app (non-template
  sources live in `auto_create_vitis/src/`).

## 2. Vivado Hardware Project (`ps_hello`)

1. New project → **Create Block Design** `design_1` (keep names short — long names cause Windows path-length
   build errors) → **Add IP** → **Zynq UltraScale+ MPSoC** → double-click the block to configure.
2. **I/O Configuration** essentials:
   - BANK0–BANK2 = **LVCMOS18**, BANK3 = **LVCMOS33**.
   - **QSPI**: Single, x4, Feedback Clk enabled. **SD0 (eMMC)**: MIO 13–22, 8-bit, reset MIO 23 (*AXU2CGB
     only — AXU2CGA has no eMMC*).
   - **SD1 (SD card)**: **MIO 46–51**, SD 2.0, 4-bit, CD → MIO 45. ← this project's boot device.
   - **I2C1**: MIO 32–33 (EEPROM). **UART1**: **MIO 24–25** (telemetry). **TTC0–TTC3**: enable.
   - **GEM3 (Ethernet)**: MIO 64–75, MDIO3 → MIO 76–77. **USB0**: MIO 52–63, USB3.0 → GT Lane1, reset MIO 44.
   - **PCIe**: ROOT mode (Advanced Mode → PCIe Configuration). **GT Lane0** reset → MIO 37.
     **DisplayPort**: MIO 27–30, Lane Selection `Dual Higher`.
     > **Translator note (2026-12-04):** the example's `Dual Higher` / RefClk2 pair is NOT the
     > AXU2CGB routing. Board-confirmed: `Dual Lower` + `Ref Clk0` (27 MHz). See
     > [10 — Zynq reference](../hardware/10_ZYNQ_ULTRASCALE_REFERENCE.md) and
     > [ARCHITECTURE.md](../../vivado/videotestgen_2/ARCHITECTURE.md).
3. **Clock Configuration**: `PSS_REF_CLK` = 33.333 MHz; PCIe → RefClk0 100 MHz; DP → RefClk2 27 MHz;
   USB0 → RefClk1 26 MHz. Output clocks: use **IOPLL** consistently, except `DP_VIDEO → VPLL` and
   `DP_AUDIO`/`DP_STC → RPLL` (Full Power). PL clocks keep defaults.
4. **DDR Configuration**: Load DDR Presets → **`DDR4_MICRON_MT40A256M16GE_083E`** (AXU2CGA/B settings differ
   slightly — PDF pp. 27–28). OK, then connect clocks as shown.
5. Right-click BD → **Create HDL Wrapper** → **Generate Output Products**.
6. **File → Export → Export Hardware → Fixed** → **check `Include bitstream` whenever PL logic is used**
   (the PS-only demo skips it; this project's BD requires it) → Finish. The `.xsa` is the hand-off to Vitis;
   Vivado and Vitis workspaces are independent.

## 3. Vitis Platform + Application

1. New empty workspace folder; copy the `.xsa` into it; launch Vitis there (or Vivado → **Tools → Launch Vitis**).
2. **Create Application Project** → **Create a new platform from hardware (XSA)** → browse to the `.xsa`.
3. Keep **Generate boot components** checked — auto-creates the `zynqmp_fsbl` project.
4. Application name (e.g. `hello`), target processor default (Cortex-A53_0), OS = **standalone** (bare-metal)
   → select the **Hello World** template → Finish.
5. Generated: a **Platform project** (BSPs `zynqmp_fsbl` + `domain_psu_cortexa53_0`; view/configure via
   `platform.spr`; the BSP tree exposes peripheral drivers, Documentation, and Import Examples) and an
   **Application project**.
6. **Platform-update rule (this project hit it):** after any Vivado re-export of the XSA (BD / clock /
   peripheral changes), update the platform project to the new XSA (`platform.spr` → **Update Hardware
   Specification**) and rebuild platform + app — otherwise the app and FSBL build against stale hardware.

## 4. Build, Run, Debug over JTAG

1. **Build the Application project** → `.elf`. Build `system` only when a new `BOOT.BIN` is needed (slower).
2. Connect JTAG + USB-UART; PuTTY → Serial → your COM port @ **115200**; set boot-mode switch to **JTAG**
   (all ON) *before* power-on; power the board.
3. Right-click app → **Run As → Launch on Hardware (Single Application Debug)** → `Hello World` prints on UART1.
4. For reliable runs use **Run As → Run Configuration…**: **Reset entire system** is default; if the design
   has PL logic, also enable **Program FPGA**. **Debug As** gives breakpoints / single-step.

## 5. Boot Images: SD Card / QSPI

ZYNQ boot is ARM-led (UG1085), three stages: PMU pre-configuration (reset/wake sequencing) → BootROM copies
**FSBL** to OCM; FSBL inits MIO/PLL/DDR/SD/QSPI, loads the PL bitstream if present, copies the app to DDR and
jumps to it → CSU ROM post-configuration secure services (verification, PCAP, keys).

**`BOOT.bin` partition order (must be):** ① bootloader = `fsbl.elf` ② bitstream = `.bit` (omit only for
PS-only designs) ③ application = app `.elf`.

- **Create**: right-click `system` → **Build Project** (→ `Debug/BOOT.BIN`), or **Create Boot Image** for the
  explicit BIF / partition dialog. The FSBL is auto-built by "Generate boot components"; define
  `FSBL_DEBUG_INFO_VAL` for boot-time status prints (slows boot).
- **SD boot**: **FAT32** card (other formats will not boot), `BOOT.bin` in the **root directory**, boot switch
  = **SD** (SD1, MIO 46–51), power on → FSBL messages, then app output.
- **QSPI boot**: Vitis → **Xilinx → Program Flash** (Image = `BOOT.bin`, FSBL = `fsbl.elf`, Verify after flash;
  board in **JTAG mode** while flashing), then boot switch = QSPI, power cycle. CLI equivalent:
  `program_flash -f BOOT.bin -offset 0 -flash_type qspi-x4-single -fsbl fsbl.elf -verify`
  (PDF §1.9–1.10; ALINX ships a ready `program_qspi.bat`. Vivado Hardware Manager can also program the Micron
  `wt25qu256`, qspi x4-single, 256 Mb device.)

## 6. Pitfalls & Tips

- **PL-only designs still need the PS** in the block design to boot from flash: add the ZYNQ PS, instantiate
  your Verilog, generate a bitstream, export **with `Include bitstream`**, and keep `BOOT.BIN` order
  **fsbl → bitstream → app** — never reversed (ALINX `led_qspi_sd` reference project).
- **Re-exported XSA → update the platform first** (§3 step 6), then rebuild.
- **Build smart**: source-only edits → build the Application (`.elf` only); new boot image → build `system`.
- Keep block-design names short; use JTAG boot mode when flashing QSPI; all later tutorial chapters reuse
  this same PS configuration.

## 7. Quick Cheat-Sheet

| Goal | Action |
|------|--------|
| Export hardware | Vivado: File → Export → Export Hardware (Fixed; `Include bitstream` if PL used) |
| Create app | Vitis: Create Application Project → from XSA → standalone → template |
| Build app / boot image | Build Application (→ `.elf`) / Build `system` (→ `.elf` + `BOOT.BIN`) |
| Run / debug | Run As / Debug As → Launch on Hardware (Single Application Debug) |
| Program QSPI | Xilinx → Program Flash, or `program_flash … -flash_type qspi-x4-single -fsbl fsbl.elf -verify` |
| SD boot | FAT32 card, `BOOT.bin` at root, boot mode = SD, power on |

---

*Condensed 2026-12-04 from the translation of ALINX Vitis Application Tutorial V1.06, Chapter 1; full text in the PDF linked above.*