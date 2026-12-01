package dev.couchjet.android

/**
 * Create and Options of one controller, between the fingers and the console. Pure: no Android
 * types and no clock of its own, so times are milliseconds on any steady clock the caller picks.
 *
 * Both buttons down at once for [HOLD_MS] opens the stream stats, and that chord must never reach
 * the console (Create held takes a screenshot there). So every press waits [WAIT_MS] first:
 * - The other button goes down inside the wait: a chord. Neither button is sent until it is let go.
 *   [tick] says so once when the chord has been held for [HOLD_MS]; letting go earlier sends nothing.
 * - The wait runs out: the press is sent and stays down while the finger holds it.
 * - Let go inside the wait: a tap, sent as a press of [TAP_MS], so a quick tap is never dropped.
 *   A release lasts at least [TAP_MS] too, so two quick taps reach the console as two presses.
 *
 * A down for a button that is already down (a key repeat) changes nothing; an up for a button
 * that isn't down is ignored. To start over (the pad was reset), make a new one.
 *
 * Accepted trade-offs: a held Create or Options reaches the console [WAIT_MS] late, and Create and
 * Options pressed within [WAIT_MS] of each other never reach it, so an in-game Select+Start combo
 * is lost (rare on PS5).
 */
class MenuButtons {
    private class Key(val bit: UInt) {
        /** Down and waiting to see whether it is a chord, since this time. */
        var downAt: Long? = null
        /** Down and past the wait: sent for as long as it stays down. */
        var held = false
        /** Down as part of the chord: never sent. */
        var muted = false
        /** Quick taps still to be sent, one after another. */
        var taps = 0
        /** What the console sees. */
        var sent = false
        /** The press being sent is a tap, so it ends by itself. */
        var tap = false
        /** When [sent] last changed; null before the first press. */
        var since: Long? = null

        val down get() = downAt != null || held || muted
    }

    private val create = Key(Btn.CREATE)
    private val options = Key(Btn.OPTIONS)

    /** Both buttons in the chord since this time; null when there's no chord or it already opened the stats. */
    private var chordSince: Long? = null

    /** The console's Create and Options bits. */
    val buttons: UInt
        get() = (if (create.sent) create.bit else 0u) or (if (options.sent) options.bit else 0u)

    /** [bit] (Create or Options) went down at [now]. */
    fun down(bit: UInt, now: Long) {
        val k = key(bit)
        if (k.down) return
        val other = if (k === create) options else create
        if (other.downAt != null || other.muted) {
            other.downAt = null
            other.muted = true
            k.muted = true
            chordSince = now
        } else {
            k.downAt = now
        }
        settle(now)
    }

    /** [bit] (Create or Options) came up at [now]. */
    fun up(bit: UInt, now: Long) {
        val k = key(bit)
        when {
            k.muted -> {
                k.muted = false
                chordSince = null
            }
            k.downAt != null -> {
                k.downAt = null
                k.taps++
            }
            k.held -> {
                // Still queued behind a tap: send it as one rather than drop it.
                if (!k.sent || k.tap) k.taps++
                else if (now - k.since!! < TAP_MS) k.tap = true // just went out: let it last TAP_MS
                k.held = false
            }
        }
        settle(now)
    }

    /** Time passed: ends waits and taps. Returns true once per chord, when it has been held for [HOLD_MS]: open the stats. */
    fun tick(now: Long): Boolean {
        for (k in listOf(create, options)) {
            val at = k.downAt ?: continue
            if (now - at >= WAIT_MS) {
                k.downAt = null
                k.held = true
            }
        }
        settle(now)
        val since = chordSince ?: return false
        if (now - since < HOLD_MS) return false
        chordSince = null
        return true
    }

    private fun key(bit: UInt) = when (bit) {
        Btn.CREATE -> create
        Btn.OPTIONS -> options
        else -> throw IllegalArgumentException("not Create or Options: $bit")
    }

    /** Ends a tap that has lasted long enough or a hold that was let go, then starts the next press, if any. */
    private fun settle(now: Long) {
        for (k in listOf(create, options)) {
            val since = k.since
            if (k.sent && (if (k.tap) now - since!! >= TAP_MS else !k.held)) {
                k.sent = false
                k.since = now
            }
            val rested = k.since.let { it == null || now - it >= TAP_MS }
            if (!k.sent && rested && (k.taps > 0 || k.held)) {
                k.tap = k.taps > 0
                if (k.tap) k.taps--
                k.sent = true
                k.since = now
            }
        }
    }

    companion object {
        const val WAIT_MS = 150L
        const val TAP_MS = 60L
        const val HOLD_MS = 1_000L
    }
}
