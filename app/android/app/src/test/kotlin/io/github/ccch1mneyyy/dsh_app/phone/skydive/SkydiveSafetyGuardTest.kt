package io.github.ccch1mneyyy.dsh_app.phone.skydive

import io.github.ccch1mneyyy.dsh_app.phone.PhonePolicies
import io.github.ccch1mneyyy.dsh_app.phone.PhoneUnlocks
import io.github.ccch1mneyyy.dsh_app.phone.SafetyRules
import org.junit.Assert.*
import org.junit.Test

class SkydiveSafetyGuardTest {
    @Test
    fun liveGrantsMatchLaunchAndForegroundChecksAndRemainIndependent() {
        val own = "io.github.ccch1mneyyy.dsh_app.test"
        val custom = "com.example.private"
        fun guard(vararg grants: String) = SkydiveSafetyGuard(
            policiesProvider = { PhonePolicies(denyPackages = SafetyRules.DEFAULT_DENY + custom) },
            installedPackage = own,
            liveGrants = grants.toSet(),
        )
        val cases = mapOf(
            "ownApp" to listOf(own, SafetyRules.OWN_PACKAGE),
            "systemUi" to listOf("com.android.permissioncontroller", "com.android.systemui", "com.miui.securitycenter"),
            "protectedApps" to listOf("com.eg.android.AlipayGphone", "com.icbc"),
        )
        for (grant in cases.keys + "secretFields") {
            val active = guard(grant)
            assertEquals(grant == "secretFields", active.allowSecretFields)
            val blocked = active.blockedLaunchPackages()
            for ((category, packages) in cases) {
                for (pkg in packages) {
                    assertEquals(pkg, grant == category, active.checkPackage(pkg) is SkydiveSafetyGuard.Verdict.Allow)
                    assertEquals(pkg, grant != category, pkg in blocked)
                }
            }
            assertTrue(SkydiveSafetyGuard.SETTINGS_PACKAGE in blocked)
        }
        val all = guard("ownApp", "systemUi", "protectedApps", "secretFields")
        assertTrue(all.checkPackage(custom, true) is SkydiveSafetyGuard.Verdict.Block)
        assertTrue(custom in all.blockedLaunchPackages(true))
        assertTrue(all.checkEnvironment(true, own, true) is SkydiveSafetyGuard.Verdict.Block)
        assertTrue(all.checkKeyCode(SkydiveSafetyGuard.KEYCODE_POWER) is SkydiveSafetyGuard.Verdict.Block)
        assertTrue(guard().checkPackage(own, true) is SkydiveSafetyGuard.Verdict.Block)
    }


    @Test
    fun blocksLockedScreenImmediately() {
        val guard = SkydiveSafetyGuard(installedPackage = "io.github.ccch1mneyyy.dsh_app.test")
        val verdict = guard.checkEnvironment(isLocked = true, topPackage = "com.example.notes", allowSettings = true)
        assertTrue(verdict is SkydiveSafetyGuard.Verdict.Block)
        assertEquals(SkydiveSafetyGuard.RULE_LOCKED, (verdict as SkydiveSafetyGuard.Verdict.Block).rule)
    }

    @Test
    fun blocksDefaultDenyAndCustomDenyPackagesEvenWhenAllowSettingsEnabled() {
        val customPolicies = PhonePolicies(denyPackages = SafetyRules.DEFAULT_DENY + "com.example.secretbank")
        val guard = SkydiveSafetyGuard(
            policiesProvider = { customPolicies },
            installedPackage = "io.github.ccch1mneyyy.dsh_app.test",
        )
        for (pkg in listOf("com.eg.android.AlipayGphone", "com.icbc", "com.example.secretbank")) {
            val verdict = guard.checkPackage(pkg, allowSettings = true)
            assertTrue("Expected $pkg blocked", verdict is SkydiveSafetyGuard.Verdict.Block)
            assertEquals(SkydiveSafetyGuard.RULE_DENY_LIST, (verdict as SkydiveSafetyGuard.Verdict.Block).rule)
        }
    }

    @Test
    fun blocksOwnPackageAndSideBuildApplicationIdUnlessUnlocked() {
        var policies = PhonePolicies()
        val sidePkg = "io.github.ccch1mneyyy.dsh_app.test"
        val guard = SkydiveSafetyGuard(policiesProvider = { policies }, installedPackage = sidePkg)

        for (pkg in listOf(SafetyRules.OWN_PACKAGE, sidePkg)) {
            val blocked = guard.checkPackage(pkg, allowSettings = true)
            assertTrue(blocked is SkydiveSafetyGuard.Verdict.Block)
            assertEquals(SkydiveSafetyGuard.RULE_OWN_APP, (blocked as SkydiveSafetyGuard.Verdict.Block).rule)
        }

        policies = PhonePolicies(unlocks = PhoneUnlocks(ownApp = true))
        assertSame(SkydiveSafetyGuard.Verdict.Allow, guard.checkPackage(SafetyRules.OWN_PACKAGE))
        assertSame(SkydiveSafetyGuard.Verdict.Allow, guard.checkPackage(sidePkg))
    }

