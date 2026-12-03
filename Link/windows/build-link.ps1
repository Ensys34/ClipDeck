param([string]$OutputDirectory = "build-compact")
$ErrorActionPreference='Stop'
Set-Location -LiteralPath $PSScriptRoot
$dir=Join-Path $PSScriptRoot $OutputDirectory
New-Item -ItemType Directory -Force -Path $dir | Out-Null
Push-Location -LiteralPath (Join-Path $PSScriptRoot '..\Transport')
& go build -trimpath -ldflags '-s -w' -o (Join-Path $dir 'linkwire.exe') .
Pop-Location
if($LASTEXITCODE -ne 0){throw 'Go build failed'}
$csc=Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
& $csc /nologo /target:winexe "/out:$dir\ClipDeck Link.exe" /r:System.Drawing.dll /r:System.Windows.Forms.dll ClipboardPacket.cs WireClient.cs DeviceFinder.cs EdgeControl.cs RawMouse.cs MacKeys.cs LinkWindow.cs LinkAppearance.cs LinkTray.cs
if($LASTEXITCODE -ne 0){throw 'ClipDeck Link build failed'}
& $csc /nologo /target:exe /main:ClipDeck.Link.SessionSmoke "/out:$dir\SessionSmoke.exe" /r:System.Drawing.dll /r:System.Windows.Forms.dll ClipboardPacket.cs WireClient.cs DeviceFinder.cs SessionSmoke.cs NativeBitmap.cs
if($LASTEXITCODE -ne 0){throw 'ClipDeck Link smoke build failed'}
