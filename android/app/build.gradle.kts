plugins {
    id("com.android.application")
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "app.backchatter"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "app.backchatter"
        // 31 gives the connection's owner, usage access and the notification rules the capture relies on.
        minSdk = 31
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName

        // Flutter's gradle plugin sets abiFilters to every ABI it supports, ignoring --target-platform, so the
        // sqlcipher AAR (which ships all ABIs) leaks libs into folders Flutter built no code for. Flutter passes
        // the chosen platforms as the `target-platform` property; when it's set, keep only those ABIs, so an
        // android-arm64 build is arm64-v8a-only and an android-x64 build is x86_64-only. When it's not set (a fat
        // build, or Gradle run directly) we leave Flutter's defaults alone. A DefaultConfig abiFilters wins because
        // this runs after the plugin's apply().
        val abis = (project.findProperty("target-platform") as String?)?.split(",")?.mapNotNull {
            when (it.trim()) {
                "android-arm" -> "armeabi-v7a"
                "android-arm64" -> "arm64-v8a"
                "android-x64" -> "x86_64"
                "android-x86" -> "x86"
                else -> null
            }
        }?.toSet()
        if (!abis.isNullOrEmpty()) ndk { abiFilters.clear(); abiFilters.addAll(abis) }
    }

    // The release key comes from the environment (see .github/workflows/release-app.yml) and never from this repository.
    val store = System.getenv("BACKCHATTER_KEYSTORE")
    signingConfigs {
        if (store != null) create("release") {
            storeFile = file(store)
            storePassword = System.getenv("BACKCHATTER_KEYSTORE_PASSWORD")
            keyAlias = "backchatter"
            keyPassword = System.getenv("BACKCHATTER_KEYSTORE_PASSWORD")
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName(if (store != null) "release" else "debug")
            proguardFiles("proguard-rules.pro")
        }
    }
    packaging { resources.excludes += setOf("META-INF/*.md", "META-INF/versions/**") }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

dependencies {
    implementation("androidx.core:core-ktx:1.18.0")
    implementation("androidx.sqlite:sqlite:2.6.2")
    implementation("org.bouncycastle:bcprov-jdk18on:1.87")
    implementation("org.bouncycastle:bcpkix-jdk18on:1.87")
    // Signs test copies. Apache 2.0.
    implementation("com.android.tools.build:apksig:9.5.3")
    implementation("com.google.zxing:core:3.5.3")
    implementation("net.zetetic:sqlcipher-android:4.22.0@aar")
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.xerial:sqlite-jdbc:3.46.1.3")
    // Android's own JSON classes are empty shells in tests on a computer.
    testImplementation("org.json:json:20250517")
    testImplementation("net.sf.kxml:kxml2:2.3.0")
}
