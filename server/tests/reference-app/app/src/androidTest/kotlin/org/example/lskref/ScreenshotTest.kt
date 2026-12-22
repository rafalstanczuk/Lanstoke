// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
package org.example.lskref

import android.os.SystemClock
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Test
import org.junit.runner.RunWith

/**
 * Screenshots work: 50 `UiAutomation.takeScreenshot()` calls in a row over the app, none null. A null comes back
 * when UiAutomationConnection's 1 s wait for the capture (in `am instrument`'s shell process) runs out, as it does
 * in a guest under CPU pressure, most often at a run's first, cold capture; a test that captures the screen then
 * fails on the null, whatever the app does. This test retries nothing: it measures the nulls.
 */
@RunWith(AndroidJUnit4::class)
class ScreenshotTest {

    @Test
    fun fiftyScreenshotsInARowNoneNull() {
        ActivityScenario.launch(MainActivity::class.java).use {
            val instrumentation = InstrumentationRegistry.getInstrumentation()
            instrumentation.waitForIdleSync()
            val ua = instrumentation.uiAutomation
            var nulls = 0
            var first = -1
            val t0 = SystemClock.elapsedRealtime()
            for (i in 0 until SHOTS) {
                val bitmap = ua.takeScreenshot()
                if (bitmap == null) {
                    nulls++
                    if (first < 0) first = i
                } else {
                    bitmap.recycle()                // 50 full-screen bitmaps kept would exhaust the heap
                }
            }
            report(CLS, "null_shots", nulls.toLong())
            report(CLS, "shots_ms", SystemClock.elapsedRealtime() - t0)
            if (nulls > 0) {
                throw AssertionError("screenshots: $nulls of $SHOTS were null, the first at index $first (0-based)")
            }
        }
    }

    companion object {
        private const val CLS = "ScreenshotTest"
        const val SHOTS = 50
    }
}
