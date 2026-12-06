#if os(macOS)
import AVKit
import SwiftUI

// The Mac music pages, drawn as Music.app's are: a heading in the page, cover grids, and track tables.

/** The page's side margin, which headings, shelves, tables and text all line up on. */
private let macMargin: CGFloat = 32

extension Color {
    /** Music.app's red: the music pages' accent, while the rest of the app keeps its own. */
    static let musicAccent = Color(red: 250 / 255, green: 45 / 255, blue: 72 / 255)
}

// MARK: - Pages

struct MacMusicHome: View {
    @State private var cache = MusicCache.shared
    @State private var mixes: [MacMix] = []
    @State private var years: [MacMix] = []

    var body: some View {
        let recent = uniqueAlbums(cache.recentPlays).prefix(6)
        let top = Array(cache.topPlays.prefix(9))
        let added = cache.albums.sorted { $0.addedAt > $1.addedAt }.prefix(6)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                MacMusicHeading(title: greeting)
                quickTiles
                if !mixes.isEmpty || !years.isEmpty {
                    MacSectionHeading(title: "為你製作")
                    MacShelf {
                        ForEach(mixes + years) { m in
                            Button { Music.shared.play(m.tracks, from: "\(m.kind) \(m.name)") } label: {
                                VStack(alignment: .leading, spacing: 0) {
                                    MacMixArt(kind: m.kind, name: m.name, cover: m.tracks.first(where: \.hasCover)?.coverId, tint: m.tint)
                                    Text(m.subtitle).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2).padding(.top, 9)
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(m.kind) \(m.name)")
                        }
                    }
                }
                if !recent.isEmpty {
                    MacSectionHeading(title: "最近播放", more: ("顯示全部", .musicTracks(.played)))
                    MacShelf {
                        ForEach(recent) { t in
                            MacAlbumLink(id: t.albumId, cover: t.coverId, title: t.album, subtitle: t.albumArtist.isEmpty ? t.artist : t.albumArtist)
                        }
                    }
                }
                if !top.isEmpty {
                    MacSectionHeading(title: "最常播放", more: ("顯示全部", .musicTracks(.top)))
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 18), count: 3), spacing: 0) {
                        ForEach(Array(top.enumerated()), id: \.offset) { i, t in
                            Button { Music.shared.play(cache.topPlays, at: i, from: "最常播放") } label: {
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
                    .padding(.horizontal, macMargin)
                }
                if !added.isEmpty {
                    MacSectionHeading(title: "最近加入")
                    MacShelf {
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
            await fill(\.tracks, empty: cache.tracks.isEmpty) { try await Api.tracks() }
        }
        .task(id: cache.tracks.count) {
            let library = cache.tracks
            mixes = await Task.detached { MacMix.make(from: library) }.value
        }
        .task { await loadYears() }
    }

    /** 那年常聽 and 今年常聽: the songs played most last year and this one, when there were enough. Older servers cannot say. */
    private func loadYears() async {
        if cache.summary == nil { cache.summary = try? await Api.musicSummary() }
        guard cache.summary?.playSlots == true else { return }
        let now = Calendar.current.component(.year, from: .now)
        var found: [MacMix] = []
        for (year, name, tint) in [(now - 1, "那年常聽", Color.purple), (now, "今年常聽", Color.indigo)] {
            if let list = try? await Api.tracks(year: year), list.count >= 10 {
                found.append(MacMix(kind: "\(year) 回顧", name: name, subtitle: "\(year) 年播放最多的 \(list.count) 首", tint: tint, tracks: list))
            }
        }
        years = found
    }

    private var greeting: String {
        switch Calendar.current.component(.hour, from: .now) {
        case 5..<11: "早安"
        case 11..<18: "午安"
        default: "晚安"
        }
    }

    /** 喜好項目, then playlists and recently played albums: eight places to go back to. */
    private var quickTiles: some View {
        let playlists = cache.playlists.prefix(3).map { QuickTile(id: "p" + $0.id, title: $0.name, cover: $0.coverId, route: .playlist($0.id), albumId: nil) }
        let albums = uniqueAlbums(cache.recentPlays).map { QuickTile(id: "a" + $0.albumId, title: $0.album, cover: $0.coverId, route: .musicAlbum($0.albumId), albumId: $0.albumId) }
        let tiles = Array((playlists + albums).prefix(6))
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
            NavigationLink(value: Route.musicTracks(.favorites)) {
                quickTile("喜好項目", playing: false) {
                    Image(systemName: "heart.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(macLovedGradient)
                }
            }
            .buttonStyle(.plain)
            NavigationLink(value: Route.musicTracks(.lossless)) {
                quickTile("高解析度與無損", playing: false) {
                    Image(systemName: "waveform")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(LinearGradient(colors: [.indigo, .black], startPoint: .topLeading, endPoint: .bottomTrailing))
                }
            }
            .buttonStyle(.plain)
            ForEach(tiles) { t in
                NavigationLink(value: t.route) {
                    quickTile(t.title, playing: t.albumId != nil && Music.shared.current?.albumId == t.albumId) { CoverArt(id: t.cover, radius: 0, maxPixel: 180) }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, macMargin)
        .padding(.top, 2)
    }

    private struct QuickTile: Identifiable {
        let id: String
        let title: String
        let cover: String?
        let route: Route
        let albumId: String?
    }

    private func quickTile<Art: View>(_ title: String, playing: Bool, @ViewBuilder art: () -> Art) -> some View {
        HStack(spacing: 12) {
            art().frame(width: 60, height: 60).clipped()
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(playing ? Color.musicAccent : .primary)
                .lineLimit(2)
            Spacer(minLength: 0)
            if playing {
                Image(systemName: "waveform").foregroundStyle(Color.musicAccent).symbolEffect(.variableColor.iterative, isActive: Music.shared.playing)
            }
        }
        .padding(.trailing, 14)
        .frame(height: 60)
        .background(Color.primary.opacity(0.055))
        .clipShape(.rect(cornerRadius: 10))
        .contentShape(.rect)
    }

    /** The first track of each album, in play order, standing in for that album. */
    private func uniqueAlbums(_ tracks: [Track]) -> [Track] {
        var seen = Set<String>()
        return tracks.filter { seen.insert($0.albumId).inserted }
    }
}

struct MacAlbumsPage: View {
    @State private var cache = MusicCache.shared
    @AppStorage("macAlbumsSort") private var sort = "added"
    @State private var format = AudioFormatFilter.all

    var body: some View {
        let formats = AudioFormatFilter.allCases.filter { f in f == .all || cache.albums.contains { f.matches(codec: $0.codec, bitDepth: $0.bitDepth, sampleRate: $0.sampleRate) } }
        let shown = format == .all ? cache.albums : cache.albums.filter { format.matches(codec: $0.codec, bitDepth: $0.bitDepth, sampleRate: $0.sampleRate) }
        let albums: [MusicAlbum] = switch sort {
        case "title": shown.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case "artist": shown.sorted { ($0.artist, $0.year) < ($1.artist, $1.year) }
        case "year": shown.sorted { $0.year > $1.year }
        default: shown.sorted { $0.addedAt > $1.addedAt }
        }
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    MacMusicHeading(title: "專輯", count: albums.isEmpty ? nil : "\(albums.count) 張")
                    Spacer()
                    MacFormatMenu(selection: $format, options: formats, trailing: 12)
                    MacSortChips(selection: $sort, options: [("added", "最近加入"), ("title", "標題"), ("artist", "演出者"), ("year", "年份")])
                }
                MacCoverGrid {
                    ForEach(albums) { a in MacAlbumLink(id: a.id, cover: a.coverId, title: a.title, subtitle: a.artist) }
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
    @State private var music = Music.shared
    @State private var adding = false

    var body: some View {
        ScrollView {
            if let d = cache.albumDetails[id] {
                let a = d.album
                VStack(alignment: .leading, spacing: 0) {
                    MacMusicHeader(
                        kind: "專輯",
                        title: a.title,
                        by: (a.artist, a.artistId.isEmpty ? nil : .musicArtist(a.artistId)),
                        meta: [d.tracks.first?.genre ?? "", a.year > 0 ? "\(a.year)" : "", formatBadge(codec: a.codec, bitDepth: a.bitDepth, sampleRate: a.sampleRate)]
                            .filter { !$0.isEmpty }.joined(separator: "・"),
                        tracks: d.tracks
                    ) {
                        CoverArt(id: a.coverId, radius: 12, maxPixel: 700)
                    } more: {
                        // Favorites are per song, so the album's heart is all of its songs.
                        let loved = d.tracks.allSatisfy { music.favs.contains($0.id) }
                        Button(loved ? "取消喜好項目" : "加入喜好項目", systemImage: loved ? "heart.fill" : "heart") {
                            Task { for t in d.tracks where music.favs.contains(t.id) == loved { await music.toggleFav(t.id) } }
                        }
                        .labelStyle(.iconOnly)
                        Menu {
                            Button("插播下一首", systemImage: "text.line.first.and.arrowtriangle.forward") { for t in d.tracks.reversed() { music.playNext(t) } }
                            Button("加入播放清單", systemImage: "text.badge.plus") { adding = true }
                        } label: {
                            Image(systemName: "ellipsis")
                        }
                        .menuStyle(.button)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .accessibilityLabel("更多")
                    }
                    MacTrackTable(tracks: d.tracks, number: .track, showArtist: false, showAlbum: false, artwork: false, showPlays: d.tracks.contains { $0.plays != nil }, albumArtist: a.artist, source: a.title)
                    Text([releaseDate(a.released), "\(d.tracks.count) 首歌曲・\(totalLength(a.durationMs))"].compactMap { $0 }.joined(separator: "\n"))
                        .font(.system(size: 12))
                        .lineSpacing(4)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, macMargin + 10)
                        .padding(.top, 16)
                    let more = (cache.artistDetails[a.artistId]?.albums ?? []).filter { $0.id != id }
                    if !more.isEmpty {
                        MacSectionHeading(title: "更多 \(a.artist) 的作品")
                        MacShelf {
                            ForEach(more) { m in MacAlbumLink(id: m.id, cover: m.coverId, title: m.title, subtitle: m.year > 0 ? "\(m.year)" : "") }
                        }
                    }
                }
            }
        }
        .macMusicPage(cache.albumDetails[id]?.album.title ?? "專輯")
        .sheet(isPresented: $adding) { PlaylistPicker(trackIds: cache.albumDetails[id]?.tracks.map(\.id) ?? []) }
        .task {
            await fill(\.albumDetails[id], empty: cache.albumDetails[id] == nil) { try await Api.musicAlbum(id) }
            if let artist = cache.albumDetails[id]?.album.artistId, !artist.isEmpty {
                await fill(\.artistDetails[artist], empty: cache.artistDetails[artist] == nil) { try await Api.musicArtist(artist) }
            }
        }
    }
}

/** "2021-01-06" as 2021年1月6日. */
private func releaseDate(_ iso: String?) -> String? {
    guard let iso, let d = try? Date(iso, strategy: .iso8601.year().month().day()) else { return nil }
    return d.formatted(Date.FormatStyle(date: .long, time: .omitted, timeZone: .gmt)) // parsed as UTC midnight
}

/** 演出者 in the sidebar: every artist as a round portrait, by name or by how much they are played. */
struct MacArtistsPage: View {
    @State private var cache = MusicCache.shared
    @AppStorage("macArtistsSort") private var sort = "name"

    var body: some View {
        let artists = sort == "plays"
            ? cache.artists.sorted { (artistPlays[$0.id] ?? 0) > (artistPlays[$1.id] ?? 0) }
            : cache.artists.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    MacMusicHeading(title: "演出者", count: cache.artists.isEmpty ? nil : "\(cache.artists.count) 位")
                    Spacer()
                    MacSortChips(selection: $sort, options: [("name", "名稱"), ("plays", "最常播放")])
                }
                MacCoverGrid { ForEach(artists) { MacArtistLink(artist: $0) } }
            }
        }
        .macMusicPage("演出者")
        .task {
            await fill(\.artists, empty: cache.artists.isEmpty) { try await Api.musicArtists() }
            if cache.tracks.isEmpty { await fill(\.tracks, empty: true) { try await Api.tracks() } }
        }
    }

    private var artistPlays: [String: Int] {
        cache.tracks.reduce(into: [:]) { $0[$1.artistId, default: 0] += $1.plays ?? 0 }
    }
}

private struct MacArtistLink: View {
    let artist: MusicArtist
    var subtitle: String?
    var body: some View {
        NavigationLink(value: Route.musicArtist(artist.id)) {
            MacCoverCard(title: artist.name, subtitle: subtitle ?? "\(artist.tracks) 首", centered: true) {
                CoverArt(id: artist.coverId, radius: 0, maxPixel: 400).aspectRatio(1, contentMode: .fill).clipShape(.circle)
            }
        }
        .buttonStyle(.plain)
    }
}

/** Music.app's sort pills beside a page title. */
/** The phone's format chips as one menu: 全部, 高解析度, 無損 and the codecs the list has. */
private struct MacFormatMenu: View {
    @Binding var selection: AudioFormatFilter
    let options: [AudioFormatFilter]
    var trailing = macMargin

