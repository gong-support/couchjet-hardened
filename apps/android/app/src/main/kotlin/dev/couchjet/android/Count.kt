package dev.couchjet.android

import android.content.Context
import android.content.SharedPreferences
import java.net.HttpURLConnection
import java.net.URL
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch

/**
 * An anonymous count of installs and active days, per platform. It sends the event, the platform
 * and the app version, and nothing else: no user or device ID, no console or PSN data. With no
 * `couchjet.countUrl` Gradle property (the default) or with "Count this install" off in Settings,
 * the app makes no request at all. See tools/count.
 */
object InstallCount {
    /** What is remembered between launches. */
    data class State(val enabled: Boolean, val installSent: Boolean, val lastActiveDay: String?)

    /** Which events this launch owes the server: the install until it is accepted, then one "active" per UTC day. */
    fun events(state: State, today: String): List<String> {
        if (!state.enabled) return emptyList()
        return buildList {
            if (!state.installSent) add("install")
            if (state.lastActiveDay != today) add("active")
        }
    }

    /** The UTC day as yyyy-MM-dd. */
    fun day(millis: Long): String =
        SimpleDateFormat("yyyy-MM-dd", Locale.US).apply { timeZone = TimeZone.getTimeZone("UTC") }.format(Date(millis))

    /** The URL to post to: https only; anything else means counting is off. */
    fun endpoint(raw: String): String? = raw.trim().takeIf { it.startsWith("https://") && it.length > "https://".length }

    /** The exact request body. The version is the one the worker accepts, or the count is skipped. */
    fun body(event: String, platform: String, version: String): String? =
        if (VERSION.matches(version)) """{"event":"$event","platform":"$platform","version":"$version"}""" else null

    private val VERSION = Regex("^[0-9A-Za-z.+-]{1,32}$")
    private const val INSTALL_SENT = "count.installSent"
    private const val LAST_ACTIVE = "count.lastActiveDay"

    /** True on a 2xx answer. No cookies, no cache, 10 seconds at most. */
    fun httpPost(url: String, body: String): Boolean = runCatching {
        val c = URL(url).openConnection() as HttpURLConnection
        try {
            c.requestMethod = "POST"
            c.connectTimeout = 10_000
            c.readTimeout = 10_000
            c.useCaches = false
            c.doOutput = true
            c.setRequestProperty("Content-Type", "application/json")
            c.outputStream.use { it.write(body.toByteArray(Charsets.UTF_8)) }
            c.responseCode in 200..299
        } finally {
            c.disconnect()
        }
    }.getOrDefault(false)

    /**
     * Sends what [events] says is owed, blocking. A day or the install is marked only when the
     * server answered 2xx, so a failure is tried again at the next launch and no sooner.
     */
    fun run(
        prefs: SharedPreferences,
        url: String,
        platform: String,
        version: String,
        now: Long,
        post: (String, String) -> Boolean = ::httpPost,
    ) {
        val endpoint = endpoint(url) ?: return
        val today = day(now)
        val state = State(
            enabled = prefs.getBoolean(AppSettings.COUNT_INSTALL, true),
            installSent = prefs.getBoolean(INSTALL_SENT, false),
            lastActiveDay = prefs.getString(LAST_ACTIVE, null),
        )
        for (event in events(state, today)) {
            val body = body(event, platform, version) ?: return
            if (!post(endpoint, body)) continue
            if (event == "install") prefs.edit().putBoolean(INSTALL_SENT, true).apply()
            else prefs.edit().putString(LAST_ACTIVE, today).apply()
        }
    }

    /** At launch: in the background, never blocks, never shows an error. */
    fun start(context: Context) {
        val app = context.applicationContext
        val platform = if (app.isTv) "androidtv" else "android"
        CoroutineScope(SupervisorJob() + Dispatchers.IO).launch {
            runCatching {
                run(
                    app.getSharedPreferences(PREFS, Context.MODE_PRIVATE),
                    BuildConfig.COUNT_URL, platform, BuildConfig.VERSION_NAME, System.currentTimeMillis(),
                )
            }
        }
    }
}
