package cloud.neko.app

import android.content.Context
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.encodeToJsonElement
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonArray
import kotlinx.serialization.json.add
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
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

/** Holds the signed-in session; stored in app-private prefs, sealed with a Keystore key so backups and device transfers carry no usable token. */
object Auth {
    val session = MutableStateFlow<Session?>(null)
    private lateinit var ctx: Context
    private val prefs get() = ctx.getSharedPreferences("neko", Context.MODE_PRIVATE)

    fun init(c: Context) {
        ctx = c.applicationContext
        val stored = prefs.getString("session", null)
        session.value = stored?.let { Vault.open(it) }?.let { runCatching { json.decodeFromString<Session>(it) }.getOrNull() }
        if (stored != null && !stored.startsWith(Vault.PREFIX)) set(session.value) // migrate a legacy plaintext session
    }
    val lastServer: String get() = prefs.getString("lastServer", "") ?: ""
    fun set(s: Session?) {
        prefs.edit().apply {
            if (s == null) remove("session") else putString("session", Vault.seal(json.encodeToString(Session.serializer(), s))).putString("lastServer", s.server)
        }.apply()
        Route.lan = null
        session.value = s
    }
}

/** AES-GCM with a non-exportable Android Keystore key. */
private object Vault {
    const val PREFIX = "v1:"
    private const val ALIAS = "neko-session"
    private fun key(): javax.crypto.SecretKey {
        val ks = java.security.KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey(ALIAS, null) as? javax.crypto.SecretKey)?.let { return it }
        val p = android.security.keystore.KeyProperties.PURPOSE_ENCRYPT or android.security.keystore.KeyProperties.PURPOSE_DECRYPT
        return javax.crypto.KeyGenerator.getInstance("AES", "AndroidKeyStore").apply {
            init(android.security.keystore.KeyGenParameterSpec.Builder(ALIAS, p)
                .setBlockModes(android.security.keystore.KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(android.security.keystore.KeyProperties.ENCRYPTION_PADDING_NONE).build())
        }.generateKey()
    }
    private val b64 = java.util.Base64.getEncoder()
    fun seal(plain: String): String {
        val c = javax.crypto.Cipher.getInstance("AES/GCM/NoPadding").apply { init(javax.crypto.Cipher.ENCRYPT_MODE, key()) }
        return PREFIX + b64.encodeToString(c.iv) + ":" + b64.encodeToString(c.doFinal(plain.toByteArray()))
    }
    /** Legacy plaintext passes through; anything that fails to decrypt (e.g. restored onto a new phone) reads as signed out. */
    fun open(stored: String): String? = if (!stored.startsWith(PREFIX)) stored else runCatching {
        val (iv, ct) = stored.removePrefix(PREFIX).split(':').map { java.util.Base64.getDecoder().decode(it) }
        javax.crypto.Cipher.getInstance("AES/GCM/NoPadding").apply {
            init(javax.crypto.Cipher.DECRYPT_MODE, key(), javax.crypto.spec.GCMParameterSpec(128, iv))
        }.doFinal(ct).decodeToString()
    }.getOrNull()
}

/**
 * Home-network shortcut. URLs are always built from the saved (WAN) server; while [lan] is set, the
 * interceptor sends them to the LAN address instead. [lan] is only set after the LAN host proves it holds
 * this session, so the token never goes over cleartext to a look-alike host on someone else's Wi-Fi.
 */
object Route {
    @Volatile var lan: String? = null
    private val quick = OkHttpClient.Builder().connectTimeout(450, TimeUnit.MILLISECONDS).readTimeout(800, TimeUnit.MILLISECONDS).build()

    private fun hex(b: ByteArray) = b.joinToString("") { "%02x".format(it) }
    fun proofFor(token: String, nonce: String): Pair<String, String> {
        val th = hex(java.security.MessageDigest.getInstance("SHA-256").digest(token.toByteArray()))
        val mac = javax.crypto.Mac.getInstance("HmacSHA256").apply { init(javax.crypto.spec.SecretKeySpec(th.toByteArray(), "HmacSHA256")) }
        return th.take(16) to hex(mac.doFinal(nonce.toByteArray()))
    }

    /** The WAN address a proven server offers, if it is new and safe to switch to (renamed Funnel, new domain). */
    fun adoptWan(current: String, offered: String): String? {
        if (offered.isBlank()) return null
        val next = normalizeServer(offered)
        val host = next.toHttpUrlOrNull()?.host ?: return null
        return next.takeIf { it != current && (it.startsWith("https://") || isLocalHost(host)) }
    }

