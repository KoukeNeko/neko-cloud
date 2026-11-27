import SwiftUI
import AVFoundation
import MediaPlayer

// Music models; hand-written until the contract generator covers them.

struct Track: Codable, Sendable, Hashable, Identifiable {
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
    /** Only in a playlist: this entry's id there (the same track may be in it twice). */
    var itemId: Int? = nil

    var coverId: String? { hasCover ? id : nil }
}

struct MusicAlbum: Codable, Sendable, Hashable, Identifiable {
    let id: String
    let title: String
    let artist: String
    let artistId: String
    let year: Int
    let tracks: Int
    let durationMs: Int64
    var coverId: String? = nil
    let codec: String
    let bitDepth: Int
    let sampleRate: Int
    let addedAt: String
}

struct MusicArtist: Codable, Sendable, Hashable, Identifiable {
    let id: String
    let name: String
    let albums: Int
    let tracks: Int
    var coverId: String? = nil
}

struct Playlist: Codable, Sendable, Hashable, Identifiable {
    let id: String
    let name: String
    let tracks: Int
    let durationMs: Int64
    var coverId: String? = nil
    let updatedAt: String
}

struct MusicSummary: Codable, Sendable, Hashable {
    let albums: Int
    let tracks: Int
    let artists: Int
    var source: String? = nil
    /** Every library holding music, whatever the source choice. */
    var libraries: [MusicLibrary]? = nil
}

struct MusicLibrary: Codable, Sendable, Hashable { let id: String; let name: String; let tracks: Int }

struct MusicAlbumDetail: Codable, Sendable, Hashable { let album: MusicAlbum; let tracks: [Track] }
struct MusicArtistDetail: Codable, Sendable, Hashable { let artist: MusicArtist; let albums: [MusicAlbum] }
struct PlaylistDetail: Codable, Sendable, Hashable { let playlist: Playlist; let tracks: [Track] }
private struct LyricsReply: Codable { let lyrics: String; let synced: Bool }

