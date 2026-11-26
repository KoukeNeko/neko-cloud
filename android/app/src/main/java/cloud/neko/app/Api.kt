package cloud.neko.app

import android.content.Context
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonArray
import kotlinx.serialization.json.add
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import java.io.File
import java.io.IOException
import java.time.LocalDate
import java.time.OffsetDateTime
import java.time.ZoneId
import java.util.concurrent.TimeUnit

@Serializable data class Session(val server: String, val token: String, val username: String)
@Serializable data class Library(val id: String, val name: String, val photos: Boolean = false, val total: Long = 0, val free: Long = 0) // total/free: the disk it lives on
@Serializable data class Entry(val name: String, val path: String, val dir: Boolean, val size: Long, val mtime: String)
@Serializable data class Listing(val path: String = "", val entries: List<Entry>)
@Serializable data class Asset(
    val id: String,
    val libraryId: String = "",
    val path: String,
    val kind: String,
    val size: Long = 0,
    val takenAt: String? = null,
    val width: Int? = null,
    val height: Int? = null,
    val durationMs: Long? = null,
    val thumbReady: Boolean = false,
    val deletedAt: String? = null,
    val lat: Double? = null,
    val lon: Double? = null,
    val place: String? = null,
    val motion: Boolean = false,
) {
    val name get() = path.substringAfterLast('/')
    val folder get() = path.substringBeforeLast('/', "")
    val isVideo get() = kind == "video"
    val day: LocalDate? get() = takenAt?.let { runCatching { OffsetDateTime.parse(it).atZoneSameInstant(ZoneId.systemDefault()).toLocalDate() }.getOrNull() }
    val time: OffsetDateTime? get() = takenAt?.let { runCatching { OffsetDateTime.parse(it).atZoneSameInstant(ZoneId.systemDefault()).toOffsetDateTime() }.getOrNull() }
}
@Serializable data class Timeline(val assets: List<Asset>, val next: String = "")
@Serializable data class Album(val id: String, val name: String, val count: Long = 0, val coverId: String? = null, val owner: String = "", val mine: Boolean = true, val shared: Boolean = false,
                               val updatedAt: String = "", val from: String? = null, val to: String? = null, val members: List<String> = emptyList())
/** A smart collection on the Albums tab: how many, a cover, and for places and people a few names or faces. */
@Serializable data class SmartCollection(val count: Long = 0, val coverId: String? = null, val names: List<String> = emptyList(), val faces: List<String> = emptyList(),
                                         val spots: List<List<Double>> = emptyList()) // places: [lat, lon, photos] per map cell
@Serializable data class Collections(val favorites: SmartCollection = SmartCollection(), val videos: SmartCollection = SmartCollection(),
                                     val places: SmartCollection = SmartCollection(), val people: SmartCollection = SmartCollection())
@Serializable data class AlbumDetail(val id: String, val name: String, val assets: List<Asset>, val owner: String = "", val mine: Boolean = true, val members: List<String> = emptyList())
@Serializable data class Share(val token: String, val title: String, val albumId: String? = null, val count: Long = 0, val createdAt: String = "", val expiresAt: String? = null, val path: String)
@Serializable data class Memory(val kind: String, val title: String, val subtitle: String, val assets: List<Asset>)
@Serializable data class Person(val id: String, val name: String, val count: Long, val hidden: Boolean = false)
@Serializable data class People(val people: List<Person>, val enabled: Boolean = false)
@Serializable data class SearchResult(val assets: List<Asset>, val smart: Boolean = false)
@Serializable data class Duplicates(val groups: List<List<Asset>>)
@Serializable data class Month(val month: String, val count: Long, val cursor: String)
@Serializable private data class LoginReply(val token: String, val user: LoginUser)
@Serializable private data class LoginUser(val username: String)

class ApiException(message: String, val code: Int = 0) : IOException(message)

val json = Json { ignoreUnknownKeys = true; explicitNulls = false }

/** "nas.local:8080" -> "http://nas.local:8080" */
fun normalizeServer(s: String): String {
    val t = s.trim().trimEnd('/')
    return if (t.startsWith("http://") || t.startsWith("https://")) t else "http://$t"
}

/** Holds the signed-in session; persisted in app-private prefs (sandboxed per app on Android). */
object Auth {
    val session = MutableStateFlow<Session?>(null)
    private lateinit var ctx: Context
    private val prefs get() = ctx.getSharedPreferences("neko", Context.MODE_PRIVATE)

