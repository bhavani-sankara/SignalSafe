$ErrorActionPreference = 'Stop'
$dir = Join-Path $env:LOCALAPPDATA 'SignalSafe/india/elevation'
New-Item -ItemType Directory -Force $dir | Out-Null
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss-fff'
$process = Start-Process -FilePath (Get-Command python.exe).Source -WorkingDirectory (Split-Path $PSScriptRoot -Parent) -WindowStyle Hidden -ArgumentList @('-u','tool/india_elevation.py','run') -RedirectStandardOutput "$dir/$stamp.log" -RedirectStandardError "$dir/$stamp.err" -PassThru
Write-Output "Elevation worker PID $($process.Id), log $dir/$stamp.log"
