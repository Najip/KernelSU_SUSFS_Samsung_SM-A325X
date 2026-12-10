package io.github.najip.a325x.companion

import android.app.Activity
import android.app.AlertDialog
import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.system.OsConstants
import android.view.Menu
import android.view.View
import android.view.WindowInsets
import android.widget.PopupMenu
import android.widget.Toast
import java.util.concurrent.Executors

/**
 * The app's one window. It talks to the kernel (off the main thread) and
 * hands the answer to MainScreen, which draws it. The power menu (top
 * right) and "Report an issue" are here too.
 */
class MainActivity : Activity() {
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private lateinit var screen: MainScreen

    /** The kernel has the control file. */
    private var present = false
    private var status: KernelStatus? = null

    private val tick = object : Runnable {
        override fun run() {
            refresh()
            main.postDelayed(this, REFRESH_MS)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContentView(R.layout.activity_main)

        // The window goes under the status and navigation bars: keep the
        // content clear of them.
        findViewById<View>(R.id.root).setOnApplyWindowInsetsListener { view, insets ->
            val bars = insets.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout())
            view.setPadding(bars.left, bars.top, bars.right, bars.bottom)
            insets
        }

        screen = MainScreen(
            findViewById(R.id.root), layoutInflater, kernelVersion(), BuildConfig.VERSION_NAME,
            object : MainScreen.Actions {
                override fun choosePlan(id: String) = this@MainActivity.choosePlan(id)
                override fun setUltra(on: Boolean) = this@MainActivity.setUltra(on)
                override fun openPowerMenu(anchor: View) = showPowerMenu(anchor)
                override fun report() = this@MainActivity.report()
            },
        )
        render()
    }

    override fun onResume() {
        super.onResume()
        main.post(tick)
    }

    override fun onPause() {
        main.removeCallbacks(tick)
        super.onPause()
    }

    override fun onDestroy() {
        worker.shutdown()
        super.onDestroy()
    }

    // ------------------------------------------------------------ the kernel

    private fun refresh() {
        worker.execute {
            val here = KernelCtl.present()
            val now = if (here) Kernel.read(this) else null
            main.post {
                present = here
                status = now
                render()
            }
        }
    }

    /** Sends one request, then shows the kernel's state after it. */
    private fun ask(request: String, saved: (KernelStatus) -> Unit = {}) {
        worker.execute {
            var answer = Kernel.request(this, request)
            if (answer.errno == 0) {
                if (answer.status?.agent == true) {
                    // The root module carries it out: give it a moment.
                    Thread.sleep(MODULE_WAIT_MS)
                    answer = answer.copy(status = Kernel.read(this))
                }
                answer.status?.let(saved)
            }
            main.post {
                if (isDestroyed) return@post
                answer.status?.let { status = it }
                if (answer.errno != 0) toast(errorText(answer.errno))
                render()
            }
        }
    }

    private fun choosePlan(id: String) {
        val now = status ?: return
        // On a root kernel only with the companion module attached: it
        // carries the plan out (and keeps it over a restart itself).
        if (!now.allowed || (now.rootKernel && !now.agent)) return
        ask("plan $id") { after ->
            if (!after.agent) Saved.setPlan(this, after.base)
        }
    }

    private fun setUltra(on: Boolean) {
        ask(if (on) "ultra 1" else "ultra 0") { Saved.setUltra(this, on) }
    }

    private fun render() = screen.render(present, status)

    // ---------------------------------------------------------- power menu

    private fun showPowerMenu(anchor: View) {
        val now = status
        val targets = Reboots.list.filter { now != null && now.allowed && it.id in now.reboots }
        if (targets.isEmpty()) {
            toast(getString(R.string.power_none))
            return
        }
        val popup = PopupMenu(this, anchor)
        // Each restart with its icon (a popup menu hides icons unless told).
        popup.setForceShowIcon(true)
        targets.forEachIndexed { index, target ->
            popup.menu.add(Menu.NONE, index, index, target.title).setIcon(target.icon)
        }
        popup.setOnMenuItemClickListener { item ->
            confirmReboot(targets[item.itemId])
            true
        }
        popup.show()
    }

    private fun confirmReboot(target: Reboots.Target) {
        // Without the root module the kernel restarts by itself, at once.
        val direct = status?.agent != true
        AlertDialog.Builder(this)
            .setTitle(target.title)
            .setMessage(if (direct) R.string.reboot_confirm_direct else R.string.reboot_confirm)
            .setPositiveButton(target.title) { _, _ -> ask("reboot ${target.id}") }
            .setNegativeButton(android.R.string.cancel, null)
            .show()
    }

    // -------------------------------------------------------------- report

    private fun report() {
        val now = status
        val root = when {
            now == null -> "kernel without the app control"
            !now.rootKernel -> "no-root kernel"
            now.agent -> "root kernel, companion module attached"
            else -> "root kernel, companion module not running"
        }
        val settings = if (now != null && now.allowed) "plan=${now.plan} ultra=${if (now.ultra) 1 else 0}" else ""
        val url = IssueReport.url(
            kernel = kernelVersion(),
            rom = "${Build.DISPLAY} (Android ${Build.VERSION.RELEASE}, model ${Build.MODEL})",
            root = root,
            app = "companion app v${BuildConfig.VERSION_NAME}",
            settings = settings,
        )
        try {
            startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)))
        } catch (e: ActivityNotFoundException) {
            toast(getString(R.string.report_no_browser))
        }
    }

    // --------------------------------------------------------------- small

    private fun kernelVersion(): String = System.getProperty("os.version") ?: getString(R.string.value_unknown)

    private fun errorText(errno: Int): String = when (errno) {
        OsConstants.EACCES, OsConstants.EPERM -> getString(R.string.error_refused)
        OsConstants.EINVAL -> getString(R.string.error_unknown_request)
        OsConstants.EIO -> getString(R.string.error_not_set)
        OsConstants.EBUSY -> getString(R.string.error_busy)
        Kernel.NO_CONTROL -> getString(R.string.error_no_control)
        else -> getString(R.string.error_other, errno)
    }

    private fun toast(text: String) {
        Toast.makeText(this, text, Toast.LENGTH_LONG).show()
    }

    private companion object {
        const val REFRESH_MS = 3000L
        const val MODULE_WAIT_MS = 800L
    }
}
