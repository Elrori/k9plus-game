set root [file normalize [file join [file dirname [info script]] ..]]
cd $root
exec python -E scripts/prep_snes_src.py
set out [file join $root build snes]
set_property include_dirs [list $out/src $out/src/spc700] [current_fileset]
source $out/sources.tcl
synth_design -top main -part xc7a50t-fgg484-1 -mode out_of_context -flatten_hierarchy rebuilt
report_utilization -file $out/core_utilization.rpt
write_checkpoint -force $out/core_synth.dcp
puts "SNES_CORE_SYNTH_PASS"
exit
