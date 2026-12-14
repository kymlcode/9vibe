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
    implementation(libs.coroutines.core)
    // On Android org.json is part of the platform; the JVM build and its tests need the artifact.
    compileOnly(libs.json)
    testImplementation(libs.json)
    testImplementation(libs.junit)
    // The live test drives the model over a real connection to a sandboxed host.
    testImplementation(project(":transport"))
}
