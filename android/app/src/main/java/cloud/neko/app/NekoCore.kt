// GENERATED FROM shared/contract.json — DO NOT EDIT BY HAND. Run `node shared/gen.mjs`.
@file:Suppress("unused")

package cloud.neko.app

import kotlinx.serialization.Serializable
import java.time.LocalDate
import java.time.OffsetDateTime
import java.time.ZoneId

/** Shared business rules and protocol limits from shared/contract.json. */
object NekoRules {
    const val API_PREFIX = "/api"
    const val DEVICE_NAME_MAX_LEN = 64
    const val DEVICE_NAME_FORBIDDEN_CHARS = "/\\:*?\"<>|"
    const val DEVICE_NAME_FORBIDDEN_PREFIX = "."
    const val MOBILE_BACKUP_PREFIX = "手機備份"
    const val DESKTOP_BACKUP_PREFIX = "電腦備份"
    const val TRASH_DIR = ".neko-trash"
    const val DEFAULT_TIMELINE_LIMIT = 300
    const val MAX_TIMELINE_LIMIT = 500
    const val MAX_BACKUP_CHECK_BATCH = 5000
    const val MAX_SHARE_ASSETS = 5000
    const val UPLOAD_CHUNK_BYTES = 67108864L
    const val ALBUM_NAME_MAX_LEN = 200
    const val PERSON_NAME_MAX_LEN = 100
    const val ASPECT_RATIO_MIN = 0.4
    const val ASPECT_RATIO_MAX = 3.0
    const val ASPECT_RATIO_DEFAULT = 1.3333333333333333
    val IMAGE_EXTENSIONS: Set<String> = setOf(".jpg", ".jpeg", ".png", ".heic", ".heif", ".webp", ".gif", ".tif", ".tiff", ".avif", ".dng", ".arw", ".cr2", ".cr3", ".nef", ".raf")
    val VIDEO_EXTENSIONS: Set<String> = setOf(".mp4", ".mov", ".m4v", ".mkv", ".avi", ".webm")
}

