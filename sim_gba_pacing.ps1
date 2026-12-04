[CmdletBinding()]
param([string]$VivadoBin="D:/XILINX/Vivado/2019.1/bin",[switch]$Bridge)
$ErrorActionPreference="Stop"
$root=Split-Path -Parent $MyInvocation.MyCommand.Path
$name=if($Bridge){"paced_bridge"}else{"pacing"}
$out=Join-Path $root ("build/gba_"+$name+"_sim")
New-Item -ItemType Directory -Force $out | Out-Null
$vr=Split-Path -Parent $VivadoBin
Push-Location $out
try {
 & (Join-Path $VivadoBin xvlog.bat) -sv (Join-Path $root rtl/gba/gba_clock_pause.sv) (Join-Path $root rtl/gba/gba_resident_bridge.sv) (Join-Path $root ("tests/tb_gba_"+$name+".sv")) (Join-Path $vr data/verilog/src/glbl.v)
 if($LASTEXITCODE-ne 0){throw "pacing compile failed"}
 & (Join-Path $VivadoBin xelab.bat) ("tb_gba_"+$name) glbl -L unisims_ver -s sim -timescale 1ns/1ps
 if($LASTEXITCODE-ne 0){throw "pacing elaboration failed"}
 $log=(& (Join-Path $VivadoBin xsim.bat) sim -runall 2>&1 | Out-String)
 $log | Set-Content results.log
 $log | Write-Host
 if($LASTEXITCODE-ne 0 -or $log-notmatch ('GBA_'+$name.ToUpper()+'_PASS') -or $log-match '(?im)^\s*(Fatal:|ERROR:)'){throw "pacing regression failed"}
}finally{Pop-Location}
