// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
package org.example.lskref

import android.os.Bundle
import android.util.Log
import androidx.test.platform.app.InstrumentationRegistry

/** `am instrument`'s "in progress" status code: a test runner counts it as no test result. */
private const val STATUS_IN_PROGRESS = 2

/**
 * A figure a test measured, so runs can be compared: written before the test asserts anything, twice.
 * - an instrumentation status line, `INSTRUMENTATION_STATUS: lskref.<Class>.<key>=<value>`, in the output of
 *   `am instrument -r` (Lanstoke's `device <avd> instrument` keeps it in `instrument.txt`);
 * - a log line, tag `LskRef`, `lskref.<Class>.<key>=<value>`, in logcat (and in the logcat files Gradle keeps
 *   for each connected test).
 * reference-suite.sh reads either.
 */
internal fun report(cls: String, key: String, value: Long) {
    val name = "lskref.$cls.$key"
    Log.i("LskRef", "$name=$value")
    InstrumentationRegistry.getInstrumentation()
        .sendStatus(STATUS_IN_PROGRESS, Bundle().apply { putString(name, value.toString()) })
}
