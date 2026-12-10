package io.github.najip.a325x.companion

import java.net.URLEncoder

/**
 * "Report an issue": a link that opens the bug report form of the kernel's
 * GitHub repo with the first fields filled in. Nothing is sent by the app
 * itself; the browser opens and the user sees everything before posting.
 */
object IssueReport {
    const val REPO = "https://github.com/Najip/KernelSU_SUSFS_Samsung_SM-A325X"

    fun url(kernel: String, rom: String, root: String, app: String, settings: String): String {
        val fields = listOf(
            "template" to "bug_report.yml",
            "kernel" to kernel,
            "rom" to rom,
            "root" to root,
            "companion" to app,
            "settings" to settings,
        )
        return "$REPO/issues/new?" + fields.joinToString("&") { (key, value) -> "$key=${encode(value)}" }
    }

    private fun encode(text: String): String =
        URLEncoder.encode(text, "UTF-8").replace("+", "%20")
}
