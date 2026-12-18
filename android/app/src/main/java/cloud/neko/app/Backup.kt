package cloud.neko.app

import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.ContentUris
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.net.Uri
import android.os.BatteryManager
import android.os.Build
import android.provider.MediaStore
import androidx.core.app.NotificationCompat
import androidx.work.*
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.withContext
import okhttp3.MediaType.Companion.toMediaTypeOrNull
import java.io.File
import java.io.IOException
import java.security.MessageDigest
import java.util.concurrent.TimeUnit

/** A photo or video in the phone's MediaStore. */
data class LocalItem(val id: Long, val uri: Uri, val name: String, val size: Long, val taken: Long, val video: Boolean, val bucket: String) {
    val key get() = "$id:$size"
    /** Identifies the file to the NAS's backup history. */
    val source get() = "ms:$id"
}

data class BucketInfo(val name: String, val photos: Int, val videos: Int)

data class Progress(val done: Int, val total: Int, val current: String?, val sent: Long, val size: Long, val waitingCharge: Int) {
    val fraction get() = if (total == 0) 1f else done.toFloat() / total
}

/**
 * Automatic backup of chosen phone folders to a NAS library, like Google Photos backup.
 * nekod places each file by this phone's device settings; it keeps them even if they are deleted on the phone.
 */
object Backup {
    private lateinit var ctx: Context
    private val prefs get() = ctx.getSharedPreferences("backup", Context.MODE_PRIVATE)
    val progress = MutableStateFlow<Progress?>(null)
    val state = MutableStateFlow("idle") // idle | running | paused | waiting-wifi | error
    val tick = MutableStateFlow(0) // bumps when settings or the uploaded set change

    fun init(c: Context) { ctx = c.applicationContext }

    var asked: Boolean get() = prefs.getBoolean("asked", false); set(v) = prefs.edit().putBoolean("asked", v).apply()
    var enabled: Boolean get() = prefs.getBoolean("enabled", false); set(v) { prefs.edit().putBoolean("enabled", v).apply(); bump() }
    var buckets: Set<String> get() = prefs.getStringSet("buckets", setOf("Camera")) ?: setOf("Camera"); set(v) { prefs.edit().putStringSet("buckets", v).apply(); bump() }
    var library: String get() = prefs.getString("library", "") ?: ""; set(v) { prefs.edit().putString("library", v).apply(); bump() }
    var libraryName: String get() = prefs.getString("libraryName", "") ?: ""; set(v) = prefs.edit().putString("libraryName", v).apply()

    // Where files go is decided by nekod from these device settings, the same rule the Windows app uses:
    // <library>/<folder or 手機備份/<device name>>/[yyyy/MM/]<name or IMG_yyyyMMdd_HHmmss.ext>
    val deviceId: String get() = prefs.getString("deviceId", null) ?: java.util.UUID.randomUUID().toString().also { prefs.edit().putString("deviceId", it).apply() }
    /** Installs from before device settings kept their flat 手機備份/<model>/ folder; new ones get year/month folders like Synology. */
    private val legacy get() = prefs.getBoolean("asked", false) && !prefs.contains("deviceName")
    var deviceName: String get() = prefs.getString("deviceName", null) ?: (if (legacy) Build.MODEL else systemDeviceName()); set(v) { prefs.edit().putString("deviceName", v).apply(); bump() }
    var folder: String get() = prefs.getString("folder", "") ?: ""; set(v) { prefs.edit().putString("folder", v).apply(); bump() } // "" = default
    var byMonth: Boolean get() = prefs.getBoolean("byMonth", !legacy); set(v) { prefs.edit().putBoolean("byMonth", v).apply(); bump() }
    var rename: Boolean get() = prefs.getBoolean("rename", false); set(v) { prefs.edit().putBoolean("rename", v).apply(); bump() }
    val defaultFolder get() = defaultBackupFolder("android", deviceName)
    val target get() = folder.ifEmpty { defaultFolder }

    private fun systemDeviceName(): String =
        runCatching { android.provider.Settings.Global.getString(ctx.contentResolver, android.provider.Settings.Global.DEVICE_NAME) }.getOrNull()
            ?.replace(Regex("""[/\\:*?"<>|]"""), " ")?.trim()?.takeIf { it.isNotEmpty() && !it.startsWith(".") } ?: Build.MODEL

