[CmdletBinding()]
param([string]$Source="build/gba/frozen",
      [string]$Output="build/gba/intrwait_sim",
      [string]$VivadoBin="D:/XILINX/Vivado/2019.1/bin",
      [string]$ArmBin="D:/XILINX/SDK/2019.1/gnu/aarch32/nt/gcc-arm-none-eabi/bin")
$ErrorActionPreference="Stop"
$root=Split-Path -Parent $MyInvocation.MyCommand.Path
$out=Join-Path $root $Output
New-Item -ItemType Directory -Force $out | Out-Null
& (Join-Path $ArmBin arm-none-eabi-gcc.exe) -mcpu=arm7tdmi -marm -nostdlib '-Wl,-Ttext=0x08000000' '-Wl,--build-id=none' '-Wl,-e,_start' (Join-Path $root tests/gba_intrwait.S) -o (Join-Path $out test.elf)
if($LASTEXITCODE-ne 0){throw 'ARM compilation failed'}
& (Join-Path $ArmBin arm-none-eabi-objcopy.exe) -O binary (Join-Path $out test.elf) (Join-Path $out test.gba)
if($LASTEXITCODE-ne 0){throw 'ROM extraction failed'}
python -E (Join-Path $root scripts/gba_rom_hex.py) (Join-Path $out test.gba) (Join-Path $out rom.hex)
if($LASTEXITCODE-ne 0){throw 'ROM generation failed'}
$src=Join-Path $root $Source
$files=[regex]::Matches((Get-Content (Join-Path $src source_list.tcl) -Raw),'\{([^}]+\.(?:v|sv))\}') | ForEach-Object {$_.Groups[1].Value}
Push-Location $out
try {
 Copy-Item (Join-Path $src gba_bios_cultofgba.hex) . -Force
 & (Join-Path $VivadoBin xvlog.bat) -sv -i $src -d K9_GBA_PORTABLE -d CONFIG_H "D:/XILINX/Vivado/2019.1/data/ip/xpm/xpm_memory/hdl/xpm_memory.sv" "D:/XILINX/Vivado/2019.1/data/verilog/src/glbl.v" @files (Join-Path $root rtl/gba/gba_clock_pause.sv) (Join-Path $root tests/tb_gba_core.sv) *> compile.log
 if($LASTEXITCODE-ne 0){Get-Content compile.log -Tail 20;throw 'compile failed'}
 & (Join-Path $VivadoBin xelab.bat) tb_gba_core glbl -L unisims_ver -s intrwait -timescale 1ns/1ps *> elaborate.log
 if($LASTEXITCODE-ne 0){Get-Content elaborate.log -Tail 20;throw 'elaboration failed'}
 & (Join-Path $VivadoBin xsim.bat) intrwait -runall --testplusarg intrwait *> runtime.log
 $log=Get-Content runtime.log -Raw
 Get-Content runtime.log -Tail 15
 if($log-notmatch 'GBA_INTRWAIT_PASS' -or $log-match '(?im)^\s*(Fatal:|ERROR:)'){throw 'IntrWait regression failed'}
}finally{Pop-Location}
