# =============================================================================
#  video_vdma.tcl (create_videotestgen_v3)  --  ALINX AXU2CGB-E (xczu2cg-sfvc784-1-e)
#  1080p + 10-bit variant (feature/ov5647-1080p-10bit), after gtaylormb's
#  ultra96v2_imx219_to_displayport recipe.
#
#  OV5647 1920x1080 -> CSI-2 (1px/clk RAW10) -> demosaic RGB10 1px/clk -> FIFO
#         -> VDMA S2MM (32-bit stream, 10-bit packed, 4 B/px) -> DDR
#         -> VDMA MM2S (32-bit stream, 1px/clk, GENLOCKED to S2MM)
#         -> axi4s_vid_out (axis 10 / native 12 -> 36-bit vid_data DIRECT)
#         + v_tc -> PS dp_live_video_in (RGB_10BPC) -> blender (LIVE) -> miniDP
#
#  No axis_subset_converter (10-bit kept end-to-end), no xlslice/xlconcat
#  (native width 12 builds the UG1085 36-bit word). DP link MSA stays 8 BPC.
#  DPDMA: PS hard IP, not in this BD, not programmed, unused.
#  Genlock: S2MM = master, MM2S = slave, 4 frame stores (triple-buffer+).
#  ILA on the pixel domain: vid_out locked/underflow/status + syncs.
# =============================================================================

set script_dir [file dirname [file normalize [info script]]]
set proj_dir "C:/fpga/videotestgen_v3_1080p10b"
set part     xczu2cg-sfvc784-1-e
set pl_mhz   100
set pix_mhz  148.500     ;# 1920x1080@60. Use 25.175 for 640x480@60 if you prefer.

proc find_ip {name} {
    set hits [get_ipdefs -filter "NAME == $name"]
    if {[llength $hits] == 0} { set hits [get_ipdefs -filter "NAME == $name" -all] }
    if {[llength $hits] == 0} { error "IP '$name' not found." }
    return [lindex $hits end]
}
# Version-tolerant property setter: warns instead of failing on renamed params.
proc set_if {cell prop val} {
    set c [get_bd_cells $cell]
    if {[lsearch -exact [list_property $c] $prop] >= 0} {
        set_property $prop $val $c
    } else { puts "WARN: $cell has no $prop -- set it in the GUI (wanted $val)" }
}
proc has_pin {p} { expr {[llength [get_bd_pins -quiet $p]] > 0} }

create_project videotestgen_v3_1080p10b $proj_dir -part $part -force
create_bd_design "vtg_bd"

# ---------------- Zynq PS (DP enabled, LIVE VIDEO interface enabled) ----------------
create_bd_cell -type ip -vlnv [find_ip zynq_ultra_ps_e] zynq_ultra_ps_e_0
set_property -dict [list \
    CONFIG.PSU__FPGA_PL0_ENABLE                  {1}   \
    CONFIG.PSU__CRL_APB__PL0_REF_CTRL__FREQMHZ   $pl_mhz \
    CONFIG.PSU__USE__M_AXI_GP0                   {1}   \
    CONFIG.PSU__USE__M_AXI_GP1                   {0}   \
    CONFIG.PSU__USE__M_AXI_GP2                   {0}   \
    CONFIG.PSU__MAXIGP0__DATA_WIDTH              {32}  \
    CONFIG.PSU__USE__S_AXI_GP2                   {1}   \
    CONFIG.PSU__SAXIGP2__DATA_WIDTH              {128} \
    CONFIG.PSU__USE__IRQ0                        {1}   \
    CONFIG.PSU__UART1__PERIPHERAL__ENABLE        {1}   \
    CONFIG.PSU__UART1__PERIPHERAL__IO            {MIO 24 .. 25} \
    CONFIG.PSU__I2C0__PERIPHERAL__ENABLE         {1}   \
    CONFIG.PSU__I2C0__PERIPHERAL__IO             {EMIO} \
    CONFIG.PSU__SD0__PERIPHERAL__ENABLE          {0}   \
    CONFIG.PSU__SD1__PERIPHERAL__ENABLE          {1}   \
    CONFIG.PSU__SD1__PERIPHERAL__IO              {MIO 46 .. 51} \
    CONFIG.PSU__SD1__GRP_CD__ENABLE              {1}   \
    CONFIG.PSU__SD1__GRP_CD__IO                  {MIO 45} \
    CONFIG.PSU__SD1__SLOT_TYPE                   {SD 2.0} \
    CONFIG.PSU__DDRC__ENABLE                     {1}   \
    CONFIG.PSU_BANK_0_IO_STANDARD                {LVCMOS18} \
    CONFIG.PSU_BANK_1_IO_STANDARD                {LVCMOS18} \
    CONFIG.PSU_BANK_2_IO_STANDARD                {LVCMOS18} \
    CONFIG.PSU_BANK_3_IO_STANDARD                {LVCMOS18} \
    CONFIG.PSU__CRF_APB__DP_AUDIO_REF_CTRL__SRCSEL  {RPLL} \
    CONFIG.PSU__CRF_APB__DP_STC_REF_CTRL__SRCSEL    {RPLL} \
    CONFIG.PSU__CRF_APB__TOPSW_MAIN_CTRL__SRCSEL    {APLL} \
    CONFIG.PSU__DISPLAYPORT__PERIPHERAL__ENABLE  {1}   \
    CONFIG.PSU__DPAUX__PERIPHERAL__IO            {MIO 27 .. 30} \
    CONFIG.PSU__DP__LANE_SEL                     {Dual Higher} \
    CONFIG.PSU__DP__REF_CLK_SEL                  {Ref Clk2} \
    CONFIG.PSU__DP__REF_CLK_FREQ                 {27}  \
    CONFIG.PSU__USE__VIDEO                       {1}   \
    CONFIG.PSU__CRF_APB__DP_VIDEO_REF_CTRL__SRCSEL  {VPLL} \
    CONFIG.PSU__CRF_APB__DP_VIDEO_REF_CTRL__FREQMHZ {148.5} \
] [get_bd_cells zynq_ultra_ps_e_0]
# NOTE: in LIVE mode the pixel clock comes from the PL (dp_video_in_clk);
#       DP_VIDEO_REF_CTRL above is kept only as the PS-side video clock.

