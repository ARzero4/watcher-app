import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// The release key lives outside the project. android/key.properties (never committed or
// packaged) names the file that holds its path and passwords, so no secret sits in the repo.
val releaseKey: Properties? = run {
    val pointer = rootProject.file("key.properties")
    if (!pointer.exists()) return@run null
    val first = Properties().apply { pointer.inputStream().use { load(it) } }
    val outside = first.getProperty("keystoreProperties")?.let { file(it) }
    val props = if (outside != null && outside.exists()) {
        Properties().apply { outside.inputStream().use { load(it) } }
    } else {
        first
    }
    if (props.getProperty("storeFile") == null) null else props
}

// Without the release key a release build fails, rather than quietly signing with the debug key
// (an APK signed that way can't update, or be updated by, the real one, and Android gives it a
// different device id). For a throwaway test build only:
//   flutter build apk --release -PallowDebugSigning=true
val allowDebugSigning = providers.gradleProperty("allowDebugSigning").orNull?.toBoolean() == true

android {
    namespace = "dev.abhiman.watcher"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "dev.abhiman.watcher"
        // Android 7.0. media_kit's libmpv needs 21; Flutter itself needs 24.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (releaseKey != null) {
            create("release") {
                storeFile = file(releaseKey.getProperty("storeFile"))
                storePassword = releaseKey.getProperty("storePassword")
                keyAlias = releaseKey.getProperty("keyAlias")
                keyPassword = releaseKey.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            if (releaseKey != null) {
                signingConfig = signingConfigs.getByName("release")
            } else if (allowDebugSigning) {
                logger.warn("android/key.properties not found and -PallowDebugSigning=true: the release APK is signed with the DEBUG key. Don't give it to anyone.")
                signingConfig = signingConfigs.getByName("debug")
            }
            // Otherwise no signing config at all: the task below stops the build, and even if it
            // didn't, the APK would come out unsigned (uninstallable), never debug-signed.
        }
    }

    // Libraries are kept compressed in the APK and unpacked when it's installed, which keeps the
    // download about half the size (the video engine is large). The torrent helper among them
    // (jniLibs/<abi>/libwatcher_torrent.so) is a real library the app loads, not a program.
    packaging {
        jniLibs {
            useLegacyPackaging = true
            // Flutter has no 32-bit x86 build, so a plugin's library for it (the jni package's)
            // would only make the APK claim phones it can't run on. Flutter's own filter leaves
            // it out of a single APK, but not of the universal one beside a split build.
            excludes += "**/x86/*.so"
        }
    }

    // flutter build apk --split-per-abi: an APK for each kind of processor (arm64-v8a,
    // armeabi-v7a, x86_64), each with only its own libraries, and from the same build the one for
    // every phone, which Flutter's split leaves out (app-release.apk beside app-<abi>-release.apk).
    // All carry the same versionCode (gradle.properties). tool/package-android.ps1 builds them.
    if (providers.gradleProperty("split-per-abi").orNull?.toBoolean() == true) {
        splits {
            abi {
                isUniversalApk = true
            }
        }
    }
}

// Checked when a release APK or app bundle is packaged, not while Gradle configures the project,
// so debug builds and `flutter run` work without the key.
if (releaseKey == null && !allowDebugSigning) {
    val requireReleaseKey = tasks.register("requireReleaseKey") {
        doFirst {
            throw GradleException(
                "No release key: android/key.properties is missing or names no storeFile, so this " +
                    "release build would not be signed with Watcher's key. See docs/android.md " +
                    "(Release signing). For a throwaway test build signed with the debug key, add " +
                    "-PallowDebugSigning=true (flutter build apk --release -PallowDebugSigning=true)."
            )
        }
    }
    tasks.matching { it.name in setOf("packageRelease", "packageReleaseBundle", "signReleaseBundle") }
        .configureEach { dependsOn(requireReleaseKey) }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
