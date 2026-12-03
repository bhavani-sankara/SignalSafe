# Signing the Android app

Every Android app is signed with a key. Phones use the signature to decide
whether an update really comes from the same developer: an update signed with
a different key is refused. Until now, release builds were signed with the
**debug key** that every Flutter install generates on its own, which is
different on every computer and public in practice. This page sets up a
proper **upload key** once.

> **Back the key up.** Put `upload-keystore.jks` and its passwords somewhere
> safe outside the laptop (a password manager, or a private cloud drive).
> If it's lost, phones that installed SignalSafe from your APK can't get
> updates; people would have to uninstall and reinstall.

## 1. Create the key (once, on your laptop)

In PowerShell, from the repo folder. `keytool` ships with Android Studio:

```powershell
& "C:\Program Files\Android\Android Studio\jbr\bin\keytool.exe" -genkeypair -v `
  -keystore android\upload-keystore.jks -storetype JKS `
  -keyalg RSA -keysize 2048 -validity 10000 -alias upload
```

It asks for a password (use a long one, and the same one when it asks for the
key password) and your name; the rest can be left blank.

## 2. Tell Gradle where it is (your laptop only)

Create `android\key.properties` with:

```
storeFile=upload-keystore.jks
storePassword=<the password>
keyAlias=upload
keyPassword=<the password>
```

Both files are ignored by git (`android/.gitignore`), so they can't be
committed by accident. Now `flutter build apk --release` signs with the real
key. Without `key.properties`, release APKs still build but with the debug
key (and a warning), and `flutter build appbundle` refuses to build at all.

## 3. Let GitHub build signed releases (optional, free)

GitHub → the repo → **Settings → Secrets and variables → Actions → New
repository secret**, four times:

| Secret | Value |
| --- | --- |
| `ANDROID_KEYSTORE_BASE64` | the key file as text: run `[Convert]::ToBase64String([IO.File]::ReadAllBytes("android\upload-keystore.jks")) \| Set-Clipboard` and paste |
| `ANDROID_KEYSTORE_PASSWORD` | the password |
| `ANDROID_KEY_ALIAS` | `upload` |
| `ANDROID_KEY_PASSWORD` | the password |

Optionally `SENTRY_DSN`, so release builds send crash reports.

Then either push a tag (`git tag v1.0.0` then `git push origin v1.0.0`) or
use **Actions → Android release → Run workflow**. The workflow builds a
signed APK and app bundle, checks the APK isn't debug-signed, and for tags
attaches the APK to a GitHub Release that anyone can download from. Bump
`version:` in `pubspec.yaml` before each release; Android only installs an
update whose number after the `+` is higher.

## Play Store

Publishing on Google Play needs a developer account, which has a one-time
**$25** fee, so it isn't part of the free setup. If that changes, upload the
`.aab` from the workflow and enrol in Play App Signing; the key above becomes
your upload key.