# DDR preset applied ALONE (see v2 comment about deferred preset expansion)
set_property CONFIG.SUBPRESET1 {DDR4_MICRON_MT40A256M16GE_083E} [get_bd_cells zynq_ultra_ps_e_0]
# The DDR preset resets PL0_REF_CTRL back to its default, so re-assert 100 MHz
# here or clk_wiz_pix's MMCM won't lock at 148.5 (monitor shows No Signal).
set_property CONFIG.PSU__CRL_APB__PL0_REF_CTRL__FREQMHZ $pl_mhz [get_bd_cells zynq_ultra_ps_e_0]

# ---------------- Resets / clocks ----------------
create_bd_cell -type ip -vlnv [find_ip proc_sys_reset] rst_pl
connect_bd_net [get_bd_pins zynq_ultra_ps_e_0/pl_clk0]    [get_bd_pins rst_pl/slowest_sync_clk]
connect_bd_net [get_bd_pins zynq_ultra_ps_e_0/pl_resetn0] [get_bd_pins rst_pl/ext_reset_in]

set pl_clk0_mhz [format %.6f [expr {[get_property CONFIG.FREQ_HZ [get_bd_pins zynq_ultra_ps_e_0/pl_clk0]] / 1.0e6}]]
puts "INFO: pl_clk0 actual = $pl_clk0_mhz MHz"

# D-PHY 200 MHz + CAM 24 MHz (unchanged)
create_bd_cell -type ip -vlnv [find_ip clk_wiz] clk_wiz_0
set_property -dict [list \
    CONFIG.PRIM_SOURCE {Global_buffer} CONFIG.PRIM_IN_FREQ $pl_clk0_mhz \
    CONFIG.NUM_OUT_CLKS {2} \
    CONFIG.CLKOUT1_USED {true} CONFIG.CLKOUT1_REQUESTED_OUT_FREQ {200.000} \
    CONFIG.CLKOUT2_USED {true} CONFIG.CLKOUT2_REQUESTED_OUT_FREQ {24.000} \
    CONFIG.RESET_TYPE {ACTIVE_LOW} CONFIG.RESET_PORT {resetn} \
] [get_bd_cells clk_wiz_0]
connect_bd_net [get_bd_pins zynq_ultra_ps_e_0/pl_clk0]    [get_bd_pins clk_wiz_0/clk_in1]
connect_bd_net [get_bd_pins zynq_ultra_ps_e_0/pl_resetn0] [get_bd_pins clk_wiz_0/resetn]
connect_bd_net [get_bd_pins clk_wiz_0/locked]             [get_bd_pins rst_pl/dcm_locked]