    fun init(c: Context) {
        ctx = c.applicationContext
        session.value = prefs.getString("session", null)?.let { runCatching { json.decodeFromString<Session>(it) }.getOrNull() }
    }
    val lastServer: String get() = prefs.getString("lastServer", "") ?: ""
    fun set(s: Session?) {
        prefs.edit().apply {
            if (s == null) remove("session") else putString("session", json.encodeToString(Session.serializer(), s)).putString("lastServer", s.server)
        }.apply()
        session.value = s
    }
}

object Api {
    val http: OkHttpClient = OkHttpClient.Builder()
        .connectTimeout(5, TimeUnit.SECONDS)
        .readTimeout(120, TimeUnit.SECONDS)
        .writeTimeout(10, TimeUnit.MINUTES)
        .addInterceptor { chain ->
            val req = chain.request()
            val s = Auth.session.value
            val b = req.newBuilder().header("User-Agent", "NekoCloud-Android/0.1")
            if (s != null && req.url.toString().startsWith(s.server)) b.header("Authorization", "Bearer ${s.token}")
            chain.proceed(b.build())
        }
        .build()

    private val s get() = Auth.session.value ?: throw ApiException("請先登入", 401)

    fun url(path: String, vararg q: Pair<String, String?>): HttpUrl {
        val b = "${s.server}/api$path".toHttpUrl().newBuilder()
        q.forEach { (k, v) -> if (v != null) b.addQueryParameter(k, v) }
        return b.build()
    }

    fun thumbUrl(id: String) = "${s.server}/api/photos/$id/thumb"
    fun originalUrl(id: String) = "${s.server}/api/photos/$id/original"
    fun downloadUrl(lib: String, path: String) = url("/files/download", "lib" to lib, "path" to path).toString()

    private fun check(r: Response): Response {
        if (r.isSuccessful) return r
        val msg = r.body.string().let { b -> runCatching { json.decodeFromString<JsonObject>(b)["error"]?.jsonPrimitive?.content }.getOrNull() }
        r.close()
        if (r.code == 401) Auth.set(null)
        throw ApiException(msg ?: "伺服器回應 ${r.code}", r.code)
    }

    suspend fun call(req: Request): Response = withContext(Dispatchers.IO) {
        try { check(http.newCall(req).execute()) } catch (e: ApiException) { throw e } catch (e: IOException) { throw ApiException("連不上 NAS：${e.message}") }
    }

    suspend inline fun <reified T> get(path: String, vararg q: Pair<String, String?>): T {
        val r = call(Request.Builder().url(url(path, *q)).build())
        return withContext(Dispatchers.IO) { r.use { json.decodeFromString<T>(it.body.string()) } }
    }

    private val JSON = "application/json".toMediaType()
    suspend fun send(method: String, path: String, body: JsonObject? = null, vararg q: Pair<String, String?>) {
        val rb: RequestBody? = body?.toString()?.toRequestBody(JSON) ?: if (method == "POST" || method == "PUT") ByteArray(0).toRequestBody() else null
        call(Request.Builder().url(url(path, *q)).method(method, rb).build()).close()
    }

    suspend fun login(server: String, user: String, password: String): Session = withContext(Dispatchers.IO) {
        val base = normalizeServer(server)
        val body = buildJsonObject { put("username", user); put("password", password) }.toString().toRequestBody(JSON)
        val r = try { http.newCall(Request.Builder().url("$base/api/login").post(body).build()).execute() } catch (e: IOException) { android.util.Log.w("Neko", "login", e); throw ApiException("連不上 $base（${e.message}）") }
        r.use {
            val text = it.body.string()
            if (!it.isSuccessful) throw ApiException(runCatching { json.decodeFromString<JsonObject>(text)["error"]?.jsonPrimitive?.content }.getOrNull() ?: "登入失敗（${it.code}）")
            val lr = json.decodeFromString<LoginReply>(text)
            Session(base, lr.token, lr.user.username)
        }
    }

    suspend fun reachable(): Boolean = runCatching { call(Request.Builder().url(url("/health")).build()).close(); true }.getOrDefault(false)

