allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

val newBuildDir: Directory =
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)
}
subprojects {
    project.evaluationDependsOn(":app")
}

// The video engine. media_kit_libs_android_video downloads media_kit's 2023 libmpv (FFmpeg 6.0,
// mbedTLS 3.4) into output/ in its build folder, one jar per ABI, and packs every jar there. With
// watcherEngine=own (set in gradle.properties), Watcher's own replaces them: engine/out/android,
// built by engine/android.Dockerfile (mpv 0.42, FFmpeg 9.0, OpenSSL 3.5, the same jar layout).
// -PwatcherEngine=media_kit (flutter build apk -P watcherEngine=media_kit) keeps media_kit's.
val ownEngine = providers.gradleProperty("watcherEngine").orNull == "own"
subprojects {
    if (name == "media_kit_libs_android_video" && ownEngine) {
        afterEvaluate {
            val ours = rootProject.file("../engine/out/android")
            val abis = listOf("arm64-v8a", "armeabi-v7a", "x86_64")
            val missing = abis.filter { !File(ours, "watcher-$it.jar").isFile }
            if (missing.isNotEmpty()) {
                throw GradleException(
                    "watcherEngine=own, but engine/out/android has no jar for " +
                        "${missing.joinToString()}. Build it with: docker build -f " +
                        "engine/android.Dockerfile --output engine/out/android engine",
                )
            }
            // media_kit's own jars were put here as this project was set up; ours take their
            // place (its x86 one too: Flutter has no 32-bit x86 build).
            val output = layout.buildDirectory.dir("output").get().asFile
            output.listFiles { f -> f.name.endsWith(".jar") }?.forEach { it.delete() }
            abis.forEach {
                File(ours, "watcher-$it.jar").copyTo(File(output, "watcher-$it.jar"), true)
            }
            logger.lifecycle("Video engine: Watcher's own, from engine/out/android")
        }
    }
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
