plugins {
    alias(libs.plugins.android.library)
}

android {
    namespace = "cc.ninevibe.direct"
    compileSdk {
        version = release(37) { minorApiLevel = 2 }
    }
    defaultConfig { minSdk = 26 }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

kotlin { compilerOptions { jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17) } }

dependencies {
    // The WebRTC part of the direct connection (shared/protocol.md 1b). Everything that can be tested without the native
    // library (the route, the signature, the bridge, the hole punch) lives in `transport`.
    api(project(":transport"))
    implementation(libs.stream.webrtc)
    implementation(libs.coroutines.android)
    compileOnly(libs.json)
    testImplementation(libs.junit)
}
