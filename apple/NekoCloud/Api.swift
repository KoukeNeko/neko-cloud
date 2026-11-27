import Foundation
import Security
import Observation

// Same JSON shapes as android/.../Api.kt. Fields the server may omit or send as null are optional.
struct Library: Codable, Identifiable, Hashable { let id: String; let name: String; var photos: Bool; var total: Int64?; var free: Int64? } // total/free: the disk it lives on
struct Entry: Codable, Hashable { let name: String; let path: String; let dir: Bool; let size: Int64; let mtime: String }
struct Listing: Codable { let entries: [Entry]? }
struct Asset: Codable, Identifiable, Hashable {
    let id: String
    var libraryId: String
    let path: String
    let kind: String
    var size: Int64
    var takenAt: String?
    var width: Int?
    var height: Int?
    var durationMs: Int64?
    var thumbReady: Bool
    var deletedAt: String?
    var lat: Double?
    var lon: Double?
    var place: String?
    var motion: Bool?

    var name: String { path.split(separator: "/").last.map(String.init) ?? path }
    var folder: String { path.contains("/") ? String(path[..<path.lastIndex(of: "/")!]) : "" }
    var isVideo: Bool { kind == "video" }
    var date: Date? { takenAt.flatMap(parseDate) }
    var day: Date? { date.map { Calendar.current.startOfDay(for: $0) } }
}
struct Timeline: Codable { let assets: [Asset]?; let next: String? }
struct Album: Codable, Identifiable, Hashable {
    let id: String; let name: String; let count: Int; let coverId: String?; let owner: String; let mine: Bool; let shared: Bool
    let updatedAt: String?; let from: String?; let to: String?; let members: [String]?
}
/** A smart collection on the Albums tab: how many, a cover, and for places and people a few names or faces. */
struct SmartCollection: Codable { var count = 0; var coverId: String?; var names: [String]?; var faces: [String]?; var spots: [[Double]]? } // places: [lat, lon, photos]
struct Collections: Codable { var favorites = SmartCollection(); var videos = SmartCollection(); var places = SmartCollection(); var people = SmartCollection() }
struct AlbumDetail: Codable { let id: String; let name: String; let assets: [Asset]?; let owner: String; let mine: Bool; let members: [String]? }
struct Person: Codable, Identifiable, Hashable { let id: String; let name: String; let count: Int; let hidden: Bool }
struct People: Codable { let people: [Person]?; let enabled: Bool }
struct SearchResult: Codable { let assets: [Asset]?; let smart: Bool? }
struct Share: Codable, Identifiable, Hashable { let token: String; let title: String; let albumId: String?; let count: Int; let createdAt: String; let expiresAt: String?; let path: String; var id: String { token } }
struct Duplicates: Codable { let groups: [[Asset]]? }
struct Month: Codable { let month: String; let count: Int; let cursor: String }
struct Session: Codable, Equatable { let server: String; let token: String; let username: String }

struct ApiError: LocalizedError { let message: String; var code = 0; var errorDescription: String? { message } }

nonisolated func parseDate(_ s: String) -> Date? {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let d = f.date(from: s) { return d }
    f.formatOptions = [.withInternetDateTime]
    return f.date(from: s)
}

/** "nas.local:8080" -> "http://nas.local:8080" */
func normalizeServer(_ s: String) -> String {
    var t = s.trimmingCharacters(in: .whitespaces)
    while t.hasSuffix("/") { t.removeLast() }
    return t.hasPrefix("http://") || t.hasPrefix("https://") ? t : "http://" + t
}

/** The signed-in session. The token lives in the Keychain; the server and name in UserDefaults. */
@Observable final class Auth {
    static let shared = Auth()
    private(set) var session: Session?
    var lastServer: String { UserDefaults.standard.string(forKey: "lastServer") ?? "" }

    private init() {
        let d = UserDefaults.standard
        if let server = d.string(forKey: "server"), let user = d.string(forKey: "username"), let token = Keychain.read() {
            session = Session(server: server, token: token, username: user)
        }
        #if DEBUG // TEMP-DEBUG
        if let s = ProcessInfo.processInfo.environment["NEKO_SERVER"], let t = ProcessInfo.processInfo.environment["NEKO_TOKEN"] { session = Session(server: s, token: t, username: "admin") } // TEMP-DEBUG
        #endif // TEMP-DEBUG
    }

