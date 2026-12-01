package dev.couchjet.android

import android.view.KeyEvent
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PadStateTest {
    private var sent = 0
    private val pad = PadState { sent++ }

    @Test
    fun `a stick pushed right and up on screen reads positive x and positive y`() {
        // 100 px of travel; the thumb is fully right and fully up (screen y is negative upward).
        pad.hold(1, left = stickValue(100f, 0f, travel = 100f))
        assertEquals(32767, pad.toController().leftX.toInt())
        assertEquals(0, pad.toController().leftY.toInt())

        pad.hold(1, left = stickValue(0f, -100f, travel = 100f))
        assertEquals(0, pad.toController().leftX.toInt())
        assertEquals(32767, pad.toController().leftY.toInt())

        pad.hold(1, right = stickValue(-100f, 100f, travel = 100f))
        val c = pad.toController()
        assertTrue(c.rightX < 0)
        assertTrue(c.rightY < 0)
        assertEquals("the left stick went back when its finger took the right one", 0, c.leftX.toInt())
    }

    @Test
    fun `a thumb past full travel stays at full deflection`() {
        val far = stickValue(350f, 0f, travel = 100f)
        assertEquals(1f, far.x, 1e-6f)
        val diagonal = stickValue(300f, 300f, travel = 100f)
        assertEquals(1f, Math.hypot(diagonal.x.toDouble(), diagonal.y.toDouble()).toFloat(), 1e-5f)

        pad.hold(1, left = far)
        assertEquals(32767, pad.toController().leftX.toInt())
        // A value outside -1..1 can never wrap round to the other side.
        pad.hold(1, left = StickValue(-7f, 7f))
        assertEquals(-32767, pad.toController().leftX.toInt())
        assertEquals(-32767, pad.toController().leftY.toInt())
    }

    @Test
    fun `the dead zone reads as centred and the stick starts from zero at its edge`() {
        assertEquals(StickValue.Centre, stickValue(5f, -5f, travel = 100f))
        assertEquals(StickValue.Centre, stickValue(0f, 0f, travel = 100f))
        assertEquals(StickValue.Centre, stickValue(10f, 0f, travel = 0f))

        // Just past the 8 % dead zone the output is close to 0, not 0.08.
        assertTrue(stickValue(8.5f, 0f, travel = 100f).x in 0.001f..0.01f)
        // (0.54 - 0.08) / (1 - 0.08) = 0.5
        assertEquals(0.5f, stickValue(54f, 0f, travel = 100f).x, 1e-5f)
        assertEquals(-0.5f, stickValue(0f, -54f, travel = 100f).y, 1e-5f)

        pad.hold(1, left = stickValue(5f, 5f, travel = 100f))
        assertFalse("a thumb resting in the dead zone holds nothing", pad.active)
    }

    @Test
    fun `triggers send 0 to 255`() {
        assertEquals(0, pad.toController().l2.toInt())
        pad.hold(1, l2 = 255)
        pad.hold(2, r2 = 128)
        assertEquals(255, pad.toController().l2.toInt())
        assertEquals(128, pad.toController().r2.toInt())

        pad.hold(2, r2 = 999)
        assertEquals(255, pad.toController().r2.toInt())
        pad.hold(2, r2 = -4)
        assertEquals(0, pad.toController().r2.toInt())

        pad.release(1)
        assertEquals(0, pad.toController().l2.toInt())
    }

    @Test
    fun `buttons have the engine's bits`() {
        val bits = listOf(
            Btn.CROSS, Btn.CIRCLE, Btn.SQUARE, Btn.TRIANGLE, Btn.LEFT, Btn.RIGHT, Btn.UP, Btn.DOWN,
            Btn.L1, Btn.R1, Btn.L3, Btn.R3, Btn.OPTIONS, Btn.CREATE, Btn.TOUCHPAD, Btn.PS,
        )
        bits.forEachIndexed { i, bit -> assertEquals(1u shl i, bit) }

        pad.hold(1, Btn.CROSS)
        pad.hold(2, Btn.L3, left = stickValue(100f, 0f, travel = 100f))
        assertEquals(Btn.CROSS or Btn.L3, pad.toController().buttons)
    }

    @Test
    fun `a finger that goes away takes only its own buttons with it`() {
        pad.hold(1, Btn.CROSS)
        pad.hold(2, Btn.R1, r2 = 255)
        pad.hold(3, left = stickValue(0f, 100f, travel = 100f))

        // The system cancels finger 2: the control calls release, as for a lift.
        pad.release(2)
        var c = pad.toController()
        assertEquals(Btn.CROSS, c.buttons)
        assertEquals(0, c.r2.toInt())
        assertEquals(-32767, c.leftY.toInt())

        pad.release(3)
        c = pad.toController()
        assertEquals(0, c.leftX.toInt())
        assertEquals(0, c.leftY.toInt())
        assertTrue(pad.active)

        pad.release(1)
        assertFalse(pad.active)
        assertEquals(0u, pad.toController().buttons)
    }

    @Test
    fun `a D-pad finger that slides replaces its direction`() {
        pad.hold(1, Btn.UP)
        pad.hold(1, Btn.UP or Btn.RIGHT)
        pad.hold(1, Btn.RIGHT)
        assertEquals(Btn.RIGHT, pad.toController().buttons)
    }

    @Test
    fun `reset lets go of everything and tells the controls to start over`() {
        pad.hold(1, Btn.TRIANGLE, l2 = 255)
        pad.hold(2, right = stickValue(100f, 100f, travel = 100f))
        val epoch = pad.epoch
        val before = sent

        pad.reset()

        assertFalse(pad.active)
        val c = pad.toController()
        assertEquals(0u, c.buttons)
        assertEquals(0, c.l2.toInt())
        assertEquals(0, c.rightX.toInt())
        assertEquals(0, c.rightY.toInt())
        assertEquals("the owner is told once, so the release is sent", before + 1, sent)
        assertEquals(epoch + 1, pad.epoch)

        // A finger released after the reset (its control noticing late) changes nothing.
        pad.release(1)
        assertEquals(before + 1, sent)
    }

    @Test
    fun `the owner hears of real changes only`() {
        pad.hold(1, Btn.SQUARE)
        pad.hold(1, Btn.SQUARE)
        assertEquals(1, sent)
        pad.release(9)
        assertEquals(1, sent)
        pad.reset()
        pad.reset()
        assertEquals(2, sent)
    }

    @Test
    fun `the D-pad gives a straight direction 60 degrees and a diagonal 30`() {
        assertEquals(0u, dpadButtons(3f, 3f, dead = 10f))
        assertEquals(Btn.RIGHT, dpadButtons(50f, 0f, dead = 10f))
        assertEquals(Btn.DOWN, dpadButtons(0f, 50f, dead = 10f))
        assertEquals(Btn.LEFT, dpadButtons(-50f, 0f, dead = 10f))
        assertEquals(Btn.UP, dpadButtons(0f, -50f, dead = 10f))
        assertEquals(Btn.UP or Btn.RIGHT, dpadButtons(50f, -50f, dead = 10f))
        assertEquals(Btn.DOWN or Btn.LEFT, dpadButtons(-50f, 50f, dead = 10f))
        assertEquals(Btn.LEFT or Btn.UP, dpadButtons(-50f, -50f, dead = 10f))
        // 25 degrees off "up" is still up; 35 degrees off is up and right.
        assertEquals(Btn.UP, dpadButtons(42f, -91f, dead = 10f))
        assertEquals(Btn.UP or Btn.RIGHT, dpadButtons(57f, -82f, dead = 10f))
    }

    @Test
    fun `controller and touch hold together and each lets go of its own`() {
        val controller = controllerKey(3)
        pad.hold(controller, Btn.CROSS, r2 = 200, left = StickValue(1f, 0f))
        pad.hold(1, Btn.L1, right = stickValue(0f, -100f, travel = 100f))
        var c = pad.toController()
        assertEquals(Btn.CROSS or Btn.L1, c.buttons)
        assertEquals(200, c.r2.toInt())
        assertEquals(32767, c.leftX.toInt())
        assertEquals(32767, c.rightY.toInt())

        // The touch controls hide: the fingers let go, the controller keeps its buttons.
        pad.releaseTouches()
        c = pad.toController()
        assertEquals(Btn.CROSS, c.buttons)
        assertEquals(0, c.rightY.toInt())
        assertTrue(pad.isHeld(controller))

        pad.hold(2, Btn.TRIANGLE)
        pad.release(controller)
        assertEquals(Btn.TRIANGLE, pad.toController().buttons)
        assertEquals(0, pad.toController().r2.toInt())
    }

    @Test
    fun `controller keys never meet a touch pointer id`() {
        assertTrue(listOf(-1, 0, 1, Int.MAX_VALUE, Int.MIN_VALUE).all { controllerKey(it) < 0 })
        assertTrue(controllerKey(-1) != controllerKey(0))
    }

    @Test
    fun `a controller that disconnects releases everything it held`() {
        val gamepads = Gamepads(pad) { true }
        gamepads.key(7, KeyEvent.KEYCODE_BUTTON_A, down = true)
        gamepads.key(7, KeyEvent.KEYCODE_DPAD_UP, down = true)
        gamepads.motion(7, GamepadAxes(leftX = 0.5f, r2 = 1f, hatX = 1f))
        pad.hold(1, Btn.SQUARE)
        assertEquals(Btn.CROSS or Btn.UP or Btn.RIGHT or Btn.SQUARE, pad.toController().buttons)

        gamepads.remove(7)
        val c = pad.toController()
        assertEquals(Btn.SQUARE, c.buttons)
        assertEquals(0, c.leftX.toInt())
        assertEquals(0, c.r2.toInt())
        pad.release(1)
        assertFalse(pad.active)
    }
}
