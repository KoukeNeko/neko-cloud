import SwiftUI
import AVFoundation
import MediaPlayer

// Music models; hand-written until the contract generator covers them.

nonisolated struct Track: Codable, Sendable, Hashable, Identifiable {
    let id: String
    let title: String
    let artist: String
    let album: String
    let albumArtist: String
    let albumId: String
    let artistId: String
    let track: Int
    let disc: Int
    let year: Int
    let genre: String
    let durationMs: Int64
    let codec: String
    let sampleRate: Int
    let bitDepth: Int
    let bitrate: Int
    let hasCover: Bool
    let addedAt: String
    let fav: Bool
    /** The signed-in user's listens; older servers omit it. */
    var plays: Int? = nil
    /** The file's name on the NAS ("01 Rain.flac"); older servers omit it. */
    var file: String? = nil
    /** Only in a playlist: this entry's id there (the same track may be in it twice). */
    var itemId: Int? = nil

    var coverId: String? { hasCover ? id : nil }
}

nonisolated struct MusicAlbum: Codable, Sendable, Hashable, Identifiable {
    let id: String
    let title: String
    let artist: String
    let artistId: String
    let year: Int
    var released: String? = nil // 2021-01-06; "" or missing when the tags give only a year
    let tracks: Int
    let durationMs: Int64
    var coverId: String? = nil
    let codec: String
    let bitDepth: Int
    let sampleRate: Int
    let addedAt: String
}

nonisolated struct MusicArtist: Codable, Sendable, Hashable, Identifiable {
    let id: String
    let name: String
    let albums: Int
    let tracks: Int
    var coverId: String? = nil
}

nonisolated struct Playlist: Codable, Sendable, Hashable, Identifiable {
    let id: String
    let name: String
    let tracks: Int
    let durationMs: Int64
    var coverId: String? = nil
    let updatedAt: String
}

nonisolated struct MusicSummary: Codable, Sendable, Hashable {
    let albums: Int
    let tracks: Int
    let artists: Int
    var source: String? = nil
    /** Songs found but not yet indexed, in the chosen sources. */
    var pending: Int? = nil
    /** A scan of a chosen source is still looking for files. */
    var scanning: Bool? = nil
    /** The NAS can list songs by the time of day and the year they are played (played=slot, played=year). */
    var playSlots: Bool? = nil
    /** Audio files on disk in the chosen sources, as of the NAS's last file-index pass; nil until counted. */
    var files: Int? = nil
    /** Every library the user can see (with or without music), whatever the source choice. */
    var libraries: [MusicLibrary]? = nil
    /** Where uploads go: the library and folder holding most of the music, if the user may write there. */
    var uploadLib: String? = nil
    var uploadDir: String? = nil
    /** The server keeps listening history (最近播放, 最常播放); older ones do not. */
    var plays: Bool? = nil
    /** The libraries chosen as music sources, kept on the NAS for every device; [] is every library, nil an older NAS. */
    var musicLibs: [String]? = nil
}

nonisolated struct MusicLibrary: Codable, Sendable, Hashable { let id: String; let name: String; let tracks: Int }

/**
 * One of each song: the same file kept in two libraries (a backup of the music folder, say) is listed once,
 * as the copy that is a favorite or played most. Playlists keep what was added to them.
 */
nonisolated func distinctSongs(_ tracks: [Track]) -> [Track] {
    func key(_ t: Track) -> String { "\(t.albumId)|\(t.disc)|\(t.track)|\(t.title)|\(t.durationMs / 1000)" }
    func rank(_ t: Track) -> (Int, Int) { (t.fav ? 1 : 0, t.plays ?? 0) }
    var best: [String: Track] = [:]
    for t in tracks {
        let k = key(t)
        if let b = best[k], rank(b) >= rank(t) { continue }
        best[k] = t
    }
    var seen = Set<String>()
    return tracks.compactMap { t in
        let k = key(t)
        return seen.insert(k).inserted ? best[k] : nil
    }
}

extension MusicSummary {
    /** The libraries offered as music sources. */
    var sources: [LibScope.Offer] { (libraries ?? []).map { LibScope.Offer(id: $0.id, name: $0.name, count: $0.tracks) } }
}

nonisolated struct MusicAlbumDetail: Codable, Sendable, Hashable { let album: MusicAlbum; let tracks: [Track] }
nonisolated struct MusicArtistDetail: Codable, Sendable, Hashable { let artist: MusicArtist; let albums: [MusicAlbum] }
nonisolated struct PlaylistDetail: Codable, Sendable, Hashable { let playlist: Playlist; let tracks: [Track] }
private nonisolated struct LyricsReply: Codable {
    nonisolated struct Word: Codable { let t: Double; let d: Double; let text: String; var bg: Bool? = nil }
    nonisolated struct Line: Codable {
        let t: Double
        var end: Double? = nil
        let text: String
        var words: [Word]? = nil
        var tr: String? = nil
        var roma: String? = nil
        var kana: String? = nil
        var ruby: [Lyrics.Ruby]? = nil
        var duet: Bool? = nil
    }
    let lyrics: String
    let synced: Bool
    /** Newer servers: where the lyrics came from and timed lines with words, translation and romanization. */
    var source: String? = nil
    var lines: [Line]? = nil
    var alternatives: [LyricsReply]? = nil
    var quick: Bool? = nil

    var version: Lyrics {
        guard let lines, !lines.isEmpty else { return Lyrics(text: lyrics, synced: synced, source: source) }
        return Lyrics(source: source, synced: synced, lines: lines.enumerated().map { i, line in
            Lyrics.Line(id: i, time: synced ? line.t : nil, text: line.text, end: line.end,
                        words: (line.words ?? []).map { Lyrics.Word(time: $0.t, duration: $0.d, text: $0.text, background: $0.bg == true) },
                        translation: line.tr, romanization: line.roma, katakana: line.kana, ruby: line.ruby ?? [], duet: line.duet == true)
        })
    }
}

