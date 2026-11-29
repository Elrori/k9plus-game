# GBA-shell resource check, independent of the unmodified GBA CPU/PPU.
set root [file normalize [file join [file dirname [info script]] ..]]
set out [file join $root build gba shell_probe]
file mkdir $out
read_verilog -sv [file join $root rtl k9_uart_pad.sv]
read_verilog -sv [file join $root rtl k9_system.sv]
synth_design -mode out_of_context -top k9_system -part xc7a50t-fgg484-1 -generic {CORE_TYPE=4 CLK_HZ=66666667 MAX_ROM_BYTES=33554432} -verilog_define [list K9_MENU_MEM=\"[file join $root rtl menu_text.mem]\"]
opt_design
report_utilization -file [file join $out utilization.rpt]
write_checkpoint -force [file join $out synth.dcp]
puts GBA_SHELL_RESOURCE_PROBE_PASS
exit
