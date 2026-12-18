// GENERATED FROM shared/contract.json — DO NOT EDIT BY HAND. Run `node shared/gen.mjs`.
import Foundation

/** Shared business rules and protocol limits from shared/contract.json. */
enum NekoRules {
    nonisolated static let apiPrefix = "/api"
    nonisolated static let deviceNameMaxLen = 64
    nonisolated static let deviceNameForbiddenChars = "/\\:*?\"<>|"
    nonisolated static let deviceNameForbiddenPrefix = "."
    nonisolated static let mobileBackupPrefix = "手機備份"
    nonisolated static let desktopBackupPrefix = "電腦備份"
    nonisolated static let trashDir = ".neko-trash"
    nonisolated static let defaultTimelineLimit = 300
    nonisolated static let maxTimelineLimit = 500
    nonisolated static let maxBackupCheckBatch = 5000
    nonisolated static let maxShareAssets = 5000
    nonisolated static let uploadChunkBytes: Int64 = 67108864
    nonisolated static let albumNameMaxLen = 200
    nonisolated static let personNameMaxLen = 100
    nonisolated static let aspectRatioMin: Double = 0.4
    nonisolated static let aspectRatioMax: Double = 3.0
    nonisolated static let aspectRatioDefault: Double = 1.3333333333333333
    nonisolated static let imageExtensions: Set<String> = [".jpg", ".jpeg", ".png", ".heic", ".heif", ".webp", ".gif", ".tif", ".tiff", ".avif", ".dng", ".arw", ".cr2", ".cr3", ".nef", ".raf"]
    nonisolated static let videoExtensions: Set<String> = [".mp4", ".mov", ".m4v", ".mkv", ".avi", ".webm"]
}

