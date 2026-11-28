# Experimental standalone resident GBA. Never programs JTAG/Flash/SD.
set root [file normalize [file join [file dirname [info script]] ..]]
set out [file join $root build gba]
# Build from a frozen source snapshot; regeneration cannot change an active run.
set src [file join $out frozen]
if {![file exists [file join $src manifest.json]]} {error {Run prep_gba_src.py --output build/gba/frozen first}}
file mkdir $out
cd $src
set_param general.maxThreads 8
set nt [file join $root third_party nestang src hdmi2]
set eth [file join $root third_party verilog-ethernet]
set xr D:/XILINX/Vivado/2019.1/data/ip/xpm
read_verilog -sv [list [file join $xr xpm_cdc hdl xpm_cdc.sv] [file join $xr xpm_fifo hdl xpm_fifo.sv] [file join $xr xpm_memory hdl xpm_memory.sv]]
source [file join $src source_list.tcl]
set_property include_dirs $gba_probe_includes [current_fileset]
read_verilog -sv $gba_probe_sources
read_verilog -sv [glob [file join $nt *.sv]]
foreach f {lfsr.v axis_gmii_rx.v axis_gmii_tx.v} {read_verilog [file join $eth $f]}
foreach f {k9_clocks.sv k9_rgmii_rx_phy.sv rgmii_tx.sv k9_axis_register.sv k9_eth.sv sd_spi.sv} {read_verilog -sv [file join $root rtl $f]}
read_verilog -sv [glob [file join $root rtl gba *.sv]]
set fh [open [file join $root constraints k9nes.xdc]];set xdc [read $fh];close $fh
set xdc [string range $xdc 0 [expr {[string first "# NES clock -> SDRAM controller" $xdc]-1}]]
set xdc [string map [list "set_property LOC ICAP_X0Y0 \[get_cells -hierarchical -filter \{REF_NAME == ICAPE2\}\]" "# No ICAP in volatile GBA bring-up"] $xdc]
set xdc [string map [list "clocks/nes_mmcm/CLKOUT2}" "clocks/nes_mmcm/CLKOUT2 clocks/nes_mmcm/CLKOUT3}"] $xdc]
set fh [open [file join $out k9gba.xdc] w];puts $fh $xdc;close $fh
read_xdc [file join $out k9gba.xdc]
synth_design -top k9gba_top -part xc7a50t-fgg484-1 -flatten_hierarchy rebuilt -verilog_define [list K9_GBA_PORTABLE CONFIG_H]
set_property CLOCK_DEDICATED_ROUTE BACKBONE [get_nets -of_objects [get_pins clocks/nes_mmcm/CLKIN1]]
report_utilization -hierarchical -file [file join $out utilization_synth.rpt]
set iwram_cells [get_cells -hier -filter {NAME =~ *mem/iwram/* && REF_NAME =~ RAMB*}]
set eeprom_cells [get_cells -hier -filter {NAME =~ *mem/eeprom/* && REF_NAME =~ RAMB*}]
puts "K9GBA_RAM_CHECK IWRAM=[llength $iwram_cells] EEPROM=[llength $eeprom_cells]"
if {[llength $iwram_cells]<8 || [llength $eeprom_cells]<2} {error {GBA RAM optimized away}}
set_false_path -to [get_pins -hier -filter {NAME =~ *k9_mclk_meta_reg/D}]
write_checkpoint -force [file join $out synth.dcp]
opt_design
place_design -directive Explore
phys_opt_design -directive AggressiveExplore
route_design -directive Explore
phys_opt_design -directive AggressiveExplore
report_drc -file [file join $out drc_route.rpt]
report_utilization -file [file join $out utilization_route.rpt]
report_timing_summary -max_paths 20 -file [file join $out timing_route.rpt]
write_checkpoint -force [file join $out routed.dcp]
set sw [get_property SLACK [lindex [get_timing_paths -setup -max_paths 1] 0]]
set hw [get_property SLACK [lindex [get_timing_paths -hold -max_paths 1] 0]]
puts "K9GBA_SETUP_WNS=$sw K9GBA_HOLD_WNS=$hw"
if {$sw<0 || $hw<0} {error "Timing not closed; no bitstream"}
write_bitstream -force [file join $out k9gba.bit]
puts K9GBA_BUILD_PASS
exit