    var body: some View {
        if options.count > 1 {
            Picker("格式", selection: $selection) {
                ForEach(options) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize()
            .padding(.trailing, trailing)
            .help("格式")
        }
    }
}

private struct MacSortChips: View {
    @Binding var selection: String
    let options: [(String, String)]
    var body: some View {
        HStack(spacing: 6) {
            ForEach(options, id: \.0) { key, title in
                let on = selection == key
                Button(title) { selection = key }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: on ? .semibold : .regular))
                    .foregroundStyle(on ? Color(nsColor: .windowBackgroundColor) : .primary)
                    .padding(.horizontal, 10)
                    .frame(height: 24)
                    .background(on ? AnyShapeStyle(.primary) : AnyShapeStyle(.quaternary.opacity(0.7)), in: .capsule)
                    .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(.trailing, macMargin)
    }
}

/** An artist pushed from an album or song: the same page as in 演出者, on its own. */
struct MacArtistPage: View {
    let id: String
    @State private var cache = MusicCache.shared

    var body: some View {
        // The picture runs up under the clear toolbar, as Music.app's artist pages do.
        ScrollView { MacArtistDetail(id: id) }
            .ignoresSafeArea(.container, edges: .top)
            .clearTopEdge()
            .macMusicPage(cache.artistDetails[id]?.artist.name ?? "演出者")
    }
}

private struct MacArtistDetail: View {
    let id: String
    @State var cache = MusicCache.shared
    @State var tracks: [Track] = []

    var body: some View {
        if let d = cache.artistDetails[id] {
            let popular = Array(tracks.sorted { ($0.plays ?? 0) > ($1.plays ?? 0) }.prefix(5))
            let similar = similarArtists
            VStack(alignment: .leading, spacing: 0) {
                hero(d.artist)
                if !popular.isEmpty {
                    MacSectionHeading(title: "熱門歌曲")
                    MacTrackTable(tracks: popular, number: .index, showArtist: false, showPlays: popular.contains { $0.plays != nil }, source: d.artist.name)
                }
                if !d.albums.isEmpty {
                    MacSectionHeading(title: "專輯")
                    MacShelf {
                        ForEach(d.albums) { a in MacAlbumLink(id: a.id, cover: a.coverId, title: a.title, subtitle: a.year > 0 ? "\(a.year)" : "") }
                    }
                }
                if tracks.count > popular.count {
                    MacSectionHeading(title: "所有歌曲")
                    MacTrackTable(tracks: tracks, number: .none, showArtist: false, source: d.artist.name)
                }
                if !similar.isEmpty {
                    MacSectionHeading(title: "相似的演出者")
                    MacShelf { ForEach(similar) { MacArtistLink(artist: $0, subtitle: "演出者") } }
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
    /** The artist's picture across the page, fading into it, with the name and actions over it. */
    func hero(_ a: MusicArtist) -> some View {
        Color.clear
            .frame(height: 300)
            .overlay {
                CoverArt(id: a.coverId, radius: 0, maxPixel: 1200)
                    .aspectRatio(contentMode: .fill)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .clipped()
            .overlay {
                LinearGradient(stops: [.init(color: .black.opacity(0.05), location: 0), .init(color: .black.opacity(0.35), location: 0.5), .init(color: Color(nsColor: .windowBackgroundColor), location: 1)], startPoint: .top, endPoint: .bottom)
            }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(a.name).font(.system(size: 60, weight: .heavy)).kerning(-1).lineLimit(1).minimumScaleFactor(0.4)
                    Text("\(a.tracks) 首歌曲・\(a.albums) 張專輯").font(.system(size: 13.5)).foregroundStyle(.secondary).padding(.top, 4)
                    HStack(spacing: 10) {
                        Button { Music.shared.play(tracks, from: a.name) } label: { Label("播放", systemImage: "play.fill") }
                            .buttonStyle(MacHeaderButton(filled: true))
                        Button { Music.shared.play(tracks, shuffled: true, from: a.name) } label: { Label("隨機播放", systemImage: "shuffle") }
                            .buttonStyle(MacHeaderButton())
                        Button("演出者電台") { Task { await playRadio() } }
                            .buttonStyle(MacHeaderButton())
                    }
                    .disabled(tracks.isEmpty)
                    .padding(.top, 14)
                }
                .padding(.horizontal, macMargin)
                .padding(.bottom, 26)
            }
    }

    /** Artists whose main genre is this one's, most played first. */
    var similarArtists: [MusicArtist] {
        let byArtist = Dictionary(grouping: cache.tracks, by: \.artistId)
        guard let mine = mainGenre(byArtist[id] ?? tracks) else { return [] }
        let plays = byArtist.mapValues { $0.reduce(0) { $0 + ($1.plays ?? 0) } }
        return cache.artists
            .filter { $0.id != id && mainGenre(byArtist[$0.id] ?? []) == mine }
            .sorted { (plays[$0.id] ?? 0) > (plays[$1.id] ?? 0) }
            .prefix(5).map { $0 }
    }

    /**
     * The artist's songs with those of the artists who share their main genre, shuffled,
     * as the home page's artist stations on the phone are made.
     */
    func playRadio() async {
        if cache.tracks.isEmpty { await attempt { cache.tracks = try await Api.tracks() } }
        let station = artistStation(id, in: cache.tracks)
        Music.shared.play(station.isEmpty ? tracks : station, shuffled: true, from: cache.artistDetails[id].map { "\($0.artist.name) 電台" })
    }
}

/** The artist's songs with those of the artists who share their main genre. */
private func artistStation(_ id: String, in library: [Track]) -> [Track] {
    let byArtist = Dictionary(grouping: library, by: \.artistId)
    let mine = mainGenre(byArtist[id] ?? [])
    let related = mine == nil ? [] : byArtist.keys.filter { $0 != id && mainGenre(byArtist[$0] ?? []) == mine }
    return (byArtist[id] ?? []) + related.flatMap { byArtist[$0] ?? [] }
}

/** 電台: endless shuffles drawn from the library, around the most played artists and the main genres. */
struct MacRadioPage: View {
    @State private var cache = MusicCache.shared
    @State private var slots: [(name: String, tracks: [Track])] = []
    private static let slotNames = [("morning", "早晨"), ("afternoon", "午後"), ("evening", "晚上"), ("night", "深夜"), ("weekend", "週末")]

    /** The five most played artists. */
    private var artists: [MusicArtist] {
        var plays: [String: Int] = [:]
        for t in cache.tracks { plays[t.artistId, default: 0] += t.plays ?? 0 }
        let played = cache.artists.filter { (plays[$0.id] ?? 0) > 0 }
        return Array(played.sorted { plays[$0.id]! > plays[$1.id]! }.prefix(5))
    }

    /** The five genres with the most songs, each with its songs. */
    private var genres: [(key: String, value: [Track])] {
        let tagged = cache.tracks.filter { !$0.genre.trimmingCharacters(in: .whitespaces).isEmpty }
        let grouped = Dictionary(grouping: tagged) { $0.genre.trimmingCharacters(in: .whitespaces) }
        return Array(grouped.sorted { $0.value.count > $1.value.count }.prefix(5))
    }

    var body: some View {
        let artists = artists
        let genres = genres
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                MacMusicHeading(title: "電台", count: "從收藏延伸，不會中斷")
                if !artists.isEmpty {
                    MacSectionHeading(title: "演出者電台")
                    MacShelf {
                        ForEach(Array(artists.enumerated()), id: \.element.id) { i, a in
                            station(a.name, kind: "電台", caption: "以 \(a.name) 為中心，混入風格相近的歌", cover: a.coverId, tint: Self.tints[i % Self.tints.count]) {
                                Music.shared.play(artistStation(a.id, in: cache.tracks), shuffled: true, from: "\(a.name) 電台")
                            }
                        }
                    }
                }
                if !genres.isEmpty {
                    MacSectionHeading(title: "曲風電台")
                    MacShelf {
                        ForEach(Array(genres.enumerated()), id: \.element.key) { i, g in
                            station(g.key, kind: "曲風", caption: "收藏裡的 \(g.key)", cover: g.value.first(where: \.hasCover)?.coverId, tint: Self.tints[(i + 2) % Self.tints.count]) {
                                Music.shared.play(g.value, shuffled: true, from: "\(g.key) 電台")
                            }
                        }
                    }
                }
                if !slots.isEmpty {
                    MacSectionHeading(title: "心情與時段")
                    MacShelf {
                        ForEach(Array(slots.enumerated()), id: \.element.name) { i, slot in
                            station(slot.name, kind: "時段", caption: "依播放紀錄挑選", cover: slot.tracks.first(where: \.hasCover)?.coverId, tint: Self.tints[(i + 4) % Self.tints.count]) {
                                Music.shared.play(slot.tracks, shuffled: true, from: "\(slot.name) 電台")
                            }
                        }
                    }
                }
            }
            .padding(.bottom, 24)
        }
        .macMusicPage("電台")
        .task {
            await fill(\.artists, empty: cache.artists.isEmpty) { try await Api.musicArtists() }
            await fill(\.tracks, empty: cache.tracks.isEmpty) { try await Api.tracks() }
            await loadSlots()
        }
    }

    private static let tints: [Color] = [.pink, .blue, .orange, .green, .purple, .teal]

    /** What is played at each time of day; a slot needs a handful of songs to be a station. Older servers cannot say. */
    private func loadSlots() async {
        if cache.summary == nil { cache.summary = try? await Api.musicSummary() }
        guard cache.summary?.playSlots == true else { return }
        var found: [(name: String, tracks: [Track])] = []
        for (key, name) in Self.slotNames {
            if let list = try? await Api.tracks(slot: key), list.count >= 5 { found.append((name, list)) }
        }
        slots = found
    }

    private func station(_ name: String, kind: String, caption: String, cover: String?, tint: Color, play: @escaping () -> Void) -> some View {
        Button(action: play) {
            VStack(alignment: .leading, spacing: 0) {
                MacMixArt(kind: kind, name: name, cover: cover, tint: tint, station: true)
                Text(caption).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2).padding(.top, 9)
            }
        }
            .buttonStyle(.plain)
            .accessibilityLabel("\(name)\(kind)")
    }
}

/**
 * A cover with what kind of list it is and its name over it. A mix darkens toward its name under a strip of its
 * colour; a station is washed in its colour from the top corner, its kind above and its name below.
 */
private struct MacMixArt: View {
    let kind: String
    let name: String
    let cover: String?
    let tint: Color
    var station = false
    var body: some View {
        CoverArt(id: cover, radius: 0, maxPixel: 400)
            .overlay {
                if station {
                    LinearGradient(colors: [tint, .clear], startPoint: .topLeading, endPoint: UnitPoint(x: 0.75, y: 0.95)).blendMode(.multiply)
                } else {
                    LinearGradient(stops: [.init(color: .clear, location: 0.45), .init(color: .black.opacity(0.62), location: 1)], startPoint: .top, endPoint: .bottom)
                }
            }
            .overlay(alignment: .top) { if !station { tint.frame(height: 4) } }
            .overlay(alignment: .topLeading) {
                if station { Text(kind).font(.system(size: 11, weight: .bold)).kerning(0.6).padding(.leading, 14).padding(.top, 12) }
            }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 3) {
                    if !station { Text(kind).font(.system(size: 10.5, weight: .semibold)).kerning(0.6).opacity(0.78) }
                    // A name that fits on one line keeps it, smaller if it must, so a long word isn't broken mid-word.
                    ViewThatFits(in: .horizontal) {
                        Text(name).lineLimit(1)
                        Text(name).font(.system(size: 13, weight: station ? .heavy : .bold)).lineLimit(1)
                        Text(name).lineLimit(2)
                    }
                    .font(.system(size: 17, weight: station ? .heavy : .bold))
                }
                .shadow(color: .black.opacity(0.4), radius: 4, y: 1)
                .padding(.horizontal, station ? 14 : 12)
                .padding(.bottom, station ? 12 : 11)
            }
            .foregroundStyle(.white)
            .clipShape(.rect(cornerRadius: 10))
            .shadow(color: .black.opacity(0.3), radius: 12, y: 8)
            .contentShape(.rect)
    }
}

