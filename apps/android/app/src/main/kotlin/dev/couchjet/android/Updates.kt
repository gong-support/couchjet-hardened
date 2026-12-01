package dev.couchjet.android

import android.app.Activity
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.os.Build
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import org.json.JSONObject
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest

/** Whether a new version waits for a yes, or downloads and installs when the app leaves the screen. */
enum class UpdateMode(val title: String) { Ask("Ask first"), Automatic("Automatically") }

/** The Android build of one release, as the feed lists it. */
data class Release(val version: String, val versionCode: Long, val url: String, val size: Long, val sha256: String)

sealed interface UpdateState {
    /** The states about one release. */
    sealed interface Pending : UpdateState { val release: Release }
    /** Downloaded and checked: [file] is the APK. */
    sealed interface Downloaded : Pending { val file: File }

    data object Idle : UpdateState
    data object Checking : UpdateState
    data object UpToDate : UpdateState
    data class Available(override val release: Release) : Pending
    data class Downloading(override val release: Release, val progress: Float) : Pending
    /** Waits for a yes (Ask first) or for Home to leave the screen (Automatically). */
    data class Ready(override val release: Release, override val file: File) : Downloaded
    /** Android's "install unknown apps" is off for Couchjet. */
    data class NeedsPermission(override val release: Release, override val file: File) : Downloaded
    data class Installing(override val release: Release, override val file: File) : Downloaded
    /**
     * Android wants its own confirmation; [confirm] opens it. [shown] once it was opened: the
     * person may leave it unanswered, so Settings can open it again.
     */
    data class NeedsConfirm(
        override val release: Release,
        override val file: File,
        val confirm: Intent,
        val shown: Boolean = false,
    ) : Downloaded
    /** [tell]: the person had said yes, so a dialog says it failed (otherwise only Settings does). */
    data class Failed(val message: String, val tell: Boolean = false) : UpdateState

    /** Settings' Update button: something to say yes to. */
    val canAccept get() = this is Available || this is Ready || this is NeedsPermission || this is NeedsConfirm
    /** Under way: Settings shows no button. */
    val busy get() = this is Checking || this is Downloading || this is Installing
}

/** The feed URL and the only place downloads may come from, both from the GitHub repo CI passes. */
internal class UpdateSource(repo: String) {
    private val owner = repo.substringBefore('/')
    private val name = repo.substringAfter('/', "")
    val enabled = REPO.matches(repo)
    val feed = "https://$owner.github.io/$name/updates.json"
    val downloads = "https://github.com/$owner/$name/releases/download/"

    /** Only this repo's release assets, over HTTPS, with no tricks in the path. */
    fun trusts(url: String) = enabled && url.startsWith(downloads) && !url.contains("..") && url.endsWith(".apk")

    private companion object {
        val REPO = Regex("[A-Za-z0-9-]+/[A-Za-z0-9._-]+")
    }
}

/** The Android release in an updates.json, or null if it has none or it is malformed. */
internal fun parseFeed(json: String, source: UpdateSource): Release? = runCatching {
    val feed = JSONObject(json)
    val a = feed.getJSONObject("android")
    Release(
        version = feed.getString("version"),
        versionCode = a.getLong("versionCode"),
        url = a.getString("url"),
        size = a.getLong("size"),
        sha256 = a.getString("sha256").lowercase(),
    )
}.getOrNull()?.takeIf {
    source.trusts(it.url) && it.size in 1..MAX_APK_BYTES && it.sha256.matches(SHA256)
}

private const val MAX_APK_BYTES = 512L * 1024 * 1024
private val SHA256 = Regex("[0-9a-f]{64}")

/**
 * Updates from the project's GitHub releases. The feed (updates.json on GitHub Pages) names the
 * newest APK and its SHA-256; the download must come from the repo's releases, match that hash and
 * size, carry Couchjet's package name and the signing key of the installed app, and be newer.
 * Android then checks the signature again and refuses an APK signed by another key.
 * A build made without a repo (`-Pcouchjet.updateRepo`) never checks.
 */
object Updates {
    private val source = UpdateSource(BuildConfig.UPDATE_REPO)
    val enabled get() = source.enabled

