# =============================================================================
#  create_videotestgen_v2.tcl
#
#  Combined design on ALINX AXU2CGB-E:
#   MIPI1/J23 OV5647 capture -> PS DisplayPort (miniDP) through DDR
#     CSI-2 Rx (RAW10, 4 px/clk) -> v_demosaic -> subset conv (RGB10->RGB8)
#     -> AXIS FIFO -> v_frmbuf_wr (RGB8 stream -> RGBX8 memory, 640x480 window
#        in a 1920x1080 screen, stride 7680 set by firmware) -> S_AXI_HP0_FPD -> DDR
#     -> PS DPDMA (graphics, non-live; inside the PS, no BD cell) -> DisplayPort
#     SCCB via PS I2C0 EMIO (cam1_i2c), CAM1_CLK 24 MHz, frmbuf IRQ.
#  No TPG / VTC / live-video path: firmware points DPDMA at the frame buffer.
#
#  pl_clk0 is 100 MHz (same clock tree as the known-good mipi_bringup design).
#    - pl_clk0: HPM0 AXI, interconnects, CSI-2 lite/video, demosaic, FIFO,
#               frmbuf, HP0, clk_wiz_0
#    - clk_wiz_0 (from pl_clk0): 200 MHz D-PHY clock, 24 MHz CAM1_CLK
#
#  Usage:  vivado -mode batch -source create_videotestgen_v2.tcl
#  Part  : xczu2cg-sfvc784-1-e
#  Then  : synth/impl/bitstream, export XSA (include bitstream), update the
#          Vitis platform, rebuild and run the app.
#  Address map: CSI 0xA0000000, frmbuf 0xA0010000, demosaic 0xA0020000.
# =============================================================================

set script_dir [file dirname [file normalize [info script]]]
set repo_root  [file dirname $script_dir]

set proj_dir "C:/fpga/videotestgen_v2"
set part     xczu2cg-sfvc784-1-e
set pl_mhz   100

proc find_ip {name} {
    set hits [get_ipdefs -filter "NAME == $name"]
    if {[llength $hits] == 0} {
        set hits [get_ipdefs -filter "NAME == $name" -all]
    }
    if {[llength $hits] == 0} { error "IP '$name' not found." }
    return [lindex $hits end]
}

create_project videotestgen_v2 $proj_dir -part $part -force
create_bd_design "vtg_bd"

# ---------------- Zynq PS ----------------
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
    CONFIG.PSU__DP__LANE_SEL                     {Dual Higher}  \
    CONFIG.PSU__DP__REF_CLK_SEL                  {Ref Clk2}     \
    CONFIG.PSU__DP__REF_CLK_FREQ                 {27}  \
    CONFIG.PSU__USE__VIDEO                       {0}   \
    CONFIG.PSU__CRF_APB__DP_VIDEO_REF_CTRL__SRCSEL  {VPLL} \
    CONFIG.PSU__CRF_APB__DP_VIDEO_REF_CTRL__FREQMHZ {148.5} \
] [get_bd_cells zynq_ultra_ps_e_0]

# DDR preset applied ALONE, after the main dict. SUBPRESET1 is a macro that
# expands into the PSU__DDRC__* parameters; setting it inside a dict that also
# writes those parameters lets the writes compete (deferred preset expansion /
# exact-match check) and the GUI preset selection clears. Standalone call on a
# settled IP reproduces the GUI click conditions. Do not co-set DDR geometry or
# timing fields here; add intentional overrides AFTER this line if ever needed.
set_property CONFIG.SUBPRESET1 {DDR4_MICRON_MT40A256M16GE_083E} [get_bd_cells zynq_ultra_ps_e_0]

# Reset for the pl_clk0 domain
create_bd_cell -type ip -vlnv [find_ip proc_sys_reset] rst_pl
connect_bd_net [get_bd_pins zynq_ultra_ps_e_0/pl_clk0]    [get_bd_pins rst_pl/slowest_sync_clk]
connect_bd_net [get_bd_pins zynq_ultra_ps_e_0/pl_resetn0] [get_bd_pins rst_pl/ext_reset_in]

