# Independent default-parameter storage resource probes for XC7A50T.
# The three original tops use OOC. A fourth, unchanged packed-controller top
# uses normal synthesis so Vivado inserts physical IOBUFs at its inout pins.
# OOC's 32 external-pin tricell conversion diagnostics remain visible and
# explicitly reviewed, not suppressed or changed in severity.
# Normal pin synthesis deliberately has no board XDC: its NSTD-1/UCIO-1
# critical DRC rules are reported separately as reviewed missing constraints.
# AVAL-250 is NOT a benign missing-constraints diagnostic: incompatible data
# and output-enable IOB flip-flop control sets must fail this resource gate.
# No clock constraints, place/route, bitstream generation, or board access.
# From the repository root, first create build/gba_memory_probe, then run:
# vivado -mode batch -source scripts/build_gba_memory_probe.tcl \
#   -log build/gba_memory_probe/vivado.log -journal build/gba_memory_probe/vivado.jou
# Optional K9_GBA_MEMORY_PROBE_OUT and K9_GBA_MEMORY_PROBE_LOG must match
# any changed output directory and the actual Vivado -log path.
set root [file normalize [file join [file dirname [info script]] ..]]
set out [file join $root build gba_memory_probe]
if {[info exists ::env(K9_GBA_MEMORY_PROBE_OUT)]} {
    set out [file normalize $::env(K9_GBA_MEMORY_PROBE_OUT)]
}
set probe_log [file join $out vivado.log]
if {[info exists ::env(K9_GBA_MEMORY_PROBE_LOG)]} {
    set probe_log [file normalize $::env(K9_GBA_MEMORY_PROBE_LOG)]
}
if {![file exists $probe_log]} {
    error "Missing current Vivado log: use -log $probe_log"
}
set probes [list gba_rom_cache gba_masked_memory sdram_gba_packed sdram_gba_packed_pin]
foreach module [list gba_rom_cache gba_masked_memory sdram_gba_packed] {
    set source [file join $root rtl gba ${module}.sv]
    if {![file exists $source]} { error "Missing source $source" }
}
file mkdir $out
set_param general.maxThreads 8
set_msg_config -severity {CRITICAL WARNING} -limit 10000
set summary [open [file join $out summary.tsv] w]
puts $summary "probe\tsynthesis_mode\tmessage_critical_warnings\tmessage_errors\tdrc_error_rules\tdrc_critical_rules\tdrc_aval250_rules\tparameters\tstatus"
set failed 0
foreach probe $probes {
    set module $probe
    set mode out_of_context
    if {$probe eq "sdram_gba_packed_pin"} {
        set module sdram_gba_packed
        set mode default
    }
    set module_out [file join $out $probe]
    file mkdir $module_out
    # Freeze the exact source used; another agent may be editing RTL while
    # probes run. Never patch the source or apply parameter overrides here.
    set snapshot [file join $module_out ${module}.sv]
    file copy -force [file join $root rtl gba ${module}.sv] $snapshot
    set log_start [file size $probe_log]
    puts "GBA_MEMORY_PROBE_BEGIN: $probe mode=$mode (all parameters default)"
    # A fresh in-memory project for every top prevents retained source files,
    # constraints, elaboration, netlists, or open designs crossing probes.
    create_project -in_memory -part xc7a50t-fgg484-1 ${probe}_project
    cd $module_out
    read_verilog -sv $snapshot
    if {$mode eq "out_of_context"} {
        synth_design -top $module -part xc7a50t-fgg484-1 -mode out_of_context \
            -flatten_hierarchy rebuilt
    } else {
        synth_design -top $module -part xc7a50t-fgg484-1 -flatten_hierarchy rebuilt
    }
    report_utilization -file [file join $module_out utilization_synth.rpt]
    report_utilization -hierarchical -file [file join $module_out utilization_synth_hier.rpt]
    write_checkpoint -force [file join $module_out synth.dcp]
    opt_design
    report_utilization -file [file join $module_out utilization_opt.rpt]
    report_utilization -hierarchical -file [file join $module_out utilization_opt_hier.rpt]
    report_drc -file [file join $module_out drc_opt.rpt]
    write_checkpoint -force [file join $module_out opt.dcp]
    close_project
    # Vivado 2019.1 has neither redirect nor get_messages; retain the relevant
    # portion of the actual -log file. The complete Vivado log is authoritative.
    set current_log [open $probe_log r]
    fconfigure $current_log -translation binary
    seek $current_log $log_start start
    set module_log [read $current_log]
    close $current_log
    set saved_log [open [file join $module_out messages.log] w]
    puts $saved_log $module_log
    close $saved_log
    set critical [regexp -all -inline -line {^CRITICAL WARNING:.*$} $module_log]
    set errors [regexp -all -inline -line {^ERROR:.*$} $module_log]
    set critical_file [open [file join $module_out critical_warnings.txt] w]
    foreach message $critical { puts $critical_file $message }
    close $critical_file
    set error_file [open [file join $module_out errors.txt] w]
    foreach message $errors { puts $error_file $message }
    close $error_file
    set drc_file [open [file join $module_out drc_opt.rpt] r]
    set drc_text [read $drc_file]
    close $drc_file
    set drc_errors [regexp -all -line {^\|[^\r\n]*\|[ \t]*Error[ \t]*\|} $drc_text]
    set drc_critical [regexp -all -line {^\|[^\r\n]*\|[ \t]*Critical Warning[ \t]*\|} $drc_text]
    set drc_aval250 [regexp -all -line {^\|[ \t]*AVAL-250[ \t]*\|} $drc_text]
    set status PASS
    set reviewed_pin_tristates 0
    if {$probe eq "sdram_gba_packed" && [llength $critical] == 32} {
        set reviewed_pin_tristates 1
        foreach message $critical {
            if {![regexp {^CRITICAL WARNING: \[Synth 8-5799\] Converted tricell instance '[^']+' to logic[\r\n]*$} $message]} {
                set reviewed_pin_tristates 0
            }
        }
    }
    set reviewed_pin_constraints [expr {
        $probe eq "sdram_gba_packed_pin" && $drc_critical == 2 &&
        [regexp -line {^\| NSTD-1[ \t]*\| Critical Warning[ \t]*\|} $drc_text] &&
        [regexp -line {^\| UCIO-1[ \t]*\| Critical Warning[ \t]*\|} $drc_text]
    }]
    if {$drc_aval250} {
        set status REVIEW_REQUIRED
        set failed 1
    } elseif {$reviewed_pin_tristates && ![llength $errors] && !$drc_errors && !$drc_critical} {
        set status REVIEWED_EXTERNAL_PIN_TRISTATES
    } elseif {$reviewed_pin_constraints && ![llength $critical] && ![llength $errors] && !$drc_errors} {
        set status REVIEWED_UNCONSTRAINED_PIN_PROBE
    } elseif {[llength $critical] || [llength $errors] || $drc_errors || $drc_critical} {
        set status REVIEW_REQUIRED
        set failed 1
    }
    puts $summary "$probe\t$mode\t[llength $critical]\t[llength $errors]\t$drc_errors\t$drc_critical\t$drc_aval250\tdefault\t$status"
    flush $summary
    puts "GBA_MEMORY_PROBE_RESULT: $probe critical=[llength $critical] errors=[llength $errors] drc_error_rules=$drc_errors drc_critical_rules=$drc_critical drc_aval250_rules=$drc_aval250 status=$status"
}
close $summary
puts "GBA_MEMORY_RESOURCE_PROBE_ONLY: no timing closure, no bitstream, no board validation"
if {$failed} { error "Memory probe has critical/error diagnostics; inspect reports" }
exit
