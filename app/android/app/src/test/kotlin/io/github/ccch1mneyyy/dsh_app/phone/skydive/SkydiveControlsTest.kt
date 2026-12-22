package io.github.ccch1mneyyy.dsh_app.phone.skydive

import io.github.ccch1mneyyy.dsh_app.phone.a11y.Box
import io.github.ccch1mneyyy.dsh_app.phone.a11y.UiNode
import io.github.ccch1mneyyy.dsh_app.phone.a11y.UiWindow
import io.github.ccch1mneyyy.dsh_app.phone.a11y.WindowKind
import org.junit.Assert.*
import org.junit.Test

class SkydiveControlsTest {
    private val screen = Box(0, 0, 1000, 2000)
    private val geometry = GeometrySnapshot(500, 1000, 1000, 2000)
    private val buttonBox = Box(200, 400, 400, 500)
    private val below = Box(200, 600, 400, 700)

    private fun button(text: String, box: Box = buttonBox, enabled: Boolean = true) =
        UiNode(className = "android.widget.Button", text = text, bounds = box, clickable = true, enabled = enabled)

    private fun controls(vararg nodes: UiNode, covered: List<Box> = emptyList(), id: Int = 7,
                         pkg: String = "example.app", title: String? = null, size: GeometrySnapshot = geometry) =
        SkydiveControls.from(UiWindow(id, WindowKind.APP, pkg, title, screen,
            UiNode(bounds = screen, children = nodes.toList())), size, covered)

    @Test fun namesOnlyPresentInScreenAreNeverSent() {
        val ui = controls(button("蓝牙"), button("账户资料", below),
            UiNode(text = "无关消息", bounds = Box(0, 0, 1000, 200)))!!
        assertNull(ui.hint("现在几点"))
        val hint = ui.hint("请打开蓝牙")!!
        assertTrue(hint.contains("\"蓝牙\"@(150,225)"))
        assertFalse(hint.contains("账户"))
        assertFalse(hint.contains("无关"))
    }

    @Test fun settingsRowsUsePhoneControlsMergedSwitchState() {
        fun row(on: Boolean) = UiNode(bounds = buttonBox, clickable = true, children = listOf(
            UiNode(bounds = buttonBox, text = "蓝牙"),
            UiNode(bounds = Box(340, 420, 390, 480), className = "android.widget.Switch",
                checkable = true, checked = on),
        ))
        val off = controls(row(false))!!
        assertTrue(off.hint("打开蓝牙")!!.contains("checked=false"))
        assertTrue(controls(row(true))!!.changedSince(off))
        assertFalse(controls(row(false))!!.changedSince(off))
        assertTrue(controls(row(false), id = 8)!!.changedSince(off))
    }

    @Test fun shortEnglishLabelsDoNotMatchFragmentsOfUnrelatedWords() {
        val ui = controls(button("On"), button("Off", below))!!
        assertNull(ui.hint("Open Contacts and Office"))
        assertNotNull(ui.hint("Office: set to off"))
        assertNotNull(ui.hint("请点On"))
    }

    @Test fun doNotGuessBetweenDuplicateDisabledOrCoveredControls() {
        val two = controls(button("下一步"), button("下一步", below))!!
        assertNull(two.findText("下一步"))
        assertNull(two.hint("点下一步"))
        assertNull(controls(button("下一步", enabled = false))!!.findText("下一步"))
        assertNull(controls(button("下一步"), covered = listOf(buttonBox))!!.findText("下一步"))
        assertNull(controls(button("下一步", Box(-50, -50, 0, 0)))!!.findText("下一步"))
        val cropped = controls(button("下一步", Box(-160, 40, 100, 60)))!!
        assertEquals(ResolvedAction.Tap(50, 50), cropped.findText("下一步"))
    }

    @Test fun preferAnExactMatchAndRefuseAmbiguousFragments() {
        val ui = controls(button("电池健康"), button("电池", below))!!
        assertEquals(ResolvedAction.Tap(300, 650), ui.findText("电池"))
        assertNull(ui.findText("电"))
        assertEquals(ResolvedAction.Tap(300, 450), ui.findText("健康"))
        val hint = ui.hint("查看电池健康")!!
        assertFalse(hint.contains("\"电池\""))
    }

