// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
package org.example.lskref

import android.accessibilityservice.AccessibilityServiceInfo
import android.os.SystemClock
import android.view.accessibility.AccessibilityWindowInfo
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Test
import org.junit.runner.RunWith
import java.util.concurrent.TimeoutException

/**
 * Nothing covers the app: once the activity runs, the window with the input focus is the app's, not a system
 * dialog's ("System UI isn't responding", of the package `android`) nor System UI's. Such a dialog takes every
 * tap and key a test sends. The focus may move for a moment after the launch: it has [FOCUS_WAIT_MS] to come to
 * the app. An empty window list fails too: then nothing says what has the focus.
 */
@RunWith(AndroidJUnit4::class)
class NoDialogTest {

    @Test
    fun appWindowHasTheFocus() {
        ActivityScenario.launch(MainActivity::class.java).use {
            val instrumentation = InstrumentationRegistry.getInstrumentation()
            val pkg = instrumentation.targetContext.packageName
            val ua = instrumentation.uiAutomation
            // without this flag, UiAutomation lists no windows
            ua.serviceInfo = ua.serviceInfo.apply {
                flags = flags or AccessibilityServiceInfo.FLAG_RETRIEVE_INTERACTIVE_WINDOWS
            }
            val t0 = SystemClock.elapsedRealtime()
            var seen: String
            while (true) {
                try {
                    ua.waitForIdle(300, 2_000)
                } catch (e: TimeoutException) {
                    // never idle (an animation, a busy guest): read the windows anyway
                }
                val windows = ua.windows
                val focused = windows.firstOrNull { it.isFocused } ?: windows.firstOrNull { it.isActive }
                val owner = focused?.root?.packageName?.toString()
                if (owner == pkg) {
                    report(CLS, "focus_ms", SystemClock.elapsedRealtime() - t0)
                    return
                }
                seen = when {
                    windows.isEmpty() -> "UiAutomation listed no windows, so nothing says what has the focus"
                    focused == null -> "no window has the focus; windows: ${windows.joinToString { describe(it) }}"
                    else -> "the focused window is ${describe(focused)}, not $pkg's; windows: " +
                        windows.joinToString { describe(it) }
                }
                if (SystemClock.elapsedRealtime() - t0 > FOCUS_WAIT_MS) break
                SystemClock.sleep(250)
            }
            report(CLS, "focus_ms", -1)
            throw AssertionError("dialog: after ${FOCUS_WAIT_MS / 1000} s, $seen")
        }
    }

    private fun describe(w: AccessibilityWindowInfo): String {
        val type = when (w.type) {
            AccessibilityWindowInfo.TYPE_APPLICATION -> "application"
            AccessibilityWindowInfo.TYPE_INPUT_METHOD -> "input method"
            AccessibilityWindowInfo.TYPE_SYSTEM -> "system"
            AccessibilityWindowInfo.TYPE_ACCESSIBILITY_OVERLAY -> "accessibility overlay"
            AccessibilityWindowInfo.TYPE_SPLIT_SCREEN_DIVIDER -> "split-screen divider"
            else -> "type ${w.type}"
        }
        val flags = listOfNotNull("focused".takeIf { w.isFocused }, "active".takeIf { w.isActive })
        return "'${w.title ?: ""}' of ${w.root?.packageName ?: "?"} ($type, layer ${w.layer}" +
            flags.joinToString("") { ", $it" } + ")"
    }

    companion object {
        private const val CLS = "NoDialogTest"
        const val FOCUS_WAIT_MS = 5_000L
    }
}
