# 09 — Timing Constraints (XDC) Deep Dive

> Constraints are the contract that defines "correct" for Vivado — without
> them the tool has no optimization target and the design can silently
> compute wrong answers.
> Project: ALINX AXU2CGB (`xczu2cg-sfvc784-1-e`), BD from
> `create_videotestgen_v2.tcl`; pins in
> [`mipi1.xdc`](../../vivado/src/constraints/mipi1.xdc); design truth in
> [ARCHITECTURE.md](../../vivado/videotestgen_2/ARCHITECTURE.md).

## 1. How Static Timing Analysis Works

STA checks **every** FF-to-FF combinational path without running the circuit,
modeling clock propagation, logic (LUT/carry) and routing delay, and the
capture FF's setup/hold requirements:

```
Launch FF ──► [LUTs + routing] ──► Capture FF
|←──────────── one clock period ────────────→|
```

Data must reach the capture FF's D input before the next edge, with setup
margin. Millions of paths are checked — that is what makes it *static*.

## 2. Setup and Hold

- **Setup (Tsu)** — data stable *before* the edge. **Slack = required −
  arrival**; positive = met, negative = VIOLATED (circuit can malfunction).
- **Hold (Th)** — data stable *after* the edge. **Not fixable by lowering
  frequency** (routing-dependent, not period). Vivado normally inserts delay
  buffers during routing to fix hold.

Timing budget:

```
Tperiod ≥ Tco + Tlogic + Trouting + Tsu - Tskew
  Tco      FF clock-to-output (~0.1–0.4 ns, order of magnitude)
  Tlogic   sum of LUT-level delays (~0.3 ns per level)
  Trouting wire delay (0.1–3+ ns, distance-dependent)
  Tsu      capture FF setup time
  Tskew    clock skew between launch and capture (can help or hurt)
Fmax = 1 / Tperiod_min
```

## 3. Clock Constraints

**Every clock needs a constraint** — without `create_clock` the tool cannot
compute slack for that domain. One constraint per physical clock pin, at the
**port** (never an internal net):

```tcl
create_clock -period <period_ns> -name <name> [get_ports <pin>]
create_clock -period 10.000 -name clk_sys [get_ports clk_sys]  ;# 100 MHz pin
```

**This project has no external clock port:** `pl_clk0` (100 MHz) comes from
the PS; Vivado auto-constrains PS clocks and the BD clock tree.

Optional jitter margin: `set_clock_uncertainty 0.200 [all_clocks]`
(setup/hold separately: `-setup 0.150` / `-hold 0.050`).

## 4. Generated Clocks (MMCM / PLL)

Vivado **auto-creates generated-clock constraints** for Clocking Wizard
(`clk_wiz`) / MMCM outputs. Manual declaration is only needed for custom
clock logic:

```tcl
create_generated_clock -name clk_100 \
    -source [get_pins mmcm_inst/CLKIN1] \
    -multiply_by 4 -divide_by 5 \
    [get_pins mmcm_inst/CLKOUT0]        ;# 125 MHz × 4/5 = 100 MHz
```

Project clock tree (all auto-constrained):

| Clock | Source | Frequency | Consumers |
|-------|--------|-----------|-----------|
| `pl_clk0` | PS CRL_APB `PL0_REF_CTRL` | 100 MHz | HPM0/HP0 AXI, interconnects, CSI lite+video, demosaic, subset conv, FIFO, frmbuf, clk_wiz input |
| `clk_wiz_0/clk_out1` | MMCM ← pl_clk0 | 200 MHz | CSI D-PHY (`dphy_clk_200M`) |
| `clk_wiz_0/clk_out2` | MMCM ← pl_clk0 | 24 MHz | `cam1_clk` → OV5647 XCLK (pin AG13) |

The Tcl sets the clk_wiz input from the **measured** `pl_clk0` `FREQ_HZ`, not
the nominal 100 — the PS cannot hit round numbers exactly. Verify after
synthesis with `report_clocks`: every expected clock must appear; a missing
clock needs a constraint, an unexpected one may be an async signal used as a
clock (design error).

## 5. Input / Output Delay Constraints

These tell Vivado when external data arrives and when outputs must be valid.
`-max` is used for setup analysis, `-min` for hold.

```tcl
# External data arrives 2–5 ns after the reference clock edge
set_input_delay  -clock pclk -max 5.0 [get_ports cam_data[*]]
set_input_delay  -clock pclk -min 2.0 [get_ports cam_data[*]]
# Downstream device needs data 0.5–2 ns before its clock edge
set_output_delay -clock clk_sys -max 2.0 [get_ports data_out[*]]
set_output_delay -clock clk_sys -min 0.5 [get_ports data_out[*]]
```

What actually needs I/O constraints in this project:

| Signal | Needs constraint? | Why |
|--------|------------------|-----|
| MIPI D-PHY clock/data lanes | Handled by CSI IP | IP generates its own SelectIO constraints; XDC sets only `PACKAGE_PIN` |
| SCCB (`cam1_i2c_scl/sda_io`) | No PL timing | PS I2C0 via EMIO; open-drain — needs `PULLUP`, not delay constraints |
| `cam1_clk` (24 MHz to sensor) | Pin constraint only | Forwarded clock output; no PL capture FF |
| PS AXI boundary (HPM0/HP0) | Auto-constrained | Vivado generates these from the BD |
| Buttons / LEDs | Optional → `false_path` | Async human input / non-critical outputs |