    @Test
    fun allowSettingsExemptsOnlySettingsWhileSecuritySystemPackagesStayHardBlocked() {
        val guard = SkydiveSafetyGuard(installedPackage = "io.github.ccch1mneyyy.dsh_app.test")

        // Default: com.android.settings is blocked.
        val defaultSettings = guard.checkPackage("com.android.settings", allowSettings = false)
        assertTrue(defaultSettings is SkydiveSafetyGuard.Verdict.Block)
        assertEquals(SkydiveSafetyGuard.RULE_SYSTEM_SETTINGS, (defaultSettings as SkydiveSafetyGuard.Verdict.Block).rule)

        // Explicit experiment toggle: com.android.settings is allowed.
        assertSame(SkydiveSafetyGuard.Verdict.Allow, guard.checkPackage("com.android.settings", allowSettings = true))

        // Security system packages stay hard-blocked even when allowSettings = true!
        val hardSecurity = listOf(
            "com.android.permissioncontroller",
            "com.google.android.permissioncontroller",
            "com.android.packageinstaller",
            "com.google.android.packageinstaller",
            "com.android.systemui",
            "com.miui.securitycenter",
            "com.coloros.safecenter",
            "com.oplus.safecenter",
            "com.vivo.permissionmanager",
            "com.iqoo.secure",
            "com.android.keychain",
            "com.android.vpndialogs",
            "com.android.certinstaller",
        )
        for (pkg in hardSecurity) {
            val verdict = guard.checkPackage(pkg, allowSettings = true)
            assertTrue("Expected $pkg hard-blocked", verdict is SkydiveSafetyGuard.Verdict.Block)
            assertEquals(SkydiveSafetyGuard.RULE_SECURITY_SYSTEM, (verdict as SkydiveSafetyGuard.Verdict.Block).rule)
        }

        // Ordinary third-party apps pass.
        assertSame(SkydiveSafetyGuard.Verdict.Allow, guard.checkPackage("com.android.chrome", allowSettings = false))
    }

    @Test
    fun blocksSleepAndPowerKeysWhileAllowingNormalKeys() {
        val guard = SkydiveSafetyGuard(installedPackage = "io.github.ccch1mneyyy.dsh_app.test")

        val sleep = guard.checkKeyCode(SkydiveSafetyGuard.KEYCODE_SLEEP) as SkydiveSafetyGuard.Verdict.Block
        assertEquals(SkydiveSafetyGuard.RULE_FORBIDDEN_KEY, sleep.rule)
        assertFalse(sleep.pauseSession)

        val power = guard.checkKeyCode(SkydiveSafetyGuard.KEYCODE_POWER) as SkydiveSafetyGuard.Verdict.Block
        assertEquals(SkydiveSafetyGuard.RULE_FORBIDDEN_KEY, power.rule)

        assertSame(SkydiveSafetyGuard.Verdict.Allow, guard.checkKeyCode(4))  // KEYCODE_BACK
        assertSame(SkydiveSafetyGuard.Verdict.Allow, guard.checkKeyCode(66)) // KEYCODE_ENTER
    }

    @Test
    fun blackFrameDetectorTripsOnThreeConsecutiveSmallIdrsAndResetsOnNormalFrame() {
        val guard = SkydiveSafetyGuard(installedPackage = "io.github.ccch1mneyyy.dsh_app.test")

        assertSame(SkydiveSafetyGuard.Verdict.Allow, guard.recordIdrFrame(800, "com.example.app"))
        assertSame(SkydiveSafetyGuard.Verdict.Allow, guard.recordIdrFrame(950, "com.example.app"))
        // Normal IDR resets the consecutive counter.
        assertSame(SkydiveSafetyGuard.Verdict.Allow, guard.recordIdrFrame(45_000, "com.example.app"))

        assertSame(SkydiveSafetyGuard.Verdict.Allow, guard.recordIdrFrame(700, "com.example.app"))
        assertSame(SkydiveSafetyGuard.Verdict.Allow, guard.recordIdrFrame(1_199, "com.example.app"))
        val tripped = guard.recordIdrFrame(500, "com.example.app")
        assertTrue(tripped is SkydiveSafetyGuard.Verdict.Block)
        val block = tripped as SkydiveSafetyGuard.Verdict.Block
        assertEquals(SkydiveSafetyGuard.RULE_BLACK_FRAME, block.rule)
        assertEquals("com.example.app", block.packageName)
        assertTrue(block.pauseSession)

        // Manual reset clears the counter.
        guard.resetFrameMonitor()
        assertSame(SkydiveSafetyGuard.Verdict.Allow, guard.recordIdrFrame(500, "com.example.app"))
    }

    @Test
    fun blockedLaunchPackagesHonorsAllowSettingsToggle() {
        val guard = SkydiveSafetyGuard(installedPackage = "io.github.ccch1mneyyy.dsh_app.test")
        val strict = guard.blockedLaunchPackages(allowSettings = false)
        assertTrue("com.android.settings" in strict)
        assertTrue("com.vivo.permissionmanager" in strict)
        assertTrue("com.eg.android.AlipayGphone" in strict)
        assertTrue("io.github.ccch1mneyyy.dsh_app.test" in strict)

        val relaxed = guard.blockedLaunchPackages(allowSettings = true)
        assertFalse("com.android.settings" in relaxed)
        assertTrue("com.vivo.permissionmanager" in relaxed)
        assertTrue("com.iqoo.secure" in relaxed)
        assertTrue("com.eg.android.AlipayGphone" in relaxed)
    }
}