/** Shuffles the same way all day, so 為你製作 stays put until tomorrow. */
nonisolated private struct DailyShuffle: RandomNumberGenerator {
    var state = UInt64(Calendar.current.ordinality(of: .day, in: .era, for: .now) ?? 0)
    mutating func next() -> UInt64 { // SplitMix64
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/** A list made from the library for 為你製作. */
nonisolated private struct MacMix: Identifiable {
    let kind: String
    let name: String
    let subtitle: String
    let tint: Color
    let tracks: [Track]
    var id: String { kind + name }

    /** 每日精選 for the three most played genres, then 重新發現: songs never played. */
    static func make(from library: [Track]) -> [MacMix] {
        var rng = DailyShuffle()
        let byGenre = Dictionary(grouping: library.filter { !$0.genre.trimmingCharacters(in: .whitespaces).isEmpty }) { $0.genre.trimmingCharacters(in: .whitespaces).lowercased() }
        let genres = byGenre.sorted { a, b in
            let pa = a.value.reduce(0) { $0 + ($1.plays ?? 0) }, pb = b.value.reduce(0) { $0 + ($1.plays ?? 0) }
            return pa != pb ? pa > pb : a.value.count > b.value.count
        }
        let tints: [Color] = [.pink, .orange, .teal]
        var mixes: [MacMix] = []
        for (i, g) in genres.prefix(3).enumerated() {
            // Half what is played most in the genre, half what has not been played yet.
            let loved = g.value.filter { ($0.plays ?? 0) > 0 }.sorted { ($0.plays ?? 0) > ($1.plays ?? 0) }.prefix(15)
            let fresh = g.value.filter { ($0.plays ?? 0) == 0 }.shuffled(using: &rng).prefix(30 - loved.count)
            let tracks = Array(loved + fresh).shuffled(using: &rng)
            guard tracks.count >= 5 else { continue }
            mixes.append(MacMix(kind: "每日精選", name: "\(i + 1)", subtitle: artists(tracks), tint: tints[i], tracks: tracks))
        }
        let unplayed = Array(library.filter { ($0.plays ?? 0) == 0 }.shuffled(using: &rng).prefix(30))
        if unplayed.count >= 5 {
            mixes.append(MacMix(kind: "未曾播放", name: "重新發現", subtitle: "\(unplayed.count) 首未曾播放", tint: .green, tracks: unplayed))
        }
        return mixes
    }

    /** The three artists the list has most of: 「A、B、C 和更多」. */
    private static func artists(_ tracks: [Track]) -> String {
        let counts = Dictionary(tracks.map { ($0.artist, 1) }, uniquingKeysWith: +).filter { !$0.key.isEmpty }
        let top = counts.sorted { $0.value > $1.value }.prefix(3).map(\.key)
        return top.joined(separator: "、") + (counts.count > top.count ? " 和更多" : "")
    }
}

/** The genre most of the songs carry, lowercased; nil when none has one. */
private func mainGenre(_ tracks: [Track]) -> String? {
    Dictionary(tracks.map { ($0.genre.trimmingCharacters(in: .whitespaces).lowercased(), 1) }, uniquingKeysWith: +)
        .filter { !$0.key.isEmpty }.max { $0.value < $1.value }?.key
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
        case .lossless: page("高解析度與無損", \.tracks, keep: { isLosslessCodec($0.codec) }) { try await Api.tracks() }
        default: TrackListScreen(kind: kind)
        }
    }

    @State private var format = AudioFormatFilter.all

    private func page(_ title: String, _ list: ReferenceWritableKeyPath<MusicCache, [Track]>, keep: (Track) -> Bool = { _ in true }, _ fetch: @escaping () async throws -> [Track]) -> some View {
        let all = cache[keyPath: list].filter(keep)
        let formats = AudioFormatFilter.allCases.filter { f in
            f == .all || (kind != .lossless || f != .lossless) && all.contains { f.matches(codec: $0.codec, bitDepth: $0.bitDepth, sampleRate: $0.sampleRate) }
        }
        let tracks = format == .all ? all : all.filter { format.matches(codec: $0.codec, bitDepth: $0.bitDepth, sampleRate: $0.sampleRate) }
        let sortable = kind == .all || kind == .lossless
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    MacMusicHeading(title: title, count: tracks.isEmpty ? nil : "\(tracks.count) 首")
                    Spacer()
                    MacFormatMenu(selection: $format, options: formats)
                }
                MacTrackTable(tracks: tracks, number: sortable ? .none : .index, showPlays: tracks.contains { $0.plays != nil }, showAdded: sortable, source: title, sortable: sortable)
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
                if !cache.playlists.isEmpty { MacCoverGrid {
                    Button { name = ""; naming = true } label: {
                        MacCoverCard(title: "新播放清單", subtitle: "") {
                            RoundedRectangle(cornerRadius: 10)
                                .fill(Color.primary.opacity(0.055))
                                .strokeBorder(Color.primary.opacity(0.18), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                                .aspectRatio(1, contentMode: .fit)
                                .overlay { Image(systemName: "plus").font(.system(size: 30, weight: .light)).foregroundStyle(.secondary) }
                        }
                    }
                    .buttonStyle(.plain)
                    ForEach(cache.playlists) { p in
                        NavigationLink(value: Route.playlist(p.id)) {
                            MacCoverCard(title: p.name, subtitle: "\(p.tracks) 首") { MacPlaylistCover(playlist: p) }
                        }
                        .buttonStyle(.plain)
                    }
                } }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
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
                        kind: "播放清單",
                        title: p.name,
                        by: nil,
                        meta: ["\(d.tracks.count) 首歌曲", d.tracks.isEmpty ? "" : totalLength(p.durationMs), updated(p.updatedAt)].filter { !$0.isEmpty }.joined(separator: "・"),
                        tracks: d.tracks
                    ) {
                        MacMosaic(tracks: d.tracks, radius: 12, fallback: d.playlist.coverId)
                    } more: {
                        Menu {
                            Button("重新命名", systemImage: "pencil") { name = p.name; renaming = true }
                            Button("刪除播放清單", systemImage: "trash", role: .destructive) { deleting = true }
                        } label: {
                            Image(systemName: "ellipsis")
                        }
                        .menuStyle(.button)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .accessibilityLabel("更多")
                    }
                    MacTrackTable(tracks: d.tracks, number: .index, showArtist: false, showAdded: true, artistUnder: true, source: p.name, playlistId: id,
                                  changed: { await load() }, move: reorder)
                    let recs = recommendations(d.tracks)
                    if !recs.isEmpty {
                        MacSectionHeading(title: "推薦歌曲")
                        VStack(spacing: 0) {
                            ForEach(recs) { t in
                                HStack(spacing: 10) {
                                    CoverArt(id: t.coverId, radius: 4, maxPixel: 84).frame(width: 32, height: 32)
                                    MacTitleArtist(track: t).frame(maxWidth: .infinity, alignment: .leading)
                                    Text(t.album).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                                    Button("加入") { Task { await attempt { try await Api.addToPlaylist(id, [t.id]); await load() } } }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                }
                                .padding(.horizontal, 8)
                                .frame(height: 44)
                                .contentShape(.rect)
                                .onTapGesture(count: 2) { Music.shared.play([t]) }
                                .macTrackMenu(t)
                            }
                        }
                        .padding(.horizontal, macMargin)
                    }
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

    /** Songs in the library by the list's artists, or in its genres, that it does not have yet; most played first. */
    private func recommendations(_ list: [Track]) -> [Track] {
        guard !list.isEmpty else { return [] }
        let have = Set(list.map(\.id))
        let artists = Set(list.map(\.artistId))
        let genres = Set(list.map { $0.genre.lowercased() }.filter { !$0.isEmpty })
        return MusicCache.shared.tracks
            .filter { !have.contains($0.id) && (artists.contains($0.artistId) || genres.contains($0.genre.lowercased())) }
            .sorted { ($0.plays ?? 0) > ($1.plays ?? 0) }
            .prefix(5).map { $0 }
    }

    /** Moves a song in the playlist at once, then saves the order and reads the playlist back. */
    private func reorder(_ from: Int, _ to: Int) {
        guard let d = detail else { return }
        var tracks = d.tracks
        tracks.move(fromOffsets: [from], toOffset: from < to ? to + 1 : to)
        detail = PlaylistDetail(playlist: d.playlist, tracks: tracks)
        Task { await attempt { try await Api.reorderPlaylist(id, tracks.compactMap(\.itemId)) }; await load() }
    }

    private func load() async {
        if MusicCache.shared.tracks.isEmpty { await fill(\.tracks, empty: true) { try await Api.tracks() } }
        if detail == nil { detail = try? await Api.$storedOnly.withValue(true) { try await Api.playlist(id) } }
        await attempt { detail = try await Api.playlist(id) }
    }

    private func updated(_ iso: String) -> String {
        guard let d = parseDate(iso) else { return "" }
        return "最近更新 " + d.formatted(.dateTime.month().day())
    }
}

