package dev.couchjet.android

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.input.InputMode
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalInputModeManager
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp

/**
 * Settings › Buttons, in place of Settings inside the drawer: each controller button with what it
 * sends in a game; a row opens the choices for it. Each change is saved at once and applies the
 * next time a game starts. Couchjet's own screens keep the usual buttons, so a remap can never
 * lock anyone out of here.
 */
@Composable
fun ButtonsContent(onBack: () -> Unit) {
    val context = LocalContext.current
    val settings = remember { AppSettings.of(context) }
    var map by remember { mutableStateOf(settings.buttonMap) }
    var editing by remember { mutableStateOf<PadButton?>(null) }
    /** The row last opened: the ring goes back to it when the choices close. */
    var returnTo by remember { mutableStateOf<PadButton?>(null) }
    fun commit(next: ButtonMap) {
        map = next
        settings.buttonMap = next
    }
    val rows = remember { PadButton.entries.associateWith { FocusRequester() } }
    val keys = LocalInputModeManager.current.inputMode == InputMode.Keyboard
    // Above the choices, so the list comes back where it was left.
    val listScroll = rememberScrollState()

    val button = editing
    if (button != null) {
        ChoicesPage(button, map[button], keys, onBack = { editing = null }) {
            commit(map.with(button, it))
            editing = null
        }
        return
    }

    BackHandler(onBack = onBack)
    val back = remember { FocusRequester() }
    LaunchedEffect(Unit) {
        if (keys) runCatching { (returnTo?.let(rows::getValue) ?: back).requestFocus() }
    }
    Column(Modifier.verticalScroll(listScroll).padding(bottom = 24.dp)) {
        SubpageHeader("Buttons", back, onBack)
        Note("What each button on your controller does in a game. Couchjet’s own screens always use the usual buttons. Changes apply next time you play.")
        PadButton.entries.forEach { b ->
            val target = map[b]
            Item(
                b.title,
                Modifier.focusRequester(rows.getValue(b)).clickable(role = Role.Button) {
                    editing = b
                    returnTo = b
                },
                ring = true,
                supporting = if (target == PSButton.standard(b)) target.title else "${target.title} (changed)",
            )
        }
        Item(
            "Reset to defaults",
            Modifier.clickable(role = Role.Button) { commit(ButtonMap.Standard) },
            ring = true,
            dim = map.isStandard,
            supporting = "Every button does what it says on it",
        )
    }
}

/** The choices for one button, as a radio list; picking one saves it and goes back. */
@Composable
private fun ChoicesPage(button: PadButton, current: PSButton, keys: Boolean, onBack: () -> Unit, onPick: (PSButton) -> Unit) {
    BackHandler(onBack = onBack)
    val back = remember { FocusRequester() }
    val picked = remember { FocusRequester() }
    LaunchedEffect(Unit) { if (keys) runCatching { picked.requestFocus() } }
    Column(Modifier.verticalScroll(rememberScrollState()).padding(bottom = 24.dp)) {
        SubpageHeader(button.title, back, onBack, backLabel = "Back to Buttons")
        Note("In a game, this button sends")
        Column(Modifier.selectableGroup()) {
            PSButton.entries.forEach { target ->
                val selected = target == current
                RadioItem(
                    target.title,
                    selected,
                    if (selected) Modifier.focusRequester(picked) else Modifier,
                    supporting = if (target == PSButton.standard(button)) "Usual" else null,
                ) { onPick(target) }
            }
        }
    }
}

@Composable
private fun Note(text: String) {
    Text(
        text,
        style = MaterialTheme.typography.bodyMedium,
        color = Tone.secondary,
        modifier = Modifier.padding(start = 28.dp, end = 28.dp, bottom = 8.dp),
    )
}
