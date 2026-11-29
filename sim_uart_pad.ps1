[CmdletBinding()]
param([string]$VivadoBin='D:/XILINX/Vivado/2019.1/bin')
$ErrorActionPreference='Stop'
$root=$PSScriptRoot
$out=Join-Path $root 'build/sim_uart_pad'
New-Item -ItemType Directory -Force $out | Out-Null
Push-Location $out
try {
    & "$VivadoBin/xvlog.bat" --relax -sv "$root/rtl/k9_uart_pad.sv" "$root/tests/tb_uart_pad.sv"
    if($LASTEXITCODE-ne 0){throw 'UART compile failed'}
    & "$VivadoBin/xelab.bat" --relax tb_uart_pad -s uart_pad -timescale 1ns/1ps
    if($LASTEXITCODE-ne 0){throw 'UART elaborate failed'}
    $result=(& "$VivadoBin/xsim.bat" uart_pad -runall 2>&1 | Out-String)
    $result | Write-Host
    if($result-notmatch 'TB_UART_PAD_PASS' -or $result-match '(?im)^\s*(Fatal:|ERROR:|FAIL:)'){throw 'UART simulation failed'}
} finally {Pop-Location}