// MARK: - Building blocks

/** Four covers from the list, as Music.app draws a playlist; one when it has fewer albums. */
private struct MacMosaic: View {
    let tracks: [Track]
    let radius: CGFloat
    var fallback: String?
    var body: some View {
        var seen = Set<String>()
        let covers = tracks.compactMap(\.coverId).filter { seen.insert($0).inserted }.prefix(4)
        if covers.count == 4 {
            Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow { CoverArt(id: covers[0], radius: 0, maxPixel: 330); CoverArt(id: covers[1], radius: 0, maxPixel: 330) }
                GridRow { CoverArt(id: covers[2], radius: 0, maxPixel: 330); CoverArt(id: covers[3], radius: 0, maxPixel: 330) }
            }
            .clipShape(.rect(cornerRadius: radius))
        } else {
            CoverArt(id: covers.first ?? fallback, radius: radius, maxPixel: 700)
        }
    }
}

/** A playlist's cover in 播放清單: the list only names one cover, so its songs are fetched for the four. */
private struct MacPlaylistCover: View {
    let playlist: Playlist
    @State private var tracks: [Track] = []
    var body: some View {
        MacMosaic(tracks: tracks, radius: 10, fallback: playlist.coverId)
            .task(id: playlist.updatedAt) {
                // Without its songs the card keeps the one cover the list gives, so a failure here costs nothing.
                if let d = try? await Api.playlist(playlist.id) { tracks = d.tracks }
            }
    }
}

/** 喜好項目's red, on its tile and in the sidebar. */
let macLovedGradient = LinearGradient(colors: [Color(red: 1, green: 0.42, blue: 0.51), .musicAccent, Color(red: 0.77, green: 0.07, blue: 0.19)], startPoint: .topLeading, endPoint: .bottomTrailing)

/** The large title Music.app puts at the top of a page, with its count beside it. */
private struct MacMusicHeading: View {
    let title: String
    var count: String?
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title).font(.system(size: 30, weight: .bold))
            if let count { Text(count).font(.system(size: 13)).foregroundStyle(.secondary) }
        }
        .padding(.horizontal, macMargin)
        .padding(.top, 6)
        .padding(.bottom, 18)
    }
}

private struct MacSectionHeading: View {
    let title: String
    var more: (String, Route)?
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.system(size: 19, weight: .bold))
            Spacer()
            if case let (label, route)? = more {
                NavigationLink(label, value: route).buttonStyle(.plain).font(.system(size: 12.5)).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, macMargin)
        .padding(.top, 34)
        .padding(.bottom, 12)
    }
}

/** Covers are laid out five across, on shelves and in grids alike. */
private let macColumns = Array(repeating: GridItem(.flexible(), spacing: 18, alignment: .top), count: 5)

/** One row of covers: the first five of what it is given. */
private struct MacShelf<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        Group(subviews: content) { covers in
            LazyVGrid(columns: macColumns, spacing: 18) { ForEach(covers.prefix(5)) { $0 } }
        }
        .padding(.horizontal, macMargin)
    }
}

private struct MacCoverGrid<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        LazyVGrid(columns: macColumns, spacing: 22) { content }
            .padding(.horizontal, macMargin)
            .padding(.bottom, 24)
    }
}

private struct MacCoverCard<Art: View>: View {
    let title: String
    let subtitle: String
    var playing = false
    var centered = false
    /** Plays what the card opens, from a button on the art while the pointer is over it. */
    var play: (() -> Void)?
    @ViewBuilder let art: Art
    @State private var hover = false
    var body: some View {
        VStack(alignment: centered ? .center : .leading, spacing: 0) {
            art
                .shadow(color: .black.opacity(0.3), radius: 12, y: 8)
                .overlay(alignment: .bottomTrailing) {
                    if hover, let play {
                        Button("播放", systemImage: "play.fill", action: play)
                            .labelStyle(.iconOnly)
                            .buttonStyle(.plain)
                            .font(.system(size: 14))
                            .foregroundStyle(.white)
                            .frame(width: 38, height: 38)
                            .background(Color.musicAccent, in: .circle)
                            .shadow(color: .black.opacity(0.35), radius: 8, y: 6)
                            .padding(10)
                            .transition(.opacity.combined(with: .offset(y: 6)))
                    } else if playing {
                        Image(systemName: "waveform")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 24, height: 24)
                            .background(.black.opacity(0.55), in: .circle)
                            .padding(8)
                            .accessibilityLabel("正在播放")
                    }
                }
                .offset(y: hover ? -3 : 0)
            Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1).padding(.top, 9)
            Text(subtitle).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1).padding(.top, 1)
        }
        .contentShape(.rect)
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hover = h } }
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
            MacCoverCard(title: title, subtitle: subtitle, playing: music.current?.albumId == id, play: { Task { await playAlbum() } }) {
                CoverArt(id: cover, radius: 10, maxPixel: 400)
            }
        }
        .buttonStyle(.plain)
    }

    private func playAlbum() async {
        let cache = MusicCache.shared
        await fill(\.albumDetails[id], empty: cache.albumDetails[id] == nil) { try await Api.musicAlbum(id) }
        if let tracks = cache.albumDetails[id]?.tracks, !tracks.isEmpty { music.play(tracks, from: title) }
    }
}

/** The design's header buttons: 播放 filled red, 隨機播放 and the others tinted, round when only an icon. */
private struct MacHeaderButton: ButtonStyle {
    var filled = false
    var round = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(filled ? Color.white : Color.musicAccent)
            .padding(.horizontal, round ? 0 : filled ? 20 : 18)
            .frame(minWidth: 34, minHeight: 34)
            .background(filled ? AnyShapeStyle(Color.musicAccent) : AnyShapeStyle(Color.primary.opacity(0.09)), in: .capsule)
            .contentShape(.capsule)
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/** Art on the left; title, artist, details, and 播放 / 隨機播放 beside it. */
private struct MacMusicHeader<Art: View, More: View>: View {
    /** 專輯 or 播放清單, over the title. */
    var kind: String?
    let title: String
    let by: (String, Route?)?
    let meta: String
    let tracks: [Track]
    var artSize: CGFloat = 232
    @ViewBuilder let art: Art
    @ViewBuilder var more: More