    private val _state = MutableStateFlow<UpdateState>(UpdateState.Idle)
    val state: StateFlow<UpdateState> = _state
    private val _asked = MutableStateFlow(false)
    /** The person said yes to this update, so the download dialog and Android's confirmation follow. */
    val asked: StateFlow<Boolean> = _asked
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private var job: Job? = null
    /** The open install session, abandoned whenever an install doesn't go ahead. */
    @Volatile private var sessionId = -1
    private val lock = Any()
    /**
     * A game is on screen (StreamActivity started and not yet stopped): nothing downloads beside
     * the stream, and nothing installs, which would end it.
     */
    @Volatile private var playing = false

    fun gameStarted() {
        playing = true
    }

    /** The game ended: a check that came due meanwhile runs now. */
    fun gameEnded(context: Context) {
        playing = false
        checkIfDue(context)
    }

    /** On Home: checks at most every 6 hours. */
    fun checkIfDue(context: Context) {
        if (!enabled) return
        if (System.currentTimeMillis() - AppSettings.of(context).lastUpdateCheck < CHECK_EVERY_MS) return
        startCheck(context.applicationContext, manual = false)
    }

    /**
     * Home is back. From Android's "install unknown apps" page with it turned on: carry on. An
     * install whose session is gone without an answer (no status ever came) is ready again.
     */
    fun resume(context: Context) {
        when (val s = _state.value) {
            is UpdateState.NeedsPermission -> if (context.packageManager.canRequestPackageInstalls()) accept(context)
            is UpdateState.Installing, is UpdateState.NeedsConfirm -> {
                val id = sessionId
                if (id < 0 || context.packageManager.packageInstaller.getSessionInfo(id) == null) {
                    if (s.file.exists()) backToReady(s) else quiet()
                }
            }
            else -> {}
        }
    }

    /** "Check now" in Settings. */
    fun checkNow(context: Context) {
        if (enabled) startCheck(context.applicationContext, manual = true)
    }

    private fun startCheck(context: Context, manual: Boolean) = synchronized(lock) {
        if (playing || job?.isActive == true || _state.value.busy || _state.value is UpdateState.Downloaded) return
        if (manual) _state.value = UpdateState.Checking
        job = scope.launch {
            val settings = AppSettings.of(context)
            val release = runCatching { fetchFeed() }.getOrElse {
                _state.value = if (manual) UpdateState.Failed("Couldn’t check for updates. Check your internet connection.") else UpdateState.Idle
                return@launch
            }
            settings.lastUpdateCheck = System.currentTimeMillis()
            if (release == null || release.versionCode <= installedVersion(context)) {
                _state.value = if (manual) UpdateState.UpToDate else UpdateState.Idle
                return@launch
            }
            // Automatically downloads only where it can finish on its own: install permission
            // given, and not on mobile data. Otherwise it asks, as Ask first does.
            val unattended = settings.updateMode == UpdateMode.Automatic &&
                context.packageManager.canRequestPackageInstalls() && !metered(context)
            when {
                unattended -> {
                    _state.value = UpdateState.Downloading(release, 0f)
                    download(context, release)
                }
                // Not now: asked again only for a newer version, or from Settings.
                !manual && settings.skippedUpdate >= release.versionCode -> _state.value = UpdateState.Idle
                else -> _state.value = UpdateState.Available(release)
            }
        }
    }

    /** Update in the prompt or in Settings. [context] is an activity: it may open Android's confirmation. */
    fun accept(context: Context) = synchronized(lock) {
        val app = context.applicationContext
        when (val s = _state.value) {
            is UpdateState.Available -> {
                _asked.value = true
                // Set here, not in the coroutine, so a second tap finds a download under way.
                _state.value = UpdateState.Downloading(s.release, 0f)
                job = scope.launch { download(app, s.release) }
            }
            is UpdateState.NeedsConfirm -> openConfirm(context, s)
            is UpdateState.Ready, is UpdateState.NeedsPermission -> {
                _asked.value = true
                install(app, s)
            }
            else -> {}
        }
    }

    /** Opens Android's install confirmation; if it can't open, the install failed. */
    fun openConfirm(context: Context, s: UpdateState.NeedsConfirm) {
        if (runCatching { context.startActivity(s.confirm) }.isSuccess) {
            _state.value = s.copy(shown = true)
            _asked.value = false
        } else {
            abandon(context)
            fail("Couldn’t install the update.")
        }
    }