    // ---- photos ----
    suspend fun timeline(cursor: String?, kind: String? = null, fav: Boolean = false, q: String? = null, lib: String? = null, dir: String? = null, person: String? = null, place: String? = null) =
        get<Timeline>("/photos/timeline", "cursor" to cursor, "kind" to kind, "fav" to (if (fav) "1" else null), "q" to q, "lib" to lib, "dir" to dir, "person" to person, "place" to place, "limit" to "300")
    suspend fun months() = get<List<Month>>("/photos/months")
    suspend fun search(q: String) = get<SearchResult>("/photos/search", "q" to q)
    suspend fun memories() = get<List<Memory>>("/photos/memories")
    suspend fun duplicates() = get<Duplicates>("/photos/duplicates").groups
    fun motionUrl(id: String) = "${s.server}/api/photos/$id/motion"
    suspend fun people() = get<People>("/people")
    fun faceUrl(id: String) = "${s.server}/api/people/$id/face"
    suspend fun renamePerson(id: String, name: String) = send("PUT", "/people/$id", buildJsonObject { put("name", name) })
    suspend fun hidePerson(id: String, hidden: Boolean) = send("PUT", "/people/$id", buildJsonObject { put("hidden", hidden) })
    suspend fun mergePerson(id: String, into: String) = send("POST", "/people/$id/merge", buildJsonObject { put("into", into) })
    suspend fun renameAlbum(id: String, name: String) = send("PUT", "/albums/$id", buildJsonObject { put("name", name) })
    suspend fun users() = get<List<String>>("/users")
    suspend fun addMember(album: String, user: String) = send("POST", "/albums/$album/members", buildJsonObject { put("username", user) })
    suspend fun removeMember(album: String, user: String) = send("DELETE", "/albums/$album/members/$user")
    suspend fun shares() = get<List<Share>>("/shares")
    suspend fun deleteShare(token: String) = send("DELETE", "/shares/$token")
    /** Creates a public link for an album or a set of photos; returns its full URL. */
    suspend fun createShare(albumId: String? = null, ids: Collection<String> = emptyList(), title: String? = null, days: Int = 0): String {
        val body = buildJsonObject {
            if (albumId != null) put("albumId", albumId) else putJsonArray("ids") { ids.forEach { add(it) } }
            if (title != null) put("title", title)
            if (days > 0) put("days", days)
        }
        val r = call(Request.Builder().url(url("/shares")).post(body.toString().toRequestBody(JSON)).build())
        val path = withContext(Dispatchers.IO) { r.use { json.decodeFromString<Share>(it.body.string()).path } }
        return s.server + path
    }
    fun shareUrl(sh: Share) = s.server + sh.path
    suspend fun places() = get<Timeline>("/photos/places").assets
    suspend fun deleted() = get<Timeline>("/photos/deleted").assets
    suspend fun favoriteIds(): Set<String> = get<List<String>>("/photos/favorites").toSet()
    suspend fun setFavorite(id: String, on: Boolean) = send(if (on) "PUT" else "DELETE", "/photos/$id/favorite")
    suspend fun deletePhoto(id: String, permanent: Boolean = false) = send("DELETE", "/photos/$id", null, "permanent" to (if (permanent) "1" else null))
    suspend fun restorePhoto(id: String) = send("POST", "/photos/$id/restore")
    suspend fun albums() = get<List<Album>>("/albums")
    suspend fun collections() = get<Collections>("/photos/collections")
    suspend fun album(id: String) = get<AlbumDetail>("/albums/$id")
    suspend fun createAlbum(name: String): String {
        val r = call(Request.Builder().url(url("/albums")).post(buildJsonObject { put("name", name) }.toString().toRequestBody(JSON)).build())
        return withContext(Dispatchers.IO) { r.use { json.decodeFromString<JsonObject>(it.body.string())["id"]!!.jsonPrimitive.content } }
    }
    suspend fun deleteAlbum(id: String) = send("DELETE", "/albums/$id")
    suspend fun addToAlbum(id: String, ids: Collection<String>) = send("POST", "/albums/$id/assets", buildJsonObject { putJsonArray("ids") { ids.forEach { add(it) } } })
    suspend fun removeFromAlbum(id: String, asset: String) = send("DELETE", "/albums/$id/assets/$asset")

    // ---- files ----
    suspend fun libraries() = get<List<Library>>("/libraries")
    suspend fun list(lib: String, path: String) = get<Listing>("/files", "lib" to lib, "path" to path).entries
    suspend fun mkdir(lib: String, path: String) = send("POST", "/files/mkdir", buildJsonObject { put("lib", lib); put("path", path) })
    suspend fun move(lib: String, from: String, to: String) = send("POST", "/files/move", buildJsonObject { put("lib", lib); put("from", from); put("to", to) })
    suspend fun deleteFile(lib: String, path: String) = send("DELETE", "/files", null, "lib" to lib, "path" to path)

