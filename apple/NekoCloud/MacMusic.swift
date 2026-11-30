#if os(macOS)
import AVKit
import SwiftUI

// The Mac music pages, drawn as Music.app's are: a heading in the page, cover grids, and track tables.

// MARK: - Pages

struct MacMusicHome: View {
    @State private var cache = MusicCache.shared

    var body: some View {
        let recent = uniqueAlbums(cache.recentPlays).prefix(6)
        let top = Array(cache.topPlays.prefix(9))
        let added = cache.albums.sorted { $0.addedAt > $1.addedAt }.prefix(6)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                MacMusicHeading(title: "音樂")
                if !recent.isEmpty {
                    MacSectionHeading(title: "最近播放")
                    MacShelf(columns: 6) {
                        ForEach(recent) { t in
                            MacAlbumLink(id: t.albumId, cover: t.coverId, title: t.album, subtitle: t.albumArtist.isEmpty ? t.artist : t.albumArtist)
                        }
                    }
                }
                if !top.isEmpty {
                    MacSectionHeading(title: "最常播放", more: ("前 50", .musicTracks(.top)))
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 20), count: 3), spacing: 0) {
                        ForEach(Array(top.enumerated()), id: \.offset) { i, t in
                            Button { Music.shared.play(cache.topPlays, at: i) } label: {
                                HStack(spacing: 10) {
                                    CoverArt(id: t.coverId, radius: 5, maxPixel: 108).frame(width: 36, height: 36)
                                    Text("\(i + 1)").foregroundStyle(.secondary).frame(width: 14, alignment: .trailing)
                                    MacTitleArtist(track: t)
                                    Spacer(minLength: 0)
                                }
                                .padding(.vertical, 6)
                                .overlay(alignment: .bottom) { Rectangle().fill(.separator).frame(height: 0.5) }
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .macTrackMenu(t)
                        }
                    }
                    .padding(.horizontal, 16)
                }
                if !added.isEmpty {
                    MacSectionHeading(title: "最近加入")
                    MacShelf(columns: 6) {
                        ForEach(added) { a in MacAlbumLink(id: a.id, cover: a.coverId, title: a.title, subtitle: a.artist) }
                    }
                }
            }
            .padding(.bottom, 24)
        }
        .macMusicPage("音樂")
        .task {
            await fill(\.albums, empty: cache.albums.isEmpty) { try await Api.musicAlbums() }
            await fill(\.recentPlays, empty: cache.recentPlays.isEmpty) { try await Api.tracks(played: "recent") }
            await fill(\.topPlays, empty: cache.topPlays.isEmpty) { try await Api.tracks(played: "top") }
        }
    }

    /** The first track of each album, in play order, standing in for that album. */
    private func uniqueAlbums(_ tracks: [Track]) -> [Track] {
        var seen = Set<String>()
        return tracks.filter { seen.insert($0.albumId).inserted }
    }
}

struct MacAlbumsPage: View {
    @State private var cache = MusicCache.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                MacMusicHeading(title: "專輯", count: cache.albums.isEmpty ? nil : "\(cache.albums.count) 張專輯")
                MacCoverGrid {
                    ForEach(cache.albums) { a in MacAlbumLink(id: a.id, cover: a.coverId, title: a.title, subtitle: a.artist) }
                }
            }
        }
        .macMusicPage("專輯")
        .task { await fill(\.albums, empty: cache.albums.isEmpty) { try await Api.musicAlbums() } }
    }
}

struct MacAlbumPage: View {
    let id: String
    @State private var cache = MusicCache.shared

    var body: some View {
        ScrollView {
            if let d = cache.albumDetails[id] {
                let a = d.album
                VStack(alignment: .leading, spacing: 0) {
                    MacMusicHeader(
                        title: a.title,
                        by: (a.artist, a.artistId.isEmpty ? nil : .musicArtist(a.artistId)),
                        meta: [d.tracks.first?.genre ?? "", a.year > 0 ? "\(a.year)" : "", formatBadge(codec: a.codec, bitDepth: a.bitDepth, sampleRate: a.sampleRate)]
                            .filter { !$0.isEmpty }.joined(separator: "・"),
                        tracks: d.tracks
                    ) {
                        CoverArt(id: a.coverId, radius: 10, maxPixel: 660)
                    }
                    MacTrackTable(tracks: d.tracks, number: .track, showAlbum: false, artwork: false)
                    Text([releaseDate(a.released), "\(d.tracks.count) 首歌曲・\(totalLength(a.durationMs))"].compactMap { $0 }.joined(separator: "\n"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 24)
                        .padding(.top, 12)
                        .padding(.bottom, 28)
                }
            }
        }
        .macMusicPage(cache.albumDetails[id]?.album.title ?? "專輯")
        .task { await fill(\.albumDetails[id], empty: cache.albumDetails[id] == nil) { try await Api.musicAlbum(id) } }
    }
}

/** "2021-01-06" as 2021年1月6日. */
private func releaseDate(_ iso: String?) -> String? {
    guard let iso, let d = try? Date(iso, strategy: .iso8601.year().month().day()) else { return nil }
    return d.formatted(Date.FormatStyle(date: .long, time: .omitted, timeZone: .gmt)) // parsed as UTC midnight
}

/** 演出者 in the sidebar: the artists on the left and the chosen one's page beside them. */
struct MacArtistsPage: View {
    @State private var cache = MusicCache.shared
    @State private var chosen: String?

