# Volatile FPGA configuration only. No cfgmem/Flash operations.
set root [file normalize [file join [file dirname [info script]] ..]]
set bit [file join $root build gba k9gba.bit]
if {![file exists $bit]} {error "Missing GBA bitstream"}
# Vivado exports its Python 2 PYTHONHOME; Python 3 -E ignores that pollution.
puts [exec python -E [file join $root scripts gba_build_manifest.py] --check]
open_hw
connect_hw_server
open_hw_target
set dev [lindex [get_hw_devices xc7a50t*] 0]
if {$dev eq ""} {error "K9 FPGA not found"}
set_property PROGRAM.FILE $bit $dev
program_hw_devices $dev
refresh_hw_device $dev
puts K9GBA_VOLATILE_JTAG_PROGRAM_PASS
close_hw
exit