# SEPARATE MMCM for the pixel clock: 200 / 24 / 148.5 cannot all come from one
# VCO (only CLKOUT0 has a fractional divider), so do not add it to clk_wiz_0.
create_bd_cell -type ip -vlnv [find_ip clk_wiz] clk_wiz_pix
set_property -dict [list \
    CONFIG.PRIM_SOURCE {Global_buffer} CONFIG.PRIM_IN_FREQ $pl_clk0_mhz \
    CONFIG.NUM_OUT_CLKS {1} \
    CONFIG.CLKOUT1_USED {true} CONFIG.CLKOUT1_REQUESTED_OUT_FREQ $pix_mhz \
    CONFIG.RESET_TYPE {ACTIVE_LOW} CONFIG.RESET_PORT {resetn} \
] [get_bd_cells clk_wiz_pix]
connect_bd_net [get_bd_pins zynq_ultra_ps_e_0/pl_clk0]    [get_bd_pins clk_wiz_pix/clk_in1]
connect_bd_net [get_bd_pins zynq_ultra_ps_e_0/pl_resetn0] [get_bd_pins clk_wiz_pix/resetn]

create_bd_cell -type ip -vlnv [find_ip proc_sys_reset] rst_pix
connect_bd_net [get_bd_pins clk_wiz_pix/clk_out1]   [get_bd_pins rst_pix/slowest_sync_clk]
connect_bd_net [get_bd_pins zynq_ultra_ps_e_0/pl_resetn0] [get_bd_pins rst_pix/ext_reset_in]
connect_bd_net [get_bd_pins clk_wiz_pix/locked]     [get_bd_pins rst_pix/dcm_locked]

create_bd_cell -type ip -vlnv [find_ip xlconstant] const_one
set_property -dict [list CONFIG.CONST_WIDTH {1} CONFIG.CONST_VAL {1}] [get_bd_cells const_one]

# ---------------- MIPI capture chain (1080p, 10-bit, 1 px/clk) ----------------
create_bd_cell -type ip -vlnv [find_ip mipi_csi2_rx_subsystem] mipi_csi2_rx_subsystem_0
set_property -dict [list \
    CONFIG.CMN_NUM_LANES {2} CONFIG.CMN_PXL_FORMAT {RAW10} \
    CONFIG.CMN_NUM_PIXELS {1} CONFIG.DPY_LINE_RATE {450} CONFIG.SupportLevel {1} \
] [get_bd_cells mipi_csi2_rx_subsystem_0]
create_bd_intf_port -mode Slave -vlnv xilinx.com:interface:mipi_phy_rtl:1.0 mipi_phy_if
connect_bd_intf_net [get_bd_intf_pins mipi_csi2_rx_subsystem_0/mipi_phy_if] [get_bd_intf_ports mipi_phy_if]
connect_bd_net [get_bd_pins clk_wiz_0/clk_out1]        [get_bd_pins mipi_csi2_rx_subsystem_0/dphy_clk_200M]
connect_bd_net [get_bd_pins zynq_ultra_ps_e_0/pl_clk0] [get_bd_pins mipi_csi2_rx_subsystem_0/lite_aclk]
connect_bd_net [get_bd_pins zynq_ultra_ps_e_0/pl_clk0] [get_bd_pins mipi_csi2_rx_subsystem_0/video_aclk]
connect_bd_net [get_bd_pins rst_pl/peripheral_aresetn] [get_bd_pins mipi_csi2_rx_subsystem_0/lite_aresetn]
connect_bd_net [get_bd_pins rst_pl/peripheral_aresetn] [get_bd_pins mipi_csi2_rx_subsystem_0/video_aresetn]

create_bd_intf_port -mode Master -vlnv xilinx.com:interface:iic_rtl:1.0 cam1_i2c
connect_bd_intf_net [get_bd_intf_pins zynq_ultra_ps_e_0/IIC_0] [get_bd_intf_ports cam1_i2c]

create_bd_cell -type ip -vlnv [find_ip v_demosaic] v_demosaic_0
set_property -dict [list CONFIG.SAMPLES_PER_CLOCK {1} CONFIG.MAX_DATA_WIDTH {10} \
    CONFIG.MAX_COLS {1920} CONFIG.MAX_ROWS {1080} CONFIG.USE_URAM {0}] [get_bd_cells v_demosaic_0]
connect_bd_intf_net [get_bd_intf_pins mipi_csi2_rx_subsystem_0/video_out] [get_bd_intf_pins v_demosaic_0/s_axis_video]
connect_bd_net [get_bd_pins zynq_ultra_ps_e_0/pl_clk0]    [get_bd_pins v_demosaic_0/ap_clk]
connect_bd_net [get_bd_pins rst_pl/peripheral_aresetn]    [get_bd_pins v_demosaic_0/ap_rst_n]

