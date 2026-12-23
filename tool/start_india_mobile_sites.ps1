$ErrorActionPreference = 'Stop'
$dir = Join-Path $env:LOCALAPPDATA 'SignalSafe/india'
New-Item -ItemType Directory -Force $dir | Out-Null
$repo = Split-Path $PSScriptRoot -Parent
$env:PYTHONPATH = Join-Path $repo 'build/india-deps'
$process = Start-Process -FilePath (Get-Command python.exe).Source -WorkingDirectory $repo -WindowStyle Hidden -ArgumentList @('-u','tool/india_mobile_sites.py') -RedirectStandardOutput "$dir/mobile.log" -RedirectStandardError "$dir/mobile.err" -PassThru
Write-Output "OSM worker PID $($process.Id), log $dir/mobile.log"
