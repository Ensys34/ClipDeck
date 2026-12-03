[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$WixBin,
    [ValidatePattern('^\d{1,3}\.\d{1,3}\.\d{1,5}$')][string]$Version = '0.5.0',
    [string]$PayloadDirectory = (Join-Path $PSScriptRoot 'build-compact')
)
$ErrorActionPreference = 'Stop'
if (-not [Environment]::Is64BitOperatingSystem) { throw 'An x64 Windows build host is required.' }
$payload = (Resolve-Path -LiteralPath $PayloadDirectory).Path
$candle = (Resolve-Path -LiteralPath (Join-Path $WixBin 'candle.exe')).Path
$light = (Resolve-Path -LiteralPath (Join-Path $WixBin 'light.exe')).Path
foreach ($file in 'ClipDeck Link.exe', 'linkwire.exe') {
    if (-not (Test-Path -LiteralPath (Join-Path $payload $file) -PathType Leaf)) {
        throw "Missing $file. Run build-link.ps1 first."
    }
}
$work = Join-Path $payload 'msi'
New-Item -ItemType Directory -Force -Path $work | Out-Null
$obj = Join-Path $work 'ClipDeckLink.wixobj'
$setup = Join-Path $work "ClipDeck-Link-$Version-Windows-x64.msi"
& $candle -nologo -arch x64 "-dPayload=$payload" "-dVersion=$Version" -out $obj (Join-Path $PSScriptRoot 'ClipDeckLink.wxs')
if ($LASTEXITCODE -ne 0) { throw 'WiX compilation failed.' }
# ICE91 warns about LocalAppDataFolder if used per-machine; this MSI is per-user only.
& $light -nologo -wx -sice:ICE91 -out $setup $obj
if ($LASTEXITCODE -ne 0) { throw 'WiX packaging or validation failed.' }
Get-Item -LiteralPath $setup
