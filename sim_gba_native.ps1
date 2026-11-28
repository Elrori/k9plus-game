[CmdletBinding()]
param([string]$VivadoBin="D:/XILINX/Vivado/2019.1/bin")
$ErrorActionPreference="Stop"
$root=Split-Path -Parent $MyInvocation.MyCommand.Path
$out=Join-Path $root "build/gba/native_sim"
New-Item -ItemType Directory -Force $out | Out-Null
Push-Location $out
try {
 & "$VivadoBin/xvlog.bat" -sv "$root/rtl/gba/gba_save_store.sv" "$root/rtl/gba/gba_native_runtime.sv" "$root/tests/tb_gba_native_runtime.sv" "$root/tests/tb_gba_save_store.sv"
 if($LASTEXITCODE-ne 0){throw "native compile failed"}
 $cases=@(
  @{top="tb_gba_native_runtime";name="runtime";args=@()},
  @{top="tb_gba_save_store";name="flash1";args=@()},
  @{top="tb_gba_save_sram";name="sram4";args=@()},
  @{top="tb_gba_save_eeprom";name="eeprom8";args=@()},
  @{top="tb_gba_save_card32";name="card32";args=@()}
 )
 foreach($case in $cases){
  $opts=$case.args
  & "$VivadoBin/xelab.bat" $case.top @opts -s $case.name -timescale 1ns/1ps
  if($LASTEXITCODE-ne 0){throw "native elaboration failed"}
  $log=(& "$VivadoBin/xsim.bat" $case.name -runall 2>&1 | Out-String)
  $log | Write-Host
  if($LASTEXITCODE-ne 0 -or $log-notmatch '_PASS' -or $log-match '(?im)^\s*(Fatal:|ERROR:)'){throw "native simulation failed: $($case.name)"}
 }
} finally {Pop-Location}
Write-Host K9_GBA_NATIVE_SIM_PASS
