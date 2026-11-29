[CmdletBinding()]
param([string]$VivadoBin='D:/XILINX/Vivado/2019.1/bin')
$ErrorActionPreference='Stop'
$root=$PSScriptRoot
$out=Join-Path $root 'build/sim_wireless_pad'
New-Item -ItemType Directory -Force $out | Out-Null
& python -E "$root/tests/gen_test_image.py"
if($LASTEXITCODE-ne 0){throw 'Test image generation failed'}
& python -E "$root/tests/test_native.py"
if($LASTEXITCODE-ne 0){throw 'Native image generation failed'}
Copy-Item "$root/rtl/menu_text.mem","$root/build/sim_system/net.hex","$root/build/sim_system/sd_native_image.hex" $out
Push-Location $out
try {
    & "$VivadoBin/xvlog.bat" --relax -sv "$root/third_party/nestang/src/game_loader.v" "$root/rtl/sd_spi.sv" "$root/rtl/k9_uart_pad.sv" "$root/rtl/k9_system.sv" "$root/tests/sd_card_model.sv" "$root/tests/tb_system.sv"
    if($LASTEXITCODE-ne 0){throw 'Wireless shell compile failed'}
    foreach($top in @('tb_system','tb_gba_shell')) {
        & "$VivadoBin/xelab.bat" --relax $top -s $top -timescale 1ns/1ps
        if($LASTEXITCODE-ne 0){throw "Elaboration failed: $top"}
        $result=(& "$VivadoBin/xsim.bat" $top -runall --testplusarg native --testplusarg wireless 2>&1 | Out-String)
        $result | Set-Content -Encoding utf8 "$top.log"
        $result | Write-Host
        $marker=if($top-eq 'tb_system'){'TB_WIRELESS_SYSTEM_PASS'}else{'TB_GBA_SHELL_PASS'}
        if($result-notmatch $marker -or $result-match '(?im)^\s*(Fatal:|ERROR:|FAIL:)'){throw "Wireless shell simulation failed: $top"}
    }
} finally {Pop-Location}
