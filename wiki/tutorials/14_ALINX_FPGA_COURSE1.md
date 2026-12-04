# 14 — ALINX ZYNQ MPSoC FPGA Tutorial (Course 1, Translated)

> **Condensed translation** of *ALINX ZYNQ MPSoC Development Platform FPGA Tutorial V1.03* (Chinese, 174 pages,
> 16 chapters, author 梅士清, 2021-03-15). The full per-experiment walkthroughs (GUI steps, screenshots, complete
> listings) remain in the PDF:
> [`course_s1_ALINX_ZYNQ_MPSoC开发平台FPGA教程V1.03.pdf`](../../resources/tutorial(cn)/course_s1_ALINX_ZYNQ_MPSoC开发平台FPGA教程V1.03.pdf)
>
> **Course 1** = the PL/FPGA side: ZYNQ architecture → Verilog fundamentals → Vivado flow → 13 hands-on PL
> experiments (Ch. 4–16, summarized in one table below). Prerequisite to Course 2 (Vitis/PS):
> [`13_VITIS_GETTING_STARTED.md`](./13_VITIS_GETTING_STARTED.md).
> Chapter numbers below match the PDF chapters; project RTL (`src/rtl/mipi_verify/`) cites them.

---

## Chapter 1 — UltraScale+ MPSoC Introduction

Zynq UltraScale+ MPSoC = one chip combining an ARM **Processing System (PS)** with **Programmable Logic (PL)**.
The PS works standalone: dual/quad Cortex-A53 + dual Cortex-R5, AMBA interconnect, OCM, DDR controller,
peripherals (USB, GbE, SD/eMMC, I2C, CAN, UART, GPIO) and high-speed interfaces (PCIe, SATA, DisplayPort).

### PS–PL interconnect (AXI)
AXI (ARM AMBA) uses a **VALID/READY handshake** — transfer only when both are high. Three variants:

| Interface | Characteristics | Use case |
|-----------|-----------------|----------|
| **AXI4-Lite** | Addressed, single-word | Control registers, low-speed peripherals |
| **AXI4** | Addressed, burst | Bulk memory-mapped transfers |
| **AXI4-Stream** | Data-only, no addresses (FIFO-like) | Video, DSP, comms |

AXI4/Lite are memory-mapped (ARM accesses PL IP like RAM; 5 channels: AW/W/B/AR/R). AXI4-Stream needs a
converter (e.g. AXI-DMA) to reach PS memory.

**Physical AXI ports (12):** PS masters `M_AXI_HPM{0,1}_FPD`, `M_AXI_HPM0_LPD`; PL masters (PS slaves)
`S_AXI_HP{0:3}_FPD` (high-performance → PS DDR), `S_AXI_HPC{0,1}_FPD`, `S_AXI_LPD`, `S_AXI_ACE_FPD`,
`S_AXI_ACP_FPD`. Most used: `S_AXI_HP{0:3}_FPD` and `M_AXI_HPM{0,1}_FPD` / `M_AXI_HPM0_LPD`.

**Common AXI IP (Vivado catalog):**

| IP | Function |
|----|----------|
| AXI-DMA | PS DDR ↔ PL stream via AXI-HP |
| AXI-FIFO-MM2S | PS DDR ↔ PL stream via AXI-HPM |
| AXI-Datamover | Like AXI-DMA but PL-controlled |
| AXI-VDMA | 2D video / frame DMA |
| AXI-CDMA | Memory-to-memory central DMA |
| AXI Interconnect | N×M switch matrix (up to 16×16) |

**Development flow:** Vivado project → PS config + PL IP → HDL wrapper + constraints → bitstream → export
`.xsa` → Vitis FSBL + app → (Linux: u-boot/kernel/DTB/rootfs) → `BOOT.bin` = FSBL + bitstream + app/u-boot →
SD card. ZYNQ also works as pure ARM (ignore PL) or pure FPGA — but PL configuration always requires the PS
(no PL-only QSPI boot).

---

## Chapter 2 — Board Hardware (AXU2CGA/B)