/** Authoritative REST API paths (relative to /api). */
enum ApiPaths {
    nonisolated static let health = "/health"
    nonisolated static let serverUpdateStatus = "/admin/updates"
    nonisolated static let serverUpdateApply = "/admin/updates"
    nonisolated static let setupStatus = "/setup"
    nonisolated static let setup = "/setup"
    nonisolated static let login = "/login"
    nonisolated static let logout = "/logout"
    nonisolated static let me = "/me"
    nonisolated static let changePassword = "/me/password"
    nonisolated static let sessions = "/sessions"
    nonisolated static func sessionDelete(_ id: String) -> String { "/sessions/\(id)" }
    nonisolated static let pairCreate = "/pair/create"
    nonisolated static func pairStatus(_ id: String) -> String { "/pair/\(id)" }
    nonisolated static func pairApprove(_ id: String) -> String { "/pair/\(id)/approve" }
    nonisolated static func pairReject(_ id: String) -> String { "/pair/\(id)/reject" }
    nonisolated static let pairClaim = "/pair/claim"
    nonisolated static let pairPoll = "/pair/poll"
    nonisolated static let libraries = "/libraries"
    nonisolated static let librariesRescan = "/libraries/rescan"
    nonisolated static func libraryMembers(_ id: String) -> String { "/libraries/\(id)/members" }
    nonisolated static func libraryMemberPut(_ id: String) -> String { "/libraries/\(id)/members" }
    nonisolated static func libraryMemberDelete(_ id: String, _ user: String) -> String { "/libraries/\(id)/members/\(user)" }
    nonisolated static let files = "/files"
    nonisolated static let fileStat = "/files/stat"
    nonisolated static let fileDownload = "/files/download"
    nonisolated static let filePreview = "/files/preview"
    nonisolated static let fileArchive = "/files/archive"
    nonisolated static let fileUpload = "/files/upload"
    nonisolated static func uploadPart(_ id: String) -> String { "/uploads/\(id)" }
    nonisolated static let fileMkdir = "/files/mkdir"
    nonisolated static let fileMove = "/files/move"
    nonisolated static let fileDelete = "/files"
    nonisolated static let fileSearch = "/files/search"
    nonisolated static let fileRecent = "/files/recent"
    nonisolated static let fileStarred = "/files/starred"
    nonisolated static let fileStar = "/files/starred"
    nonisolated static let fileUnstar = "/files/starred"
    nonisolated static let fileTrash = "/files/trash"
    nonisolated static let fileTrashEmpty = "/files/trash"
    nonisolated static let fileRestore = "/files/restore"
    nonisolated static let fileCopy = "/files/copy"
    nonisolated static let fileVersions = "/files/versions"
    nonisolated static let fileVersionRestore = "/files/versions/restore"
    nonisolated static let fileZip = "/files/zip"
    nonisolated static let backupDevices = "/backup/devices"
    nonisolated static func backupDevice(_ id: String) -> String { "/backup/devices/\(id)" }
    nonisolated static func backupDevicePut(_ id: String) -> String { "/backup/devices/\(id)" }
    nonisolated static func backupDeviceDelete(_ id: String) -> String { "/backup/devices/\(id)" }
    nonisolated static func backupCheck(_ id: String) -> String { "/backup/devices/\(id)/check" }
    nonisolated static func backupUpload(_ id: String) -> String { "/backup/devices/\(id)/upload" }
    nonisolated static let photosTimeline = "/photos/timeline"
    nonisolated static let photosMonths = "/photos/months"
    nonisolated static let photosStatus = "/photos/status"
    nonisolated static let photosFavorites = "/photos/favorites"
    nonisolated static let photosDeleted = "/photos/deleted"
    nonisolated static let photosPlaces = "/photos/places"
    nonisolated static let photosCollections = "/photos/collections"
    nonisolated static func photoFavoritePut(_ id: String) -> String { "/photos/\(id)/favorite" }
    nonisolated static func photoFavoriteDelete(_ id: String) -> String { "/photos/\(id)/favorite" }
    nonisolated static func photoDelete(_ id: String) -> String { "/photos/\(id)" }
    nonisolated static func photoRestore(_ id: String) -> String { "/photos/\(id)/restore" }
    nonisolated static func photo(_ id: String) -> String { "/photos/\(id)" }
    nonisolated static func photoThumb(_ id: String) -> String { "/photos/\(id)/thumb" }
    nonisolated static func photoOriginal(_ id: String) -> String { "/photos/\(id)/original" }
    nonisolated static let photosMemories = "/photos/memories"
    nonisolated static let photosDuplicates = "/photos/duplicates"
    nonisolated static let photosDuplicatesDismiss = "/photos/duplicates/dismiss"
    nonisolated static let photosSearch = "/photos/search"
    nonisolated static func photoMotion(_ id: String) -> String { "/photos/\(id)/motion" }
    nonisolated static func photoInfo(_ id: String) -> String { "/photos/\(id)/info" }
    nonisolated static let people = "/people"
    nonisolated static func person(_ id: String) -> String { "/people/\(id)" }
    nonisolated static func personUpdate(_ id: String) -> String { "/people/\(id)" }
    nonisolated static func faceAssign(_ id: String) -> String { "/faces/\(id)" }
    nonisolated static func personMerge(_ id: String) -> String { "/people/\(id)/merge" }
    nonisolated static func personFace(_ id: String) -> String { "/people/\(id)/face" }
    nonisolated static let albums = "/albums"
    nonisolated static let albumCreate = "/albums"
    nonisolated static func album(_ id: String) -> String { "/albums/\(id)" }
    nonisolated static func albumRename(_ id: String) -> String { "/albums/\(id)" }
    nonisolated static func albumDelete(_ id: String) -> String { "/albums/\(id)" }
    nonisolated static func albumAddAssets(_ id: String) -> String { "/albums/\(id)/assets" }
    nonisolated static func albumRemoveAsset(_ id: String, _ asset: String) -> String { "/albums/\(id)/assets/\(asset)" }
    nonisolated static func albumAddMember(_ id: String) -> String { "/albums/\(id)/members" }
    nonisolated static func albumRemoveMember(_ id: String, _ user: String) -> String { "/albums/\(id)/members/\(user)" }
    nonisolated static let users = "/users"
    nonisolated static let shares = "/shares"
    nonisolated static let shareCreate = "/shares"
    nonisolated static func shareDelete(_ token: String) -> String { "/shares/\(token)" }
    nonisolated static func publicShare(_ token: String) -> String { "/s/\(token)" }
    nonisolated static func publicShareFile(_ token: String, _ asset: String, _ what: String) -> String { "/s/\(token)/\(asset)/\(what)" }
    nonisolated static func publicShareDownload(_ token: String) -> String { "/s/\(token)/file" }
    nonisolated static func publicSharePreview(_ token: String) -> String { "/s/\(token)/preview" }
    nonisolated static func publicShareArchive(_ token: String) -> String { "/s/\(token)/archive" }
    nonisolated static func publicShareZip(_ token: String) -> String { "/s/\(token)/zip" }
    nonisolated static func publicShareUnlock(_ token: String) -> String { "/s/\(token)/unlock" }
    nonisolated static func shareUpdate(_ token: String) -> String { "/shares/\(token)" }
    nonisolated static let fileOpened = "/files/opened"
    nonisolated static let fileActivity = "/files/activity"
    nonisolated static let fileMembers = "/files/members"
    nonisolated static let fileMemberAdd = "/files/members"
    nonisolated static let fileMemberRemove = "/files/members"
    nonisolated static let filesSharedWithMe = "/files/shared"
    nonisolated static let activityFeed = "/activity"
    nonisolated static let activityRecent = "/activity/recent"
    nonisolated static let music = "/music"
    nonisolated static let musicSources = "/music/sources"
    nonisolated static let musicAlbums = "/music/albums"
    nonisolated static func musicAlbum(_ id: String) -> String { "/music/albums/\(id)" }
    nonisolated static let musicArtists = "/music/artists"
    nonisolated static func musicArtist(_ id: String) -> String { "/music/artists/\(id)" }
    nonisolated static let musicTracks = "/music/tracks"
    nonisolated static func musicCover(_ id: String) -> String { "/music/tracks/\(id)/cover" }
    nonisolated static func musicStream(_ id: String) -> String { "/music/tracks/\(id)/stream" }
    nonisolated static func musicLyrics(_ id: String) -> String { "/music/tracks/\(id)/lyrics" }
    nonisolated static func musicFavoritePut(_ id: String) -> String { "/music/tracks/\(id)/favorite" }
    nonisolated static func musicFavoriteDelete(_ id: String) -> String { "/music/tracks/\(id)/favorite" }
    nonisolated static func musicPlay(_ id: String) -> String { "/music/tracks/\(id)/play" }
    nonisolated static let playlists = "/music/playlists"
    nonisolated static let playlistCreate = "/music/playlists"
    nonisolated static func playlist(_ id: String) -> String { "/music/playlists/\(id)" }
    nonisolated static func playlistRename(_ id: String) -> String { "/music/playlists/\(id)" }
    nonisolated static func playlistDelete(_ id: String) -> String { "/music/playlists/\(id)" }
    nonisolated static func playlistAddItems(_ id: String) -> String { "/music/playlists/\(id)/items" }
    nonisolated static func playlistReorder(_ id: String) -> String { "/music/playlists/\(id)/items" }
    nonisolated static func playlistRemoveItem(_ id: String, _ item: String) -> String { "/music/playlists/\(id)/items/\(item)" }
}

