package io.github.najip.a325x.companion

import android.content.res.ColorStateList
import android.view.LayoutInflater
import android.view.View
import android.widget.Button
import android.widget.ImageButton
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.RadioButton
import android.widget.Switch
import android.widget.TextView

/**
 * The screen itself: fills the views of activity_main.xml from the kernel's
 * state. It knows nothing about the kernel file or threads (MainActivity
 * does that), so it can also be drawn in a test.
 *
 * What is shown depends on the kernel:
 *  - no-root kernel: the plan list can be used; the kernel sets the plan.
 *  - root kernel with the companion module attached: the plan list can be
 *    used too; the module carries the plan out and says which one is in
 *    use, so the app and the module always show the same plan.
 *  - root kernel without the module attached: the plan list is greyed out;
 *    the ultra switch and the power menu still work.
 *  - a kernel without the control, or one that did not accept the app:
 *    one card that says so, and "Report an issue".
 */
class MainScreen(
    private val root: View,
    inflater: LayoutInflater,
    kernelVersion: String,
    appVersion: String,
    private val actions: Actions,
) {
    /** What the user can do on the screen. */
    interface Actions {
        fun choosePlan(id: String)
        fun setUltra(on: Boolean)
        fun openPowerMenu(anchor: View)
        fun report()
    }

    private val context = root.context
    private val planRows = LinkedHashMap<String, View>()

    /** True while the code moves the switch, so that is not taken for a tap. */
    private var movingSwitch = false

    init {
        text(R.id.headerKernel).text = kernelVersion
        text(R.id.aboutText).text = context.getString(R.string.about_text, appVersion)
        root.findViewById<ImageButton>(R.id.powerButton).setOnClickListener { actions.openPowerMenu(it) }
        root.findViewById<Button>(R.id.reportButton).setOnClickListener { actions.report() }
        root.findViewById<Switch>(R.id.ultraSwitch).setOnCheckedChangeListener { _, on ->
            if (!movingSwitch) actions.setUltra(on)
        }
        val list = root.findViewById<LinearLayout>(R.id.planList)
        for (plan in Plans.list) {
            val row = inflater.inflate(R.layout.row_plan, list, false)
            row.findViewById<TextView>(R.id.planTitle).setText(plan.title)
            row.findViewById<TextView>(R.id.planText).setText(plan.text)
            row.findViewById<ImageView>(R.id.planIcon).setImageResource(plan.icon)
            row.setOnClickListener { actions.choosePlan(plan.id) }
            list.addView(row)
            planRows[plan.id] = row
        }
    }

    /**
     * @param present the kernel has the control file
     * @param status what it says (null: it has none, or it cannot be read)
     */
    fun render(present: Boolean, status: KernelStatus?) {
        val usable = status != null && status.allowed

        root.findViewById<View>(R.id.cardUnsupported).visibility = if (usable) View.GONE else View.VISIBLE
        if (!usable) {
            // Either the kernel has no control file, or it has one and did
            // not accept this app.
            val refused = present && status != null
            text(R.id.unsupportedTitle).setText(if (refused) R.string.refused_title else R.string.unsupported_title)
            text(R.id.unsupportedText).setText(if (refused) R.string.refused_text else R.string.unsupported_text)
        }
        for (id in intArrayOf(R.id.cardStatus, R.id.cardUltra, R.id.cardPlans)) {
            root.findViewById<View>(id).visibility = if (usable) View.VISIBLE else View.GONE
        }
        root.findViewById<View>(R.id.powerButton).alpha = if (usable) 1f else DISABLED_ALPHA
        if (status == null || !usable) return

        text(R.id.statusRoot).setText(
            when {
                !status.rootKernel -> R.string.root_none
                status.agent -> R.string.root_module
                else -> R.string.root_no_module
            }
        )
        text(R.id.statusPlan).setText(Plans.title(status.plan))
        text(R.id.statusTemp).text =
            if (status.cpuTempMilli >= 0) context.getString(R.string.temp_value, status.cpuTempMilli / 1000)
            else context.getString(R.string.value_unknown)

        val ultra = status.ultra || status.plan == Plans.ULTRA
        val switch = root.findViewById<Switch>(R.id.ultraSwitch)
        if (switch.isChecked != ultra) {
            movingSwitch = true
            switch.isChecked = ultra
            movingSwitch = false
        }

        // On a root kernel the plan belongs to the companion module: with the
        // module attached a tap here is handed to it, and the row that is
        // marked is the plan the module says it has (none of them for its
        // Custom plan or while ultra is on). Without the module: no plans.
        val canChoose = !status.rootKernel || status.agent
        text(R.id.planNote).setText(
            when {
                !status.rootKernel -> R.string.plans_noroot_note
                status.agent -> R.string.plans_module_note
                else -> R.string.plans_root_note
            }
        )
        for ((id, row) in planRows) {
            val chosen = canChoose && status.base == id
            row.isSelected = chosen
            row.findViewById<RadioButton>(R.id.planRadio).isChecked = chosen
            // The chosen plan's icon in the accent colour, like its frame.
            row.findViewById<ImageView>(R.id.planIcon).imageTintList =
                ColorStateList.valueOf(context.getColor(if (chosen) R.color.accent else R.color.text_muted))
            row.isEnabled = canChoose
            row.isClickable = canChoose
            row.alpha = if (canChoose) 1f else DISABLED_ALPHA
        }
    }

    private fun text(id: Int): TextView = root.findViewById(id)

    private companion object {
        const val DISABLED_ALPHA = 0.45f
    }
}
