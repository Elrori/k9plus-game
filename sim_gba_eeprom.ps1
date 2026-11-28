[CmdletBinding()]
param([string]$VivadoBin="D:/XILINX/Vivado/2019.1/bin")
$ErrorActionPreference="Stop"
$root=Split-Path -Parent $MyInvocation.MyCommand.Path
$out=Join-Path $root "build/gba/eeprom_serial"
New-Item -ItemType Directory -Force $out | Out-Null
Push-Location $out
try {
 & (Join-Path $VivadoBin xvlog.bat) -sv -d K9_GBA_PORTABLE "D:/XILINX/Vivado/2019.1/data/ip/xpm/xpm_memory/hdl/xpm_memory.sv" (Join-Path $root "build/gba/frozen/mem_eeprom.sv") (Join-Path $root "build/gba/frozen/memory_gba_eeprom.sv") (Join-Path $root "tests/tb_gba_eeprom.sv")
 if($LASTEXITCODE-ne 0){throw "EEPROM compile failed"}
 & (Join-Path $VivadoBin xelab.bat) tb_gba_eeprom -s sim -timescale 1ns/1ps
 if($LASTEXITCODE-ne 0){throw "EEPROM elaboration failed"}
 $log=(& (Join-Path $VivadoBin xsim.bat) sim -runall 2>&1|Out-String)
 $log | Write-Host
 if($LASTEXITCODE-ne 0 -or $log-notmatch 'GBA_EEPROM_SERIAL_PASS' -or $log-match '(?im)^(Fatal:|ERROR:)'){throw "EEPROM simulation failed"}
} finally {Pop-Location}
