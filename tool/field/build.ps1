param([switch]$Smoke)
$ErrorActionPreference='Stop'
$SDK = if ($env:ANDROID_HOME) {$env:ANDROID_HOME} else {"$env:LOCALAPPDATA/Android/Sdk"}
$tools="$SDK/build-tools/36.0.0"
$jar="$SDK/platforms/android-36/android.jar"
$out=Join-Path $PSScriptRoot '../../build/field'
if ($Smoke) {$out=Join-Path $out 'smoke'}
New-Item -ItemType Directory -Force $out | Out-Null
function Invoke-BuildTool($exe) {
    & $exe @args
    if ($LASTEXITCODE -ne 0) {throw "$exe failed"}
}
Push-Location $out
try {
    $dir = New-Item -ItemType Directory ([guid]::NewGuid().ToString())
    $src=@("$PSScriptRoot/Recorder.java","$PSScriptRoot/Drive.java","$PSScriptRoot/Sync.java")
    $manifest="$PSScriptRoot/AndroidManifest.xml"
    if ($Smoke) {
        $src+="$PSScriptRoot/Smoke.java"
        $xml=(Get-Content $manifest -Raw).Replace('package="org.signalsafe.field"','package="org.signalsafe.field.test"').Replace('android:name=".','android:name="org.signalsafe.field.')
        $xml.Replace('</manifest>','<instrumentation android:name="org.signalsafe.field.Smoke" android:targetPackage="org.signalsafe.field.test"/></manifest>') | Set-Content AndroidManifest.xml -Encoding UTF8
        $manifest='AndroidManifest.xml'
    }
    Invoke-BuildTool javac -encoding UTF-8 --release 11 -classpath $jar -d $dir.FullName @src
    Invoke-BuildTool jar cf classes.jar -C $dir.FullName .
    Invoke-BuildTool "$tools/d8.bat" --min-api 31 --lib $jar --output . classes.jar
    Invoke-BuildTool "$tools/aapt2.exe" link -I $jar --manifest $manifest -o app.apk
    Invoke-BuildTool jar uf app.apk classes.dex
    Invoke-BuildTool "$tools/zipalign.exe" -f 4 app.apk aligned.apk
    $key="$env:USERPROFILE/.android/debug.keystore"
    if (!(Test-Path $key)) {
        Invoke-BuildTool keytool -genkeypair -keystore $key -storepass android -keypass android -alias androiddebugkey -keyalg RSA -validity 10000 -dname 'CN=Android Debug'
    }
    Invoke-BuildTool "$tools/apksigner.bat" sign --ks $key --ks-pass pass:android --out SignalSafe-Field.apk aligned.apk
    Invoke-BuildTool "$tools/apksigner.bat" verify SignalSafe-Field.apk
} finally {Pop-Location}
