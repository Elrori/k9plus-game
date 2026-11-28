# Reload existing configuration only: never erase/program configuration flash.
open_hw
connect_hw_server
open_hw_target
set dev [lindex [get_hw_devices xc7a50t*] 0]
if {$dev eq ""} {error "FPGA not found"}
boot_hw_device $dev
puts EXISTING_FLASH_BOOT_REQUESTED
close_hw
exit
