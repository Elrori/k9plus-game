[CmdletBinding()]
param([string]$VivadoBin = "D:\XILINX\Vivado\2019.1\bin")
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$out = Join-Path $root "build\sim_sdram"
New-Item -ItemType Directory -Force -Path $out | Out-Null
Push-Location $out
try {
    & (Join-Path $VivadoBin "xvlog.bat") -sv (Join-Path $root "rtl\sdram_k9.sv") (Join-Path $root "tests\tb_sdram.sv")
    if ($LASTEXITCODE -ne 0) { throw "xvlog failed" }
    & (Join-Path $VivadoBin "xelab.bat") tb_sdram -s tb_sdram_sim -timescale 1ns/1ps
    if ($LASTEXITCODE -ne 0) { throw "xelab failed" }
    & (Join-Path $VivadoBin "xsim.bat") tb_sdram_sim -runall
    if ($LASTEXITCODE -ne 0) { throw "xsim failed" }
} finally { Pop-Location }