    /** Not now in the prompt. A downloaded update stays ready for Settings. */
    fun decline(context: Context) {
        val s = _state.value
        if (s is UpdateState.Pending) AppSettings.of(context).skippedUpdate = s.release.versionCode
        if (s is UpdateState.NeedsConfirm) abandon(context)
        if (s is UpdateState.Downloaded) backToReady(s) else quiet()
    }

    /** Home left the screen. With Automatically, a downloaded update installs now. */
    fun onHomeStopped(activity: Activity) {
        val s = _state.value as? UpdateState.Ready ?: return
        if (AppSettings.of(activity).updateMode == UpdateMode.Automatic) install(activity.applicationContext, s)
    }

    private fun quiet() {
        _asked.value = false
        _state.value = UpdateState.Idle
    }

    /** The install didn't go ahead (a game, a cancel, a lost session): the APK waits for the next try. */
    private fun backToReady(s: UpdateState.Downloaded) {
        sessionId = -1
        _asked.value = false
        _state.value = UpdateState.Ready(s.release, s.file)
    }

    private fun fail(message: String) {
        _state.value = UpdateState.Failed(message, tell = _asked.value)
        _asked.value = false
    }

    private fun metered(context: Context) =
        context.getSystemService(ConnectivityManager::class.java)?.isActiveNetworkMetered ?: true

    private fun fetchFeed(): Release? {
        val c = get(URL(source.feed))
        val text = try { c.inputStream.bufferedReader().readText() } finally { c.disconnect() }
        return parseFeed(text, source)
    }

    private fun get(url: URL): HttpURLConnection {
        val c = url.openConnection() as HttpURLConnection
        c.connectTimeout = 10_000
        c.readTimeout = 20_000
        c.setRequestProperty("User-Agent", "Couchjet")
        if (c.responseCode != 200) {
            c.disconnect()
            error("HTTP ${c.responseCode}")
        }
        // Redirects (github.com to its asset host) may only stay on HTTPS.
        check(c.url.protocol == "https")
        return c
    }

    /** Called in the Downloading state. */
    private fun download(context: Context, release: Release) {
        val dir = File(context.cacheDir, "updates").apply { mkdirs() }
        dir.listFiles()?.forEach { it.delete() }
        val file = File(dir, "Couchjet-${release.versionCode}.apk")
        val hash = runCatching { fetchApk(release, file) }.getOrNull()
        when {
            // A game started: try again once it ends (gameEnded checks).
            hash == GAME -> {
                file.delete()
                AppSettings.of(context).lastUpdateCheck = 0
                quiet()
            }
            hash != release.sha256 -> {
                file.delete()
                fail("The update didn’t download completely. Try again later.")
            }
            else -> apkProblem(context, file, release)?.let {
                file.delete()
                fail(it)
            } ?: run {
                // If this process dies before installing, the next Home checks again at once.
                AppSettings.of(context).lastUpdateCheck = 0
                val ready = UpdateState.Ready(release, file)
                _state.value = ready
                if (_asked.value) install(context, ready)
            }
        }
    }

