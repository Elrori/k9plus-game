[CmdletBinding()]
param([string]$VivadoBin="D:/exe/Xilinx/Vivado/2019.1/bin",[int]$Fast=1,[int]$Frames=6,[ValidateSet(1,2,4)][int]$Ways=1,[ValidateSet(0,1)][int]$Pace=0,
 [string]$Output="build/gba_perf_20261203/integrated",
 [string]$Source="build/gba_perf_20261203/core",[string]$Rtl="rtl/gba",
 [string]$Rom,[switch]$Baseline,[switch]$ReadableDma)
$ErrorActionPreference="Stop"
$root=Split-Path -Parent $MyInvocation.MyCommand.Path
$src=Join-Path $root $Source
$out=Join-Path $root $Output
New-Item -ItemType Directory -Force $out | Out-Null
if($Rom){
 python (Join-Path $root scripts/gba_rom_bytes.py) $Rom (Join-Path $out rom_bytes.hex)
 if($LASTEXITCODE-ne 0){throw "ROM conversion failed"}
}
if(!(Test-Path (Join-Path $out rom_bytes.hex))){throw "Pass -Rom to create the private simulation image"}
$tb=Get-Content (Join-Path $root tests/tb_gba_integrated.sv) -Raw
if($Baseline){
 if($Ways-ne 1){throw 'Legacy baseline supports only Ways=1'}
 if($Pace-ne 0){throw 'Legacy baseline supports only Pace=0'}
 $tb=$tb.Replace('gba_clock_pause #(.TARGET_HZ(FAST&&PACE ? 16777216 : 0))','gba_clock_pause')
 $tb=$tb.Replace(',.request_paused(request_paused)','').Replace('wait(request_paused)','wait(paused)')
 $tb=$tb.Replace("gba_masked_memory #(.WORD_CACHE_ENABLE(1))","gba_masked_memory")
 $tb=$tb.Replace("gba_paged_storage #(.SD_FAST_LOW(FAST ? 3 : 2),.CACHE_WAYS(WAYS))","gba_paged_storage")
}
Set-Content (Join-Path $out tb_integrated.sv) $tb
$files=[regex]::Matches((Get-Content (Join-Path $src source_list.tcl) -Raw),'\{([^}]+\.(?:v|sv))\}') | ForEach-Object {$_.Groups[1].Value}
$rtls=@("gba_clock_pause","gba_resident_bridge","gba_paged_storage","gba_rom_cache","gba_backup_flash","gba_masked_memory","sdram_gba_packed") | ForEach-Object {Join-Path $root ($Rtl+"/"+$_+".sv")}
$vivado=Split-Path -Parent $VivadoBin
Push-Location $out
try {
 Copy-Item (Join-Path $src gba_bios_cultofgba.hex) . -Force
 & (Join-Path $VivadoBin xvlog.bat) -sv -i $src -d K9_GBA_PORTABLE -d CONFIG_H (Join-Path $vivado data/ip/xpm/xpm_memory/hdl/xpm_memory.sv) (Join-Path $vivado data/verilog/src/glbl.v) @files @rtls (Join-Path $root tests/gba_perf_sdram_model.sv) (Join-Path $out tb_integrated.sv)
 if($LASTEXITCODE-ne 0){throw "compile failed"}
 & (Join-Path $VivadoBin xelab.bat) tb_gba_integrated glbl -L unisims_ver -s sim -timescale 1ns/1ps -generic_top ('"FAST='+$Fast+'"') -generic_top ('"WAYS='+$Ways+'"') -generic_top ('"PACE='+$Pace+'"')
 if($LASTEXITCODE-ne 0){throw "elaboration failed"}
 $extra=if($ReadableDma){@('--testplusarg','dma_readable')}else{@()}
 $log=(& (Join-Path $VivadoBin xsim.bat) sim -runall --testplusarg ('"frames='+$Frames+'"') @extra 2>&1 | Out-String)
 $log | Set-Content results.log
 $log | Write-Host
 if($LASTEXITCODE-ne 0 -or $log-notmatch 'GBA_INTEGRATED_PASS' -or $log-match '(?im)^\s*(Fatal:|ERROR:)'){throw "integrated test failed"}
}finally{Pop-Location}