    func set(_ s: Session?) {
        let d = UserDefaults.standard
        if let s {
            Keychain.write(s.token)
            d.set(s.server, forKey: "server"); d.set(s.server, forKey: "lastServer"); d.set(s.username, forKey: "username")
        } else {
            Keychain.write(nil)
            d.removeObject(forKey: "server"); d.removeObject(forKey: "username")
        }
        session = s
    }
}

enum Keychain {
    private static let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "cloud.neko.app", kSecAttrAccount as String: "token"]
    static func read() -> String? {
        var q = query; q[kSecReturnData as String] = true
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    static func write(_ token: String?) {
        SecItemDelete(query as CFDictionary)
        guard let token else { return }
        var q = query
        q[kSecValueData as String] = Data(token.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock // background backup runs while locked
        SecItemAdd(q as CFDictionary, nil)
    }
}

enum Api {
    static let http: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 120
        c.requestCachePolicy = .reloadIgnoringLocalCacheData // thumbnails have their own cache; never keep a 404
        c.urlCache = nil
        c.httpAdditionalHeaders = ["User-Agent": "NekoCloud-Apple/0.1"]
        return URLSession(configuration: c)
    }()

    private static func session() throws -> Session {
        guard let s = Auth.shared.session else { throw ApiError(message: "請先登入", code: 401) }
        return s
    }

    static func url(_ path: String, _ q: [String: String?] = [:]) throws -> URL {
        var c = URLComponents(string: try session().server + "/api" + path)!
        let items = q.compactMap { k, v in v.map { URLQueryItem(name: k, value: $0) } }
        if !items.isEmpty { c.queryItems = items }
        return c.url!
    }

    /** An authorized request for [url]; used for thumbnails and video too. */
    static func request(_ url: URL, method: String = "GET") -> URLRequest {
        var r = URLRequest(url: url)
        r.httpMethod = method
        if let s = Auth.shared.session, url.absoluteString.hasPrefix(s.server) { r.setValue("Bearer \(s.token)", forHTTPHeaderField: "Authorization") }
        return r
    }

    static var authHeaders: [String: String] { Auth.shared.session.map { ["Authorization": "Bearer \($0.token)"] } ?? [:] }

    static func thumbURL(_ id: String) -> URL? { try? url("/photos/\(id)/thumb") }
    static func originalURL(_ id: String) -> URL? { try? url("/photos/\(id)/original") }
    static func faceURL(_ id: String) -> URL? { try? url("/people/\(id)/face") }
    static func motionURL(_ id: String) -> URL? { try? url("/photos/\(id)/motion") }

    /** A failed connection as a message to show, except when the page asking went away. */
    static func offline(_ e: Error) -> Error {
        if e is CancellationError || (e as? URLError)?.code == .cancelled { return CancellationError() }
        return ApiError(message: "連不上 NAS：\(e.localizedDescription)")
    }

    @discardableResult
    static func call(_ req: URLRequest) async throws -> Data {
        let data: Data, resp: URLResponse
        do { (data, resp) = try await http.data(for: req) } catch { throw offline(error) }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if (200..<300).contains(code) { return data }
        if code == 401 { Auth.shared.set(nil) }
        let msg = (try? JSONDecoder().decode([String: String].self, from: data))?["error"]
        throw ApiError(message: msg ?? "伺服器回應 \(code)", code: code)
    }

    static func get<T: Decodable>(_ path: String, _ q: [String: String?] = [:]) async throws -> T {
        try JSONDecoder().decode(T.self, from: try await call(request(url(path, q))))
    }

    static func send(_ method: String, _ path: String, _ body: [String: Any]? = nil, _ q: [String: String?] = [:]) async throws {
        try await sendData(method, path, body, q)
    }

    @discardableResult
    static func sendData(_ method: String, _ path: String, _ body: [String: Any]? = nil, _ q: [String: String?] = [:]) async throws -> Data {
        var r = request(try url(path, q), method: method)
        if let body {
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return try await call(r)
    }

    static func login(server: String, user: String, password: String) async throws -> Session {
        let base = normalizeServer(server)
        guard let u = URL(string: base + "/api/login") else { throw ApiError(message: "NAS 位址格式錯誤") }
        var r = URLRequest(url: u)
        r.httpMethod = "POST"
        r.httpBody = try JSONSerialization.data(withJSONObject: ["username": user, "password": password])
        let data: Data, resp: URLResponse
        do { (data, resp) = try await http.data(for: r) } catch { throw ApiError(message: "連不上 \(base)（\(error.localizedDescription)）") }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw ApiError(message: (try? JSONDecoder().decode([String: String].self, from: data))?["error"] ?? "登入失敗（\(code)）", code: code)
        }
        struct Reply: Decodable { let token: String; let user: U; struct U: Decodable { let username: String } }
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        return Session(server: base, token: reply.token, username: reply.user.username)
    }

    // ---- photos ----
    static func timeline(cursor: String?, kind: String? = nil, fav: Bool = false, q: String? = nil, lib: String? = nil, dir: String? = nil, person: String? = nil, place: String? = nil, limit: Int = 300) async throws -> Timeline {
        try await get("/photos/timeline", ["cursor": cursor, "kind": kind, "fav": fav ? "1" : nil, "q": q, "lib": lib, "dir": dir, "person": person, "place": place, "limit": String(limit)])
    }
    static func months() async throws -> [Month] { try await get("/photos/months") }
    static func search(_ q: String) async throws -> SearchResult { try await get("/photos/search", ["q": q]) }
    static func people() async throws -> People { try await get("/people") }
    static func places() async throws -> [Asset] { try await (get("/photos/places") as Timeline).assets ?? [] }
    static func deleted() async throws -> [Asset] { try await (get("/photos/deleted") as Timeline).assets ?? [] }
    static func favoriteIds() async throws -> Set<String> { Set(try await get("/photos/favorites") as [String]? ?? []) }
    static func setFavorite(_ id: String, _ on: Bool) async throws { try await send(on ? "PUT" : "DELETE", "/photos/\(id)/favorite") }
    static func deletePhoto(_ id: String, permanent: Bool = false) async throws { try await send("DELETE", "/photos/\(id)", nil, ["permanent": permanent ? "1" : nil]) }
    static func restorePhoto(_ id: String) async throws { try await send("POST", "/photos/\(id)/restore") }
    static func duplicates() async throws -> [[Asset]] { try await (get("/photos/duplicates") as Duplicates).groups ?? [] }
    static func renamePerson(_ id: String, _ name: String) async throws { try await send("PUT", "/people/\(id)", ["name": name]) }
    static func hidePerson(_ id: String, _ hidden: Bool) async throws { try await send("PUT", "/people/\(id)", ["hidden": hidden]) }
    static func mergePerson(_ id: String, into: String) async throws { try await send("POST", "/people/\(id)/merge", ["into": into]) }
    static func shares() async throws -> [Share] { try await get("/shares") }
    static func deleteShare(_ token: String) async throws { try await send("DELETE", "/shares/\(token)") }
    static func shareURL(_ s: Share) -> URL? { Auth.shared.session.flatMap { URL(string: $0.server + s.path) } }
    /** Creates a public link for an album or some photos; [days] 0 means it never expires. */
    static func createShare(albumId: String? = nil, ids: [String] = [], days: Int = 0) async throws -> URL? {
        var body: [String: Any] = albumId != nil ? ["albumId": albumId!] : ["ids": ids]
        if days > 0 { body["days"] = days }
        return shareURL(try JSONDecoder().decode(Share.self, from: try await sendData("POST", "/shares", body)))
    }
    static func albums() async throws -> [Album] { try await get("/albums") }
    static func collections() async throws -> Collections { try await get("/photos/collections") }
    static func album(_ id: String) async throws -> AlbumDetail { try await get("/albums/\(id)") }
    static func createAlbum(_ name: String) async throws -> String {
        let data = try await sendData("POST", "/albums", ["name": name])
        return try JSONDecoder().decode([String: String].self, from: data)["id"] ?? ""
    }
    static func deleteAlbum(_ id: String) async throws { try await send("DELETE", "/albums/\(id)") }
    static func addToAlbum(_ id: String, _ ids: [String]) async throws { try await send("POST", "/albums/\(id)/assets", ["ids": ids]) }
    static func removeFromAlbum(_ id: String, _ asset: String) async throws { try await send("DELETE", "/albums/\(id)/assets/\(asset)") }

    // ---- files ----
    static func libraries() async throws -> [Library] { try await get("/libraries") }
    static func list(_ lib: String, _ path: String) async throws -> [Entry] { try await (get("/files", ["lib": lib, "path": path]) as Listing).entries ?? [] }
    static func mkdir(_ lib: String, _ path: String) async throws { try await send("POST", "/files/mkdir", ["lib": lib, "path": path]) }
    static func move(_ lib: String, from: String, to: String) async throws { try await send("POST", "/files/move", ["lib": lib, "from": from, "to": to]) }
    static func deleteFile(_ lib: String, _ path: String) async throws { try await send("DELETE", "/files", nil, ["lib": lib, "path": path]) }
    static func downloadURL(_ lib: String, _ path: String) -> URL? { try? url("/files/download", ["lib": lib, "path": path]) }

    /** Uploads a file; returns false when the server already has that path (409). */
    static func upload(_ lib: String, _ path: String, file: URL) async throws -> Bool {
        var r = request(try url("/files/upload", ["lib": lib, "path": path, "overwrite": "0"]), method: "PUT")
        if let m = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate {
            r.setValue(String(Int64(m.timeIntervalSince1970 * 1000)), forHTTPHeaderField: "X-Mtime")
        }
        let resp: URLResponse
        do { (_, resp) = try await http.upload(for: r, fromFile: file) } catch { throw offline(error) }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 409 { return false }
        guard (200..<300).contains(code) else { throw ApiError(message: "上傳失敗（\(code)）", code: code) }
        return true
    }

    /** Downloads into a temporary file named [name], or the name the server gives. */
    static func download(_ url: URL, name: String? = nil) async throws -> URL {
        let tmp: URL, resp: URLResponse
        do { (tmp, resp) = try await http.download(for: request(url)) } catch { throw offline(error) }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw ApiError(message: "下載失敗（\(code)）", code: code) }
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appending(path: name ?? resp.suggestedFilename ?? url.lastPathComponent)
        try FileManager.default.moveItem(at: tmp, to: dest)
        return dest
    }

    // ---- backup devices (nekod applies the path rule) ----
    static func putDevice(_ id: String, name: String, library: String, folder: String, byMonth: Bool, rename: Bool) async throws {
        try await send("PUT", "/backup/devices/\(id)", ["name": name, "platform": "ios", "library": library, "folder": folder, "byMonth": byMonth, "rename": rename])
    }
    /** Which of these (source, size) files the NAS already has from this device. */
    static func backupCheck(_ id: String, _ items: [(String, Int64)]) async throws -> [Bool] {
        let data = try await sendData("POST", "/backup/devices/\(id)/check", ["items": items.map { ["source": $0.0, "size": $0.1] }])
        struct Done: Decodable { let done: [Bool] }
        return try JSONDecoder().decode(Done.self, from: data).done
    }
    static func backupUpload(_ id: String, source: String, name: String, file: URL, taken: Date) async throws {
        var r = request(try url("/backup/devices/\(id)/upload", ["source": source, "name": name]), method: "PUT")
        let f = ISO8601DateFormatter(); f.timeZone = .current
        r.setValue(f.string(from: taken), forHTTPHeaderField: "X-Taken")
        r.setValue(String(Int64(taken.timeIntervalSince1970 * 1000)), forHTTPHeaderField: "X-Mtime")
        let resp: URLResponse
        do { (_, resp) = try await http.upload(for: r, fromFile: file) } catch { throw offline(error) }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw ApiError(message: "上傳失敗（\(code)）", code: code) }
    }
}