Board chip: **XCZU2CG-1SFVC784E** (ZU2CG, speed -1, commercial, SFVC784).

- **PS**: dual A53 @ 1.2 GHz (1 MB L2), dual R5 @ 500 MHz (128 KB TCM each); DDR4/3/3L + LPDDR4/3 (32/64-bit);
  2× QSPI, NAND; PCIe Gen2 ×4, 2× USB3.0, SATA 3.1, DisplayPort, 4× tri-mode GbE; 2× USB2.0 / SD / UART / CAN /
  I2C / SPI; power domains + RSA/AES/SHA crypto; 10-bit 1 Mbps sysmon ADC.
- **PL**: 154K logic cells, 141K FFs, 71K LUTs, 9.4 Mb BRAM, 3 CMTs, 360 DSP (18×25 MACC).

### On-board peripherals

| Peripheral | Details |
|------------|---------|
| **DDR4** | AXU2CGA: 2× Micron = 1 GB, 32-bit. AXU2CGB: 4× = 2 GB, 64-bit. Up to 1200 MHz (2400 Mbps). |
| **QSPI Flash** | 256 Mb MT25QU256ABA1EW9-0SIT, PS BANK500. |
| **eMMC** | 8 GB, AXU2CGB only, PS BANK500. |
| **EEPROM** | 24LC04 on PS I2C1 (MIO). |
| **DisplayPort** | Mini-DP, up to 4K×2K@30, PS MGT Lane0/1 TX, aux via MIO 27–30. |
| **USB** | 4× USB3.0 Type-A HOST (PHY + HUB), PS BANK502 + MGT Lane1. |
| **Ethernet** | 1× GbE, Micrel KSZ9031RNX PHY, GEM3 (PS BANK502). |
| **USB-UART** | CP2102, mini-USB, **PS UART1 (MIO 24/25)**. |
| **SD card** | Micro-SD, **SD1**, PS BANK501 (MIO 46–51). |
| **PCIe** | ×1 slot, 5 Gbps, PS MGT Lane0. |
| **40-pin headers** | J12: BANK66, 1.8 V; J15: BANK25/26, 3.3 V. Each 34 IO + power/gnd. |
| **MIPI** | 2× camera ports, BANK64/65 HP IO (1.2 V diff); control on BANK24 (3.3 V). |
| **JTAG** | 10-pin, download/flash. |
| **LEDs** | 4× red user LEDs, PL BANK25 — **high = off, low = on**. |
| **Keys** | 4× user buttons + reset, PL BANK24 (pressed = low). |
| **Clocks** | RTC 32.768 kHz; PS 33.333 MHz; **PL 25 MHz (BANK44, 1.8 V)**. |
| **Fan / Power** | 12 V fan, PWM speed control; DC 12 V / 2 A adapter. |

### Boot mode switch (SW1, positions 4-3-2-1; "ON" = 0)

| Switches | MODE[3:0] | Boot mode |
|----------|-----------|-----------|
| ON,ON,ON,ON | 0000 | PS JTAG |
| ON,ON,OFF,ON | 0010 | QSPI Flash |
| ON,OFF,ON,OFF | 0101 | SD card |
| ON,OFF,OFF,ON | 0110 | eMMC |

Use JTAG mode for download/debug and while flashing QSPI.

---

## Chapter 3 — Verilog Building Blocks