    var body: some View {
        HStack(spacing: 0) {
            List(cache.artists, selection: $chosen) { a in
                HStack(spacing: 10) {
                    CoverArt(id: a.coverId, radius: 16, maxPixel: 96).frame(width: 32, height: 32).clipShape(.circle)
                    Text(a.name).lineLimit(1)
                }
                .padding(.vertical, 4)
                .tag(a.id)
            }
            .listStyle(.sidebar)
            .frame(width: 230)
            Divider()
            Group {
                if let id = chosen ?? cache.artists.first?.id {
                    ScrollView { MacArtistDetail(id: id) }.id(id)
                } else {
                    Color.clear
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .macMusicPage("演出者")
        .task { await fill(\.artists, empty: cache.artists.isEmpty) { try await Api.musicArtists() } }
    }
}

/** An artist pushed from an album or song: the same page as in 演出者, on its own. */
struct MacArtistPage: View {
    let id: String
    @State private var cache = MusicCache.shared

    var body: some View {
        ScrollView { MacArtistDetail(id: id) }
            .macMusicPage(cache.artistDetails[id]?.artist.name ?? "演出者")
    }
}

private struct MacArtistDetail: View {
    let id: String
    @State var cache = MusicCache.shared
    @State var tracks: [Track] = []

    var body: some View {
        if let d = cache.artistDetails[id] {
            VStack(alignment: .leading, spacing: 0) {
                MacMusicHeader(title: d.artist.name, by: nil, meta: "\(d.artist.albums) 張專輯・\(d.artist.tracks) 首歌曲", tracks: tracks, artSize: 120, shuffle: false) {
                    CoverArt(id: d.artist.coverId, radius: 60, maxPixel: 360).clipShape(.circle)
                } more: {
                    Button { Task { await playRadio() } } label: { Text("演出者電台").padding(.horizontal, 6) }
                        .buttonStyle(.bordered)
                        .foregroundStyle(Color.accent)
                }
                if !d.albums.isEmpty {
                    MacSectionHeading(title: "專輯")
                    MacShelf(columns: 4) {
                        ForEach(d.albums) { a in MacAlbumLink(id: a.id, cover: a.coverId, title: a.title, subtitle: a.year > 0 ? "\(a.year)" : "") }
                    }
                }
                if !tracks.isEmpty {
                    MacSectionHeading(title: "歌曲")
                    MacTrackTable(tracks: tracks, number: .none, showArtist: false)
                }
            }
            .padding(.bottom, 24)
        }
        Color.clear.frame(height: 0).task(id: id) {
            if cache.tracks.isEmpty { cache.tracks = (try? await Api.$storedOnly.withValue(true) { try await Api.tracks() }) ?? [] }
            await fill(\.artistDetails[id], empty: cache.artistDetails[id] == nil) { try await Api.musicArtist(id) }
            await attempt { tracks = try await Api.tracks(artist: id) }
        }
    }
}

extension MacArtistDetail {
    /**
     * The artist's songs with those of the artists who share their main genre, shuffled,
     * as the home page's artist stations on the phone are made.
     */
    func playRadio() async {
        if cache.tracks.isEmpty { await attempt { cache.tracks = try await Api.tracks() } }
        let byArtist = Dictionary(grouping: cache.tracks, by: \.artistId)
        let genre: (String) -> String? = { a in
            Dictionary((byArtist[a] ?? []).map { ($0.genre.trimmingCharacters(in: .whitespaces).lowercased(), 1) }, uniquingKeysWith: +)
                .filter { !$0.key.isEmpty }.max { $0.value < $1.value }?.key
        }
        let mine = genre(id)
        let related = mine == nil ? [] : byArtist.keys.filter { $0 != id && genre($0) == mine }
        let station = (byArtist[id] ?? tracks) + related.flatMap { byArtist[$0] ?? [] }
        Music.shared.play(station, shuffled: true)
    }
}

/** 歌曲, and the 最常播放 and 最近播放 lists the home page links to; other lists keep the shared page. */
struct MacSongsPage: View {
    let kind: TrackListKind
    @State private var cache = MusicCache.shared

    var body: some View {
        switch kind {
        case .all: page("歌曲", \.tracks) { try await Api.tracks() }
        case .top: page("最常播放", \.topPlays) { try await Api.tracks(played: "top") }
        case .played: page("最近播放", \.recentPlays) { try await Api.tracks(played: "recent") }
        default: TrackListScreen(kind: kind)
        }
    }

    private func page(_ title: String, _ list: ReferenceWritableKeyPath<MusicCache, [Track]>, _ fetch: @escaping () async throws -> [Track]) -> some View {
        let tracks = cache[keyPath: list]
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                MacMusicHeading(title: title, count: tracks.isEmpty ? nil : "\(tracks.count) 首")
                MacTrackTable(tracks: tracks, number: kind == .all ? .none : .index, showPlays: tracks.contains { $0.plays != nil })
            }
            .padding(.bottom, 24)
        }
        .macMusicPage(title)
        .task { await fill(list, empty: tracks.isEmpty, fetch) }
    }
}

struct MacPlaylistsPage: View {
    @State private var cache = MusicCache.shared
    @State private var loaded = false
    @State private var naming = false
    @State private var name = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                MacMusicHeading(title: "播放清單", count: cache.playlists.isEmpty ? nil : "\(cache.playlists.count) 個")
                MacCoverGrid {
                    ForEach(cache.playlists) { p in
                        NavigationLink(value: Route.playlist(p.id)) {
                            MacCoverCard(title: p.name, subtitle: "\(p.tracks) 首") { CoverArt(id: p.coverId, radius: 8, maxPixel: 400) }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .overlay {
            if loaded && cache.playlists.isEmpty {
                ContentUnavailableView {
                    Label("沒有播放清單", systemImage: "music.note.list")
                } actions: {
                    Button("新播放清單") { name = ""; naming = true }
                }
            }
        }
        .macMusicPage("播放清單")
        .task { await fill(\.playlists, empty: cache.playlists.isEmpty) { try await Api.playlists() }; loaded = true }
        .alert("新播放清單", isPresented: $naming) {
            TextField("名稱", text: $name)
            Button("建立") {
                Task { await attempt { _ = try await Api.createPlaylist(name.trimmingCharacters(in: .whitespaces)); cache.playlists = try await Api.playlists() } }
            }
            Button("取消", role: .cancel) {}
        }
    }
}

struct MacPlaylistPage: View {
    let id: String
    @State private var detail: PlaylistDetail?
    @State private var renaming = false
    @State private var deleting = false
    @State private var name = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            if let d = detail {
                let p = d.playlist
                VStack(alignment: .leading, spacing: 0) {
                    MacMusicHeader(
                        title: p.name,
                        by: nil,
                        meta: ["\(d.tracks.count) 首歌曲", d.tracks.isEmpty ? "" : totalLength(p.durationMs), updated(p.updatedAt)].filter { !$0.isEmpty }.joined(separator: "・"),
                        tracks: d.tracks
                    ) {
                        mosaic(d.tracks)
                    } more: {
                        Menu {
                            Button("重新命名", systemImage: "pencil") { name = p.name; renaming = true }
                            Button("刪除播放清單", systemImage: "trash", role: .destructive) { deleting = true }
                        } label: {
                            Image(systemName: "ellipsis")
                        }
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .accessibilityLabel("更多")
                    }
                    MacTrackTable(tracks: d.tracks, number: .index, playlistId: id) { await load() }
                }
                .padding(.bottom, 24)
            }
        }
        .macMusicPage(detail?.playlist.name ?? "播放清單")
        .task { await load() }
        .alert("重新命名", isPresented: $renaming) {
            TextField("名稱", text: $name)
            Button("儲存") { Task { await attempt { try await Api.renamePlaylist(id, name.trimmingCharacters(in: .whitespaces)); await load() } } }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("要刪除這個播放清單嗎？", isPresented: $deleting, titleVisibility: .visible) {
            Button("刪除", role: .destructive) { Task { await attempt { try await Api.deletePlaylist(id); dismiss() } } }
        }
    }

    private func load() async {
        if detail == nil { detail = try? await Api.$storedOnly.withValue(true) { try await Api.playlist(id) } }
        await attempt { detail = try await Api.playlist(id) }
    }

    /** Four covers from the list, as Music.app draws a playlist; one when it has fewer albums. */
    @ViewBuilder private func mosaic(_ tracks: [Track]) -> some View {
        var seen = Set<String>()
        let covers = tracks.compactMap(\.coverId).filter { seen.insert($0).inserted }.prefix(4)
        if covers.count == 4 {
            Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow { CoverArt(id: covers[0], radius: 0, maxPixel: 330); CoverArt(id: covers[1], radius: 0, maxPixel: 330) }
                GridRow { CoverArt(id: covers[2], radius: 0, maxPixel: 330); CoverArt(id: covers[3], radius: 0, maxPixel: 330) }
            }
            .clipShape(.rect(cornerRadius: 10))
        } else {
            CoverArt(id: covers.first, radius: 10, maxPixel: 660)
        }
    }