extension Api {
    // The library lists follow the music source choice; playlists, streams and covers never do.
    static func musicSummary() async throws -> MusicSummary { try await get(ApiPaths.music, libs: LibScope.music.libs) }
    static func setMusicSources(_ libs: [String]) async throws { try await send("PUT", ApiPaths.musicSources, ["libs": libs]) }
    static func musicAlbums() async throws -> [MusicAlbum] { try await get(ApiPaths.musicAlbums, libs: LibScope.music.libs) }
    static func musicAlbum(_ id: String) async throws -> MusicAlbumDetail {
        let d: MusicAlbumDetail = try await get(ApiPaths.musicAlbum(id), libs: LibScope.music.libs)
        return MusicAlbumDetail(album: d.album, tracks: distinctSongs(d.tracks))
    }
    static func musicArtists() async throws -> [MusicArtist] { try await get(ApiPaths.musicArtists, libs: LibScope.music.libs) }
    static func musicArtist(_ id: String) async throws -> MusicArtistDetail { try await get(ApiPaths.musicArtist(id), libs: LibScope.music.libs) }
    /** [played] is "recent" (last played first) or "top" (most played this month). */
    static func tracks(fav: Bool = false, artist: String? = nil, q: String? = nil, played: String? = nil) async throws -> [Track] {
        distinctSongs(try await get(ApiPaths.musicTracks, ["fav": fav ? "1" : nil, "artist": artist, "q": q, "played": played], libs: LibScope.music.libs))
    }
    /** The songs most played at [slot] (morning, afternoon, evening, night or weekend) in this device's time zone. */
    static func tracks(slot: String) async throws -> [Track] {
        distinctSongs(try await get(ApiPaths.musicTracks, ["played": "slot", "slot": slot, "tz": TimeZone.current.identifier], libs: LibScope.music.libs))
    }
    /** The 50 songs most played in [year], in this device's time zone. */
    static func tracks(year: Int) async throws -> [Track] {
        distinctSongs(try await get(ApiPaths.musicTracks, ["played": "year", "year": String(year), "tz": TimeZone.current.identifier], libs: LibScope.music.libs))
    }
    static func recordPlay(_ id: String) async throws { try await send("POST", ApiPaths.musicPlay(id)) }
    static func coverURL(_ id: String?) -> URL? { id.flatMap { try? url(ApiPaths.musicCover($0)) } }
    /** The track's original file in a temporary folder, under its name on the NAS (or its title with the codec's extension). */
    static func downloadTrack(_ t: Track) async throws -> URL {
        let name = (t.file ?? "").isEmpty ? "\(t.title.replacingOccurrences(of: "/", with: "-")).\(audioExtension(t))" : t.file!
        return try await download(try url(ApiPaths.musicStream(t.id)), name: name)
    }
    /** The extension AVFoundation needs to recognise the track's file on disk. */
    nonisolated static func audioExtension(_ t: Track) -> String {
        if let f = t.file, !(f as NSString).pathExtension.isEmpty { return (f as NSString).pathExtension }
        return ["FLAC": "flac", "ALAC": "m4a", "AAC": "m4a", "MP3": "mp3", "OPUS": "opus", "VORBIS": "ogg", "WAV": "wav", "AIFF": "aiff", "DSD": "dsf"][t.codec.uppercased()] ?? "audio"
    }
    static func setTrackFavorite(_ id: String, _ on: Bool) async throws {
        try await send(on ? "PUT" : "DELETE", on ? ApiPaths.musicFavoritePut(id) : ApiPaths.musicFavoriteDelete(id))
    }
    static func lyricVersions(_ id: String, quick: Bool = false) async throws -> (versions: [Lyrics], quick: Bool) {
        let r: LyricsReply = try await get(ApiPaths.musicLyrics(id), [
            "kana": "1", "sources": "1", "quick": quick ? "1" : nil
        ])
        return (([r] + (r.alternatives ?? [])).map(\.version), r.quick == true)
    }
    static func playlists() async throws -> [Playlist] { try await get(ApiPaths.playlists) }
    static func playlist(_ id: String) async throws -> PlaylistDetail { try await get(ApiPaths.playlist(id)) }
    static func createPlaylist(_ name: String) async throws -> Playlist {
        try JSONDecoder().decode(Playlist.self, from: try await sendData("POST", ApiPaths.playlistCreate, ["name": name]))
    }
    static func renamePlaylist(_ id: String, _ name: String) async throws { try await send("PUT", ApiPaths.playlistRename(id), ["name": name]) }
    static func deletePlaylist(_ id: String) async throws { try await send("DELETE", ApiPaths.playlistDelete(id)) }
    static func addToPlaylist(_ id: String, _ trackIds: [String]) async throws { try await send("POST", ApiPaths.playlistAddItems(id), ["trackIds": trackIds]) }
    /** [itemIds] must be every item of the playlist, in the new order. */
    static func reorderPlaylist(_ id: String, _ itemIds: [Int]) async throws { try await send("PUT", ApiPaths.playlistReorder(id), ["itemIds": itemIds]) }
    static func removeFromPlaylist(_ id: String, _ itemId: Int) async throws { try await send("DELETE", ApiPaths.playlistRemoveItem(id, String(itemId))) }
}

/** "FLAC 24/96", or just the codec for lossy files. */
func formatBadge(codec: String, bitDepth: Int, sampleRate: Int) -> String {
    guard bitDepth > 0, sampleRate > 0 else { return codec }
    let k = Double(sampleRate) / 1000
    return "\(codec) \(bitDepth)/\(k.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(k)) : String(format: "%.1f", k))"
}

/** True for lossless codecs (FLAC, ALAC, WAV, AIFF, DSF). */
func isLosslessCodec(_ codec: String) -> Bool {
    let c = codec.uppercased()
    return c.contains("FLAC") || c.contains("ALAC") || c.contains("WAV") || c.contains("PCM") || c.contains("AIF") || c.contains("DSD") || c.contains("DSF")
}

/** True for Hi-Res Lossless (24-bit+ above 48 kHz, >= 88.2 kHz, or DSD). */
func isHiResAudio(codec: String, bitDepth: Int, sampleRate: Int) -> Bool {
    guard isLosslessCodec(codec) else { return false }
    let c = codec.uppercased()
    if c.contains("DSD") || c.contains("DSF") { return true }
    return (bitDepth >= 24 && sampleRate > 48000) || sampleRate >= 88200
}

