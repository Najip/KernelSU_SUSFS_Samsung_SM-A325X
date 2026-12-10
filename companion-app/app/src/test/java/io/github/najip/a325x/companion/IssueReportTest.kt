package io.github.najip.a325x.companion

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class IssueReportTest {

    @Test
    fun fieldsAreFilledIn() {
        val url = IssueReport.url(
            kernel = "4.14.357 Aigis - DEATH-forkby-gh.Najip",
            rom = "LumiROM 9 (Android 16, model SM-A325F)",
            root = "no-root kernel",
            app = "companion app v0.1.0",
            settings = "plan=balanced ultra=0",
        )
        assertTrue(url.startsWith("https://github.com/Najip/KernelSU_SUSFS_Samsung_SM-A325X/issues/new?template=bug_report.yml&"))
        assertTrue(url.contains("&kernel=4.14.357%20Aigis%20-%20DEATH-forkby-gh.Najip&"))
        assertTrue(url.contains("&root=no-root%20kernel&"))
        assertTrue(url.endsWith("&settings=plan%3Dbalanced%20ultra%3D0"))
        // Spaces are %20 (a plus sign would be shown as a plus in the form).
        assertFalse(url.contains("+"))
        assertFalse(url.contains(" "))
    }

    @Test
    fun specialCharactersStayInsideTheirField() {
        val url = IssueReport.url("a&b=c", "100% #1?", "", "", "")
        assertTrue(url.contains("&kernel=a%26b%3Dc&"))
        assertTrue(url.contains("&rom=100%25%20%231%3F&"))
        // Six fields, so five separators after the question mark.
        assertEquals(5, url.substringAfter('?').count { it == '&' })
    }
}
