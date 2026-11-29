# Offline synthesis only; writes no accepted release or connected hardware.
set root [file normalize [file join [file dirname [info script]] ..]]
set out [file join $root build uart_pad_synth]
file mkdir $out
read_verilog -sv [file join $root rtl k9_uart_pad.sv]
foreach hz {21484375 33333333 66666667} {
    synth_design -mode out_of_context -top k9_uart_pad -part xc7a50t-fgg484-1 -generic CLK_HZ=$hz
    create_clock -period [expr {1000000000.0/$hz}] [get_ports clk]
    set_false_path -from [get_ports {rx rst}]
    opt_design
    report_utilization -file [file join $out uart_${hz}_util.rpt]
    report_timing_summary -file [file join $out uart_${hz}_timing.rpt]
    set bram [get_cells -hier -filter {REF_NAME =~ RAMB*}]
    if {[llength $bram] != 0} {error {UART unexpectedly consumes block RAM}}
    puts "K9_UART_SYNTH_PASS CLK_HZ=$hz BRAM=0"
    close_design
}
exit
