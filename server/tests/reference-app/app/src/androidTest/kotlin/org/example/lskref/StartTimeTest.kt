// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
package org.example.lskref

import android.os.SystemClock
import androidx.lifecycle.Lifecycle
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Test
import org.junit.runner.RunWith

/**
 * The activity starts in time: from ActivityScenario.launch to RESUMED within [BOUND_MS]. The app's process is
 * already running (the test runs in it), so this is an activity start, not a cold process start. A loaded host
 * makes it slow; tests that wait for the app to start then time out. The time is reported on every run, pass or
 * fail, so runs can be compared.
 */
@RunWith(AndroidJUnit4::class)
class StartTimeTest {

    @Test
    fun activityResumesWithinBound() {
        val t0 = SystemClock.elapsedRealtime()
        val scenario = try {
            ActivityScenario.launch(MainActivity::class.java)
        } catch (e: Throwable) {
            report(CLS, "resumed_ms", -1)
            throw AssertionError("start time: MainActivity never reached RESUMED (ActivityScenario gave up after " +
                "${(SystemClock.elapsedRealtime() - t0) / 1000} s): $e", e)
        }
        val ms = SystemClock.elapsedRealtime() - t0
        scenario.use {
            report(CLS, "resumed_ms", ms)
            if (it.state != Lifecycle.State.RESUMED) {
                throw AssertionError("start time: MainActivity is ${it.state} after launch, not RESUMED ($ms ms)")
            }
            if (ms > BOUND_MS) {
                throw AssertionError("start time: MainActivity reached RESUMED in $ms ms, over the bound of $BOUND_MS ms")
            }
        }
    }

    companion object {
        private const val CLS = "StartTimeTest"
        const val BOUND_MS = 10_000L
    }
}
