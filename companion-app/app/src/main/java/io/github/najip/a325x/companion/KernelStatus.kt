package io.github.najip.a325x.companion

/**
 * What the kernel's control file says when it is read: lines of key=value.
 * The format is described in Documentation/a325x-ctl.txt of the kernel patch
 * (patches/kernel/0006-a325x-app-control.patch in the build repo).
 */
data class KernelStatus(
    /** Version of the control file's format. */
    val version: Int,
    /** The kernel has a root manager built in (KernelSU). */
    val rootKernel: Boolean,
    /** The kernel accepted this app: requests are allowed. */
    val allowed: Boolean,
    /** The root companion module is attached and carries out the requests. */
    val agent: Boolean,
    /** The plan that is active now. */
    val plan: String,
    /** The plan that was chosen (ultra is on top of it). */
    val base: String,
    val ultra: Boolean,
    /** Plan names the kernel knows. */
    val plans: List<String>,
    /** Restarts that can be asked for right now. */
    val reboots: List<String>,
    /** CPU temperature in thousandths of a degree C, -1 = not known. */
    val cpuTempMilli: Int,
    /** GPU speed in kHz, -1 = not known. */
    val gpuKhz: Int,
) {
    companion object {
        fun parse(text: String): KernelStatus {
            val values = HashMap<String, String>()
            for (line in text.lineSequence()) {
                val split = line.indexOf('=')
                if (split > 0) values[line.substring(0, split).trim()] = line.substring(split + 1).trim()
            }
            fun number(key: String, fallback: Int) = values[key]?.toIntOrNull() ?: fallback
            fun words(key: String) = values[key]?.split(' ')?.filter { it.isNotEmpty() } ?: emptyList()
            val plan = values["plan"] ?: ""
            return KernelStatus(
                version = number("version", 0),
                rootKernel = number("root", 0) == 1,
                allowed = number("allowed", 0) == 1,
                agent = number("agent", 0) == 1,
                plan = plan,
                base = values["base"] ?: plan,
                ultra = number("ultra", 0) == 1,
                plans = words("plans"),
                reboots = words("reboot"),
                cpuTempMilli = number("cpu_temp", -1),
                gpuKhz = number("gpu_khz", -1),
            )
        }
    }
}
