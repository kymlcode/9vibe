import java.util.Properties

plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.compose)
}

// Version line: docs/android-app.md, "A13 release". versionName follows the iOS version, versionCode is derived from it.
val vibeVersionName: String = providers.gradleProperty("vibeVersionName").get()
val vibeBuildNumber: Int = providers.gradleProperty("vibeBuildNumber").get().toInt()
val vibeVersionCode: Int = run {
    val m = Regex("""(\d+)\.(\d+)\.(\d+)""").matchEntire(vibeVersionName) ?: error("vibeVersionName must be MAJOR.MINOR.PATCH: $vibeVersionName")
    val (major, minor, patch) = m.destructured.toList().map { it.toInt() }
    require(major <= 200 && minor <= 99 && patch <= 999 && vibeBuildNumber in 0..99) { "version out of range: $vibeVersionName build $vibeBuildNumber" }
    major * 10_000_000 + minor * 100_000 + patch * 100 + vibeBuildNumber
}

// Release signing comes only from the environment or from the user-level ~/.gradle/gradle.properties, never from this repo:
// -P options and android/gradle.properties are not read, and a signing entry in the repo's file stops the build.
val signingKeys = listOf("VIBE_ANDROID_KEYSTORE", "VIBE_ANDROID_KEYSTORE_PASSWORD", "VIBE_ANDROID_KEY_ALIAS", "VIBE_ANDROID_KEY_PASSWORD", "VIBE_ANDROID_SIGN_WITH_DEBUG_KEY")
fun loadProperties(file: File): Properties {
    val properties = Properties()
    if (file.isFile) file.inputStream().use { input: java.io.InputStream -> properties.load(input) }
    return properties
}
loadProperties(rootProject.file("gradle.properties")).stringPropertyNames().filter { it in signingKeys }.let { inRepo ->
    if (inRepo.isNotEmpty()) throw GradleException("Signing settings must not be in the repository: remove $inRepo from android/gradle.properties and put them in ~/.gradle/gradle.properties or the environment (docs/release-signing.md, Android section).")
}
val userGradleProperties = loadProperties(gradle.gradleUserHomeDir.resolve("gradle.properties"))
fun signingValue(name: String): String? = providers.environmentVariable(name).orNull ?: userGradleProperties.getProperty(name)
val releaseKeystore = signingValue("VIBE_ANDROID_KEYSTORE")
val releaseStorePassword = signingValue("VIBE_ANDROID_KEYSTORE_PASSWORD")
val releaseKeyAlias = signingValue("VIBE_ANDROID_KEY_ALIAS")
val releaseKeyPassword = signingValue("VIBE_ANDROID_KEY_PASSWORD") ?: releaseStorePassword
val haveUploadKey = releaseKeystore != null && releaseStorePassword != null && releaseKeyAlias != null
// Local device test only: sign the release APK with the machine's debug key (not accepted by Play, not for anyone else). The upload key wins when both exist.
val signWithDebugKey = signingValue("VIBE_ANDROID_SIGN_WITH_DEBUG_KEY") == "1" && !haveUploadKey
// Marks such a build in its version name (shown in Settings, About) and its file name.
val debugSignedSuffix = "-debugsigned"

