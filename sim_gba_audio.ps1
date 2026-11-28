[CmdletBinding()]
param([string]$Source="build/gba/audio_src",[string]$VivadoBin="D:/XILINX/Vivado/2019.1/bin")
$ErrorActionPreference="Stop"
$root=Split-Path -Parent $MyInvocation.MyCommand.Path
$src=Join-Path $root $Source
foreach($name in @("sd_spi_speed","gba_audio")){
 $out=Join-Path $root ("build/gba/audio_sim/"+$name)
 New-Item -ItemType Directory -Force $out | Out-Null
 Push-Location $out
 try{
  $files=if($name-eq "sd_spi_speed"){@((Join-Path $root rtl/sd_spi.sv),(Join-Path $root tests/sd_card_model.sv))}else{
   @((Join-Path $src common_eprocreg_gba.sv)) + @(Get-ChildItem $src -Filter 'sound_*.v' | ForEach-Object FullName)
  }
  & (Join-Path $VivadoBin xvlog.bat) -sv -i $src @files (Join-Path $root ("tests/tb_"+$name+".sv"))
  if($LASTEXITCODE-ne 0){throw "compile $name failed"}
  & (Join-Path $VivadoBin xelab.bat) ("tb_"+$name) -s sim -timescale 1ns/1ps
  if($LASTEXITCODE-ne 0){throw "elaborate $name failed"}
  $log=(& (Join-Path $VivadoBin xsim.bat) sim -runall 2>&1|Out-String)
  $log | Write-Host
  if($LASTEXITCODE-ne 0 -or $log-notmatch 'PASS' -or $log-match '(?im)^\s*(Fatal:|ERROR:)'){throw "simulation $name failed"}
 }finally{Pop-Location}
}
Write-Host K9_GBA_AUDIO_SIM_PASS
