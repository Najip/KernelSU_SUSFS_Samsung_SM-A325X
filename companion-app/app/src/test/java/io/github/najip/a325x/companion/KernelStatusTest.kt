package io.github.najip.a325x.companion

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The texts are what the kernel prints (Documentation/a325x-ctl.txt). */
class KernelStatusTest {

    @Test
    fun kernelWithoutRoot() {
        val status = KernelStatus.parse(
            "version=1\nroot=0\nallowed=1\nagent=0\nplan=ultra\nbase=balanced\nultra=1\n" +
                "limits=-1 -1 1100000 1443000 0 875000 50\nreboot=system recovery download off\n" +
                "plans=default battery balanced performance ultra\ncpu_temp=41250\ngpu_khz=663000\n"
        )
        assertEquals(1, status.version)
        assertFalse(status.rootKernel)
        assertTrue(status.allowed)
        assertFalse(status.agent)
        assertEquals("ultra", status.plan)
        assertEquals("balanced", status.base)
        assertTrue(status.ultra)
        assertEquals(listOf("system", "recovery", "download", "off"), status.reboots)
        assertEquals(listOf("default", "battery", "balanced", "performance", "ultra"), status.plans)
        assertEquals(41250, status.cpuTempMilli)
        assertEquals(663000, status.gpuKhz)
    }

    @Test
    fun rootKernelWithModule() {
        val status = KernelStatus.parse(
            "version=1\nroot=1\nallowed=1\nagent=1\nplan=custom\nultra=0\nreq=3 ultra 1\n" +
                "reboot=system recovery download fastboot safe soft ui off\n" +
                "plans=default battery balanced performance ultra\ncpu_temp=-1\ngpu_khz=0\n"
        )
        assertTrue(status.rootKernel)
        assertTrue(status.agent)
        assertEquals("custom", status.plan)
        // The module's state has no "base" line: the plan stands in for it.
        assertEquals("custom", status.base)
        assertFalse(status.ultra)
        assertTrue("soft" in status.reboots)
        assertEquals(-1, status.cpuTempMilli)
    }

    @Test
    fun notAccepted() {
        val status = KernelStatus.parse("version=1\nroot=0\nallowed=0\n")
        assertFalse(status.allowed)
        assertEquals("", status.plan)
        assertTrue(status.plans.isEmpty())
        assertTrue(status.reboots.isEmpty())
        assertEquals(-1, status.cpuTempMilli)
    }

    @Test
    fun brokenText() {
        val status = KernelStatus.parse("hello\n=x\nversion=abc\nallowed=1 \n plan = battery\n\n")
        assertEquals(0, status.version)
        assertTrue(status.allowed)
        assertEquals("battery", status.plan)
    }
}
