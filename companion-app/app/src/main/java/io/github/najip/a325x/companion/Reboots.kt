package io.github.najip.a325x.companion

/** The restarts of the power menu, in the order they are shown. */
object Reboots {
    data class Target(val id: String, val title: Int)

    val list = listOf(
        Target("system", R.string.reboot_system),
        Target("soft", R.string.reboot_soft),
        Target("ui", R.string.reboot_ui),
        Target("recovery", R.string.reboot_recovery),
        Target("download", R.string.reboot_download),
        Target("fastboot", R.string.reboot_fastboot),
        Target("safe", R.string.reboot_safe),
        Target("off", R.string.reboot_off),
    )
}