/** Authoritative REST API paths (relative to /api). */
object ApiPaths {
    const val HEALTH = "/health"
    const val SERVER_UPDATE_STATUS = "/admin/updates"
    const val SERVER_UPDATE_APPLY = "/admin/updates"
    const val SETUP_STATUS = "/setup"
    const val SETUP = "/setup"
    const val LOGIN = "/login"
    const val LOGOUT = "/logout"
    const val ME = "/me"
    const val CHANGE_PASSWORD = "/me/password"
    const val SESSIONS = "/sessions"
    fun sessionDelete(id: String): String = "/sessions/$id"
    const val PAIR_CREATE = "/pair/create"
    fun pairStatus(id: String): String = "/pair/$id"
    fun pairApprove(id: String): String = "/pair/$id/approve"
    fun pairReject(id: String): String = "/pair/$id/reject"
    const val PAIR_CLAIM = "/pair/claim"
    const val PAIR_POLL = "/pair/poll"
    const val LIBRARIES = "/libraries"
    const val LIBRARIES_RESCAN = "/libraries/rescan"
    fun libraryMembers(id: String): String = "/libraries/$id/members"
    fun libraryMemberPut(id: String): String = "/libraries/$id/members"
    fun libraryMemberDelete(id: String, user: String): String = "/libraries/$id/members/$user"
    const val FILES = "/files"
    const val FILE_STAT = "/files/stat"
    const val FILE_DOWNLOAD = "/files/download"
    const val FILE_PREVIEW = "/files/preview"
    const val FILE_ARCHIVE = "/files/archive"
    const val FILE_UPLOAD = "/files/upload"
    fun uploadPart(id: String): String = "/uploads/$id"
    const val FILE_MKDIR = "/files/mkdir"
    const val FILE_MOVE = "/files/move"
    const val FILE_DELETE = "/files"
    const val FILE_SEARCH = "/files/search"
    const val FILE_RECENT = "/files/recent"
    const val FILE_STARRED = "/files/starred"
    const val FILE_STAR = "/files/starred"
    const val FILE_UNSTAR = "/files/starred"
    const val FILE_TRASH = "/files/trash"
    const val FILE_TRASH_EMPTY = "/files/trash"
    const val FILE_RESTORE = "/files/restore"
    const val FILE_COPY = "/files/copy"
    const val FILE_VERSIONS = "/files/versions"
    const val FILE_VERSION_RESTORE = "/files/versions/restore"
    const val FILE_ZIP = "/files/zip"
    const val BACKUP_DEVICES = "/backup/devices"
    fun backupDevice(id: String): String = "/backup/devices/$id"
    fun backupDevicePut(id: String): String = "/backup/devices/$id"
    fun backupDeviceDelete(id: String): String = "/backup/devices/$id"
    fun backupCheck(id: String): String = "/backup/devices/$id/check"
    fun backupUpload(id: String): String = "/backup/devices/$id/upload"
    const val PHOTOS_TIMELINE = "/photos/timeline"
    const val PHOTOS_MONTHS = "/photos/months"
    const val PHOTOS_STATUS = "/photos/status"
    const val PHOTOS_FAVORITES = "/photos/favorites"
    const val PHOTOS_DELETED = "/photos/deleted"
    const val PHOTOS_PLACES = "/photos/places"
    const val PHOTOS_COLLECTIONS = "/photos/collections"
    fun photoFavoritePut(id: String): String = "/photos/$id/favorite"
    fun photoFavoriteDelete(id: String): String = "/photos/$id/favorite"
    fun photoDelete(id: String): String = "/photos/$id"
    fun photoRestore(id: String): String = "/photos/$id/restore"
    fun photo(id: String): String = "/photos/$id"
    fun photoThumb(id: String): String = "/photos/$id/thumb"
    fun photoOriginal(id: String): String = "/photos/$id/original"
    const val PHOTOS_MEMORIES = "/photos/memories"
    const val PHOTOS_DUPLICATES = "/photos/duplicates"
    const val PHOTOS_DUPLICATES_DISMISS = "/photos/duplicates/dismiss"
    const val PHOTOS_SEARCH = "/photos/search"
    fun photoMotion(id: String): String = "/photos/$id/motion"
    fun photoInfo(id: String): String = "/photos/$id/info"
    const val PEOPLE = "/people"
    fun person(id: String): String = "/people/$id"
    fun personUpdate(id: String): String = "/people/$id"
    fun faceAssign(id: String): String = "/faces/$id"
    fun personMerge(id: String): String = "/people/$id/merge"
    fun personFace(id: String): String = "/people/$id/face"
    const val ALBUMS = "/albums"
    const val ALBUM_CREATE = "/albums"
    fun album(id: String): String = "/albums/$id"
    fun albumRename(id: String): String = "/albums/$id"
    fun albumDelete(id: String): String = "/albums/$id"
    fun albumAddAssets(id: String): String = "/albums/$id/assets"
    fun albumRemoveAsset(id: String, asset: String): String = "/albums/$id/assets/$asset"
    fun albumAddMember(id: String): String = "/albums/$id/members"
    fun albumRemoveMember(id: String, user: String): String = "/albums/$id/members/$user"
    const val USERS = "/users"
    const val SHARES = "/shares"
    const val SHARE_CREATE = "/shares"
    fun shareDelete(token: String): String = "/shares/$token"
    fun publicShare(token: String): String = "/s/$token"
    fun publicShareFile(token: String, asset: String, what: String): String = "/s/$token/$asset/$what"
    fun publicShareDownload(token: String): String = "/s/$token/file"
    fun publicSharePreview(token: String): String = "/s/$token/preview"
    fun publicShareArchive(token: String): String = "/s/$token/archive"
    fun publicShareZip(token: String): String = "/s/$token/zip"
    fun publicShareUnlock(token: String): String = "/s/$token/unlock"
    fun shareUpdate(token: String): String = "/shares/$token"
    const val FILE_OPENED = "/files/opened"
    const val FILE_ACTIVITY = "/files/activity"
    const val FILE_MEMBERS = "/files/members"
    const val FILE_MEMBER_ADD = "/files/members"
    const val FILE_MEMBER_REMOVE = "/files/members"
    const val FILES_SHARED_WITH_ME = "/files/shared"
    const val ACTIVITY_FEED = "/activity"
    const val ACTIVITY_RECENT = "/activity/recent"
    const val MUSIC = "/music"
    const val MUSIC_SOURCES = "/music/sources"
    const val MUSIC_ALBUMS = "/music/albums"
    fun musicAlbum(id: String): String = "/music/albums/$id"
    const val MUSIC_ARTISTS = "/music/artists"
    fun musicArtist(id: String): String = "/music/artists/$id"
    const val MUSIC_TRACKS = "/music/tracks"
    fun musicCover(id: String): String = "/music/tracks/$id/cover"
    fun musicStream(id: String): String = "/music/tracks/$id/stream"
    fun musicLyrics(id: String): String = "/music/tracks/$id/lyrics"
    fun musicFavoritePut(id: String): String = "/music/tracks/$id/favorite"
    fun musicFavoriteDelete(id: String): String = "/music/tracks/$id/favorite"
    fun musicPlay(id: String): String = "/music/tracks/$id/play"
    const val PLAYLISTS = "/music/playlists"
    const val PLAYLIST_CREATE = "/music/playlists"
    fun playlist(id: String): String = "/music/playlists/$id"
    fun playlistRename(id: String): String = "/music/playlists/$id"
    fun playlistDelete(id: String): String = "/music/playlists/$id"
    fun playlistAddItems(id: String): String = "/music/playlists/$id/items"
    fun playlistReorder(id: String): String = "/music/playlists/$id/items"
    fun playlistRemoveItem(id: String, item: String): String = "/music/playlists/$id/items/$item"
}

