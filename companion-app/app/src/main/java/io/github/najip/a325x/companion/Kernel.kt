package io.github.najip.a325x.companion

import android.content.Context

/** What the app does with the kernel: read its state, send one request. */
object Kernel {

    /** The answer to a request: 0 or an error number, and the state after it. */
    data class Answer(val errno: Int, val status: KernelStatus?)

    /** Error number used when the kernel has no control file. */
    const val NO_CONTROL = -1

    /** The kernel's state, or null when it has no control file. */
    fun read(context: Context): KernelStatus? =
        KernelCtl.open(context)?.use { it.status() }

    /** Sends one request and reads the state after it. */
    fun request(context: Context, request: String): Answer {
        val ctl = KernelCtl.open(context) ?: return Answer(NO_CONTROL, null)
        return ctl.use { Answer(it.send(request), it.status()) }
    }

    /**
     * After a restart, on a kernel without root: sets the chosen plan again
     * (the kernel does not keep it). Ultra is not set again: it is meant for
     * short bursts, so a restart ends it.
     * On a kernel with root the companion module keeps the plan itself.
     */
    fun restore(context: Context) {
        Saved.setUltra(context, false)
        val plan = Saved.plan(context) ?: return
        val status = read(context) ?: return
        if (!status.allowed || status.rootKernel || status.agent) return
        if (plan == status.base || plan !in status.plans || plan == Plans.ULTRA) return
        request(context, "plan $plan")
    }
}