# 10-bit kept end-to-end (gtaylormb recipe): demosaic RGB10 1px/clk = 30-bit
# payload in a 32-bit beat goes straight to the FIFO/VDMA -- no RGB10->RGB8
# subset converter. vid_out native width 12 carries the 10-bit components
# MSB-aligned to the PS bus, so the old swap_gb question is moot.
create_bd_cell -type ip -vlnv [find_ip axis_data_fifo] axis_data_fifo_0
set_property -dict [list CONFIG.TDATA_NUM_BYTES {4} CONFIG.FIFO_DEPTH {4096} \
    CONFIG.TUSER_WIDTH {1} CONFIG.HAS_TLAST {1}] [get_bd_cells axis_data_fifo_0]
connect_bd_intf_net [get_bd_intf_pins v_demosaic_0/m_axis_video] [get_bd_intf_pins axis_data_fifo_0/S_AXIS]
connect_bd_net [get_bd_pins zynq_ultra_ps_e_0/pl_clk0] [get_bd_pins axis_data_fifo_0/s_axis_aclk]
connect_bd_net [get_bd_pins rst_pl/peripheral_aresetn] [get_bd_pins axis_data_fifo_0/s_axis_aresetn]

# ---------------- AXI VDMA: both channels + GENLOCK ----------------
create_bd_cell -type ip -vlnv [find_ip axi_vdma] axi_vdma_0
set_property -dict [list \
    CONFIG.c_include_sg              {0}   \
    CONFIG.c_include_mm2s            {1}   \
    CONFIG.c_include_s2mm            {1}   \
    CONFIG.c_m_axi_s2mm_data_width   {128} \
    CONFIG.c_m_axi_mm2s_data_width   {128} \
    CONFIG.c_s_axis_s2mm_tdata_width {32}  \
    CONFIG.c_m_axis_mm2s_tdata_width {32}  \
    CONFIG.c_num_fstores             {4}   \
    CONFIG.c_s2mm_linebuffer_depth   {2048} \
    CONFIG.c_mm2s_linebuffer_depth   {2048} \
] [get_bd_cells axi_vdma_0]
# Genlock enums: 0=Master 1=Slave 2=DynMaster 3=DynSlave  (verify in GUI!)
set_if axi_vdma_0 CONFIG.c_s2mm_genlock_mode {0}   ;# write side = master
set_if axi_vdma_0 CONFIG.c_mm2s_genlock_mode {1}   ;# display side = slave (repeats frames)
set_if axi_vdma_0 CONFIG.c_use_s2mm_fsync    {0}
set_if axi_vdma_0 CONFIG.c_use_mm2s_fsync    {0}

connect_bd_intf_net [get_bd_intf_pins axis_data_fifo_0/M_AXIS] [get_bd_intf_pins axi_vdma_0/S_AXIS_S2MM]
foreach p {s_axi_lite_aclk m_axi_s2mm_aclk s_axis_s2mm_aclk} {
    connect_bd_net [get_bd_pins zynq_ultra_ps_e_0/pl_clk0] [get_bd_pins axi_vdma_0/$p]
}
# MM clock >= stream clock: run the MM2S memory side on the pixel clock too
# (148.5 >= 148.5); an explicit axi_clock_converter bridges it to axi_ic_mem.
connect_bd_net [get_bd_pins clk_wiz_pix/clk_out1]      [get_bd_pins axi_vdma_0/m_axi_mm2s_aclk]
connect_bd_net [get_bd_pins clk_wiz_pix/clk_out1]      [get_bd_pins axi_vdma_0/m_axis_mm2s_aclk]
connect_bd_net [get_bd_pins rst_pl/peripheral_aresetn] [get_bd_pins axi_vdma_0/axi_resetn]
# Genlock frame-pointer loopback (Gray-coded, safe across the two clock domains)
foreach {o i} {s2mm_frame_ptr_out mm2s_frame_ptr_in mm2s_frame_ptr_out s2mm_frame_ptr_in} {
    if {[has_pin axi_vdma_0/$o] && [has_pin axi_vdma_0/$i]} {
        connect_bd_net [get_bd_pins axi_vdma_0/$o] [get_bd_pins axi_vdma_0/$i]
    }
}