/** Apple Music-style lossless label: "高解析度無損", "無損", or codec name. */
func losslessLabel(codec: String, bitDepth: Int, sampleRate: Int) -> String? {
    guard isLosslessCodec(codec) else { return nil }
    if isHiResAudio(codec: codec, bitDepth: bitDepth, sampleRate: sampleRate) { return "高解析度無損" }
    return "無損"
}

/** Compact audiophile spec pill, e.g. "24/96" or "16/44.1". */
func shortRateSpec(bitDepth: Int, sampleRate: Int) -> String? {
    guard sampleRate > 0 else { return nil }
    let k = Double(sampleRate) / 1000
    let rate = k.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(k)) : String(format: "%.1f", k)
    return bitDepth > 0 ? "\(bitDepth)/\(rate)" : "\(rate)k"
}

/** Detailed technical audio string, e.g. "FLAC · 24-bit / 96 kHz · 2,845 kbps". */
func detailedAudioSpec(_ t: Track) -> String {
    var parts: [String] = []
    if !t.codec.isEmpty { parts.append(t.codec) }
    if t.bitDepth > 0 && t.sampleRate > 0 {
        let k = Double(t.sampleRate) / 1000
        let rate = k.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(k)) kHz" : String(format: "%.1f kHz", k)
        parts.append("\(t.bitDepth)-bit / \(rate)")
    } else if t.sampleRate > 0 {
        let k = Double(t.sampleRate) / 1000
        let rate = k.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(k)) kHz" : String(format: "%.1f kHz", k)
        parts.append(rate)
    }
    if t.bitrate > 0 { parts.append("\(t.bitrate.formatted()) kbps") }
    return parts.joined(separator: " · ")
}

enum AudioPortKind: Equatable, Sendable {
    case usbDAC, wiredHeadphones, bluetooth, airplay, speaker, other

    var icon: String {
        switch self {
        case .usbDAC: "cable.connector"
        case .wiredHeadphones: "headphones"
        case .bluetooth: "airpodspro"
        case .airplay: "airplayaudio"
        case .speaker: "speaker.wave.2"
        case .other: "hifispeaker"
        }
    }

    var isWiredDirect: Bool { self == .usbDAC || self == .wiredHeadphones }
}

struct AudioRouteInfo: Equatable, Sendable {
    var portName: String
    var portKind: AudioPortKind
    var sampleRate: Double
    var channels: Int
    var ioBufferMs: Double

    static let fallback = AudioRouteInfo(portName: "系統音訊輸出", portKind: .other, sampleRate: 0, channels: 2, ioBufferMs: 0)
}

enum SignalQuality: Equatable, Sendable {
    case bitPerfect
    case losslessResampled
    case bluetoothCompressed
    case lossy

    var title: String {
        switch self {
        case .bitPerfect: "無損直通"
        case .losslessResampled: "無損"
        case .bluetoothCompressed: "藍牙壓縮傳輸"
        case .lossy: "標準音質"
        }
    }

    var color: Color {
        switch self {
        case .bitPerfect: Color(red: 0.20, green: 0.84, blue: 0.45)
        case .losslessResampled: Color(red: 0.35, green: 0.78, blue: 0.98)
        case .bluetoothCompressed: Color(red: 1.0, green: 0.65, blue: 0.15)
        case .lossy: Color.white.opacity(0.55)
        }
    }
}

/** "1 小時 12 分" or "24 分" */
func totalLength(_ ms: Int64) -> String {
    let m = Int(ms / 60000)
    return m >= 60 ? "\(m / 60) 小時 \(m % 60) 分鐘" : "\(max(m, 1)) 分鐘"
}

/** Average color of a CGImage for subtle ambient album/player gradients. */
nonisolated func dominantColor(from cg: CGImage) -> Color {
    var pixel = [UInt8](repeating: 0, count: 4)
    guard let ctx = CGContext(
        data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return Color(white: 0.14) }
    ctx.interpolationQuality = .low
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    let r = Double(pixel[0]) / 255
    let g = Double(pixel[1]) / 255
    let b = Double(pixel[2]) / 255
    return Color(red: r, green: g, blue: b)
}

// MARK: - In-Memory Cache (instant Apple Music navigation, zero flash)

@Observable final class MusicCache {
    static let shared = MusicCache()
    var summary: MusicSummary?
    var albums: [MusicAlbum] = []
    var artists: [MusicArtist] = []
    var tracks: [Track] = []
    var playlists: [Playlist] = []
    /** The signed-in user's listening: last played first, and most played this month. */
    var recentPlays: [Track] = []
    var topPlays: [Track] = []
    var albumDetails: [String: MusicAlbumDetail] = [:]
    var artistDetails: [String: MusicArtistDetail] = [:]
    var coverColors: [String: Color] = [:]

    func ambientColor(for coverId: String?) async -> Color {
        guard let id = coverId else { return Color(white: 0.14) }
        if let hit = coverColors[id] { return hit }
        guard let url = Api.coverURL(id), let cg = await ImageStore.shared.image(url, maxPixel: 120) else {
            return Color(white: 0.14)
        }
        let c = dominantColor(from: cg)
        coverColors[id] = c
        return c
    }

    func reset() {
        summary = nil
        albums = []
        artists = []
        tracks = []
        playlists = []
        albumDetails = [:]
        artistDetails = [:]
        coverColors = [:]
    }
}

// MARK: - Song Cache

/**
 * Songs listened to on this device, kept like DS audio's cache so they play again from disk.
 * The least recently played go first once the user's limit is passed.
 */
enum TrackCache {
    static let limitKey = "music.cacheGB"
    static let defaultGB = 5
    static let choices = [0, 1, 5, 10, 20]
    nonisolated static let dir: URL = {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "music")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    static var limit: Int64 { Int64(UserDefaults.standard.object(forKey: limitKey) as? Int ?? defaultGB) << 30 }

    nonisolated static func file(_ t: Track) -> URL { dir.appending(path: "\(t.id).\(Api.audioExtension(t))") }