```tcl
set_false_path -from [get_ports btn[*]]
set_false_path -to   [get_ports led[*]]
```

## 6. Clock Domain Crossing Constraints

CDC is the most common source of **silent bugs**. Three legitimate scenarios
(proper CDC hardware — async FIFO / 2-FF synchronizer — is still required):

**A — Asynchronous clocks (different sources, no phase relationship):**

```tcl
set_clock_groups -asynchronous \
    -group [get_clocks clk_proc] \
    -group [get_clocks clk_pixel]
```

**B — Related clocks, one specific crossing excluded** (an async FIFO
handles it). Be specific — blanket false paths hide real problems:

```tcl
set_false_path -from [get_clocks clk_a] -to [get_clocks clk_b]
```

**C — Slow single-bit control through a 2-FF synchronizer.**
`-datapath_only` disables clock-skew analysis, correct for CDC paths:

```tcl
set_max_delay -datapath_only 2 \
    -from [get_cells slow_enable_reg] \
    -to   [get_cells sync_stage1_reg]
```

Check after implementation: `report_cdc -file cdc_report.txt`.
Unsafe = raw crossing without synchronization → fix immediately. Safe =
recognized structure (2-FF sync, FIFO grey-code pointers) → verify the RTL
actually matches.

**This project:** the whole visible PL pipeline runs in the single `pl_clk0`
domain (CSI `lite_aclk` = `video_aclk` = `pl_clk0`). The 200 MHz D-PHY domain
and its crossings are internal to the CSI IP; DPDMA/DisplayPort are PS-side.
No user CDC constraints are needed in this BD — still run `report_cdc`.

## 7. Multi-Cycle Paths

Only legitimate when enable/valid logic guarantees the destination samples
on a known later cycle (e.g. an 8-cycle divider latched on cycle 8):

```tcl
set_multicycle_path 8 -setup \
    -from [get_cells divider_result_reg[*]] \
    -to   [get_cells output_latch_reg[*]]
set_multicycle_path 7 -hold \
    -from [get_cells divider_result_reg[*]] \
    -to   [get_cells output_latch_reg[*]]    ;# hold = setup − 1, always pair
```

**Warning:** if data actually arrives on cycle 1 but you declared 8, the tool
stops optimizing the path and you get functional errors.

## 8. Reading Timing Reports

The Timing Summary numbers that matter:

```
WNS  (Worst Negative Slack)  = -0.312 ns  ← NEGATIVE = setup FAIL
TNS  (Total Negative Slack)  = -15.420 ns ← sum of all failing slacks
WHS  (Worst Hold Slack)      =  0.082 ns  ← positive = hold OK
THS  (Total Hold Slack)      =  0.000 ns
WPWS (Worst Pulse Width)     =  4.500 ns  ← clock pulse-width check
```

- **WNS < 0**: setup fail — circuit will malfunction. **TNS** = severity
  (−0.1 ns marginal vs −100 ns catastrophic). **WHS < 0**: hold violation,
  usually auto-fixed during routing.

Worst-path report (abbreviated):

```
Slack:            -0.312 ns  (required − arrival)
Source:           pixel_pipeline/filter/sum_reg[7]/C      (clk_proc)
Destination:      pixel_pipeline/output/data_reg[7]/D     (clk_proc)
Data Path Delay:   9.871 ns
  Logic:           4.230 ns  (5 LUT levels)
  Routing:         5.641 ns  ← 57% of the delay
Data required:    10.059 ns  (period − setup − uncertainty)
```

| Routing % of path | Meaning | Fix |
|-------------------|---------|-----|
| > 60% | Logic spread far across the chip | Pipeline registers; Pblock placement |
| 40–60% | Balanced | Try `Performance_ExplorePostRoutePhysOpt` strategy |
| < 40% | Logic depth is the bottleneck | Fewer LUT levels; rebalance adder trees |

## 9. Timing Closure Workflow

```
1. Implement → check Timing Summary
2. WNS < 0 → open the failing path; is delay logic- or routing-dominated?
3. Apply the matching fix below → re-implement → re-check
4. Repeat until WNS ≥ 0
```

**Level 1 — constraints and strategy (try first):**

```tcl
report_clocks                          ;# every domain constrained?
report_timing_summary -warn_on_violation
set_property strategy Performance_ExplorePostRoutePhysOpt [get_runs impl_1]
launch_runs impl_1 -to_step write_bitstream
```

**Level 2 — RTL pipelining** (most reliable fix; split the failing path):

```verilog
// BEFORE: one long cycle
always @(posedge clk)
    result <= (a*b) + (c*d) + (e*f) + accumulator;
// AFTER: two stages (+1 cycle latency, throughput unchanged)
always @(posedge clk) partial <= (a*b) + (c*d);
always @(posedge clk) result  <= partial + (e*f) + accumulator;
```

