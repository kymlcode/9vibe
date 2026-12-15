plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.compose)
}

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
        versionCode = 1
        versionName = "0.1.0"
    }

    buildTypes {
        release {
            isMinifyEnabled = false
        }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    buildFeatures { compose = true; buildConfig = true }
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
