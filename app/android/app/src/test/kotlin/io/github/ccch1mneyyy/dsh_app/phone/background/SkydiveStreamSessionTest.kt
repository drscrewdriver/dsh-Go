package io.github.ccch1mneyyy.dsh_app.phone.background

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class SkydiveStreamSessionTest {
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
