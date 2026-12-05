[CmdletBinding()]
param([string]$VivadoBin='D:/XILINX/Vivado/2019.1/bin')
$ErrorActionPreference='Stop'
$root=$PSScriptRoot
$out=Join-Path $root 'build/sim_spi_link'
New-Item -ItemType Directory -Force $out | Out-Null
Push-Location $out
try {
    & "$VivadoBin/xvlog.bat" --relax -sv "$root/rtl/k9_spi_link.sv" "$root/tests/tb_spi_link.sv"
    if($LASTEXITCODE-ne 0){throw 'SPI link compile failed'}
    & "$VivadoBin/xelab.bat" --relax tb_spi_link -s tb_spi_link -timescale 1ns/1ps
    if($LASTEXITCODE-ne 0){throw 'SPI link elaboration failed'}
    $result=(& "$VivadoBin/xsim.bat" tb_spi_link -runall 2>&1 | Out-String)
    $result | Set-Content -Encoding utf8 spi_link.log
    $result | Write-Host
    if($result-notmatch 'K9_SPI_LINK_PASS' -or $result-match '(?im)^\s*(Fatal:|ERROR:|FAIL:)'){
        throw 'SPI link simulation failed'
    }
} finally {Pop-Location}
