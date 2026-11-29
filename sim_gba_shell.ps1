[CmdletBinding()]
param([string]$VivadoBin='D:/XILINX/Vivado/2019.1/bin')
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $MyInvocation.MyCommand.Path
$out=Join-Path $root 'build/sim_gba_shell'
New-Item -ItemType Directory -Force $out | Out-Null
Copy-Item (Join-Path $root 'rtl/menu_text.mem') $out
Copy-Item (Join-Path $root 'build/sim_system/sd_native_image.hex') $out
Copy-Item (Join-Path $root 'build/sim_system/net.hex') $out
Push-Location $out
try {
 & "$VivadoBin/xvlog.bat" --relax -sv "$root/third_party/nestang/src/game_loader.v" "$root/rtl/sd_spi.sv" "$root/rtl/k9_uart_pad.sv" "$root/rtl/k9_system.sv" "$root/tests/sd_card_model.sv" "$root/tests/tb_system.sv"
 if($LASTEXITCODE-ne 0){throw 'shell compile failed'}
 & "$VivadoBin/xelab.bat" --relax tb_gba_shell -s gba_shell -timescale 1ns/1ps
 if($LASTEXITCODE-ne 0){throw 'shell elaboration failed'}
 $result=(& "$VivadoBin/xsim.bat" gba_shell -runall --testplusarg native 2>&1 | Out-String)
 $result | Write-Host
 if($result-notmatch 'TB_GBA_SHELL_PASS' -or $result-match '(?im)^\s*(Fatal:|ERROR:|FAIL:)'){throw 'shell simulation failed'}
} finally {Pop-Location}