extension Api {
    // The library lists follow the music source choice; playlists, streams and covers never do.
    static func musicSummary() async throws -> MusicSummary { try await get(ApiPaths.music, libs: LibScope.music.libs) }
    static func musicAlbums() async throws -> [MusicAlbum] { try await get(ApiPaths.musicAlbums, libs: LibScope.music.libs) }
    static func musicAlbum(_ id: String) async throws -> MusicAlbumDetail { try await get(ApiPaths.musicAlbum(id), libs: LibScope.music.libs) }
    static func musicArtists() async throws -> [MusicArtist] { try await get(ApiPaths.musicArtists, libs: LibScope.music.libs) }
    static func musicArtist(_ id: String) async throws -> MusicArtistDetail { try await get(ApiPaths.musicArtist(id), libs: LibScope.music.libs) }
    static func tracks(fav: Bool = false, artist: String? = nil, q: String? = nil) async throws -> [Track] {
        try await get(ApiPaths.musicTracks, ["fav": fav ? "1" : nil, "artist": artist, "q": q], libs: LibScope.music.libs)
    }
    static func coverURL(_ id: String?) -> URL? { id.flatMap { try? url(ApiPaths.musicCover($0)) } }
    static func setTrackFavorite(_ id: String, _ on: Bool) async throws {
        try await send(on ? "PUT" : "DELETE", on ? ApiPaths.musicFavoritePut(id) : ApiPaths.musicFavoriteDelete(id))
    }
    static func lyrics(_ id: String) async throws -> Lyrics {
        let r: LyricsReply = try await get(ApiPaths.musicLyrics(id))
        return Lyrics(text: r.lyrics, synced: r.synced)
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

/** Apple Music-style lossless label: "高解析度無損", "無損", or codec name. */
func losslessLabel(codec: String, bitDepth: Int, sampleRate: Int) -> String? {
    guard isLosslessCodec(codec) else { return nil }
    if bitDepth >= 24 && sampleRate > 48000 { return "高解析度無損" }
    return "無損"
}

/** "1 小時 12 分" or "24 分" */
func totalLength(_ ms: Int64) -> String {
    let m = Int(ms / 60000)
    return m >= 60 ? "\(m / 60) 小時 \(m % 60) 分" : "\(max(m, 1)) 分"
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

// MARK: - Lyrics

struct Lyrics: Sendable {
    struct Line: Identifiable, Sendable { let id: Int; let time: Double?; let text: String }
    let lines: [Line]
    let synced: Bool

    init(text: String, synced: Bool) {
        self.synced = synced
        lines = synced ? parseLRC(text) : text.split(separator: "\n", omittingEmptySubsequences: false).enumerated().map { Line(id: $0.offset, time: nil, text: String($0.element)) }
    }

    /** The line being sung at [t] seconds. */
    func current(at t: Double) -> Int? { synced ? lines.last { ($0.time ?? 0) <= t }?.id : nil }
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
    private(set) var index = 0
    private(set) var playing = false
    private(set) var elapsed = 0.0
    private(set) var duration = 0.0
    private(set) var shuffle = false
    var repeatMode = Repeat.off
    var autoPlay = true
    private(set) var lyrics: Lyrics?
    var showNowPlaying = false

    @ObservationIgnored private let player = AVPlayer()
    @ObservationIgnored private var observers: [Any] = []
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?

    var current: Track? { queue[safe: index] }
    var upNext: ArraySlice<Track> { queue.isEmpty ? [] : queue[(index + 1)...] }

    private init() {
        assert(parseLRC("[ar:x]\n[00:01.50][01:02]a\nb").map(\.time) == [1.5, 62])
        observers.append(player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.elapsed = t.seconds.isFinite ? t.seconds : 0 }
        })
        observers.append(NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] n in
            let item = n.object as? AVPlayerItem
            MainActor.assumeIsolated {
                guard let self, item === self.player.currentItem else { return }
                self.advance(auto: true)
            }
        })
        // System callbacks may arrive off the main thread, so none of them inherits the main actor.
        statusObservation = player.observe(\.timeControlStatus) { @Sendable [weak self] p, _ in
            let on = p.timeControlStatus != .paused
            Task { @MainActor in
                guard let self, self.playing != on else { return }
                self.playing = on
                self.publishNowPlaying()
            }
        }
        setupRemoteCommands()
    }

    // ---- favourites ----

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

    func play(_ tracks: [Track], at i: Int = 0, shuffled: Bool = false) {
        guard !tracks.isEmpty else { return }
        given = tracks
        if shuffled {
            queue = tracks.shuffled(); index = 0; shuffle = true
        } else {
            queue = tracks; index = min(max(i, 0), tracks.count - 1); shuffle = false
        }
        load()
    }

    func toggle() {
        guard current != nil else { return }
        if playing { player.pause() } else { activateSession(); player.play() }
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
        elapsed = t
        player.seek(to: CMTime(seconds: t, preferredTimescale: 600)) { @Sendable [weak self] _ in
            Task { @MainActor in self?.publishNowPlaying() }
        }
    }

    func setShuffle(_ on: Bool) {
        guard let cur = current, on != shuffle else { return }
        shuffle = on
        if on {
            queue = [cur] + queue.enumerated().filter { $0.offset != index }.map(\.element).shuffled()
            index = 0
        } else {
            // Back to the given order, without the songs removed from the queue meanwhile.
            let kept = Set(queue.map(\.id))
            queue = given.filter { kept.contains($0.id) }
            index = queue.firstIndex { $0.id == cur.id } ?? 0
        }
    }

    func cycleRepeat() { repeatMode = repeatMode == .off ? .all : repeatMode == .all ? .one : .off }

    /** [offsets] and [to] count from the first song after the current one. */
    func moveUpNext(_ offsets: IndexSet, to: Int) {
        let base = index + 1
        queue.move(fromOffsets: IndexSet(offsets.map { $0 + base }), toOffset: to + base)
    }

    func removeUpNext(_ offsets: IndexSet) {
        queue.remove(atOffsets: IndexSet(offsets.map { $0 + index + 1 }))
    }

    /** Inserts [track] right after the currently playing song. */
    func playNext(_ track: Track) {
        if queue.isEmpty {
            play([track])
        } else {
            queue.insert(track, at: min(index + 1, queue.count))
            Toast.shared.show("已加入插播下一首")
        }
    }

    /** Jumps to a song in Up Next. */
    func jump(toUpNext offset: Int) {
        index += offset + 1
        load()
    }

    func stop() {
        player.pause()
        player.replaceCurrentItem(with: nil)
        queue = []; given = []; index = 0; elapsed = 0; duration = 0; lyrics = nil; showNowPlaying = false; favs = []
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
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
        guard let t = current, let url = try? Api.url(ApiPaths.musicStream(t.id)) else { return }
        player.replaceCurrentItem(with: authorizedItem(url))
        elapsed = 0
        duration = Double(t.durationMs) / 1000
        lyrics = nil
        activateSession()
        player.play()
        publishNowPlaying()
        Task { await loadArtwork(t) }
        Task {
            let l = try? await Api.lyrics(t.id)
            if current?.id == t.id { lyrics = l }
        }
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
    AVPlayerItem(asset: AVURLAsset(url: Api.routed(url), options: ["AVURLAssetHTTPHeaderFieldsKey": Api.authHeaders]))
}