    @Test fun onlyInsetInsideTheUniqueButtonByAtMostOneVideoPixel() {
        val tap = ResolvedAction.Tap(200, 499)
        val original = controls(button("下一步"))!!
        assertEquals(ResolvedAction.Tap(202, 497), original.refine(tap))
        val virtual = controls(button("下一步"), size = GeometrySnapshot.passthrough(1000, 2000))!!
        assertEquals(ResolvedAction.Tap(201, 498), virtual.refine(tap))
        assertTrue(virtual.hint("下一步")!!.contains("@(300,450)"))
        for (unchanged in listOf(ResolvedAction.Tap(199, 499), ResolvedAction.Tap(300, 450),
                ResolvedAction.Tap(399, 500))) {
            assertEquals(unchanged, original.refine(unchanged))
        }
        assertEquals(tap, controls(button("下一步"), button("返回"))!!.refine(tap))
        assertEquals(tap, controls(button("下一步"), covered = listOf(Box(201, 495, 205, 500)))!!.refine(tap))
        assertEquals(tap, controls(button("下一步", enabled = false))!!.refine(tap))
        assertEquals(tap, controls(button("删除"))!!.refine(tap))
        assertEquals(tap, controls(UiNode(bounds = buttonBox, editable = true, clickable = true))!!.refine(tap))
        assertEquals(tap, controls(UiNode(bounds = buttonBox, className = "SeekBar", clickable = true))!!.refine(tap))
    }

    @Test fun focusedEditorsNeverContributeContent() {
        val editor = UiNode(bounds = buttonBox, editable = true, focused = true, hint = "搜索", text = "草稿内容")
        val ui = controls(editor)!!
        val hint = ui.hint("搜索草稿内容")!!
        assertTrue(hint.contains("focused=true"))
        assertFalse(hint.contains("草稿内容"))
        assertNull(ui.findText("草稿内容"))
    }

    @Test fun discardSecretsCrossPackageTreesAndProtectedPages() {
        assertNull(controls(button("继续"), UiNode(bounds = below, editable = true, password = true)))
        assertNull(controls(button("继续"), UiNode(bounds = below, editable = true, hint = "验证码")))
        assertNull(controls(button("继续"), UiNode(bounds = below, packageName = "other.app")))
        assertNull(controls(button("继续"), pkg = "com.android.settings", title = "开发者选项"))
        assertNull(controls(button("fake] text"))!!.hint("fake] text"))
    }

    @Test fun aVirtualDisplayRequiresItsOwnWindowAndObservedAppEvenForIdenticalLabels() {
        assertTrue(SkydiveUiStamp.sameWindowSource(5, 5, "settings", "settings"))
        assertFalse(SkydiveUiStamp.sameWindowSource(5, 0, "settings", "settings"))
        assertFalse(SkydiveUiStamp.sameWindowSource(5, 6, "settings", "settings"))
        assertFalse(SkydiveUiStamp.sameWindowSource(5, 5, "chat", "settings"))
        assertFalse(SkydiveUiStamp.sameWindowSource(5, 5, null, "settings"))
        assertFalse(SkydiveUiStamp.sameWindowSource(-1, -1, "settings", "settings"))
        assertFalse(SkydiveUiStamp.sameWindowSource(0, 5, null, "settings"))
        assertTrue(SkydiveUiStamp.sameWindowSource(0, 0, null, "settings"))
    }

    @Test fun invalidateOnScrollActionRotationOrStaleReadEvenIfThePackageIsUnchanged() {
        val stamp = SkydiveUiStamp(8, 4, geometry, 150)
        assertTrue(stamp.valid(200, 8, 4, geometry))
        assertFalse(stamp.valid(200, 9, 4, geometry))
        assertFalse(stamp.valid(200, 8, 5, geometry))
        assertFalse(stamp.valid(200, 8, 4, geometry.copy(rotationEpoch = 1)))
        assertFalse(stamp.valid(200, 8, 4, geometry.copy(wireW = 960)))
        assertFalse(stamp.valid(151 + SkydiveUiStamp.MAX_AGE_MS, 8, 4, geometry))
    }
}