Pipeline `valid`/TLAST/TUSER through the same number of extra stages.

**Level 3 — floorplanning** (force heavily-connected modules close together):

```tcl
create_pblock pblock_filter
add_cells_to_pblock [get_pblocks pblock_filter] \
    [get_cells pixel_pipeline/filter/*]
resize_pblock [get_pblocks pblock_filter] -add {SLICE_X0Y0:SLICE_X49Y99}
```

**Level 4 — lower the clock target** (last resort): WNS = −0.5 ns at a 10 ns
period → achievable period 10.5 ns ≈ 95 MHz.

Pixel-rate floor: 1080p60 = 148.5 MHz; 1 px/clk needs ≥ 148.5 MHz fabric
clock, 2 px/clk ≥ 74.25 MHz. This project runs **4 px/clk**, so 100 MHz
`pl_clk0` comfortably covers 640×480 @ ~30 fps.

## 10. MIPI / SelectIO Constraints (This Project)

From [`mipi1.xdc`](../../vivado/src/constraints/mipi1.xdc) (J23 / MIPI1,
OV5647). The CSI-2 Rx uses **SelectIO D-PHY** (no GT transceivers):

- **D-PHY pairs on HP bank 64 (1.2 V):** the CSI IP auto-generates their
  IOSTANDARD (LVDS) — **do NOT set IOSTANDARD manually** for `mipi_phy_if_*`;
  only `PACKAGE_PIN` is needed.
- **Control signals on bank 24 (3.3 V): LVCMOS33**, set in the XDC.
- **SCCB is open-drain** → `PULLTYPE PULLUP` on SCL/SDA/GPIO. The module may
  have on-board 1.5 kΩ pull-ups; the FPGA weak pull-up is a harmless backup.
- `cam1_clk` = **24 MHz** from `clk_wiz_0/clk_out2`; the OV5647 needs XCLK
  before it responds on SCCB.

| Port | PACKAGE_PIN | Bank | IOSTANDARD |
|------|-------------|------|------------|
| `mipi_phy_if_clk_p` / `_n` | AC9 / AD9 | 64 (HP) | IP-managed (LVDS) |
| `mipi_phy_if_data_p[0]` / `_n[0]` | AE9 / AE8 | 64 (HP) | IP-managed (LVDS) |
| `mipi_phy_if_data_p[1]` / `_n[1]` | AB8 / AC8 | 64 (HP) | IP-managed (LVDS) |
| `cam1_gpio[0]` | AH14 | 24 | LVCMOS33 + PULLUP |
| `cam1_i2c_scl_io` | AH13 | 24 | LVCMOS33 + PULLUP |
| `cam1_i2c_sda_io` | AE13 | 24 | LVCMOS33 + PULLUP |
| `cam1_clk` | AG13 | 24 | LVCMOS33 |

```tcl
# D-PHY: pins only — the IP manages IOSTANDARD
set_property PACKAGE_PIN AC9 [get_ports mipi_phy_if_clk_p]
set_property PACKAGE_PIN AD9 [get_ports mipi_phy_if_clk_n]
# SCCB control: voltage standard + pull-ups
set_property IOSTANDARD LVCMOS33 [get_ports cam1_i2c_scl_io]
set_property PULLTYPE PULLUP   [get_ports cam1_i2c_scl_io]
```

## 11. Common Mistakes

| Mistake | Why it fails | Fix |
|---------|--------------|-----|
| Unconstrained clock | Domain missing from `report_clocks`; no slack computed | `create_clock` on the port |
| `set_false_path` on a real data bus | Hides an unsynchronized CDC bug from the tool | Async FIFO in RTL + `set_clock_groups -asynchronous` |
| Multicycle setup without hold | Hold still checked single-cycle → violations | Pair with `set_multicycle_path N-1 -hold` |
| Data signal used as clock (`posedge pixel_valid`) | Unpredictable skew, no proper clock constraint | `posedge clk` + `if (pixel_valid)` enable |
| `create_clock` on `get_nets` | Clock entry point is the package pin | Constrain `get_ports` |
| Ignoring WHS < 0 | Hold fails regardless of frequency | Check false/multicycle exemptions; avoid `Area` strategy limiting buffer insertion |

## Local Reference: UG1085 Chapter Guide

[`ug1085-zynq-ultrascale-trm.pdf`](../../resources/ug1085-zynq-ultrascale-trm.pdf):

| Chapter | Title | Relevant to |
|---------|-------|-------------|
| Ch. 37 | Clock Generation and Distribution | MMCM/PLL configuration, generated clocks, clock gating |
| Ch. 38 | Low Power Domains | Clock domain isolation, power-aware clocking |
| Ch. 19 | PS-PL AXI Interfaces | AXI clock domains, HP/HPC/LPD port timing |
| Ch. 11 | Boot and Configuration | Boot clock requirements, configuration timing |

---

**Previous**: [04 — Toolchain and Design Flow](../fundamentals/04_TOOLCHAIN_AND_FLOW.md)
**Next**: [15 — Learning Path](../vision/15_LEARNING_PATH.md)