@Serializable
data class User(
    val id: String = "",
    val username: String,
    val isAdmin: Boolean = false,
)

@Serializable
data class Session(
    val server: String,
    val token: String,
    val username: String,
    val serverId: String = "",
    val lanServer: String = "",
)

@Serializable
data class HealthStatus(
    val status: String,
    val version: String = "",
    val serverId: String = "",
    val proof: String = "",
    val wan: String = "",
)

@Serializable
data class ServerUpdateStatus(
    val current: String,
    val latest: String,
    val available: Boolean,
    val ready: Boolean,
    val state: String,
    val target: String,
    val background: String = "",
)

@Serializable
data class SetupStatus(
    val needsSetup: Boolean,
    val version: String = "",
    val requiresToken: Boolean = false,
)

@Serializable
data class LoginReply(
    val token: String,
    val expiresAt: String? = null,
    val user: User,
    val serverId: String = "",
    val lanServer: String = "",
)

@Serializable
data class SessionInfo(
    val id: String,
    val userId: String = "",
    val username: String = "",
    val deviceName: String = "",
    val platform: String = "",
    val lastIp: String = "",
    val via: String = "lan",
    val createdAt: String = "",
    val lastSeenAt: String = "",
    val expiresAt: String = "",
    val current: Boolean = false,
)

@Serializable
data class PairCreateReply(
    val id: String,
    val code: String,
    val uri: String,
    val expiresAt: String,
    val wanServer: String = "",
    val lanServer: String = "",
    val requireApproval: Boolean = true,
)

@Serializable
data class PairClaimReply(
    val status: String,
    val id: String = "",
    val verifyCode: String = "",
    val pollToken: String? = null,
    val expiresAt: String? = null,
    val token: String? = null,
    val user: User? = null,
    val serverId: String = "",
    val wanServer: String = "",
    val lanServer: String = "",
)

@Serializable
data class PairStatusReply(
    val id: String,
    val status: String,
    val username: String = "",
    val deviceName: String = "",
    val platform: String = "",
    val ip: String = "",
    val via: String = "lan",
    val verifyCode: String = "",
    val expiresAt: String = "",
)

@Serializable
data class PairLink(
    val wan: String = "",
    val lan: String = "",
    val code: String,
)

@Serializable
data class Library(
    val id: String,
    val name: String,
    val path: String = "",
    val photos: Boolean = false,
    val total: Long = 0L,
    val free: Long = 0L,
    val role: String = "",
)

@Serializable
data class PhotoIndexStatus(
    val indexed: Int,
    val total: Int? = null,
    val scanning: Boolean = false,
)

@Serializable
data class LibraryMember(
    val id: String,
    val username: String,
    val canEdit: Boolean = false,
)

@Serializable
data class LibraryMembers(
    val owner: String? = null,
    val members: List<LibraryMember> = emptyList(),
)

@Serializable
data class Entry(
    val name: String,
    val path: String,
    val dir: Boolean = false,
    val size: Long = 0L,
    val mtime: String = "",
    val lib: String = "",
    val asset: String = "",
    val starred: Boolean = false,
    val owner: String = "",
    val items: Int? = null,
    val shared: Boolean = false,
)

@Serializable
data class TrashItem(
    val name: String,
    val path: String,
    val dir: Boolean = false,
    val size: Long = 0L,
    val mtime: String = "",
    val lib: String,
    val from: String,
    val deletedAt: String,
)

@Serializable
data class Listing(
    val path: String = "",
    val entries: List<Entry> = emptyList(),
)