    private func updated(_ iso: String) -> String {
        guard let d = ISO8601DateFormatter().date(from: iso) else { return "" }
        return "最近更新 " + d.formatted(.dateTime.month().day())
    }
}

// MARK: - Building blocks

/** The large title Music.app puts at the top of a page, with its count beside it. */
private struct MacMusicHeading: View {
    let title: String
    var count: String?
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title).font(.system(size: 22, weight: .bold))
            if let count { Text(count).font(.system(size: 12)).foregroundStyle(.secondary) }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 4)
    }
}

private struct MacSectionHeading: View {
    let title: String
    var more: (String, Route)?
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.system(size: 15, weight: .bold))
            Spacer()
            if case let (label, route)? = more {
                NavigationLink(label, value: route).buttonStyle(.link).font(.system(size: 12))
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 18)
        .padding(.bottom, 8)
    }
}

/** One row of covers, cut to as many as fit in [columns]. */
private struct MacShelf<Content: View>: View {
    let columns: Int
    @ViewBuilder let content: Content
    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 18, alignment: .top), count: columns), spacing: 18) { content }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
    }
}

private struct MacCoverGrid<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 18, alignment: .top)], spacing: 22) { content }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 24)
    }
}

private struct MacCoverCard<Art: View>: View {
    let title: String
    let subtitle: String
    var playing = false
    @ViewBuilder let art: Art
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            art
                .shadow(color: .black.opacity(0.14), radius: 4, y: 2)
                .overlay(alignment: .bottomTrailing) {
                    if playing {
                        Image(systemName: "waveform")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 24, height: 24)
                            .background(.black.opacity(0.55), in: .circle)
                            .padding(8)
                            .accessibilityLabel("正在播放")
                    }
                }
            Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1).padding(.top, 7)
            Text(subtitle).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
        }
        .contentShape(.rect)
    }
}

