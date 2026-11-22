[CmdletBinding()]
param(
    [string]$Vivado = "D:\XILINX\Vivado\2019.1\bin\vivado.bat",
    [ValidateSet("nes", "gb")] [string]$Core = "nes"
)

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
if (-not (Test-Path -LiteralPath $Vivado)) {
    throw "Vivado not found: $Vivado"
}
$previousK9VivadoRoot = $env:K9_VIVADO_ROOT
$env:K9_VIVADO_ROOT = Split-Path -Parent (Split-Path -Parent $Vivado)
Push-Location $root
try {
    python scripts\gen_assets.py
    if ($LASTEXITCODE -ne 0) { throw "Menu asset generation failed" }
    if ($Core -eq "gb") {
        python scripts\gen_gb_boot.py
        if ($LASTEXITCODE -ne 0) { throw "GB boot ROM generation failed" }
        python scripts\prep_gb_src.py
        if ($LASTEXITCODE -ne 0) { throw "GB source preparation failed" }
    }
    $script = if ($Core -eq "gb") { "scripts\build_gb.tcl" } else { "scripts\build.tcl" }
    New-Item -ItemType Directory -Force -Path build | Out-Null
    & $Vivado -mode batch -nojournal -log build\vivado_build_$Core.log -source $script
    if ($LASTEXITCODE -ne 0) { throw "Vivado failed with exit code $LASTEXITCODE" }
} finally {
    Pop-Location
    $env:K9_VIVADO_ROOT = $previousK9VivadoRoot
}
