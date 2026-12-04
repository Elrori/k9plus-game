[CmdletBinding()]
param([string]$VivadoBin="D:/exe/Xilinx/Vivado/2019.1/bin",
      [string]$Rtl="rtl/gba",[string]$Output="build/gba_perf_20261203/path",
      [int]$Fast=0,[ValidateSet(1,2,4)][int]$Ways=1,[switch]$Baseline)
$ErrorActionPreference="Stop"
$root=Split-Path -Parent $MyInvocation.MyCommand.Path
$out=Join-Path $root $Output
New-Item -ItemType Directory -Force $out | Out-Null
$tb=Get-Content (Join-Path $root tests/tb_gba_memory_path.sv) -Raw
if($Baseline){
 if($Ways-ne 1){throw 'Legacy baseline supports only Ways=1'}
 $tb=$tb.Replace("gba_masked_memory #(.WORD_CACHE_ENABLE(OPTIMIZED))","gba_masked_memory")
 $tb=$tb.Replace("gba_paged_storage #(.SD_FAST_LOW(FAST ? 3 : 2),.CACHE_WAYS(WAYS))","gba_paged_storage")
 $tb=$tb.Replace(",`r`n .profile_map(stage_map),.profile_token(stage_token),.profile_transfer(stage_transfer),.profile_fill(stage_fill)","")
 $tb=$tb.Replace(",`n .profile_map(stage_map),.profile_token(stage_token),.profile_transfer(stage_transfer),.profile_fill(stage_fill)","")
}
Set-Content (Join-Path $out tb_path.sv) $tb
$files=@("gba_resident_bridge","gba_paged_storage","gba_rom_cache","gba_backup_flash","gba_masked_memory","sdram_gba_packed") | ForEach-Object {Join-Path $root ($Rtl+"/"+$_+".sv")}
Push-Location $out
try {
 & (Join-Path $VivadoBin xvlog.bat) -sv @files (Join-Path $root tests/gba_perf_sdram_model.sv) tb_path.sv
 if($LASTEXITCODE-ne 0){throw "compile failed"}
 $profile=if($Baseline){0}else{1}
 & (Join-Path $VivadoBin xelab.bat) tb_gba_memory_path -s sim -timescale 1ns/1ps -generic_top ('"FAST='+$Fast+'"') -generic_top ('"WAYS='+$Ways+'"') -generic_top ('"PROFILE='+$profile+'"')
 if($LASTEXITCODE-ne 0){throw "elaboration failed"}
 $log=(& (Join-Path $VivadoBin xsim.bat) sim -runall 2>&1 | Out-String)
 $log | Set-Content results.log
 $log | Write-Host
 if($LASTEXITCODE-ne 0 -or $log-notmatch 'GBA_MEMORY_PATH_PASS' -or $log-match '(?im)^\s*(Fatal:|ERROR:)'){throw "path test failed"}
}finally{Pop-Location}
