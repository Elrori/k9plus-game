# Experimental standalone resident GBA. Never programs JTAG/Flash/SD.
set root [file normalize [file join [file dirname [info script]] ..]]
set gba_rtl [file join $root rtl gba]
if {[info exists ::env(K9_GBA_RTL)]} {set gba_rtl [file normalize $::env(K9_GBA_RTL)]}
set out [file join $root build gba]
if {[info exists ::env(K9_GBA_OUT)]} {set out [file normalize $::env(K9_GBA_OUT)]}
# Build from a frozen source snapshot; regeneration cannot change an active run.
set src [file join $out frozen]
if {[info exists ::env(K9_GBA_SOURCE)]} {set src [file normalize $::env(K9_GBA_SOURCE)]}
if {![file exists [file join $src manifest.json]]} {error {Run prep_gba_src.py --output build/gba/frozen first}}
file mkdir $out
cd $src
set_param general.maxThreads 8
if {[llength $argv] && [lindex $argv 0] eq "resume"} {
  # Reuse only a checkpoint synthesized from unchanged RTL/frozen inputs.
  # This path retries implementation; it never bypasses RAM/timing gates.
  set checkpoint [file join $out synth.dcp]
  foreach input [concat [glob [file join $root rtl *.sv]] [glob [file join $gba_rtl *.sv]] [glob [file join $src *]]] {
    if {[file isfile $input] && [file extension $input] in {.v .sv .hex .json .tcl} && [file mtime $input] > [file mtime $checkpoint]} {error "Source newer than synth checkpoint: $input"}
  }
  open_checkpoint [file join $out synth.dcp]
  source [file join $root scripts implement_gba.tcl]
  exit
}
set nt [file join $root third_party nestang src hdmi2]
set eth [file join $root third_party verilog-ethernet]
set xr [file join $::env(XILINX_VIVADO) data ip xpm]
read_verilog -sv [list [file join $xr xpm_cdc hdl xpm_cdc.sv] [file join $xr xpm_fifo hdl xpm_fifo.sv] [file join $xr xpm_memory hdl xpm_memory.sv]]
source [file join $src source_list.tcl]
set_property include_dirs $gba_probe_includes [current_fileset]
read_verilog -sv $gba_probe_sources
read_verilog -sv [glob [file join $nt *.sv]]
foreach f {lfsr.v axis_gmii_rx.v axis_gmii_tx.v} {read_verilog [file join $eth $f]}
foreach f {k9_clocks.sv k9_rgmii_rx_phy.sv rgmii_tx.sv k9_axis_register.sv k9_eth.sv sd_spi.sv spi_flash.sv k9_uart_pad.sv k9_system.sv} {read_verilog -sv [file join $root rtl $f]}
read_verilog -sv [glob [file join $gba_rtl *.sv]]
set fh [open [file join $root constraints k9nes.xdc]];set xdc [read $fh];close $fh
set xdc [string range $xdc 0 [expr {[string first "# NES clock -> SDRAM controller" $xdc]-1}]]
set xdc [string map [list "clocks/nes_mmcm/CLKOUT2}" "clocks/nes_mmcm/CLKOUT2 clocks/nes_mmcm/CLKOUT3}"] $xdc]
set fh [open [file join $out k9gba.xdc] w];puts $fh $xdc;close $fh
read_xdc [file join $out k9gba.xdc]
synth_design -top k9gba_top -part xc7a50t-fgg484-1 -flatten_hierarchy rebuilt -directive AreaOptimized_high -verilog_define [list K9_GBA_PORTABLE CONFIG_H K9_MENU_MEM=\"[file join $root rtl menu_text.mem]\" K9_FONT_MEM=\"[file join $root rtl font8x8.mem]\"]
set_property CLOCK_DEDICATED_ROUTE BACKBONE [get_nets -of_objects [get_pins clocks/nes_mmcm/CLKIN1]]
report_utilization -hierarchical -file [file join $out utilization_synth.rpt]
set iwram_cells [get_cells -hier -filter {NAME =~ *mem/iwram/* && REF_NAME =~ RAMB*}]
set eeprom_cells [get_cells -hier -filter {NAME =~ *mem/eeprom/* && REF_NAME =~ RAMB*}]
puts "K9GBA_RAM_CHECK IWRAM=[llength $iwram_cells] EEPROM=[llength $eeprom_cells]"
if {[llength $iwram_cells]<8 || [llength $eeprom_cells]<2} {error {GBA RAM optimized away}}
set_false_path -to [get_pins -hier -filter {NAME =~ *k9_mclk_meta_reg/D}]
write_checkpoint -force [file join $out synth.dcp]
source [file join $root scripts implement_gba.tcl]
exit
