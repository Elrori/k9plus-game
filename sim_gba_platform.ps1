[CmdletBinding()]
param([string]$VivadoBin="D:/XILINX/Vivado/2019.1/bin")
$ErrorActionPreference="Stop"
$root=Split-Path -Parent $MyInvocation.MyCommand.Path
$vivadoRoot=Split-Path -Parent $VivadoBin
foreach($name in @("control","resident_bridge","backup_flash","video","paged_storage","clock_pause","save_store")){
 $out=Join-Path $root ("build/gba/platform_sim/"+$name)
 New-Item -ItemType Directory -Force $out | Out-Null
 Push-Location $out
 try{
  $rtl=if($name-eq "control"){"k9gba_control"}else{"gba_"+$name}
  $files=@()
  if($name-eq "video"){$files+="$vivadoRoot/data/ip/xpm/xpm_memory/hdl/xpm_memory.sv"}
  if($name-eq "paged_storage"){$files+=Join-Path $root "rtl/gba/gba_rom_cache.sv"}
  if($name-eq "clock_pause"){$files+="$vivadoRoot/data/verilog/src/glbl.v"}
  $files+=Join-Path $root ("rtl/gba/"+$rtl+".sv")
  $files+=Join-Path $root ("tests/tb_gba_"+$name+".sv")
  if($name-eq "video"){Copy-Item (Join-Path $root "rtl/font8x8.mem") . -Force}
  & (Join-Path $VivadoBin xvlog.bat) -sv @files
  if($LASTEXITCODE-ne 0){throw "compile $name failed"}
  $libraries=if($name-eq "clock_pause"){@("glbl","-L","unisims_ver")}else{@()}
  & (Join-Path $VivadoBin xelab.bat) ("tb_gba_"+$name) @libraries -s sim -timescale 1ns/1ps
  if($LASTEXITCODE-ne 0){throw "elaboration $name failed"}
  $log=(& (Join-Path $VivadoBin xsim.bat) sim -runall 2>&1|Out-String)
  $log | Write-Host
  if($LASTEXITCODE-ne 0 -or $log-notmatch 'PASS' -or $log-match '(?im)^\s*(Fatal:|ERROR:)'){throw "simulation $name failed"}
 }finally{Pop-Location}
}
Write-Host K9_GBA_PLATFORM_SIM_PASS