# ---------------- Clocking Wizard (pl_clk0 -> 200 MHz D-PHY, 24 MHz CAM1_CLK) ----------------
# actual pl_clk0 frequency so clk_in1 FREQ_HZ matches.
set pl_clk0_mhz [format %.6f [expr {[get_property CONFIG.FREQ_HZ [get_bd_pins zynq_ultra_ps_e_0/pl_clk0]] / 1.0e6}]]
puts "INFO: pl_clk0 actual = $pl_clk0_mhz MHz"
create_bd_cell -type ip -vlnv [find_ip clk_wiz] clk_wiz_0
set_property -dict [list \
    CONFIG.PRIM_SOURCE                {Global_buffer} \
    CONFIG.PRIM_IN_FREQ               $pl_clk0_mhz    \
    CONFIG.NUM_OUT_CLKS               {2}             \
    CONFIG.CLKOUT1_USED               {true}          \
    CONFIG.CLKOUT1_REQUESTED_OUT_FREQ {200.000}       \
    CONFIG.CLKOUT2_USED               {true}          \
    CONFIG.CLKOUT2_REQUESTED_OUT_FREQ {24.000}        \
    CONFIG.RESET_TYPE                 {ACTIVE_LOW}    \
    CONFIG.RESET_PORT                 {resetn}        \
] [get_bd_cells clk_wiz_0]
connect_bd_net [get_bd_pins zynq_ultra_ps_e_0/pl_clk0]    [get_bd_pins clk_wiz_0/clk_in1]
connect_bd_net [get_bd_pins zynq_ultra_ps_e_0/pl_resetn0] [get_bd_pins clk_wiz_0/resetn]
connect_bd_net [get_bd_pins clk_wiz_0/locked]             [get_bd_pins rst_pl/dcm_locked]

# ======================= MIPI capture -> DDR =======================

# ---------------- MIPI CSI-2 Rx (2-lane, RAW10, 4 px/clk, 450 Mbps) ----------------
# 720p branch: DPY_LINE_RATE raised 400->450 to cover the OV5647 1080p/720p-mode
# link freq (FULL = 218.75 MHz -> 437.5 Mbps/lane). HS_SETTLE (firmware) MUST be
# retuned for this rate on board; VGA (~240 Mbps/lane) used 176.
create_bd_cell -type ip -vlnv [find_ip mipi_csi2_rx_subsystem] mipi_csi2_rx_subsystem_0
set_property -dict [list \
    CONFIG.CMN_NUM_LANES   {2}     \
    CONFIG.CMN_PXL_FORMAT  {RAW10} \
    CONFIG.CMN_NUM_PIXELS  {4}     \
    CONFIG.DPY_LINE_RATE   {450}   \
    CONFIG.SupportLevel    {1}     \
] [get_bd_cells mipi_csi2_rx_subsystem_0]

create_bd_intf_port -mode Slave -vlnv xilinx.com:interface:mipi_phy_rtl:1.0 mipi_phy_if
connect_bd_intf_net [get_bd_intf_pins mipi_csi2_rx_subsystem_0/mipi_phy_if] [get_bd_intf_ports mipi_phy_if]

connect_bd_net [get_bd_pins clk_wiz_0/clk_out1]        [get_bd_pins mipi_csi2_rx_subsystem_0/dphy_clk_200M]
connect_bd_net [get_bd_pins zynq_ultra_ps_e_0/pl_clk0] [get_bd_pins mipi_csi2_rx_subsystem_0/lite_aclk]
connect_bd_net [get_bd_pins zynq_ultra_ps_e_0/pl_clk0] [get_bd_pins mipi_csi2_rx_subsystem_0/video_aclk]
connect_bd_net [get_bd_pins rst_pl/peripheral_aresetn] [get_bd_pins mipi_csi2_rx_subsystem_0/lite_aresetn]
connect_bd_net [get_bd_pins rst_pl/peripheral_aresetn] [get_bd_pins mipi_csi2_rx_subsystem_0/video_aresetn]

# ---------------- PS I2C0 (EMIO) -> cam1_i2c ----------------
create_bd_intf_port -mode Master -vlnv xilinx.com:interface:iic_rtl:1.0 cam1_i2c
connect_bd_intf_net [get_bd_intf_pins zynq_ultra_ps_e_0/IIC_0] [get_bd_intf_ports cam1_i2c]

