[CmdletBinding()]
param(
    [string]$Port = '',
    [switch]$Flash,
    [string]$Release = ''
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if ($Flash -and !$Port) { throw 'Specify the actual ESP32-C3 -Port COMx with -Flash' }
if (!$Release) {
    $selected = Get-Content -LiteralPath (Join-Path $root 'host/firmware_release.json') -Raw | ConvertFrom-Json
    $nes = @($selected.images | Where-Object slot -eq 'nes')[0]
    $Release = Split-Path -Parent (Split-Path -Parent (Join-Path $root $nes.bit))
} elseif (![IO.Path]::IsPathRooted($Release)) {
    $Release = Join-Path $root $Release
}
$Release = [IO.Path]::GetFullPath($Release)
$acceptance = Get-Content -LiteralPath (Join-Path $Release 'acceptance.json') -Raw | ConvertFrom-Json
$esp = Join-Path $Release 'esp32c3'
$settings = Get-Content -LiteralPath (Join-Path $esp 'flasher_args.json') -Raw | ConvertFrom-Json
if ($settings.extra_esptool_args.chip -ne 'esp32c3') { throw 'Not an ESP32-C3 release' }
foreach ($file in $acceptance.esp32_files.PSObject.Properties) {
    $path = [IO.Path]::GetFullPath((Join-Path $esp $file.Name))
    if (!$path.StartsWith($esp.TrimEnd([char]92) + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) {
        throw 'ESP32 release path escapes its directory'
    }
    if ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne $file.Value) {
        throw ('ESP32 release hash mismatch: ' + $file.Name)
    }
}
$flashArgs = @()
foreach ($file in $settings.flash_files.PSObject.Properties) {
    if (!$acceptance.esp32_files.PSObject.Properties[$file.Value]) { throw 'Unverified flash image' }
    $flashArgs += $file.Name
    $flashArgs += (Join-Path $esp $file.Value)
}
Write-Host ('K9_ESP32_RELEASE_CHECK_PASS ' + $Release)
if (!$Flash) {
    Write-Host 'Local check only. Connect the C3, then pass -Flash -Port COMx to program it.'
    return
}
$python = Join-Path $root 'build/esp-idf-tools/python_env/idf5.5_py3.10_env/Scripts/python.exe'
if (!(Test-Path -LiteralPath $python)) { $python = 'python' }
& $python -E -m esptool --chip esp32c3 --port $Port --baud 460800 write_flash --flash_mode $settings.flash_settings.flash_mode --flash_freq $settings.flash_settings.flash_freq --flash_size $settings.flash_settings.flash_size @flashArgs
if ($LASTEXITCODE -ne 0) { throw 'ESP32-C3 flash failed; check USB cable, port and BOOT/RESET' }
Write-Host 'K9_ESP32_FLASH_PASS'
