package dev.couchjet.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class UpdateSourceTest {
    private val source = UpdateSource("thevrus/couchjet")

    @Test fun feedIsTheRepoPages() =
        assertEquals("https://thevrus.github.io/couchjet/updates.json", source.feed)

    @Test fun trustsOnlyThisRepoReleaseApks() {
        assertTrue(source.trusts("https://github.com/thevrus/couchjet/releases/download/v0.2.0/Couchjet-0.2.0.apk"))
        assertFalse(source.trusts("http://github.com/thevrus/couchjet/releases/download/v0.2.0/Couchjet-0.2.0.apk"))
        assertFalse(source.trusts("https://github.com/someone/couchjet/releases/download/v0.2.0/Couchjet-0.2.0.apk"))
        assertFalse(source.trusts("https://github.com/thevrus/couchjet/releases/download/../../x/Couchjet.apk"))
        assertFalse(source.trusts("https://github.com/thevrus/couchjet/releases/download/v0.2.0/Couchjet-0.2.0.zip"))
        assertFalse(source.trusts("https://github.com/thevrus/couchjet-evil/releases/download/v1/a.apk"))
    }

    @Test fun noRepoMeansOff() {
        val off = UpdateSource("")
        assertFalse(off.enabled)
        assertFalse(off.trusts("https://github.com//releases/download/v1/a.apk"))
    }
}
