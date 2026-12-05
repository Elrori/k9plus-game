# Non-project Vivado build for the K9+ SNES console.
set_param general.maxThreads 1
set root [file normalize [file join [file dirname [info script]] ..]]
set out [file join $root build snes]
if {[info exists ::env(K9_SNES_OUT)]} {set out [file normalize $::env(K9_SNES_OUT)]}
set nt [file join $root third_party nestang src]
exec python -E [file join $root scripts prep_snes_src.py]
file mkdir $out
cd $root

set build_id [expr {[clock seconds] & 0xffffffff}]
set font_mem [file join $root rtl font8x8.mem]
set menu_mem [file join $root rtl menu_text.mem]
set defines [list K9_BUILD_ID=32'h[format %08x $build_id] \
    K9_FONT_MEM=\"$font_mem\" K9_MENU_MEM=\"$menu_mem\"]
puts "K9SNES_BUILD_ID=[format %08x $build_id]"

# Non-project synthesis does not automatically load parameterized macros.
set xpm_root [file join $::env(K9_VIVADO_ROOT) data ip xpm]
read_verilog -sv [list \
    [file join $xpm_root xpm_cdc hdl xpm_cdc.sv] \
    [file join $xpm_root xpm_memory hdl xpm_memory.sv] \
    [file join $xpm_root xpm_fifo hdl xpm_fifo.sv]]


set_property include_dirs [list [file join $root build snes src] [file join $root build snes src spc700]] [current_fileset]
source [file join $root build snes sources.tcl]
read_verilog -sv [list \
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
    rtl/snes/sdram_snes.sv \
    rtl/sd_spi.sv \
    rtl/spi_flash.sv \
    rtl/k9_spi_link.sv \
    rtl/snes/snes_video.sv \
    rtl/k9_system.sv \
    rtl/snes/snes_save.sv \
    rtl/gba/gba_save_store.sv \
    rtl/snes/snes_machine.sv \
    rtl/snes/snes_loader.sv \
    rtl/snes/k9snes_top.sv]
read_xdc constraints/k9snes.xdc

synth_design -top k9snes_top -part xc7a50t-fgg484-1 -flatten_hierarchy rebuilt \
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
write_checkpoint -force [file join $out post_route.dcp]
phys_opt_design -directive AggressiveExplore
write_checkpoint -force [file join $out routed_candidate.dcp]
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
puts "K9SNES_SETUP_WNS=$setup_wns"
puts "K9SNES_HOLD_WNS=$hold_wns"
write_checkpoint -force [file join $out routed_candidate.dcp]
if {$setup_wns < 0.0 || $hold_wns < 0.0} {
    error "Timing failed; refusing to generate a downloadable bitstream"
}
write_checkpoint -force [file join $out routed.dcp]

set bitfile [file join $out k9snes.bit]
if {[info exists ::env(K9_ILA)]} { write_debug_probes -force [file join $out k9snes.ltx] }
write_bitstream -force $bitfile
write_cfgmem -force -format bin -interface SPIx1 -size 16 \
    -loadbit "up 0x0 $bitfile" -file [file join $out k9snes.bin]
puts "K9SNES_BUILD_PASS"
exit