    /** Downloads into [file]; its SHA-256 in hex, or [GAME] if a game started meanwhile. */
    private fun fetchApk(release: Release, file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        val c = get(URL(release.url))
        try {
            var total = 0L
            var shown = -1
            c.inputStream.use { input ->
                file.outputStream().use { out ->
                    val buf = ByteArray(64 * 1024)
                    while (true) {
                        val n = input.read(buf)
                        if (n < 0) break
                        if (playing) return GAME
                        total += n
                        check(total <= release.size)
                        digest.update(buf, 0, n)
                        out.write(buf, 0, n)
                        // Once a percent, not once a chunk: every new state redraws the dialog.
                        val percent = (total * 100 / release.size).toInt()
                        if (percent != shown) {
                            shown = percent
                            _state.value = UpdateState.Downloading(release, percent / 100f)
                        }
                    }
                }
            }
            check(total == release.size)
        } finally {
            c.disconnect()
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }

    /** Why this APK can't update this app, or null if it can. */
    private fun apkProblem(context: Context, file: File, release: Release): String? {
        val pm = context.packageManager
        @Suppress("DEPRECATION")
        val info = pm.getPackageArchiveInfo(file.path, PackageManager.GET_SIGNING_CERTIFICATES)
            ?: return "The update file is damaged."
        if (info.packageName != context.packageName || info.longVersionCode != release.versionCode) {
            return "The update file isn’t the version it claims to be."
        }
        // Some Android versions don't read an archive's signers; Android checks them again on install.
        val signing = info.signingInfo ?: return null
        val signers = if (signing.hasMultipleSigners()) signing.apkContentsSigners else signing.signingCertificateHistory
        val same = signers.any { pm.hasSigningCertificate(context.packageName, it.toByteArray(), PackageManager.CERT_INPUT_RAW_X509) }
        return if (same) null else
            "This update is signed differently from the Couchjet you have (a build of your own?). Install it from the GitHub release instead."
    }

    /** Installing replaces this process, so never while a game is on screen: it stays ready instead. */
    private fun install(context: Context, s: UpdateState.Downloaded) {
        if (playing) return backToReady(s)
        if (!context.packageManager.canRequestPackageInstalls()) {
            _state.value = UpdateState.NeedsPermission(s.release, s.file)
            return
        }
        val installing = UpdateState.Installing(s.release, s.file)
        _state.value = installing
        scope.launch {
            runCatching {
                val installer = context.packageManager.packageInstaller
                val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL).apply {
                    setAppPackageName(context.packageName)
                    setSize(s.file.length())
                    // Silent when Android allows a self-update; otherwise it asks (STATUS_PENDING_USER_ACTION).
                    if (Build.VERSION.SDK_INT >= 31) setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED)
                    if (Build.VERSION.SDK_INT >= 33) setPackageSource(PackageInstaller.PACKAGE_SOURCE_DOWNLOADED_FILE)
                }
                abandon(context)
                val id = installer.createSession(params)
                sessionId = id
                installer.openSession(id).use { session ->
                    session.openWrite("couchjet.apk", 0, s.file.length()).use { out ->
                        s.file.inputStream().use { it.copyTo(out, 64 * 1024) }
                        session.fsync(out)
                    }
                    // A game may have started while the file was copied in.
                    if (playing) {
                        session.abandon()
                        return@launch backToReady(installing)
                    }
                    // Mutable, so Android can add the status; explicit, as Android 14 requires.
                    val status = PendingIntent.getBroadcast(
                        context, id,
                        Intent(context, UpdateReceiver::class.java),
                        PendingIntent.FLAG_MUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
                    )
                    session.commit(status.intentSender)
                }
            }.onFailure {
                abandon(context)
                fail("Couldn’t install the update.")
            }
        }
    }

    private fun abandon(context: Context) {
        val id = sessionId
        sessionId = -1
        if (id >= 0) runCatching { context.packageManager.packageInstaller.abandonSession(id) }
    }

    internal fun installResult(context: Context, intent: Intent) {
        val installing = _state.value as? UpdateState.Installing
        when (intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)) {
            PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                val confirm = if (Build.VERSION.SDK_INT >= 33) intent.getParcelableExtra(Intent.EXTRA_INTENT, Intent::class.java)
                else @Suppress("DEPRECATION") intent.getParcelableExtra(Intent.EXTRA_INTENT)
                if (confirm != null && installing != null) {
                    _state.value = UpdateState.NeedsConfirm(installing.release, installing.file, confirm)
                } else {
                    // A session from a process that is gone: the next Home checks again.
                    abandon(context)
                    quiet()
                }
            }
            // The new version replaces this process; nothing left to do.
            PackageInstaller.STATUS_SUCCESS -> File(context.cacheDir, "updates").deleteRecursively()
            // Cancelled in Android's dialog: stays ready for Settings, not asked again now.
            PackageInstaller.STATUS_FAILURE_ABORTED -> if (installing != null) backToReady(installing) else quiet()
            else -> {
                sessionId = -1
                fail(
                    intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE)?.let { "Couldn’t install the update ($it)." }
                        ?: "Couldn’t install the update.",
                )
            }
        }
    }

    private fun installedVersion(context: Context) =
        context.packageManager.getPackageInfo(context.packageName, 0).longVersionCode

    private const val CHECK_EVERY_MS = 6 * 60 * 60 * 1000L
    private const val GAME = "game"
}

/** Android's answer to an install session. Not exported: only the system's PendingIntent reaches it. */
class UpdateReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) = Updates.installResult(context, intent)
}