nonisolated struct User: Codable, Sendable, Hashable, Identifiable {
    var id: String = ""
    let username: String
    var isAdmin: Bool? = nil
}

nonisolated struct Session: Codable, Sendable, Hashable {
    let server: String
    let token: String
    let username: String
    var serverId: String? = nil
    var lanServer: String? = nil
}

nonisolated struct HealthStatus: Codable, Sendable, Hashable {
    let status: String
    var version: String? = nil
    var serverId: String? = nil
    var proof: String? = nil
    var wan: String? = nil
}

nonisolated struct ServerUpdateStatus: Codable, Sendable, Hashable {
    let current: String
    let latest: String
    let available: Bool
    let ready: Bool
    let state: String
    let target: String
    var background: String? = nil
}

nonisolated struct SetupStatus: Codable, Sendable, Hashable {
    let needsSetup: Bool
    var version: String? = nil
    var requiresToken: Bool? = nil
}

nonisolated struct LoginReply: Codable, Sendable, Hashable {
    let token: String
    var expiresAt: String? = nil
    let user: User
    var serverId: String? = nil
    var lanServer: String? = nil
}

nonisolated struct SessionInfo: Codable, Sendable, Hashable, Identifiable {
    let id: String
    var userId: String? = nil
    var username: String? = nil
    var deviceName: String? = nil
    var platform: String? = nil
    var lastIp: String? = nil
    var via: String? = nil
    var createdAt: String? = nil
    var lastSeenAt: String? = nil
    var expiresAt: String? = nil
    var current: Bool? = nil
}

