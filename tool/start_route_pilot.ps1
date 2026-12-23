$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent
$dir = Join-Path $repo 'data/india/model/refresh'
New-Item -ItemType Directory -Force $dir | Out-Null
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss-fff'
$env:PYTHONPATH = Join-Path $repo 'build/trai/deps'
$process = Start-Process -FilePath (Get-Command python.exe).Source -WorkingDirectory $repo -WindowStyle Hidden -ArgumentList @('-u','tool/watch_route_pilot.py','watch') -RedirectStandardOutput "$dir/$stamp.log" -RedirectStandardError "$dir/$stamp.err" -PassThru
Write-Output "Route watcher launch PID $($process.Id), log $dir/$stamp.log"
python tool/regional.py
