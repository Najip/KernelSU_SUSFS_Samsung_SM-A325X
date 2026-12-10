// Build tools only. The app itself has no library besides the Kotlin
// standard library (see app/build.gradle.kts).
plugins {
    id("com.android.application") version "8.7.3" apply false
    id("org.jetbrains.kotlin.android") version "2.0.21" apply false
    // Only for drawing pictures of the screen on a PC (-Pscreenshots, see
    // README.md). Not part of a normal build and never in the APK.
    id("app.cash.paparazzi") version "1.3.5" apply false
}