nonisolated struct PairCreateReply: Codable, Sendable, Hashable, Identifiable {
    let id: String
    let code: String
    let uri: String
    let expiresAt: String
    var wanServer: String? = nil
    var lanServer: String? = nil
    var requireApproval: Bool? = nil
}

nonisolated struct PairClaimReply: Codable, Sendable, Hashable {
    let status: String
    var id: String? = nil
    var verifyCode: String? = nil
    var pollToken: String? = nil
    var expiresAt: String? = nil
    var token: String? = nil
    var user: User? = nil
    var serverId: String? = nil
    var wanServer: String? = nil
    var lanServer: String? = nil
}

nonisolated struct PairStatusReply: Codable, Sendable, Hashable, Identifiable {
    let id: String
    let status: String
    var username: String? = nil
    var deviceName: String? = nil
    var platform: String? = nil
    var ip: String? = nil
    var via: String? = nil
    var verifyCode: String? = nil
    var expiresAt: String? = nil
}

nonisolated struct PairLink: Codable, Sendable, Hashable {
    var wan: String = ""
    var lan: String = ""
    let code: String
}

nonisolated struct Library: Codable, Sendable, Hashable, Identifiable {
    let id: String
    let name: String
    var path: String? = nil
    var photos: Bool = false
    var total: Int64? = nil
    var free: Int64? = nil
    var role: String? = nil
}

nonisolated struct PhotoIndexStatus: Codable, Sendable, Hashable {
    let indexed: Int
    var total: Int? = nil
    var scanning: Bool = false
}

nonisolated struct LibraryMember: Codable, Sendable, Hashable, Identifiable {
    let id: String
    let username: String
    var canEdit: Bool = false
}

nonisolated struct LibraryMembers: Codable, Sendable, Hashable {
    var owner: String? = nil
    var members: [LibraryMember]? = nil
}

nonisolated struct Entry: Codable, Sendable, Hashable {
    let name: String
    let path: String
    var dir: Bool = false
    var size: Int64 = 0
    var mtime: String = ""
    var lib: String? = nil
    var asset: String? = nil
    var starred: Bool? = nil
    var owner: String? = nil
    var items: Int? = nil
    var shared: Bool? = nil
}

nonisolated struct TrashItem: Codable, Sendable, Hashable {
    let name: String
    let path: String
    var dir: Bool = false
    var size: Int64 = 0
    var mtime: String = ""
    let lib: String
    let from: String
    let deletedAt: String
}

nonisolated struct Listing: Codable, Sendable, Hashable {
    var path: String? = nil
    var entries: [Entry]? = nil
}

nonisolated struct Asset: Codable, Sendable, Hashable, Identifiable {
    let id: String
    var libraryId: String = ""
    let path: String
    let kind: String
    var size: Int64 = 0
    var takenAt: String? = nil
    var width: Int? = nil
    var height: Int? = nil
    var durationMs: Int64? = nil
    var thumbReady: Bool = false
    var deletedAt: String? = nil
    var lat: Double? = nil
    var lon: Double? = nil
    var place: String? = nil
    var motion: Bool? = nil

    var name: String { path.split(separator: "/").last.map(String.init) ?? path }
    var folder: String { path.contains("/") ? String(path[..<path.lastIndex(of: "/")!]) : "" }
    var isVideo: Bool { kind == "video" }
    var aspect: Double { assetAspect(width: width, height: height) }
    var date: Date? { takenAt.flatMap(parseDate) }
    var day: Date? { date.map { Calendar.current.startOfDay(for: $0) } }
}

nonisolated struct Timeline: Codable, Sendable, Hashable {
    var assets: [Asset]? = nil
    var next: String? = nil
}

nonisolated struct Month: Codable, Sendable, Hashable {
    let month: String
    var count: Int = 0
    let cursor: String
}

nonisolated struct Album: Codable, Sendable, Hashable, Identifiable {
    let id: String
    let name: String
    var count: Int = 0
    var coverId: String? = nil
    var owner: String = ""
    var mine: Bool = true
    var shared: Bool = false
    var updatedAt: String? = nil
    var from: String? = nil
    var to: String? = nil
    var members: [String]? = nil
}

