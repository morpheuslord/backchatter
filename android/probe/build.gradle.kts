// A small app that makes known traffic, for testing Backchatter on a real Android. Never released.
plugins { id("com.android.application") }

android {
    namespace = "app.probe"
    compileSdk = 36
    defaultConfig { applicationId = "app.probe"; minSdk = 31; targetSdk = 36; versionCode = 1; versionName = "1" }
    compileOptions { sourceCompatibility = JavaVersion.VERSION_17; targetCompatibility = JavaVersion.VERSION_17 }
}
kotlin { compilerOptions { jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17 } }
