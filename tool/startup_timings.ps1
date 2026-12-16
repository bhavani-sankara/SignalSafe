# Read existing Android startup measurements without restarting or stopping apps.
# Run after launching SignalSafe with flutter run --profile.
param([string]$Serial, [int]$Last = 5)
$deviceArgs = @()
if ($Serial) { $deviceArgs = @('-s', $Serial) }
$lines = & adb @deviceArgs logcat -d -v raw -b events -b main -s 'wm_activity_launch_time:I' 'SignalSafeStartup:D' 'flutter:I'
if ($LASTEXITCODE -ne 0) { throw 'Connect an authorized Android device with USB debugging enabled.' }
$rows = foreach ($line in $lines) {
    if ($line -match 'com\.signalsafe\.signalsafe/[^,]+,(\d+)\]') {
        [pscustomobject]@{ Metric = 'android-launch'; Milliseconds = [int]$Matches[1] }
    } elseif ($line -match '^(?:SignalSafeStartup )?([a-z-]+) (\d+)ms$' -and
              ($line.StartsWith('SignalSafeStartup ') -or $line.StartsWith('activity-to-flutter ') -or $line.StartsWith('restart-to-vsync '))) {
        [pscustomobject]@{ Metric = $Matches[1]; Milliseconds = [int]$Matches[2] }
    }
}
if (!$rows) { Write-Output 'No SignalSafe timings found. Reopen the app, then run this script again.'; return }
# Android launch, Activity and Dart each use their own time origin.
# The first idle camera event is a proxy, not proof all tiles have rendered.
$rows | Group-Object Metric | ForEach-Object {
    $samples = @($_.Group | Select-Object -Last $Last -ExpandProperty Milliseconds)
    $sorted = @($samples | Sort-Object)
    $mid = [int][Math]::Floor($sorted.Count / 2)
    $median = ($sorted[$mid] + $sorted[$sorted.Count - 1 - $mid]) / 2
    [pscustomobject]@{ Metric = $_.Name; MedianMs = $median; SamplesMs = $samples -join ', ' }
} | Format-Table -AutoSize