nonisolated struct SmartCollection: Codable, Sendable, Hashable {
    var count: Int = 0
    var coverId: String? = nil
    var names: [String]? = nil
    var faces: [String]? = nil
    var spots: [[Double]]? = nil
}

nonisolated struct Collections: Codable, Sendable, Hashable {
    var favorites: SmartCollection = SmartCollection()
    var videos: SmartCollection = SmartCollection()
    var places: SmartCollection = SmartCollection()
    var people: SmartCollection = SmartCollection()
}

nonisolated struct AlbumDetail: Codable, Sendable, Hashable, Identifiable {
    let id: String
    let name: String
    var assets: [Asset]? = nil
    var owner: String = ""
    var mine: Bool = true
    var members: [String]? = nil
}

nonisolated struct Person: Codable, Sendable, Hashable, Identifiable {
    let id: String
    var name: String = ""
    var count: Int = 0
    var hidden: Bool = false
}

nonisolated struct People: Codable, Sendable, Hashable {
    var people: [Person]? = nil
    var enabled: Bool = false
}

nonisolated struct SearchResult: Codable, Sendable, Hashable {
    var assets: [Asset]? = nil
    var smart: Bool? = nil
}

nonisolated struct Share: Codable, Sendable, Hashable, Identifiable {
    let token: String
    let title: String
    var albumId: String? = nil
    var count: Int = 0
    var createdAt: String = ""
    var expiresAt: String? = nil
    let path: String
    var url: String? = nil
    var lib: String? = nil
    var file: String? = nil
    var hasPassword: Bool? = nil
    var allowDownload: Bool? = nil
    var views: Int? = nil
    var id: String { token }
}

nonisolated struct PublicAsset: Codable, Sendable, Hashable, Identifiable {
    let id: String
    let name: String
    let kind: String
    var takenAt: String? = nil
    var width: Int? = nil
    var height: Int? = nil
    var durationMs: Int64? = nil
    var place: String? = nil
}

nonisolated struct PublicShare: Codable, Sendable, Hashable {
    let title: String
    var assets: [PublicAsset]? = nil
}

nonisolated struct Memory: Codable, Sendable, Hashable {
    let kind: String
    let title: String
    let subtitle: String
    var assets: [Asset]? = nil
}

nonisolated struct Duplicates: Codable, Sendable, Hashable {
    var groups: [[Asset]]? = nil
}

nonisolated struct BackupDeviceInfo: Codable, Sendable, Hashable, Identifiable {
    let id: String
    let name: String
    let platform: String
    var library: String? = nil
    var folder: String = ""
    var defaultFolder: String = ""
    var byMonth: Bool = false
    var rename: Bool = false
    var lastSeen: String? = nil
    var items: Int = 0
}

nonisolated struct BackupCheckItem: Codable, Sendable, Hashable {
    let source: String
    let size: Int64
    var sha256: String? = nil
}

nonisolated struct BackupCheckReply: Codable, Sendable, Hashable {
    var done: [Bool]? = nil
    var assets: [String]? = nil
    var contentChecked: Bool? = nil
    var verified: Bool? = nil
}

nonisolated struct BackupUploadReply: Codable, Sendable, Hashable {
    let path: String
    var skipped: Bool = false
}

nonisolated struct IdReply: Codable, Sendable, Hashable {
    let id: String
    var name: String? = nil
}

nonisolated struct ApiErrorBody: Codable, Sendable, Hashable {
    let error: String
}

// Built once: ISO8601DateFormatter is thread-safe, and making one per call dominated sorting long lists.
nonisolated(unsafe) private let isoFractional: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f
}()
nonisolated(unsafe) private let isoPlain = ISO8601DateFormatter()

nonisolated func parseDate(_ s: String) -> Date? {
    isoFractional.date(from: s) ?? isoPlain.date(from: s)
}

/** True for loopback, RFC1918 private IPs, CGNAT, .local/.lan/.home.arpa, or single-label hostnames. */
nonisolated func isLocalHost(_ host: String) -> Bool {
    var h = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if h.hasPrefix("[") { h.removeFirst() }
    if h.hasSuffix("]") { h.removeLast() }
    if h.isEmpty || h == "localhost" || h == "::1" { return true }
    if h.hasSuffix(".local") || h.hasSuffix(".lan") || h.hasSuffix(".home.arpa") { return true }
    if !h.contains(".") && !h.contains(":") { return true }
    let parts = h.split(separator: ".")
    if parts.count == 4, let a = Int(parts[0]), let b = Int(parts[1]), Int(parts[2]) != nil, Int(parts[3]) != nil {
        if a == 127 || a == 10 { return true }
        if a == 192 && b == 168 { return true }
        if a == 172 && (16...31).contains(b) { return true }
        if a == 100 && (64...127).contains(b) { return true }
    }
    return false
}