android {
    namespace = "cc.ninevibe.android"
    // termlib needs 37 to compile against, the Compose BOM 37.1 or later; the app runs from Android 8 (API 26).
    compileSdk {
        version = release(37) { minorApiLevel = 2 }
    }

    defaultConfig {
        applicationId = "cc.ninevibe.android"
        minSdk = 26
        targetSdk = 36
        versionCode = vibeVersionCode
        versionName = vibeVersionName
    }

    signingConfigs {
        if (haveUploadKey) {
            create("release") {
                storeFile = file(releaseKeystore!!)
                storePassword = releaseStorePassword
                keyAlias = releaseKeyAlias
                keyPassword = releaseKeyPassword
            }
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
            // Phones are arm; x86 and x86_64 stay in the debug build for the emulator (WebRTC alone is 25 MB of them).
            ndk { abiFilters += listOf("arm64-v8a", "armeabi-v7a") }
            if (signWithDebugKey) versionNameSuffix = debugSignedSuffix
            signingConfig = when {
                haveUploadKey -> signingConfigs.getByName("release")
                signWithDebugKey -> signingConfigs.getByName("debug")
                else -> null   // unsigned: the build says so (see the task graph hook below)
            }
        }
    }

    // The app picks its own language at run time (AppCompatDelegate), so Play must not split languages off the bundle.
    bundle {
        abi { enableSplit = true }
        density { enableSplit = true }
        language { enableSplit = false }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    buildFeatures { compose = true; buildConfig = true }
    packaging {
        resources {
            // Never read by the app: BouncyCastle's post-quantum data tables and certificate-path messages (1.3 MB), coroutines' debugger probe.
            excludes += listOf("org/bouncycastle/pqc/**", "org/bouncycastle/x509/*.properties", "DebugProbesKt.bin")
        }
    }
}

kotlin { compilerOptions { jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17) } }

dependencies {
    implementation(project(":transport"))
    implementation(project(":direct"))
    implementation(project(":workspace"))
    implementation(project(":conversation"))
    implementation(libs.coroutines.android)
    implementation(platform(libs.compose.bom))
    implementation(libs.compose.ui)
    implementation(libs.compose.material3)
    implementation(libs.compose.icons)
    implementation(libs.compose.icons.extended)
    implementation(libs.compose.tooling.preview)
    debugImplementation(libs.compose.tooling)
    implementation(libs.activity.compose)
    implementation(libs.lifecycle.viewmodel.compose)
    implementation(libs.lifecycle.runtime.compose)
    implementation(libs.core.ktx)
    implementation(libs.termlib)
    implementation(libs.zxing.embedded)
    implementation(libs.androidx.appcompat)  // the app's own language on every Android version (AppCompatDelegate.setApplicationLocales)
    implementation(libs.androidx.window)     // the hinge of a folding phone
    implementation(libs.androidx.browser)   // Custom Tabs: the Google/GitHub sign-in page opens inside the app
    testImplementation(libs.junit)
    testImplementation(libs.coroutines.core)
    testImplementation(libs.json)
}

// The release variant decides what is said and refused (its own tasks, found by the variant's name, not a fixed list of task names).
val releaseTaskNames = mutableSetOf<String>()
val releaseBundleTaskNames = mutableSetOf<String>()
androidComponents {
    onVariants(selector().withBuildType("release")) { variant ->
        val cap = variant.name.replaceFirstChar { it.uppercase() }
        releaseTaskNames += listOf("assemble$cap", "package$cap", "bundle$cap", "package${cap}Bundle")
        releaseBundleTaskNames += listOf("bundle$cap", "package${cap}Bundle")
        if (signWithDebugKey) variant.outputs.forEach { out -> out.outputFileName.set("app-release$debugSignedSuffix.apk") }
    }
}
gradle.taskGraph.whenReady {
    val mine = allTasks.filter { it.project == project }
    if (signWithDebugKey && mine.any { it.name in releaseBundleTaskNames }) {
        throw GradleException("9Vibe: an AAB must not be built with VIBE_ANDROID_SIGN_WITH_DEBUG_KEY=1 (Play rejects the debug key, and a bundle is for Play). Create the upload key (docs/release-signing.md, Android section) or build the APK only.")
    }
    if (!haveUploadKey && mine.any { it.name in releaseTaskNames }) {
        logger.lifecycle(
            if (signWithDebugKey) "9Vibe: release APK signed with the machine's DEBUG key (version name ends in $debugSignedSuffix). For local device tests only; not for Play, not for anyone else."
            else "9Vibe: no upload key (VIBE_ANDROID_KEYSTORE, VIBE_ANDROID_KEYSTORE_PASSWORD, VIBE_ANDROID_KEY_ALIAS in the environment or ~/.gradle/gradle.properties): the release APK/AAB is built UNSIGNED. docs/release-signing.md, Android section."
        )
    }
}
