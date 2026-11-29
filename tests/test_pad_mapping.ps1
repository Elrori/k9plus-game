[CmdletBinding()]
param()
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
$out=Join-Path $root 'build/test_pad_mapping'
New-Item -ItemType Directory -Force $out | Out-Null
$vswhere='C:/Program Files (x86)/Microsoft Visual Studio/Installer/vswhere.exe'
$vs=(& $vswhere -latest -products '*' -property installationPath)
if(!$vs){throw 'MSVC is required for this native Windows mapping test'}
$vcvars=Join-Path $vs 'VC/Auxiliary/Build/vcvars64.bat'
$bp=Join-Path $root 'build/deps/bluepad32/src/components/bluepad32/include'
$src=Join-Path $root 'tests/test_pad_mapping.c'
$inc=Join-Path $root 'firmware/esp32_pad/main'
Push-Location $out
try {
    $command='call "{0}" && cl /nologo /utf-8 /std:c11 /W4 /WX /I"{1}" /I"{2}" /Fe:pad_mapping.exe "{3}"' -f $vcvars,$bp,$inc,$src
    & cmd /d /s /c $command
    if($LASTEXITCODE-ne 0){throw 'Native pad mapping compile failed'}
    & ./pad_mapping.exe
    if($LASTEXITCODE-ne 0){throw 'Native pad mapping test failed'}
} finally {Pop-Location}
