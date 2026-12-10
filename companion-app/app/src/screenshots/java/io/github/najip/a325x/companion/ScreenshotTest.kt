package io.github.najip.a325x.companion

import android.view.View
import android.view.ViewGroup
import android.widget.TextView
import app.cash.paparazzi.DeviceConfig
import app.cash.paparazzi.Paparazzi
import com.android.ide.common.rendering.api.SessionParams
import com.android.resources.Density
import com.android.resources.NightMode
import org.junit.Rule
import org.junit.Test

/**
 * Draws the screen on the PC for each kind of kernel, in the dark theme,
 * without a phone: gradle -Pscreenshots :app:recordPaparazziDebug
 *
 * Each picture is one screen of the Galaxy A32 4G: 1080 x 2400 pixels at
 * the phone's own 420 dpi (411 x 914 dp), saved at that size. What does not
 * fit on one screen is cut off at the bottom, as on the phone before you
 * scroll. Android's status bar is left out.
 */
class ScreenshotTest {
    @get:Rule
    val paparazzi = Paparazzi(
        deviceConfig = DeviceConfig.PIXEL_5.copy(
            screenWidth = 1080, screenHeight = 2400, xdpi = 411, ydpi = 411,
            density = Density.create(420), nightMode = NightMode.NIGHT,
        ),
        theme = "AppTheme",
        renderingMode = SessionParams.RenderingMode.NORMAL,
        showSystemUi = false,
        useDeviceResolution = true,
    )

    private val kernel = "4.14.357 Aigis - DEATH-forkby-gh.Najip"
    private val nothing = object : MainScreen.Actions {
        override fun choosePlan(id: String) = Unit
        override fun setUltra(on: Boolean) = Unit
        override fun openPowerMenu(anchor: View) = Unit
        override fun report() = Unit
    }

    /** No scroll bar in the pictures: on the phone it only flashes up. */
    private fun hideScrollBars(view: View) {
        view.isVerticalScrollBarEnabled = false
        if (view is ViewGroup) for (i in 0 until view.childCount) hideScrollBars(view.getChildAt(i))
    }

    /**
     * The layout on the A32's screen, checked after it was drawn: everything
     * that can be tapped is at least 48 dp high and wide, no text is cut off
     * with "...", and nothing is wider than the screen.
     */
    private fun checkLayout(root: View, name: String) {
        val density = root.resources.displayMetrics.density
        val smallest = (48 * density).toInt() - 1
        val problems = ArrayList<String>()
        fun label(view: View): String =
            if (view.id != View.NO_ID) view.resources.getResourceEntryName(view.id) else view.javaClass.simpleName
        fun walk(view: View) {
            if (view.visibility != View.VISIBLE) return
            if (view.isClickable && (view.width < smallest || view.height < smallest)) {
                problems += "tap target under 48 dp: ${label(view)} (${view.width} x ${view.height} px)"
            }
            if (view.width > root.width) problems += "wider than the screen: ${label(view)}"
            if (view is TextView) {
                val lines = view.layout
                if (lines != null && (0 until lines.lineCount).any { lines.getEllipsisCount(it) > 0 }) {
                    problems += "text cut off: ${label(view)} \"${view.text}\""
                }
            }
            if (view is ViewGroup) for (i in 0 until view.childCount) walk(view.getChildAt(i))
        }
        walk(root)
        check(problems.isEmpty()) { "$name on the A32's screen:\n" + problems.joinToString("\n") }
    }

    private fun shot(name: String, present: Boolean, status: String?) {
        val view = paparazzi.inflate<View>(R.layout.activity_main)
        MainScreen(view, paparazzi.layoutInflater, kernel, "0.2.0", nothing)
            .render(present, status?.let(KernelStatus::parse))
        hideScrollBars(view)
        paparazzi.snapshot(view, name)
        checkLayout(view, name)
    }

    @Test
    fun noRootKernel() = shot(
        "no-root", true,
        "version=1\nroot=0\nallowed=1\nagent=0\nplan=balanced\nbase=balanced\nultra=0\n" +
            "reboot=system recovery download off\nplans=default battery balanced performance ultra\n" +
            "cpu_temp=41250\ngpu_khz=663000\n",
    )

    @Test
    fun noRootKernelUltra() = shot(
        "no-root-ultra", true,
        "version=1\nroot=0\nallowed=1\nagent=0\nplan=ultra\nbase=battery\nultra=1\n" +
            "reboot=system recovery download off\nplans=default battery balanced performance ultra\n" +
            "cpu_temp=58400\ngpu_khz=950000\n",
    )

    @Test
    fun rootKernel() = shot(
        "root", true,
        "version=1\nroot=1\nallowed=1\nagent=1\nplan=performance\nultra=0\nreq=0 \n" +
            "reboot=system recovery download fastboot safe soft ui off\n" +
            "plans=default battery balanced performance ultra\ncpu_temp=44900\ngpu_khz=663000\n",
    )

    @Test
    fun rootKernelNoModule() = shot(
        "root-no-module", true,
        "version=1\nroot=1\nallowed=1\nagent=0\nplan=default\nbase=default\nultra=0\n" +
            "reboot=system recovery download off\nplans=default battery balanced performance ultra\n" +
            "cpu_temp=44900\ngpu_khz=663000\n",
    )

    @Test
    fun otherKernel() = shot("other-kernel", false, null)
}
