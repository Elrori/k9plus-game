# Audit the actual routed image, including the oversampled SPI output budget.
# argv: directory, top name. No hardware writes.
set out [file normalize [lindex $argv 0]]
set top [lindex $argv 1]
open_checkpoint [file join $out routed.dcp]
set blackboxes [get_cells -hier -quiet -filter {IS_BLACKBOX == 1}]
if {[llength $blackboxes]} {error "Unresolved black boxes: $blackboxes"}
foreach {port pin} {spi_sck N4 spi_mosi P4 spi_miso M6 spi_cs_n L5 spi_ready L3} {
    if {[get_property PACKAGE_PIN [get_ports $port]] ne $pin || [get_property IOSTANDARD [get_ports $port]] ne "LVCMOS33"} {error "SPI pin mismatch: $port"}
}
set miso_reg [get_cells -hier -filter {NAME =~ *link/miso_reg}]
if {[llength $miso_reg]!=1} {error "SPI MISO register missing"}
set_max_delay -datapath_only 15 -from $miso_reg -to [get_ports spi_miso]
set_false_path -from [get_ports spi_cs_n] -to [get_ports spi_miso]
if {[llength [get_cells -hier -filter {REF_NAME =~ MMCME2*}]]!=2} {error "Unexpected MMCM count"}
if {[llength [get_ports -quiet eth_*]] || [llength [get_ports -quiet pad_uart_rx]]} {error "Legacy transport remains"}
set ram [get_cells -hier -filter {NAME =~ link/* && REF_NAME =~ RAMB*}]
if {[llength $ram]!=2} {error "SPI mailbox RAM inference changed"}
set sw [get_property SLACK [lindex [get_timing_paths -setup -max_paths 1] 0]]
set hw [get_property SLACK [lindex [get_timing_paths -hold -max_paths 1] 0]]
if {$sw<0 || $hw<0} {error "Timing failed: $sw / $hw"}
report_timing -from $miso_reg -to [get_ports spi_miso] -file [file join $out spi_output_timing.rpt]
report_timing_summary -max_paths 20 -file [file join $out timing_route.rpt]
report_utilization -hierarchical -file [file join $out utilization_route_hier.rpt]
report_drc -file [file join $out drc_final.rpt]
report_route_status -file [file join $out route_status.rpt]
set audit_only [expr {[llength $argv]>2 && [lindex $argv 2] eq "audit"}]
if {!$audit_only} {
write_checkpoint -force [file join $out routed.dcp]
write_bitstream -force [file join $out ${top}.bit]
write_cfgmem -force -format bin -interface SPIx1 -size 16 -loadbit "up 0x0 [file join $out ${top}.bit]" -file [file join $out ${top}.bin]
}
set fh [open [file join $out spi_acceptance.json] w]
puts $fh [format {{"top":"%s","setup_ns":%s,"hold_ns":%s,"mailbox_ramb18":2,"mmcm":2,"blackboxes":0,"pins":{"sck":"N4","mosi":"P4","miso":"M6","cs":"L5","ready":"L3"}}} $top $sw $hw]
close $fh
puts "K9_SPI_ROUTED_PASS TOP=$top SETUP=$sw HOLD=$hw RAMS=[llength $ram]"
if {![info exists ::k9_spi_audit_no_exit]} {exit}