    /** Sends this phone's settings to nekod; every upload is placed by them. */
    suspend fun syncDevice() {
        if (!prefs.contains("deviceName")) prefs.edit().putString("deviceName", deviceName).putBoolean("byMonth", byMonth).apply() // pin the defaults
        Api.putDevice(deviceId, deviceName, library, folder, byMonth, rename)
    }

    /** Example of where the next photo goes, for the settings screen. */
    fun preview(): String {
        val now = java.time.LocalDateTime.now()
        val parts = mutableListOf(libraryName.ifEmpty { "（未選擇）" }); parts += target.split('/').filter { it.isNotEmpty() }
        if (byMonth) { parts += "%04d".format(now.year); parts += "%02d".format(now.monthValue) }
        parts += if (rename) "IMG_%04d%02d%02d_%02d%02d%02d.jpg".format(now.year, now.monthValue, now.dayOfMonth, now.hour, now.minute, now.second) else "PXL_20261126_095412.jpg"
        return parts.joinToString(" › ")
    }
    var wifiOnly: Boolean get() = prefs.getBoolean("wifiOnly", true); set(v) { prefs.edit().putBoolean("wifiOnly", v).apply(); bump() }
    var videosOnCharge: Boolean get() = prefs.getBoolean("videosOnCharge", true); set(v) { prefs.edit().putBoolean("videosOnCharge", v).apply(); bump() }
    var lastRun: Long get() = prefs.getLong("lastRun", 0); set(v) = prefs.edit().putLong("lastRun", v).apply()
    var lastError: String? get() = prefs.getString("lastError", null); set(v) = prefs.edit().putString("lastError", v).apply()
    private fun bump() { tick.value++ }

    private val doneFile get() = ctx.filesDir.resolve("backed-up.txt")
    @Volatile private var doneCache: MutableSet<String>? = null
    fun uploaded(): MutableSet<String> = doneCache ?: (if (doneFile.exists()) doneFile.readLines().toMutableSet() else mutableSetOf()).also { doneCache = it }
    @Synchronized fun markUploaded(key: String) { if (uploaded().add(key)) doneFile.appendText(key + "\n") }

