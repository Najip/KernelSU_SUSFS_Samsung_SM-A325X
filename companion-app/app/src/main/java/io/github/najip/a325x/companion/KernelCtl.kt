package io.github.najip.a325x.companion

import android.content.Context
import android.os.ParcelFileDescriptor
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import java.io.File
import java.io.IOException

/**
 * The kernel's control file, /proc/self/a325x_ctl.
 *
 * This is the only way the app talks to the kernel, and it needs no root:
 * every Android app may read and write the files of its own /proc folder.
 * The kernel answers only the companion app. To show that it is that app,
 * the app opens its own data folder and gives the kernel the number of that
 * open file ("auth <number>"); the kernel checks that the folder is the
 * data folder of this package and belongs to the caller.
 *
 * Requests are single words from a fixed list ("plan balanced", "ultra 1",
 * "reboot recovery"). The kernel side is
 * patches/kernel/0006-a325x-app-control.patch in the build repo.
 */
class KernelCtl private constructor(private val file: ParcelFileDescriptor) : AutoCloseable {

    /** Sends one request. 0 = the kernel took it, else the error number. */
    fun send(request: String): Int {
        val bytes = request.toByteArray(Charsets.US_ASCII)
        return try {
            Os.write(file.fileDescriptor, bytes, 0, bytes.size)
            0
        } catch (e: ErrnoException) {
            e.errno
        } catch (e: IOException) {
            OsConstants.EIO
        }
    }

    /** Reads what the kernel says now, or null when it cannot be read. */
    fun status(): KernelStatus? {
        val buffer = ByteArray(2048)
        return try {
            val count = Os.pread(file.fileDescriptor, buffer, 0, buffer.size, 0L)
            if (count <= 0) null else KernelStatus.parse(String(buffer, 0, count, Charsets.US_ASCII))
        } catch (e: ErrnoException) {
            null
        } catch (e: IOException) {
            null
        }
    }

    override fun close() {
        try {
            file.close()
        } catch (e: IOException) {
            // Nothing to do: the file is gone either way.
        }
    }

    /** Shows the kernel that this is the companion app (see the class text). */
    private fun prove(context: Context) {
        // The device-protected folder first: it can be opened before the
        // phone is unlocked for the first time after a restart.
        val folders = listOf(context.createDeviceProtectedStorageContext().dataDir, context.dataDir)
        for (folder in folders) {
            try {
                ParcelFileDescriptor.open(folder, ParcelFileDescriptor.MODE_READ_ONLY).use { dir ->
                    if (send("auth ${dir.fd}") == 0) return
                }
            } catch (e: IOException) {
                // Try the next folder.
            } catch (e: SecurityException) {
                // Try the next folder.
            }
        }
    }

    companion object {
        const val PATH = "/proc/self/a325x_ctl"

        /** Does this kernel have the control file at all? */
        fun present(): Boolean = File(PATH).exists()

        /** Opens the control file. Null when this kernel does not have it. */
        fun open(context: Context): KernelCtl? {
            val file = try {
                ParcelFileDescriptor.open(File(PATH), ParcelFileDescriptor.MODE_READ_WRITE)
            } catch (e: IOException) {
                return null
            } catch (e: SecurityException) {
                return null
            }
            val ctl = KernelCtl(file)
            ctl.prove(context)
            return ctl
        }
    }
}
