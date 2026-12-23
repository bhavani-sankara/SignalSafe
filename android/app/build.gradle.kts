import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing. The upload key never goes in git: it lives in
// android/key.properties (ignored by git) pointing at a .jks file, or the
// release workflow writes that file from GitHub secrets. See
// docs/release-signing.md.
val keyProperties = Properties().apply {
    val file = rootProject.file("key.properties")
    if (file.exists()) file.inputStream().use { load(it) }
}
val hasReleaseKey = listOf("storeFile", "storePassword", "keyAlias", "keyPassword")
    .all { !keyProperties.getProperty(it).isNullOrBlank() }

// An app bundle is only ever built to upload to a store, so it must never
// go out signed with the debug key.
if (!hasReleaseKey && gradle.startParameter.taskNames.any { it.contains("bundleRelease", ignoreCase = true) }) {
    throw GradleException(
        "No release key: create android/key.properties first (see docs/release-signing.md).",
    )
}

// Only the runtime sources belong in the app. Exclude emulator instrumentation.
val fieldSources = layout.buildDirectory.dir("generated/field/java")
val prepareFieldSources by tasks.registering(Sync::class) {
    from(rootProject.file("../tool/field")) {
        include("Drive.java", "Recorder.java", "Sync.java")
    }
    into(fieldSources.map { it.dir("org/signalsafe/field") })
}
tasks.named("preBuild") { dependsOn(prepareFieldSources) }

android {
    sourceSets.getByName("main").java.srcDir(fieldSources.get().asFile)
    namespace = "com.signalsafe.signalsafe"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.signalsafe.signalsafe"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (hasReleaseKey) {
            create("release") {
                storeFile = rootProject.file(keyProperties.getProperty("storeFile"))
                storePassword = keyProperties.getProperty("storePassword")
                keyAlias = keyProperties.getProperty("keyAlias")
                keyPassword = keyProperties.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (hasReleaseKey) {
                signingConfigs.getByName("release")
            } else {
                // Lets `flutter run --release` work on a computer without the
                // key. Such an APK can't update one signed with the real key.
                logger.warn("SignalSafe: no android/key.properties, signing release with the DEBUG key.")
                signingConfigs.getByName("debug")
            }
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