    var body: some View {
        HStack(alignment: .bottom, spacing: 28) {
            art.frame(width: artSize, height: artSize).shadow(color: .black.opacity(0.45), radius: 20, y: 18)
            VStack(alignment: .leading, spacing: 0) {
                if let kind { Text(kind).font(.system(size: 11.5, weight: .bold)).kerning(0.5).foregroundStyle(.secondary) }
                Text(title).font(.system(size: 34, weight: .bold)).lineLimit(2).padding(.top, 4)
                if case let (name, route)? = by {
                    Group {
                        if let route { NavigationLink(name, value: route).buttonStyle(.plain) } else { Text(name) }
                    }
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(Color.musicAccent)
                    .padding(.top, 2)
                }
                if !meta.isEmpty { Text(meta).font(.system(size: 12.5)).foregroundStyle(.secondary).padding(.top, 6) }
                HStack(spacing: 10) {
                    Button { Music.shared.play(tracks, from: title) } label: { Label("播放", systemImage: "play.fill") }
                        .buttonStyle(MacHeaderButton(filled: true))
                    Button { Music.shared.play(tracks, shuffled: true, from: title) } label: { Label("隨機播放", systemImage: "shuffle") }
                        .buttonStyle(MacHeaderButton())
                    more.buttonStyle(MacHeaderButton(round: true))
                }
                .disabled(tracks.isEmpty)
                .padding(.top, 18)
            }
        }
        .padding(.horizontal, macMargin)
        .padding(.top, 6)
        .padding(.bottom, 26)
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
 * Music.app's song table: a click selects, a double click or Return plays from there, and hovering a row
 * shows its play button, heart and ⋯ menu, which holds the right-click menu's song actions.
 */
private struct MacTrackTable: View {
    enum Number { case none, track, index }
    let tracks: [Track]
    var number: Number = .none
    var showArtist = true
    var showAlbum = true
    var artwork = true
    var showPlays = false
    var showAdded = false
    /** An album's table: a song's artist only under its title, and only when it isn't the album's. */
    var albumArtist: String?
    /** Each song's artist under its title, in place of an 演出者 column, as a playlist's table has. */
    var artistUnder = false
    /** The album, playlist or list the table shows, for the queue's 來自「…」. */
    var source: String?
    /** Set on a playlist's table, for 從播放清單移除. */
    var playlistId: String?
    var changed: () async -> Void = {}
    /** The column titles sort the table, as Music.app's 歌曲 list does. */
    var sortable = false
    /** Set on a playlist's table: a row dragged onto another moves there (from, to). */
    var move: ((Int, Int) -> Void)?
    @State private var music = Music.shared
    @State private var selected: Int?
    @State private var hovered: Int?
    @State private var sort: (key: SortKey, up: Bool)?
    /** [tracks] in the chosen order, kept so hovering a row doesn't sort a whole library again. */
    @State private var sorted: [Track]?

    enum SortKey { case title, artist, album, added, plays, time }

    private var rows: [Track] { sorted ?? tracks }
    /** The table's width: 演出者 and 專輯 take set shares of it and 歌曲 the rest, as the design's columns do. */
    @State private var width: CGFloat = 0
    private var artistWidth: CGFloat { width * (showAlbum ? 0.15 : 0.24) }
    private var albumWidth: CGFloat { width * (showArtist ? 0.21 : 0.28) }
    @State private var adding: Track?
    @FocusState private var focused: Bool

    var body: some View {
        LazyVStack(spacing: 0) {
            row(header: true) {
                if number != .none { Text("#").frame(width: 36, alignment: .trailing) }
                head("歌曲", .title).frame(maxWidth: .infinity, alignment: .leading)
                if showArtist { head("演出者", .artist).frame(width: artistWidth, alignment: .leading) }
                if showAlbum { head("專輯", .album).frame(width: albumWidth, alignment: .leading) }
                if showAdded { head("加入日期", .added, .trailing).frame(width: 70, alignment: .trailing) }
                if showPlays { head("播放次數", .plays, .trailing).frame(width: 52, alignment: .trailing) }
                Color.clear.frame(width: 38)
                head("時間", .time, .trailing).frame(width: 46, alignment: .trailing)
            }
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.bottom, 8)
            .overlay(alignment: .bottom) { Rectangle().fill(.separator).frame(height: 0.5) }
            ForEach(Array(rows.enumerated()), id: \.offset) { i, t in
                if let move, sort == nil {
                    trackRow(t, at: i)
                        .draggable(String(i)) { Text(t.title).padding(8).background(.regularMaterial, in: .rect(cornerRadius: 8)) }
                        .dropDestination(for: String.self) { items, _ in
                            guard let from = items.first.flatMap(Int.init), from != i else { return false }
                            move(from, i)
                            return true
                        }
                } else {
                    trackRow(t, at: i)
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .padding(.horizontal, macMargin)
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(.return) { play(selected) }
        .onKeyPress(.space) {
            guard music.current != nil else { return .ignored }
            music.toggle()
            return .handled
        }
        .onKeyPress(.upArrow) { move(-1) }
        .onKeyPress(.downArrow) { move(1) }
        .sheet(item: $adding) { PlaylistPicker(trackIds: [$0.id]) }
        .onChange(of: tracks) { resort() }
    }

    /** A column title; on a sortable table, a click sorts by it, a second click reverses. */
    @ViewBuilder private func head(_ title: String, _ key: SortKey, _ align: Alignment = .leading) -> some View {
        if sortable {
            Button {
                sort = sort?.key == key ? (key, !sort!.up) : (key, key != .added && key != .plays)
                selected = nil
                resort()
            } label: {
                HStack(spacing: 3) {
                    Text(title)
                    if sort?.key == key { Image(systemName: sort!.up ? "chevron.up" : "chevron.down").font(.system(size: 8, weight: .bold)) }
                }
                .frame(maxWidth: .infinity, alignment: align)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .foregroundStyle(sort?.key == key ? .primary : .secondary)
        } else {
            Text(title)
        }
    }

    private func resort() {
        guard let sort else { sorted = nil; return }
        let by: (Track, Track) -> Bool = switch sort.key {
        case .title: { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .artist: { $0.artist.localizedStandardCompare($1.artist) == .orderedAscending }
        case .album: { $0.album.localizedStandardCompare($1.album) == .orderedAscending }
        case .added: { $0.addedAt < $1.addedAt }
        case .plays: { ($0.plays ?? 0) < ($1.plays ?? 0) }
        case .time: { $0.durationMs < $1.durationMs }
        }
        sorted = sort.up ? tracks.sorted(by: by) : tracks.sorted { by($1, $0) }
    }

    private func trackRow(_ t: Track, at i: Int) -> some View {
        let now = music.current?.id == t.id
        let hover = hovered == i
        let fav = music.favs.contains(t.id)
        let dim: Color = now ? .musicAccent : .secondary
        return row(header: false) {
            if number != .none {
                Group {
                    if hover {
                        playButton(i, now: now)
                        .foregroundStyle(now ? Color.musicAccent : .primary)
                    } else if now {
                        Image(systemName: music.playing ? "waveform" : "speaker.fill").foregroundStyle(Color.musicAccent).accessibilityLabel("正在播放")
                    } else {
                        Text("\(number == .track ? t.track : i + 1)").foregroundStyle(.secondary)
                    }
                }
                .frame(width: 36, alignment: .trailing)
            }
            HStack(spacing: 10) {
                if artwork {
                    CoverArt(id: t.coverId, radius: 5, maxPixel: 102)
                        .frame(width: 34, height: 34)
                        .overlay {
                            // Without a number column, the cover is where the row's play button goes.
                            if hover && number == .none {
                                playButton(i, now: now)
                                .font(.system(size: 11))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(.black.opacity(0.45), in: .rect(cornerRadius: 5))
                            }
                        }
                }
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(t.title).lineLimit(1).fontWeight(now ? .semibold : .regular)
                        if t.bitDepth >= 24 || t.sampleRate > 48000 {
                            Text(t.sampleRate % 1000 == 0 ? "\(t.bitDepth)/\(t.sampleRate / 1000)" : "\(t.bitDepth)/\(Double(t.sampleRate) / 1000, format: .number.precision(.fractionLength(1)))")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(.quaternary.opacity(0.7), in: .rect(cornerRadius: 4))
                                .help("高解析度")
                        }
                    }
                    if !t.artist.isEmpty, artistUnder || albumArtist.map({ t.artist != $0 }) == true {
                        Text(t.artist).font(.system(size: 11.5)).foregroundStyle(dim).lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(now ? Color.musicAccent : .primary)
            if showArtist { Text(t.artist).lineLimit(1).foregroundStyle(dim).frame(width: artistWidth, alignment: .leading) }
            if showAlbum { Text(t.album).lineLimit(1).foregroundStyle(dim).frame(width: albumWidth, alignment: .leading) }
            if showAdded { Text(addedDay(t.addedAt)).monospacedDigit().foregroundStyle(dim).frame(width: 70, alignment: .trailing) }
            if showPlays { Text("\(t.plays ?? 0)").monospacedDigit().foregroundStyle(dim).frame(width: 52, alignment: .trailing) }
            HStack(spacing: 4) {
                // A loved song keeps its heart; the others show one, and ⋯, under the pointer.
                if fav || hover {
                    Button(fav ? "取消喜好項目" : "加入喜好項目", systemImage: fav ? "heart.fill" : "heart") { Task { await music.toggleFav(t.id) } }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .foregroundStyle(fav ? Color.musicAccent : .secondary)
                        .frame(width: 18)
                } else {
                    Color.clear.frame(width: 18)
                }
                if hover || selected == i {
                    Menu {
                        MacTrackActions(track: t, playlistId: playlistId, changed: changed) { adding = t }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .foregroundStyle(Color.musicAccent)
                    .frame(width: 18)
                    .accessibilityLabel("更多")
                } else {
                    Color.clear.frame(width: 18)
                }
            }
            .font(.system(size: 12, weight: .semibold))
            Text(fmtDuration(t.durationMs)).monospacedDigit().foregroundStyle(dim).frame(width: 46, alignment: .trailing)
        }
        .font(.system(size: 13))
        .background(selected == i ? Color.primary.opacity(0.13) : hover ? Color.primary.opacity(0.09) : i % 2 == 1 ? Color.primary.opacity(0.025) : .clear, in: .rect(cornerRadius: 8))
        .contentShape(.rect)
        .onHover { hovered = $0 ? i : (hovered == i ? nil : hovered) }
        .onTapGesture(count: 2) { music.play(rows, at: i, from: source) }
        .simultaneousGesture(TapGesture().onEnded { selected = i; focused = true }) // for Return, space and the arrows
        .macTrackMenu(t, playlistId: playlistId, changed: changed)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { music.play(rows, at: i, from: source) }
    }

    /** The row's play button, or pause on the playing song's row. */
    private func playButton(_ i: Int, now: Bool) -> some View {
        let pause = now && music.playing
        return Button(pause ? "暫停" : "播放", systemImage: pause ? "pause.fill" : "play.fill") {
            if now { music.toggle() } else { music.play(rows, at: i, from: source) }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
    }

    private func play(_ i: Int?) -> KeyPress.Result {
        guard let i else { return .ignored }
        music.play(rows, at: i, from: source)
        return .handled
    }

    private func move(_ by: Int) -> KeyPress.Result {
        guard !rows.isEmpty else { return .ignored }
        selected = min(max((selected ?? (by > 0 ? -1 : rows.count)) + by, 0), rows.count - 1)
        return .handled
    }

    /** 11月28日 this year, 2024/11/28 before it. */
    private func addedDay(_ iso: String) -> String {
        guard let d = parseDate(iso) else { return "" }
        return Calendar.current.isDate(d, equalTo: .now, toGranularity: .year)
            ? d.formatted(.dateTime.month().day())
            : d.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits))
    }

    private func row<C: View>(header: Bool, @ViewBuilder _ cells: () -> C) -> some View {
        HStack(spacing: 10) { cells() }
            .padding(.horizontal, 10)
            .frame(minHeight: header ? 0 : 46)
    }
}

/** A song's actions, for its right-click menu and its row's ⋯ button. */
private struct MacTrackActions: View {
    let track: Track
    var playlistId: String?
    /** Set on a queue row, for 從待播清單移除. */
    var upNext: Int?
    var changed: () async -> Void = {}
    let addToPlaylist: () -> Void
    @State private var music = Music.shared

    var body: some View {
        let fav = music.favs.contains(track.id)
        Button(fav ? "取消喜好項目" : "加入喜好項目", systemImage: fav ? "heart.slash" : "heart") {
            Task { await music.toggleFav(track.id) }
        }
        Button("插播下一首", systemImage: "text.line.first.and.arrowtriangle.forward") { music.playNext(track) }
        Button("加入播放清單", systemImage: "text.badge.plus", action: addToPlaylist)
        Button("下載", systemImage: "arrow.down.circle") { download() }
        Divider()
        Button("前往專輯", systemImage: "square.stack") { RootNav.current?.open(.musicAlbum(track.albumId)) }
            .disabled(track.albumId.isEmpty)
        Button("前往演出者", systemImage: "music.mic") { RootNav.current?.open(.musicArtist(track.artistId)) }
            .disabled(track.artistId.isEmpty)
        if let upNext {
            Divider()
            Button("從待播清單移除", systemImage: "minus.circle") { music.removeUpNext([upNext]) }
        }
        if let playlistId, let item = track.itemId {
            Divider()
            Button("從播放清單移除", systemImage: "minus.circle", role: .destructive) {
                Task { await attempt { try await Api.removeFromPlaylist(playlistId, item); await changed() } }
            }
        }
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

private struct MacTrackMenu: ViewModifier {
    let track: Track
    var playlistId: String?
    var upNext: Int?
    var changed: () async -> Void = {}
    @State private var adding = false

    func body(content: Content) -> some View {
        content
            .contextMenu { MacTrackActions(track: track, playlistId: playlistId, upNext: upNext, changed: changed) { adding = true } }
            .sheet(isPresented: $adding) { PlaylistPicker(trackIds: [track.id]) }
    }
}

private extension View {
    func macTrackMenu(_ t: Track, playlistId: String? = nil, upNext: Int? = nil, changed: @escaping () async -> Void = {}) -> some View {
        modifier(MacTrackMenu(track: t, playlistId: playlistId, upNext: upNext, changed: changed))
    }

    /** The page's name for the window and the back menu, kept out of the toolbar the player fills; and the toolbar's search. */
    func macMusicPage(_ title: String) -> some View {
        modifier(MacMusicSearch())
            .tint(.musicAccent)
            .navigationTitle(title)
            .toolbar(removing: .title)
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
            .softTopEdge()
    }
}

/** Which libraries the music pages list, as on the phone's music page. */
struct MacSourceMenu: View {
    @State private var scope = LibScope.music
    private var name: String {
        if scope.isAll { return "全部儲存空間" }
        let on = scope.offered.filter { scope.isOn($0.id) }
        return on.count == 1 ? on[0].name : "\(on.count) 個儲存空間"
    }
    var body: some View {
        if !scope.offered.isEmpty {
            Menu { LibScopeSection(scope: scope, unit: "首") } label: {
                HStack(spacing: 3) {
                    Image(systemName: "externaldrive")
                    Text(name).lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down").imageScale(.small)
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(scope.isAll ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.musicAccent))
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("音樂來源")
        }
    }
}

/** Every list the music pages show, fetched again: after the music source changes. */
func reloadMacMusic() async {
    let cache = MusicCache.shared
    cache.albumDetails = [:]
    cache.artistDetails = [:]
    if let s = try? await Api.musicSummary() {
        cache.summary = s
        LibScope.music.adopt(s)
    }
    await fill(\.albums, empty: false) { try await Api.musicAlbums() }
    await fill(\.artists, empty: false) { try await Api.musicArtists() }
    await fill(\.tracks, empty: false) { try await Api.tracks() }
    await fill(\.recentPlays, empty: false) { try await Api.tracks(played: "recent") }
    await fill(\.topPlays, empty: false) { try await Api.tracks(played: "top") }
}

/** The toolbar's search field: while it holds text, matching artists, albums and songs cover the page. */
private struct MacMusicSearch: ViewModifier {
    @State private var importing = false
    @State private var query = ""
    @State private var songs: [Track] = []
    @State private var cache = MusicCache.shared

    func body(content: Content) -> some View {
        let q = query.trimmingCharacters(in: .whitespaces)
        content
            .overlay {
                if !q.isEmpty { results(q.lowercased()).background(.background) }
            }
            // In the page's own toolbar, so 正在播放 beside it keeps its top for itself.
            .searchable(text: $query, placement: .toolbarPrincipal, prompt: "搜尋歌曲、專輯、演出者")
            .reloadable {
                // Look again for files added on the NAS first, as the phone's pull does; it skips libraries scanned a minute ago.
                try? await Api.rescan(libs: LibScope.music.libs)
                await reloadMacMusic()
            }
            .toolbar {
                if cache.summary?.uploadLib != nil {
                    ToolbarItem { Button("上傳音樂", systemImage: "square.and.arrow.up") { importing = true }.help("上傳音樂") }
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: musicUploadTypes, allowsMultipleSelection: true) { r in
                if case .success(let urls) = r { Task { await uploadMusicFiles(urls) { await reloadMacMusic() } } }
            }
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
                if let best = songs.first {
                    MacSectionHeading(title: "最佳結果")
                    HStack(spacing: 18) {
                        CoverArt(id: best.coverId, radius: 8, maxPixel: 300).frame(width: 96, height: 96)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(best.title).font(.system(size: 22, weight: .bold)).lineLimit(2)
                            Text("歌曲・\(best.artist)").font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        Button { Music.shared.play(songs, at: 0) } label: {
                            Image(systemName: "play.fill").font(.system(size: 16)).foregroundStyle(.white).frame(width: 44, height: 44).background(Color.musicAccent, in: .circle)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("播放")
                    }
                    .padding(16)
                    .frame(maxWidth: 520, alignment: .leading)
                    .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 12))
                    .macTrackMenu(best)
                    .padding(.horizontal, macMargin)
                }
                if !artists.isEmpty {
                    MacSectionHeading(title: "演出者")
                    MacShelf {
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
                    MacShelf {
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

/**
 * The player floating over the page, as Music.app's does: transport, the now-playing display, then
 * lyrics, queue, output and volume. The cover opens 正在播放 beside the page, the title the signal path.
 */
struct MacPlayerCapsule: View {
    @Binding var pane: MacPlayerPane.Kind?
    @State private var music = Music.shared
    @State private var signal = false
    @State private var volume = false

    var body: some View {
        if let t = music.current {
            HStack(spacing: 2) {
                control("隨機播放", "shuffle", on: music.shuffle) { music.setShuffle(!music.shuffle) }
                control("上一首", "backward.fill") { music.previous() }
                control(music.playing ? "暫停" : "播放", music.playing ? "pause.fill" : "play.fill", size: 17) { music.toggle() }
                control("下一首", "forward.fill") { music.next() }
                control("重複播放", music.repeatMode == .one ? "repeat.1" : "repeat", on: music.repeatMode != .off) { music.cycleRepeat() }
                Spacer(minLength: 0)
                display(t).padding(.horizontal, 6)
                Spacer(minLength: 0)
                Divider().frame(height: 22).padding(.horizontal, 4)
                toggle(.lyrics, "歌詞", "quote.bubble")
                toggle(.queue, "待播清單", "list.bullet")
                control("訊號路徑與音質", "slider.horizontal.3", on: music.playbackRate != 1 || music.hasActiveSleepTimer || music.hasActiveABLoop) { signal.toggle() }
                    .popover(isPresented: $signal, arrowEdge: .top) { MacSignalPath(track: t) }
                MacRoutePicker().frame(width: 30, height: 30).help("輸出裝置")
                control("音量", music.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill") { volume.toggle() }
                    .popover(isPresented: $volume, arrowEdge: .top) {
                        Slider(value: $music.volume, in: 0...1).frame(width: 160).padding(14).accessibilityLabel("音量")
                    }
            }
            .padding(.horizontal, 8)
            .frame(height: 54)
            .modifier(CapsuleGlass())
        }
    }

    private func display(_ t: Track) -> some View {
        HStack(spacing: 10) {
            Button { pane = pane == .nowPlaying ? nil : .nowPlaying } label: {
                CoverArt(id: t.coverId, radius: 6, maxPixel: 102).frame(width: 34, height: 34)
            }
            .buttonStyle(.plain)
            .help("正在播放")
            .accessibilityLabel("正在播放")
            Button { signal.toggle() } label: {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(t.title).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                        if music.favs.contains(t.id) {
                            Image(systemName: "heart.fill").font(.system(size: 9)).foregroundStyle(Color.musicAccent)
                        }
                    }
                    Text(t.album.isEmpty ? t.artist : "\(t.artist) — \(t.album)").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 5)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("訊號路徑與音質")
        }
        // Gives up width before the controls do, so the capsule fits beside the side column.
        .frame(minWidth: 140, idealWidth: 280, maxWidth: 280, minHeight: 42, maxHeight: 42)
        .overlay(alignment: .bottom) { progress.padding(.leading, 44).padding(.trailing, 4) }
    }

    private func control(_ title: String, _ icon: String, size: CGFloat = 13, on: Bool? = nil, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: size, weight: .medium)).frame(width: 32, height: 32).contentShape(.circle)
        }
        .buttonStyle(.plain)
        .foregroundStyle(on == nil ? AnyShapeStyle(.primary) : on! ? AnyShapeStyle(Color.musicAccent) : AnyShapeStyle(.tertiary))
        .help(title)
        .accessibilityLabel(title)
    }

    private func toggle(_ k: MacPlayerPane.Kind, _ title: String, _ icon: String) -> some View {
        control(title, icon, on: pane == k) { pane = pane == k ? nil : k }
    }

    /** A thin line that seeks where it is clicked or dragged. */
    private var progress: some View {
        GeometryReader { g in
            let f = music.duration > 0 ? min(max(music.elapsed / music.duration, 0), 1) : 0
            Capsule().fill(.quaternary)
                .overlay(alignment: .leading) { Capsule().fill(.secondary).frame(width: g.size.width * f) }
                .frame(height: 3)
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 0).onEnded { v in
                    music.seek(to: min(max(v.location.x / g.size.width, 0), 1) * music.duration)
                })
        }
        .frame(height: 8)
        .accessibilityElement()
        .accessibilityLabel("播放進度")
        .accessibilityValue("\(fmtDuration(Int64(music.elapsed * 1000))) / \(fmtDuration(Int64(music.duration * 1000)))")
    }
}

/** Liquid Glass where the system has it, a material capsule before. */
private struct CapsuleGlass: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: .capsule).shadow(color: .black.opacity(0.25), radius: 18, y: 8)
        } else {
            content.background(.regularMaterial, in: .capsule).overlay(Capsule().strokeBorder(.separator)).shadow(color: .black.opacity(0.25), radius: 18, y: 8)
        }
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
                Toggle(isOn: $music.gapless) {
                    Text("無縫播放（Gapless）")
                    Text("預先載入下一首歌曲，讓現場錄音與古典樂章無間隙銜接。")
                }
                Toggle("對齊外接 DAC 取樣率", isOn: $music.sampleRateMatching)
                Picker("播放速度", selection: $music.playbackRate) {
                    Text("0.75x").tag(Float(0.75))
                    Text("1.0x").tag(Float(1.0))
                    Text("1.25x").tag(Float(1.25))
                    Text("1.5x").tag(Float(1.5))
                }
                LabeledContent("睡眠定時器") {
                    Menu(sleepState) {
                        Button("播完這首停止") { music.setSleepAfterCurrentTrack() }
                        Button("15 分鐘") { music.setSleepTimer(minutes: 15) }
                        Button("30 分鐘") { music.setSleepTimer(minutes: 30) }
                        Button("60 分鐘") { music.setSleepTimer(minutes: 60) }
                        if music.hasActiveSleepTimer {
                            Divider()
                            Button("關閉定時器") { music.clearSleepTimer() }
                        }
                    }
                    .fixedSize()
                }
            }
            Section {
                LabeledContent("A-B 段落循環") {
                    if let a = music.abStart {
                        Text(music.abEnd.map { "\(clock(a)) → \(clock($0))" } ?? "起點 \(clock(a))").monospacedDigit()
                    }
                }
                HStack {
                    Button(music.abStart == nil ? "設定起點 A" : "重設 A") { music.setLoopA() }
                    Button(music.abEnd == nil ? "設定終點 B" : "重設 B") { music.setLoopB() }.disabled(music.abStart == nil)
                    if music.hasActiveABLoop { Button("取消 A-B 循環") { music.clearLoop() } }
                }
                HStack {
                    Button("-5 秒", systemImage: "gobackward.5") { music.nudge(by: -5) }
                    Button("+5 秒", systemImage: "goforward.5") { music.nudge(by: 5) }
                }
            }
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .top, spacing: 0) {
            Text("訊號路徑與音質").font(.system(size: 15, weight: .bold)).frame(maxWidth: .infinity, alignment: .leading).padding([.horizontal, .top], 20)
        }
        .frame(width: 340)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var sleepState: String {
        if music.sleepAfterTrack { return "播完這首停止" }
        if music.sleepEndDate != nil { return "剩餘 \(fmtDuration(Int64(music.sleepRemaining) * 1000))" }
        return "關閉"
    }

    private func clock(_ s: Double) -> String { fmtDuration(Int64(s * 1000)) }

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

/** 正在播放, the lyrics, or what plays next, in the column beside the page. */
struct MacPlayerPane: View {
    enum Kind { case nowPlaying, lyrics, queue }
    @Binding var kind: Kind?
    @State private var music = Music.shared
    @AppStorage("japaneseLyricReading") private var reading = ""
    @AppStorage("showJapaneseLyricKatakana") private var hadKatakana = false

    var body: some View {
        switch kind {
        case .nowPlaying: nowPlaying
        case .lyrics:
            lyrics
                .task(id: music.lyricRevision) { await music.loadLyricVersions() }
                .background { coverBackdrop }
                .environment(\.colorScheme, .dark)
        case .queue, nil: queue
        }
    }

    /** The cover, blurred and darkened, as the room the lyrics sit in. */
    private var coverBackdrop: some View {
        Color.black
            .overlay {
                CoverArt(id: music.current?.coverId, radius: 0, maxPixel: 120)
                    .aspectRatio(1, contentMode: .fill)
                    .scaleEffect(1.6)
                    .blur(radius: 60)
                    .saturation(1.3)
                    .opacity(0.5)
            }
            // Pale covers would otherwise wash out the white lyrics.
            .overlay(Color.black.opacity(0.45))
            .clipped()
            .ignoresSafeArea()
    }

    private var expand: some View {
        Button("全螢幕", systemImage: "arrow.up.left.and.arrow.down.right") { music.showNowPlaying = true }
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("全螢幕")
    }

    @ViewBuilder private var nowPlaying: some View {
        if let t = music.current {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text(music.source ?? "正在播放").font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        Spacer()
                        Button("關閉", systemImage: "xmark") { kind = nil }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                    }
                    .frame(height: 26)
                    .padding(.bottom, 14)
                    CoverArt(id: t.coverId, radius: 12, maxPixel: 900)
                        .aspectRatio(1, contentMode: .fit)
                        .shadow(color: .black.opacity(0.35), radius: 16, y: 10)
                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(t.title).font(.system(size: 20, weight: .bold)).lineLimit(2)
                            Text(t.artist).font(.system(size: 14)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        let fav = music.favs.contains(t.id)
                        Button(fav ? "取消喜好項目" : "加入喜好項目", systemImage: fav ? "heart.fill" : "heart") { Task { await music.toggleFav(t.id) } }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.plain)
                            .font(.system(size: 20))
                            .foregroundStyle(fav ? Color.musicAccent : .secondary)
                    }
                    .padding(.top, 16)
                    if !detailedAudioSpec(t).isEmpty {
                        Text(detailedAudioSpec(t))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 6))
                            .padding(.top, 12)
                    }
                    lyricPreview.padding(.top, 14)
                    artistCard(t).padding(.top, 14)
                }
                .padding(18)
            }
            .task(id: music.lyricRevision) { await music.loadLyricVersions() }
            .task(id: t.artistId) {
                await fill(\.artistDetails[t.artistId], empty: MusicCache.shared.artistDetails[t.artistId] == nil) { try await Api.musicArtist(t.artistId) }
            }
        }
    }

