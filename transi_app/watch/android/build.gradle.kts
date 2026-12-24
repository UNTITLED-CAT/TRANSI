group = "app.transi.watch"
version = "1.0"

plugins {
    id("com.android.library")
}

android {
    namespace = "app.transi.watch"
    compileSdk = 37

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        minSdk = 26
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    implementation("androidx.core:core:1.18.0")
    // The service that is started by the alarm.
    implementation(project(":flutter_foreground_task"))
}