private struct MacAlbumLink: View {
    let id: String
    let cover: String?
    let title: String
    let subtitle: String
    @State private var music = Music.shared
    var body: some View {
        NavigationLink(value: Route.musicAlbum(id)) {
            MacCoverCard(title: title, subtitle: subtitle, playing: music.current?.albumId == id) {
                CoverArt(id: cover, radius: 8, maxPixel: 400)
            }
        }
        .buttonStyle(.plain)
    }
}

/** Art on the left; title, artist, details, and 播放 / 隨機播放 beside it. */
private struct MacMusicHeader<Art: View, More: View>: View {
    let title: String
    let by: (String, Route?)?
    let meta: String
    let tracks: [Track]
    var artSize: CGFloat = 220
    /** The artist page offers 演出者電台 in place of 隨機播放. */
    var shuffle = true
    @ViewBuilder let art: Art
    @ViewBuilder var more: More

    var body: some View {
        HStack(alignment: artSize < 200 ? .center : .bottom, spacing: 24) {
            art.frame(width: artSize, height: artSize).shadow(color: .black.opacity(0.25), radius: 15, y: 10)
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.system(size: 26, weight: .bold)).lineLimit(2)
                if case let (name, route)? = by {
                    Group {
                        if let route { NavigationLink(name, value: route).buttonStyle(.plain) } else { Text(name) }
                    }
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(Color.accent)
                    .padding(.top, 2)
                }
                if !meta.isEmpty { Text(meta).font(.system(size: 12)).foregroundStyle(.secondary).padding(.top, 6) }
                HStack(spacing: 10) {
                    Button { Music.shared.play(tracks) } label: { Label("播放", systemImage: "play.fill").padding(.horizontal, 6) }
                        .buttonStyle(.borderedProminent)
                    if shuffle {
                        Button { Music.shared.play(tracks, shuffled: true) } label: { Label("隨機播放", systemImage: "shuffle").padding(.horizontal, 6) }
                            .buttonStyle(.bordered)
                            .foregroundStyle(Color.accent)
                    }
                    more
                }
                .controlSize(.large)
                .disabled(tracks.isEmpty)
                .padding(.top, 16)
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 8)
        .padding(.bottom, 18)
    }
}

extension MacMusicHeader where More == EmptyView {
    init(title: String, by: (String, Route?)?, meta: String, tracks: [Track], artSize: CGFloat = 220, @ViewBuilder art: () -> Art) {
        self.init(title: title, by: by, meta: meta, tracks: tracks, artSize: artSize, art: art, more: { EmptyView() })
    }
}

private struct MacTitleArtist: View {
    let track: Track
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(track.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
            Text(track.artist).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
        }
    }
}

/**
 * Music.app's song table: a click selects, a double click plays from there, and the right-click
 * menu has the song actions the phone's row has.
 */
