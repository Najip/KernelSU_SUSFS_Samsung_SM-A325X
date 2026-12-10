package io.github.najip.a325x.companion

/** The power plans as the app shows them. The numbers live in the kernel. */
object Plans {
    const val ULTRA = "ultra"

    data class Plan(val id: String, val title: Int, val text: Int, val icon: Int)

    /** The plans of the list ("ultra" has its own switch). */
    val list = listOf(
        Plan("default", R.string.plan_default, R.string.plan_default_text, R.drawable.ic_plan_default),
        Plan("battery", R.string.plan_battery, R.string.plan_battery_text, R.drawable.ic_plan_battery),
        Plan("balanced", R.string.plan_balanced, R.string.plan_balanced_text, R.drawable.ic_plan_balanced),
        Plan("performance", R.string.plan_performance, R.string.plan_performance_text, R.drawable.ic_plan_performance),
    )

    /** The name of a plan for the screen, also for the module's own plans. */
    fun title(id: String): Int = when (id) {
        "default" -> R.string.plan_default
        "battery" -> R.string.plan_battery
        "balanced" -> R.string.plan_balanced
        "performance" -> R.string.plan_performance
        ULTRA -> R.string.plan_ultra
        "custom" -> R.string.plan_custom
        else -> R.string.plan_unknown
    }
}
