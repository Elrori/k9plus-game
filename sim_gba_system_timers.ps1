[CmdletBinding()]
param([string]$VivadoBin="D:/exe/Xilinx/Vivado/2019.1/bin")
$ErrorActionPreference="Stop"
$root=Split-Path -Parent $MyInvocation.MyCommand.Path
$out=Join-Path $root build/gba_system_timer_sim
New-Item -ItemType Directory -Force $out | Out-Null
Copy-Item (Join-Path $root rtl/menu_text.mem) $out -Force
Push-Location $out
try{
 & (Join-Path $VivadoBin xvlog.bat) -sv (Join-Path $root rtl/k9_uart_pad.sv) (Join-Path $root rtl/k9_system.sv) (Join-Path $root tests/tb_gba_system_timers.sv)
 if($LASTEXITCODE-ne 0){throw "compile failed"}
 & (Join-Path $VivadoBin xelab.bat) tb_gba_system_timers -s sim -timescale 1ns/1ps
 if($LASTEXITCODE-ne 0){throw "elaboration failed"}
 $log=(& (Join-Path $VivadoBin xsim.bat) sim -runall 2>&1 | Out-String)
 $log | Set-Content results.log
 $log | Write-Host
 if($LASTEXITCODE-ne 0 -or $log-notmatch 'GBA_SYSTEM_TIMERS_PASS' -or $log-match '(?im)^\s*(Fatal:|ERROR:)'){throw "timer test failed"}
}finally{Pop-Location}
