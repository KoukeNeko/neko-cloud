import Foundation
import Security
import Observation
import Network
import CryptoKit
#if canImport(UIKit)
import UIKit
#endif

// Models, rules, ApiPaths, parseDate, normalizeServer, fmtBytes, fmtDuration live in NekoCore.swift (generated from shared/contract.json).

/** Who can open a library; owner nil means only admins own it. Not in the contract yet, so hand-written. */
struct ApiError: LocalizedError { let message: String; var code = 0; var errorDescription: String? { message } }

nonisolated struct FileSearchReply: Codable, Sendable, Hashable {
    var entries: [Entry]? = nil
    var truncated: Bool? = nil
}

nonisolated struct TrashListing: Codable, Sendable, Hashable {
    var entries: [TrashItem]? = nil
}

nonisolated struct SharedFileItem: Codable, Sendable, Hashable, Identifiable {
    let kind: String // library, item, or album
    var lib: String? = nil
    var libName: String? = nil
    var path: String? = nil
    var album: String? = nil
    let name: String
    var dir: Bool = false
    var size: Int64 = 0
    var items: Int? = nil
    var mtime: String? = nil
    var asset: String? = nil
    var by: String = ""
    var at: String = ""
    var id: String { "\(kind):\(lib ?? ""):\(path ?? ""):\(album ?? ""):\(name)" }
}

nonisolated struct SharedListing: Codable, Sendable, Hashable {
    var entries: [SharedFileItem]? = nil
}

nonisolated struct FileActivityItem: Codable, Sendable, Hashable, Identifiable {
    let by: String
    var mine: Bool = false
    let action: String
    var detail: String? = nil
    let lib: String
    let path: String
    var dir: Bool = false
    let at: String
    var id: String { "\(at)-\(action)-\(by)-\(path)" }
}

nonisolated struct FileActivityListing: Codable, Sendable, Hashable {
    var entries: [FileActivityItem]? = nil
}

nonisolated struct ItemLibraryUser: Codable, Sendable, Hashable, Identifiable {
    let username: String
    var canEdit: Bool = false
    var id: String { username }
}

nonisolated struct ItemShareMember: Codable, Sendable, Hashable, Identifiable {
    let id: String
    let username: String
    var by: String = ""
    var at: String = ""
}

nonisolated struct ItemMembersReply: Codable, Sendable, Hashable {
    var owner: String? = nil
    var library: String? = nil
    var libraryUsers: [ItemLibraryUser]? = nil
    var members: [ItemShareMember]? = nil
}

/** An album with who added each photo (asset id → username), which the contract's AlbumDetail leaves out. */
nonisolated struct AlbumPage: Decodable, Sendable, Hashable {
    let detail: AlbumDetail
    let addedBy: [String: String]
    private enum Keys: String, CodingKey { case addedBy }
    init(from d: Decoder) throws {
        detail = try AlbumDetail(from: d)
        addedBy = (try d.container(keyedBy: Keys.self).decodeIfPresent([String: String].self, forKey: .addedBy)) ?? [:]
    }
}

/** A face found in a photo; box is x, y, w, h as fractions of the image. */
nonisolated struct PhotoFace: Codable, Sendable, Hashable, Identifiable {
    let id: String
    var person: String? = nil
    var name: String? = nil
    var box: [Double]? = nil
}

/** The viewer's info: the faces in a photo and the albums (of this user) it is in. */
nonisolated struct PhotoInfo: Codable, Sendable, Hashable {
    var faces: [PhotoFace]? = nil
    var albums: [IdReply]? = nil
    var folder: String? = nil
}

/** One person's page: since when, and who they appear with most (count = photos together). */
nonisolated struct PersonDetail: Codable, Sendable, Hashable {
    let id: String
    var name: String? = nil
    var count: Int? = nil
    var since: String? = nil
    var with: [Person]? = nil
}

/** Duplicate groups and, per group, "same" (identical files) or "similar". */
nonisolated struct DuplicateReply: Codable, Sendable, Hashable {
    var groups: [[Asset]]? = nil
    var kinds: [String]? = nil
}

/** The signed-in session. The token lives in the Keychain; the server and name in UserDefaults. */
@Observable final class Auth {
    static let shared = Auth()
    private(set) var session: Session?
    var lastServer: String { UserDefaults.standard.string(forKey: "lastServer") ?? "" }

    private init() {
        let d = UserDefaults.standard
        if let server = d.string(forKey: "server"), let user = d.string(forKey: "username"), let token = Keychain.read() {
            session = Session(server: server, token: token, username: user, serverId: d.string(forKey: "serverId"), lanServer: d.string(forKey: "lanServer"))
        }
    }

