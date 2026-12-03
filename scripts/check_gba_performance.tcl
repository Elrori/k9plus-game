# Isolated comparison; not a P&R closure proof and never programs hardware.
# Pass baseline RTL directory and output directory as -tclargs.
if {[llength $argv] != 2} {error {Expected baseline RTL directory and output directory}}
set root [file normalize [file join [file dirname [info script]] ..]]
set baseline [file normalize [lindex $argv 0]]
set out [file normalize [lindex $argv 1]]
file mkdir $out
set_param general.maxThreads 4
foreach variant {baseline candidate} {
 foreach module {gba_resident_bridge gba_masked_memory gba_rom_cache} {
  create_project -in_memory -part xc7a50t-fgg484-1
  set source [file join $root rtl gba $module.sv]
  if {$variant eq "baseline"} {set source [file join $baseline $module.sv]}
  read_verilog -sv $source
  set options {}
  if {$variant eq "candidate" && $module eq "gba_masked_memory"} {set options {-generic WORD_CACHE_ENABLE=1}}
  synth_design -top $module -part xc7a50t-fgg484-1 -mode out_of_context {*}$options
  report_utilization -file [file join $out ${variant}_${module}_util.rpt]
  close_project
 }
}
exit
