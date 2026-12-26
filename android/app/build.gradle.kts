plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.pulse.pulse"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
        isCoreLibraryDesugaringEnabled = true
    }

    defaultConfig {
        applicationId = "com.pulse.pulse"
        minSdk = maxOf(flutter.minSdkVersion, 24)
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    val pulseKeystorePath = System.getenv("PULSE_KEYSTORE_PATH")
    val pulseKeystorePassword = System.getenv("PULSE_KEYSTORE_PASSWORD")
    val pulseKeyAlias = System.getenv("PULSE_KEY_ALIAS")
    val pulseKeyPassword = System.getenv("PULSE_KEY_PASSWORD")

    if (
        !pulseKeystorePath.isNullOrBlank() &&
        !pulseKeystorePassword.isNullOrBlank() &&
        !pulseKeyAlias.isNullOrBlank() &&
        !pulseKeyPassword.isNullOrBlank()
    ) {
        signingConfigs.create("pulseRelease") {
            storeFile = file(pulseKeystorePath)
            storePassword = pulseKeystorePassword
            keyAlias = pulseKeyAlias
            keyPassword = pulseKeyPassword
        }
    }

    buildTypes {
        release {
            // Release builds use a persistent signing key when configured.
            // Debug signing remains available only for PR/CI validation builds.
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
            signingConfig = if (signingConfigs.findByName("pulseRelease") != null) {
                signingConfigs.getByName("pulseRelease")
            } else {
                signingConfigs.getByName("debug")
            }
        }
    }
}

dependencies {
    implementation("androidx.media:media:1.7.0")
    implementation("androidx.core:core:1.15.0")
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs_nio:2.1.5")
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
