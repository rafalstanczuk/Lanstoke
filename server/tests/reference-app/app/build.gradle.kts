// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
plugins {
    id("com.android.application")
}

android {
    namespace = "org.example.lskref"
    compileSdk = 36

    defaultConfig {
        applicationId = "org.example.lskref"
        minSdk = 26
        targetSdk = 36
        versionCode = 1
        versionName = "1.0"
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }

    // JDK 17 is all a build needs: the SERVER's box may have no newer one
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    testOptions {
        // Robolectric reads the app's resources (the activity's layout and strings)
        unitTests.isIncludeAndroidResources = true
    }
}

dependencies {
    // instrumented tests (on an AVD): AndroidX Test and JUnit only
    androidTestImplementation("androidx.test:runner:1.7.0")
    androidTestImplementation("androidx.test:core:1.7.0")
    androidTestImplementation("androidx.test.ext:junit:1.3.0")
    androidTestImplementation("junit:junit:4.13.2")

    // the unit test (on the JVM): Robolectric fetches its android-all jar for the SDK the test names
    testImplementation("org.robolectric:robolectric:4.17")
    testImplementation("junit:junit:4.13.2")
}
