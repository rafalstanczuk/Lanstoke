// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
package org.example.lskref

import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.SystemClock
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Test
import org.junit.runner.RunWith
import java.net.HttpURLConnection
import java.net.InetAddress
import java.net.URL
import java.util.concurrent.ExecutionException
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException

/**
 * The guest has a network an app can use: a default network the system VALIDATED, a public name that resolves,
 * and one HTTPS request that is answered. All three run every time; the failure names each one that failed.
 * The request goes the way an app's would: Java's default proxy selector, which follows the guest's proxy
 * setting when it has one.
 */
@RunWith(AndroidJUnit4::class)
class NetworkTest {

    private class Step(val name: String, val ok: Boolean, val ms: Long, val detail: String) {
        override fun toString() = if (ok) "$name: ok in $ms ms" else "$name: FAILED ($detail)"
    }

    @Test
    fun guestReachesThePublicNetwork() {
        val steps = listOf(
            step("validated network", VALIDATED_WAIT_MS + 2_000) { waitForValidatedNetwork() },
            step("dns $HOST", DNS_TIMEOUT_MS) { InetAddress.getAllByName(HOST).joinToString { it.hostAddress ?: "?" } },
            step("https GET $URL_204", HTTPS_TIMEOUT_MS) { get204() },
        )
        listOf("validated_ms", "dns_ms", "https_ms").zip(steps).forEach { (key, s) ->
            report(CLS, key, if (s.ok) s.ms else -1)
        }
        val failed = steps.filter { !it.ok }
        if (failed.isNotEmpty()) {
            throw AssertionError("network: ${failed.size} of 3 failed: " + steps.joinToString("; "))
        }
    }

    /** Runs [block] on a thread of its own, so a lookup or a request that never returns still ends the test. */
    private fun step(name: String, timeoutMs: Long, block: () -> String): Step {
        val pool = Executors.newSingleThreadExecutor()
        val t0 = SystemClock.elapsedRealtime()
        return try {
            pool.submit<String> { block() }.get(timeoutMs, TimeUnit.MILLISECONDS)
            Step(name, true, SystemClock.elapsedRealtime() - t0, "")
        } catch (e: TimeoutException) {
            Step(name, false, timeoutMs, "no answer within ${timeoutMs / 1000} s")
        } catch (e: ExecutionException) {
            Step(name, false, SystemClock.elapsedRealtime() - t0, e.cause?.toString() ?: e.toString())
        } finally {
            pool.shutdownNow()
        }
    }

    private fun waitForValidatedNetwork(): String {
        val cm = InstrumentationRegistry.getInstrumentation().targetContext
            .getSystemService(ConnectivityManager::class.java)
        val t0 = SystemClock.elapsedRealtime()
        var last: String
        while (true) {
            val net = cm.activeNetwork
            val caps = net?.let { cm.getNetworkCapabilities(it) }
            if (caps != null && caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)) return "$net"
            last = if (net == null) "no default network (dumpsys connectivity: Active default network: none)"
            else "default network $net not VALIDATED: $caps"
            if (SystemClock.elapsedRealtime() - t0 > VALIDATED_WAIT_MS) break
            SystemClock.sleep(500)
        }
        throw IllegalStateException("$last, after ${VALIDATED_WAIT_MS / 1000} s")
    }

    private fun get204(): String {
        val c = URL(URL_204).openConnection() as HttpURLConnection
        c.connectTimeout = HTTPS_TIMEOUT_MS.toInt()
        c.readTimeout = HTTPS_TIMEOUT_MS.toInt()
        c.instanceFollowRedirects = false
        c.useCaches = false
        try {
            val code = c.responseCode
            check(code == 204) { "answered HTTP $code, not 204" }
            return "204"
        } finally {
            c.disconnect()
        }
    }

    companion object {
        private const val CLS = "NetworkTest"
        /** A neutral endpoint that answers 204 with no body, made for connectivity checks. */
        const val HOST = "connectivitycheck.gstatic.com"
        const val URL_204 = "https://$HOST/generate_204"
        /** How long the default network may take to become VALIDATED (an AVD validates within seconds of boot). */
        const val VALIDATED_WAIT_MS = 30_000L
        const val DNS_TIMEOUT_MS = 10_000L
        /** The whole request: connect, TLS, answer. */
        const val HTTPS_TIMEOUT_MS = 15_000L
    }
}