    func set(_ s: Session?) {
        let d = UserDefaults.standard
        if let s {
            Keychain.write(s.token)
            d.set(s.server, forKey: "server"); d.set(s.server, forKey: "lastServer"); d.set(s.username, forKey: "username")
            d.set(s.serverId, forKey: "serverId"); d.set(s.lanServer, forKey: "lanServer")
        } else {
            Keychain.write(nil)
            for k in ["server", "username", "serverId", "lanServer"] { d.removeObject(forKey: k) }
        }
        LanRoute.lan = nil
        if s == nil { BackupUploads.shared.reset() }
        Marks.shared.reset()
        Memories.shared.reset()
        FilesCache.shared.reset()
        AlbumsCache.shared.reset()
        MusicCache.shared.reset()
        Home.shared.reset()
        session = s
        Task { await LanRoute.refresh() }
    }

    /** A renamed / newly added WAN address learned from the proven home server; nothing else changes. */
    func moveServer(to wan: String) {
        guard let s = session else { return }
        let lan = (s.lanServer ?? "").isEmpty ? s.server : s.lanServer // was a LAN-only pairing
        let next = Session(server: wan, token: s.token, username: s.username, serverId: s.serverId, lanServer: lan)
        let d = UserDefaults.standard
        d.set(next.server, forKey: "server"); d.set(next.server, forKey: "lastServer"); d.set(next.lanServer, forKey: "lanServer")
        session = next
    }
}

/**
 * Home-network shortcut. URLs are always built from the saved (WAN) server; while [lan] is set, requests
 * go to the LAN address instead. [lan] is only set after the LAN host proves it holds this session
 * (HMAC over a fresh nonce), so the token never goes over cleartext to a look-alike host on someone else's Wi-Fi.
 */
enum LanRoute {
    static var lan: String?
    private static let monitor = NWPathMonitor()

    /** Re-check on every network change (Wi-Fi ↔ cellular). Call once at launch. */
    static func start() {
        monitor.pathUpdateHandler = { _ in Task { @MainActor in lan = nil; await refresh() } }
        monitor.start(queue: .main)
    }

    nonisolated static func proof(token: String, nonce: String) -> (key: String, proof: String) {
        let th = SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
        let mac = HMAC<SHA256>.authenticationCode(for: Data(nonce.utf8), using: SymmetricKey(data: Data(th.utf8)))
        return (String(th.prefix(16)), Data(mac).map { String(format: "%02x", $0) }.joined())
    }

    /** The WAN address a proven server offers, if it is new and safe to switch to (renamed Funnel, new domain). */
    static func adoptWan(current: String, offered: String?) -> String? {
        guard let offered, !offered.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let next = normalizeServer(offered)
        guard next != current, (try? Api.checkCleartext(next)) != nil else { return nil }
        return next
    }

