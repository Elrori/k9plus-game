# Non-project Vivado build for the K9+ GB/GBC console.
set root [file normalize [file join [file dirname [info script]] ..]]
set out [file join $root build gb]
set part xc7a50t-fgg484-1
set nt [file join $root third_party nestang src]
set eth [file join $root third_party verilog-ethernet]
file mkdir $out
cd $root

set build_id [expr {[clock seconds] & 0xffffffff}]
set font_mem [file join $root rtl font8x8.mem]
set menu_mem [file join $root rtl menu_text.mem]
set boot_hex [file join $root rtl gb cgb_boot.hex]
set g [file join $root third_party gameboy rtl]
set gb_core [file join $g gb.v]
set gb_cart [file join $g cart.v]
set defines [list K9_BUILD_ID=32'h[format %08x $build_id] \
    K9_FONT_MEM=\"$font_mem\" K9_MENU_MEM=\"$menu_mem\" K9_GB_BOOT_HEX=\"$boot_hex\"]
puts "K9GB_BUILD_ID=[format %08x $build_id]"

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

# MiSTer Gameboy core (unmodified) + hdmi from NESTang
read_vhdl [file join $root build gb_src gbc_snd.vhd]
read_vhdl [list \
    [file join $g T80 T80_Pack.vhd] [file join $g T80 T80_ALU.vhd] [file join $g T80 T80_MCode.vhd] \
    [file join $g T80 T80_Reg.vhd] [file join $g T80 T80.vhd] [file join $g T80 GBse.vhd] \
    [file join $g speedcontrol.vhd] [file join $g bus_savestates.vhd] \
    [file join $g reg_savestates.vhd] [file join $g gb_statemanager.vhd] [file join $g gb_savestates.vhd]]
read_verilog -sv [list \
    $gb_core [file join $g video.v] [file join $g timer.v] [file join $g sprites.v] \
    [file join $g sprites_extra.v] [file join $g sprites_extra_store.v] [file join $g hdma.v] \
    [file join $g link.v] [file join $root rtl gb codes_stub.sv] [file join $root build gb_src megaswizzle.sv] $gb_cart \
    {*}[glob [file join $g mappers *.v]] {*}[glob [file join $root build gb_src rocket.sv]]]
read_verilog -sv [list \
    [file join $nt hdmi2 audio_clock_regeneration_packet.sv] [file join $nt hdmi2 audio_info_frame.sv] \
    [file join $nt hdmi2 audio_sample_packet.sv] [file join $nt hdmi2 auxiliary_video_information_info_frame.sv] \
    [file join $nt hdmi2 hdmi.sv] [file join $nt hdmi2 packet_assembler.sv] [file join $nt hdmi2 packet_picker.sv] \
    [file join $nt hdmi2 serializer.sv] [file join $nt hdmi2 source_product_description_info_frame.sv] \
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
    rtl/k9_uart_pad.sv \
    rtl/k9_system.sv \
    rtl/gb/gb_rams.sv \
    rtl/gb/sdram_gb.sv \
    rtl/gb/gb_video.sv \
    rtl/gb/k9gb_top.sv]

# Vivado 2019.1 crashes when it synthesizes the board shell with the GB or
# cartridge logic inlined. Link the two out-of-context netlists after synthesis.
foreach {top source} [list gb $gb_core cart_top $gb_cart] {
    synth_design -top $top -part $part -mode out_of_context -verilog_define $defines
    write_checkpoint -force [file join $out ${top}_ooc.dcp]
    set stub [file join $out ${top}_stub.v]
    write_verilog -force -mode synth_stub $stub
    close_design
    remove_files [get_files $source]
    read_verilog $stub
}

# board constraints without the NES-only SDRAM multicycle paths
set fh [open constraints/k9nes.xdc]; set xdc [read $fh]; close $fh
set xdc [string range $xdc 0 [expr {[string first "# NES clock -> SDRAM controller" $xdc] - 1}]]
set fh [open [file join $out k9gb.xdc] w]; puts $fh $xdc; close $fh
read_xdc [file join $out k9gb.xdc]

synth_design -top k9gb_top -part $part -flatten_hierarchy rebuilt \
    -verilog_define $defines
read_checkpoint -cell gb [file join $out gb_ooc.dcp]
read_checkpoint -cell cart [file join $out cart_top_ooc.dcp]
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
puts "K9GB_SETUP_WNS=$setup_wns"
puts "K9GB_HOLD_WNS=$hold_wns"
if {$setup_wns < 0.0 || $hold_wns < 0.0} {
    error "Timing failed; refusing to generate a downloadable bitstream"
}
write_checkpoint -force [file join $out routed.dcp]

set bitfile [file join $out k9gb.bit]
if {[info exists ::env(K9_ILA)]} { write_debug_probes -force [file join $out k9gb.ltx] }
write_bitstream -force $bitfile
write_cfgmem -force -format bin -interface SPIx1 -size 16 \
    -loadbit "up 0x0 $bitfile" -file [file join $out k9gb.bin]
puts "K9GB_BUILD_PASS"
exit