Synthesizable pattern reference used throughout the course (and by this project's RTL). Pattern → section lookup:

| Pattern | Section |
|---------|---------|
| Constants, `wire`/`reg`, memories, `parameter`/`localparam` | 3.1 |
| Blocking `=` vs non-blocking `<=` | 3.2 |
| Combinational `assign` (gates, adder, MUX, tri-state) | 3.3 |
| DFF, **async-reset DFF**, shift register, **single-port RAM inference**, ROM | 3.4 |
| **FSM case style** (Mealy 1-process / Moore 3-process) | 3.5 |
| Testbench skeleton | 3.6 |
| 2-FF input synchronizer | 3.4 + Ch. 9 |
| IP-based RAM / ROM / FIFO (Block Memory / FIFO Generator) | Ch. 6–8 table |

### 3.1 Data types
- Constants: `8'b0000_1111`, `4'ha`; `x` unknown, `z` high-Z; underscores for readability. `parameter` =
  overridable at instantiation (`#(...)`); `localparam` = module-local (FSM states).
- `wire`: net, driven by `assign`, no storage. `reg`: used in `always`; synthesizes to FF (clocked) or
  combinational logic (level-sensitive). Memory: `reg [7:0] ram [255:0]` = 256 × 8 bits.

### 3.2 Operators
Arithmetic `+ - * / %`; relational `> < >= <= == !=`; logical `&& || !`; conditional `?:`; bitwise `~ | ^ & ^~`;
shift `<< >>`; concatenation `{ }`; assignment `=` (blocking) / `<=` (non-blocking).

> **Rule:** `<=` in sequential (clocked) logic — all RHS evaluated first, assignments in parallel, no races.
> `=` in combinational `always` and `assign` — chains in order. They synthesize to visibly different RTL.

### 3.3 Combinational logic (`assign`)
`assign c = a & b;` (AND) · `a | b` (OR) · `~a` (NOT) · `a ^ b` (XOR) · `a > b` (comparator)
Half adder: `assign sum = a ^ b; assign count = a & b;` · Full adder: `assign {count, sum} = a + b + cin;`
Multiplier: `assign c = a * b;` (result width = sum of input widths).
4:1 MUX / 3-to-8 decoder: `case` inside `always @(*)`:
```verilog
always @(*) case(sel)
  2'b00: Mux = a; 2'b01: Mux = b; 2'b10: Mux = c; 2'b11: Mux = d;
endcase
```
Tri-state bidirectional IO: `assign bio = en ? din : 1'bz; assign dout = bio;`

### 3.4 Sequential logic
Plain DFF: `always @(posedge clk) q <= d;` · Two-stage: add `always @(posedge clk) q1 <= q;` (q1 lags one
clock — the model Vivado timing analysis uses; also the **2-FF synchronizer** for async inputs, Ch. 9).

**Async-reset DFF** (reset in sensitivity list; `negedge` = active-low reset):
```verilog
always @(posedge clk or negedge rst) begin
  if (!rst) q <= 0; else q <= d;
end
```
**Async-reset + sync-clear** (clear NOT in sensitivity list — sampled on clock):
```verilog
always @(posedge clk or negedge rst) begin
  if (!rst)     q <= 0;
  else if (clr) q <= 0;
  else          q <= d;
end
```
**Shift register** (left; right shift = `{d, q[7:1]}`):
```verilog
always @(posedge clk or negedge rst) begin
  if (!rst) q <= 0;
  else      q <= {q[6:0], d};
end
```
**Single-port RAM inference** (write + registered read address → data out one cycle later):
```verilog
reg [7:0] ram [63:0]; reg [5:0] addr_reg;
always @(posedge clk) begin
  if (wr) ram[addr] <= data;
  addr_reg <= addr;
end
assign q = ram[addr_reg];
```
**Simple (pseudo) dual-port RAM** — independent read/write addresses, simultaneous R/W:
```verilog
always @(posedge clk) begin
  if (wr) ram[write_addr] <= data;
  if (rd) q <= ram[read_addr];
end
```
**True dual-port RAM**: two independent ports A/B, each read or write.
**Single-port ROM**: small → `case(addr)` with `default`; large → Block Memory Generator IP + `.coe` file:
```verilog
always @(posedge clk) case(addr)
  4'd0: q <= 8'd15; 4'd1: q <= 8'd24; /* ... */ 4'd15: q <= 8'd67;
  default: q <= 8'd0;
endcase
```

### 3.5 Finite state machines (FSM)
**Mealy (1-process)** — output depends on state AND input; one clocked `always` with `case(state)`:
```verilog
parameter Idle=0, Start=1, Run=2, Stop=3;
always @(posedge clk or negedge rst) begin
  if (!rst) begin state<=Idle; delay_cnt<=0; q<=0; end
  else case(state)
    Idle:  if (shift_start) state <= Start;
    Start: if (delay_cnt==99) begin delay_cnt<=0; state<=Run; end
           else delay_cnt <= delay_cnt + 1;
    Run:   if (shift_stop) state <= Stop;
           else q <= {q[6:0], d};
    Stop:  begin q <= 0; state <= Idle; end
  endcase
end
```
**Moore (3-process)** — output depends only on state; cleaner for many states. Three `always` blocks:
① clocked state register `current_state <= next_state`; ② combinational `always @(*)` next-state
`case(current_state)`; ③ clocked output logic keyed on `current_state`.

### 3.6 Testbench skeleton
```verilog
`timescale 1 ns / 1 ns
module top_tb;
  reg a, b, clk; wire c;
  initial begin a=0; b=0; clk=0; forever begin #({$random}%100) a=~a; #({$random}%100) b=~b; end end
  always #10 clk = ~clk;
  top t0(.a(a), .b(b), .c(c), .clk(clk));
endmodule
```
Simulation needs a testbench driving clk/reset — without one, waveforms are flat lines. For long counters,
shrink the terminal count for simulation (best: `parameter MAX` overridden in the TB instantiation,
`led #(.MAX(249)) uut (...)` — see Ch. 4).

---

## Chapters 4–16 — PL Experiments (summary table)

Full walkthroughs in the PDF chapters listed. All use the recurring Vivado flow (Appendix); part
`xczu2cg-sfvc784-1-e`; ILA online debug (IP or `(* MARK_DEBUG = "true" *)` + Set Up Debug) needs a JTAG cable.

| PDF Ch. | Experiment (project) | Key concepts / gotchas |
|---------|----------------------|------------------------|
| 4 | LED blink (`led`) | The full Vivado flow template: RTL → XDC pins (Elaborated Design → I/O Ports; PS MIO pins are NOT constrained in XDC) → Constraints Wizard `create_clock` 25 MHz/40 ns → sim → bitstream → JTAG program. 1 s counter = 24_999_999 @ 25 MHz; LEDs BANK25 active-low, reset = PL key active-low. PL-only design cannot flash QSPI without the PS. |
| 5 | PLL (`pll_test`) | Clocking Wizard; CMT = MMCM (synthesis + deskew + phase) + PLL (synthesis only), see ug572. **25 MHz PL clock is on an HDGC pin (BANK44) → must go through BUFG before MMCM/PLL.** PLL reset is **active-high** (invert `rst_n`). Outputs 200/100/50/25 MHz; wizard approximates non-exact frequencies. |
| 6 | RAM (`ram_test`) | Block Memory Generator → **Simple Dual Port RAM** (write port A, read port B), 16-bit × 512. **Uncheck Primitives Output Register** → read data lags address 1 cycle (2 if checked). Test: write 1..512 once, free-running read; `&w_addr` detects all-ones = write done. |
| 7 | ROM (`rom_test`) | FPGA is SRAM-based — "ROM" = BRAM preloaded at config. `.coe` format: `memory_initialization_radix=16;` + `memory_initialization_vector=` comma list ending `;`. Single Port ROM IP, 8-bit × 32; read latency 1 cycle. |
| 8 | FIFO (`fifo_test`) | FIFO Generator → **Independent Clocks Block RAM** (async: wr 100 MHz / rd 75 MHz), 16-bit × 512, data counts on. Standard mode: `dout` valid 1 cycle after `rd_en` (FWFT: same cycle). **Safety circuit: wait 60 slowest-clock cycles after reset** (~80 on write side); release reset from PLL `locked`. `full`/`empty` gate the write/read FSMs. |
| 9 | Keys (`key_test`) | Buttons pressed = low. **2-FF synchronizer** per input (metastability fix): `led_r <= key; led_r1 <= led_r; assign led = led_r1;` — RTL Analysis shows the two D-FF stages. |
| 10 | PWM (`pwm_led`) | Parameterized `ax_pwm #(N)`: counter `+= period` each clock; `pwm_out = (period_cnt >= duty)`. **period = f_pwm·2^N/f_clk; duty% = duty/2^N.** FSM ramps duty up/down (100 µs steps) → breathing LED @ 200 Hz; LED = `~pwm_out`. Reused for fan/motor control. |
| 11 | RS232 UART (`rs232_test`) | AN3485 module (MAX3232) on J11. Frame: start(low) + 7–8 data LSB-first + optional parity + stop(high); idle high. Parameterized `uart_rx`/`uart_tx` FSMs (`CLK_FRE`, `BAUD_RATE`): RX detects falling edge, **samples at bit midpoint**, waits half a bit in STOP; VALID/READY handshake both ways. Top sends "HELLO ALINX\r\n" 1/s + echoes RX; 115200 8N1. |
| 12 | RS422 (`rs422_test`) | Differential full-duplex, 4 wires (TX Y/Z, RX A/B), MAX3490, ≤500 kbps. FPGA side identical to RS232 (TXD/RXD) → instantiate two UART channels. |
| 13 | RS485 (`rs485_test`) | Differential **half-duplex** A/B, MAX3485 + **DE** direction enable (1 = drive, 0 = receive). Frame `0x55 + len + data`; FSM: RCV_HEAD → RCV_COUNT → RCV_DATA (into 256-deep FIFO) → flip DE → WAIT 1 ms (bus settle) → SEND echo. Test: `55 03 01 02 03` → echoes `01 02 03`. |
| 14 | HDMI out (`hdmi_out_test`) | **No PL HDMI on board** — AN9134 module (SiL9134 TMDS encoder) on J15, configured via **I2C** (`i2c_config.v` + `lut_si9134.v` register table). `color_bar.v` = 8-color bars 1920×1080@60 (RGB + HS/VS/DE); Clocking Wizard → 100 MHz + **148.5 MHz** pixel clock. Real designs prefer PS-side I2C config. |
| 15 | HDMI chars (`hdmi_char`) | Font → `.coe` via the "FPGA 字模提取" tool; Single Port ROM, **1 bit/pixel, 8 pixels per byte** (ROM addr = pixel `[15:3]`). `osd_display.v` (`timing_gen_xy` + `osd_rom`) overlays a region (pos_x/pos_y) on the color bars; bit 1 = foreground. Use a monitor, not a laptop HDMI (output-only). |
| 16 | 7" LCD (`lcd7-test`) | AN970 800×480 capacitive-touch TFT on J15; direct RGB, **no I2C config**. Edit `video_define.v` timing macros; PLL → **33 MHz** pixel clock; `ax_pwm` (200 Hz, 30%) drives backlight. Character-display variant included. |

---

## Appendix — Skills & the Recurring PL Tool Flow

**Skills**: software side — C/C++, OS concepts, Tcl, English docs; logic side — digital circuits, C,
computer architecture. **Tools**: Vivado (RTL, constraints, synthesis/implementation, simulation, bitstream;
replaces ISE) + Vitis/SDK (BSP, drivers, C app debug, FSBL; Vitis bundled from 2020.1).

The loop every experiment follows:
```
New Project (RTL, Verilog, xczu2cg-sfvc784-1-e)
  → Add design source (.v) + simulation source (_tb.v)
  → (optional) IP from IP Catalog
  → Elaborated Design → I/O Ports → pin + IOSTANDARD → save .xdc
  → Run Synthesis → Constraints Wizard (create_clock) → save .xdc
  → Run Behavioral Simulation
  → Generate Bitstream
  → Hardware Manager → Auto Connect → Program Device (JTAG boot mode)
  → (optional, needs JTAG cable) ILA debug: ILA IP or MARK_DEBUG + Set Up Debug
```
Master it on the LED example (Ch. 4); the rest is different RTL + different IP.

---

*Condensed 2026-12-04 from the translation of ALINX FPGA Tutorial V1.03 (Course 1); full text in the PDF linked above.*