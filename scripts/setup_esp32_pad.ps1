[CmdletBinding()]
param()
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
$bp=Join-Path $root 'build/deps/bluepad32'
$revision='d49ff7afb30ea29317d913b1fdea4434515cfe6e'
function Git-Checked {
    & git @args
    if($LASTEXITCODE -ne 0){throw "git failed: $args"}
}
if(!(Test-Path $bp)) {
    Git-Checked clone --depth 1 https://github.com/ricardoquesada/bluepad32.git $bp
}
$head=(& git -C $bp rev-parse HEAD)
$changes=(& git -C $bp status --porcelain --untracked-files=no --ignore-submodules)
if($changes){throw 'Bluepad32 checkout has local edits; preserve them before setup'}
if($head -ne $revision) {
    Git-Checked -C $bp fetch origin $revision
    Git-Checked -C $bp checkout --detach $revision
}
Git-Checked -C $bp submodule update --init --depth 1
$bt=Join-Path $bp 'external/btstack'
Get-ChildItem (Join-Path $bp 'external/patches/*.patch') | Sort-Object Name | ForEach-Object {
    & git -C $bt apply --reverse --check $_.FullName 2>$null
    if($LASTEXITCODE -ne 0) {
        Git-Checked -C $bt apply --check $_.FullName
        Git-Checked -C $bt apply $_.FullName
    }
}
Write-Host "K9_BLUEPAD32_READY $revision"
Write-Host 'Next: use an ESP-IDF 5.5.2 PowerShell, then scripts/build_esp32_pad.ps1'
