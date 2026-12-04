# 04 — Toolchain and Design Flow

> From HDL source to running hardware: the complete FPGA development flow, tools, and what happens inside each step.

**Contents:** [1 Complete Flow](#1-the-complete-design-flow) · [2 Vivado](#2-vivado-xilinxamd) · [3 Open-Source Tools](#3-open-source-tools) · [4 Synthesis](#4-synthesis-deep-dive) · [5 Place & Route](#5-implementation-place-and-route) · [6 XDC Constraints](#6-timing-constraints-xdc) · [7 Bitstream & Programming](#7-bitstream-generation-and-programming) · [8 ILA Debug](#8-in-circuit-debugging-with-ila) · [9 Project Structure](#9-project-structure-and-build-automation) · [10 Compile Times](#10-compile-time-reality-check)

## 1. The Complete Design Flow
```
RTL / HLS C++
   → SYNTHESIS        RTL → gate-level netlist (.dcp); syntax/latch checks
   → OPT / OPTDESIGN  logic optimization, retiming
   → PLACE            assign netlist cells to physical FPGA sites
   → ROUTE            connect placed cells through the routing fabric
   → TIMING (STA)     all paths must have positive slack
        PASS → BITSTREAM (.bit for JTAG / .bin for flash) → FPGA hardware
        FAIL → adjust RTL / constraints / implementation strategy
```
Total flow time: ~15 minutes (small Artix-7 design) to 4+ hours (large Zynq UltraScale+).

### What each step produces — and what the views mean
Every Vivado stage produces a checkpoint (`.dcp`) and opens a different view. The **Flow Navigator** (left sidebar) is the main menu — click top-to-bottom; each button runs a stage and opens a view:

| # | Flow Navigator button | What it runs | What you see / what it tells you |
|---|------------------------|--------------|----------------------------------|
| 1 | **Simulation** | Behavioral sim of RTL vs testbench; no synthesis, no timing | **Waveform (XSim)** — "does my logic produce the right outputs?" |
| 2 | **RTL Analysis** (Open Elaborated Design / Linter) | Parses Verilog, resolves parameters, builds hierarchy, lint checks; no technology mapping yet | **RTL Schematic** + I/O Ports + Messages — "did Vivado understand my code?" Cheapest place to catch latches, undriven/multi-driven nets |
| 3 | **Synthesis** | Maps RTL to FPGA primitives (LUT/FF/BRAM/DSP48); constant folding, dead-code elimination, retiming | **Gate-level Schematic**, Utilization report, **Device view** (I/O pins placed, logic not yet) — "what circuit was built?" e.g. 32 `FDRE` = correct 32-bit counter; a `LATCH` = incomplete combinational `always` |
| 4 | **Implementation** | **Place** (cells → physical sites), **Route** (connect them), then **STA** | **Device view** (placed + routed floorplan), **Timing Summary** (WNS/TNS/critical paths), final Utilization — "where on the die, and will it run at my target clock?" WNS ≥ 0 = met; WNS < 0 = fix RTL/constraints/strategy |
| 5 | **Generate Bitstream** | Converts placed-and-routed design to `.bit` (JTAG) / `.bin` (flash) | A file — success means the design is physically realizable on this chip |
| 6 | **Hardware Manager** | Open Target → Auto Connect → Program Device via JTAG; optional ILA attach | **ILA Dashboard** — live hardware waveforms; "is it actually working?" Trigger on `tvalid`/`tuser` etc. |

The top-of-window dropdown tells you which view is active: RTL Schematic (after step 2), gate-level Schematic / Device with I/O only (after 3), Device placed+routed / Timing Summary (after 4), Waveform (1), ILA Dashboard (6).

### Typical order (and when to skip)

| Goal | Run these | Skip |
|------|-----------|------|
| **Verify logic only** (no hardware) | 1. Simulation | Everything else |
| **Check Verilog compiles + lint** | 2. RTL Analysis | Synthesis onward |
| **Check it fits on the chip** | 2 → 3. Synthesis | Implementation, Bitstream |
| **Check timing meets target** | 2 → 3 → 4. Implementation | Bitstream, Hardware Manager |
| **Run on real hardware** | 2 → 3 → 4 → 5 → 6 | None |
| **Debug on hardware** | All + add ILA before synthesis (optional — needs JTAG cable) | None |

Without a JTAG cable, Simulation still verifies logic; on Zynq, an SD-card BOOT.bin loads the bitstream at power-up without JTAG (§7).

> **ASIC note:** RTL/gate-level schematics and Timing Summary have direct ASIC equivalents (netlist, STA). The Device view does not — ASIC has no fixed floorplan; you design it yourself.

## 2. Vivado (Xilinx/AMD)
Primary tool for all Xilinx/AMD 7-series and later devices. Install from xilinx.com (Vivado ML Standard free / ML Enterprise paid; ~40–80 GB; Linux preferred, Windows supported).

| Edition | Cost | Device coverage |
|---------|------|------------------|
| **Vivado ML Standard** | Free | Artix-7, partial Zynq-7000 (up to Z7-010) |
| **Vivado ML Enterprise** | Paid | All devices including UltraScale+ |
| **Vitis Unified** | Free | Adds HLS + AI Engine support |

**GUI workflow (learning)**: Create Project → Add Sources/Constraints → Synthesis → Implementation → Bitstream → Hardware Manager → Program.

**Tcl batch (production)** — everything the GUI does generates Tcl; this project's block design is generated by a Tcl script:
```bash
vivado -mode batch -source build.tcl
```
```tcl
create_project my_proj ./my_proj -part xc7z020clg400-1
add_files -fileset sources_1 [glob ./src/rtl/**/*.sv]
add_files -fileset constrs_1 ./constraints/top.xdc
set_property top top_module [current_fileset]
launch_runs synth_1 -jobs 8
wait_on_run synth_1
launch_runs impl_1 -to_step write_bitstream -jobs 8
wait_on_run impl_1
```
**IP Integrator (Block Design)**: assemble designs from IP cores graphically (or via Tcl). Essential for Zynq: configure the ARM PS, AXI interconnect, DMA, etc.
```
Zynq PS (ARM+DDR) ◄─AXI─► AXI DMA ◄─AXI4-Stream─► your custom image filter
```

### Key reports to read

| Report | Location | What to look for |
|--------|----------|-----------------|
| Synthesis Report | `synth_1/runme.log` | Latch, undriven-signal warnings |
| Utilization | Implementation → Reports | Resource % used |
| Timing Summary | Implementation → Reports | WNS must be ≥ 0 |
| Clock Interaction | Timing → Clock Interaction | CDC paths between domains |
| DRC | Implementation → Reports | Physical design rule violations |

## 3. Open-Source Tools
For learning/experimentation — not a substitute for Vivado on real Xilinx hardware:

| Tool | Role | Supports |
|------|------|---------|
| **Yosys** | Synthesis | Most Verilog, some SV; iCE40, ECP5, Xilinx (via nextpnr) |
| **nextpnr** | Place & Route | iCE40, ECP5, Nexus, Xilinx (experimental) |
| **iverilog** | Simulation | Verilog-2005 |
| **Verilator** | Fast simulation (C++) | Synthesizable Verilog/SV |
| **GTKWave** | Waveform viewer | .vcd, .fst |
| **F4PGA (ex-SymbiFlow)** | Full flow | Xilinx 7-series (limited) |

iCE40 (Lattice) + nextpnr is the most mature open-source combination — fine for learning, too small/few DSPs for real vision work.

## 4. Synthesis Deep Dive
Synthesis converts HDL into a **technology-specific netlist**: (1) parse to AST, (2) elaborate parameters/generate/hierarchy, (3) RTL optimization (constant folding, dead code, Boolean), (4) technology mapping to primitives (LUT6, FDRE, DSP48…), (5) inference of BRAM/DSP/shift registers from coding patterns.

### Warnings to never ignore

| Warning | Meaning | Fix |
|---------|---------|-----|
| `Latch inferred` | Combinational `always` doesn't cover all conditions | Add `default`/`else` |
| `Net is unconnected` | Signal never driven or used | Remove or connect |
| `Timing constraint not found` | A clock isn't constrained | XDC `create_clock` for every clock |
| `DSP not inferred` | Multiply mapped to LUTs, not DSP | Check widths and coding style |
| `Shift register inferred` | FF chain became SRL32 | Usually intentional (fine) |

### BRAM inference
```verilog
reg [7:0] mem [0:255];
always @(posedge clk) begin
    if (we) mem[addr] <= data_in;  // write port
    data_out <= mem[addr];         // REGISTERED read → BRAM
end
```
Unregistered read (`assign data_out = mem[addr]`) may become distributed LUTRAM instead.

### DSP inference
```verilog
wire signed [15:0] a, b;
reg  signed [31:0] result;
always @(posedge clk) result <= a * b;  // 16×16 → one DSP48E1
```
Too-wide operands (e.g., 25×20 → 45 bits) need multiple DSPs and careful coding to infer them.

## 5. Implementation: Place and Route
- **Place**: assign each cell to a physical site (LUT → CLB slice, BRAM → BRAM tile, DSP → DSP48 site, I/O → bank/pin), minimizing wire length between connected cells.
- **Route**: program the routing fabric to connect placed cells — the most time-consuming step for large designs.
- **Timing-driven**: constraints guide P&R; timing-critical endpoints get placed physically close.

Strategies to try when timing fails:

| Strategy | Use when |
|----------|---------|
| `Default` | First try |
| `Performance_ExplorePostRoutePhysOpt` | Timing close but not meeting |
| `Area_Explore` | Running out of resources |
| `Flow_AlternateRoutability` | Routing congestion |

## 6. Timing Constraints (XDC)
**Constraints are mandatory** — without them the tool doesn't know your target frequency and won't optimize properly.
```tcl
# 1. A clock constraint for EVERY clock (check the board schematic)
create_clock -period 10.000 -name clk_sys [get_ports clk]   ;# 100 MHz
# Zynq: PS-generated PL clocks are constrained automatically by the BD;
# external pixel clocks need their own, e.g. 74.25 MHz:
create_clock -period 13.468 -name clk_pixel [get_ports hdmi_clk_p]
# 2. I/O timing (recommended)
set_input_delay  -clock clk_sys 2.0 [get_ports data_in]
set_output_delay -clock clk_sys 2.0 [get_ports data_out]
# 3. False paths — only for genuinely asynchronous control;
#    real CDC data needs async FIFOs, not false paths
set_false_path -from [get_clocks clk_sys] -to [get_clocks clk_pixel]
# 4. Pin locations / I/O standards (from board schematic)
set_property PACKAGE_PIN H16 [get_ports clk]
set_property IOSTANDARD LVCMOS33 [get_ports clk]
```
Check the **Clock Interaction report** after timing: green = safe, yellow = warning, red = unsafe CDC (logic crossing domains without synchronization).

> Full treatment of STA, generated clocks, CDC constraints, multi-cycle paths, and timing closure: [09 — Timing Constraints (XDC) Deep Dive](../hardware/09_TIMING_CONSTRAINTS.md).

## 7. Bitstream Generation and Programming
`Flow → Generate Bitstream` (Tcl: `write_bitstream`) → `.bit` (JTAG) or `.bin` (flash).

**JTAG** (volatile, lost on power cycle): Hardware Manager → Open Target → Auto Connect → Program Device → select `.bit`. Takes ~1–10 s.

**Zynq SoC boot flow (this project's flow)** — PS + PL designs ship as a boot image, not a bare `.bit`:
1. Generate the bitstream from the Tcl-created block design.
2. Export hardware: **XSA including the bitstream** (`write_hw_platform -fixed -include_bit -file design.xsa`).
3. In Vitis, update the platform from the new XSA and rebuild the bare-metal app.
4. Package **BOOT.bin** with bootgen: FSBL + bitstream + app ELF.
5. Copy BOOT.bin to the SD card (or QSPI flash); the Zynq boot ROM loads it at power-up — no JTAG needed.

Any PL change repeats steps 1–4; an app-only change repeats 3–4.

## 8. In-Circuit Debugging with ILA
The **Integrated Logic Analyzer** embeds a logic analyzer in your design: probed signals fan out to an ILA core that stores samples in BRAM; Hardware Manager reads them via JTAG and displays waveforms. Optional — requires a JTAG cable.
```tcl
# Mark signals in RTL; synthesis auto-inserts ILA cores:
(* mark_debug = "true" *) wire [7:0] pixel_data;
(* mark_debug = "true" *) wire       pixel_valid;
```
Limits: consumes BRAM; captures ~1024–8192 samples (triggered snapshots, not continuous); trigger on any signal condition. Excellent for video debug: sync signals, control state, short pixel bursts.

## 9. Project Structure and Build Automation
```
fpga-vision-project/
├── src/{rtl,hls,ip}/        ← RTL, HLS C++, vendor IP (.xci)
├── sim/{tb,scripts}/        ← testbenches, simulation automation
├── constraints/             ← timing.xdc, pins.xdc
├── scripts/                 ← build.tcl, program.tcl, hls_build.tcl
├── sw/                      ← ARM/host-side software
├── docs/wiki/               ← this wiki
└── Makefile                 ← top-level build automation
```
A Makefile wraps the batch tools so each target is one command:
```makefile
VIVADO = vivado -mode batch -nojournal -nolog
synth:     ; $(VIVADO) -source scripts/build.tcl -tclargs synth
bitstream: ; $(VIVADO) -source scripts/build.tcl -tclargs bitstream
program:   ; $(VIVADO) -source scripts/program.tcl
sim:       ; iverilog -g2012 -o sim/out sim/tb/tb_top.v src/rtl/**/*.sv && vvp sim/out
```

## 10. Compile Time Reality Check

| Design size | Synthesis | Implementation | Total |
|-------------|-----------|----------------|-------|
| Small (< 10% utilization) | 1–3 min | 3–8 min | 5–15 min |
| Medium (10–50%) | 3–8 min | 8–20 min | 15–30 min |
| Large (50–80%) | 8–20 min | 20–60 min | 30–90 min |
| Very large (> 80%) | 15–30 min | 60–240 min | 90–300 min |

Implications: simulation is free (seconds–minutes) — use it heavily before hardware runs; expect 2–4 compile+reprogram cycles per hardware bug; keep designs modular and use out-of-context (OOC) synthesis for reusable IP; **never wait for a full compile to find a syntax error** — synthesize early and read the reports.

**Next**: [05 — Memory and Interfaces](./05_MEMORY_AND_INTERFACES.md)
