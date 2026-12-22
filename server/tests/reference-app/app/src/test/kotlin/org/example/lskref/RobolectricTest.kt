// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
package org.example.lskref

import android.widget.TextView
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * A unit test on Robolectric, in the test JVM Gradle forks. Robolectric needs its android-all jar for the SDK
 * below and fetches it from Maven Central into `~/.m2` the first time; later runs read it from there. So on a
 * machine (or a SERVER box) whose `~/.m2` lacks that jar, a pass shows that the test JVM reaches the network
 * (on the SERVER: through the box's proxy). SDK 34 runs on JDK 17, the oldest JDK a SERVER box may have.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class RobolectricTest {

    @Test
    fun activityShowsItsGreeting() {
        val controller = Robolectric.buildActivity(MainActivity::class.java).setup()
        try {
            val activity = controller.get()
            assertEquals(activity.getString(R.string.greeting),
                activity.findViewById<TextView>(R.id.greeting).text.toString())
        } finally {
            controller.pause().stop().destroy()
        }
    }
}
