plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

// gradle -Pscreenshots :app:recordPaparazziDebug draws the screen on the PC
// (src/screenshots, pictures in src/test/snapshots/images). Off otherwise.
val screenshots = providers.gradleProperty("screenshots").isPresent
if (screenshots) apply(plugin = "app.cash.paparazzi")

// Signing key for release builds, from the environment (CI secrets):
//   APP_KEYSTORE           path of the keystore file
//   APP_KEYSTORE_PASSWORD  its password
//   APP_KEY_ALIAS          the key's name in it
//   APP_KEY_PASSWORD       the key's password (default: the keystore's)
// Without them a release build is signed with the debug key of the machine
// that builds it: fine to try out, but Android will not install such a build
// over one signed with another key (uninstall the old one first).
val keystorePath: String? = System.getenv("APP_KEYSTORE")?.takeIf { it.isNotBlank() }

android {
    namespace = "io.github.najip.a325x.companion"
    compileSdk = 35

    defaultConfig {
        // The kernel knows the app by this name (CTL_APP_ID in
        // patches/kernel/0006-a325x-app-control.patch): keep them the same.
        applicationId = "io.github.najip.a325x.companion"
        minSdk = 30
        targetSdk = 35
        versionCode = 1
        versionName = "0.1.0"
    }

    signingConfigs {
        if (keystorePath != null) {
            create("release") {
                storeFile = file(keystorePath)
                storePassword = System.getenv("APP_KEYSTORE_PASSWORD")
                keyAlias = System.getenv("APP_KEY_ALIAS")
                keyPassword = System.getenv("APP_KEY_PASSWORD") ?: System.getenv("APP_KEYSTORE_PASSWORD")
            }
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
            signingConfig = signingConfigs.getByName(if (keystorePath != null) "release" else "debug")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions {
        jvmTarget = "17"
    }
    buildFeatures {
        buildConfig = true
    }
    // No list of libraries inside the APK (it is only readable by Google).
    dependenciesInfo {
        includeInApk = false
        includeInBundle = false
    }
    lint {
        // A lint finding stops the build instead of scrolling by.
        abortOnError = true
        warningsAsErrors = false
    }
    testOptions {
        unitTests.isReturnDefaultValues = true
    }
    if (screenshots) {
        sourceSets.getByName("test").java.srcDir("src/screenshots/java")
    }
}

dependencies {
    // Nothing in the app: only the Kotlin standard library, which the Kotlin
    // plugin adds. JUnit is for the tests on the PC and is not in the APK.
    testImplementation("junit:junit:4.13.2")
}