    /** Uploads a stream; returns false when the server already has that path (409) and overwrite is off. */
    suspend fun upload(lib: String, path: String, body: RequestBody, mtimeMs: Long?, overwrite: Boolean = false): Boolean {
        val req = Request.Builder().url(url("/files/upload", "lib" to lib, "path" to path, "overwrite" to if (overwrite) "1" else "0"))
            .put(body).apply { if (mtimeMs != null) header("X-Mtime", mtimeMs.toString()) }.build()
        return try { call(req).close(); true } catch (e: ApiException) { if (e.code == 409) false else throw e }
    }

    // ---- backup devices (nekod applies the path rule) ----
    suspend fun putDevice(id: String, name: String, library: String, folder: String, byMonth: Boolean, rename: Boolean) =
        send("PUT", "/backup/devices/$id", buildJsonObject {
            put("name", name); put("platform", "android"); put("library", library); put("folder", folder); put("byMonth", byMonth); put("rename", rename)
        })

    /** Which of these (source, size) files the NAS already has from this device. */
    suspend fun backupCheck(id: String, items: List<Pair<String, Long>>): List<Boolean> {
        val body = buildJsonObject { putJsonArray("items") { items.forEach { (s, n) -> add(buildJsonObject { put("source", s); put("size", n) }) } } }
        val r = call(Request.Builder().url(url("/backup/devices/$id/check")).post(body.toString().toRequestBody(JSON)).build())
        return withContext(Dispatchers.IO) { r.use { json.decodeFromString<JsonObject>(it.body.string())["done"]!!.jsonArray.map { v -> v.jsonPrimitive.boolean } } }
    }

    suspend fun backupUpload(id: String, source: String, name: String, body: RequestBody, takenMs: Long) {
        val taken = java.time.OffsetDateTime.ofInstant(java.time.Instant.ofEpochMilli(takenMs), java.time.ZoneId.systemDefault())
            .truncatedTo(java.time.temporal.ChronoUnit.SECONDS).format(java.time.format.DateTimeFormatter.ISO_OFFSET_DATE_TIME)
        call(Request.Builder().url(url("/backup/devices/$id/upload", "source" to source, "name" to name)).put(body)
            .header("X-Taken", taken).header("X-Mtime", takenMs.toString()).build()).close()
    }

    suspend fun downloadTo(lib: String, path: String, dest: File) = withContext(Dispatchers.IO) {
        val r = call(Request.Builder().url(downloadUrl(lib, path)).build())
        dest.parentFile?.mkdirs()
        val tmp = File(dest.path + ".part")
        r.use { resp -> tmp.outputStream().use { resp.body.byteStream().copyTo(it) } }
        tmp.renameTo(dest)
        dest
    }

    suspend fun downloadOriginal(a: Asset, dest: File) = withContext(Dispatchers.IO) {
        val r = call(Request.Builder().url(originalUrl(a.id)).build())
        dest.parentFile?.mkdirs()
        r.use { resp -> dest.outputStream().use { resp.body.byteStream().copyTo(it) } }
        dest
    }
}

fun fmtBytes(n: Long): String {
    val u = listOf("B", "KB", "MB", "GB", "TB")
    var v = n.toDouble(); var i = 0
    while (v >= 1024 && i < u.size - 1) { v /= 1024; i++ }
    return if (i == 0) "$n B" else String.format("%.1f %s", v, u[i])
}

private val WEEK = listOf("一", "二", "三", "四", "五", "六", "日")
fun dayLabel(d: LocalDate?, today: LocalDate = LocalDate.now()): String = when {
    d == null -> "日期不明"
    d == today -> "今天"
    d == today.minusDays(1) -> "昨天"
    d.year == today.year -> "${d.monthValue}月${d.dayOfMonth}日"
    else -> "${d.year}年${d.monthValue}月${d.dayOfMonth}日"
}
fun weekday(d: LocalDate) = "星期" + WEEK[d.dayOfWeek.value - 1]
fun fullDate(d: LocalDate) = "${d.year}年${d.monthValue}月${d.dayOfMonth}日 ${weekday(d)}"
fun shortDate(s: String) = runCatching { OffsetDateTime.parse(s).let { "${it.monthValue}月${it.dayOfMonth}日" } }.getOrDefault("")
fun fmtDuration(ms: Long?): String { val t = (ms ?: 0) / 1000; return "%d:%02d".format(t / 60, t % 60) }
