# Offline acceptance of completed routed checkpoints. Never opens hardware.
set root [file normalize [file join [file dirname [info script]] ..]]
set report_dir [file join $root build wireless_acceptance]
file mkdir $report_dir
foreach {kind checkpoint} {nes routed.dcp gb gb/routed.dcp gba gba/routed.dcp} {
    if {[llength $argv] && [lsearch -exact $argv $kind] < 0} {continue}
    open_checkpoint [file join $root build $checkpoint]
    set blackboxes [get_cells -hier -quiet -filter {IS_BLACKBOX == 1}]
    if {[llength $blackboxes]} {error "$kind unresolved black boxes: $blackboxes"}
    set port [get_ports -quiet pad_uart_rx]
    if {[llength $port] != 1} {error "$kind UART port missing"}
    if {[get_property PACKAGE_PIN $port] ne "N4" || [get_property IOSTANDARD $port] ne "LVCMOS33"} {
        error "$kind UART pin/electrical constraint mismatch"
    }
    if {![get_property PULLUP $port]} {error "$kind UART pull-up missing"}
    set sync [get_cells -hier -quiet -filter {NAME =~ *wireless_pad*rx_sync_reg* && ASYNC_REG == TRUE}]
    if {[llength $sync] != 2} {error "$kind requires both UART synchronizer stages"}
    set sinks [all_fanout -flat -endpoints_only -from $port]
    if {[llength $sinks] != 1 || [file tail [get_property NAME $sinks]] ne "D" || [file tail [file dirname [get_property NAME $sinks]]] ne {rx_sync_reg[0]}} {
        error "$kind UART input bypasses its first synchronizer: $sinks"
    }
    set sw [get_property SLACK [lindex [get_timing_paths -setup -max_paths 1] 0]]
    set hw [get_property SLACK [lindex [get_timing_paths -hold -max_paths 1] 0]]
    if {$sw < 0 || $hw < 0} {error "$kind routed timing failed"}
    report_drc -checks {NSTD-1 UCIO-1} -file [file join $report_dir ${kind}_io_drc.rpt]
    set fh [open [file join $report_dir ${kind}.json] w]
    puts $fh [format {{"core":"%s","setup_ns":%s,"hold_ns":%s,"uart_pin":"N4","uart_io":"LVCMOS33","uart_pullup":true,"synchronizer_stages":2,"black_boxes":0}} $kind $sw $hw]
    close $fh
    puts "K9_WIRELESS_ROUTED_PASS $kind SETUP=$sw HOLD=$hw PIN=N4 SYNC=2"
    close_design
}
exit
