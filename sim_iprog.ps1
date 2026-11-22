[CmdletBinding()]
param([string]$VivadoBin = "D:\XILINX\Vivado\2019.1\bin")

$ErrorActionPreference = "Stop"
$root = $PSScriptRoot
$out = Join-Path $root "build\sim_iprog"
$glbl = Join-Path (Split-Path -Parent $VivadoBin) "data\verilog\src\glbl.v"
New-Item -ItemType Directory -Force -Path $out | Out-Null

Push-Location $out
try {
    & (Join-Path $VivadoBin "xvlog.bat") -sv (Join-Path $root "rtl\spi_flash.sv") `
        (Join-Path $root "tests\tb_iprog.sv") $glbl
    if ($LASTEXITCODE -ne 0) { throw "xvlog failed" }
    & (Join-Path $VivadoBin "xelab.bat") -L unisims_ver tb_iprog glbl -s tb_iprog_sim
    if ($LASTEXITCODE -ne 0) { throw "xelab failed" }
    & (Join-Path $VivadoBin "xsim.bat") tb_iprog_sim -runall
    if ($LASTEXITCODE -ne 0 -or !(Select-String -Quiet -Path xsim.log -Pattern '^TB_IPROG_PASS$')) {
        throw "ICAP simulation failed"
    }
} finally {
    Pop-Location
}
