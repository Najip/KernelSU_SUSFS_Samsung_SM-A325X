// Build tools only. The app itself has no library besides the Kotlin
// standard library (see app/build.gradle.kts).

// Paparazzi draws pictures of the screen on a PC. It is asked for with
// -Pscreenshots only (see README.md). Without that switch it is not even
// downloaded: a normal build, and so the APK, never touches it.
buildscript {
    if (providers.gradleProperty("screenshots").isPresent) {
        repositories {
            google()
            mavenCentral()
        }
        dependencies {
            classpath("app.cash.paparazzi:paparazzi-gradle-plugin:1.3.5")
        }
    }
}

plugins {
    id("com.android.application") version "8.7.3" apply false
    id("org.jetbrains.kotlin.android") version "2.0.21" apply false
}
