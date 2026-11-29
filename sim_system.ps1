[CmdletBinding()]
param([string]$VivadoBin = "D:\XILINX\Vivado\2019.1\bin")

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$out = Join-Path $root "build\sim_system"
New-Item -ItemType Directory -Force -Path $out | Out-Null
python (Join-Path $root "scripts\gen_assets.py")
python (Join-Path $root "tests\gen_test_image.py")
python (Join-Path $root "tests\test_fat32.py")
if ($LASTEXITCODE -ne 0) { throw "FAT32 test failed" }
python (Join-Path $root "tests\test_native.py")
if ($LASTEXITCODE -ne 0) { throw "Native FAT32 test failed" }
Copy-Item (Join-Path $root "rtl\menu_text.mem") $out
$nt = Join-Path $root "third_party\nestang\src"
$files = @(
    (Join-Path $nt "game_loader.v"),
    (Join-Path $root "rtl\sd_spi.sv"),
    (Join-Path $root "rtl\k9_uart_pad.sv"),
    (Join-Path $root "rtl\k9_system.sv"),
    (Join-Path $root "tests\sd_card_model.sv"),
    (Join-Path $root "tests\tb_system.sv")
)
Push-Location $out
try {
    & (Join-Path $VivadoBin "xvlog.bat") --relax -sv $files
    if ($LASTEXITCODE -ne 0) { throw "xvlog failed" }
    & (Join-Path $VivadoBin "xelab.bat") --relax tb_system -s tb_system_sim -timescale 1ns/1ps
    if ($LASTEXITCODE -ne 0) { throw "xelab failed" }
    & (Join-Path $VivadoBin "xelab.bat") --relax tb_gba_shell -s gba_shell -timescale 1ns/1ps
    if ($LASTEXITCODE -ne 0) { throw "GBA shell elaboration failed" }
    $shellLog = (& (Join-Path $VivadoBin "xsim.bat") gba_shell -runall --testplusarg native 2>&1 | Out-String)
    $shellLog | Write-Host
    if ($shellLog -notmatch 'TB_GBA_SHELL_PASS' -or $shellLog -match '(?im)^\s*(Fatal:|ERROR:)') {throw "GBA shell failed"}
    & (Join-Path $VivadoBin "xsim.bat") tb_system_sim -runall
    if ($LASTEXITCODE -ne 0) { throw "xsim failed" }
    & (Join-Path $VivadoBin "xsim.bat") tb_system_sim -runall --testplusarg fat
    if ($LASTEXITCODE -ne 0) { throw "xsim failed" }
    & (Join-Path $VivadoBin "xsim.bat") tb_system_sim -runall --testplusarg native
    if ($LASTEXITCODE -ne 0) { throw "xsim failed" }
    $cases = @(
        @('empty'), @('missing'), @('limit'), @('native', 'super'),
        @('native', 'broken', 'badrom'), @('native', 'oversize', 'badrom')
    )
    foreach ($case in $cases) {
        $opts = @()
        foreach ($flag in $case) { $opts += @('--testplusarg', $flag) }
        & (Join-Path $VivadoBin "xsim.bat") tb_system_sim -runall @opts
        if ($LASTEXITCODE -ne 0) { throw "xsim failed: $($case -join ',')" }
    }
} finally {
    Pop-Location
}