    fun scan(c: Context = ctx, only: Set<String>? = buckets): List<LocalItem> {
        val out = mutableListOf<LocalItem>()
        for ((col, video) in listOf(MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL) to false, MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL) to true)) {
            val proj = arrayOf(MediaStore.MediaColumns._ID, MediaStore.MediaColumns.DISPLAY_NAME, MediaStore.MediaColumns.SIZE, MediaStore.MediaColumns.DATE_TAKEN, MediaStore.MediaColumns.DATE_MODIFIED, MediaStore.MediaColumns.BUCKET_DISPLAY_NAME)
            try {
                c.contentResolver.query(col, proj, null, null, "${MediaStore.MediaColumns.DATE_TAKEN} DESC")?.use { cur ->
                    while (cur.moveToNext()) {
                        val bucket = cur.getString(5) ?: continue
                        if (only != null && bucket !in only) continue
                        val id = cur.getLong(0)
                        val taken = if (!cur.isNull(3)) cur.getLong(3) else cur.getLong(4) * 1000
                        out += LocalItem(id, ContentUris.withAppendedId(col, id), cur.getString(1) ?: "$id", cur.getLong(2), taken, video, bucket)
                    }
                }
            } catch (e: Exception) { android.util.Log.w("Neko", "scan", e) }
        }
        return out.sortedByDescending { it.taken }
    }

    fun bucketInfo(c: Context): List<BucketInfo> = scan(c, null).groupBy { it.bucket }
        .map { (k, v) -> BucketInfo(k, v.count { !it.video }, v.count { it.video }) }.sortedByDescending { it.photos + it.videos }

    fun pending(c: Context = ctx): List<LocalItem> { val done = uploaded(); return scan(c).filter { it.key !in done } }

    // ---- scheduling ----

    fun schedule(c: Context = ctx) {
        val wm = WorkManager.getInstance(c)
        if (!enabled || library.isEmpty()) { wm.cancelUniqueWork("backup"); wm.cancelUniqueWork("backup-periodic"); wm.cancelUniqueWork("backup-trigger"); return }
        val net = Constraints.Builder().setRequiredNetworkType(if (wifiOnly) NetworkType.UNMETERED else NetworkType.CONNECTED).build()
        wm.enqueueUniquePeriodicWork("backup-periodic", ExistingPeriodicWorkPolicy.UPDATE,
            PeriodicWorkRequestBuilder<BackupWorker>(15, TimeUnit.MINUTES).setConstraints(net).build())
        armTrigger(c, ExistingWorkPolicy.REPLACE)
        runNow(c)
    }

    /** Runs a backup soon after a new photo appears in MediaStore. The trigger fires once, so the worker re-arms it. */
    fun armTrigger(c: Context, policy: ExistingWorkPolicy) {
        val trigger = Constraints.Builder().setRequiredNetworkType(if (wifiOnly) NetworkType.UNMETERED else NetworkType.CONNECTED)
            .addContentUriTrigger(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, true)
            .addContentUriTrigger(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, true)
            .setTriggerContentUpdateDelay(5, TimeUnit.SECONDS).build()
        WorkManager.getInstance(c).enqueueUniqueWork("backup-trigger", policy, OneTimeWorkRequestBuilder<BackupWorker>().setConstraints(trigger).build())
    }

    fun runNow(c: Context = ctx) {
        val net = Constraints.Builder().setRequiredNetworkType(if (wifiOnly) NetworkType.UNMETERED else NetworkType.CONNECTED).build()
        WorkManager.getInstance(c).enqueueUniqueWork("backup", ExistingWorkPolicy.KEEP, OneTimeWorkRequestBuilder<BackupWorker>().setConstraints(net).build())
        if (state.value != "running") state.value = if (wifiOnly && !onWifi(c)) "waiting-wifi" else state.value
    }

    fun stop(c: Context = ctx) {
        WorkManager.getInstance(c).cancelUniqueWork("backup")
        state.value = "paused"
    }

    private fun onWifi(c: Context): Boolean {
        val cm = c.getSystemService(android.net.ConnectivityManager::class.java)
        val caps = cm.getNetworkCapabilities(cm.activeNetwork) ?: return false
        return caps.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_NOT_METERED)
    }

    fun charging(c: Context): Boolean {
        val st = c.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))?.getIntExtra(BatteryManager.EXTRA_STATUS, -1)
        return st == BatteryManager.BATTERY_STATUS_CHARGING || st == BatteryManager.BATTERY_STATUS_FULL
    }

    /** Recheck the original bytes on both devices before opening Android's deletion confirmation. */
    suspend fun verifyFreeable(c: Context, candidates: List<LocalItem>): List<LocalItem> = withContext(Dispatchers.IO) {
        val session = Auth.session.value ?: throw ApiException("請先登入", 401)
        val device = deviceId
        val buffer = ByteArray(64 * 1024)
        val verified = mutableListOf<LocalItem>()
        for (batch in candidates.chunked(25)) {
            val checks = batch.mapNotNull { item ->
                try {
                    val uri = MediaStore.setRequireOriginal(item.uri)
                    val digest = MessageDigest.getInstance("SHA-256")
                    val size = c.contentResolver.openInputStream(uri)?.use { input ->
                        var size = 0L
                        while (true) {
                            coroutineContext.ensureActive()
                            val n = input.read(buffer)
                            if (n < 0) break
                            digest.update(buffer, 0, n)
                            size += n
                        }
                        size
                    } ?: return@mapNotNull null
                    if (size != item.size) return@mapNotNull null
                    item to BackupCheckItem(item.source, size, digest.digest().joinToString("") { "%02x".format(it) })
                } catch (_: IOException) {
                    null
                } catch (_: SecurityException) {
                    null
                } catch (_: UnsupportedOperationException) {
                    null
                }
            }
            if (Auth.session.value != session) throw ApiException("登入已變更，請重新驗證")
            if (checks.isEmpty()) continue
            val done = Api.verifyBackup(device, checks.map { it.second })
            if (Auth.session.value != session) throw ApiException("登入已變更，請重新驗證")
            verified += checks.zip(done).filter { it.second }.map { it.first.first }
            if (verified.size >= 2000) break
        }
        verified.take(2000)
    }
}