# Both VDMA masters -> HP0 -> DDR
create_bd_cell -type ip -vlnv [find_ip axi_interconnect] axi_ic_mem
set_property -dict [list CONFIG.NUM_SI {2} CONFIG.NUM_MI {1}] [get_bd_cells axi_ic_mem]
connect_bd_intf_net [get_bd_intf_pins axi_vdma_0/M_AXI_S2MM] [get_bd_intf_pins axi_ic_mem/S00_AXI]
# MM2S runs on the pixel clock, axi_ic_mem on pl_clk0: explicit CDC (the
# interconnect does not auto-insert one on S01 here).
create_bd_cell -type ip -vlnv [find_ip axi_clock_converter] axi_cc_mm2s
connect_bd_intf_net [get_bd_intf_pins axi_vdma_0/M_AXI_MM2S] [get_bd_intf_pins axi_cc_mm2s/S_AXI]
connect_bd_intf_net [get_bd_intf_pins axi_cc_mm2s/M_AXI]     [get_bd_intf_pins axi_ic_mem/S01_AXI]
connect_bd_net [get_bd_pins clk_wiz_pix/clk_out1]        [get_bd_pins axi_cc_mm2s/s_axi_aclk]
connect_bd_net [get_bd_pins rst_pix/peripheral_aresetn]  [get_bd_pins axi_cc_mm2s/s_axi_aresetn]
connect_bd_net [get_bd_pins zynq_ultra_ps_e_0/pl_clk0]   [get_bd_pins axi_cc_mm2s/m_axi_aclk]
connect_bd_net [get_bd_pins rst_pl/peripheral_aresetn]   [get_bd_pins axi_cc_mm2s/m_axi_aresetn]
connect_bd_intf_net [get_bd_intf_pins axi_ic_mem/M00_AXI]    [get_bd_intf_pins zynq_ultra_ps_e_0/S_AXI_HP0_FPD]
foreach p {ACLK S00_ACLK S01_ACLK M00_ACLK} {
    connect_bd_net [get_bd_pins zynq_ultra_ps_e_0/pl_clk0] [get_bd_pins axi_ic_mem/$p]
}
connect_bd_net [get_bd_pins rst_pl/interconnect_aresetn] [get_bd_pins axi_ic_mem/ARESETN]
foreach p {S00_ARESETN S01_ARESETN M00_ARESETN} {
    connect_bd_net [get_bd_pins rst_pl/peripheral_aresetn] [get_bd_pins axi_ic_mem/$p]
}
connect_bd_net [get_bd_pins zynq_ultra_ps_e_0/pl_clk0] [get_bd_pins zynq_ultra_ps_e_0/saxihp0_fpd_aclk]

# ---------------- Timing generator + AXIS -> native video ----------------
create_bd_cell -type ip -vlnv [find_ip v_tc] v_tc_0
set_if v_tc_0 CONFIG.VIDEO_MODE {1080p}
# GUI check: Generator ON, Detector OFF, 1920x1080, fsync off.

create_bd_cell -type ip -vlnv [find_ip v_axi4s_vid_out] v_axi4s_vid_out_0
# axis 10 / native 12 at 1 ppc: vid_data is exactly 36 bits, UG1085 RGB 10/30
# live format, wired DIRECTLY to dp_live_video_in_pixel1 (no slice/concat).
set_if v_axi4s_vid_out_0 CONFIG.C_HAS_ASYNC_CLK          {1}
set_if v_axi4s_vid_out_0 CONFIG.C_PIXELS_PER_CLOCK       {1}
set_if v_axi4s_vid_out_0 CONFIG.C_NATIVE_COMPONENT_WIDTH {12}
# AXIS input component width = 10 (32-bit tdata at 1 ppc) to match the VDMA
# MM2S stream. Verified in the 2026.1 IP component.xml: the settable USER
# parameter is C_S_AXIS_VIDEO_DATA_WIDTH (choices 8/10/12/16, default 8);
# C_S_AXIS_COMPONENT_WIDTH / C_S_AXIS_TDATA_WIDTH are DERIVED model params
# (they appear in the hwh but are not settable). list_property returns
# CONFIG.-prefixed names, so match on CONFIG.$prop -- the old bare-name
# match never hit and hard-errored (2026-12-25).
set vidout_axis_set 0
foreach prop {C_S_AXIS_VIDEO_DATA_WIDTH C_S_AXIS_COMPONENT_WIDTH} {
    if {[lsearch -exact [list_property [get_bd_cells v_axi4s_vid_out_0]] CONFIG.$prop] >= 0} {
        set_property CONFIG.$prop {10} [get_bd_cells v_axi4s_vid_out_0]
        puts "INFO: vid_out AXIS component width via $prop = [get_property CONFIG.$prop [get_bd_cells v_axi4s_vid_out_0]]"
        set vidout_axis_set 1
        break
    }
}
if {!$vidout_axis_set} {
    error "vid_out: no known AXIS component-width property - set it to 10 in the GUI"
}
set_if v_axi4s_vid_out_0 CONFIG.C_VTG_MASTER_SLAVE       {0}

