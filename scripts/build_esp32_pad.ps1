[CmdletBinding()]
param([string]$Port='', [switch]$Flash)
$ErrorActionPreference='Stop'
$localCompiler=$null
$localCxx=$null
if($Flash -and !$Port){throw 'Specify -Port COMx when using -Flash'}
$root=Split-Path -Parent $PSScriptRoot
$taskLocalIdf=Join-Path $root 'build/deps/esp-idf'
if((!$env:IDF_PATH -or $env:IDF_PATH -eq $taskLocalIdf) -and (Test-Path "$taskLocalIdf/tools/idf.py")) {
    # Optional task-local SDK: no machine-wide PATH or Python changes.
    $env:IDF_PATH=$taskLocalIdf
    $env:IDF_TOOLS_PATH=Join-Path $root 'build/esp-idf-tools'
    $env:IDF_PYTHON_ENV_PATH=Join-Path $env:IDF_TOOLS_PATH 'python_env/idf5.5_py3.10_env'
    $bins=@("$env:IDF_PYTHON_ENV_PATH/Scripts")
    foreach($tool in @(@('riscv32-esp-elf','riscv32-esp-elf-gcc.exe'),@('cmake','cmake.exe'),@('ninja','ninja.exe'))) {
        $exe=Get-ChildItem "$env:IDF_TOOLS_PATH/tools/$($tool[0])" -Recurse -Filter $tool[1] | Select-Object -First 1
        if(!$exe){throw "Missing local tool $($tool[0]); install/export ESP-IDF 5.5.2"}
        $bins+=$exe.DirectoryName
    }
    # Windows GCC expands relative multilib paths beyond MAX_PATH in a deep
    # workspace. A local junction shortens them without moving the toolchain.
    $gcc=Get-ChildItem "$env:IDF_TOOLS_PATH/tools/riscv32-esp-elf" -Recurse -Filter riscv32-esp-elf-gcc.exe | Select-Object -First 1
    $short=Join-Path $root 'build/rv32'
    $toolroot=Split-Path -Parent $gcc.DirectoryName
    if(!(Test-Path $short)){New-Item -ItemType Junction -Path $short -Target $toolroot | Out-Null}
    $shortItem=Get-Item -LiteralPath $short
    if($shortItem.LinkType -ne 'Junction' -or [IO.Path]::GetFullPath([string]$shortItem.Target).TrimEnd('\') -ne [IO.Path]::GetFullPath($toolroot).TrimEnd('\')) {
        throw 'build/rv32 exists but does not point to the selected toolchain; left unchanged'
    }
    $bins=@("$short/bin")+$bins
    $localCompiler=(Join-Path $short 'bin/riscv32-esp-elf-gcc.exe').Replace([char]92,[char]47)
    $localCxx=(Join-Path $short 'bin/riscv32-esp-elf-g++.exe').Replace([char]92,[char]47)
    $rom=Get-ChildItem "$env:IDF_TOOLS_PATH/tools/esp-rom-elfs" -Directory -ErrorAction SilentlyContinue | Select-Object -First 1
    if($rom){$env:ESP_ROM_ELF_DIR=$rom.FullName}
    $env:PATH=($bins -join ';')+';'+$env:PATH
    # SDK modules required by this target were explicitly fetched locally.
    # Avoid auto-cloning controllers for every unrelated ESP32 family.
    $env:IDF_SKIP_CHECK_SUBMODULES='1'
}
if(!$env:IDF_PATH){throw 'Open an ESP-IDF 5.5.2 PowerShell (export.ps1), then retry'}
& (Join-Path $PSScriptRoot 'setup_esp32_pad.ps1')
if($LASTEXITCODE -ne 0){throw 'Bluepad32 setup failed'}
$project=Join-Path $root 'firmware/esp32_pad'
$out=Join-Path $root 'build/esp32_pad'
$idf=Join-Path $env:IDF_PATH 'tools/idf.py'
$sdk=Join-Path $out 'sdkconfig'
$compilerArgs=@()
if($localCompiler){$compilerArgs=@('-D',"CMAKE_C_COMPILER=$localCompiler",'-D',"CMAKE_CXX_COMPILER=$localCxx",'-D',"CMAKE_ASM_COMPILER=$localCompiler")}
# All generated files remain under build/, not next to tracked firmware sources.
& python -E $idf -C $project -B $out -D "SDKCONFIG=$sdk" -D IDF_TARGET=esp32c3 @compilerArgs build
if($LASTEXITCODE -ne 0){throw 'ESP32-C3 firmware build failed'}
if($Flash) {
    & python -E $idf -C $project -B $out -D "SDKCONFIG=$sdk" @compilerArgs -p $Port flash
    if($LASTEXITCODE -ne 0){throw 'ESP32-C3 firmware flash failed'}
}