# ---------------- Demosaic (RAW10 in, RGB10 out, 4 px/clk) ----------------
# 720p branch: MAX_COLS/MAX_ROWS raised 640x480 -> 1280x720 for higher-res capture.
# Runtime width/height (firmware FB_W/FB_H) must be <= these and width % 4 == 0.
create_bd_cell -type ip -vlnv [find_ip v_demosaic] v_demosaic_0
set_property -dict [list \
    CONFIG.SAMPLES_PER_CLOCK {4}   \
    CONFIG.MAX_DATA_WIDTH    {10}  \
    CONFIG.MAX_COLS          {1280} \
    CONFIG.MAX_ROWS          {720} \
    CONFIG.USE_URAM          {0}   \
] [get_bd_cells v_demosaic_0]
connect_bd_intf_net [get_bd_intf_pins mipi_csi2_rx_subsystem_0/video_out] [get_bd_intf_pins v_demosaic_0/s_axis_video]
connect_bd_net [get_bd_pins zynq_ultra_ps_e_0/pl_clk0] [get_bd_pins v_demosaic_0/ap_clk]
connect_bd_net [get_bd_pins rst_pl/peripheral_aresetn] [get_bd_pins v_demosaic_0/ap_rst_n]

# RGB10 stream order per pixel is {R[29:20],B[19:10],G[9:0]}.
# Preserve that order while taking bits [9:2] of every 10-bit component.
create_bd_cell -type ip -vlnv [find_ip axis_subset_converter] axis_subset_converter_0
set_property -dict [list \
    CONFIG.S_TDATA_NUM_BYTES {15} \
    CONFIG.M_TDATA_NUM_BYTES {12} \
    CONFIG.S_TUSER_WIDTH     {1}  \
    CONFIG.M_TUSER_WIDTH     {1}  \
    CONFIG.S_HAS_TLAST       {1}  \
    CONFIG.M_HAS_TLAST       {1}  \
    CONFIG.TDATA_REMAP {tdata[119:112],tdata[109:102],tdata[99:92],tdata[89:82],tdata[79:72],tdata[69:62],tdata[59:52],tdata[49:42],tdata[39:32],tdata[29:22],tdata[19:12],tdata[9:2]} \
    CONFIG.TUSER_REMAP {tuser[0:0]} \
    CONFIG.TLAST_REMAP {tlast[0]} \
] [get_bd_cells axis_subset_converter_0]
connect_bd_intf_net [get_bd_intf_pins v_demosaic_0/m_axis_video] [get_bd_intf_pins axis_subset_converter_0/S_AXIS]
connect_bd_net [get_bd_pins zynq_ultra_ps_e_0/pl_clk0] [get_bd_pins axis_subset_converter_0/aclk]
connect_bd_net [get_bd_pins rst_pl/peripheral_aresetn] [get_bd_pins axis_subset_converter_0/aresetn]

# ---------------- AXIS FIFO (DDR back-pressure buffer, 4 x RGB8 = 96 bits) ----------------
create_bd_cell -type ip -vlnv [find_ip axis_data_fifo] axis_data_fifo_0
set_property -dict [list \
    CONFIG.TDATA_NUM_BYTES {12}   \
    CONFIG.FIFO_DEPTH      {4096} \
    CONFIG.TUSER_WIDTH     {1}    \
    CONFIG.HAS_TLAST       {1}    \
] [get_bd_cells axis_data_fifo_0]
connect_bd_intf_net [get_bd_intf_pins axis_subset_converter_0/M_AXIS] [get_bd_intf_pins axis_data_fifo_0/S_AXIS]
connect_bd_net [get_bd_pins zynq_ultra_ps_e_0/pl_clk0] [get_bd_pins axis_data_fifo_0/s_axis_aclk]
connect_bd_net [get_bd_pins rst_pl/peripheral_aresetn] [get_bd_pins axis_data_fifo_0/s_axis_aresetn]