connect_bd_intf_net [get_bd_intf_pins axi_vdma_0/M_AXIS_MM2S]   [get_bd_intf_pins v_axi4s_vid_out_0/video_in]
connect_bd_intf_net [get_bd_intf_pins v_tc_0/vtiming_out]       [get_bd_intf_pins v_axi4s_vid_out_0/vtiming_in]
connect_bd_net [get_bd_pins v_axi4s_vid_out_0/vtg_ce]           [get_bd_pins v_tc_0/gen_clken]
connect_bd_net [get_bd_pins clk_wiz_pix/clk_out1]               [get_bd_pins v_tc_0/clk]
connect_bd_net [get_bd_pins const_one/dout]                     [get_bd_pins v_tc_0/clken]
connect_bd_net [get_bd_pins zynq_ultra_ps_e_0/pl_clk0]          [get_bd_pins v_tc_0/s_axi_aclk]
connect_bd_net [get_bd_pins rst_pl/peripheral_aresetn]          [get_bd_pins v_tc_0/s_axi_aresetn]
# Stream input must share the VDMA MM2S stream clock domain; at 1 px/clk it
# must also sustain the 148.5 Mpix/s pixel rate, so aclk = pixel clock.
connect_bd_net [get_bd_pins clk_wiz_pix/clk_out1]               [get_bd_pins v_axi4s_vid_out_0/aclk]
connect_bd_net [get_bd_pins rst_pix/peripheral_aresetn]         [get_bd_pins v_axi4s_vid_out_0/aresetn]
connect_bd_net [get_bd_pins const_one/dout]                     [get_bd_pins v_axi4s_vid_out_0/aclken]
connect_bd_net [get_bd_pins clk_wiz_pix/clk_out1]               [get_bd_pins v_axi4s_vid_out_0/vid_io_out_clk]
connect_bd_net [get_bd_pins const_one/dout]                     [get_bd_pins v_axi4s_vid_out_0/vid_io_out_ce]
connect_bd_net [get_bd_pins rst_pix/peripheral_reset]           [get_bd_pins v_axi4s_vid_out_0/vid_io_out_reset]

# ---------------- 36-bit live video bus, DIRECT (no slice/concat) ----------------
# vid_out native component width 12 (stream 10) MSB-aligns each component into
# a 12-bit field, low 2 bits zero: vid_data[35:0] = {R[9:0],00,G[9:0],00,B[9:0],00}
# = UG1085 RGB 10/30 live format -- wire straight to the PS (gtaylormb recipe).
if {![has_pin zynq_ultra_ps_e_0/dp_live_video_in_pixel1]} {
    error "PS live video pins missing -- check CONFIG.PSU__USE__VIDEO=1"
}
connect_bd_net [get_bd_pins v_axi4s_vid_out_0/vid_data]         [get_bd_pins zynq_ultra_ps_e_0/dp_live_video_in_pixel1]
connect_bd_net [get_bd_pins v_axi4s_vid_out_0/vid_active_video] [get_bd_pins zynq_ultra_ps_e_0/dp_live_video_in_de]
connect_bd_net [get_bd_pins v_axi4s_vid_out_0/vid_hsync]        [get_bd_pins zynq_ultra_ps_e_0/dp_live_video_in_hsync]
connect_bd_net [get_bd_pins v_axi4s_vid_out_0/vid_vsync]        [get_bd_pins zynq_ultra_ps_e_0/dp_live_video_in_vsync]
connect_bd_net [get_bd_pins clk_wiz_pix/clk_out1]               [get_bd_pins zynq_ultra_ps_e_0/dp_video_in_clk]

# Unused live GRAPHICS input: tie off (keeps the graphics layer free for later)
create_bd_cell -type ip -vlnv [find_ip xlconstant] const_zero36
set_property -dict [list CONFIG.CONST_WIDTH {36} CONFIG.CONST_VAL {0}] [get_bd_cells const_zero36]
create_bd_cell -type ip -vlnv [find_ip xlconstant] const_zero8
set_property -dict [list CONFIG.CONST_WIDTH {8} CONFIG.CONST_VAL {0}] [get_bd_cells const_zero8]
if {[has_pin zynq_ultra_ps_e_0/dp_live_gfx_pixel1_in]} {
    connect_bd_net [get_bd_pins const_zero36/dout] [get_bd_pins zynq_ultra_ps_e_0/dp_live_gfx_pixel1_in]
}
if {[has_pin zynq_ultra_ps_e_0/dp_live_gfx_alpha_in]} {
    connect_bd_net [get_bd_pins const_zero8/dout] [get_bd_pins zynq_ultra_ps_e_0/dp_live_gfx_alpha_in]
}

