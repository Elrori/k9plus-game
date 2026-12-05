[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$Rom,
    [string]$VivadoBin = 'D:\XILINX\Vivado\2019.1\bin'
)
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$romPath = (Resolve-Path -LiteralPath $Rom).Path
$out = Join-Path $root 'build/sim_nes_compat'
New-Item -ItemType Directory -Force -Path $out | Out-Null
python -E (Join-Path $root 'scripts/prep_nes_src.py')
if ($LASTEXITCODE) { throw 'NES preparation failed' }
$bytes = [IO.File]::ReadAllBytes($romPath)
if ($bytes.Length -ne 262160) { throw 'Use the diagnosed Zelda II translation (262160 bytes)' }
[IO.File]::WriteAllLines((Join-Path $out 'rom.hex'), [string[]]($bytes | ForEach-Object { $_.ToString('x2') }))
python -E (Join-Path $root 'tests/prep_nes_compat_sim.py') $out
if ($LASTEXITCODE) { throw 'NES simulation preparation failed' }
$sources = @((Join-Path $out 'cart_n163_fixture.sv'), (Join-Path $out 'namco_mapper.sv'))
$sources += (Join-Path $root 'rtl/k9_nes_rom_quirks.sv'), (Join-Path $root 'tests/tb_nes_n163_compat.sv'), (Join-Path $root 'tests/tb_nes_rom_quirks.sv')
Push-Location $out
try {
    & (Join-Path $VivadoBin 'xvlog.bat') -sv @sources
    if ($LASTEXITCODE) { throw 'xvlog failed' }
    foreach ($top in @('tb_nes_n163_compat','tb_nes_rom_quirks')) {
        & (Join-Path $VivadoBin 'xelab.bat') $top -s $top -timescale 1ns/1ps
        if ($LASTEXITCODE) { throw 'xelab failed' }
        & (Join-Path $VivadoBin 'xsim.bat') $top -runall -log "$top.log"
        if ($LASTEXITCODE -or !(Select-String -LiteralPath "$top.log" -Pattern '_PASS:')) { throw "$top failed" }
    }
} finally { Pop-Location }
