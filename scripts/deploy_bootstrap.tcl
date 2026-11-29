# Volatile bootstrap only. Refuse multiple JTAG targets/devices.
set root [file normalize [file join [file dirname [info script]] ..]]
open_hw
connect_hw_server
set targets [get_hw_targets]
if {[llength $targets] != 1} {error {Connect exactly one K9+ JTAG cable before deployment}}
current_hw_target [lindex $targets 0]
open_hw_target
set devices [get_hw_devices]
if {[llength $devices] != 1} {error {Expected exactly one FPGA in the JTAG chain}}
set dev [lindex $devices 0]
if {![string match xc7a50t* [get_property NAME $dev]]} {error {Expected XC7A50T FPGA}}
current_hw_device $dev
refresh_hw_device $dev
puts "K9_DEPLOY_TARGET=[get_property NAME [current_hw_target]] DEVICE=[get_property NAME $dev]"
set bit [file join $root build k9nes.bit]
if {[info exists ::env(K9_BOOTSTRAP_BIT)]} {set bit $::env(K9_BOOTSTRAP_BIT)}
if {![file isfile $bit]} {error "Validated bootstrap image not found: $bit"}
set_property PROGRAM.FILE $bit $dev
program_hw_devices $dev
refresh_hw_device $dev
puts K9_DEPLOY_VOLATILE_BOOTSTRAP_PASS
close_hw
exit
