# Builds the VitaIControl installer for Windows: VitaIControl.exe, esptool,
# the board programs and the Vita app, in one zip.
#
#   powershell -ExecutionPolicy Bypass -File installer\windows\build.ps1
#
# Options:
#   -FirmwareDir <dir>  where vitaicontrol_s3.bin / vitaicontrol_esp32.bin are   [firmware\prebuilt]
#   -VitaVpk <file>     the Vita app                                              [vita\build\VitaIControl.vpk]
#   -Version <x>        version in the zip's name                                 [1.0]
#   -Strict             stop if a board program or the Vita app is missing (releases)
#
# Needs the .NET SDK (any version: the app targets .NET Framework 4.8, which
# is part of Windows 10 and 11) and an Internet connection for esptool.
#
# Copyright (c) 2026 AirVita / VitaIControl contributors. GPL-3.0-or-later.

param(
    [string]$FirmwareDir = "",
    [string]$VitaVpk = "",
    [string]$Version = "1.0",
    [switch]$Strict
)

$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
$Root = Resolve-Path (Join-Path $Here "..\..")
if ($FirmwareDir -eq "") { $FirmwareDir = Join-Path $Root "firmware\prebuilt" }
if ($VitaVpk -eq "") { $VitaVpk = Join-Path $Root "vita\build\VitaIControl.vpk" }
$EsptoolVersion = "v5.3.1"

$Work = Join-Path $Here "work"
$Dist = Join-Path $Here "dist"
$App = Join-Path $Dist "VitaIControl"
Remove-Item -Recurse -Force $Work, $App -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force $Work, $Dist, $App, (Join-Path $App "firmware") | Out-Null

Write-Host "== 1/3 VitaIControl.exe"
dotnet build (Join-Path $Here "VitaIControl.csproj") -c Release -o (Join-Path $Work "bin") -nologo
if ($LASTEXITCODE -ne 0) { throw "the installer does not build" }
Copy-Item (Join-Path $Work "bin\VitaIControl.exe") $App

Write-Host "== 2/3 esptool $EsptoolVersion"
$zip = Join-Path $Work "esptool.zip"
$url = "https://github.com/espressif/esptool/releases/download/$EsptoolVersion/esptool-$EsptoolVersion-windows-amd64.zip"
Invoke-WebRequest -Uri $url -OutFile $zip -UseBasicParsing
Expand-Archive $zip -DestinationPath (Join-Path $Work "esptool") -Force
$exe = Get-ChildItem -Recurse -Filter esptool.exe (Join-Path $Work "esptool") | Select-Object -First 1
if (-not $exe) { throw "esptool.exe not found in $url" }
# esptool.exe is self-contained: espefuse, espsecure... are not needed
New-Item -ItemType Directory -Force (Join-Path $App "esptool") | Out-Null
foreach ($f in @("esptool.exe", "LICENSE", "README.md")) {
    $src = Join-Path $exe.Directory.FullName $f
    if (Test-Path $src) { Copy-Item $src (Join-Path $App "esptool") }
}

Write-Host "== 3/3 board programs and Vita app"
$missing = @()
foreach ($name in @("vitaicontrol_s3.bin", "vitaicontrol_esp32.bin")) {
    $f = Join-Path $FirmwareDir $name
    if (Test-Path $f) { Copy-Item $f (Join-Path $App "firmware") ; Write-Host "   $name" }
    else { $missing += $name; Write-Warning "$name missing ($FirmwareDir)" }
}
if (Test-Path $VitaVpk) { Copy-Item $VitaVpk $App; Write-Host "   VitaIControl.vpk" }
else { $missing += "VitaIControl.vpk"; Write-Warning "VitaIControl.vpk missing ($VitaVpk)" }
if ($Strict -and $missing.Count -gt 0) { throw "missing (-Strict): $($missing -join ', ')" }

Copy-Item (Join-Path $Root "LICENSE") (Join-Path $App "LICENSE.txt")
@"
VitaIControl $Version - Windows

FR : decompresse tout le dossier, puis lance VitaIControl.exe. Windows peut
afficher « Windows a protege votre ordinateur » (application non signee) :
« Informations complementaires » > « Executer quand meme ».

EN: extract the whole folder, then run VitaIControl.exe. Windows may show
"Windows protected your PC" (unsigned application): "More info" > "Run anyway".

https://github.com/hide1983/vitaIcontrol
"@ | Set-Content -Encoding UTF8 (Join-Path $App "README.txt")

$out = Join-Path $Dist "VitaIControl-Windows-$Version.zip"
Remove-Item $out -ErrorAction SilentlyContinue
Compress-Archive -Path $App -DestinationPath $out
Write-Host "== $out"
