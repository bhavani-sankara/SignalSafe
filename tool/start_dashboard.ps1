$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent
$dir = Join-Path $repo 'data/india/dashboard'
New-Item -ItemType Directory -Path $dir -Force | Out-Null
$env:PYTHONPATH = Join-Path $repo 'build/trai/deps'
$process = Start-Process -FilePath (Get-Command python.exe).Source -WorkingDirectory $repo -WindowStyle Hidden -ArgumentList @('-u','tool/live_dashboard.py') -RedirectStandardError "$dir/dashboard.err" -PassThru
Write-Output "SignalSafe dashboard PID $($process.Id) at http://127.0.0.1:8765/"