    static func refresh() async {
        // http:// servers are LAN-only pairings (cleartext rule), so they can also learn a WAN address.
        guard let s = Auth.shared.session,
              let lan = (s.lanServer ?? "").isEmpty ? (s.server.hasPrefix("http://") ? s.server : nil) : s.lanServer
        else { LanRoute.lan = nil; return }
        let nonce = (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
        let want = proof(token: s.token, nonce: nonce)
        var c = URLComponents(string: lan + NekoRules.apiPrefix + ApiPaths.health)
        c?.queryItems = [URLQueryItem(name: "key", value: want.key), URLQueryItem(name: "nonce", value: nonce)]
        guard let url = c?.url else { return }
        var r = URLRequest(url: url); r.timeoutInterval = 0.8
        let h = (try? await URLSession.shared.data(for: r)).flatMap { try? JSONDecoder().decode(HealthStatus.self, from: $0.0) }
        guard let h, h.proof == want.proof, Auth.shared.session == s else { LanRoute.lan = nil; return }
        if let next = adoptWan(current: s.server, offered: h.wan) { Auth.shared.moveServer(to: next) }
        LanRoute.lan = lan == Auth.shared.session?.server ? nil : lan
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
        guard let s = Auth.shared.session else { throw ApiError(message: "請先登入。", code: 401) }
        return s
    }

    /** [libs] become repeated lib= items, which narrow photo and music lists to those libraries. */
    static func url(_ path: String, _ q: [String: String?] = [:], libs: [String] = []) throws -> URL {
        var c = URLComponents(string: try session().server + NekoRules.apiPrefix + path)!
        let items = q.compactMap { k, v in v.map { URLQueryItem(name: k, value: $0) } } + libs.map { URLQueryItem(name: "lib", value: $0) }
        if !items.isEmpty { c.queryItems = items }
        return c.url!
    }

    /** An authorized request for [url]; used for thumbnails and video too. */
    static func request(_ url: URL, method: String = "GET") -> URLRequest {
        var r = URLRequest(url: routed(url))
        r.httpMethod = method
        if let s = Auth.shared.session, url.absoluteString.hasPrefix(s.server) { r.setValue("Bearer \(s.token)", forHTTPHeaderField: "Authorization") }
        return r
    }

    /** [url] (built from the saved server) pointed at the LAN while Route has proven it. */
    static func routed(_ url: URL) -> URL {
        guard let s = Auth.shared.session, let lan = LanRoute.lan, url.absoluteString.hasPrefix(s.server) else { return url }
        return URL(string: lan + url.absoluteString.dropFirst(s.server.count)) ?? url
    }

    /** Cleartext only inside the home network; a public host over http:// would expose the token and photos. */
    static func checkCleartext(_ base: String) throws {
        if let u = URL(string: base), u.scheme == "http", !isLocalHost(u.host ?? "") {
            throw ApiError(message: "無法以未加密的 http:// 連線到外部網路位址。請改用 https:// 開頭的位址。")
        }
    }

    static var authHeaders: [String: String] { Auth.shared.session.map { ["Authorization": "Bearer \($0.token)"] } ?? [:] }

    static func thumbURL(_ id: String) -> URL? { try? url(ApiPaths.photoThumb(id)) }
    static func originalURL(_ id: String) -> URL? { try? url(ApiPaths.photoOriginal(id)) }
    static func faceURL(_ id: String) -> URL? { try? url(ApiPaths.personFace(id)) }
    static func motionURL(_ id: String) -> URL? { try? url(ApiPaths.photoMotion(id)) }

    /** A failed connection as a message to show, except when the page asking went away. */
    static func offline(_ e: Error) -> Error {
        if e is CancellationError || (e as? URLError)?.code == .cancelled { return CancellationError() }
        return ApiError(message: "無法連線到 NAS：\(e.localizedDescription)")
    }

    @discardableResult
    static func call(_ req: URLRequest) async throws -> Data {
        let data: Data, resp: URLResponse
        do { (data, resp) = try await http.data(for: req) } catch {
            if let again = wanRetry(req, after: error) { return try await call(again) }
            throw offline(error)
        }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if (200..<300).contains(code) { return data }
        if code == 401 { Auth.shared.set(nil) }
        // A proxy in front of a NAS that is down or restarting answers for it: treat that as no connection.
        if (502...504).contains(code) { throw ApiError(message: "無法連線到 NAS：伺服器沒有回應（\(code)）") }
        let msg = (try? JSONDecoder().decode(ApiErrorBody.self, from: data))?.error
        throw ApiError(message: msg ?? "伺服器傳回錯誤（\(code)）。請稍後再試一次。", code: code)
    }

    /** Left home mid-session: drops the LAN route and gives [req] back pointed at the WAN, or nil when that does not apply. */
    static func wanRetry(_ req: URLRequest, after error: Error) -> URLRequest? {
        guard let lan = LanRoute.lan, let s = Auth.shared.session, let u = req.url?.absoluteString, u.hasPrefix(lan),
              (error as? URLError)?.code != .cancelled, !(error is CancellationError) else { return nil }
        LanRoute.lan = nil
        var again = req
        again.url = URL(string: s.server + u.dropFirst(lan.count))
        return again
    }

    private static let offlineDir: URL = {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "api")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    /** Set while answers come from the disk copy; a toast says so once when the NAS stops answering. */
    static var offline = false {
        didSet { if offline && !oldValue { Toast.shared.show("無法連線到 NAS，顯示上次載入的內容") } }
    }

    /** While set, `get` answers only from the disk copy, so a page can show its last contents before the NAS replies. */
    @TaskLocal static var storedOnly = false

    /** Decodes off the main thread: a large folder listing or timeline should not stall a frame. */
    @concurrent nonisolated static func decode<T: Decodable & Sendable>(_ type: T.Type, from data: Data) async throws -> T {
        try JSONDecoder().decode(T.self, from: data)
    }

    /** The disk copy of an answer, read and decoded off the main thread; nil when there is none. */
    @concurrent nonisolated private static func stored<T: Decodable & Sendable>(_ type: T.Type, at file: URL) async -> T? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    /** Every answer is kept on disk (per sign-in), and shown again when the NAS cannot be reached. */
    static func get<T: Decodable & Sendable>(_ path: String, _ q: [String: String?] = [:], libs: [String] = []) async throws -> T {
        let u = try url(path, q, libs: libs)
        let key = (Auth.shared.session?.token ?? "") + u.absoluteString
        let file = offlineDir.appending(path: SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined())
        if storedOnly {
            // No copy yet is not an error the page should show; the network load follows.
            guard let value = await stored(T.self, at: file) else { throw CancellationError() }
            return value
        }
        do {
            let data = try await call(request(u))
            let value = try await decode(T.self, from: data)
            Task.detached(priority: .utility) { try? data.write(to: file) }
            offline = false
            return value
        } catch let e as ApiError where e.code == 0 { // no connection; server errors keep their code
            guard let value = await stored(T.self, at: file) else { throw e }
            offline = true
            return value
        }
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

    /** POSTs JSON before sign-in (login and pairing) and decodes the reply, turning server errors into readable messages. */
    private static func postPublic<T: Decodable>(_ base: String, _ path: String, _ body: [String: Any]) async throws -> T {
        try checkCleartext(base)
        guard let u = URL(string: base + NekoRules.apiPrefix + path) else { throw ApiError(message: "NAS 位址格式不正確。請確認後再試一次。") }
        var r = URLRequest(url: u)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        let data: Data, resp: URLResponse
        do { (data, resp) = try await http.data(for: r) } catch { throw ApiError(message: "無法連線到 \(base)（\(error.localizedDescription)）。請確認網路連線與 NAS 位址後再試一次。") }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw ApiError(message: (try? JSONDecoder().decode(ApiErrorBody.self, from: data))?.error ?? "伺服器傳回錯誤（\(code)）。請稍後再試一次。", code: code)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    private static var device: [String: Any] {
        #if os(macOS)
        ["deviceName": Host.current().localizedName ?? "Mac", "platform": "macos"]
        #else
        ["deviceName": UIDevice.current.name, "platform": "ios"]
        #endif
    }

    static func login(server: String, user: String, password: String) async throws -> Session {
        let base = normalizeServer(server)
        let reply: LoginReply = try await postPublic(base, ApiPaths.login, device.merging(["username": user, "password": password]) { $1 })
        return Session(server: base, token: reply.token, username: reply.user.username, serverId: reply.serverId, lanServer: reply.lanServer)
    }

    /** Result of claiming or polling a pairing link: signed in, or waiting for approval on the web. */
    enum Pairing {
        case done(Session)
        case waiting(base: String, link: PairLink, id: String, verifyCode: String, pollToken: String)
    }

    private static func pairResult(_ base: String, _ link: PairLink, _ r: PairClaimReply) throws -> Pairing {
        switch r.status {
        case "approved":
            guard let token = r.token else { throw ApiError(message: "伺服器沒有傳回登入憑證。請再試一次。") }
            let wan = r.wanServer.flatMap { $0.isEmpty ? nil : $0 } ?? link.wan
            let lan = r.lanServer.flatMap { $0.isEmpty ? nil : $0 } ?? link.lan
            // Save WAN as the canonical address; Route switches to LAN while at home.
            return .done(Session(server: wan.isEmpty ? lan : wan, token: token, username: r.user?.username ?? "", serverId: r.serverId, lanServer: lan))
        case "pending":
            return .waiting(base: base, link: link, id: r.id ?? "", verifyCode: r.verifyCode ?? "", pollToken: r.pollToken ?? "")
        case "rejected": throw ApiError(message: "配對要求已在網頁上被拒絕。")
        case "expired": throw ApiError(message: "配對碼已過期。請在網頁重新產生 QR Code。")
        default: throw ApiError(message: "無法辨識的配對狀態（\(r.status)）。請在網頁重新產生 QR Code。")
        }
    }

    /** Claims a nekocloud://pair link (from the QR code), trying the home address first. */
    static func claimPair(_ raw: String) async throws -> Pairing {
        guard let link = parsePairUri(raw) else { throw ApiError(message: "這不是 Neko Cloud 的配對 QR Code。請在網頁重新產生後再掃描。") }
        // await can't sit inside a && / || autoclosure; probe only when both routes exist.
        let lanFirst = link.lan.isEmpty ? false : link.wan.isEmpty ? true : await answers(link.lan)
        let base = lanFirst ? link.lan : link.wan
        return try pairResult(base, link, try await postPublic(base, ApiPaths.pairClaim, device.merging(["code": link.code]) { $1 }))
    }

    /** A still-pending poll reply carries no id/pollToken, so keep the ones from the claim. */
    static func pollPair(_ w: Pairing) async throws -> Pairing {
        guard case let .waiting(base, link, id, _, pollToken) = w else { return w }
        let next = try pairResult(base, link, try await postPublic(base, ApiPaths.pairPoll, ["id": id, "pollToken": pollToken]))
        if case .waiting = next { return w }
        return next
    }

    private static func answers(_ base: String) async -> Bool {
        guard let u = URL(string: base + NekoRules.apiPrefix + ApiPaths.health) else { return false }
        var r = URLRequest(url: u); r.timeoutInterval = 0.8
        return ((try? await URLSession.shared.data(for: r))?.1 as? HTTPURLResponse)?.statusCode == 200
    }

    // ---- photos ----
    /** [lib] with [dir] is one folder; [libs] narrows the whole timeline to several libraries. */
    /** [with] narrows a [person] to photos with that other person too; [only] to photos of them alone. */
    static func timeline(cursor: String?, kind: String? = nil, fav: Bool = false, q: String? = nil, lib: String? = nil, dir: String? = nil, person: String? = nil, with: String? = nil, only: Bool = false, place: String? = nil, libs: [String] = [], limit: Int = NekoRules.defaultTimelineLimit) async throws -> Timeline {
        let query: [String: String?] = ["cursor": cursor, "kind": kind, "fav": fav ? "1" : nil, "q": q, "lib": lib, "dir": dir, "person": person,
                                        "with": with, "only": only ? "1" : nil, "place": place, "limit": String(limit)]
        return try await get(ApiPaths.photosTimeline, query, libs: libs)
    }
    static func months(libs: [String] = []) async throws -> [Month] { try await get(ApiPaths.photosMonths, libs: libs) }
    /** Pull-to-refresh: the NAS looks again for files added outside Neko; it skips a library it scanned in the last minute. */
    static func rescan(libs: [String] = []) async throws { _ = try await call(request(url(ApiPaths.librariesRescan, libs: libs), method: "POST")) }
    static func search(_ q: String) async throws -> SearchResult { try await get(ApiPaths.photosSearch, ["q": q]) }
    static func memories() async throws -> [Memory] { try await get(ApiPaths.photosMemories) }
    static func people() async throws -> People { try await get(ApiPaths.people) }
    static func places() async throws -> [Asset] { try await (get(ApiPaths.photosPlaces) as Timeline).assets ?? [] }
    static func deleted() async throws -> [Asset] { try await (get(ApiPaths.photosDeleted) as Timeline).assets ?? [] }
    static func favoriteIds() async throws -> Set<String> { Set(try await get(ApiPaths.photosFavorites) as [String]? ?? []) }
    static func setFavorite(_ id: String, _ on: Bool) async throws { try await send(on ? "PUT" : "DELETE", on ? ApiPaths.photoFavoritePut(id) : ApiPaths.photoFavoriteDelete(id)) }
    static func deletePhoto(_ id: String, permanent: Bool = false) async throws { try await send("DELETE", ApiPaths.photoDelete(id), nil, ["permanent": permanent ? "1" : nil]) }
    static func restorePhoto(_ id: String) async throws { try await send("POST", ApiPaths.photoRestore(id)) }
    /** [threshold] is how alike two photos must look to count (the web's 0.97 / 0.95 / 0.92). */
    static func duplicates(threshold: String) async throws -> DuplicateReply { try await get(ApiPaths.photosDuplicates, ["threshold": threshold]) }
    /** "Not duplicates": the NAS stops grouping these photos together. */
    static func dismissDuplicates(_ ids: [String]) async throws { try await send("POST", ApiPaths.photosDuplicatesDismiss, ["ids": ids]) }
    static func photoInfo(_ id: String) async throws -> PhotoInfo { try await get(ApiPaths.photoInfo(id)) }
    static func person(_ id: String) async throws -> PersonDetail { try await get(ApiPaths.person(id)) }
    /** Tags a face as an existing [person], or as a new person called [name]. */
    static func assignFace(_ id: String, person: String? = nil, name: String? = nil) async throws {
        let body: [String: Any] = person.map { ["person": $0] } ?? ["name": name ?? ""]
        try await send("PUT", ApiPaths.faceAssign(id), body)
    }
    static func renamePerson(_ id: String, _ name: String) async throws { try await send("PUT", ApiPaths.personUpdate(id), ["name": name]) }
    static func hidePerson(_ id: String, _ hidden: Bool) async throws { try await send("PUT", ApiPaths.personUpdate(id), ["hidden": hidden]) }
    static func mergePerson(_ id: String, into: String) async throws { try await send("POST", ApiPaths.personMerge(id), ["into": into]) }
    static func shares() async throws -> [Share] { try await get(ApiPaths.shares) }
    static func deleteShare(_ token: String) async throws { try await send("DELETE", ApiPaths.shareDelete(token)) }
    // url: the server's public link (Funnel/WAN), so it works outside the LAN; older servers omit it.
    static func shareURL(_ s: Share) -> URL? {
        let u = s.url ?? ""
        return u.isEmpty ? Auth.shared.session.flatMap { URL(string: $0.server + s.path) } : URL(string: u)
    }
    /** Creates a public link for an album, photos, or a file/folder; [days] 0 means it never expires. */
    static func createShare(albumId: String? = nil, ids: [String] = [], lib: String? = nil, path: String? = nil, title: String? = nil, days: Int = 0) async throws -> URL? {
        shareURL(try await newShare(albumId: albumId, ids: ids, lib: lib, path: path, title: title, days: days))
    }
    static func newShare(albumId: String? = nil, ids: [String] = [], lib: String? = nil, path: String? = nil, title: String? = nil, days: Int = 0) async throws -> Share {
        var body: [String: Any]
        if let lib, let path { body = ["lib": lib, "path": path] }
        else if let albumId { body = ["albumId": albumId] }
        else { body = ["ids": ids] }
        if let title { body["title"] = title }
        if days > 0 { body["days"] = days }
        return try JSONDecoder().decode(Share.self, from: try await sendData("POST", ApiPaths.shareCreate, body))
    }
    /** Changes a link: "days" (0 never expires), "password" ("" removes it), or "allowDownload". */
    static func updateShare(_ token: String, _ body: [String: Any]) async throws -> Share {
        try JSONDecoder().decode(Share.self, from: try await sendData("PUT", ApiPaths.shareUpdate(token), body))
    }
    static func albums() async throws -> [Album] { try await get(ApiPaths.albums) }
    static func collections() async throws -> Collections { try await get(ApiPaths.photosCollections) }
    static func album(_ id: String) async throws -> AlbumPage { try await get(ApiPaths.album(id)) }
    static func createAlbum(_ name: String) async throws -> String {
        let data = try await sendData("POST", ApiPaths.albumCreate, ["name": name])
        return try JSONDecoder().decode(IdReply.self, from: data).id
    }
    static func renameAlbum(_ id: String, _ name: String) async throws { try await send("PUT", ApiPaths.albumRename(id), ["name": name]) }
    static func deleteAlbum(_ id: String) async throws { try await send("DELETE", ApiPaths.albumDelete(id)) }
    static func addToAlbum(_ id: String, _ ids: [String]) async throws { try await send("POST", ApiPaths.albumAddAssets(id), ["ids": ids]) }
    static func removeFromAlbum(_ id: String, _ asset: String) async throws { try await send("DELETE", ApiPaths.albumRemoveAsset(id, asset)) }
    static func users() async throws -> [String] { try await get(ApiPaths.users) }
    static func addMember(_ album: String, _ user: String) async throws { try await send("POST", ApiPaths.albumAddMember(album), ["username": user]) }
    static func removeMember(_ album: String, _ user: String) async throws { try await send("DELETE", ApiPaths.albumRemoveMember(album, user)) }

    // ---- files ----
    static func libraries() async throws -> [Library] { try await get(ApiPaths.libraries) }
    static func libraryMembers(_ lib: String) async throws -> LibraryMembers { try await get(ApiPaths.libraryMembers(lib)) }
    static func putLibraryMember(_ lib: String, _ user: String, canEdit: Bool) async throws { try await send("PUT", ApiPaths.libraryMemberPut(lib), ["username": user, "canEdit": canEdit]) }
    static func removeLibraryMember(_ lib: String, _ userId: String) async throws { try await send("DELETE", ApiPaths.libraryMemberDelete(lib, userId)) }
    static func list(_ lib: String, _ path: String) async throws -> [Entry] { try await (get(ApiPaths.files, ["lib": lib, "path": path]) as Listing).entries ?? [] }
    static func stat(_ lib: String, _ path: String) async throws -> Entry { try await get(ApiPaths.fileStat, ["lib": lib, "path": path]) }
    static func mkdir(_ lib: String, _ path: String) async throws { try await send("POST", ApiPaths.fileMkdir, ["lib": lib, "path": path]) }
    static func move(_ lib: String, from: String, to: String) async throws { try await send("POST", ApiPaths.fileMove, ["lib": lib, "from": from, "to": to]) }
    static func copyFile(_ lib: String, _ path: String) async throws -> Entry {
        try JSONDecoder().decode(Entry.self, from: try await sendData("POST", ApiPaths.fileCopy, ["lib": lib, "path": path]))
    }
    static func deleteFile(_ lib: String, _ path: String, permanent: Bool = false) async throws {
        try await send("DELETE", ApiPaths.fileDelete, nil, ["lib": lib, "path": path, "permanent": permanent ? "1" : nil])
    }
    static func downloadURL(_ lib: String, _ path: String) -> URL? { try? url(ApiPaths.fileDownload, ["lib": lib, "path": path]) }
    static func zipURL(_ lib: String, paths: [String]) -> URL? {
        guard let s = Auth.shared.session, var c = URLComponents(string: s.server + NekoRules.apiPrefix + ApiPaths.fileZip) else { return nil }
        c.queryItems = [URLQueryItem(name: "lib", value: lib)] + paths.map { URLQueryItem(name: "path", value: $0) }
        return c.url
    }
    static func searchFiles(_ q: String, lib: String? = nil) async throws -> FileSearchReply {
        try await get(ApiPaths.fileSearch, ["q": q, "lib": lib])
    }
    static func recentFiles() async throws -> [Entry] { try await (get(ApiPaths.fileRecent) as Listing).entries ?? [] }
    static func starredFiles() async throws -> [Entry] { try await (get(ApiPaths.fileStarred) as Listing).entries ?? [] }
    static func setFileStarred(_ lib: String, _ path: String, _ on: Bool) async throws {
        if on { try await send("PUT", ApiPaths.fileStar, ["lib": lib, "path": path]) }
        else { try await send("DELETE", ApiPaths.fileUnstar, nil, ["lib": lib, "path": path]) }
    }
    static func trashFiles() async throws -> [TrashItem] { try await (get(ApiPaths.fileTrash) as TrashListing).entries ?? [] }
    static func restoreFile(_ lib: String, _ path: String) async throws { try await send("POST", ApiPaths.fileRestore, ["lib": lib, "path": path]) }
    static func emptyFileTrash() async throws { try await send("DELETE", ApiPaths.fileTrashEmpty) }
    static func fileOpened(_ lib: String, _ path: String) async { try? await send("POST", ApiPaths.fileOpened, ["lib": lib, "path": path]) }
    static func sharedWithMe() async throws -> [SharedFileItem] { try await (get(ApiPaths.filesSharedWithMe) as SharedListing).entries ?? [] }
    static func fileVersions(_ lib: String, _ path: String) async throws -> [Entry] {
        try await (get(ApiPaths.fileVersions, ["lib": lib, "path": path]) as Listing).entries ?? []
    }
    static func restoreFileVersion(_ lib: String, _ path: String, version: String) async throws {
        try await send("POST", ApiPaths.fileVersionRestore, ["lib": lib, "path": path, "version": version])
    }
    static func fileActivity(_ lib: String, _ path: String) async throws -> [FileActivityItem] {
        try await (get(ApiPaths.fileActivity, ["lib": lib, "path": path]) as FileActivityListing).entries ?? []
    }
    static func fileMembers(_ lib: String, _ path: String) async throws -> ItemMembersReply {
        try await get(ApiPaths.fileMembers, ["lib": lib, "path": path])
    }
    static func addFileMember(_ lib: String, _ path: String, username: String) async throws {
        try await send("PUT", ApiPaths.fileMemberAdd, ["lib": lib, "path": path, "username": username])
    }
    static func removeFileMember(_ lib: String, _ path: String, userId: String) async throws {
        try await send("DELETE", ApiPaths.fileMemberRemove, nil, ["lib": lib, "path": path, "user": userId])
    }
    /** What happened lately in every library the user can see (others' opens are private). */
    static func activityFeed() async throws -> [FileActivityItem] { try await (get(ApiPaths.activityFeed) as FileActivityListing).entries ?? [] }
    /** 最近: [kind] is all, opened (by me), uploaded (by me) or others (changed by someone else). */
    static func recentActivity(kind: String = "all") async throws -> [RecentItem] {
        try await (get(ApiPaths.activityRecent, ["kind": kind]) as RecentListing).entries ?? []
    }

    /**
     * Uploads a file; with [rename] true keeps both on conflict, else returns false on 409.
     * [replace] overwrites instead, and the old copy goes to the file's version history.
     */
    static func upload(_ lib: String, _ path: String, file: URL, rename: Bool = false, replace: Bool = false) async throws -> Bool {
        var r = request(try url(ApiPaths.fileUpload, ["lib": lib, "path": path, "overwrite": replace ? "1" : "0", "rename": rename ? "1" : nil]), method: "PUT")
        if let m = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate {
            r.setValue(String(Int64(m.timeIntervalSince1970 * 1000)), forHTTPHeaderField: "X-Mtime")
        }
        let size = Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        let code: Int
        if size > NekoRules.uploadChunkBytes {
            code = try await sendChunked(r, file: file, size: size)
        } else {
            let resp: URLResponse
            do { (_, resp) = try await http.upload(for: r, fromFile: file) } catch { throw offline(error) }
            code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        }
        if code == 409 { return false }
        guard (200..<300).contains(code) else { throw ApiError(message: "無法上傳（\(code)）。請稍後再試一次。", code: code) }
        return true
    }

    /**
     * Proxies such as Cloudflare refuse a body over 100 MB, so a larger file goes up in chunks the server stages
     * (PUT /uploads/{id}), and the last one goes in [req] with &part=<id>. Returns that last reply's status code.
     */
    static func sendChunked(_ req: URLRequest, file: URL, size: Int64) async throws -> Int {
        let h = try FileHandle(forReadingFrom: file)
        defer { try? h.close() }
        let part = UUID().uuidString, chunk = NekoRules.uploadChunkBytes
        var at: Int64 = 0
        while at + chunk < size {
            let data = try h.read(upToCount: Int(chunk)) ?? Data()
            let r = request(try url(ApiPaths.uploadPart(part), ["offset": String(at)]), method: "PUT")
            let resp: URLResponse
            do { (_, resp) = try await http.upload(for: r, from: data) } catch { throw offline(error) }
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200 else { throw ApiError(message: "無法上傳（\(code)）。請稍後再試一次。", code: code) }
            at += chunk
        }
        var r = req
        var c = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)!
        c.queryItems = (c.queryItems ?? []) + [URLQueryItem(name: "part", value: part)]
        r.url = c.url
        let last = try h.readToEnd() ?? Data()
        let resp: URLResponse
        do { (_, resp) = try await http.upload(for: r, from: last) } catch { throw offline(error) }
        return (resp as? HTTPURLResponse)?.statusCode ?? 0
    }

    /** Uploads in-memory data (e.g. from PhotosPicker). */
    static func uploadData(_ lib: String, _ path: String, data: Data, rename: Bool = true) async throws -> Bool {
        if Int64(data.count) > NekoRules.uploadChunkBytes { // a long video: sent in chunks from a file
            let tmp = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            try data.write(to: tmp)
            defer { try? FileManager.default.removeItem(at: tmp) }
            return try await upload(lib, path, file: tmp, rename: rename)
        }
        let r = request(try url(ApiPaths.fileUpload, ["lib": lib, "path": path, "overwrite": "0", "rename": rename ? "1" : nil]), method: "PUT")
        let resp: URLResponse
        do { (_, resp) = try await http.upload(for: r, from: data) } catch { throw offline(error) }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 409 { return false }
        guard (200..<300).contains(code) else { throw ApiError(message: "無法上傳（\(code)）。請稍後再試一次。", code: code) }
        return true
    }

    /** Downloads into a temporary file named [name], or the name the server gives. */
    static func download(_ url: URL, name: String? = nil) async throws -> URL {
        let tmp: URL, resp: URLResponse
        do { (tmp, resp) = try await http.download(for: request(url)) } catch { throw offline(error) }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw ApiError(message: "無法下載（\(code)）。請稍後再試一次。", code: code) }
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appending(path: name ?? resp.suggestedFilename ?? url.lastPathComponent)
        try FileManager.default.moveItem(at: tmp, to: dest)
        return dest
    }

    static func health() async throws -> HealthStatus {
        guard let s = Auth.shared.session, let u = URL(string: (LanRoute.lan ?? s.server) + NekoRules.apiPrefix + ApiPaths.health) else {
            throw ApiError(message: "請先登入。", code: 401)
        }
        let (data, resp) = try await http.data(for: URLRequest(url: u))
        guard (200..<300).contains((resp as? HTTPURLResponse)?.statusCode ?? 0) else {
            throw ApiError(message: "無法取得伺服器狀態。請稍後再試一次。")
        }
        return try JSONDecoder().decode(HealthStatus.self, from: data)
    }
    static func changePassword(current: String, next: String) async throws {
        try await send("POST", ApiPaths.changePassword, ["current": current, "password": next])
    }
    static func sessions() async throws -> [SessionInfo] { try await get(ApiPaths.sessions) }
    static func revokeSession(_ id: String) async throws { try await send("DELETE", ApiPaths.sessionDelete(id)) }

    // ---- backup devices (nekod applies the path rule) ----
    static func putDevice(_ id: String, name: String, library: String, folder: String, byMonth: Bool, rename: Bool) async throws {
        try await send("PUT", ApiPaths.backupDevicePut(id), ["name": name, "platform": Backup.platform, "library": library, "folder": folder, "byMonth": byMonth, "rename": rename])
    }
    /** Which of these (source, size) files the NAS already has from this device, and which asset each one is. */
    static func backupCheck(_ id: String, _ items: [(String, Int64)]) async throws -> BackupCheckReply {
        let data = try await sendData("POST", ApiPaths.backupCheck(id), ["items": items.map { ["source": $0.0, "size": $0.1] }])
        return try JSONDecoder().decode(BackupCheckReply.self, from: data)
    }
    /** Sends [file] (an outbox copy, removed once sent) through the background session. */
    static func backupUpload(_ id: String, source: String, name: String, file: URL, taken: Date) async throws {
        let u = try url(ApiPaths.backupUpload(id), ["source": source, "name": name])
        var r = request(u, method: "PUT")
        // Always the saved server, never the LAN route: the system may retry a background upload on another
        // network, long after the LAN host proved itself, and the request carries the token.
        r.url = u
        let f = ISO8601DateFormatter(); f.timeZone = .current
        r.setValue(f.string(from: taken), forHTTPHeaderField: "X-Taken")
        r.setValue(String(Int64(taken.timeIntervalSince1970 * 1000)), forHTTPHeaderField: "X-Mtime")
        let code: Int
        let size = Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        if size > NekoRules.uploadChunkBytes {
            // The background session sends one request per file; chunks go through the app's own session instead.
            defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) } // the outbox copy
            code = try await sendChunked(r, file: file, size: size)
        } else {
            do { code = try await BackupUploads.shared.send(r, file: file, source: source) } catch { throw offline(error) }
        }
        guard (200..<300).contains(code) else { throw ApiError(message: "無法上傳（\(code)）。請稍後再試一次。", code: code) }
    }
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