    /** Re-checks which route to use; call on start and whenever the network changes. */
    suspend fun refresh() = withContext(Dispatchers.IO) {
        val s = Auth.session.value
        // http:// servers are LAN-only pairings (cleartext rule), so they can also learn a WAN address.
        val probe = s?.lanServer?.ifEmpty { s.server.takeIf { it.startsWith("http://") } }
        if (s == null || probe == null) { lan = null; return@withContext }
        val nonce = hex(ByteArray(16).also { java.security.SecureRandom().nextBytes(it) })
        val (key, want) = proofFor(s.token, nonce)
        val health = runCatching {
            val url = "$probe${NekoRules.API_PREFIX}${ApiPaths.HEALTH}".toHttpUrl().newBuilder().addQueryParameter("key", key).addQueryParameter("nonce", nonce).build()
            quick.newCall(Request.Builder().url(url).build()).execute().use { if (it.isSuccessful) json.decodeFromString<HealthStatus>(it.body.string()) else null }
        }.getOrNull()
        if (health == null || health.proof != want || Auth.session.value != s) { lan = null; return@withContext }
        val next = adoptWan(s.server, health.wan)
        // Saving re-emits the session, which runs refresh() again against the new WAN.
        if (next != null) { Auth.set(s.copy(server = next, lanServer = s.lanServer.ifEmpty { s.server })); return@withContext }
        lan = probe.takeIf { it != s.server }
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
            val url = req.url.toString()
            if (s != null && url.startsWith(s.server)) {
                b.header("Authorization", "Bearer ${s.token}")
                val lan = Route.lan
                if (lan != null) {
                    try {
                        return@addInterceptor chain.proceed(b.url(lan + url.removePrefix(s.server)).build())
                    } catch (e: IOException) {
                        Route.lan = null // left home: fall back to WAN from now on
                        if (req.body?.isOneShot() == true) throw e
                    }
                    b.url(url)
                }
            }
            // Cleartext only inside the home network; a public host over http:// would expose the token and photos.
            if (!req.url.isHttps && !isLocalHost(req.url.host)) throw IOException("拒絕以未加密的 http:// 連線外網位址，請改用 https://")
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

    /** POSTs JSON before sign-in (login and pairing) and decodes the reply, turning server errors into readable messages. */
    private suspend inline fun <reified T> postPublic(base: String, path: String, body: JsonObject): T = withContext(Dispatchers.IO) {
        val r = try { http.newCall(Request.Builder().url("$base${NekoRules.API_PREFIX}$path").post(body.toString().toRequestBody(JSON)).build()).execute() } catch (e: IOException) { android.util.Log.w("Neko", path, e); throw ApiException("連不上 $base（${e.message}）") }
        r.use {
            val text = it.body.string()
            if (!it.isSuccessful) throw ApiException(runCatching { json.decodeFromString<JsonObject>(text)["error"]?.jsonPrimitive?.content }.getOrNull() ?: "伺服器回應 ${it.code}", it.code)
            json.decodeFromString<T>(text)
        }
    }

    private val device get() = buildJsonObject { put("deviceName", android.os.Build.MODEL); put("platform", "android") }

    suspend fun login(server: String, user: String, password: String): Session {
        val base = normalizeServer(server)
        val lr = postPublic<LoginReply>(base, ApiPaths.LOGIN, JsonObject(device + buildJsonObject { put("username", user); put("password", password) }))
        return Session(base, lr.token, lr.user.username, lr.serverId, lr.lanServer)
    }

    /** Result of claiming or polling a pairing link: signed in, or waiting for approval on the web. */
    sealed interface Pairing {
        data class Done(val session: Session) : Pairing
        data class Waiting(val base: String, val link: PairLink, val id: String, val verifyCode: String, val pollToken: String) : Pairing
    }

    private fun pairResult(base: String, link: PairLink, r: PairClaimReply): Pairing = when (r.status) {
        "approved" -> {
            val wan = r.wanServer.ifEmpty { link.wan }
            val lan = r.lanServer.ifEmpty { link.lan }
            // Save WAN as the canonical address; Route switches to LAN while at home.
            Pairing.Done(Session(wan.ifEmpty { lan }, r.token ?: throw ApiException("伺服器未回傳登入憑證"), r.user?.username.orEmpty(), r.serverId, lan))
        }
        "pending" -> Pairing.Waiting(base, link, r.id, r.verifyCode, r.pollToken.orEmpty())
        "rejected" -> throw ApiException("配對請求已在網頁上被拒絕")
        "expired" -> throw ApiException("配對碼已過期，請在網頁重新產生")
        else -> throw ApiException("未知的配對狀態：${r.status}")
    }

    /** Claims a nekocloud://pair link (from the QR code), trying the home address first. */
    suspend fun claimPair(raw: String): Pairing {
        val link = parsePairUri(raw) ?: throw ApiException("這不是 Neko Cloud 的配對 QR Code，請在網頁重新產生")
        val base = if (link.lan.isNotEmpty() && (link.wan.isEmpty() || answers(link.lan))) link.lan else link.wan
        return pairResult(base, link, postPublic(base, ApiPaths.PAIR_CLAIM, JsonObject(device + buildJsonObject { put("code", link.code) })))
    }

    /** A still-pending poll reply carries no id/pollToken, so keep the ones from the claim. */
    suspend fun pollPair(w: Pairing.Waiting): Pairing =
        pairResult(w.base, w.link, postPublic(w.base, ApiPaths.PAIR_POLL, buildJsonObject { put("id", w.id); put("pollToken", w.pollToken) }))
            .let { if (it is Pairing.Waiting) w else it }

    private suspend fun answers(base: String) = withContext(Dispatchers.IO) {
        runCatching {
            OkHttpClient.Builder().connectTimeout(450, TimeUnit.MILLISECONDS).readTimeout(800, TimeUnit.MILLISECONDS).build()
                .newCall(Request.Builder().url("$base${NekoRules.API_PREFIX}${ApiPaths.HEALTH}").build()).execute().use { it.isSuccessful }
        }.getOrDefault(false)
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
        return shareUrl(withContext(Dispatchers.IO) { r.use { json.decodeFromString<Share>(it.body.string()) } })
    }
    // url: the server's public link (Funnel/WAN), so it works for people outside the LAN; older servers omit it.
    fun shareUrl(sh: Share) = sh.url.ifEmpty { s.server + sh.path }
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

    /**
     * PUTs a file of [size] bytes (-1 when unknown) to an upload call; body(from, len) is that byte range of it.
     * Proxies such as Cloudflare refuse a body over 100 MB, so a larger file goes up in chunks the server stages,
     * and the last one goes to the call, whose URL [target] builds with the given &part= id.
     */
    private suspend fun putFile(target: (part: String?) -> HttpUrl, size: Long, headers: Map<String, String>, body: (from: Long, len: Long) -> RequestBody): Response {
        fun req(u: HttpUrl, b: RequestBody) = Request.Builder().url(u).put(b).apply { headers.forEach { (k, v) -> header(k, v) } }.build()
        val chunk = NekoRules.UPLOAD_CHUNK_BYTES
        if (size <= chunk) return call(req(target(null), body(0, size)))
        val part = java.util.UUID.randomUUID().toString()
        var at = 0L
        while (at + chunk < size) {
            call(req(url(ApiPaths.uploadPart(part), "offset" to at.toString()), body(at, chunk))).close()
            at += chunk
        }
        return call(req(target(part), body(at, size - at)))
    }

    /** Uploads a file (see [putFile]); returns false when the server already has that path (409) and overwrite is off. */
    suspend fun upload(lib: String, path: String, size: Long, mtimeMs: Long?, overwrite: Boolean = false, body: (from: Long, len: Long) -> RequestBody): Boolean {
        val headers = if (mtimeMs != null) mapOf("X-Mtime" to mtimeMs.toString()) else emptyMap()
        return try {
            putFile({ part -> url(ApiPaths.FILE_UPLOAD, "lib" to lib, "path" to path, "overwrite" to if (overwrite) "1" else "0", "part" to part) }, size, headers, body).close()
            true
        } catch (e: ApiException) { if (e.code == 409) false else throw e }
    }

    // ---- backup devices (nekod applies the path rule) ----
    suspend fun putDevice(id: String, name: String, library: String, folder: String, byMonth: Boolean, rename: Boolean) =
        send("PUT", ApiPaths.backupDevicePut(id), buildJsonObject {
            put("name", name); put("platform", "android"); put("library", library); put("folder", folder); put("byMonth", byMonth); put("rename", rename)
        })

    /** Which of these (source, size) files the NAS already has from this device. */
    suspend fun backupCheck(id: String, items: List<Pair<String, Long>>): List<Boolean> =
        checkBackup(id, items.map { (source, size) -> BackupCheckItem(source, size) }, verify = false).done

    suspend fun verifyBackup(id: String, items: List<BackupCheckItem>): List<Boolean> {
        val reply = checkBackup(id, items, verify = true)
        if (!reply.verified || reply.done.size != items.size) {
            throw ApiException("NAS 無法驗證備份，請先更新 NAS")
        }
        return reply.done
    }

    private suspend fun checkBackup(id: String, items: List<BackupCheckItem>, verify: Boolean): BackupCheckReply {
        val body = buildJsonObject {
            if (verify) put("verify", true)
            put("items", json.encodeToJsonElement(items))
        }
        val r = call(Request.Builder().url(url(ApiPaths.backupCheck(id))).post(body.toString().toRequestBody(JSON)).build())
        return withContext(Dispatchers.IO) { r.use { json.decodeFromString<BackupCheckReply>(it.body.string()) } }
    }

    suspend fun backupUpload(id: String, source: String, name: String, size: Long, takenMs: Long, body: (from: Long, len: Long) -> RequestBody) {
        val taken = java.time.OffsetDateTime.ofInstant(java.time.Instant.ofEpochMilli(takenMs), java.time.ZoneId.systemDefault())
            .truncatedTo(java.time.temporal.ChronoUnit.SECONDS).format(java.time.format.DateTimeFormatter.ISO_OFFSET_DATE_TIME)
        putFile({ part -> url(ApiPaths.backupUpload(id), "source" to source, "name" to name, "part" to part) }, size,
            mapOf("X-Taken" to taken, "X-Mtime" to takenMs.toString()), body).close()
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