func fmtBytes(_ n: Int64) -> String {
    let u = ["B", "KB", "MB", "GB", "TB"]
    var v = Double(n); var i = 0
    while v >= 1024 && i < u.count - 1 { v /= 1024; i += 1 }
    return i == 0 ? "\(n) B" : String(format: "%.1f %@", v, u[i])
}

private let week = ["日", "一", "二", "三", "四", "五", "六"]
func weekday(_ d: Date) -> String { "星期" + week[Calendar.current.component(.weekday, from: d) - 1] }
func dayLabel(_ d: Date?) -> String {
    guard let d else { return "日期不明" }
    let cal = Calendar.current, c = cal.dateComponents([.year, .month, .day], from: d)
    if cal.isDateInToday(d) { return "今天" }
    if cal.isDateInYesterday(d) { return "昨天" }
    return c.year == cal.component(.year, from: .now) ? "\(c.month!)月\(c.day!)日" : "\(c.year!)年\(c.month!)月\(c.day!)日"
}
func shortDate(_ s: String?) -> String? {
    guard let d = s.flatMap(parseDate) else { return nil }
    let c = Calendar.current.dateComponents([.month, .day], from: d)
    return "\(c.month!)月\(c.day!)日"
}
func fmtDuration(_ ms: Int64?) -> String { let t = (ms ?? 0) / 1000; return String(format: "%d:%02d", t / 60, t % 60) }