@Serializable
data class Asset(
    val id: String,
    val libraryId: String = "",
    val path: String,
    val kind: String,
    val size: Long = 0L,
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
    val name: String get() = path.substringAfterLast('/')
    val folder: String get() = path.substringBeforeLast('/', "")
    val isVideo: Boolean get() = kind == "video"
    val aspect: Double get() = assetAspect(width, height)
    val day: LocalDate? get() = takenAt?.let { runCatching { OffsetDateTime.parse(it).atZoneSameInstant(ZoneId.systemDefault()).toLocalDate() }.getOrNull() }
    val time: OffsetDateTime? get() = takenAt?.let { runCatching { OffsetDateTime.parse(it).atZoneSameInstant(ZoneId.systemDefault()).toOffsetDateTime() }.getOrNull() }
}

@Serializable
data class Timeline(
    val assets: List<Asset> = emptyList(),
    val next: String = "",
)

@Serializable
data class Month(
    val month: String,
    val count: Long = 0L,
    val cursor: String,
)

@Serializable
data class Album(
    val id: String,
    val name: String,
    val count: Long = 0L,
    val coverId: String? = null,
    val owner: String = "",
    val mine: Boolean = true,
    val shared: Boolean = false,
    val updatedAt: String = "",
    val from: String? = null,
    val to: String? = null,
    val members: List<String> = emptyList(),
)

@Serializable
data class SmartCollection(
    val count: Long = 0L,
    val coverId: String? = null,
    val names: List<String> = emptyList(),
    val faces: List<String> = emptyList(),
    val spots: List<List<Double>> = emptyList(),
)

@Serializable
data class Collections(
    val favorites: SmartCollection = SmartCollection(),
    val videos: SmartCollection = SmartCollection(),
    val places: SmartCollection = SmartCollection(),
    val people: SmartCollection = SmartCollection(),
)

@Serializable
data class AlbumDetail(
    val id: String,
    val name: String,
    val assets: List<Asset> = emptyList(),
    val owner: String = "",
    val mine: Boolean = true,
    val members: List<String> = emptyList(),
)

@Serializable
data class Person(
    val id: String,
    val name: String = "",
    val count: Long = 0L,
    val hidden: Boolean = false,
)

@Serializable
data class People(
    val people: List<Person> = emptyList(),
    val enabled: Boolean = false,
)

@Serializable
data class SearchResult(
    val assets: List<Asset> = emptyList(),
    val smart: Boolean = false,
)

@Serializable
data class Share(
    val token: String,
    val title: String,
    val albumId: String? = null,
    val count: Long = 0L,
    val createdAt: String = "",
    val expiresAt: String? = null,
    val path: String,
    val url: String = "",
    val lib: String? = null,
    val file: String? = null,
    val hasPassword: Boolean = false,
    val allowDownload: Boolean = true,
    val views: Long = 0L,
)

@Serializable
data class PublicAsset(
    val id: String,
    val name: String,
    val kind: String,
    val takenAt: String? = null,
    val width: Int? = null,
    val height: Int? = null,
    val durationMs: Long? = null,
    val place: String? = null,
)

@Serializable
data class PublicShare(
    val title: String,
    val assets: List<PublicAsset> = emptyList(),
)

@Serializable
data class Memory(
    val kind: String,
    val title: String,
    val subtitle: String,
    val assets: List<Asset> = emptyList(),
)

@Serializable
data class Duplicates(
    val groups: List<List<Asset>> = emptyList(),
)

@Serializable
data class BackupDeviceInfo(
    val id: String,
    val name: String,
    val platform: String,
    val library: String? = null,
    val folder: String = "",
    val defaultFolder: String = "",
    val byMonth: Boolean = false,
    val rename: Boolean = false,
    val lastSeen: String? = null,
    val items: Long = 0L,
)

@Serializable
data class BackupCheckItem(
    val source: String,
    val size: Long,
    val sha256: String = "",
)

@Serializable
data class BackupCheckReply(
    val done: List<Boolean> = emptyList(),
    val assets: List<String> = emptyList(),
    val contentChecked: Boolean = false,
    val verified: Boolean = false,
)

@Serializable
data class BackupUploadReply(
    val path: String,
    val skipped: Boolean = false,
)

@Serializable
data class IdReply(
    val id: String,
    val name: String? = null,
)

@Serializable
data class ApiErrorBody(
    val error: String,
)