    private func card<C: View>(_ title: String, _ link: String, to k: Kind, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title).font(.system(size: 13, weight: .bold))
                Spacer()
                Button(link) { kind = k }.buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.055), in: .rect(cornerRadius: 12))
    }

    @ViewBuilder private var lyricPreview: some View {
        if let l = music.lyrics, !l.lines.isEmpty {
            let cur = l.current(at: music.elapsed)
            let i = l.lines.firstIndex { $0.id == cur } ?? 0
            card("歌詞", "顯示全部", to: .lyrics) {
                let from = max(0, min(i - 1, l.lines.count - 6))
                ForEach(l.lines[from..<min(l.lines.count, from + 6)]) { line in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(line.text.isEmpty ? "♪" : line.text).font(.system(size: 16, weight: .bold))
                        if let tr = line.translation, !tr.isEmpty { Text(tr).font(.system(size: 11.5)) }
                    }
                    .foregroundStyle(line.id == cur ? .primary : .tertiary)
                }
            }
        }
    }

    /** 關於演出者: the playing song's artist, with the way to their page. */
    @ViewBuilder private func artistCard(_ t: Track) -> some View {
        if let a = MusicCache.shared.artistDetails[t.artistId]?.artist {
            VStack(alignment: .leading, spacing: 0) {
                Color.clear
                    .frame(height: 150)
                    .overlay { CoverArt(id: a.coverId, radius: 0, maxPixel: 700).aspectRatio(contentMode: .fill) }
                    .clipped()
                    .overlay(alignment: .topLeading) {
                        Text("關於演出者").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.5), radius: 3).padding(.leading, 14).padding(.top, 12)
                    }
                VStack(alignment: .leading, spacing: 3) {
                    Text(a.name).font(.system(size: 15, weight: .bold)).lineLimit(1)
                    Text("\(a.tracks) 首歌曲・\(a.albums) 張專輯").font(.system(size: 12)).foregroundStyle(.secondary)
                    Button("前往演出者") { RootNav.current?.open(.musicArtist(a.id)) }
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 14)
                        .frame(height: 28)
                        .background(Color.primary.opacity(0.09), in: .capsule)
                        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
                        .padding(.top, 7)
                }
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 14)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.055))
            .clipShape(.rect(cornerRadius: 12))
        }
    }

    @ViewBuilder private var lyrics: some View {
        if let l = music.lyrics, !l.lines.isEmpty {
            let cur = l.current(at: music.elapsed)
            let curIndex = l.lines.firstIndex { $0.id == cur } ?? 0
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        if l.synced && cur == nil { InterludeIndicator(running: music.playing) }
                        ForEach(Array(l.lines.enumerated()), id: \.element.id) { i, line in
                            let on = !l.synced || line.id == cur
                            // Lines further below blur more, as Music.app's do.
                            let ahead = l.synced ? max(0, i - curIndex - 2) : 0
                            let style = JapaneseLyricReading(rawValue: reading) ?? (hadKatakana ? .katakana : .off)
                            let ruby = style != .off && line.ruby.map(\.text).joined() == line.text ? line.ruby : []
                            VStack(alignment: .leading, spacing: 2) {
                                if ruby.isEmpty, style != .off, let kana = line.katakana, !kana.isEmpty {
                                    Text(style.text(kana)).font(.system(size: 11, weight: .semibold))
                                }
                                if l.synced, line.id == cur, line.text.isEmpty {
                                    InterludeIndicator(running: music.playing)
                                } else {
                                    macRubyLine(line, ruby, style)
                                        .font(.system(size: 22, weight: .heavy))
                                        .modifier(RubyLayout(on: !ruby.isEmpty, kanaSize: 10, opacity: 1, color: on ? .white : .white.opacity(0.4)))
                                }
                                if let tr = line.translation, !tr.isEmpty { Text(tr).font(.system(size: 13, weight: .semibold)).opacity(on ? 0.62 : 0.28) }
                            }
                            .foregroundStyle(on ? Color.white : Color.white.opacity(0.4))
                            .blur(radius: min(Double(ahead) * 0.7, 2.8))
                            .animation(.easeOut(duration: 0.35), value: cur)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(.rect)
                            .onTapGesture { if let time = line.time { music.seek(to: time) } }
                            .id(line.id)
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.top, 20)
                    .padding(.bottom, 120)
                }
                .scrollIndicators(.hidden)
                .overlay(alignment: .topTrailing) {
                    HStack(spacing: 12) {
                        MacLyricSourceMenu { Image(systemName: "text.quote").foregroundStyle(.secondary) }
                        expand
                    }
                    .padding(12)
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

    private var queue: some View {
        let next = Array(music.upNext)
        let hand = min(music.handQueued, next.count)
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let t = music.current {
                    queueHeading("正在播放")
                    queueRow(t).padding(.bottom, 14)
                }
                // Songs added with 插播下一首 come first, apart from the rest of what was playing.
                if hand > 0 {
                    queueHeading("接下來播放") { music.removeUpNext(IndexSet(0..<hand)) }
                    queueRows(next, 0..<hand).padding(.bottom, 14)
                }
                if next.count > hand {
                    if let source = music.source {
                        queueHeading("來自「\(source)」")
                    } else {
                        queueHeading(hand > 0 ? "之後播放" : "接下來播放", clear: hand > 0 ? nil : { music.removeUpNext(IndexSet(next.indices)) })
                    }
                    queueRows(next, hand..<next.count).padding(.bottom, 14)
                }
                Toggle("自動播放", isOn: $music.autoPlay)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.system(size: 13, weight: .semibold))
            }
            .padding(16)
        }
    }

    private func queueHeading(_ title: String, clear: (() -> Void)? = nil) -> some View {
        HStack {
            Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            Spacer()
            if let clear { Button("清除", action: clear).buttonStyle(.link).font(.system(size: 12)) }
        }
        .padding(.bottom, 6)
    }

    private func queueRows(_ next: [Track], _ range: Range<Int>) -> some View {
        ForEach(range, id: \.self) { i in
            Button { music.jump(toUpNext: i) } label: { queueRow(next[i]) }
                .buttonStyle(.plain)
                .macTrackMenu(next[i], upNext: i)
                // Dragged by position: the queue is reordered by index, and a song may be in it twice.
                .draggable(String(i)) { queueRow(next[i]).frame(width: 260).background(.regularMaterial, in: .rect(cornerRadius: 8)) }
                .dropDestination(for: String.self) { items, _ in
                    guard let from = items.first.flatMap(Int.init), from != i else { return false }
                    music.moveUpNext([from], to: from < i ? i + 1 : i)
                    return true
                }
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
/** The line with each kanji run marked with its reading, which RubyLayout draws above it. */
private func macRubyLine(_ line: Lyrics.Line, _ ruby: [Lyrics.Ruby], _ style: JapaneseLyricReading) -> Text {
    guard !ruby.isEmpty else { return Text(line.text.isEmpty ? "♪" : line.text) }
    return ruby.enumerated().reduce(Text("")) { text, piece in
        let (i, p) = piece
        return text + (p.kana.map { Text(p.text).customAttribute(RubyMark(id: i, kana: style.text($0))) } ?? Text(p.text))
    }
}

/** 歌詞來源: which of the song's lyric versions shows, when the NAS found several. */
private struct MacLyricSourceMenu<L: View>: View {
    @ViewBuilder let label: () -> L
    @State private var music = Music.shared

    var body: some View {
        if music.lyricVersions.count > 1 {
            Menu {
                Picker("歌詞來源", selection: $music.selectedLyrics) {
                    // Each version carried into its row: re-read by index, a stale row crashes once the next song empties the list.
                    ForEach(Array(music.lyricVersions.enumerated()), id: \.offset) { i, v in Text(v.sourceName ?? "歌詞版本 \(i + 1)").tag(i) }
                }
                .pickerStyle(.inline)
            } label: {
                label()
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("歌詞來源")
            .accessibilityLabel("歌詞來源")
        }
    }
}

// MARK: - Full-screen lyrics

/**
 * 全螢幕歌詞 as a bilingual lyric booklet: the cover comes in from the left edge and fades into its own colour,
 * and the lyrics read down the right, each line with its reading above and its translation under it.
 * A click on a line plays from there; the song and its controls sit along the bottom edge.
 */
struct MacLyricsStage: View {
    @State private var music = Music.shared
    @AppStorage("japaneseLyricReading") private var reading = ""
    @AppStorage("showJapaneseLyricKatakana") private var hadKatakana = false
    @AppStorage("macLyricsTranslation") private var translate = true
    @State private var tint = Color(white: 0.12)

    private var style: JapaneseLyricReading { JapaneseLyricReading(rawValue: reading) ?? (hadKatakana ? .katakana : .off) }

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .topLeading) {
                tint.overlay(Color.black.opacity(0.35))
                if let t = music.current {
                    Color.clear
                        .frame(width: g.size.width * 0.5, height: g.size.height)
                        .overlay { CoverArt(id: t.coverId, radius: 0, maxPixel: 1400).aspectRatio(1, contentMode: .fill) }
                        .clipped()
                        .mask { LinearGradient(stops: [.init(color: .black, location: 0.35), .init(color: .black.opacity(0.6), location: 0.65), .init(color: .black.opacity(0.18), location: 0.85), .init(color: .clear, location: 1)], startPoint: .leading, endPoint: .trailing) }
                }
                lyrics
                    .padding(.leading, g.size.width * 0.44)
                    .padding(.trailing, 56)
                    .padding(.bottom, 70)
            }
        }
        .overlay(alignment: .topTrailing) { topBar.padding(.top, 14).padding(.trailing, 18) }
        .overlay(alignment: .bottom) { controls }
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
        .task(id: music.current?.coverId) { tint = await MusicCache.shared.ambientColor(for: music.current?.coverId) }
        .task(id: music.lyricRevision) { await music.loadLyricVersions() }
        .onChange(of: music.current == nil) { if music.current == nil { music.showNowPlaying = false } }
    }

    @ViewBuilder private var lyrics: some View {
        if let l = music.lyrics, !l.lines.isEmpty {
            let cur = l.current(at: music.elapsed)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 28) {
                        if l.synced && cur == nil { InterludeIndicator(running: music.playing).scaleEffect(1.4, anchor: .leading) }
                        ForEach(l.lines) { line in
                            if l.synced, line.id == cur, line.text.isEmpty {
                                InterludeIndicator(running: music.playing).scaleEffect(1.4, anchor: .leading).id(line.id)
                            } else {
                                lyricLine(line, on: !l.synced || line.id == cur)
                            }
                        }
                    }
                    .padding(.vertical, 320) // room for the first and last lines to reach the reading height
                    .animation(.spring(response: 0.45, dampingFraction: 0.86), value: cur)
                }
                .scrollIndicators(.hidden)
                .mask(LinearGradient(stops: [.init(color: .clear, location: 0.02), .init(color: .black, location: 0.2), .init(color: .black, location: 0.82), .init(color: .clear, location: 0.98)], startPoint: .top, endPoint: .bottom))
                .onChange(of: cur) { withAnimation(.spring(response: 0.55, dampingFraction: 0.9)) { proxy.scrollTo(cur, anchor: UnitPoint(x: 0, y: 0.4)) } }
                .onAppear { proxy.scrollTo(cur, anchor: UnitPoint(x: 0, y: 0.4)) }
            }
        } else {
            Text(music.lyrics == nil ? "正在載入歌詞…" : "沒有歌詞")
                .font(.system(size: 24, weight: .bold))
                .foregroundStyle(.white.opacity(0.45))
                .frame(maxHeight: .infinity)
        }
    }

    private func lyricLine(_ line: Lyrics.Line, on: Bool) -> some View {
        let ruby = style != .off && line.ruby.map(\.text).joined() == line.text ? line.ruby : []
        let color = Color.white.opacity(on ? 1 : 0.34)
        return VStack(alignment: .leading, spacing: 6) {
            if ruby.isEmpty, style != .off, let kana = line.katakana, !kana.isEmpty {
                Text(style.text(kana)).font(.system(size: on ? 15 : 12, weight: .semibold)).opacity(0.75)
            }
            macRubyLine(line, ruby, style)
                .font(.system(size: on ? 40 : 28, weight: .heavy))
                .modifier(RubyLayout(on: !ruby.isEmpty, kanaSize: on ? 15 : 11, opacity: 0.75, color: color))
            if translate, let tr = line.translation, !tr.isEmpty {
                Text(tr).font(.system(size: on ? 19 : 15, weight: .semibold)).opacity(on ? 0.72 : 0.8)
            }
        }
        .foregroundStyle(color)
        .frame(maxWidth: 760, alignment: .leading)
        .contentShape(.rect)
        .onTapGesture { if let t = line.time { music.seek(to: t) } }
        .id(line.id)
    }

    private var topBar: some View {
        HStack(spacing: 8) {
            MacLyricSourceMenu { roundIcon("text.quote", on: false) }
            if music.lyrics?.hasKatakana == true {
                Menu {
                    Picker("日文讀音", selection: Binding(get: { style }, set: { reading = $0.rawValue })) {
                        ForEach(JapaneseLyricReading.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    roundIcon("character.bubble", on: style != .off)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("日文讀音")
                .accessibilityLabel("日文讀音")
            }
            if music.lyrics?.lines.contains(where: { !($0.translation ?? "").isEmpty }) == true {
                Button { translate.toggle() } label: { roundIcon("translate", on: translate) }
                    .buttonStyle(.plain)
                    .help("翻譯")
                    .accessibilityLabel("翻譯")
                    .accessibilityAddTraits(translate ? .isSelected : [])
            }
            Button { music.showNowPlaying = false } label: { roundIcon("chevron.down", on: false) }
                .buttonStyle(.plain)
                .keyboardShortcut(.escape, modifiers: [])
                .help("關閉")
                .accessibilityLabel("關閉")
        }
    }

    private func roundIcon(_ name: String, on: Bool) -> some View {
        Image(systemName: name)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(on ? Color.black : .white)
            .frame(width: 34, height: 34)
            .background(on ? AnyShapeStyle(Color.white.opacity(0.9)) : AnyShapeStyle(Color.white.opacity(0.14)), in: .circle)
            .contentShape(.circle)
    }

    /** The song, transport and audio spec in one strip, over a hairline of the song's progress along the edge. */
    @ViewBuilder private var controls: some View {
        if let t = music.current {
            VStack(spacing: 0) {
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(t.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        Text(t.artist).font(.system(size: 12)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 22) {
                        transport("上一首", "backward.fill", 17) { music.previous() }
                        transport(music.playing ? "暫停" : "播放", music.playing ? "pause.fill" : "play.fill", 24) { music.toggle() }
                        transport("下一首", "forward.fill", 17) { music.next() }
                    }
                    Text(detailedAudioSpec(t))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 24)
                .padding(.top, 40)
                .padding(.bottom, 14)
                hairline
            }
            // Keeps the strip readable where it crosses a pale cover.
            .background(LinearGradient(colors: [.clear, .black.opacity(0.5)], startPoint: .top, endPoint: .bottom))
        }
    }

    private func transport(_ title: String, _ icon: String, _ size: CGFloat, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).font(.system(size: size)).frame(width: 36, height: 36).contentShape(.rect) }
            .buttonStyle(.plain)
            .help(title)
            .accessibilityLabel(title)
    }

    private var hairline: some View {
        GeometryReader { g in
            let f = music.duration > 0 ? min(max(music.elapsed / music.duration, 0), 1) : 0
            Rectangle().fill(.white.opacity(0.14))
                .overlay(alignment: .leading) { Rectangle().fill(.white.opacity(0.85)).frame(width: g.size.width * f) }
                .frame(height: 2)
                .frame(maxHeight: .infinity, alignment: .bottom)
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 0).onEnded { v in
                    music.seek(to: min(max(v.location.x / g.size.width, 0), 1) * music.duration)
                })
        }
        .frame(height: 10)
        .accessibilityElement()
        .accessibilityLabel("播放進度")
        .accessibilityValue("\(fmtDuration(Int64(music.elapsed * 1000))) / \(fmtDuration(Int64(music.duration * 1000)))")
    }
}
#endif
