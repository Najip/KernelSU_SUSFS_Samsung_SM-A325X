package io.github.najip.a325x.companion

/** The restarts of the power menu, in the order they are shown. */
object Reboots {
    data class Target(val id: String, val title: Int, val icon: Int)

    val list = listOf(
        Target("system", R.string.reboot_system, R.drawable.ic_restart),
        Target("soft", R.string.reboot_soft, R.drawable.ic_soft),
        Target("ui", R.string.reboot_ui, R.drawable.ic_ui),
        Target("recovery", R.string.reboot_recovery, R.drawable.ic_recovery),
        Target("download", R.string.reboot_download, R.drawable.ic_download),
        Target("fastboot", R.string.reboot_fastboot, R.drawable.ic_fastboot),
        Target("safe", R.string.reboot_safe, R.drawable.ic_safe),
        Target("off", R.string.reboot_off, R.drawable.ic_power),
    )
}