private struct MacTrackTable: View {
    enum Number { case none, track, index }
    let tracks: [Track]
    var number: Number = .none
    var showArtist = true
    var showAlbum = true
    var artwork = true
    var showPlays = false
    /** Set on a playlist's table, for 從播放清單移除. */
    var playlistId: String?
    var changed: () async -> Void = {}
    @State private var music = Music.shared
    @State private var selected: Int?

    var body: some View {
        LazyVStack(spacing: 0) {
            row(header: true) {
                if number != .none { Text("").frame(width: 34) }
                Text("歌曲").frame(maxWidth: .infinity, alignment: .leading)
                if showArtist { Text("演出者").frame(maxWidth: .infinity, alignment: .leading) }
                if showAlbum { Text("專輯").frame(maxWidth: .infinity, alignment: .leading) }
                Text("時間").frame(width: 50, alignment: .trailing)
                if showPlays { Text("播放次數").frame(width: 60, alignment: .trailing) }
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
            .overlay(alignment: .bottom) { Rectangle().fill(.separator).frame(height: 0.5) }
            ForEach(Array(tracks.enumerated()), id: \.offset) { i, t in
                let now = music.current?.id == t.id
                row(header: false) {
                    if number != .none {
                        Group {
                            if now {
                                Image(systemName: "waveform").foregroundStyle(Color.accent).accessibilityLabel("正在播放")
                            } else {
                                Text("\(number == .track ? t.track : i + 1)").foregroundStyle(.secondary)
                            }
                        }
                        .frame(width: 34, alignment: .trailing)
                    }
                    HStack(spacing: 8) {
                        if artwork { CoverArt(id: t.coverId, radius: 4, maxPixel: 84).frame(width: 28, height: 28) }
                        Text(t.title).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .foregroundStyle(now ? Color.accent : .primary)
                    if showArtist { Text(t.artist).lineLimit(1).foregroundStyle(now ? Color.accent : .secondary).frame(maxWidth: .infinity, alignment: .leading) }
                    if showAlbum { Text(t.album).lineLimit(1).foregroundStyle(now ? Color.accent : .secondary).frame(maxWidth: .infinity, alignment: .leading) }
                    Text(fmtDuration(t.durationMs)).monospacedDigit().foregroundStyle(now ? Color.accent : .secondary).frame(width: 50, alignment: .trailing)
                    if showPlays { Text("\(t.plays ?? 0)").monospacedDigit().foregroundStyle(now ? Color.accent : .secondary).frame(width: 60, alignment: .trailing) }
                }
                .font(.system(size: 13))
                .background(selected == i ? Color.accent.opacity(0.18) : i % 2 == 1 ? Color.primary.opacity(0.035) : .clear, in: .rect(cornerRadius: 5))
                .contentShape(.rect)
                .onTapGesture(count: 2) { music.play(tracks, at: i) }
                .simultaneousGesture(TapGesture().onEnded { selected = i })
                .macTrackMenu(t, playlistId: playlistId, changed: changed)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { music.play(tracks, at: i) }
            }
        }
        .padding(.horizontal, 16)
    }

    private func row<C: View>(header: Bool, @ViewBuilder _ cells: () -> C) -> some View {
        HStack(spacing: 12) { cells() }
            .padding(.horizontal, 8)
            .frame(height: header ? 26 : 34)
    }
}

private struct MacTrackMenu: ViewModifier {
    let track: Track
    var playlistId: String?
    var changed: () async -> Void = {}
    @State private var music = Music.shared
    @State private var adding = false

    func body(content: Content) -> some View {
        let fav = music.favs.contains(track.id)
        content
            .contextMenu {
                Button(fav ? "取消喜好項目" : "加入喜好項目", systemImage: fav ? "star.slash" : "star") {
                    Task { await music.toggleFav(track.id) }
                }
                Button("插播下一首", systemImage: "text.line.first.and.arrowtriangle.forward") { music.playNext(track) }
                Button("加入播放清單", systemImage: "text.badge.plus") { adding = true }
                Button("下載", systemImage: "arrow.down.circle") { download() }
                if let playlistId, let item = track.itemId {
                    Divider()
                    Button("從播放清單移除", systemImage: "minus.circle", role: .destructive) {
                        Task { await attempt { try await Api.removeFromPlaylist(playlistId, item); await changed() } }
                    }
                }
            }
            .sheet(isPresented: $adding) { PlaylistPicker(trackIds: [track.id]) }
    }

    /** The original file, under its own name, saved where the user picks. */
    private func download() {
        Task {
            Toast.shared.show("正在下載…")
            await attempt {
                let f = try await Api.downloadTrack(track)
                defer { try? FileManager.default.removeItem(at: f.deletingLastPathComponent()) }
                let panel = NSSavePanel()
                panel.nameFieldStringValue = f.lastPathComponent
                guard panel.runModal() == .OK, let dest = panel.url else { return }
                try? FileManager.default.removeItem(at: dest) // the panel already asked about replacing it
                try FileManager.default.moveItem(at: f, to: dest)
                Toast.shared.show("已下載「\(dest.lastPathComponent)」")
            }
        }
    }
}

private extension View {
    func macTrackMenu(_ t: Track, playlistId: String? = nil, changed: @escaping () async -> Void = {}) -> some View {
        modifier(MacTrackMenu(track: t, playlistId: playlistId, changed: changed))
    }

    /** The page's name for the window and the back menu, kept out of the toolbar the player fills; and the toolbar's search. */
    func macMusicPage(_ title: String) -> some View {
        modifier(MacMusicSearch()).navigationTitle(title).toolbar(removing: .title)
    }
}

/** The toolbar's search field: while it holds text, matching artists, albums and songs cover the page. */
private struct MacMusicSearch: ViewModifier {
    @State private var query = ""
    @State private var songs: [Track] = []
    @State private var cache = MusicCache.shared

    func body(content: Content) -> some View {
        let q = query.trimmingCharacters(in: .whitespaces)
        content
            .overlay {
                if !q.isEmpty { results(q.lowercased()).background(.background) }
            }
            .searchable(text: $query, placement: .toolbar, prompt: "搜尋")
            .task(id: q) {
                guard !q.isEmpty else { songs = []; return }
                try? await Task.sleep(for: .milliseconds(250)) // typing: wait for a pause before asking the NAS
                guard !Task.isCancelled else { return }
                await attempt { songs = try await Api.tracks(q: q) }
            }
    }

    private func results(_ q: String) -> some View {
        let artists = cache.artists.filter { $0.name.lowercased().contains(q) }.prefix(6)
        let albums = cache.albums.filter { $0.title.lowercased().contains(q) || $0.artist.lowercased().contains(q) }.prefix(6)
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if artists.isEmpty && albums.isEmpty && songs.isEmpty {
                    ContentUnavailableView.search(text: query).padding(.top, 80)
                }
                if !artists.isEmpty {
                    MacSectionHeading(title: "演出者")
                    MacShelf(columns: 6) {
                        ForEach(artists) { a in
                            NavigationLink(value: Route.musicArtist(a.id)) {
                                MacCoverCard(title: a.name, subtitle: "\(a.tracks) 首歌曲") { CoverArt(id: a.coverId, radius: 0, maxPixel: 400).clipShape(.circle) }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                if !albums.isEmpty {
                    MacSectionHeading(title: "專輯")
                    MacShelf(columns: 6) {
                        ForEach(albums) { a in MacAlbumLink(id: a.id, cover: a.coverId, title: a.title, subtitle: a.artist) }
                    }
                }
                if !songs.isEmpty {
                    MacSectionHeading(title: "歌曲")
                    MacTrackTable(tracks: songs)
                }
            }
            .padding(.bottom, 24)
        }
        .task {
            if cache.artists.isEmpty { await fill(\.artists, empty: true) { try await Api.musicArtists() } }
            if cache.albums.isEmpty { await fill(\.albums, empty: true) { try await Api.musicAlbums() } }
        }
    }
}

/** Fills a cache entry: the copy kept from the last visit first when there is none yet, then the NAS's. */
private func fill<T: Equatable>(_ key: ReferenceWritableKeyPath<MusicCache, T>, empty: Bool, _ fetch: @escaping () async throws -> T) async {
    let cache = MusicCache.shared
    if empty, let v = try? await Api.$storedOnly.withValue(true, operation: fetch) { cache[keyPath: key] = v }
    await attempt {
        let v = try await fetch()
        if v != cache[keyPath: key] { cache[keyPath: key] = v }
    }
}

private func fill<T: Equatable>(_ key: ReferenceWritableKeyPath<MusicCache, T?>, empty: Bool, _ fetch: @escaping () async throws -> T) async {
    await fill(key, empty: empty) { Optional(try await fetch()) }
}

// MARK: - Player

/** Music.app's toolbar: transport, the now-playing display, volume, then lyrics, queue and output. */
struct MacPlayerToolbar: ToolbarContent {
    @Binding var pane: MacPlayerPane.Kind?
    @State private var music = Music.shared

    var body: some ToolbarContent {
        // Three capsules, as the design draws them: transport, the now-playing display, volume.
        // In the centre with the display, so the back button keeps a capsule of its own.
        ToolbarItem(placement: .principal) { transport }
        if #available(macOS 26.0, *) {
            ToolbarSpacer(.fixed, placement: .principal)
        }
        ToolbarItem(placement: .principal) { MacNowPlayingDisplay(pane: $pane) }
        if #available(macOS 26.0, *) {
            ToolbarSpacer(.fixed, placement: .principal)
        }
        ToolbarItem(placement: .principal) { volume }
        ToolbarItemGroup(placement: .primaryAction) {
            toggle(.lyrics, "歌詞", "quote.bubble")
            toggle(.queue, "待播清單", "list.bullet")
            MacRoutePicker().frame(width: 28, height: 22).help("輸出裝置")
        }
    }

    private var transport: some View {
        HStack(spacing: 4) {
            control("隨機播放", "shuffle", dim: !music.shuffle) { music.setShuffle(!music.shuffle) }
            control("上一首", "backward.fill") { music.previous() }
            control(music.playing ? "暫停" : "播放", music.playing ? "pause.fill" : "play.fill", size: 17) { music.toggle() }
            control("下一首", "forward.fill") { music.next() }
            control("重複播放", music.repeatMode == .one ? "repeat.1" : "repeat", dim: music.repeatMode == .off) { music.cycleRepeat() }
        }
        .padding(.horizontal, 4)
    }

    private func control(_ title: String, _ icon: String, size: CGFloat = 13, dim: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: size, weight: .medium)).frame(width: 30, height: 26).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(dim ? .tertiary : .primary)
        .help(title)
        .accessibilityLabel(title)
    }