/** True for loopback, RFC1918 private IPs, CGNAT, .local/.lan/.home.arpa, or single-label hostnames. */
fun isLocalHost(host: String): Boolean {
    val h = host.trim().lowercase().removePrefix("[").removeSuffix("]")
    if (h.isEmpty() || h == "localhost" || h == "::1") return true
    if (h.endsWith(".local") || h.endsWith(".lan") || h.endsWith(".home.arpa")) return true
    if ('.' !in h && ':' !in h) return true
    val parts = h.split('.')
    if (parts.size == 4 && parts.all { it.isNotEmpty() && it.all(Char::isDigit) }) {
        val a = parts[0].toIntOrNull() ?: return false
        val b = parts[1].toIntOrNull() ?: return false
        if (a == 127 || a == 10) return true
        if (a == 192 && b == 168) return true
        if (a == 172 && b in 16..31) return true
        if (a == 100 && b in 64..127) return true
    }
    return false
}

/** "nas.local:8080" -> "http://nas.local:8080", "cloud.example.com" -> "https://cloud.example.com" */
fun normalizeServer(s: String): String {
    val t = s.trim().trimEnd('/')
    if (t.startsWith("http://") || t.startsWith("https://")) return t
    val auth = t.substringBefore('/')
    val host = if (auth.startsWith("[")) auth.substring(1, auth.indexOf(']').takeIf { it > 0 } ?: auth.length) else auth.substringBefore(':')
    return (if (isLocalHost(host)) "http://" else "https://") + t
}

/** Parses a nekocloud://pair?w=...&l=...&c=... pairing URI. Returns null if invalid. */
fun parsePairUri(raw: String): PairLink? {
    val s = raw.trim()
    val prefix = "nekocloud://pair?"
    if (!s.startsWith(prefix)) return null
    val params = mutableMapOf<String, String>()
    for (part in s.removePrefix(prefix).split('&')) {
        if (part.isEmpty()) continue
        val eq = part.indexOf('=')
        val k = if (eq >= 0) part.substring(0, eq) else part
        val v = if (eq >= 0) java.net.URLDecoder.decode(part.substring(eq + 1), "UTF-8") else ""
        params[k] = v.trim()
    }
    val code = params["c"].orEmpty()
    val wan = params["w"].orEmpty().let { if (it.isNotEmpty()) normalizeServer(it) else "" }
    val lan = params["l"].orEmpty().let { if (it.isNotEmpty()) normalizeServer(it) else "" }
    if (code.isEmpty() || (wan.isEmpty() && lan.isEmpty())) return null
    return PairLink(wan = wan, lan = lan, code = code)
}

/** Same device name validation rule as nekod's validDeviceName. Returns null if valid. */
fun validateDeviceName(name: String): String? {
    val n = name.trim()
    val len = n.codePointCount(0, n.length)
    return if (n.isEmpty() || len > NekoRules.DEVICE_NAME_MAX_LEN || n.startsWith(NekoRules.DEVICE_NAME_FORBIDDEN_PREFIX) || n.any { it in NekoRules.DEVICE_NAME_FORBIDDEN_CHARS }) {
        "裝置名稱需為 1 到 64 個字，不能有 / \\ : * ? \" < > | 或以 . 開頭"
    } else null
}

/** Default backup folder inside a library, matching nekod's defaultBackupFolder. */
fun defaultBackupFolder(platform: String, name: String): String =
    (if (platform == "android" || platform == "ios") NekoRules.MOBILE_BACKUP_PREFIX else NekoRules.DESKTOP_BACKUP_PREFIX) + "/$name"

/** Clamped display aspect ratio (width / height); 4:3 until probed. */
fun assetAspect(width: Int?, height: Int?): Double =
    if (width != null && height != null && width > 0 && height > 0) {
        (width.toDouble() / height.toDouble()).coerceIn(NekoRules.ASPECT_RATIO_MIN, NekoRules.ASPECT_RATIO_MAX)
    } else NekoRules.ASPECT_RATIO_DEFAULT

fun isMediaFile(name: String): Boolean {
    val dot = name.lastIndexOf('.')
    if (dot < 0) return false
    val ext = name.substring(dot).lowercase()
    return ext in NekoRules.IMAGE_EXTENSIONS || ext in NekoRules.VIDEO_EXTENSIONS
}

fun fmtBytes(n: Long): String {
    val u = listOf("B", "KB", "MB", "GB", "TB")
    var v = n.toDouble()
    var i = 0
    while (v >= 1024 && i < u.size - 1) { v /= 1024; i++ }
    return if (i == 0) "$n B" else String.format(java.util.Locale.US, "%.1f %s", v, u[i])
}

fun fmtDuration(ms: Long?): String {
    val t = (ms ?: 0L) / 1000L
    return "%d:%02d".format(java.util.Locale.US, t / 60, t % 60)
}
