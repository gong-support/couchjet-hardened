package dev.couchjet.android

import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.InputMode
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalInputModeManager
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/** One hue in three strengths: the order says which stage is which, left to right. */
private val StageInk = listOf(Color.White, Color.White.copy(alpha = 0.6f), Color.White.copy(alpha = 0.32f))

private val Figure = Type.screen.copy(fontSize = 30.sp, lineHeight = 34.sp, letterSpacing = 0.sp, fontFeatureSettings = "tnum")
private val Plain = Type.body.copy(fontFeatureSettings = "tnum")

/**
 * What the engine measures over the live picture, over a dimmed game, headed by the console's
 * name as on the Mac (whose readout also has the picture and controller battery, left out here). A dash stands in until the
 * first report lands. The Done button takes focus, so a controller's A or a remote's Select
 * closes it; a tap outside closes it too, and Back is handled by the activity.
 */
@Composable
fun StreamReadout(title: String, stats: StreamStats, controller: String?, byKeys: Boolean, onClose: () -> Unit) {
    val readout = remember(stats, controller) { Readout(stats, controller = controller) }
    val focus = remember { FocusRequester() }
    val inputMode = LocalInputModeManager.current
    LaunchedEffect(Unit) {
        // Opened from a pad or remote: key mode, so Done is focused and shows its ring even if the last input was a touch.
        if (byKeys) inputMode.requestInputMode(InputMode.Keyboard)
        focus.requestFocus()
    }

    Box(
        Modifier
            .fillMaxSize()
            .background(Color.Black.copy(alpha = 0.5f))
            // Takes every touch, so nothing reaches the on-screen controls under it.
            .pointerInput(Unit) { detectTapGestures { onClose() } }
            .windowInsetsPadding(Layout.safe)
            .padding(16.dp),
        contentAlignment = Alignment.Center,
    ) {
        Column(
            Modifier
                .widthIn(max = 640.dp)
                .fillMaxWidth()
                .background(Tone.raised.copy(alpha = 0.94f), RoundedCornerShape(24.dp))
                .pointerInput(Unit) { detectTapGestures { } }
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 24.dp, vertical = 20.dp),
        ) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text(
                    title,
                    style = Type.headline,
                    color = Tone.secondary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f).padding(end = 12.dp),
                )
                GlassButton("Done", onClose, Modifier.focusRequester(focus))
            }
            Row(Modifier.fillMaxWidth().padding(top = 4.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                readout.headlines.forEach { h ->
                    Column(
                        Modifier.weight(1f).semantics(mergeDescendants = true) { contentDescription = "${h.label} ${h.value} ${h.unit}" },
                    ) {
                        Text(h.label, style = Type.body, color = Tone.secondary)
                        Row(verticalAlignment = Alignment.Bottom) {
                            Text(h.value, style = Figure, color = Tone.primary)
                            Text(h.unit, style = Plain, color = Tone.secondary, modifier = Modifier.padding(start = 5.dp, bottom = 4.dp))
                        }
                    }
                }
            }
            Row(Modifier.fillMaxWidth().padding(top = 20.dp), horizontalArrangement = Arrangement.spacedBy(28.dp)) {
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Text("Time spent on each frame", style = Type.body, color = Tone.secondary)
                    TimeBar(readout.shares)
                    readout.stages.forEachIndexed { i, stage ->
                        Row(
                            Modifier.fillMaxWidth().semantics(mergeDescendants = true) {},
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Box(Modifier.size(8.dp).background(StageInk[i], CircleShape))
                            Text(stage.name, style = Plain, color = Tone.secondary, modifier = Modifier.padding(start = 8.dp).weight(1f))
                            Text(stage.text, style = Plain, color = Tone.primary)
                        }
                    }
                }
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    readout.rows.forEach { (name, value) ->
                        Row(Modifier.fillMaxWidth().semantics(mergeDescendants = true) {}) {
                            Text(name, style = Plain, color = Tone.secondary, modifier = Modifier.weight(1f))
                            Text(value, style = Plain, color = Tone.primary)
                        }
                    }
                }
            }
        }
    }
}

/** The three stages compared in one bar; empty track until measured. */
@Composable
private fun TimeBar(shares: List<Float>) {
    Row(
        Modifier
            .fillMaxWidth()
            .height(6.dp)
            // One capsule, clipped: the segments inside are square-ended, as on the Mac.
            .clip(CircleShape)
            .background(Color.White.copy(alpha = 0.12f)),
        horizontalArrangement = Arrangement.spacedBy(2.dp),
    ) {
        shares.forEachIndexed { i, share ->
            Box(Modifier.weight(share.coerceAtLeast(0.001f)).height(6.dp).background(StageInk[i]))
        }
    }
}