    private var volume: some View {
        HStack(spacing: 6) {
            Image(systemName: "speaker.wave.2.fill").font(.system(size: 12)).foregroundStyle(.secondary)
            Slider(value: $music.volume, in: 0...1).controlSize(.mini).frame(width: 74).accessibilityLabel("音量")
        }
        .padding(.horizontal, 10)
    }

    private func toggle(_ k: MacPlayerPane.Kind, _ title: String, _ icon: String) -> some View {
        Toggle(title, systemImage: icon, isOn: Binding(get: { pane == k }, set: { pane = $0 ? k : nil }))
    }
}

/** Cover, title and "artist — album" over a thin progress line; the cover opens the full player, the text the signal path. */
private struct MacNowPlayingDisplay: View {
    @Binding var pane: MacPlayerPane.Kind?
    @State private var music = Music.shared
    @State private var signal = false

    var body: some View {
        if let t = music.current {
            HStack(spacing: 10) {
                Button { music.showNowPlaying = true } label: {
                    CoverArt(id: t.coverId, radius: 5, maxPixel: 84).frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("正在播放")
                Button { signal.toggle() } label: {
                    VStack(spacing: 0) {
                        Text(t.title).font(.system(size: 11.5, weight: .semibold)).lineLimit(1)
                        Text(t.album.isEmpty ? t.artist : "\(t.artist) — \(t.album)").font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 6)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("訊號路徑與音質")
                .popover(isPresented: $signal, arrowEdge: .bottom) { MacSignalPath(track: t) }
                Button { pane = pane == .lyrics ? nil : .lyrics } label: { Image(systemName: "quote.bubble") }
                    .buttonStyle(.plain)
                    .foregroundStyle(pane == .lyrics ? Color.accent : .secondary)
                    .accessibilityLabel("歌詞")
            }
            .padding(.leading, 4)
            .padding(.trailing, 12)
            .frame(width: 400, height: 36) // the toolbar keeps its own height, so this fits inside it as Music.app's display does
            .overlay(alignment: .bottom) { progress.padding(.leading, 42).padding(.trailing, 40) }
        }
    }

    /** A thin line that seeks where it is clicked or dragged. */
    private var progress: some View {
        GeometryReader { g in
            let f = music.duration > 0 ? min(max(music.elapsed / music.duration, 0), 1) : 0
            Capsule().fill(.quaternary)
                .overlay(alignment: .leading) { Capsule().fill(.secondary).frame(width: g.size.width * f) }
                .frame(height: 2)
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 0).onEnded { v in
                    music.seek(to: min(max(v.location.x / g.size.width, 0), 1) * music.duration)
                })
        }
        .frame(height: 6)
        .accessibilityElement()
        .accessibilityLabel("播放進度")
        .accessibilityValue("\(fmtDuration(Int64(music.elapsed * 1000))) / \(fmtDuration(Int64(music.duration * 1000)))")
    }
}