# ---------------- Frame Buffer Write (RGBX8 memory, 1920x1080 window; stride 7680
#                  and buffer address are firmware runtime values) ----------------
create_bd_cell -type ip -vlnv [find_ip v_frmbuf_wr] v_frmbuf_wr_0
set_property -dict [list \
    CONFIG.SAMPLES_PER_CLOCK           {4}   \
    CONFIG.MAX_DATA_WIDTH              {8}   \
    CONFIG.MAX_COLS                    {1920} \
    CONFIG.MAX_ROWS                    {1080} \
    CONFIG.AXIMM_DATA_WIDTH            {128} \
    CONFIG.C_M_AXI_MM_VIDEO_DATA_WIDTH {128} \
    CONFIG.HAS_Y8                      {0}   \
    CONFIG.HAS_RGB8                    {1}   \
    CONFIG.HAS_RGBX8                   {1}   \
    CONFIG.HAS_YUYV8                   {0}   \
    CONFIG.HAS_UYVY8                   {0}   \
] [get_bd_cells v_frmbuf_wr_0]
connect_bd_intf_net [get_bd_intf_pins axis_data_fifo_0/M_AXIS] [get_bd_intf_pins v_frmbuf_wr_0/s_axis_video]
connect_bd_net [get_bd_pins zynq_ultra_ps_e_0/pl_clk0] [get_bd_pins v_frmbuf_wr_0/ap_clk]
connect_bd_net [get_bd_pins rst_pl/peripheral_aresetn] [get_bd_pins v_frmbuf_wr_0/ap_rst_n]

# frmbuf MM master -> HP0 -> DDR
create_bd_cell -type ip -vlnv [find_ip axi_interconnect] axi_ic_mem
set_property -dict [list CONFIG.NUM_SI {1} CONFIG.NUM_MI {1}] [get_bd_cells axi_ic_mem]
connect_bd_intf_net [get_bd_intf_pins v_frmbuf_wr_0/m_axi_mm_video] [get_bd_intf_pins axi_ic_mem/S00_AXI]
connect_bd_intf_net [get_bd_intf_pins axi_ic_mem/M00_AXI] [get_bd_intf_pins zynq_ultra_ps_e_0/S_AXI_HP0_FPD]
foreach p {ACLK S00_ACLK M00_ACLK} {
    connect_bd_net [get_bd_pins zynq_ultra_ps_e_0/pl_clk0] [get_bd_pins axi_ic_mem/$p]
}
connect_bd_net [get_bd_pins rst_pl/interconnect_aresetn] [get_bd_pins axi_ic_mem/ARESETN]
foreach p {S00_ARESETN M00_ARESETN} {
    connect_bd_net [get_bd_pins rst_pl/peripheral_aresetn] [get_bd_pins axi_ic_mem/$p]
}
connect_bd_net [get_bd_pins zynq_ultra_ps_e_0/pl_clk0] [get_bd_pins zynq_ultra_ps_e_0/saxihp0_fpd_aclk]

# Frame-done interrupt -> PS
create_bd_cell -type ip -vlnv [find_ip xlconcat] irq_cat
set_property CONFIG.NUM_PORTS {1} [get_bd_cells irq_cat]
connect_bd_net [get_bd_pins v_frmbuf_wr_0/interrupt] [get_bd_pins irq_cat/In0]
connect_bd_net [get_bd_pins irq_cat/dout] [get_bd_pins zynq_ultra_ps_e_0/pl_ps_irq0]

# CAM1 CLK (24 MHz -> AG13) and CAM1 GPIO (HIGH -> AH14)
create_bd_port -dir O cam1_clk
connect_bd_net [get_bd_pins clk_wiz_0/clk_out2] [get_bd_ports cam1_clk]
create_bd_port -dir O -from 0 -to 0 cam1_gpio
create_bd_cell -type ip -vlnv [find_ip xlconstant] xlconstant_gpio
set_property -dict [list CONFIG.CONST_WIDTH {1} CONFIG.CONST_VAL {1}] [get_bd_cells xlconstant_gpio]
connect_bd_net [get_bd_pins xlconstant_gpio/dout] [get_bd_ports cam1_gpio]

