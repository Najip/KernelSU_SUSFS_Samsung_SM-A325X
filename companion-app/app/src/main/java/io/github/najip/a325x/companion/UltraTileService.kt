package io.github.najip.a325x.companion

import android.os.Handler
import android.os.Looper
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import java.util.concurrent.Executors

/**
 * The "Ultra performance" tile of the quick settings panel. A tap asks the
 * kernel for "ultra 1" or "ultra 0". It works the same with and without
 * root: on a root kernel the companion module carries the request out.
 */
class UltraTileService : TileService() {
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    override fun onStartListening() {
        worker.execute { show(Kernel.read(this)) }
    }

    override fun onClick() {
        val turnOn = qsTile?.state != Tile.STATE_ACTIVE
        worker.execute {
            val answer = Kernel.request(this, if (turnOn) "ultra 1" else "ultra 0")
            if (answer.errno == 0) Saved.setUltra(this, turnOn)
            var status = answer.status
            if (answer.errno == 0 && status?.agent == true) {
                // The root module carries it out: give it a moment, then look.
                Thread.sleep(MODULE_WAIT_MS)
                status = Kernel.read(this)
            }
            show(status)
        }
    }

    override fun onDestroy() {
        worker.shutdown()
        super.onDestroy()
    }

    private fun show(status: KernelStatus?) {
        main.post {
            val tile = qsTile ?: return@post
            when {
                status == null || !status.allowed -> {
                    tile.state = Tile.STATE_UNAVAILABLE
                    tile.subtitle = getString(R.string.tile_no_kernel)
                }
                status.ultra || status.plan == Plans.ULTRA -> {
                    tile.state = Tile.STATE_ACTIVE
                    tile.subtitle = getString(R.string.tile_on)
                }
                else -> {
                    tile.state = Tile.STATE_INACTIVE
                    tile.subtitle = getString(Plans.title(status.plan))
                }
            }
            tile.updateTile()
        }
    }

    private companion object {
        const val MODULE_WAIT_MS = 800L
    }
}
