# Compatibility entry point: current wireless firmware uses SPI, not UART.
# Offline only; build.ps1's default output directories.
set root [file normalize [file join [file dirname [info script]] ..]]
set selected $argv
set ::k9_spi_audit_no_exit 1
foreach {kind directory top} {nes build k9nes gb build/gb k9gb gba build/gba k9gba} {
    if {[llength $selected] && [lsearch -exact $selected $kind]<0} {continue}
    set argv [list [file join $root $directory] $top audit]
    source [file join $root scripts check_spi_routed.tcl]
    close_design
}
exit
