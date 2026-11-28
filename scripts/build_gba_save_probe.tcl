# Resource gate for the persistence block; no bitstream or hardware writes.
set root [file normalize [file join [file dirname [info script]] ..]]
set out [file join $root build gba save_probe]
file mkdir $out
read_verilog -sv [file join $root rtl gba gba_save_store.sv]
synth_design -mode out_of_context -top gba_save_store -part xc7a50t-fgg484-1
report_utilization -file [file join $out utilization.rpt]
write_checkpoint -force [file join $out synth.dcp]
puts GBA_SAVE_RESOURCE_PROBE_PASS
exit
