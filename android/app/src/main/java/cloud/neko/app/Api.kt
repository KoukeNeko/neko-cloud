package cloud.neko.app

import android.content.Context
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonPrimitive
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
import java.util.concurrent.TimeUnit

class ApiException(message: String, val code: Int = 0) : IOException(message)

val json = Json { ignoreUnknownKeys = true; explicitNulls = false; coerceInputValues = true }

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
        val b = "${s.server}${NekoRules.API_PREFIX}$path".toHttpUrl().newBuilder()
        q.forEach { (k, v) -> if (v != null) b.addQueryParameter(k, v) }
        return b.build()
    }

    fun thumbUrl(id: String) = "${s.server}${NekoRules.API_PREFIX}${ApiPaths.photoThumb(id)}"
    fun originalUrl(id: String) = "${s.server}${NekoRules.API_PREFIX}${ApiPaths.photoOriginal(id)}"
    fun downloadUrl(lib: String, path: String) = url(ApiPaths.FILE_DOWNLOAD, "lib" to lib, "path" to path).toString()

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
        val r = try { http.newCall(Request.Builder().url("$base${NekoRules.API_PREFIX}${ApiPaths.LOGIN}").post(body).build()).execute() } catch (e: IOException) { android.util.Log.w("Neko", "login", e); throw ApiException("連不上 $base（${e.message}）") }
        r.use {
            val text = it.body.string()
            if (!it.isSuccessful) throw ApiException(runCatching { json.decodeFromString<JsonObject>(text)["error"]?.jsonPrimitive?.content }.getOrNull() ?: "登入失敗（${it.code}）")
            val lr = json.decodeFromString<LoginReply>(text)
            Session(base, lr.token, lr.user.username)
        }
    }

    suspend fun reachable(): Boolean = runCatching { call(Request.Builder().url(url(ApiPaths.HEALTH)).build()).close(); true }.getOrDefault(false)

    // ---- photos ----
    suspend fun timeline(cursor: String?, kind: String? = null, fav: Boolean = false, q: String? = null, lib: String? = null, dir: String? = null, person: String? = null, place: String? = null) =
        get<Timeline>(ApiPaths.PHOTOS_TIMELINE, "cursor" to cursor, "kind" to kind, "fav" to (if (fav) "1" else null), "q" to q, "lib" to lib, "dir" to dir, "person" to person, "place" to place, "limit" to NekoRules.DEFAULT_TIMELINE_LIMIT.toString())
    suspend fun months() = get<List<Month>>(ApiPaths.PHOTOS_MONTHS)
    suspend fun search(q: String) = get<SearchResult>(ApiPaths.PHOTOS_SEARCH, "q" to q)
    suspend fun memories() = get<List<Memory>>(ApiPaths.PHOTOS_MEMORIES)
    suspend fun duplicates() = get<Duplicates>(ApiPaths.PHOTOS_DUPLICATES).groups
    fun motionUrl(id: String) = "${s.server}${NekoRules.API_PREFIX}${ApiPaths.photoMotion(id)}"
    suspend fun people() = get<People>(ApiPaths.PEOPLE)
    fun faceUrl(id: String) = "${s.server}${NekoRules.API_PREFIX}${ApiPaths.personFace(id)}"
    suspend fun renamePerson(id: String, name: String) = send("PUT", ApiPaths.personUpdate(id), buildJsonObject { put("name", name) })
    suspend fun hidePerson(id: String, hidden: Boolean) = send("PUT", ApiPaths.personUpdate(id), buildJsonObject { put("hidden", hidden) })
    suspend fun mergePerson(id: String, into: String) = send("POST", ApiPaths.personMerge(id), buildJsonObject { put("into", into) })
    suspend fun renameAlbum(id: String, name: String) = send("PUT", ApiPaths.albumRename(id), buildJsonObject { put("name", name) })
    suspend fun users() = get<List<String>>(ApiPaths.USERS)
    suspend fun addMember(album: String, user: String) = send("POST", ApiPaths.albumAddMember(album), buildJsonObject { put("username", user) })
    suspend fun removeMember(album: String, user: String) = send("DELETE", ApiPaths.albumRemoveMember(album, user))
    suspend fun shares() = get<List<Share>>(ApiPaths.SHARES)
    suspend fun deleteShare(token: String) = send("DELETE", ApiPaths.shareDelete(token))
    /** Creates a public link for an album or a set of photos; returns its full URL. */
    suspend fun createShare(albumId: String? = null, ids: Collection<String> = emptyList(), title: String? = null, days: Int = 0): String {
        val body = buildJsonObject {
            if (albumId != null) put("albumId", albumId) else putJsonArray("ids") { ids.forEach { add(it) } }
            if (title != null) put("title", title)
            if (days > 0) put("days", days)
        }
        val r = call(Request.Builder().url(url(ApiPaths.SHARE_CREATE)).post(body.toString().toRequestBody(JSON)).build())
        val path = withContext(Dispatchers.IO) { r.use { json.decodeFromString<Share>(it.body.string()).path } }
        return s.server + path
    }
    fun shareUrl(sh: Share) = s.server + sh.path
    suspend fun places() = get<Timeline>(ApiPaths.PHOTOS_PLACES).assets
    suspend fun deleted() = get<Timeline>(ApiPaths.PHOTOS_DELETED).assets
    suspend fun favoriteIds(): Set<String> = get<List<String>>(ApiPaths.PHOTOS_FAVORITES).toSet()
    suspend fun setFavorite(id: String, on: Boolean) = send(if (on) "PUT" else "DELETE", if (on) ApiPaths.photoFavoritePut(id) else ApiPaths.photoFavoriteDelete(id))
    suspend fun deletePhoto(id: String, permanent: Boolean = false) = send("DELETE", ApiPaths.photoDelete(id), null, "permanent" to (if (permanent) "1" else null))
    suspend fun restorePhoto(id: String) = send("POST", ApiPaths.photoRestore(id))
    suspend fun albums() = get<List<Album>>(ApiPaths.ALBUMS)
    suspend fun collections() = get<Collections>(ApiPaths.PHOTOS_COLLECTIONS)
    suspend fun album(id: String) = get<AlbumDetail>(ApiPaths.album(id))
    suspend fun createAlbum(name: String): String {
        val r = call(Request.Builder().url(url(ApiPaths.ALBUM_CREATE)).post(buildJsonObject { put("name", name) }.toString().toRequestBody(JSON)).build())
        return withContext(Dispatchers.IO) { r.use { json.decodeFromString<IdReply>(it.body.string()).id } }
    }
    suspend fun deleteAlbum(id: String) = send("DELETE", ApiPaths.albumDelete(id))
    suspend fun addToAlbum(id: String, ids: Collection<String>) = send("POST", ApiPaths.albumAddAssets(id), buildJsonObject { putJsonArray("ids") { ids.forEach { add(it) } } })
    suspend fun removeFromAlbum(id: String, asset: String) = send("DELETE", ApiPaths.albumRemoveAsset(id, asset))

    // ---- files ----
    suspend fun libraries() = get<List<Library>>(ApiPaths.LIBRARIES)
    suspend fun libraryMembers(id: String) = get<LibraryMembers>(ApiPaths.libraryMembers(id))
    suspend fun putLibraryMember(id: String, user: String, canEdit: Boolean) = send("PUT", ApiPaths.libraryMemberPut(id), buildJsonObject { put("username", user); put("canEdit", canEdit) })
    suspend fun removeLibraryMember(id: String, userId: String) = send("DELETE", ApiPaths.libraryMemberDelete(id, userId))
    suspend fun list(lib: String, path: String) = get<Listing>(ApiPaths.FILES, "lib" to lib, "path" to path).entries
    suspend fun mkdir(lib: String, path: String) = send("POST", ApiPaths.FILE_MKDIR, buildJsonObject { put("lib", lib); put("path", path) })
    suspend fun move(lib: String, from: String, to: String) = send("POST", ApiPaths.FILE_MOVE, buildJsonObject { put("lib", lib); put("from", from); put("to", to) })
    suspend fun deleteFile(lib: String, path: String) = send("DELETE", ApiPaths.FILE_DELETE, null, "lib" to lib, "path" to path)

    /** Uploads a stream; returns false when the server already has that path (409) and overwrite is off. */
    suspend fun upload(lib: String, path: String, body: RequestBody, mtimeMs: Long?, overwrite: Boolean = false): Boolean {
        val req = Request.Builder().url(url(ApiPaths.FILE_UPLOAD, "lib" to lib, "path" to path, "overwrite" to if (overwrite) "1" else "0"))
            .put(body).apply { if (mtimeMs != null) header("X-Mtime", mtimeMs.toString()) }.build()
        return try { call(req).close(); true } catch (e: ApiException) { if (e.code == 409) false else throw e }
    }

    // ---- backup devices (nekod applies the path rule) ----
    suspend fun putDevice(id: String, name: String, library: String, folder: String, byMonth: Boolean, rename: Boolean) =
        send("PUT", ApiPaths.backupDevicePut(id), buildJsonObject {
            put("name", name); put("platform", "android"); put("library", library); put("folder", folder); put("byMonth", byMonth); put("rename", rename)
        })

    /** Which of these (source, size) files the NAS already has from this device. */
    suspend fun backupCheck(id: String, items: List<Pair<String, Long>>): List<Boolean> {
        val body = buildJsonObject { putJsonArray("items") { items.forEach { (s, n) -> add(buildJsonObject { put("source", s); put("size", n) }) } } }
        val r = call(Request.Builder().url(url(ApiPaths.backupCheck(id))).post(body.toString().toRequestBody(JSON)).build())
        return withContext(Dispatchers.IO) { r.use { json.decodeFromString<BackupCheckReply>(it.body.string()).done } }
    }

    suspend fun backupUpload(id: String, source: String, name: String, body: RequestBody, takenMs: Long) {
        val taken = java.time.OffsetDateTime.ofInstant(java.time.Instant.ofEpochMilli(takenMs), java.time.ZoneId.systemDefault())
            .truncatedTo(java.time.temporal.ChronoUnit.SECONDS).format(java.time.format.DateTimeFormatter.ISO_OFFSET_DATE_TIME)
        call(Request.Builder().url(url(ApiPaths.backupUpload(id), "source" to source, "name" to name)).put(body)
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