/** The file, how it is played, and where it goes, as the phone's signal path sheet says. */
private struct MacSignalPath: View {
    let track: Track
    @State private var music = Music.shared

    var body: some View {
        let quality = music.signalQuality(for: track)
        Form {
            Section {
                row("來源檔案", detailedAudioSpec(track).isEmpty ? "音訊檔案" : detailedAudioSpec(track), "music.note", .pink)
                row("解碼", quality.title, "waveform", .indigo)
                row("輸出裝置", music.audioRoute.sampleRate > 0 ? "\(music.audioRoute.portName)・\(formatKHz(music.audioRoute.sampleRate))" : music.audioRoute.portName, music.audioRoute.portKind.icon, .green)
            }
            Section {
                Toggle("對齊外接 DAC 取樣率", isOn: $music.sampleRateMatching)
            }
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .top, spacing: 0) {
            Text("訊號路徑與音質").font(.system(size: 15, weight: .bold)).frame(maxWidth: .infinity, alignment: .leading).padding([.horizontal, .top], 20)
        }
        .frame(width: 340)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func formatKHz(_ hz: Double) -> String {
        (hz / 1000).formatted(.number.precision(.fractionLength(0...1))) + " kHz"
    }

    private func row(_ title: String, _ detail: String, _ icon: String, _ color: Color) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: icon).foregroundStyle(.white).frame(width: 22, height: 22).background(color, in: .rect(cornerRadius: 5))
        }
    }
}