    /** The cached copy of [t], marked as just played. */
    static func local(_ t: Track) -> URL? {
        let f = file(t)
        guard FileManager.default.fileExists(atPath: f.path) else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: f.path)
        return f
    }

    /** Fetches [t] in the background; not over cellular, where the song has just been streamed once already. */
    static func store(_ t: Track) {
        let limit = limit
        guard limit > 0, local(t) == nil, let url = try? Api.url(ApiPaths.musicStream(t.id)) else { return }
        var req = Api.request(url)
        req.allowsExpensiveNetworkAccess = false
        let dest = file(t)
        Task.detached(priority: .utility) {
            // A failed fetch only means the song streams again next time.
            guard let (tmp, resp) = try? await Api.http.download(for: req),
                  (resp as? HTTPURLResponse)?.statusCode == 200 else { return }
            try? FileManager.default.moveItem(at: tmp, to: dest)
            trim(to: limit)
        }
    }

    nonisolated static func trim(to limit: Int64) {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys)) ?? []
        var entries = files.compactMap { u -> (url: URL, size: Int64, used: Date)? in
            guard let v = try? u.resourceValues(forKeys: Set(keys)), let size = v.fileSize, let used = v.contentModificationDate else { return nil }
            return (u, Int64(size), used)
        }.sorted { $0.used < $1.used }
        var total = entries.reduce(0) { $0 + $1.size }
        while total > limit, !entries.isEmpty {
            let oldest = entries.removeFirst()
            try? FileManager.default.removeItem(at: oldest.url)
            total -= oldest.size
        }
    }

    nonisolated static func bytes() -> Int64 { ImageStore.computeDiskBytes(dir: dir) }

    static func clear() {
        Task.detached(priority: .utility) { trim(to: 0) }
    }
}

// MARK: - Lyrics

nonisolated struct Lyrics: Codable, Sendable {
    nonisolated struct Word: Codable, Sendable, Hashable {
        let time: Double
        let duration: Double
        let text: String
        /** Background vocals, drawn smaller. */
        var background = false
    }
    /** A piece of a line's text; kana is the katakana reading of a kanji piece. */
    nonisolated struct Ruby: Codable, Sendable {
        let text: String
        var kana: String? = nil
    }
    nonisolated struct Line: Identifiable, Codable, Sendable {
        let id: Int
        let time: Double?
        let text: String
        var end: Double? = nil
        /** Word-by-word timing, when the source has it. */
        var words: [Word] = []
        var translation: String? = nil
        var romanization: String? = nil
        var katakana: String? = nil
        /** The text cut so each kanji run carries its reading; empty from older servers. */
        var ruby: [Ruby] = []
        /** Sung by a duet's second singer: drawn on the right. */
        var duet = false
    }
    let lines: [Line]
    let synced: Bool
    /** local, kugou, qq, netease or lrclib; nil from older servers. */
    var source: String? = nil

    init(text: String, synced: Bool, source: String? = nil) {
        self.synced = synced
        self.source = source
        if synced {
            lines = parseLRC(text)
        } else if text.isEmpty {
            lines = []
        } else {
            lines = text.split(separator: "\n", omittingEmptySubsequences: false).enumerated().map {
                Line(id: $0.offset, time: nil, text: String($0.element))
            }
        }
    }

    init(source: String?, synced: Bool = true, lines: [Line]) {
        self.source = source
        self.lines = lines
        self.synced = synced
    }

    var wordSynced: Bool { lines.contains { !$0.words.isEmpty } }
    var hasKatakana: Bool { lines.contains { $0.katakana?.isEmpty == false } }

    /** Where the lyrics came from, for the credit under them. */
    var sourceName: String? {
        switch source {
        case "local": "本機歌詞"
        case "betterlyrics": "Better Lyrics"
        case "lyricsplus": "LyricsPlus"
        case "binilyrics": "BiniLyrics"
        case "kugou": "酷狗音樂"
        case "qq": "QQ 音樂"
        case "netease": "網易雲音樂"
        case "lrclib": "LRCLIB"
        default: nil
        }
    }

    /** The line being sung at [t] seconds. */
    func current(at t: Double) -> Int? { synced ? lines.last { ($0.time ?? 0) <= t }?.id : nil }
}

/** The lyrics version chosen for each song, kept on the device so it shows at once and offline. */
enum LyricsCache {
    nonisolated static let dir: URL = {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "lyrics")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    static func read(_ track: String) -> Lyrics? {
        (try? Data(contentsOf: dir.appending(path: track))).flatMap { try? JSONDecoder().decode(Lyrics.self, from: $0) }
    }

    static func write(_ track: String, _ l: Lyrics) {
        let file = dir.appending(path: track)
        guard let data = try? JSONEncoder().encode(l) else { return }
        Task.detached(priority: .utility) { try? data.write(to: file, options: .atomic) }
    }
}

/** "[mm:ss.xx]text" lines, a line may carry several stamps; anything else ([ar:], blank) is dropped. */
nonisolated func parseLRC(_ s: String) -> [Lyrics.Line] {
    var out: [(Double, String)] = []
    for raw in s.split(whereSeparator: \.isNewline) {
        var rest = Substring(raw), times: [Double] = []
        while rest.hasPrefix("["), let close = rest.firstIndex(of: "]") {
            let stamp = rest[rest.index(after: rest.startIndex)..<close].split(separator: ":")
            if stamp.count == 2, let m = Double(stamp[0]), let sec = Double(stamp[1]) { times.append(m * 60 + sec) }
            rest = rest[rest.index(after: close)...]
        }
        let text = rest.trimmingCharacters(in: .whitespaces)
        for t in times { out.append((t, text)) }
    }
    return out.sorted { $0.0 < $1.0 }.enumerated().map { Lyrics.Line(id: $0.offset, time: $0.element.0, text: $0.element.1) }
}

// MARK: - Player

/** What is playing, the queue, and favourite tracks; one per app, like the system's own player. */
@Observable final class Music {
    static let shared = Music()
    enum Repeat { case off, all, one }

