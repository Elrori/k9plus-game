[CmdletBinding()]
param([string]$Rom="build/gba_research/core_audit/GBA_MiSTer/sim/tests/armwrestler.gba",
      [string]$Source="build/gba/frozen",
      [string]$Output="build/gba/core_sim",
      [string]$VivadoBin="D:/XILINX/Vivado/2019.1/bin",[switch]$Performance)
$ErrorActionPreference="Stop"
$root=Split-Path -Parent $MyInvocation.MyCommand.Path
$out=Join-Path $root $Output
New-Item -ItemType Directory -Force $out | Out-Null
python scripts/gba_rom_hex.py $Rom (Join-Path $out rom.hex)
if($LASTEXITCODE-ne 0){throw "ROM generation failed"}
$src=Join-Path $root $Source
$files=[regex]::Matches((Get-Content (Join-Path $src source_list.tcl) -Raw),'\{([^}]+\.(?:v|sv))\}') | ForEach-Object {$_.Groups[1].Value}
Push-Location $out
try {
 Copy-Item (Join-Path $src gba_bios_cultofgba.hex) . -Force
 & (Join-Path $VivadoBin xvlog.bat) -sv -i $src -d K9_GBA_PORTABLE -d CONFIG_H "D:/XILINX/Vivado/2019.1/data/ip/xpm/xpm_memory/hdl/xpm_memory.sv" "D:/XILINX/Vivado/2019.1/data/verilog/src/glbl.v" @files (Join-Path $root rtl/gba/gba_clock_pause.sv) (Join-Path $root tests/tb_gba_core.sv)
 if($LASTEXITCODE-ne 0){throw "compile failed"}
 & (Join-Path $VivadoBin xelab.bat) tb_gba_core glbl -L unisims_ver -s sim -timescale 1ns/1ps
 if($LASTEXITCODE-ne 0){throw "elaboration failed"}
 $opts=if($Performance){@('--testplusarg','performance')}else{@()}
 $log=(& (Join-Path $VivadoBin xsim.bat) sim -runall @opts 2>&1 | Out-String)
 $log | Write-Host
 if($log-notmatch 'GBA_CORE_SMOKE_PASS' -or $log-match '(?im)^\s*(Fatal:|ERROR:)'){throw "core smoke failed"}
}finally{Pop-Location}