/** AirPlay and the Mac's other outputs. */
private struct MacRoutePicker: NSViewRepresentable {
    func makeNSView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.isRoutePickerButtonBordered = false
        return v
    }
    func updateNSView(_ nsView: AVRoutePickerView, context: Context) {}
}

/** The lyrics or up-next pane beside the page. */
struct MacPlayerPane: View {
    enum Kind { case lyrics, queue }
    let kind: Kind
    @State private var music = Music.shared
    @AppStorage("japaneseLyricReading") private var reading = ""
    @AppStorage("showJapaneseLyricKatakana") private var hadKatakana = false

    var body: some View {
        switch kind {
        case .lyrics: lyrics.task(id: music.lyricRevision) { await music.loadLyricVersions() }
        case .queue: queue
        }
    }

    @ViewBuilder private var lyrics: some View {
        if let l = music.lyrics, !l.lines.isEmpty {
            let cur = l.current(at: music.elapsed)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(l.lines) { line in
                            let on = !l.synced || line.id == cur
                            let style = JapaneseLyricReading(rawValue: reading) ?? (hadKatakana ? .katakana : .off)
                            let ruby = style != .off && line.ruby.map(\.text).joined() == line.text ? line.ruby : []
                            VStack(alignment: .leading, spacing: 2) {
                                if ruby.isEmpty, style != .off, let kana = line.katakana, !kana.isEmpty {
                                    Text(style.text(kana)).font(.system(size: 11, weight: .semibold))
                                }
                                rubyLine(line, ruby, style)
                                    .font(.system(size: 19, weight: .bold))
                                    .modifier(RubyLayout(on: !ruby.isEmpty, kanaSize: 9, opacity: 1, color: on ? .primary : Color.primary.opacity(0.3)))
                                if let tr = line.translation, !tr.isEmpty { Text(tr).font(.system(size: 13, weight: .medium)) }
                            }
                            .foregroundStyle(on ? .primary : .tertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(.rect)
                            .onTapGesture { if let time = line.time { music.seek(to: time) } }
                            .id(line.id)
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.vertical, 20)
                }
                .onChange(of: cur) { withAnimation { proxy.scrollTo(cur, anchor: .center) } }
                .onAppear { proxy.scrollTo(cur, anchor: .center) }
            }
        } else {
            Text(music.lyrics == nil ? "正在載入歌詞…" : "沒有歌詞")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /** The line with each kanji run marked with its reading, which RubyLayout draws above it. */
    private func rubyLine(_ line: Lyrics.Line, _ ruby: [Lyrics.Ruby], _ style: JapaneseLyricReading) -> Text {
        guard !ruby.isEmpty else { return Text(line.text.isEmpty ? "♪" : line.text) }
        return ruby.enumerated().reduce(Text("")) { text, piece in
            let (i, p) = piece
            return text + (p.kana.map { Text(p.text).customAttribute(RubyMark(id: i, kana: style.text($0))) } ?? Text(p.text))
        }
    }

    private var queue: some View {
        let next = Array(music.upNext)
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let t = music.current {
                    Text("正在播放").font(.system(size: 13, weight: .semibold))
                    queueRow(t).padding(.top, 6).padding(.bottom, 14)
                }
                HStack {
                    Text("接下來播放").font(.system(size: 13, weight: .semibold))
                    Spacer()
                    if !next.isEmpty {
                        Button("清除") { music.removeUpNext(IndexSet(next.indices)) }.buttonStyle(.link).font(.system(size: 12))
                    }
                }
                ForEach(Array(next.enumerated()), id: \.offset) { i, t in
                    Button { music.jump(toUpNext: i) } label: { queueRow(t) }
                        .buttonStyle(.plain)
                        .macTrackMenu(t)
                }
            }
            .padding(16)
        }
    }

    private func queueRow(_ t: Track) -> some View {
        HStack(spacing: 10) {
            CoverArt(id: t.coverId, radius: 5, maxPixel: 108).frame(width: 36, height: 36)
            MacTitleArtist(track: t)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 4)
        .contentShape(.rect)
    }
}
#endif
