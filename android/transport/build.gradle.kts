import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    alias(libs.plugins.kotlin.jvm)
}

java {
    sourceCompatibility = JavaVersion.VERSION_17
    targetCompatibility = JavaVersion.VERSION_17
}
kotlin { compilerOptions { jvmTarget.set(JvmTarget.JVM_17) } }

dependencies {
    api(project(":protocol"))
    api(libs.coroutines.core)
    // On Android org.json is part of the platform; the copy socket.io-client pulls in would only be dead weight in the app.
    implementation(libs.socketio) { exclude(group = "org.json", module = "json") }
    api(libs.okhttp)          // BackendClient takes an OkHttpClient
    implementation(libs.bouncycastle)   // the cloud proof signature and the entitlement check (Ed25519)
    // On Android org.json is part of the platform; the JVM build and its tests need the artifact.
    compileOnly(libs.json)
    testImplementation(libs.json)
    testImplementation(libs.junit)
    testImplementation(libs.coroutines.test)
}

// Live tests run against a sandboxed host: `node shared/tools/run-with-host.mjs --backend -- sh -c 'cd android && ./gradlew :transport:test'`.
// The values are inputs, so a run with another host is never skipped as up to date.
val liveEnv = listOf("VIBE_HOST_URL", "VIBE_HEAD", "VIBE_TAIL", "VIBE_HOST_X25519", "VIBE_HOST_ED25519", "VIBE_WORKDIR", "VIBE_BACKEND_URL")
tasks.test {
    for (name in liveEnv) System.getenv(name)?.let { environment(name, it); inputs.property(name, it) }
}
