# Export only; no hardware access and no cfgmem programming.
set root [file normalize [file join [file dirname [info script]] ..]]
puts [exec python -E [file join $root scripts gba_build_manifest.py] --check]
write_cfgmem -force -format bin -interface spix1 -size 16 -loadbit [list up 0x00000000 [file join $root build gba k9gba.bit]] -file [file join $root build gba k9gba.bin]
puts K9GBA_FLASH_EXPORT_PASS
exit
