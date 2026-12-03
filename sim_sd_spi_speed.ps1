[CmdletBinding()]
param([string]$VivadoBin='D:/exe/Xilinx/Vivado/2019.1/bin')
$ErrorActionPreference='Stop'
$root=$PSScriptRoot
$out=Join-Path $root 'build/sim_sd_spi_speed'
New-Item -ItemType Directory -Force $out | Out-Null
Push-Location $out
try {
    & "$VivadoBin/xvlog.bat" --relax -sv "$root/rtl/sd_spi.sv" "$root/tests/sd_card_model.sv" "$root/tests/tb_sd_spi_speed.sv"
    if($LASTEXITCODE-ne 0){throw 'SPI compile failed'}
    & "$VivadoBin/xelab.bat" --relax tb_sd_spi_speed -s sd_spi_speed -timescale 1ns/1ps
    if($LASTEXITCODE-ne 0){throw 'SPI elaboration failed'}
    $result=(& "$VivadoBin/xsim.bat" sd_spi_speed -runall 2>&1 | Out-String)
    $result | Set-Content results.log
    $result | Write-Host
    if($LASTEXITCODE-ne 0 -or $result-notmatch 'SD_SPI_SPEED_PASS' -or $result-match '(?im)^\s*(Fatal:|ERROR:|FAIL:)'){throw 'SPI simulation failed'}
} finally {Pop-Location}
