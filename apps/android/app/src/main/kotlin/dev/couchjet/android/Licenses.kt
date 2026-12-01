package dev.couchjet.android

import android.content.Context
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.IconButton
import androidx.compose.material3.ListItem
import androidx.compose.material3.ListItemDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.InputMode
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalInputModeManager
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import org.json.JSONArray

/** One license text and the packages it covers. */
private class LicenseEntry(val packages: String, val text: String)

/** The Android entries of `licenses.json`, which `tools/licenses/gen.py` writes. */
private fun loadLicenses(context: Context): List<LicenseEntry> = runCatching {
    val all = JSONArray(context.assets.open("licenses.json").bufferedReader().use { it.readText() })
    (0 until all.length()).map { all.getJSONObject(it) }
        .filter { e ->
            val platforms = e.getJSONArray("platforms")
            (0 until platforms.length()).any { platforms.getString(it) == "android" }
        }
        .map { e ->
            val names = e.getJSONArray("packages")
            LicenseEntry((0 until names.length()).joinToString(", ") { names.getString(it) }, e.getString("text"))
        }
}.getOrDefault(emptyList())

/**
 * The license texts of the code the app ships, in place of Settings inside the drawer.
 * Back returns to Settings; a row opens its text in place.
 */
@Composable
fun LicensesContent(onBack: () -> Unit) {
    val context = LocalContext.current
    val entries = remember { loadLicenses(context) }
    val open = remember { mutableStateListOf<Int>() }
    BackHandler(onBack = onBack)
    // A controller arrived here from the Licenses row; keep its ring inside the drawer.
    val back = remember { FocusRequester() }
    val inputMode = LocalInputModeManager.current
    LaunchedEffect(Unit) { if (inputMode.inputMode == InputMode.Keyboard) runCatching { back.requestFocus() } }

    LazyColumn(contentPadding = PaddingValues(bottom = 24.dp)) {
        item {
            SubpageHeader("Licenses", back, onBack)
            Text(
                "Couchjet is free software under the GNU AGPL 3.0. It is built with these open-source packages, each under its own license.",
                style = MaterialTheme.typography.bodyMedium,
                color = Tone.secondary,
                modifier = Modifier.padding(start = 28.dp, end = 28.dp, bottom = 8.dp),
            )
        }
        itemsIndexed(entries) { index, entry ->
            val isOpen = index in open
            ListItem(
                headlineContent = {
                    Text(
                        entry.packages,
                        color = Tone.primary,
                        maxLines = if (isOpen) Int.MAX_VALUE else 2,
                        overflow = TextOverflow.Ellipsis,
                    )
                },
                supportingContent = if (!isOpen) null else {
                    {
                        Text(
                            entry.text,
                            style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace, fontSize = 11.sp, lineHeight = 15.sp),
                            modifier = Modifier.padding(top = 8.dp),
                        )
                    }
                },
                modifier = Modifier.padding(horizontal = RowInset).focusRing(RowShape).clip(RowShape)
                    .clickable(role = Role.Button) { if (isOpen) open.remove(index) else open.add(index) },
                colors = ListItemDefaults.colors(containerColor = Color.Transparent, supportingColor = Tone.secondary),
            )
        }
    }
}

/** A page inside the Settings drawer: a Back button ([back] focuses it) and the page's title. */
@Composable
internal fun SubpageHeader(title: String, back: FocusRequester, onBack: () -> Unit, backLabel: String = "Back to Settings") {
    Row(Modifier.padding(start = 16.dp, end = 28.dp, top = 16.dp, bottom = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        IconButton(
            onClick = onBack,
            modifier = Modifier.focusRequester(back).focusRing(CircleShape).semantics { contentDescription = backLabel },
        ) { ChevronBack(Tone.primary) }
        Text(
            title,
            style = MaterialTheme.typography.headlineSmall,
            modifier = Modifier.padding(start = 4.dp).semantics { heading() },
        )
    }
}

/** A left chevron for the Back button. */
@Composable
private fun ChevronBack(color: Color) {
    Canvas(Modifier.size(18.dp)) {
        val w = size.width
        drawPath(Path().apply {
            moveTo(w * 0.64f, w * 0.14f)
            lineTo(w * 0.3f, w * 0.5f)
            lineTo(w * 0.64f, w * 0.86f)
        }, color, style = Stroke(width = w * 0.13f, cap = StrokeCap.Round, join = StrokeJoin.Round))
    }
}
