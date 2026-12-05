[CmdletBinding()]
param(
    [string]$Vivado = "D:\XILINX\Vivado\2019.1\bin\vivado.bat",
    [ValidateSet("nes", "gb", "gba", "snes", "all")] [string]$Core = "nes"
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
    python -E scripts\gen_assets.py
    if ($LASTEXITCODE -ne 0) { throw "Menu asset generation failed" }
    # Generate shared assets once, before any bitstream: rewriting them between
    # cores would make the GBA source-freshness seal stale. Build sequentially
    # to fit the workstation's RAM; this command never touches hardware.
    $cores = if ($Core -eq "all") { @("gba", "nes", "gb", "snes") } else { @($Core) }
    New-Item -ItemType Directory -Force -Path build | Out-Null
    foreach ($kind in $cores) {
      if ($kind -eq "gba") {
        python -E scripts\prep_gba_src.py --output build/gba/frozen
        if ($LASTEXITCODE -ne 0) { throw "GBA source preparation failed" }
        & $Vivado -mode batch -nojournal -log build\gba\vivado.log -source scripts\build_gba.tcl
        if ($LASTEXITCODE -ne 0) { throw "GBA Vivado build failed: $LASTEXITCODE" }
        python -E scripts\gba_build_manifest.py
        if ($LASTEXITCODE -ne 0) { throw "GBA source/timing seal failed" }
        & $Vivado -mode batch -nojournal -log build\gba\export.log -source scripts\export_gba_flash.tcl
        if ($LASTEXITCODE -ne 0) { throw "GBA Flash image export failed" }
        continue
      }
      if ($kind -eq "gb") {
        python -E scripts\gen_gb_boot.py
        if ($LASTEXITCODE -ne 0) { throw "GB boot ROM generation failed" }
        python -E scripts\prep_gb_src.py
        if ($LASTEXITCODE -ne 0) { throw "GB source preparation failed" }
      }
      $script = if ($kind -eq "snes") { "scripts\build_snes.tcl" } elseif ($kind -eq "gb") { "scripts\build_gb.tcl" } else { "scripts\build.tcl" }
      & $Vivado -mode batch -nojournal -log build\vivado_build_$kind.log -source $script
      if ($LASTEXITCODE -ne 0) { throw "$kind Vivado failed with exit code $LASTEXITCODE" }
    }
} finally {
    Pop-Location
    $env:K9_VIVADO_ROOT = $previousK9VivadoRoot
}