# ---------------- Camera clock / GPIO ----------------
create_bd_port -dir O cam1_clk
connect_bd_net [get_bd_pins clk_wiz_0/clk_out2] [get_bd_ports cam1_clk]
create_bd_port -dir O -from 0 -to 0 cam1_gpio
create_bd_cell -type ip -vlnv [find_ip xlconstant] xlconstant_gpio
set_property -dict [list CONFIG.CONST_WIDTH {1} CONFIG.CONST_VAL {1}] [get_bd_cells xlconstant_gpio]
connect_bd_net [get_bd_pins xlconstant_gpio/dout] [get_bd_ports cam1_gpio]

# ---------------- AXI-Lite control ----------------
create_bd_cell -type ip -vlnv [find_ip axi_interconnect] axi_ic
set_property CONFIG.NUM_MI {4} [get_bd_cells axi_ic]
connect_bd_intf_net [get_bd_intf_pins zynq_ultra_ps_e_0/M_AXI_HPM0_FPD] [get_bd_intf_pins axi_ic/S00_AXI]
connect_bd_intf_net [get_bd_intf_pins axi_ic/M00_AXI] [get_bd_intf_pins mipi_csi2_rx_subsystem_0/csirxss_s_axi]
connect_bd_intf_net [get_bd_intf_pins axi_ic/M01_AXI] [get_bd_intf_pins axi_vdma_0/S_AXI_LITE]
connect_bd_intf_net [get_bd_intf_pins axi_ic/M02_AXI] [get_bd_intf_pins v_demosaic_0/s_axi_CTRL]
connect_bd_intf_net [get_bd_intf_pins axi_ic/M03_AXI] [get_bd_intf_pins v_tc_0/ctrl]
foreach p {ACLK S00_ACLK M00_ACLK M01_ACLK M02_ACLK M03_ACLK} {
    connect_bd_net [get_bd_pins zynq_ultra_ps_e_0/pl_clk0] [get_bd_pins axi_ic/$p]
}
connect_bd_net [get_bd_pins rst_pl/interconnect_aresetn] [get_bd_pins axi_ic/ARESETN]
foreach p {S00_ARESETN M00_ARESETN M01_ARESETN M02_ARESETN M03_ARESETN} {
    connect_bd_net [get_bd_pins rst_pl/peripheral_aresetn] [get_bd_pins axi_ic/$p]
}
connect_bd_net [get_bd_pins zynq_ultra_ps_e_0/pl_clk0] [get_bd_pins zynq_ultra_ps_e_0/maxihpm0_fpd_aclk]

# ---------------- Interrupts ----------------
create_bd_cell -type ip -vlnv [find_ip xlconcat] irq_cat
set_property CONFIG.NUM_PORTS {2} [get_bd_cells irq_cat]
connect_bd_net [get_bd_pins axi_vdma_0/s2mm_introut] [get_bd_pins irq_cat/In0]
connect_bd_net [get_bd_pins axi_vdma_0/mm2s_introut] [get_bd_pins irq_cat/In1]
connect_bd_net [get_bd_pins irq_cat/dout]            [get_bd_pins zynq_ultra_ps_e_0/pl_ps_irq0]

# ---------------- Debug ILA (pixel domain, gtaylormb ila_1 template) ----------------
# BASIC license allows max 5 probes/ILA, so pack the 1-bit flags into probe0[5:0]:
# [0] underflow, [1] locked, [2] v_tc fsync, [3] hsync, [4] vsync, [5] de;
# probe1 = status[31:0]. Trigger on probe0[0]==1 or probe0[1]==0.
create_bd_cell -type ip -vlnv [find_ip xlconcat] ila_cat
set_property CONFIG.NUM_PORTS {6} [get_bd_cells ila_cat]
connect_bd_net [get_bd_pins v_axi4s_vid_out_0/underflow]        [get_bd_pins ila_cat/In0]
connect_bd_net [get_bd_pins v_axi4s_vid_out_0/locked]           [get_bd_pins ila_cat/In1]
if {[has_pin v_tc_0/fsync_out]} {
    connect_bd_net [get_bd_pins v_tc_0/fsync_out]               [get_bd_pins ila_cat/In2]
} else {
    connect_bd_net [get_bd_pins const_one/dout]                 [get_bd_pins ila_cat/In2]
}
connect_bd_net [get_bd_pins v_axi4s_vid_out_0/vid_hsync]        [get_bd_pins ila_cat/In3]
connect_bd_net [get_bd_pins v_axi4s_vid_out_0/vid_vsync]        [get_bd_pins ila_cat/In4]
connect_bd_net [get_bd_pins v_axi4s_vid_out_0/vid_active_video] [get_bd_pins ila_cat/In5]
create_bd_cell -type ip -vlnv [find_ip ila] ila_pix
set_property -dict [list \
    CONFIG.C_ENABLE_ILA_AXI_MON {false} CONFIG.C_MONITOR_TYPE {Native} \
    CONFIG.C_INPUT_PIPE_STAGES {1} CONFIG.C_NUM_OF_PROBES {2} \
    CONFIG.C_PROBE0_WIDTH {6} CONFIG.C_PROBE1_WIDTH {32} \
] [get_bd_cells ila_pix]
connect_bd_net [get_bd_pins clk_wiz_pix/clk_out1]               [get_bd_pins ila_pix/clk]
connect_bd_net [get_bd_pins ila_cat/dout]                       [get_bd_pins ila_pix/probe0]
connect_bd_net [get_bd_pins v_axi4s_vid_out_0/status]           [get_bd_pins ila_pix/probe1]

