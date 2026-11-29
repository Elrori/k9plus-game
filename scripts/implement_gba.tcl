# Called only after full synthesis or a source-fresh checkpoint is loaded.
# Prevent automatic BRAM power-enable replication on the nearly full Artix.
opt_design -directive NoBramPowerOpt
opt_design -remap -control_set_merge
# Improve LUT packing without BRAM power replication or functional RTL changes.
opt_design -aggressive_remap
report_utilization -file [file join $out utilization_opt.rpt]
report_control_sets -verbose -file [file join $out control_sets_opt.rpt]
set iwram_cells [get_cells -hier -filter {NAME =~ *mem/iwram/* && REF_NAME =~ RAMB*}]
set eeprom_cells [get_cells -hier -filter {NAME =~ *mem/eeprom/* && REF_NAME =~ RAMB*}]
puts "K9GBA_RAM_CHECK IWRAM=[llength $iwram_cells] EEPROM=[llength $eeprom_cells]"
if {[llength $iwram_cells]<8 || [llength $eeprom_cells]<2} {error {GBA RAM optimized away}}
place_design -directive Explore
phys_opt_design -directive AggressiveExplore
route_design -directive Explore
phys_opt_design -directive AggressiveExplore
report_drc -file [file join $out drc_route.rpt]
report_utilization -file [file join $out utilization_route.rpt]
report_timing_summary -max_paths 20 -file [file join $out timing_route.rpt]
write_checkpoint -force [file join $out routed.dcp]
set sw [get_property SLACK [lindex [get_timing_paths -setup -max_paths 1] 0]]
set hw [get_property SLACK [lindex [get_timing_paths -hold -max_paths 1] 0]]
puts "K9GBA_SETUP_WNS=$sw K9GBA_HOLD_WNS=$hw"
if {$sw<0 || $hw<0} {error "Timing not closed; no bitstream"}
write_bitstream -force [file join $out k9gba.bit]
puts K9GBA_BUILD_PASS
