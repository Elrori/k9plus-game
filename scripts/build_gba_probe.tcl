# Resource-only GBATang gate for K9+; no place/route or bitstream generation.
# Prepare first: python scripts/prep_gba_probe.py --source <pinned-checkout>
# Optional K9_GBA_PROBE_OUT overrides build/gba_probe. K9_VIVADO_ROOT overrides
# the Vivado install directory (otherwise derived from the running executable).
# Invoke with -log build/gba_probe/vivado.log; K9_GBA_PROBE_LOG can override
# the exact -log path. Vivado 2019.1 has neither redirect nor get_messages.
set root [file normalize [file join [file dirname [info script]] ..]]
set out [file join $root build gba_probe]
if {[info exists ::env(K9_GBA_PROBE_OUT)]} {
    set out [file normalize $::env(K9_GBA_PROBE_OUT)]
}
set probe_log [file join $out vivado.log]
if {[info exists ::env(K9_GBA_PROBE_LOG)]} {
    set probe_log [file normalize $::env(K9_GBA_PROBE_LOG)]
}
if {![file exists $probe_log]} {
    error "Missing current Vivado log: use -log $probe_log or set K9_GBA_PROBE_LOG"
}
if {![file exists [file join $out source_list.tcl]]} {
    error "Run scripts/prep_gba_probe.py first (missing source_list.tcl)"
}
set vivado_root [file dirname [file dirname [info nameofexecutable]]]
if {[info exists ::env(K9_VIVADO_ROOT)]} {
    set vivado_root [file normalize $::env(K9_VIVADO_ROOT)]
}
set xpm [file join $vivado_root data ip xpm xpm_memory hdl xpm_memory.sv]
if {![file exists $xpm]} { error "Cannot find Vivado XPM memory library: $xpm" }
set_param general.maxThreads 8
set_msg_config -severity {CRITICAL WARNING} -limit 10000
file mkdir $out
cd $out
source [file join $out source_list.tcl]
read_verilog -sv $xpm
set_property include_dirs $gba_probe_includes [current_fileset]
read_verilog -sv $gba_probe_sources
synth_design -top gba_core_probe -part xc7a50t-fgg484-1 -mode out_of_context \
    -flatten_hierarchy rebuilt -verilog_define [list VERILATOR CONFIG_H]
report_utilization -file [file join $out utilization_synth.rpt]
report_utilization -hierarchical -file [file join $out utilization_synth_hier.rpt]
write_checkpoint -force [file join $out gba_core_probe_synth.dcp]
# Critical warnings are not suppressed. Vivado's complete log is authoritative.
set synthesis_log [open $probe_log r]
set critical [regexp -all -inline -line {^CRITICAL WARNING:.*$} [read $synthesis_log]]
close $synthesis_log
set critical_file [open [file join $out critical_warnings.txt] w]
foreach message $critical { puts $critical_file $message }
close $critical_file
opt_design
report_utilization -file [file join $out utilization_opt.rpt]
report_utilization -hierarchical -file [file join $out utilization_opt_hier.rpt]
report_drc -file [file join $out drc_opt.rpt]
write_checkpoint -force [file join $out gba_core_probe_opt.dcp]
puts "GBA_RESOURCE_PROBE_ONLY: no timing closure, no bitstream, no board validation"
exit
