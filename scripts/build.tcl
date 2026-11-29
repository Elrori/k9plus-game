# Non-project Vivado build for the K9+ NES console.
set root [file normalize [file join [file dirname [info script]] ..]]
set out [file join $root build]
set nt [file join $root third_party nestang src]
set eth [file join $root third_party verilog-ethernet]
file mkdir $out
cd $root

set build_id [expr {[clock seconds] & 0xffffffff}]
set font_mem [file join $root rtl font8x8.mem]
set menu_mem [file join $root rtl menu_text.mem]
set defines [list K9_BUILD_ID=32'h[format %08x $build_id] \
    K9_FONT_MEM=\"$font_mem\" K9_MENU_MEM=\"$menu_mem\"]
puts "K9NES_BUILD_ID=[format %08x $build_id]"

# Non-project synthesis does not automatically load parameterized macros.
set xpm_root [file join $::env(K9_VIVADO_ROOT) data ip xpm]
read_verilog -sv [list \
    [file join $xpm_root xpm_cdc hdl xpm_cdc.sv] \
    [file join $xpm_root xpm_memory hdl xpm_memory.sv] \
    [file join $xpm_root xpm_fifo hdl xpm_fifo.sv]]

read_verilog [list \
    [file join $eth lfsr.v] \
    [file join $eth axis_gmii_rx.v] \
    [file join $eth axis_gmii_tx.v]]

# NESTang core (unmodified)
read_verilog -sv [list \
    [file join $nt t65 T65_Pack.v] \
    [file join $nt t65 T65_ALU.v] \
    [file join $nt t65 T65_MCode.v] \
    [file join $nt t65 T65.v] \
    [file join $nt apu.v] \
    [file join $nt ppu.v] \
    [file join $nt nes.v] \
    [file join $nt cart.sv] \
    [file join $nt dpram.v] \
    [file join $nt EEPROM_24C0x.sv] \
    [file join $nt game_loader.v] \
    [file join $nt autofire.v] \
    [file join $nt mappers generic.sv] \
    [file join $nt mappers iir_filter.v] \
    [file join $nt mappers JYCompany.sv] \
    [file join $nt mappers misc.sv] \
    [file join $nt mappers MMC1.sv] \
    [file join $nt mappers MMC2.sv] \
    [file join $nt mappers MMC3.sv] \
    [file join $nt mappers MMC5.sv] \
    [file join $nt mappers Namco.sv] \
    [file join $nt mappers Sachen.sv] \
    [file join $nt mappers Sunsoft.sv] \
    [file join $nt mappers VRC.sv] \
    [file join $nt mappers FDS.sv] \
    [file join $nt hdmi2 audio_clock_regeneration_packet.sv] \
    [file join $nt hdmi2 audio_info_frame.sv] \
    [file join $nt hdmi2 audio_sample_packet.sv] \
    [file join $nt hdmi2 auxiliary_video_information_info_frame.sv] \
    [file join $nt hdmi2 hdmi.sv] \
    [file join $nt hdmi2 packet_assembler.sv] \
    [file join $nt hdmi2 packet_picker.sv] \
    [file join $nt hdmi2 serializer.sv] \
    [file join $nt hdmi2 source_product_description_info_frame.sv] \
    [file join $nt hdmi2 tmds_channel.sv]]

read_verilog -sv [list \
    rtl/k9_clocks.sv \
    rtl/sdram_k9.sv \
    rtl/sd_spi.sv \
    rtl/spi_flash.sv \
    rtl/k9_rgmii_rx_phy.sv \
    rtl/rgmii_tx.sv \
    rtl/k9_axis_register.sv \
    rtl/k9_eth.sv \
    rtl/nes_video.sv \
    rtl/k9_uart_pad.sv \
    rtl/k9_system.sv \
    rtl/k9nes_top.sv]
read_xdc constraints/k9nes.xdc

synth_design -top k9nes_top -part xc7a50t-fgg484-1 -flatten_hierarchy rebuilt \
    -verilog_define $defines
# One clock-capable input feeds the three MMCMs of clock column X0.
set_property CLOCK_DEDICATED_ROUTE BACKBONE [get_nets -of_objects [get_pins clocks/nes_mmcm/CLKIN1]]
if {[info exists ::env(K9_ILA)]} {
    # Optional ILA on the Ethernet clock for board debugging.
    set nets [get_nets -hierarchical -filter {MARK_DEBUG == 1}]
    create_debug_core u_ila_0 ila
    set_property C_DATA_DEPTH 2048 [get_debug_cores u_ila_0]
    set_property C_TRIGIN_EN false [get_debug_cores u_ila_0]
    set_property port_width 1 [get_debug_ports u_ila_0/clk]
    connect_debug_port u_ila_0/clk [get_nets -of_objects [get_pins clocks/nes_clk_bufg/O]]
    set_property port_width [llength $nets] [get_debug_ports u_ila_0/probe0]
    connect_debug_port u_ila_0/probe0 $nets
}
write_checkpoint -force [file join $out post_synth.dcp]
report_utilization -hierarchical -file [file join $out utilization_synth.rpt]
report_timing_summary -file [file join $out timing_synth.rpt]

opt_design
place_design -directive Explore
phys_opt_design -directive AggressiveExplore
route_design -directive Explore
phys_opt_design -directive AggressiveExplore
report_drc -file [file join $out drc_route.rpt]
report_route_status -file [file join $out route_status.rpt]
report_utilization -file [file join $out utilization_route.rpt]
report_utilization -hierarchical -file [file join $out utilization_route_hier.rpt]
report_timing_summary -max_paths 20 -file [file join $out timing_route.rpt]
report_clock_interaction -file [file join $out clock_interaction.rpt]
set worst_setup [lindex [get_timing_paths -setup -max_paths 1] 0]
set setup_wns [get_property SLACK $worst_setup]
set worst_hold [lindex [get_timing_paths -hold -max_paths 1] 0]
set hold_wns [get_property SLACK $worst_hold]
puts "K9NES_SETUP_WNS=$setup_wns"
puts "K9NES_HOLD_WNS=$hold_wns"
if {$setup_wns < 0.0 || $hold_wns < 0.0} {
    error "Timing failed; refusing to generate a downloadable bitstream"
}
write_checkpoint -force [file join $out routed.dcp]

set bitfile [file join $out k9nes.bit]
if {[info exists ::env(K9_ILA)]} { write_debug_probes -force [file join $out k9nes.ltx] }
write_bitstream -force $bitfile
write_cfgmem -force -format bin -interface SPIx1 -size 16 \
    -loadbit "up 0x0 $bitfile" -file [file join $out k9nes.bin]
puts "K9NES_BUILD_PASS"
exit