class BackupWorker(ctx: Context, params: WorkerParameters) : CoroutineWorker(ctx, params) {
    override suspend fun doWork(): Result {
        val c = applicationContext
        if (!Backup.enabled || Backup.library.isEmpty() || Auth.session.value == null) return Result.success()
        // The content-URI trigger fires once; re-arm it for the next new photo.
        if (triggeredContentUris.isNotEmpty() || triggeredContentAuthorities.isNotEmpty()) Backup.armTrigger(c, ExistingWorkPolicy.APPEND_OR_REPLACE)
        try { Backup.syncDevice() } catch (e: ApiException) { Backup.lastError = e.message; Backup.state.value = "error"; return if (e.code == 0) Result.retry() else Result.failure() }
        // The NAS remembers what this phone sent, so a reinstall doesn't upload everything again.
        Backup.pending(c).chunked(1000).forEach { batch ->
            runCatching { Api.backupCheck(Backup.deviceId, batch.map { it.source to it.size }) }.getOrNull()
                ?.forEachIndexed { i, done -> if (done) Backup.markUploaded(batch[i].key) }
        }
        val all = Backup.pending(c)
        val charging = Backup.charging(c)
        val todo = all.filter { !(it.video && Backup.videosOnCharge && !charging) }
        val waitingCharge = all.size - todo.size
        val total = Backup.scan(c).size
        var done = total - all.size
        if (todo.isEmpty()) {
            Backup.progress.value = Progress(done, total, null, 0, 0, waitingCharge); Backup.state.value = "idle"; Backup.lastRun = System.currentTimeMillis()
            return Result.success()
        }
        Backup.state.value = "running"
        runCatching { setForeground(foreground(c, "正在備份到 NAS", 0, todo.size)) }
        var failed = 0
        for ((i, item) in todo.withIndex()) {
            if (isStopped) break
            Backup.progress.value = Progress(done, total, item.name, 0, item.size, waitingCharge)
            try {
                // setRequireOriginal keeps the GPS location in the file (needs ACCESS_MEDIA_LOCATION).
                val uri = runCatching { MediaStore.setRequireOriginal(item.uri) }.getOrDefault(item.uri)
                val src = runCatching { c.contentResolver.openInputStream(uri)?.close(); uri }.getOrDefault(item.uri)
                val type = (if (item.video) "video/*" else "image/*").toMediaTypeOrNull()
                // the NAS picks the path and skips files it already has
                Api.backupUpload(Backup.deviceId, item.source, item.name, item.size, item.taken) { from, len ->
                    progressBody(c, src, from, len, type) { Backup.progress.value = Progress(done, total, item.name, it, item.size, waitingCharge) }
                }
                Backup.markUploaded(item.key)
                done++
                if (i % 5 == 0) runCatching { setForeground(foreground(c, "正在備份到 NAS", i + 1, todo.size)) }
            } catch (e: ApiException) {
                failed++
                Backup.lastError = e.message
                if (e.code == 0 || e.code == 401) break // offline or signed out: stop and retry later
            }
        }
        Backup.tick.value++
        Backup.lastRun = System.currentTimeMillis()
        Backup.progress.value = Progress(done, total, null, 0, 0, waitingCharge)
        Backup.state.value = if (failed > 0) "error" else "idle"
        if (failed == 0) Backup.lastError = null
        return if (failed > 0) Result.retry() else Result.success()
    }

    private fun foreground(c: Context, title: String, n: Int, total: Int): ForegroundInfo {
        val nm = c.getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(NotificationChannel("backup", "備份", NotificationManager.IMPORTANCE_LOW))
        val notif = NotificationCompat.Builder(c, "backup").setSmallIcon(android.R.drawable.stat_sys_upload).setContentTitle(title)
            .setContentText("$n / $total").setProgress(total, n, false).setOngoing(true).setSilent(true).build()
        return ForegroundInfo(42, notif, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
    }
}