# ---------------- Address map ----------------
assign_bd_address -offset 0xA0000000 -range 0x00010000 \
    -target_address_space [get_bd_addr_spaces zynq_ultra_ps_e_0/Data] \
    [get_bd_addr_segs mipi_csi2_rx_subsystem_0/csirxss_s_axi/Reg] -force
assign_bd_address -offset 0xA0010000 -range 0x00010000 \
    -target_address_space [get_bd_addr_spaces zynq_ultra_ps_e_0/Data] \
    [get_bd_addr_segs axi_vdma_0/S_AXI_LITE/Reg] -force
assign_bd_address -offset 0xA0020000 -range 0x00010000 \
    -target_address_space [get_bd_addr_spaces zynq_ultra_ps_e_0/Data] \
    [get_bd_addr_segs v_demosaic_0/s_axi_CTRL/Reg] -force
assign_bd_address -offset 0xA0030000 -range 0x00010000 \
    -target_address_space [get_bd_addr_spaces zynq_ultra_ps_e_0/Data] \
    [get_bd_addr_segs v_tc_0/ctrl/Reg] -force

set ddr_seg [get_bd_addr_segs -quiet zynq_ultra_ps_e_0/SAXIGP2/HP0_DDR_LOW]
if {[llength $ddr_seg] == 0} {
    set ddr_seg [get_bd_addr_segs -quiet -filter {NAME =~ "*HP0_DDR_LOW"}]
}
foreach sp {Data_S2MM Data_MM2S} {
    assign_bd_address -offset 0x00000000 -range 0x80000000 \
        -target_address_space [get_bd_addr_spaces axi_vdma_0/$sp] $ddr_seg -force
}
assign_bd_address

validate_bd_design

# Hard width cross-check: with the subset converter deleted, VDMA MM2S feeds
# vid_out DIRECTLY. validate_bd_design only emits a CRITICAL WARNING on a
# tdata mismatch (top bits silently dropped -> No Signal), so fail here instead.
set src_bytes [get_property CONFIG.TDATA_NUM_BYTES [get_bd_intf_pins axi_vdma_0/M_AXIS_MM2S]]
set snk_bytes [get_property CONFIG.TDATA_NUM_BYTES [get_bd_intf_pins v_axi4s_vid_out_0/video_in]]
if {$src_bytes ne "" && $snk_bytes ne ""} {
    if {$src_bytes != $snk_bytes} {
        error "MM2S tdata = $src_bytes B but vid_out video_in = $snk_bytes B -- widths must match"
    }
    puts "INFO: MM2S -> vid_out stream width OK: $src_bytes B/beat"
} else {
    puts "WARN: could not read TDATA_NUM_BYTES on MM2S/vid_out - check widths in the GUI"
}

regenerate_bd_layout
save_bd_design

set wrapper [make_wrapper -files [get_files vtg_bd.bd] -top]
add_files -norecurse $wrapper
set_property top vtg_bd_wrapper [current_fileset]
update_compile_order -fileset sources_1

set xdc_path [file normalize [file join $script_dir create_videotestgen_v2.xdc]]
if {![file exists $xdc_path]} { error "Constraints file not found: $xdc_path" }
add_files -fileset constrs_1 -norecurse $xdc_path

puts "INFO: v3 1080p/10-bit created. CSI 0xA0000000  VDMA 0xA0010000  demosaic 0xA0020000  VTC 0xA0030000"
puts "INFO: 1 px/clk capture, 32-bit VDMA streams (10-bit packed, 4 B/px), vid_out axis10/native12 -> 36-bit direct."
puts "INFO: DPDMA unused (PS hard IP, no BD object). Video path = PL live video. ILA ila_pix on pixel clock."