    var favs: Set<String> = []
    private(set) var queue: [Track] = []
    /** The queue as it was given, to go back to when shuffle is turned off. */
    private var given: [Track] = []
    private(set) var index = 0 {
        // Moving on uses up the songs added by hand; going back or reordering leaves none ahead of the rest.
        didSet { if index > oldValue { handQueued = max(0, handQueued - (index - oldValue)) } else if index < oldValue { handQueued = 0 } }
    }
    /** How many songs right after the current one were added with 插播下一首, ahead of the rest of [source]. */
    private(set) var handQueued = 0
    /** The album, playlist, artist or station the queue was started from, for 來自「…」. */
    private(set) var source: String?
    private(set) var playing = false
    private(set) var elapsed = 0.0
    /** The track whose listen was already reported, so one play counts once. */
    private var countedPlay: String?
    private(set) var duration = 0.0
    private(set) var shuffle = false
    var repeatMode = Repeat.off { didSet { syncGaplessQueue() } }
    var autoPlay = true
    private(set) var lyricVersions: [Lyrics] = []
    private(set) var lyricRevision = 0
    @ObservationIgnored private var lyricPreview: Task<Bool, Never>?
    @ObservationIgnored private var lyricSourcesLoaded = false
    /** Changing it from the source picker keeps that version on the device for the song. */
    var selectedLyrics = 0 {
        didSet { if lyricSourcesLoaded, selectedLyrics != oldValue { saveLyrics() } }
    }
    var lyrics: Lyrics? { lyricVersions[safe: selectedLyrics] }
    var showNowPlaying = false

    // Audiophile controls & live telemetry
    var gapless: Bool {
        didSet {
            UserDefaults.standard.set(gapless, forKey: "music.gapless")
            syncGaplessQueue()
        }
    }
    var sampleRateMatching: Bool {
        didSet {
            UserDefaults.standard.set(sampleRateMatching, forKey: "music.sampleRateMatching")
            applyPreferredSampleRate()
        }
    }
    var playbackRate: Float = 1.0 {
        didSet {
            applyPlaybackRate()
        }
    }
    private(set) var abStart: Double?
    private(set) var abEnd: Double?
    private(set) var sleepEndDate: Date?
    private(set) var sleepAfterTrack = false
    private(set) var sleepRemaining: Int = 0
    private(set) var audioRoute: AudioRouteInfo = .fallback
    private(set) var gaplessPreloaded = false

    @ObservationIgnored private let player = AVQueuePlayer()
    /** The Mac toolbar's volume slider; iOS leaves volume to the device's buttons. */
    var volume: Float = 1 { didSet { player.volume = volume } }
    @ObservationIgnored private var observers: [Any] = []
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var itemObservation: NSKeyValueObservation?
    @ObservationIgnored private var preloadedItem: (trackId: String, item: AVPlayerItem)?

    var current: Track? { queue[safe: index] }
    /** The player's position right now; elapsed only moves every 0.15 s, too coarse for word-by-word lyrics. */
    var playbackTime: Double {
        let t = player.currentTime().seconds
        return t.isFinite ? t : elapsed
    }
    var upNext: ArraySlice<Track> { queue.isEmpty ? [] : queue[(index + 1)...] }
    var hasActiveSleepTimer: Bool { sleepAfterTrack || sleepEndDate != nil }
    var hasActiveABLoop: Bool { abStart != nil || abEnd != nil }

