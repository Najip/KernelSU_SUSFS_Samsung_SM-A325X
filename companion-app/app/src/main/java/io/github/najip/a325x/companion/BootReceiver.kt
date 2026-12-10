package io.github.najip.a325x.companion

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/** After a restart: sets the chosen plan again (see Kernel.restore). */
class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            Intent.ACTION_LOCKED_BOOT_COMPLETED, Intent.ACTION_BOOT_COMPLETED -> Unit
            else -> return
        }
        val pending = goAsync()
        Thread {
            try {
                Kernel.restore(context.applicationContext)
            } finally {
                pending.finish()
            }
        }.start()
    }
}