# ---------------- AXI-Lite: PS -> CSI, frmbuf, demosaic (pl_clk0) ----------------
create_bd_cell -type ip -vlnv [find_ip axi_interconnect] axi_ic
set_property CONFIG.NUM_MI {3} [get_bd_cells axi_ic]
connect_bd_intf_net [get_bd_intf_pins zynq_ultra_ps_e_0/M_AXI_HPM0_FPD] [get_bd_intf_pins axi_ic/S00_AXI]
connect_bd_intf_net [get_bd_intf_pins axi_ic/M00_AXI] [get_bd_intf_pins mipi_csi2_rx_subsystem_0/csirxss_s_axi]
connect_bd_intf_net [get_bd_intf_pins axi_ic/M01_AXI] [get_bd_intf_pins v_frmbuf_wr_0/s_axi_CTRL]
connect_bd_intf_net [get_bd_intf_pins axi_ic/M02_AXI] [get_bd_intf_pins v_demosaic_0/s_axi_CTRL]
foreach p {ACLK S00_ACLK M00_ACLK M01_ACLK M02_ACLK} {
    connect_bd_net [get_bd_pins zynq_ultra_ps_e_0/pl_clk0] [get_bd_pins axi_ic/$p]
}
connect_bd_net [get_bd_pins rst_pl/interconnect_aresetn] [get_bd_pins axi_ic/ARESETN]
foreach p {S00_ARESETN M00_ARESETN M01_ARESETN M02_ARESETN} {
    connect_bd_net [get_bd_pins rst_pl/peripheral_aresetn] [get_bd_pins axi_ic/$p]
}
connect_bd_net [get_bd_pins zynq_ultra_ps_e_0/pl_clk0] [get_bd_pins zynq_ultra_ps_e_0/maxihpm0_fpd_aclk]

# ---------------- Address map ----------------
# Fixed addresses for the capture path (matches mipi_bringup_v2 firmware).
assign_bd_address -offset 0xA0000000 -range 0x00010000 \
    -target_address_space [get_bd_addr_spaces zynq_ultra_ps_e_0/Data] \
    [get_bd_addr_segs mipi_csi2_rx_subsystem_0/csirxss_s_axi/Reg] -force
assign_bd_address -offset 0xA0010000 -range 0x00010000 \
    -target_address_space [get_bd_addr_spaces zynq_ultra_ps_e_0/Data] \
    [get_bd_addr_segs v_frmbuf_wr_0/s_axi_CTRL/Reg] -force
assign_bd_address -offset 0xA0020000 -range 0x00010000 \
    -target_address_space [get_bd_addr_spaces zynq_ultra_ps_e_0/Data] \
    [get_bd_addr_segs v_demosaic_0/s_axi_CTRL/Reg] -force

set ddr_seg [get_bd_addr_segs -quiet zynq_ultra_ps_e_0/SAXIGP2/HP0_DDR_LOW]
if {[llength $ddr_seg] == 0} {
    set ddr_seg [get_bd_addr_segs -quiet -filter {NAME =~ "*HP0_DDR_LOW"}]
}
assign_bd_address -offset 0x00000000 -range 0x80000000 \
    -target_address_space [get_bd_addr_spaces v_frmbuf_wr_0/Data_m_axi_mm_video] \
    $ddr_seg -force

# Anything left is auto-assigned.
assign_bd_address

validate_bd_design
regenerate_bd_layout
save_bd_design

set wrapper [make_wrapper -files [get_files vtg_bd.bd] -top]
add_files -norecurse $wrapper
set_property top vtg_bd_wrapper [current_fileset]
update_compile_order -fileset sources_1

# Add the matching constraints file located beside this script.
set xdc_path [file normalize [file join $script_dir create_videotestgen_v2.xdc]]
if {![file exists $xdc_path]} {
    error "Constraints file not found: $xdc_path"
}
add_files -fileset constrs_1 -norecurse $xdc_path
puts "INFO: Added constraints file $xdc_path"

puts "INFO: MIPI capture -> demosaic -> RGB8 stream -> RGBX8 DDR (PS DPDMA -> miniDP) design created (pl_clk0 = $pl_mhz MHz)."
puts "INFO: CSI 0xA0000000, frmbuf 0xA0010000, demosaic 0xA0020000."