    private init() {
        let d = UserDefaults.standard
        gapless = d.object(forKey: "music.gapless") as? Bool ?? true
        #if os(iOS)
        sampleRateMatching = d.object(forKey: "music.sampleRateMatching") as? Bool ?? true
        #else
        // The Mac's output rate is shared by every app, so it changes only once the user turns this on.
        sampleRateMatching = d.object(forKey: "music.sampleRateMatching") as? Bool ?? false
        #endif
        assert(parseLRC("[ar:x]\n[00:01.50][01:02]a\nb").map(\.time) == [1.5, 62])
        observers.append(player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.15, preferredTimescale: 600), queue: .main) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self else { return }
                let sec = t.seconds.isFinite ? t.seconds : 0
                self.elapsed = sec
                self.countPlayIfListened(sec)
                if let a = self.abStart, let b = self.abEnd, b > a + 0.4, sec >= b {
                    self.seek(to: a)
                }
                self.tickSleepTimer()
            }
        })
        observers.append(NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] n in
            let item = n.object as? AVPlayerItem
            MainActor.assumeIsolated {
                guard let self, item === self.player.currentItem else { return }
                if self.sleepAfterTrack {
                    self.finishSleepTimer()
                    return
                }
                self.advance(auto: true)
            }
        })
        #if os(iOS)
        observers.append(NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshAudioRoute()
                self?.applyPreferredSampleRate()
            }
        })
        #endif
        // System callbacks may arrive off the main thread, so none of them inherits the main actor.
        statusObservation = player.observe(\.timeControlStatus) { @Sendable [weak self] p, _ in
            let on = p.timeControlStatus != .paused
            Task { @MainActor in
                guard let self, self.playing != on else { return }
                self.playing = on
                self.publishNowPlaying()
            }
        }
        itemObservation = player.observe(\.currentItem, options: [.new]) { @Sendable [weak self] _, _ in
            Task { @MainActor in
                guard let self, let pre = self.preloadedItem, self.player.currentItem === pre.item else { return }
                self.handleGaplessAdvance(toTrackId: pre.trackId)
            }
        }
        refreshAudioRoute()
        setupRemoteCommands()
    }

    // ---- favourites ----

    /** A listen counts after 30 seconds, or halfway through a shorter track, as Spotify counts them. */
    /** The cached copy when there is one, otherwise the stream from the NAS. */
    private func playerItem(_ t: Track) -> AVPlayerItem? {
        if let file = TrackCache.local(t) {
            return AVPlayerItem(asset: AVURLAsset(url: file, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]))
        }
        return (try? Api.url(ApiPaths.musicStream(t.id))).map(authorizedItem)
    }

    private func countPlayIfListened(_ sec: Double) {
        guard let t = current, countedPlay != t.id, duration > 0, sec >= min(30, duration / 2) else { return }
        countedPlay = t.id
        // A lost count only thins 最近播放; it is not worth interrupting the music for.
        Task { try? await Api.recordPlay(t.id) }
        TrackCache.store(t)
    }

    func loadFavs() async {
        if let list = try? await Api.tracks(fav: true), Set(list.map(\.id)) != favs { favs = Set(list.map(\.id)) }
    }

    func toggleFav(_ id: String) async {
        let on = !favs.contains(id)
        if on { favs.insert(id) } else { favs.remove(id) }
        do { try await Api.setTrackFavorite(id, on) } catch {
            if on { favs.remove(id) } else { favs.insert(id) }
            Toast.shared.show(error.localizedDescription)
        }
    }

    // ---- queue ----

    /** With [shuffled], [i] (when given) still plays first: the song whose cover the user just tapped. */
    func play(_ tracks: [Track], at i: Int? = nil, shuffled: Bool = false, from source: String? = nil) {
        guard !tracks.isEmpty else { return }
        given = tracks
        self.source = source
        handQueued = 0
        if shuffled {
            queue = tracks.shuffled(); index = 0; shuffle = true
            if let i, let j = queue.firstIndex(where: { $0.id == tracks[safe: i]?.id }) { queue.swapAt(0, j) }
        } else {
            queue = tracks; index = min(max(i ?? 0, 0), tracks.count - 1); shuffle = false
        }
        load()
    }

    func toggle() {
        guard current != nil else { return }
        if playing {
            player.pause()
        } else {
            activateSession()
            applyPreferredSampleRate()
            player.play()
            if playbackRate != 1.0 { player.rate = playbackRate }
        }
    }

    func next() { advance(auto: false) }

    /**
     * Back to the start of the song, or to the one before when it has only just begun.
     * [restart] false always goes to the one before, as swiping the mini player does.
     */
    func previous(restart: Bool = true) {
        if (restart && elapsed > 3) || (index == 0 && repeatMode != .all) { seek(to: 0); return }
        index = index == 0 ? queue.count - 1 : index - 1
        load()
    }

    func seek(to t: Double) {
        let clamped = min(max(t, 0), max(duration, 0))
        elapsed = clamped
        player.seek(to: CMTime(seconds: clamped, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { @Sendable [weak self] _ in
            Task { @MainActor in self?.publishNowPlaying() }
        }
    }

    func nudge(by delta: Double) {
        seek(to: elapsed + delta)
    }

    // ---- A-B passage loop ----

    func setLoopA() {
        abStart = elapsed
        if let b = abEnd, b <= elapsed + 0.4 { abEnd = nil }
    }

    func setLoopB() {
        let now = elapsed
        if let a = abStart, now > a + 0.4 {
            abEnd = now
            seek(to: a)
        } else {
            abStart = now
            abEnd = nil
        }
    }

    func clearLoop() {
        abStart = nil
        abEnd = nil
    }

    // ---- sleep timer ----

    func setSleepTimer(minutes: Int?) {
        sleepAfterTrack = false
        if let m = minutes, m > 0 {
            sleepEndDate = Date.now.addingTimeInterval(TimeInterval(m * 60))
            sleepRemaining = m * 60
            Toast.shared.show("已設定在 \(m) 分鐘後停止播放")
        } else {
            sleepEndDate = nil
            sleepRemaining = 0
        }
        syncGaplessQueue()
    }

    func setSleepAfterCurrentTrack() {
        sleepEndDate = nil
        sleepRemaining = 0
        sleepAfterTrack = true
        syncGaplessQueue()
        Toast.shared.show("已設定在這首歌播完後停止播放")
    }

    func clearSleepTimer() {
        sleepEndDate = nil
        sleepAfterTrack = false
        sleepRemaining = 0
        syncGaplessQueue()
    }

    private func tickSleepTimer() {
        guard let end = sleepEndDate else { return }
        let left = Int(ceil(end.timeIntervalSinceNow))
        if left <= 0 {
            finishSleepTimer()
        } else if left != sleepRemaining {
            sleepRemaining = left
        }
    }

    private func finishSleepTimer() {
        sleepEndDate = nil
        sleepAfterTrack = false
        sleepRemaining = 0
        player.pause()
        Toast.shared.show("已依睡眠定時器停止播放")
    }

    // ---- signal path diagnostics ----

    func signalQuality(for track: Track) -> SignalQuality {
        guard isLosslessCodec(track.codec) else { return .lossy }
        if audioRoute.portKind == .bluetooth { return .bluetoothCompressed }
        if playbackRate != 1.0 { return .losslessResampled }
        #if os(iOS)
        if audioRoute.portKind.isWiredDirect, track.sampleRate > 0, audioRoute.sampleRate > 0,
           abs(audioRoute.sampleRate - Double(track.sampleRate)) < 150 {
            return .bitPerfect
        }
        if audioRoute.portKind == .usbDAC && (track.sampleRate == 0 || audioRoute.sampleRate == 0) {
            return .bitPerfect
        }
        return .losslessResampled
        #else
        return .bitPerfect
        #endif
    }

    func refreshAudioRoute() {
        #if os(iOS)
        let s = AVAudioSession.sharedInstance()
        let out = s.currentRoute.outputs.first
        let kind: AudioPortKind
        if let portType = out?.portType {
            switch portType {
            case .usbAudio: kind = .usbDAC
            case .headphones, .headsetMic, .lineOut: kind = .wiredHeadphones
            case .bluetoothA2DP, .bluetoothHFP, .bluetoothLE: kind = .bluetooth
            case .airPlay: kind = .airplay
            case .builtInSpeaker, .builtInReceiver: kind = .speaker
            default: kind = .other
            }
        } else {
            kind = .speaker
        }
        let name = out?.portName ?? "iPhone 揚聲器"
        audioRoute = AudioRouteInfo(
            portName: name,
            portKind: kind,
            sampleRate: s.sampleRate,
            channels: max(s.outputNumberOfChannels, 2),
            ioBufferMs: s.ioBufferDuration * 1000
        )
        #else
        let d = MacOutput.device
        audioRoute = AudioRouteInfo(
            portName: d.flatMap(MacOutput.name) ?? "macOS 音訊輸出",
            portKind: d.map(MacOutput.kind) ?? .other,
            sampleRate: d.map(MacOutput.sampleRate) ?? 0,
            channels: 2,
            ioBufferMs: 0
        )
        #endif
    }

    private func applyPreferredSampleRate() {
        #if os(iOS)
        let s = AVAudioSession.sharedInstance()
        if sampleRateMatching, let sr = current?.sampleRate, sr > 0 {
            try? s.setPreferredSampleRate(Double(sr))
        } else {
            try? s.setPreferredSampleRate(0)
        }
        refreshAudioRoute()
        #else
        // shortcut: turning matching off leaves the device at the last rate set; remember the user's own rate if that bothers anyone.
        if sampleRateMatching, let sr = current?.sampleRate, sr > 0, let d = MacOutput.device {
            MacOutput.setSampleRate(d, Double(sr))
        }
        refreshAudioRoute()
        #endif
    }

    private func applyPlaybackRate() {
        player.currentItem?.audioTimePitchAlgorithm = playbackRate == 1.0 ? .timeDomain : .spectral
        if playing { player.rate = playbackRate }
    }

    func setShuffle(_ on: Bool) {
        guard let cur = current, on != shuffle else { return }
        shuffle = on
        handQueued = 0
        if on {
            queue = [cur] + queue.enumerated().filter { $0.offset != index }.map(\.element).shuffled()
            index = 0
        } else {
            // Back to the given order, without the songs removed from the queue meanwhile.
            let kept = Set(queue.map(\.id))
            queue = given.filter { kept.contains($0.id) }
            index = queue.firstIndex { $0.id == cur.id } ?? 0
        }
        syncGaplessQueue()
    }

    func cycleRepeat() { repeatMode = repeatMode == .off ? .all : repeatMode == .all ? .one : .off }

    /** [offsets] and [to] count from the first song after the current one. */
    func moveUpNext(_ offsets: IndexSet, to: Int) {
        // Songs dropped inside the 插播下一首 group join it; moved out of it, they leave it.
        let left = handQueued - offsets.count { $0 < handQueued }
        let dest = to - offsets.count { $0 < to }
        let wasHand = offsets.allSatisfy { $0 < handQueued }
        handQueued = left + (dest < left || (dest == left && wasHand) ? offsets.count : 0)
        let base = index + 1
        queue.move(fromOffsets: IndexSet(offsets.map { $0 + base }), toOffset: to + base)
        syncGaplessQueue()
    }

    func removeUpNext(_ offsets: IndexSet) {
        handQueued -= offsets.count { $0 < handQueued }
        queue.remove(atOffsets: IndexSet(offsets.map { $0 + index + 1 }))
        syncGaplessQueue()
    }

    /** Inserts [track] right after the currently playing song. */
    func playNext(_ track: Track) {
        if queue.isEmpty {
            play([track])
        } else {
            queue.insert(track, at: min(index + 1, queue.count))
            handQueued += 1
            syncGaplessQueue()
            Toast.shared.show("已設為下一首播放")
        }
    }

    /** Jumps to a song in Up Next. */
    func jump(toUpNext offset: Int) {
        index += offset + 1
        load()
    }

    func stop() {
        player.pause()
        player.removeAllItems()
        preloadedItem = nil
        gaplessPreloaded = false
        clearLoop()
        clearSleepTimer()
        queue = []; given = []; index = 0; handQueued = 0; source = nil; elapsed = 0; duration = 0; resetLyrics(); showNowPlaying = false; favs = []
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    private func nextTrackForGapless() -> Track? {
        guard gapless, !sleepAfterTrack, repeatMode != .one else { return nil }
        if index + 1 < queue.count { return queue[index + 1] }
        if repeatMode == .all, !queue.isEmpty { return queue[0] }
        return nil
    }

    private func syncGaplessQueue() {
        guard let curItem = player.currentItem else {
            preloadedItem = nil
            gaplessPreloaded = false
            return
        }
        // Remove any previously queued items after the currently playing item.
        for item in player.items() where item !== curItem {
            player.remove(item)
        }
        preloadedItem = nil
        gaplessPreloaded = false

        guard let nextTrack = nextTrackForGapless(), let nextItem = playerItem(nextTrack) else { return }
        nextItem.audioTimePitchAlgorithm = playbackRate == 1.0 ? .timeDomain : .spectral
        if player.canInsert(nextItem, after: curItem) {
            player.insert(nextItem, after: curItem)
            preloadedItem = (nextTrack.id, nextItem)
            gaplessPreloaded = true
        }
    }

    private func handleGaplessAdvance(toTrackId id: String) {
        preloadedItem = nil
        gaplessPreloaded = false
        clearLoop()
        if sleepAfterTrack {
            finishSleepTimer()
            return
        }
        if index + 1 < queue.count, queue[index + 1].id == id {
            index += 1
        } else if repeatMode == .all, queue.first?.id == id {
            index = 0
        } else if let found = queue.firstIndex(where: { $0.id == id }) {
            index = found
        }
        guard let t = current else { return }
        elapsed = 0
        countedPlay = nil
        duration = Double(t.durationMs) / 1000
        resetLyrics()
        prefetchLyrics(t.id)
        applyPreferredSampleRate()
        applyPlaybackRate()
        publishNowPlaying()
        syncGaplessQueue()
        Task { await loadArtwork(t) }
    }

    private func advance(auto: Bool) {
        if auto && repeatMode == .one { seek(to: 0); player.play(); return }
        if index + 1 < queue.count { index += 1; load(); return }
        if repeatMode != .off && !queue.isEmpty { index = 0; load(); return }
        if autoPlay {
            let played = Set(queue.map(\.id))
            let pool = MusicCache.shared.tracks.filter { !played.contains($0.id) }.shuffled()
            if !pool.isEmpty {
                let extra = Array(pool.prefix(15))
                queue.append(contentsOf: extra)
                given.append(contentsOf: extra)
                index += 1
                load()
                return
            }
        }
        player.pause(); seek(to: 0)
    }

    private func load() {
        guard let t = current, let item = playerItem(t) else { return }
        clearLoop()
        preloadedItem = nil
        gaplessPreloaded = false
        player.removeAllItems()
        item.audioTimePitchAlgorithm = playbackRate == 1.0 ? .timeDomain : .spectral
        player.insert(item, after: nil)
        elapsed = 0
        countedPlay = nil
        duration = Double(t.durationMs) / 1000
        resetLyrics()
        prefetchLyrics(t.id)
        activateSession()
        applyPreferredSampleRate()
        player.play()
        if playbackRate != 1.0 { player.rate = playbackRate }
        publishNowPlaying()
        syncGaplessQueue()
        Task { await loadArtwork(t) }
    }

    private func resetLyrics() {
        lyricPreview?.cancel()
        lyricPreview = nil
        lyricSourcesLoaded = false
        lyricVersions = []
        selectedLyrics = 0
        lyricRevision += 1
    }

    private func prefetchLyrics(_ id: String) {
        if let saved = LyricsCache.read(id) {
            lyricVersions = [saved]
            return
        }
        let revision = lyricRevision
        lyricPreview = Task { [weak self] in
            let reply = try? await Api.lyricVersions(id, quick: true)
            guard let self, !Task.isCancelled, self.lyricRevision == revision else { return false }
            guard let reply else { return true }
            if !reply.quick || reply.versions.first?.lines.isEmpty == false {
                self.lyricVersions = reply.versions
            }
            return reply.quick
        }
    }

    func loadLyricVersions() async {
        guard let track = current, !lyricSourcesLoaded else { return }
        let revision = lyricRevision
        if let lyricPreview, await lyricPreview.value == false { return }
        guard !Task.isCancelled, lyricRevision == revision else { return }
        let reply = try? await Api.lyricVersions(track.id)
        guard !Task.isCancelled, lyricRevision == revision else { return }
        lyricSourcesLoaded = reply != nil
        if let reply {
            // The version kept for this song stays; otherwise word-by-word timing wins over line timing.
            let saved = LyricsCache.read(track.id)
            lyricVersions = reply.versions
            if let saved, !lyricVersions.contains(where: { $0.source == saved.source }) { lyricVersions.insert(saved, at: 0) }
            let pick = saved.flatMap { s in lyricVersions.firstIndex { $0.source == s.source } }
                ?? lyricVersions.firstIndex(where: \.wordSynced) ?? 0
            if pick == selectedLyrics { saveLyrics() } else { selectedLyrics = pick }
        } else if lyricVersions.isEmpty {
            lyricVersions = [Lyrics(text: "", synced: false)]
        }
    }

    private func saveLyrics() {
        guard let id = current?.id, let l = lyrics, !l.lines.isEmpty else { return }
        LyricsCache.write(id, l)
    }

    private func activateSession() {
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
    }

    // ---- lock screen and Control Center ----

    @ObservationIgnored private var artwork: (id: String, art: MPMediaItemArtwork)?

    private func publishNowPlaying() {
        guard let t = current else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: t.title,
            MPMediaItemPropertyArtist: t.artist,
            MPMediaItemPropertyAlbumTitle: t.album,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0,
        ]
        if let a = artwork, a.id == t.id { info[MPMediaItemPropertyArtwork] = a.art }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func loadArtwork(_ t: Track) async {
        guard let url = Api.coverURL(t.coverId), let cg = await ImageStore.shared.image(url, maxPixel: 600) else { return }
        #if os(iOS)
        let image = UIImage(cgImage: cg)
        #else
        let image = NSImage(cgImage: cg, size: CGSize(width: cg.width, height: cg.height))
        #endif
        artwork = (t.id, MPMediaItemArtwork(boundsSize: image.size) { @Sendable _ in image })
        publishNowPlaying()
    }

    private func setupRemoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        func on(_ cmd: MPRemoteCommand, _ act: @escaping @MainActor @Sendable (Music) -> Void) {
            cmd.addTarget { @Sendable [weak self] _ in
                Task { @MainActor in if let self { act(self) } }
                return .success
            }
        }
        on(c.playCommand) { if !$0.playing { $0.toggle() } }
        on(c.pauseCommand) { if $0.playing { $0.toggle() } }
        on(c.togglePlayPauseCommand) { $0.toggle() }
        on(c.nextTrackCommand) { $0.next() }
        on(c.previousTrackCommand) { $0.previous() }
        c.changePlaybackPositionCommand.addTarget { @Sendable [weak self] e in
            guard let t = (e as? MPChangePlaybackPositionCommandEvent)?.positionTime else { return .commandFailed }
            Task { @MainActor in self?.seek(to: t) }
            return .success
        }
    }
}

/** An item from the NAS, sent with the account's token. */
func authorizedItem(_ url: URL) -> AVPlayerItem {
    // AVFoundation has no public API for request headers; this options key is the widely used one.
    // Precise timing: without it a seek in a VBR or seektable-less stream lands elsewhere than currentTime says, and lyrics drift.
    AVPlayerItem(asset: AVURLAsset(url: Api.routed(url), options: [
        "AVURLAssetHTTPHeaderFieldsKey": Api.authHeaders,
        AVURLAssetPreferPreciseDurationAndTimingKey: true,
    ]))
}

#if os(macOS)
import CoreAudio

/** The Mac's default output device, read and set through Core Audio. */
private enum MacOutput {
    private static func get<T>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: inout T) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr
    }

    static var device: AudioDeviceID? {
        var id = AudioDeviceID(0)
        return get(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, &id) && id != 0 ? id : nil
    }

    static func name(_ d: AudioDeviceID) -> String? {
        var name: Unmanaged<CFString>?
        return get(d, kAudioObjectPropertyName, &name) ? name?.takeRetainedValue() as String? : nil
    }

    static func kind(_ d: AudioDeviceID) -> AudioPortKind {
        var t = UInt32(0)
        guard get(d, kAudioDevicePropertyTransportType, &t) else { return .other }
        switch t {
        case kAudioDeviceTransportTypeUSB: return .usbDAC
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return .bluetooth
        case kAudioDeviceTransportTypeAirPlay: return .airplay
        case kAudioDeviceTransportTypeBuiltIn: return .speaker
        default: return .other
        }
    }

    static func sampleRate(_ d: AudioDeviceID) -> Double {
        var rate = Float64(0)
        return get(d, kAudioDevicePropertyNominalSampleRate, &rate) ? rate : 0
    }

    /** Sets the device's rate when it offers that one; a rate it lacks is left to Core Audio's resampling. */
    static func setSampleRate(_ d: AudioDeviceID, _ rate: Double) {
        guard sampleRate(d) != rate else { return }
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyAvailableNominalSampleRates, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(d, &address, 0, nil, &size) == noErr else { return }
        var ranges = [AudioValueRange](repeating: AudioValueRange(), count: Int(size) / MemoryLayout<AudioValueRange>.size)
        guard AudioObjectGetPropertyData(d, &address, 0, nil, &size, &ranges) == noErr,
              ranges.contains(where: { $0.mMinimum <= rate && rate <= $0.mMaximum }) else { return }
        address.mSelector = kAudioDevicePropertyNominalSampleRate
        var value = Float64(rate)
        let status = AudioObjectSetPropertyData(d, &address, 0, nil, UInt32(MemoryLayout<Float64>.size), &value)
        if status != noErr { print("sample rate \(rate) not set: \(status)") }
    }
}
#endif
