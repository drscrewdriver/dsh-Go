package io.github.ccch1mneyyy.dsh_app.phone.background

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertThrows
import org.junit.Test

class SkydiveStreamSessionTest {
    private fun settingsFailure(pkg: String) = SecurityException(
        "Given calling package $pkg does not match caller's uid 2000"
    ).apply {
        stackTrace = arrayOf(
            StackTraceElement("android.app.ActivityThread", "acquireProvider", "ActivityThread.java", 1),
            StackTraceElement("android.provider.Settings\$NameValueCache", "getStringForUser", "Settings.java", 1)
        )
    }

    @Test fun shellRecoversSettingsLookupForBothContextOriginsOnlyOnce() {
        for (pkg in listOf("android", "io.github.ccch1mneyyy.dsh_app")) {
            val failure = settingsFailure(pkg)
            val calls = mutableListOf<String>()
            val result = withSkydiveSettings(2000, { assertSame(failure, it); calls.add("install") }) {
                calls.add("start")
                if (calls.size == 1) throw failure
                "ready"
            }
            assertEquals("ready", result)
            assertEquals(listOf("start", "install", "start"), calls)
        }
    }

    @Test fun ordinaryStartupRootAndOtherDenialsNeverInstallSettings() {
        assertEquals("ready", withSkydiveSettings(2000, { error("unexpected install") }) { "ready" })
        val mismatch = settingsFailure("android")
        for ((uid, failure) in listOf(
            0 to mismatch,
            2000 to SecurityException(mismatch.message),
            2000 to SecurityException("permission denied").apply { stackTrace = mismatch.stackTrace },
        )) {
            assertSame(failure, assertThrows(SecurityException::class.java) {
                withSkydiveSettings(uid, { error("unexpected install") }) { throw failure }
            })
        }
    }

    @Test fun repeatedDenialPropagatesAfterOneRecovery() {
        var attempts = 0
        val failure = SecurityException(
            "Unable to find app for caller shell (pid=42) when getting content provider settings"
        ).apply { stackTrace = settingsFailure("android").stackTrace }
        assertSame(failure, assertThrows(SecurityException::class.java) {
            withSkydiveSettings(2000, {}) {
                attempts++
                throw failure
            }
        })
        assertEquals(2, attempts)
    }

    @Test fun confirmedLaunchReturnsImmediatelyOrOnFirstMatch() {
        assertEquals("target", observeSkydiveLaunch("target", { 0L }, { error("already visible") }) { "target" })
        var elapsed = 0L
        var probes = 0
        val top = observeSkydiveLaunch("target", { elapsed }, { elapsed += it }) {
            if (++probes == 1) "launcher" else "target"
        }
        assertEquals("target", top)
        assertEquals(2, probes)
        assertEquals(50L, elapsed)
    }

    @Test fun unavailableOrMismatchedPackagesNeverBecomeTheRequestedPackage() {
        var elapsed = 0L
        var probes = 0
        assertNull(observeSkydiveLaunch("target", { elapsed }, { elapsed += it }) {
            probes++
            null
        })
        assertEquals(4, probes)
        assertEquals(150L, elapsed)
        val top = observeSkydiveLaunch("target", { elapsed }, { elapsed += it }) { "launcher" }
        assertEquals("launcher", top)
    }

    @Test fun coldLaunchWaitsForTargetOnTheVirtualDisplayAndTimesOutOnAnEmptyDisplay() {
        var elapsed = 0L
        val match = observeSkydiveLaunch("target", { elapsed }, { elapsed += it }, timeoutMs = 2_000L) {
            if (elapsed < 600L) null else "target"
        }
        assertEquals("target", match)
        assertEquals(600L, elapsed)
        assertNull(observeSkydiveLaunch("target", { elapsed }, { elapsed += it }, timeoutMs = 2_000L) { null })
        assertEquals(2_600L, elapsed)
    }

    @Test fun slowProbesUseUpTheSameWaitBudget() {
        var elapsed = 0L
        val waits = mutableListOf<Long>()
        observeSkydiveLaunch("target", { elapsed }, {
            waits.add(it)
            elapsed += it
        }) {
            elapsed += 40
            null
        }
        assertEquals(listOf(50L, 20L), waits)
    }

    @Test fun failedLaterMappingOnlyPastesTheUnsentSuffix() {
        val prefix = "a".repeat(300)
        val suffix = "b".repeat(300) + "tail"
        val typed = mutableListOf<String>()
        val remaining = typeSkydiveAsciiPrefix(prefix + suffix) { chunk ->
            if (chunk == prefix) typed.add(chunk) else false
        }
        assertEquals(listOf(prefix), typed)
        assertEquals(suffix, remaining)
        assertEquals("", typeSkydiveAsciiPrefix(prefix + suffix) { true })
        assertEquals(prefix + suffix, typeSkydiveAsciiPrefix(prefix + suffix) { false })
    }
}
