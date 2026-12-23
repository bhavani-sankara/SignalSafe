param([switch]$RetryFailed)
$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent
$dir = Join-Path $repo 'data/trai/india'
New-Item -ItemType Directory -Force -Path $dir | Out-Null
$env:PYTHONPATH = Join-Path $repo 'build/trai/deps'
$action = if ($RetryFailed) { 'retry' } else { 'run' }
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss-fff'
$process = Start-Process -FilePath (Get-Command python.exe).Source -WorkingDirectory $repo -WindowStyle Hidden -ArgumentList @('-u','tool/trai_india.py',$action) -RedirectStandardOutput "$dir/$stamp.log" -RedirectStandardError "$dir/$stamp.err" -PassThru
Write-Output "TRAI worker PID $($process.Id), log $dir/$stamp.log"
