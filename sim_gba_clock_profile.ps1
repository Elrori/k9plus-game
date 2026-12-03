[CmdletBinding()]
param([string]$VivadoBin="D:/exe/Xilinx/Vivado/2019.1/bin")
$ErrorActionPreference="Stop"
$root=Split-Path -Parent $MyInvocation.MyCommand.Path
$out=Join-Path $root build/gba_clock_profile_sim
New-Item -ItemType Directory -Force $out | Out-Null
$vr=Split-Path -Parent $VivadoBin
Push-Location $out
try {
 & (Join-Path $VivadoBin xvlog.bat) -sv (Join-Path $root rtl/k9_clocks.sv) (Join-Path $root rtl/gba/gba_clock_pause.sv) (Join-Path $root tests/tb_gba_clock_profile.sv) (Join-Path $vr data/verilog/src/glbl.v)
 if($LASTEXITCODE-ne 0){throw "clock compile failed"}
 & (Join-Path $VivadoBin xelab.bat) tb_gba_clock_profile glbl -L unisims_ver -s sim -timescale 1ns/1ps
 if($LASTEXITCODE-ne 0){throw "clock elaboration failed"}
 $log=(& (Join-Path $VivadoBin xsim.bat) sim -runall 2>&1 | Out-String)
 $log | Set-Content results.log
 $log | Write-Host
 if($LASTEXITCODE-ne 0 -or $log-notmatch 'GBA_CLOCK_PROFILE_PASS' -or $log-match '(?im)^\s*(Fatal:|ERROR:)'){throw "clock regression failed"}
}finally{Pop-Location}
