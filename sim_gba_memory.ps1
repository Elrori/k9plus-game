[CmdletBinding()]
param([string]$VivadoBin = "D:\XILINX\Vivado\2019.1\bin")
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$cases = @(
    @{ Name = "masked"; Top = "tb_gba_masked_memory"; Rtl = @("gba_masked_memory"); Pass = "TB_GBA_MASKED_MEMORY_PASS" },
    @{ Name = "word_cache"; Top = "tb_gba_word_cache"; Rtl = @("gba_masked_memory"); Pass = "TB_GBA_WORD_CACHE_PASS" },
    @{ Name = "cache"; Top = "tb_gba_rom_cache"; Rtl = @("gba_rom_cache"); Pass = "GBA_ROM_CACHE_PASS" },
    @{ Name = "cache_assoc"; Top = "tb_gba_rom_cache_assoc"; Rtl = @("gba_rom_cache"); Pass = "GBA_ROM_CACHE_ASSOC_PASS" },
    @{ Name = "sdram_cl2"; Top = "tb_gba_sdram"; Rtl = @("gba_masked_memory", "sdram_gba_packed"); Pass = "TB_GBA_SDRAM_PASS FREQ=66666667 CL=2" },
    @{ Name = "sdram_cl3"; Top = "tb_gba_sdram"; Rtl = @("gba_masked_memory", "sdram_gba_packed"); Generics = @('CL=3'); Pass = "TB_GBA_SDRAM_PASS FREQ=66666667 CL=3" },
    @{ Name = "sdram_50"; Top = "tb_gba_sdram"; Rtl = @("gba_masked_memory", "sdram_gba_packed"); Generics = @('FREQ=50000000'); Pass = "TB_GBA_SDRAM_PASS FREQ=50000000 CL=2" },
    @{ Name = "sdram_85"; Top = "tb_gba_sdram"; Rtl = @("gba_masked_memory", "sdram_gba_packed"); Generics = @('FREQ=85000000'); Pass = "TB_GBA_SDRAM_PASS FREQ=85000000 CL=2" }
)
foreach ($case in $cases) {
    $out = Join-Path $root ("build\gba_memory_sim\" + $case.Name)
    New-Item -ItemType Directory -Force -Path $out | Out-Null
    Push-Location $out
    try {
        $sources = @($case.Rtl | ForEach-Object { Join-Path $root ("rtl\gba\" + $_ + ".sv") })
        $sources += Join-Path $root ("tests\" + $case.Top + ".sv")
        & (Join-Path $VivadoBin "xvlog.bat") -sv @sources
        if ($LASTEXITCODE -ne 0) { throw "xvlog failed: $($case.Name)" }
        $snapshot = $case.Top + "_sim"
        $elab = @($case.Top, '-s', $snapshot, '-timescale', '1ns/1ps')
        foreach ($generic in $case.Generics) {
            # Preserve literal quotes through the Windows .bat wrapper; without
            # them rdiArgs can split NAME=VALUE into two command-line arguments.
            $elab += @('-generic_top', ('"' + $generic + '"'))
        }
        & (Join-Path $VivadoBin "xelab.bat") @elab
        if ($LASTEXITCODE -ne 0) { throw "xelab failed: $($case.Name)" }
        $simulation = (& (Join-Path $VivadoBin "xsim.bat") $snapshot -runall 2>&1 | Out-String)
        $simulation | Write-Host
        if ($LASTEXITCODE -ne 0 -or $simulation -notmatch $case.Pass -or $simulation -match '(?im)^\s*(Fatal:|ERROR:|FAIL[ :])') {
            throw "Simulation did not pass: $($case.Name)"
        }
    } finally { Pop-Location }
}
Write-Host "K9_GBA_MEMORY_SIM_PASS (isolated memory blocks and behavioral pin model, not an integrated GBA)"
