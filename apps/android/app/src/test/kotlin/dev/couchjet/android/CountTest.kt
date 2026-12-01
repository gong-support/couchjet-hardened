package dev.couchjet.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class CountTest {
    private val today = "2026-11-29"

    @Test
    fun `first launch owes install then active`() {
        assertEquals(listOf("install", "active"), InstallCount.events(InstallCount.State(true, false, null), today))
    }

    @Test
    fun `one active per UTC day`() {
        assertTrue(InstallCount.events(InstallCount.State(true, true, today), today).isEmpty())
        assertEquals(listOf("active"), InstallCount.events(InstallCount.State(true, true, "2026-11-28"), today))
    }

    @Test
    fun `an install the server refused is owed again`() {
        assertEquals(listOf("install"), InstallCount.events(InstallCount.State(true, false, today), today))
    }

    @Test
    fun `nothing when switched off`() {
        assertTrue(InstallCount.events(InstallCount.State(false, false, null), today).isEmpty())
    }

    @Test
    fun `the day is UTC`() {
        assertEquals("1970-01-01", InstallCount.day(86_399_000))
        assertEquals("1970-01-02", InstallCount.day(86_400_000))
    }

    @Test
    fun `only https endpoints count`() {
        assertNull(InstallCount.endpoint(""))
        assertNull(InstallCount.endpoint("  "))
        assertNull(InstallCount.endpoint("http://count.example/v1"))
        assertNull(InstallCount.endpoint("https://"))
        assertEquals("https://count.example/v1", InstallCount.endpoint("https://count.example/v1"))
    }

    @Test
    fun `the body has exactly three fields`() {
        assertEquals(
            """{"event":"active","platform":"androidtv","version":"0.1"}""",
            InstallCount.body("active", "androidtv", "0.1"),
        )
        assertNull(InstallCount.body("active", "android", "0 1\""))
    }

    @Test
    fun `run marks only what the server accepted`() {
        val prefs = MemoryPrefs()
        val sent = mutableListOf<String>()
        // The server refuses the install and accepts the active.
        InstallCount.run(prefs, "https://count.example/v1", "android", "0.1", 0) { _, body ->
            sent += body
            "install" !in body
        }
        assertEquals(2, sent.size)
        assertEquals(false, prefs.getBoolean("count.installSent", false))
        assertEquals("1970-01-01", prefs.getString("count.lastActiveDay", null))
        // Same day, next launch: only the install is retried.
        sent.clear()
        InstallCount.run(prefs, "https://count.example/v1", "android", "0.1", 1000) { _, body -> sent += body; true }
        assertEquals(listOf("""{"event":"install","platform":"android","version":"0.1"}"""), sent)
        assertEquals(true, prefs.getBoolean("count.installSent", false))
    }

    @Test
    fun `run sends nothing without a URL or with the switch off`() {
        val prefs = MemoryPrefs()
        var calls = 0
        InstallCount.run(prefs, "", "android", "0.1", 0) { _, _ -> calls++; true }
        prefs.edit().putBoolean("privacy.countInstall", false).apply()
        InstallCount.run(prefs, "https://count.example/v1", "android", "0.1", 0) { _, _ -> calls++; true }
        assertEquals(0, calls)
    }
}