/** "nas.local:8080" -> "http://nas.local:8080", "cloud.example.com" -> "https://cloud.example.com" */
nonisolated func normalizeServer(_ s: String) -> String {
    var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
    while t.hasSuffix("/") { t.removeLast() }
    if t.hasPrefix("http://") || t.hasPrefix("https://") { return t }
    let auth = String(t.split(separator: "/", maxSplits: 1).first ?? "")
    let host: String
    if auth.hasPrefix("["), let end = auth.firstIndex(of: "]") {
        host = String(auth[auth.index(after: auth.startIndex)..<end])
    } else {
        host = String(auth.split(separator: ":", maxSplits: 1).first ?? "")
    }
    return (isLocalHost(host) ? "http://" : "https://") + t
}

/** Parses a nekocloud://pair?w=...&l=...&c=... pairing URI. Returns nil if invalid. */
nonisolated func parsePairUri(_ raw: String) -> PairLink? {
    let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard s.hasPrefix("nekocloud://pair?"), let comps = URLComponents(string: s) else { return nil }
    let items = Dictionary(uniqueKeysWithValues: (comps.queryItems ?? []).map { ($0.name, ($0.value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)) })
    let code = items["c"] ?? ""
    let wan = (items["w"] ?? "").isEmpty ? "" : normalizeServer(items["w"]!)
    let lan = (items["l"] ?? "").isEmpty ? "" : normalizeServer(items["l"]!)
    guard !code.isEmpty && (!wan.isEmpty || !lan.isEmpty) else { return nil }
    return PairLink(wan: wan, lan: lan, code: code)
}

/** Same device name validation rule as nekod's validDeviceName. Returns nil if valid. */
nonisolated func validateDeviceName(_ name: String) -> String? {
    let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
    let forbidden = CharacterSet(charactersIn: NekoRules.deviceNameForbiddenChars)
    if n.isEmpty || n.unicodeScalars.count > NekoRules.deviceNameMaxLen || n.hasPrefix(NekoRules.deviceNameForbiddenPrefix) || n.unicodeScalars.contains(where: { forbidden.contains($0) }) {
        return "裝置名稱須為 1 到 64 個字元，不能包含 / \\ : * ? \" < > |，也不能以 . 開頭。"
    }
    return nil
}

/** Default backup folder inside a library, matching nekod's defaultBackupFolder. */
nonisolated func defaultBackupFolder(platform: String, name: String) -> String {
    let prefix = (platform == "android" || platform == "ios") ? NekoRules.mobileBackupPrefix : NekoRules.desktopBackupPrefix
    return "\(prefix)/\(name)"
}

/** Clamped display aspect ratio (width / height); 4:3 until probed. */
nonisolated func assetAspect(width: Int?, height: Int?) -> Double {
    if let w = width, let h = height, w > 0, h > 0 {
        return min(max(Double(w) / Double(h), NekoRules.aspectRatioMin), NekoRules.aspectRatioMax)
    }
    return NekoRules.aspectRatioDefault
}

nonisolated func isMediaFile(_ name: String) -> Bool {
    guard let dot = name.lastIndex(of: ".") else { return false }
    let ext = String(name[dot...]).lowercased()
    return NekoRules.imageExtensions.contains(ext) || NekoRules.videoExtensions.contains(ext)
}

nonisolated func fmtBytes(_ n: Int64) -> String {
    let u = ["B", "KB", "MB", "GB", "TB"]
    var v = Double(n); var i = 0
    while v >= 1024 && i < u.count - 1 { v /= 1024; i += 1 }
    return i == 0 ? "\(n) B" : String(format: "%.1f %@", v, u[i])
}

nonisolated func fmtDuration(_ ms: Int64?) -> String {
    let t = (ms ?? 0) / 1000
    return String(format: "%d:%02d", t / 60, t % 60)
}
