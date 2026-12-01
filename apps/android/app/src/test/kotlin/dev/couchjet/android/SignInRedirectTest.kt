package dev.couchjet.android

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class SignInRedirectTest {
    private val prefix = "https://remoteplay.dl.playstation.net/remoteplay/redirect"

    @Test fun takesTheRedirectWithItsCode() = assertTrue(isSignInRedirect("$prefix?code=abc&cid=1", prefix))

    @Test fun takesTheBareRedirectAndAFragment() {
        assertTrue(isSignInRedirect(prefix, prefix))
        assertTrue(isSignInRedirect("$prefix#code=abc", prefix))
    }

    @Test fun ignoresALongerPathWithTheSameStart() = assertFalse(isSignInRedirect("${prefix}X?code=abc", prefix))

    @Test fun ignoresSonysSignInPages() {
        assertFalse(isSignInRedirect("https://my.account.sony.com/central/signin/?client_id=x", prefix))
        assertFalse(isSignInRedirect(null, prefix))
    }

    @Test fun staysOnSonysSites() {
        assertTrue(isSonyHost("https", "my.account.sony.com"))
        assertTrue(isSonyHost("https", "playstation.com"))
        assertTrue(isSonyHost("https", "id.sonyentertainmentnetwork.com"))
    }

    @Test fun refusesOtherSites() {
        assertFalse(isSonyHost("https", "evil.com"))
        assertFalse(isSonyHost("https", "notsony.com"))
        assertFalse(isSonyHost("https", "sony.com.evil.com"))
        assertFalse(isSonyHost("http", "my.account.sony.com"))
        assertFalse(isSonyHost("https", null))
    }
}
