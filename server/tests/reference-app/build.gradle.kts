// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
// AGP 9 compiles Kotlin itself (built-in Kotlin) with the Kotlin Gradle plugin on this classpath: naming it here
// sets the Kotlin version (AGP alone would bring an older one).
buildscript {
    repositories {
        google()
        mavenCentral()
    }
    dependencies {
        classpath("org.jetbrains.kotlin:kotlin-gradle-plugin:2.4.20")
    }
}

plugins {
    id("com.android.application") version "9.3.3" apply false
}
