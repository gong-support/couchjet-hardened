package dev.couchjet.android

import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * Each case plays finger events against [MenuButtons], ticking every [TICK_MS] as the stream loop
 * does, and lists what the console sees: "150 +C" is Create pressed at 150 ms, "1100 stats" the
 * stats opening. An event at a time runs before that time's tick.
 */
class MenuButtonsTest {
    private sealed interface Step { val at: Long }
    private data class Down(val bit: UInt, override val at: Long) : Step
    private data class Up(val bit: UInt, override val at: Long) : Step

    private class Case(val name: String, val until: Long, val steps: List<Step>, val console: List<String>)

    private val c = Btn.CREATE
    private val o = Btn.OPTIONS

    private fun play(case: Case): List<String> {
        val m = MenuButtons()
        val seen = mutableListOf<String>()
        var last = 0u
        fun log(t: Long) {
            val now = m.buttons
            for ((bit, name) in listOf(c to "C", o to "O")) {
                if (now and bit != last and bit) seen += "$t ${if (now and bit != 0u) "+" else "-"}$name"
            }
            last = now
        }
        val steps = case.steps.sortedBy { it.at }.toMutableList()
        for (t in 0..case.until step TICK_MS) {
            while (steps.isNotEmpty() && steps.first().at <= t) {
                val s = steps.removeAt(0)
                when (s) {
                    is Down -> m.down(s.bit, s.at)
                    is Up -> m.up(s.bit, s.at)
                }
                log(s.at)
            }
            if (m.tick(t)) seen += "$t stats"
            log(t)
        }
        return seen
    }

    private val cases = listOf(
        Case("lone hold: sent after the wait, held while the finger holds", 1200,
            listOf(Down(c, 0), Up(c, 1000)), listOf("150 +C", "1000 -C")),
        Case("quick tap: a press of TAP_MS from the release", 300,
            listOf(Down(o, 0), Up(o, 40)), listOf("40 +O", "100 -O")),
        Case("double tap inside the wait: two presses with a release between", 400,
            listOf(Down(c, 0), Up(c, 40), Down(c, 80), Up(c, 120)),
            listOf("40 +C", "100 -C", "160 +C", "220 -C")),
        Case("chord, Create first: nothing sent, stats after a second", 2000,
            listOf(Down(c, 0), Down(o, 100), Up(c, 1500), Up(o, 1510)), listOf("1100 stats")),
        Case("chord, Options first", 2000,
            listOf(Down(o, 0), Down(c, 140), Up(o, 1500), Up(c, 1500)), listOf("1140 stats")),
        Case("chord let go early: nothing at all, even with one button still down", 3000,
            listOf(Down(c, 0), Down(o, 100), Up(o, 600), Up(c, 2500)), listOf()),
        Case("staggered, Create first: both sent, no stats", 3000,
            listOf(Down(c, 0), Down(o, 200), Up(c, 2000), Up(o, 2010)),
            listOf("150 +C", "350 +O", "2000 -C", "2010 -O")),
        Case("staggered, Options first", 3000,
            listOf(Down(o, 0), Down(c, 300), Up(c, 2000), Up(o, 2500)),
            listOf("150 +O", "450 +C", "2000 -C", "2500 -O")),
        Case("repeats while held change nothing", 1200,
            listOf(Down(c, 0), Down(c, 100), Down(c, 140), Down(c, 500), Up(c, 1000)), listOf("150 +C", "1000 -C")),
        Case("a repeat of a sent Create doesn't make a later Options a chord", 3000,
            listOf(Down(c, 0), Down(c, 400), Down(o, 450), Up(c, 2000), Up(o, 2000)),
            listOf("150 +C", "600 +O", "2000 -C", "2000 -O")),
        Case("a repeat while waiting doesn't restart the wait", 400,
            listOf(Down(o, 0), Down(o, 100), Up(o, 300)), listOf("150 +O", "300 -O")),
        Case("Create re-pressed while Options is held and sent goes out again", 1500,
            listOf(Down(c, 0), Down(o, 400), Up(c, 700), Down(c, 800), Up(c, 1200), Up(o, 1300)),
            listOf("150 +C", "550 +O", "700 -C", "950 +C", "1200 -C", "1300 -O")),
        Case("let go just after the wait: still a press of TAP_MS", 400,
            listOf(Down(c, 0), Up(c, 155)), listOf("150 +C", "210 -C")),
        Case("the stats open once per chord, however long it is held", 4000,
            listOf(Down(c, 0), Down(o, 10)), listOf("1010 stats")),
    )

    @Test
    fun `the console sees each case's presses and nothing else`() {
        for (case in cases) assertEquals(case.name, case.console, play(case))
    }

    private companion object {
        const val TICK_MS = 10L
    }
}
