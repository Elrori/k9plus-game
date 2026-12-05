# Parse/elaborate complete existing top-level source sets, without implementation
# or writing release checkpoints/bitstreams. Reuse authoritative build lists.
set root [file normalize [file join [file dirname [info script]] ..]]
set ::env(K9_VIVADO_ROOT) [file dirname [file dirname [info nameofexecutable]]]
set ::env(K9_VIVADO_ROOT) D:/XILINX/Vivado/2019.1
set kind [lindex $argv 0]
switch -- $kind {
    nes {set file build.tcl; set stop {synth_design -top k9nes_top}; set top k9nes_top}
    gb {set file build_gb.tcl; set stop {foreach {top source}}; set top k9gb_top}
    gba {set file build_gba.tcl; set stop {set fh [open}; set top k9gba_top}
    default {error {Specify nes, gb or gba}}
}
set h [open [file join $root scripts $file]]; set source [read $h]; close $h
set boundary [string first $stop $source]
if {$boundary<0} {error {Cannot locate source-list boundary; no build executed}}
set argv {}
eval [string range $source 0 [expr {$boundary-1}]]
set top [dict get [dict create nes k9nes_top gb k9gb_top gba k9gba_top] $kind]
set defines [expr {$kind eq "gba" ? [list K9_GBA_PORTABLE CONFIG_H K9_MENU_MEM=\"[file join $root rtl menu_text.mem]\" K9_FONT_MEM=\"[file join $root rtl font8x8.mem]\"] : $defines}]
synth_design -rtl -top $top -part xc7a50t-fgg484-1 -verilog_define $defines
if {[llength [get_ports -quiet {spi_sck spi_mosi spi_miso spi_cs_n spi_ready}]]!=5} {error {SPI top ports missing}}
puts "K9_PAD_TOP_ELAB_PASS $kind"
exit
