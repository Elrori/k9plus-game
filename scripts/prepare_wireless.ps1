[CmdletBinding()]
param(
    [string]$Vivado = 'D:/XILINX/Vivado/2019.1/bin/vivado.bat',
    [string]$Name = ('spi_gateway_' + (Get-Date -Format 'yyyyMMdd_HHmmss'))
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Push-Location $root
try {
    # Build and verify only. None of these steps accesses connected hardware.
    & ./build.ps1 -Core all -Vivado $Vivado
    & ./scripts/build_esp32_pad.ps1
    & $Vivado -mode batch -nojournal -log build/wireless_routed_check.log -source scripts/check_wireless_routed.tcl
    if ($LASTEXITCODE -ne 0) { throw 'Routed wireless input acceptance failed' }
    python -E scripts/prepare_spi_release.py --source build --name $Name --activate
    if ($LASTEXITCODE -ne 0) { throw 'Wireless release packaging failed' }
    python -E host/firmware.py --check
    if ($LASTEXITCODE -ne 0) { throw 'Game center release verification failed' }
    & ./scripts/flash_esp32_pad.ps1
    Write-Host 'K9_WIRELESS_PREPARATION_PASS: files ready, no hardware flashed'
} finally {
    Pop-Location
}
