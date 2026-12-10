package io.github.najip.a325x.companion

import android.view.View
import app.cash.paparazzi.DeviceConfig
import app.cash.paparazzi.Paparazzi
import com.android.ide.common.rendering.api.SessionParams
import com.android.resources.NightMode
import org.junit.Rule
import org.junit.Test

/**
 * Draws the screen on the PC for each kind of kernel, in the dark theme,
 * without a phone: gradle -Pscreenshots :app:recordPaparazziDebug
 * The size is that of the A32's screen (1080 x 2400).
 */
class ScreenshotTest {
    @get:Rule
    val paparazzi = Paparazzi(
        deviceConfig = DeviceConfig.PIXEL_5.copy(
            screenWidth = 1080, screenHeight = 2400, nightMode = NightMode.NIGHT,
        ),
        theme = "AppTheme",
        renderingMode = SessionParams.RenderingMode.V_SCROLL,
    )

    private val kernel = "4.14.357 Aigis - DEATH-forkby-gh.Najip"
    private val nothing = object : MainScreen.Actions {
        override fun choosePlan(id: String) = Unit
        override fun setUltra(on: Boolean) = Unit
        override fun openPowerMenu(anchor: View) = Unit
        override fun report() = Unit
    }

    private fun shot(name: String, present: Boolean, status: String?) {
        val view = paparazzi.inflate<View>(R.layout.activity_main)
        MainScreen(view, paparazzi.layoutInflater, kernel, "0.1.0", nothing)
            .render(present, status?.let(KernelStatus::parse))
        paparazzi.snapshot(view, name)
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
    fun otherKernel() = shot("other-kernel", false, null)
}
