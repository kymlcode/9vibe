import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    alias(libs.plugins.kotlin.jvm)
}

// Built with Android Studio's JDK 21; class files for Java 17, which the Android build reads.
java {
    sourceCompatibility = JavaVersion.VERSION_17
    targetCompatibility = JavaVersion.VERSION_17
}
kotlin { compilerOptions { jvmTarget.set(JvmTarget.JVM_17) } }

dependencies {
    implementation(libs.bouncycastle)
    testImplementation(libs.junit)
    testImplementation(libs.json)
}

tasks.test {
    // The golden vectors every implementation reads.
    systemProperty("vectors", rootDir.resolve("../shared/vectors").absolutePath)
}
