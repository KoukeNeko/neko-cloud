#if os(macOS)
import AppKit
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
        ViewThatFits(in: .horizontal) {
            headerLayout(artSide: artSize, gap: 28, titleSize: 34, sideMargin: macMargin, compactButtons: false)
            headerLayout(artSide: min(artSize, 180), gap: 20, titleSize: 28, sideMargin: 24, compactButtons: true)
            headerLayout(artSide: min(artSize, 136), gap: 16, titleSize: 24, sideMargin: 16, compactButtons: true)
        }
    }

    private func headerLayout(
        artSide: CGFloat,
        gap: CGFloat,
        titleSize: CGFloat,
        sideMargin: CGFloat,
        compactButtons: Bool
    ) -> some View {
        HStack(alignment: .bottom, spacing: gap) {
            art.frame(width: artSide, height: artSide).shadow(color: .black.opacity(0.45), radius: 20, y: 18)
            VStack(alignment: .leading, spacing: 0) {
                if let kind { Text(kind).font(.system(size: 11.5, weight: .bold)).kerning(0.5).foregroundStyle(.secondary) }
                Text(title).font(.system(size: titleSize, weight: .bold)).lineLimit(2).padding(.top, 4)
                if case let (name, route)? = by {
                    Group {
                        if let route { NavigationLink(name, value: route).buttonStyle(.plain) } else { Text(name) }
                    }
                    .font(.system(size: compactButtons ? 17 : 19, weight: .medium))
                    .foregroundStyle(Color.musicAccent)
                    .padding(.top, 2)
                }
                if !meta.isEmpty {
                    Text(meta).font(.system(size: 12.5)).foregroundStyle(.secondary).lineLimit(2).padding(.top, 6)
                }
                Group {
                    if compactButtons {
                        actions(compact: true).labelStyle(.iconOnly)
                    } else {
                        actions(compact: false)
                    }
                }
                .disabled(tracks.isEmpty)
                .padding(.top, 18)
            }
        }
        .padding(.horizontal, sideMargin)
        .padding(.top, 6)
        .padding(.bottom, 26)
    }

    private func actions(compact: Bool) -> some View {
        HStack(spacing: 10) {
            Button { Music.shared.play(tracks, from: title) } label: { Label("播放", systemImage: "play.fill") }
                .buttonStyle(MacHeaderButton(filled: true, round: compact))
            Button { Music.shared.play(tracks, shuffled: true, from: title) } label: { Label("隨機播放", systemImage: "shuffle") }
                .buttonStyle(MacHeaderButton(round: compact))
            more.buttonStyle(MacHeaderButton(round: true))
        }
        .fixedSize()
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
    private enum Layout {
        static let fullThreshold: CGFloat = 520
        static let compactThreshold: CGFloat = 435
        static let fullButtonSize: CGFloat = 32
        static let compactButtonSize: CGFloat = 27
        static let fullRouteSize: CGFloat = 30
        static let compactRouteSize: CGFloat = 26
        static let fullDisplayMinWidth: CGFloat = 140
        static let compactDisplayMinWidth: CGFloat = 100
        static let narrowDisplayMinWidth: CGFloat = 68
        static let fullArtworkSize: CGFloat = 34
        static let narrowArtworkSize: CGFloat = 32
        static let capsuleHeight: CGFloat = 54
    }

    private enum Tier {
        case full, compact, narrow

        init(width: CGFloat) {
            if width >= Layout.fullThreshold {
                self = .full
            } else if width >= Layout.compactThreshold {
                self = .compact
            } else {
                self = .narrow
            }
        }

        var buttonSize: CGFloat { self == .full ? Layout.fullButtonSize : Layout.compactButtonSize }
        var iconScale: CGFloat { self == .full ? 13 : 12 }
        var playScale: CGFloat { self == .full ? 17 : 15 }
        var spacing: CGFloat { self == .full ? 2 : 1 }
        var outerPadding: CGFloat { self == .full ? 8 : 6 }
        var routeSize: CGFloat { self == .full ? Layout.fullRouteSize : Layout.compactRouteSize }
        var displayMinWidth: CGFloat {
            switch self {
            case .full: Layout.fullDisplayMinWidth
            case .compact: Layout.compactDisplayMinWidth
            case .narrow: Layout.narrowDisplayMinWidth
            }
        }
        var artworkSize: CGFloat { self == .narrow ? Layout.narrowArtworkSize : Layout.fullArtworkSize }
    }

    @Binding var pane: MacPlayerPane.Kind?
    var availableWidth: CGFloat = 600
    @State private var music = Music.shared
    @State private var signal = false
    @State private var volume = false
    @State private var overflowMenu = false

    private var hasActiveOverflowOption: Bool {
        music.shuffle || music.repeatMode != .off || music.playbackRate != 1 || music.hasActiveSleepTimer || music.hasActiveABLoop
    }

    var body: some View {
        if let t = music.current {
            let tier = Tier(width: availableWidth)
            HStack(spacing: tier.spacing) {
                if tier != .narrow {
                    control("隨機播放", "shuffle", tier: tier, on: music.shuffle) { music.setShuffle(!music.shuffle) }
                }
                control("上一首", "backward.fill", tier: tier) { music.previous() }
                control(music.playing ? "暫停" : "播放", music.playing ? "pause.fill" : "play.fill", size: tier.playScale, tier: tier) { music.toggle() }
                control("下一首", "forward.fill", tier: tier) { music.next() }
                if tier != .narrow {
                    control("重複播放", music.repeatMode == .one ? "repeat.1" : "repeat", tier: tier, on: music.repeatMode != .off) { music.cycleRepeat() }
                }
                display(t, tier: tier)
                    .padding(.horizontal, tier == .full ? 6 : 4)
                    .popover(isPresented: $signal, arrowEdge: .top) { MacSignalPath(track: t) }
                Divider().frame(height: 22).padding(.horizontal, tier == .full ? 4 : 2)
                toggle(.lyrics, "歌詞", "quote.bubble", tier: tier)
                toggle(.queue, "待播清單", "list.bullet", tier: tier)
                if tier != .narrow {
                    control("訊號路徑與音質", "slider.horizontal.3", tier: tier, on: music.playbackRate != 1 || music.hasActiveSleepTimer || music.hasActiveABLoop) { signal.toggle() }
                    MacRoutePicker().frame(width: tier.routeSize, height: tier.routeSize).help("輸出裝置")
                }
                control("音量", music.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill", tier: tier) { volume.toggle() }
                    .popover(isPresented: $volume, arrowEdge: .top) {
                        Slider(value: $music.volume, in: 0...1).frame(width: 160).padding(14).accessibilityLabel("音量")
                    }
                if tier == .narrow {
                    control("更多控制", "ellipsis", tier: tier, on: hasActiveOverflowOption ? true : nil) { overflowMenu.toggle() }
                        .popover(isPresented: $overflowMenu, arrowEdge: .top) { overflowPopover }
                }
            }
            .padding(.horizontal, tier.outerPadding)
            .frame(height: Layout.capsuleHeight)
            .modifier(CapsuleGlass())
        }
    }

    private var overflowPopover: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                music.setShuffle(!music.shuffle)
            } label: {
                Label("隨機播放", systemImage: "shuffle")
                    .foregroundStyle(music.shuffle ? Color.musicAccent : .primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)

            Button {
                music.cycleRepeat()
            } label: {
                let repeatTitle = switch music.repeatMode {
                case .off: "重複播放：關閉"
                case .all: "重複播放：全部"
                case .one: "重複播放：單曲"
                }
                Label(repeatTitle, systemImage: music.repeatMode == .one ? "repeat.1" : "repeat")
                    .foregroundStyle(music.repeatMode != .off ? Color.musicAccent : .primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)

            Button {
                overflowMenu = false
                signal = true
            } label: {
                let activeSignal = music.playbackRate != 1 || music.hasActiveSleepTimer || music.hasActiveABLoop
                Label("訊號路徑與音質", systemImage: "slider.horizontal.3")
                    .foregroundStyle(activeSignal ? Color.musicAccent : .primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)

            Divider()

            HStack(spacing: 8) {
                Text("輸出裝置").font(.system(size: 12.5)).foregroundStyle(.secondary)
                Spacer()
                MacRoutePicker().frame(width: 26, height: 26)
            }
        }
        .font(.system(size: 13))
        .padding(12)
        .frame(width: 196)
    }

    private func display(_ t: Track, tier: Tier) -> some View {
        let artSide = tier.artworkSize
        return HStack(spacing: tier == .narrow ? 8 : 10) {
            Button { pane = pane == .nowPlaying ? nil : .nowPlaying } label: {
                CoverArt(id: t.coverId, radius: 6, maxPixel: 102).frame(width: artSide, height: artSide)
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
        // Takes the capsule's spare width, and gives it up before the controls do.
        .frame(minWidth: tier.displayMinWidth, maxWidth: .infinity, minHeight: 42, maxHeight: 42)
        .overlay(alignment: .bottom) { progress.padding(.leading, artSide + (tier == .narrow ? 8 : 10)).padding(.trailing, 4) }
    }

    private func control(_ title: String, _ icon: String, size: CGFloat? = nil, tier: Tier, on: Bool? = nil, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size ?? tier.iconScale, weight: .medium))
                .frame(width: tier.buttonSize, height: tier.buttonSize)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .foregroundStyle(on == nil ? AnyShapeStyle(.primary) : on! ? AnyShapeStyle(Color.musicAccent) : AnyShapeStyle(.tertiary))
        .help(title)
        .accessibilityLabel(title)
    }

    private func toggle(_ k: MacPlayerPane.Kind, _ title: String, _ icon: String, tier: Tier) -> some View {
        control(title, icon, tier: tier, on: pane == k) { pane = pane == k ? nil : k }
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

    /** The cover, blurred and gently drifting behind the lyrics. */
    private var coverBackdrop: some View {
        MacLyricsAmbientBackdrop(
            coverId: music.current?.coverId,
            baseTint: .black,
            isPlaying: music.playing && !music.showNowPlaying,
            scrimOpacity: 0.44
        )
    }

    private var lyricReadingStyle: JapaneseLyricReading {
        JapaneseLyricReading(rawValue: reading) ?? (hadKatakana ? .katakana : .off)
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
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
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
                    .animation(.easeInOut(duration: 0.3), value: cur)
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
        MacAppleMusicLyricsView(
            style: .sidebar,
            readingStyle: lyricReadingStyle,
            showTranslation: true,
            isActiveSurface: !music.showNowPlaying
        )
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 12) {
                MacLyricSourceMenu { Image(systemName: "text.quote").foregroundStyle(.secondary) }
                expand
            }
            .padding(12)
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

// MARK: - Apple Music Lyrics Engine (Pure Logic)

/** Centralized timing, opacity, blur, and stagger constants for macOS Apple Music lyrics animations. */
nonisolated enum MacLyricsAnimationSpec {
    static let introInterludeMinSeconds: Double = 3.0
    static let midInterludeMinGapSeconds: Double = 4.5
    static let interludePreCollapseSeconds: Double = 0.15
    static let interludeDotEndShrinkWindow: Double = 0.35
    static let fallbackInterludeDurationSeconds: Double = 4.0
    static let scrollAnticipationSeconds: Double = 0.18
    static let minimumWordDuration: Double = 0.08
    static let fallbackZeroDurationCap: Double = 0.55
    static let sustainedWordThreshold: Double = 0.65
    static let sustainedWordFullStrengthDuration: Double = 1.75
    static let wordLiftAnticipationSeconds: Double = 0.04
    static let staggerStepSeconds: Double = 0.042
    static let maxStaggerSteps: Int = 6
    static let largeJumpLineThreshold: Int = 6
    static let manualBrowseResumeDelaySeconds: Double = 3.5
    static let rubberBandFactor: Double = 0.32
    static let pastLineOpacity: Double = 0.28
    static let upcomingLineOpacity: Double = 0.38
    static let unsyncedLineOpacity: Double = 0.90
    static let hoveredLineOpacity: Double = 0.82
    static let lineGlowOpacity: Double = 0.24
    static let activePostFadeGraceSeconds: Double = 0.55
    static let postFadeHandoffBufferSeconds: Double = 0.06
    static let timelineCapSleepSeconds: Double = 0.10
    static let timelineMinSleepSeconds: Double = 0.016
    static let seekOverrideDurationSeconds: Double = 0.28
}

/** Minimal ruby run input decoupled from app-level model types so timeline logic stays pure. */
nonisolated struct MacLyricRubyInput: Sendable, Hashable {
    let text: String
    let kana: String?
}

/** Minimal word timing input decoupled from app-level model types so timeline logic stays pure. */
nonisolated struct MacLyricWordInput: Sendable, Hashable {
    let time: Double
    let duration: Double
    let text: String
    let isBackground: Bool
}

/** Minimal lyric line input decoupled from app-level model types so timeline logic stays pure. */
nonisolated struct MacLyricSourceLine: Sendable {
    let id: Int
    let time: Double?
    let end: Double?
    let text: String
    let words: [MacLyricWordInput]
    let translation: String?
    let romanization: String?
    let katakana: String?
    let ruby: [MacLyricRubyInput]
    let duet: Bool
}

/** Normalized timed word/syllable segment used by the TextRenderer sweep and background vocals. */
nonisolated struct MacLyricWordSegment: Sendable, Hashable {
    let wordIndex: Int
    let start: Double
    let duration: Double
    let text: String
    let isBackground: Bool
}

/** Displayable lyric line payload with pre-split main and background vocal timing segments. */
nonisolated struct MacLyricLinePayload: Sendable {
    let lineIndex: Int
    let lineId: Int
    let start: Double?
    let end: Double?
    let text: String
    let duet: Bool
    let mainWords: [MacLyricWordSegment]
    let backgroundWords: [MacLyricWordSegment]
    let translation: String?
    let romanization: String?
    let katakana: String?
    let ruby: [MacLyricRubyInput]
}

/** Timeline element in the lyrics list: either a sung/unsynced lyric line or an instrumental interlude. */
nonisolated struct MacLyricItem: Identifiable, Sendable {
    enum Kind: Sendable {
        case line(MacLyricLinePayload)
        case interlude(start: Double, end: Double)
    }

    let id: Int
    let kind: Kind

    var startTime: Double? {
        switch kind {
        case .line(let payload): return payload.start
        case .interlude(let start, _): return start
        }
    }

    var endTime: Double? {
        switch kind {
        case .line(let payload): return payload.end
        case .interlude(_, let end): return end
        }
    }

    var isInterlude: Bool {
        if case .interlude = kind { return true }
        return false
    }
}

/** Builds a unified lyric + interlude timeline from raw source lines. */
nonisolated enum MacLyricTimeline {
    static func build(lines: [MacLyricSourceLine], synced: Bool) -> [MacLyricItem] {
        guard !lines.isEmpty else { return [] }
        if !synced {
            return lines.enumerated().map { index, line in
                MacLyricItem(
                    id: line.id,
                    kind: .line(MacLyricLinePayload(
                        lineIndex: index,
                        lineId: line.id,
                        start: nil,
                        end: nil,
                        text: line.text,
                        duet: line.duet,
                        mainWords: [],
                        backgroundWords: [],
                        translation: line.translation,
                        romanization: line.romanization,
                        katakana: line.katakana,
                        ruby: line.ruby
                    ))
                )
            }
        }

        var items: [MacLyricItem] = []

        // Prepend an intro interlude when vocals begin late enough for a musical prelude.
        if let firstNonEmpty = lines.first(where: { !isLineEmpty($0) }),
           let firstVocalStart = firstNonEmpty.time,
           firstVocalStart >= MacLyricsAnimationSpec.introInterludeMinSeconds {
            let introEnd = lines.first.flatMap { isLineEmpty($0) ? $0.time : nil } ?? firstVocalStart
            if introEnd >= MacLyricsAnimationSpec.introInterludeMinSeconds {
                appendInterlude(start: 0, end: introEnd, id: -1, into: &items)
            }
        }

        for (index, line) in lines.enumerated() {
            let nextLineTime = (index + 1 < lines.count) ? lines[index + 1].time : nil
            let lineStart = line.time ?? 0

            if isLineEmpty(line) {
                let rawEnd = line.end.flatMap { $0 > lineStart ? $0 : nil }
                    ?? nextLineTime
                    ?? (lineStart + MacLyricsAnimationSpec.fallbackInterludeDurationSeconds)
                appendInterlude(start: lineStart, end: max(lineStart, rawEnd), id: -(1000 + index), into: &items)
                continue
            }

            let explicitEnd = line.end.flatMap { $0 > lineStart ? $0 : nil }
            let mainWords = normalizeWordGroup(
                line.words.filter { !$0.isBackground },
                isBackground: false,
                lineEnd: explicitEnd ?? nextLineTime
            )
            let backgroundWords = normalizeWordGroup(
                line.words.filter { $0.isBackground },
                isBackground: true,
                lineEnd: explicitEnd ?? nextLineTime
            )

            let wordsEnd = [
                mainWords.last.map { $0.start + $0.duration },
                backgroundWords.last.map { $0.start + $0.duration }
            ].compactMap { $0 }.max()

            let effectiveEnd: Double? = {
                let candidate = max(explicitEnd ?? 0, wordsEnd ?? 0)
                return candidate > lineStart ? candidate : nil
            }()

            let payload = MacLyricLinePayload(
                lineIndex: index,
                lineId: line.id,
                start: line.time,
                end: effectiveEnd,
                text: line.text,
                duet: line.duet,
                mainWords: mainWords,
                backgroundWords: backgroundWords,
                translation: line.translation,
                romanization: line.romanization,
                katakana: line.katakana,
                ruby: line.ruby
            )
            items.append(MacLyricItem(id: line.id, kind: .line(payload)))

            if index + 1 < lines.count {
                let nextLine = lines[index + 1]
                if !isLineEmpty(nextLine),
                   let gapStart = effectiveEnd,
                   let gapEnd = nextLine.time,
                   gapEnd - gapStart >= MacLyricsAnimationSpec.midInterludeMinGapSeconds {
                    appendInterlude(start: gapStart, end: gapEnd, id: -(2000 + index), into: &items)
                }
            }
        }

        return items
    }

    private static func isLineEmpty(_ line: MacLyricSourceLine) -> Bool {
        let trimmedText = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasWords = line.words.contains { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return trimmedText.isEmpty && !hasWords
    }

    /** Prevents adjacent blank lines or gaps from creating back-to-back interlude bubbles. */
    private static func appendInterlude(start: Double, end: Double, id: Int, into items: inout [MacLyricItem]) {
        guard end > start else { return }
        if let last = items.last, case .interlude(let prevStart, let prevEnd) = last.kind {
            items[items.count - 1] = MacLyricItem(id: last.id, kind: .interlude(start: prevStart, end: max(prevEnd, end)))
            return
        }
        items.append(MacLyricItem(id: id, kind: .interlude(start: start, end: end)))
    }

    /** Infers sensible sweep durations when a source omits word durations (duration <= 0). */
    private static func normalizeWordGroup(
        _ words: [MacLyricWordInput],
        isBackground: Bool,
        lineEnd: Double?
    ) -> [MacLyricWordSegment] {
        guard !words.isEmpty else { return [] }
        return words.enumerated().map { index, word in
            let safeDuration: Double
            if word.duration.isFinite, word.duration > 0 {
                safeDuration = max(word.duration, MacLyricsAnimationSpec.minimumWordDuration)
            } else {
                let nextStart = (index + 1 < words.count) ? words[index + 1].time : lineEnd
                let rawGap = nextStart.map { $0 - word.time } ?? MacLyricsAnimationSpec.fallbackZeroDurationCap
                let clamped = min(max(rawGap, MacLyricsAnimationSpec.minimumWordDuration), MacLyricsAnimationSpec.fallbackZeroDurationCap)
                safeDuration = clamped.isFinite ? clamped : MacLyricsAnimationSpec.minimumWordDuration
            }
            return MacLyricWordSegment(
                wordIndex: index,
                start: word.time.isFinite ? word.time : 0,
                duration: safeDuration,
                text: word.text,
                isBackground: isBackground
            )
        }
    }
}

/** Snapshot of active overlapping vocals, focal scroll line, and next scheduled transition time. */
nonisolated struct MacLyricPlaybackSnapshot: Equatable, Sendable {
    let focalItemIndex: Int?
    let activeItemIDs: Set<Int>
    let trailingGlowItemIDs: Set<Int>
    let nextTransitionTime: Double?

    static let empty = MacLyricPlaybackSnapshot(
        focalItemIndex: nil,
        activeItemIDs: [],
        trailingGlowItemIDs: [],
        nextTransitionTime: nil
    )

    static func evaluate(items: [MacLyricItem], synced: Bool, playbackTime: Double) -> MacLyricPlaybackSnapshot {
        guard synced, !items.isEmpty, playbackTime.isFinite else { return .empty }

        let scrollTime = playbackTime + MacLyricsAnimationSpec.scrollAnticipationSeconds
        var activeIDs: Set<Int> = []
        var trailingIDs: Set<Int> = []
        var latestActiveIndex: Int?
        var latestScrollStartedIndex: Int?
        var nextCandidateTime: Double?

        func recordNext(_ candidate: Double?) {
            guard let candidate, candidate.isFinite, candidate > playbackTime + 0.0001 else { return }
            if let current = nextCandidateTime {
                if candidate < current { nextCandidateTime = candidate }
            } else {
                nextCandidateTime = candidate
            }
        }

        for (index, item) in items.enumerated() {
            let nextItemStart = (index + 1 < items.count) ? items[index + 1].startTime : nil
            switch item.kind {
            case .interlude(let start, let end):
                let collapseAt = max(start, end - MacLyricsAnimationSpec.interludePreCollapseSeconds)
                recordNext(start)
                recordNext(collapseAt)
                recordNext(end)
                if playbackTime >= start && playbackTime < collapseAt {
                    activeIDs.insert(item.id)
                    latestActiveIndex = index
                }
                if scrollTime >= start && playbackTime < collapseAt {
                    latestScrollStartedIndex = index
                }

            case .line(let payload):
                let start = payload.start ?? 0
                let effectiveEnd = payload.end ?? nextItemStart ?? Double.infinity

                let trailingEnd = effectiveEnd + MacLyricsAnimationSpec.activePostFadeGraceSeconds + MacLyricsAnimationSpec.postFadeHandoffBufferSeconds
                recordNext(start)
                recordNext(start - MacLyricsAnimationSpec.scrollAnticipationSeconds)
                if effectiveEnd.isFinite {
                    recordNext(effectiveEnd)
                    recordNext(trailingEnd)
                }

                if playbackTime >= start && playbackTime < effectiveEnd {
                    activeIDs.insert(item.id)
                    latestActiveIndex = index
                } else if effectiveEnd.isFinite && playbackTime >= effectiveEnd && playbackTime < trailingEnd {
                    trailingIDs.insert(item.id)
                }

                if scrollTime >= start {
                    latestScrollStartedIndex = index
                }
            }
        }

        // Prefer an active vocal/interlude; otherwise anticipate an imminent next line or hold the most recent line during brief breath pauses.
        let focalIndex: Int?
        if let scrollIndex = latestScrollStartedIndex,
           let start = items[scrollIndex].startTime,
           playbackTime < start {
            focalIndex = scrollIndex
        } else if let latestActiveIndex {
            focalIndex = latestActiveIndex
        } else {
            focalIndex = latestScrollStartedIndex
        }

        return MacLyricPlaybackSnapshot(
            focalItemIndex: focalIndex,
            activeItemIDs: activeIDs,
            trailingGlowItemIDs: trailingIDs,
            nextTransitionTime: nextCandidateTime
        )
    }
}

/** Per-word progress, vertical lift, sustained-note glow, and subtle scale bloom. */
nonisolated struct MacLyricWordMetrics: Equatable, Sendable {
    let progress: Double
    let liftY: Double
    let glowOpacity: Double
    let scale: Double

    static let idle = MacLyricWordMetrics(progress: 0, liftY: 0, glowOpacity: 0, scale: 1.0)

    static func evaluate(
        time: Double,
        start: Double,
        duration: Double,
        maxLift: Double,
        reduceMotion: Bool
    ) -> MacLyricWordMetrics {
        guard time.isFinite, start.isFinite, duration.isFinite, maxLift.isFinite else { return .idle }

        let effectiveDuration = max(duration, MacLyricsAnimationSpec.minimumWordDuration)
        let progress = min(max((time - start) / effectiveDuration, 0), 1)

        let liftLeadStart = start - MacLyricsAnimationSpec.wordLiftAnticipationSeconds
        let liftSpan = max(effectiveDuration * 0.78, 0.16)
        let liftProgress = min(max((time - liftLeadStart) / liftSpan, 0), 1)
        let easedLift = 1.0 - pow(1.0 - liftProgress, 3.0)
        let liftY = reduceMotion ? 0.0 : -max(0, maxLift) * easedLift

        let sweepGlow = sin(progress * .pi) * 0.22
        let glowOpacity: Double
        let scale: Double

        if duration >= MacLyricsAnimationSpec.sustainedWordThreshold {
            let sustainEnvelope = pow(max(sin(progress * .pi), 0), 0.75)
            let sustainRange = MacLyricsAnimationSpec.sustainedWordFullStrengthDuration - MacLyricsAnimationSpec.sustainedWordThreshold
            let sustainStrength = sustainRange > 0
                ? min(max((duration - MacLyricsAnimationSpec.sustainedWordThreshold) / sustainRange, 0), 1)
                : 1.0
            glowOpacity = min(0.72, sweepGlow + sustainEnvelope * (0.28 + 0.36 * sustainStrength))
            scale = reduceMotion ? 1.0 : 1.0 + sustainEnvelope * (0.025 + 0.03 * sustainStrength)
        } else {
            glowOpacity = sweepGlow
            scale = 1.0
        }

        return MacLyricWordMetrics(progress: progress, liftY: liftY, glowOpacity: glowOpacity, scale: scale)
    }

    /** Smoothstep 0...1 progress after a line ends so brightness, lift, and glow settle seamlessly into the past-line state. */
    static func exitFadeProgress(time: Double, lineEnd: Double?, fadeDuration: Double) -> Double {
        guard let lineEnd, time.isFinite, lineEnd.isFinite, fadeDuration.isFinite, fadeDuration > 0 else { return 0 }
        guard time > lineEnd else { return 0 }
        let linear = min(max((time - lineEnd) / fadeDuration, 0), 1)
        return linear * linear * (3.0 - 2.0 * linear)
    }
}

/** Per-dot opacity, scale, and vertical breathing motion for Apple Music's 3-dot interlude indicator. */
nonisolated struct MacLyricInterludeDotMetrics: Equatable, Sendable {
    struct Dot: Equatable, Sendable {
        let opacity: Double
        let scale: Double
        let offsetY: Double
    }

    let dots: [Dot]
    let containerScale: Double

    static func evaluate(
        time: Double,
        start: Double,
        end: Double,
        isPlaying: Bool,
        reduceMotion: Bool
    ) -> MacLyricInterludeDotMetrics {
        guard time.isFinite, start.isFinite, end.isFinite else {
            return MacLyricInterludeDotMetrics(
                dots: Array(repeating: Dot(opacity: 0.3, scale: 1, offsetY: 0), count: 3),
                containerScale: 1
            )
        }

        let total = max(end - start, 0.5)
        let normalized = min(max((time - start) / total, 0), 1)
        let remaining = max(end - time, 0)
        let shrinkWindow = min(MacLyricsAnimationSpec.interludeDotEndShrinkWindow, total * 0.25)
        let containerScale = shrinkWindow > 0 ? min(max(remaining / shrinkWindow, 0), 1) : 1

        let dots: [Dot] = (0..<3).map { dotIndex in
            let thirdStart = Double(dotIndex) / 3.0
            let thirdWidth = 1.0 / 3.0
            let fill = min(max((normalized - thirdStart) / thirdWidth, 0), 1)
            let breathWave = (isPlaying && !reduceMotion)
                ? sin(time * 3.1 - Double(dotIndex) * 0.85)
                : 0.0
            let activePeak = sin(fill * .pi)
            let opacity = min(max(0.28 + 0.62 * fill + 0.10 * max(0, breathWave), 0.22), 1.0)
            let scale = reduceMotion ? 1.0 : (0.94 + 0.16 * fill + 0.10 * activePeak + 0.06 * breathWave)
            let offsetY = reduceMotion ? 0.0 : (-1.6 * breathWave - 1.2 * activePeak)
            return Dot(opacity: opacity, scale: scale, offsetY: offsetY)
        }

        return MacLyricInterludeDotMetrics(dots: dots, containerScale: containerScale)
    }
}

/** Staggered elastic wave delay so lines never collide while rippling into their new scroll offsets. */
nonisolated enum MacLyricScrollStagger {
    static func delay(
        itemIndex: Int,
        focalIndex: Int,
        previousFocalIndex: Int?,
        reduceMotion: Bool
    ) -> Double {
        guard !reduceMotion, let previousFocalIndex else { return 0 }
        let delta = focalIndex - previousFocalIndex
        guard delta != 0, abs(delta) <= MacLyricsAnimationSpec.largeJumpLineThreshold else { return 0 }

        if delta > 0 {
            // Moving forward: active and earlier lines clear out at 0ms so below lines cascade after them without colliding.
            guard itemIndex > focalIndex else { return 0 }
            let distanceBelow = itemIndex - focalIndex
            guard distanceBelow <= MacLyricsAnimationSpec.maxStaggerSteps else { return 0 }
            return Double(distanceBelow) * MacLyricsAnimationSpec.staggerStepSeconds
        } else {
            // Seeking backward: active and below lines move at 0ms while lines above follow in mirror stagger.
            guard itemIndex < focalIndex else { return 0 }
            let distanceAbove = focalIndex - itemIndex
            guard distanceAbove <= MacLyricsAnimationSpec.maxStaggerSteps else { return 0 }
            return Double(distanceAbove) * MacLyricsAnimationSpec.staggerStepSeconds
        }
    }
}

/** Depth-of-field blur radius applied symmetrically around the focal line unless hovering or browsing. */
nonisolated enum MacLyricBlurMetrics {
    static func blurRadius(
        distance: Int,
        maxBlur: Double,
        isSynced: Bool,
        isUserBrowsing: Bool,
        isHovered: Bool
    ) -> Double {
        guard isSynced, !isUserBrowsing, !isHovered, distance != 0, maxBlur > 0 else { return 0 }
        return min(Double(abs(distance)) * (maxBlur / 3.2), maxBlur)
    }
}

/** Aligns kanji ruby pieces with timed words even when word tokens carry trailing spaces. */
nonisolated enum MacLyricRubyWordAligner {
    nonisolated struct AlignedSpan: Equatable, Sendable {
        let text: String
        let rubyId: Int?
        let kana: String?
        let wordIndex: Int?
    }

    static func align(
        text: String,
        ruby: [MacLyricRubyInput],
        words: [MacLyricWordSegment]
    ) -> [AlignedSpan]? {
        guard !ruby.isEmpty else { return nil }

        struct RubyScalarOwner {
            let scalar: Unicode.Scalar
            let rubyId: Int
            let kana: String?
        }

        var rubyNonWhitespace: [RubyScalarOwner] = []
        for (rubyIndex, piece) in ruby.enumerated() {
            for scalar in piece.text.unicodeScalars where !CharacterSet.whitespacesAndNewlines.contains(scalar) {
                rubyNonWhitespace.append(RubyScalarOwner(scalar: scalar, rubyId: rubyIndex, kana: piece.kana))
            }
        }

        if words.isEmpty {
            return ruby.enumerated().map { rubyIndex, piece in
                AlignedSpan(text: piece.text, rubyId: piece.kana != nil ? rubyIndex : nil, kana: piece.kana, wordIndex: nil)
            }
        }

        var wordNonWhitespaceScalars: [Unicode.Scalar] = []
        for word in words {
            for scalar in word.text.unicodeScalars where !CharacterSet.whitespacesAndNewlines.contains(scalar) {
                wordNonWhitespaceScalars.append(scalar)
            }
        }

        guard rubyNonWhitespace.count == wordNonWhitespaceScalars.count else { return nil }
        for index in rubyNonWhitespace.indices where rubyNonWhitespace[index].scalar != wordNonWhitespaceScalars[index] {
            return nil
        }

        struct ScalarTag: Equatable {
            let rubyId: Int?
            let kana: String?
            let wordIndex: Int
        }

        var taggedScalars: [(scalar: Unicode.Scalar, tag: ScalarTag)] = []
        var rubyCursor = 0

        for word in words {
            for scalar in word.text.unicodeScalars {
                if CharacterSet.whitespacesAndNewlines.contains(scalar) {
                    taggedScalars.append((scalar, ScalarTag(rubyId: nil, kana: nil, wordIndex: word.wordIndex)))
                } else {
                    let owner = rubyNonWhitespace[rubyCursor]
                    rubyCursor += 1
                    taggedScalars.append((
                        scalar,
                        ScalarTag(rubyId: owner.kana != nil ? owner.rubyId : nil, kana: owner.kana, wordIndex: word.wordIndex)
                    ))
                }
            }
        }

        guard !taggedScalars.isEmpty else { return nil }

        var spans: [AlignedSpan] = []
        var runStart = 0
        while runStart < taggedScalars.count {
            var runEnd = runStart + 1
            while runEnd < taggedScalars.count && taggedScalars[runEnd].tag == taggedScalars[runStart].tag {
                runEnd += 1
            }
            let slice = taggedScalars[runStart..<runEnd].map(\.scalar)
            let textPiece = String(String.UnicodeScalarView(slice))
            let tag = taggedScalars[runStart].tag
            spans.append(AlignedSpan(text: textPiece, rubyId: tag.rubyId, kana: tag.kana, wordIndex: tag.wordIndex))
            runStart = runEnd
        }
        return spans
    }
}

// MARK: - Apple Music Lyrics Engine (Pure Logic End)

private extension MacLyricSourceLine {
    init(from line: Lyrics.Line) {
        self.init(
            id: line.id,
            time: line.time,
            end: line.end,
            text: line.text,
            words: line.words.map {
                MacLyricWordInput(time: $0.time, duration: $0.duration, text: $0.text, isBackground: $0.background)
            },
            translation: line.translation,
            romanization: line.romanization,
            katakana: line.katakana,
            ruby: line.ruby.map { MacLyricRubyInput(text: $0.text, kana: $0.kana) },
            duet: line.duet
        )
    }
}

// MARK: - Apple Music Lyrics Rendering & Interaction

/** Marks a timed word or syllable inside a SwiftUI Text run for feathered sweep, lift, and glow. */
struct MacLyricWordMark: TextAttribute {
    let wordIndex: Int
    let start: Double
    let duration: Double
}

/**
 * Renders per-syllable horizontal feathered sweep, upward float wave, sustained-note bloom,
 * and integrated Japanese furigana readings inside a single Text layout pass.
 */
private struct MacAppleMusicLyricRenderer: TextRenderer {
    let playbackTime: Double
    let lineEnd: Double?
    let unsungOpacity: Double
    let exitTargetOpacity: Double
    let exitFadeDuration: Double
    let maxLift: CGFloat
    let featherWidth: CGFloat
    let glowRadius: CGFloat
    let hasRuby: Bool
    let kanaSize: CGFloat
    let rubyOpacity: Double
    let reduceMotion: Bool

    var displayPadding: EdgeInsets {
        EdgeInsets(
            top: (hasRuby ? kanaSize + 4 : 0) + maxLift + glowRadius,
            leading: 0,
            bottom: glowRadius,
            trailing: 0
        )
    }

    private struct RunEntry {
        let run: Text.Layout.Run
        let wordMark: MacLyricWordMark?
        let offsetInWord: CGFloat
    }

    private struct RowLayoutData {
        let entries: [RunEntry]
    }

    private struct FadeState {
        let litOpacity: Double
        let dimOpacity: Double
        let activeWeight: Double
    }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        let (wordTotalWidths, rowLayouts) = precomputeWordWidths(layout: layout)
        let textBounds = hasRuby ? layout.reduce(CGRect.null) { $0.union($1.typographicBounds.rect) } : .null
        let exitFade = MacLyricWordMetrics.exitFadeProgress(
            time: playbackTime,
            lineEnd: lineEnd,
            fadeDuration: exitFadeDuration
        )
        let fadeState = FadeState(
            litOpacity: 1.0 + (exitTargetOpacity - 1.0) * exitFade,
            dimOpacity: unsungOpacity + (exitTargetOpacity - unsungOpacity) * exitFade,
            activeWeight: 1.0 - exitFade
        )

        for row in rowLayouts {
            drawRowEntries(row.entries, wordTotalWidths: wordTotalWidths, fadeState: fadeState, in: &context)
            if hasRuby && !textBounds.isNull {
                drawRubyReadings(for: row.entries, bounds: textBounds, fadeState: fadeState, in: &context)
            }
        }
    }

    private func precomputeWordWidths(layout: Text.Layout) -> ([Int: CGFloat], [RowLayoutData]) {
        var totalWidths: [Int: CGFloat] = [:]
        var rows: [RowLayoutData] = []
        rows.reserveCapacity(layout.count)

        for row in layout {
            var entries: [RunEntry] = []
            entries.reserveCapacity(row.count)
            for run in row {
                let mark = run[MacLyricWordMark.self]
                let width = run.typographicBounds.rect.width
                let offset: CGFloat
                if let mark {
                    offset = totalWidths[mark.wordIndex, default: 0]
                    totalWidths[mark.wordIndex] = offset + width
                } else {
                    offset = 0
                }
                entries.append(RunEntry(run: run, wordMark: mark, offsetInWord: offset))
            }
            rows.append(RowLayoutData(entries: entries))
        }
        return (totalWidths, rows)
    }

    private func drawRowEntries(
        _ entries: [RunEntry],
        wordTotalWidths: [Int: CGFloat],
        fadeState: FadeState,
        in context: inout GraphicsContext
    ) {
        var index = 0
        while index < entries.count {
            let entry = entries[index]
            guard let mark = entry.wordMark else {
                var unmarkedContext = context
                unmarkedContext.opacity = fadeState.dimOpacity
                unmarkedContext.draw(entry.run)
                index += 1
                continue
            }

            var groupEnd = index + 1
            while groupEnd < entries.count, entries[groupEnd].wordMark?.wordIndex == mark.wordIndex {
                groupEnd += 1
            }

            let group = entries[index..<groupEnd]
            let totalWidth = wordTotalWidths[mark.wordIndex] ?? group.reduce(0) { $0 + $1.run.typographicBounds.rect.width }
            let rawMetrics = MacLyricWordMetrics.evaluate(
                time: playbackTime,
                start: mark.start,
                duration: mark.duration,
                maxLift: Double(maxLift),
                reduceMotion: reduceMotion
            )
            let metrics = MacLyricWordMetrics(
                progress: rawMetrics.progress,
                liftY: rawMetrics.liftY * fadeState.activeWeight,
                glowOpacity: rawMetrics.glowOpacity * fadeState.activeWeight,
                scale: 1.0 + (rawMetrics.scale - 1.0) * fadeState.activeWeight
            )
            drawWordGroup(group, totalWidth: totalWidth, metrics: metrics, fadeState: fadeState, in: &context)
            index = groupEnd
        }
    }

    private func drawWordGroup(
        _ group: ArraySlice<RunEntry>,
        totalWidth: CGFloat,
        metrics: MacLyricWordMetrics,
        fadeState: FadeState,
        in context: inout GraphicsContext
    ) {
        let groupRect = group.reduce(CGRect.null) { $0.union($1.run.typographicBounds.rect) }
        guard !groupRect.isNull else { return }

        if metrics.progress <= 0.001 && abs(metrics.liftY) < 0.01 {
            var dimContext = context
            dimContext.opacity = fadeState.dimOpacity
            for entry in group {
                dimContext.draw(entry.run)
            }
            return
        }

        let groupStartOffset = group.first?.offsetInWord ?? 0
        let effectiveWidth = max(totalWidth, groupRect.width)
        let leadingEdge = CGFloat(metrics.progress) * (effectiveWidth + featherWidth)
        let trailingEdge = leadingEdge - featherWidth
        let gradientStartX = groupRect.minX + (trailingEdge - groupStartOffset)
        let gradientEndX = groupRect.minX + (leadingEdge - groupStartOffset)

        let fullyDimOnRow = gradientEndX <= groupRect.minX
        let fullyLitOnRow = gradientStartX >= groupRect.maxX || metrics.progress >= 0.999

        if fullyDimOnRow {
            var dimContext = context
            if metrics.liftY != 0 {
                dimContext.translateBy(x: 0, y: metrics.liftY)
            }
            dimContext.opacity = fadeState.dimOpacity
            for entry in group {
                dimContext.draw(entry.run)
            }
            return
        }

        if !reduceMotion && metrics.glowOpacity > 0.01 && glowRadius > 0 {
            drawGlowLayer(
                group,
                groupRect: groupRect,
                metrics: metrics,
                fullyLitOnRow: fullyLitOnRow,
                gradientStartX: gradientStartX,
                gradientEndX: gradientEndX,
                in: context
            )
        }

        if fullyLitOnRow && abs(metrics.scale - 1.0) <= 0.0005 {
            var litContext = context
            if metrics.liftY != 0 {
                litContext.translateBy(x: 0, y: metrics.liftY)
            }
            litContext.opacity = fadeState.litOpacity
            for entry in group {
                litContext.draw(entry.run)
            }
            return
        }

        context.drawLayer { layer in
            applyTransform(to: &layer, rect: groupRect, metrics: metrics)
            for entry in group {
                layer.draw(entry.run)
            }
            // sourceIn masks glyph alpha directly to the horizontal gradient instead of leaving dst opaque.
            layer.blendMode = .sourceIn
            let maskRect = groupRect.insetBy(dx: -24, dy: -24)
            if !fullyLitOnRow {
                layer.fill(
                    Path(maskRect),
                    with: .linearGradient(
                        Gradient(colors: [.white.opacity(fadeState.litOpacity), .white.opacity(fadeState.dimOpacity)]),
                        startPoint: CGPoint(x: gradientStartX, y: groupRect.midY),
                        endPoint: CGPoint(x: gradientEndX, y: groupRect.midY)
                    )
                )
            } else {
                layer.fill(Path(maskRect), with: .color(.white.opacity(fadeState.litOpacity)))
            }
        }
    }

    private func drawGlowLayer(
        _ group: ArraySlice<RunEntry>,
        groupRect: CGRect,
        metrics: MacLyricWordMetrics,
        fullyLitOnRow: Bool,
        gradientStartX: CGFloat,
        gradientEndX: CGFloat,
        in context: GraphicsContext
    ) {
        var glowContext = context
        glowContext.opacity = metrics.glowOpacity
        glowContext.addFilter(.blur(radius: glowRadius))
        glowContext.drawLayer { layer in
            applyTransform(to: &layer, rect: groupRect, metrics: metrics)
            for entry in group {
                layer.draw(entry.run)
            }
            if !fullyLitOnRow {
                layer.blendMode = .sourceIn
                let maskRect = groupRect.insetBy(dx: -24, dy: -24)
                layer.fill(
                    Path(maskRect),
                    with: .linearGradient(
                        Gradient(colors: [.white, .clear]),
                        startPoint: CGPoint(x: gradientStartX, y: groupRect.midY),
                        endPoint: CGPoint(x: gradientEndX, y: groupRect.midY)
                    )
                )
            }
        }
    }

    private func applyTransform(to layer: inout GraphicsContext, rect: CGRect, metrics: MacLyricWordMetrics) {
        if metrics.liftY != 0 {
            layer.translateBy(x: 0, y: metrics.liftY)
        }
        if abs(metrics.scale - 1.0) > 0.0005 {
            layer.translateBy(x: rect.midX, y: rect.midY)
            layer.scaleBy(x: metrics.scale, y: metrics.scale)
            layer.translateBy(x: -rect.midX, y: -rect.midY)
        }
    }

    private func drawRubyReadings(
        for entries: [RunEntry],
        bounds: CGRect,
        fadeState: FadeState,
        in context: inout GraphicsContext
    ) {
        var order: [Int] = []
        var pieces: [Int: (kana: String, rect: CGRect, maxProgress: Double, minLiftY: Double)] = [:]

        for entry in entries {
            guard let rubyMark = entry.run[RubyMark.self] else { continue }
            let rect = entry.run.typographicBounds.rect
            let wordMetrics = entry.wordMark.map {
                MacLyricWordMetrics.evaluate(
                    time: playbackTime,
                    start: $0.start,
                    duration: $0.duration,
                    maxLift: Double(maxLift),
                    reduceMotion: reduceMotion
                )
            }
            let progress = wordMetrics?.progress ?? 1.0
            let liftY = (wordMetrics?.liftY ?? 0.0) * fadeState.activeWeight

            if let existing = pieces[rubyMark.id] {
                pieces[rubyMark.id] = (
                    kana: existing.kana,
                    rect: existing.rect.union(rect),
                    maxProgress: max(existing.maxProgress, progress),
                    minLiftY: min(existing.minLiftY, liftY)
                )
            } else {
                order.append(rubyMark.id)
                pieces[rubyMark.id] = (rubyMark.kana, rect, progress, liftY)
            }
        }

        for id in order {
            guard let piece = pieces[id] else { continue }
            let litFraction = fadeState.dimOpacity + (fadeState.litOpacity - fadeState.dimOpacity) * piece.maxProgress
            let readingText = Text(piece.kana)
                .font(.system(size: kanaSize, weight: .semibold))
                .foregroundStyle(Color.white.opacity(rubyOpacity * litFraction))
            let resolved = context.resolve(readingText)
            let width = resolved.measure(in: CGSize(width: CGFloat.infinity, height: .infinity)).width
            let clampedWidth = min(width, piece.rect.width + kanaSize * 0.5)
            let centerX = min(max(piece.rect.midX, bounds.minX + clampedWidth * 0.5), bounds.maxX - clampedWidth * 0.5)

            var kanaContext = context
            kanaContext.translateBy(x: centerX, y: piece.rect.minY + CGFloat(piece.minLiftY))
            if width > clampedWidth && width > 0 {
                kanaContext.scaleBy(x: clampedWidth / width, y: 1)
            }
            kanaContext.draw(resolved, at: .zero, anchor: .bottom)
        }
    }
}

/** Apple Music's 3-dot breathing instrumental break indicator that smoothly expands and collapses. */
private struct MacAppleMusicInterludeDots: View {
    let start: Double
    let end: Double
    let isActive: Bool
    let isPlaying: Bool
    let isActiveSurface: Bool
    let dotSize: CGFloat
    let playbackTimeProvider: () -> Double

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if isActive {
                TimelineView(.animation(minimumInterval: 1 / 30, paused: !isActiveSurface || !isPlaying || reduceMotion)) { _ in
                    let metrics = MacLyricInterludeDotMetrics.evaluate(
                        time: playbackTimeProvider(),
                        start: start,
                        end: end,
                        isPlaying: isPlaying,
                        reduceMotion: reduceMotion
                    )
                    dotRow(metrics: metrics)
                }
            } else {
                Color.clear.frame(height: 0)
            }
        }
        .clipped()
        .accessibilityLabel(isActive ? "間奏" : "")
        .accessibilityHidden(!isActive)
    }

    private func dotRow(metrics: MacLyricInterludeDotMetrics) -> some View {
        HStack(spacing: dotSize * 0.85) {
            ForEach(0..<3, id: \.self) { index in
                let dot = metrics.dots[index]
                Circle()
                    .fill(.white)
                    .frame(width: dotSize, height: dotSize)
                    .opacity(dot.opacity)
                    .scaleEffect(dot.scale)
                    .offset(y: dot.offsetY)
            }
        }
        .padding(.vertical, dotSize * 0.65)
        .frame(maxWidth: .infinity, alignment: .leading)
        .scaleEffect(metrics.containerScale, anchor: .leading)
        .opacity(metrics.containerScale)
    }
}

/** Cached blurred cover layer so ambient motion transforms GPU textures without re-blurring per frame. */
private struct MacAmbientArtworkLayer: View, Equatable {
    let coverId: String?

    static func == (lhs: MacAmbientArtworkLayer, rhs: MacAmbientArtworkLayer) -> Bool {
        lhs.coverId == rhs.coverId
    }

    var body: some View {
        CoverArt(id: coverId, radius: 0, maxPixel: 120)
            .aspectRatio(1, contentMode: .fill)
            .blur(radius: 72)
            .saturation(1.45)
            .opacity(0.55)
    }
}

/** Slowly drifting dual-layer blurred album artwork behind macOS lyrics surfaces. */
private struct MacLyricsAmbientBackdrop: View {
    let coverId: String?
    let baseTint: Color
    let isPlaying: Bool
    let scrimOpacity: Double

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        baseTint
            .overlay {
                TimelineView(.animation(minimumInterval: 1 / 20, paused: !isPlaying || reduceMotion)) { timeline in
                    let elapsed = reduceMotion ? 0.0 : timeline.date.timeIntervalSinceReferenceDate
                    let primaryAngle = Angle.degrees(elapsed * 7.5)
                    let secondaryAngle = Angle.degrees(-elapsed * 5.2 + 95.0)
                    let primaryOffset = CGSize(
                        width: cos(elapsed * 0.22) * 34,
                        height: sin(elapsed * 0.19) * 28
                    )
                    let secondaryOffset = CGSize(
                        width: sin(elapsed * 0.17) * -40,
                        height: cos(elapsed * 0.24) * 32
                    )

                    ZStack {
                        MacAmbientArtworkLayer(coverId: coverId)
                            .equatable()
                            .scaleEffect(1.65)
                            .rotationEffect(primaryAngle)
                            .offset(primaryOffset)

                        MacAmbientArtworkLayer(coverId: coverId)
                            .equatable()
                            .scaleEffect(1.45)
                            .rotationEffect(secondaryAngle)
                            .offset(secondaryOffset)
                            .opacity(0.55)
                            .blendMode(.plusLighter)
                    }
                }
            }
            .overlay(Color.black.opacity(scrimOpacity))
            .clipped()
            .animation(.easeInOut(duration: 0.9), value: coverId)
            .ignoresSafeArea()
    }
}

/** Captures trackpad and wheel scrolling inside the lyrics viewport for native rubber-band browsing. */
private struct MacScrollWheelMonitor: NSViewRepresentable {
    let isEnabled: Bool
    let onScroll: (CGFloat, Bool, Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSView {
        let hostView = NSView(frame: .zero)
        context.coordinator.hostView = hostView
        context.coordinator.update(isEnabled: isEnabled, onScroll: onScroll)
        return hostView
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.hostView = nsView
        context.coordinator.update(isEnabled: isEnabled, onScroll: onScroll)
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.teardown()
    }

    final class Coordinator {
        weak var hostView: NSView?
        private var monitor: Any?
        private var handler: ((CGFloat, Bool, Bool) -> Void)?

        func update(isEnabled: Bool, onScroll: @escaping (CGFloat, Bool, Bool) -> Void) {
            handler = onScroll
            if isEnabled {
                ensureMonitor()
            } else {
                teardown()
            }
        }

        private func ensureMonitor() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, let hostView = self.hostView, let handler = self.handler else { return event }
                guard let window = hostView.window, event.window === window, !hostView.isHiddenOrHasHiddenAncestor else {
                    return event
                }
                let localPoint = hostView.convert(event.locationInWindow, from: nil)
                guard hostView.bounds.contains(localPoint) else { return event }

                let deltaY = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 14
                guard abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) * 0.6 else { return event }

                let isDiscreteWheel = !event.hasPreciseScrollingDeltas && event.phase == [] && event.momentumPhase == []
                let endedMainPhase = event.phase == .ended || event.phase == .cancelled
                let endedMomentumPhase = event.momentumPhase == .ended || event.momentumPhase == .cancelled
                let hasActiveMomentum = event.momentumPhase == .began || event.momentumPhase == .changed
                let isEnded = (endedMainPhase && !hasActiveMomentum) || endedMomentumPhase

                handler(deltaY, isDiscreteWheel, isEnded)
                return nil
            }
        }

        func teardown() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }
    }
}

private nonisolated struct MacLyricItemFrame: Equatable, Sendable {
    let minY: CGFloat
    let height: CGFloat
    var midY: CGFloat { minY + height * 0.5 }
}

/** Single shared Apple Music lyrics surface backing both the inspector sidebar and full-screen stage. */
private struct MacAppleMusicLyricsView: View {
    struct Style {
        let fontSize: CGFloat
        let inactiveScale: CGFloat
        let translationSize: CGFloat
        let kanaSize: CGFloat
        let backgroundVocalSize: CGFloat
        let lineSpacing: CGFloat
        let horizontalPadding: CGFloat
        let maxContentWidth: CGFloat?
        let anchorFraction: CGFloat
        let maxBlur: Double
        let maxLift: CGFloat
        let featherWidth: CGFloat
        let glowRadius: CGFloat
        let interludeDotSize: CGFloat
        let topFadeStop: Double
        let bottomFadeStop: Double
        let topInset: CGFloat
        let bottomInset: CGFloat

        static let sidebar = Style(
            fontSize: 23,
            inactiveScale: 0.94,
            translationSize: 13.5,
            kanaSize: 10.5,
            backgroundVocalSize: 16,
            lineSpacing: 22,
            horizontalPadding: 20,
            maxContentWidth: nil,
            anchorFraction: 0.28,
            maxBlur: 3.6,
            maxLift: 2.2,
            featherWidth: 18,
            glowRadius: 8,
            interludeDotSize: 9,
            topFadeStop: 0.10,
            bottomFadeStop: 0.86,
            topInset: 44,
            bottomInset: 96
        )

        static let stage = Style(
            fontSize: 36,
            inactiveScale: 0.85,
            translationSize: 18,
            kanaSize: 14,
            backgroundVocalSize: 22,
            lineSpacing: 28,
            horizontalPadding: 14,
            maxContentWidth: 760,
            anchorFraction: 0.34,
            maxBlur: 4.2,
            maxLift: 3.2,
            featherWidth: 28,
            glowRadius: 12,
            interludeDotSize: 12,
            topFadeStop: 0.16,
            bottomFadeStop: 0.84,
            topInset: 36,
            bottomInset: 80
        )
    }

    let style: Style
    let readingStyle: JapaneseLyricReading
    let showTranslation: Bool
    let isActiveSurface: Bool

    @State private var music = Music.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var items: [MacLyricItem] = []
    @State private var snapshot: MacLyricPlaybackSnapshot = .empty
    @State private var itemFrames: [Int: MacLyricItemFrame] = [:]
    @State private var contentHeight: CGFloat = 0
    @State private var viewportSize: CGSize = .zero
    @State private var autoScrollY: CGFloat = 0
    @State private var manualScrollOffset: CGFloat = 0
    @State private var previousFocalIndex: Int?
    @State private var allowAnimatedScroll = false
    @State private var hasSnappedInitialScroll = false
    @State private var isUserBrowsing = false
    @State private var hoveredItemID: Int?
    @State private var browseResumeTask: Task<Void, Never>?
    @State private var pendingSeek: (time: Double, expiresAt: Date)?

    private static let contentSpace = "macLyricsContentSpace"

    private var timelineSignature: String {
        "\(music.lyricRevision)-\(music.selectedLyrics)-\(music.lyrics?.source ?? "")-\(music.lyrics?.lines.count ?? -1)-\(music.lyrics?.synced == true)"
    }

    private var syncLoopKey: String {
        "\(isActiveSurface)-\(music.playing)-\(timelineSignature)"
    }

    var body: some View {
        if let lyrics = music.lyrics, !lyrics.lines.isEmpty {
            Color.clear
                .overlay(alignment: .topLeading) {
                    lyricsColumn(lyrics: lyrics)
                        .frame(width: max(viewportSize.width, 1), alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .contentShape(.rect)
                .clipped()
                .background {
                    MacScrollWheelMonitor(isEnabled: isActiveSurface) { deltaY, isDiscrete, isEnded in
                        handleScrollWheel(deltaY: deltaY, isDiscrete: isDiscrete, isEnded: isEnded, synced: lyrics.synced)
                    }
                }
                .onGeometryChange(for: CGSize.self) { proxy in
                    proxy.size
                } action: { newSize in
                    viewportSize = newSize
                    syncAutoScrollTarget(animated: false)
                }
                .mask(edgeFadeMask)
                .onAppear {
                    rebuildTimeline()
                    refreshSnapshot(animatedScroll: false)
                }
                .onChange(of: timelineSignature) {
                    rebuildTimeline()
                    refreshSnapshot(animatedScroll: false)
                }
                .onChange(of: readingStyle) {
                    pinScrollDuringReflow()
                }
                .onChange(of: showTranslation) {
                    pinScrollDuringReflow()
                }
                .onChange(of: music.elapsed) {
                    refreshSnapshot(animatedScroll: true)
                }
                .onChange(of: isActiveSurface) {
                    if isActiveSurface {
                        refreshSnapshot(animatedScroll: false)
                    }
                }
                .onDisappear {
                    browseResumeTask?.cancel()
                }
                .task(id: syncLoopKey) {
                    await runSyncLoop()
                }
        } else {
            emptyLyricsState
        }
    }

    private var emptyLyricsState: some View {
        Text(music.lyrics == nil ? "正在載入歌詞…" : "沒有歌詞")
            .font(.system(size: style.fontSize * 0.72, weight: .bold))
            .foregroundStyle(.white.opacity(0.45))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var edgeFadeMask: some View {
        LinearGradient(
            stops: [
                .init(color: .clear, location: 0),
                .init(color: .black, location: style.topFadeStop),
                .init(color: .black, location: style.bottomFadeStop),
                .init(color: .clear, location: 1)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    private func lyricsColumn(lyrics: Lyrics) -> some View {
        let focalIndex = snapshot.focalItemIndex
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { itemIndex, item in
                let isActive = !lyrics.synced || snapshot.activeItemIDs.contains(item.id)
                let isTrailing = lyrics.synced && snapshot.trailingGlowItemIDs.contains(item.id)
                let isFocal = focalIndex == itemIndex
                let distance = focalIndex.map { itemIndex - $0 } ?? 0
                let isPast = lyrics.synced && !isActive && distance < 0
                let staggerDelay = allowAnimatedScroll
                    ? MacLyricScrollStagger.delay(
                        itemIndex: itemIndex,
                        focalIndex: focalIndex ?? itemIndex,
                        previousFocalIndex: previousFocalIndex,
                        reduceMotion: reduceMotion
                    )
                    : 0
                let scrollAnimation: Animation? = allowAnimatedScroll && !reduceMotion
                    ? .spring(duration: 0.68, bounce: 0.12).delay(staggerDelay)
                    : nil

                MacAppleMusicLyricRow(
                    item: item,
                    style: style,
                    readingStyle: readingStyle,
                    showTranslation: showTranslation,
                    isSynced: lyrics.synced,
                    isActive: isActive,
                    isTrailingGlow: isTrailing,
                    isFocal: isFocal,
                    isPast: isPast,
                    blurDistance: isActive ? 0 : distance,
                    isUserBrowsing: isUserBrowsing,
                    isHovered: hoveredItemID == item.id,
                    isPlaying: music.playing,
                    isActiveSurface: isActiveSurface,
                    playbackTimeProvider: { resolvedPlaybackTime() },
                    onHoverChanged: { hovering in
                        hoveredItemID = hovering ? item.id : (hoveredItemID == item.id ? nil : hoveredItemID)
                    },
                    onTapLine: {
                        handleTap(on: item, synced: lyrics.synced)
                    }
                )
                .offset(y: -(autoScrollY + manualScrollOffset))
                .animation(scrollAnimation, value: autoScrollY)
                .onGeometryChange(for: MacLyricItemFrame.self) { proxy in
                    let frame = proxy.frame(in: .named(Self.contentSpace))
                    return MacLyricItemFrame(minY: frame.minY, height: frame.height)
                } action: { newFrame in
                    itemFrames[item.id] = newFrame
                    if isFocal && !isUserBrowsing {
                        syncAutoScrollTarget(animated: false)
                    }
                }
            }

            if let sourceName = lyrics.sourceName {
                Text("歌詞來源：\(sourceName)")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.42))
                    .padding(.horizontal, style.horizontalPadding)
                    .padding(.top, style.lineSpacing * 0.65)
                    .offset(y: -(autoScrollY + manualScrollOffset))
                    .animation(
                        allowAnimatedScroll && !reduceMotion ? .spring(duration: 0.68, bounce: 0.12) : nil,
                        value: autoScrollY
                    )
            }
        }
        .padding(.top, style.topInset)
        .padding(.bottom, style.bottomInset)
        .frame(maxWidth: style.maxContentWidth, alignment: .leading)
        .coordinateSpace(.named(Self.contentSpace))
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { newHeight in
            contentHeight = newHeight
        }
    }

    private func resolvedPlaybackTime(now: Date = .now) -> Double {
        let liveTime = music.playbackTime
        if let pending = pendingSeek {
            if now < pending.expiresAt && abs(liveTime - pending.time) > 0.25 {
                return pending.time
            }
            if now >= pending.expiresAt || abs(liveTime - pending.time) <= 0.25 {
                pendingSeek = nil
            }
        }
        return liveTime
    }

    private func rebuildTimeline() {
        browseResumeTask?.cancel()
        isUserBrowsing = false
        manualScrollOffset = 0
        hoveredItemID = nil
        previousFocalIndex = nil
        allowAnimatedScroll = false
        hasSnappedInitialScroll = false
        autoScrollY = 0
        itemFrames = [:]
        if let lyrics = music.lyrics {
            items = MacLyricTimeline.build(
                lines: lyrics.lines.map(MacLyricSourceLine.init(from:)),
                synced: lyrics.synced
            )
        } else {
            items = []
        }
    }

    /** Prevents furigana/translation row-height changes from triggering a full scroll-from-top animation. */
    private func pinScrollDuringReflow() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            allowAnimatedScroll = false
            previousFocalIndex = nil
        }
    }

    private func runSyncLoop() async {
        while !Task.isCancelled {
            refreshSnapshot(animatedScroll: true)
            guard isActiveSurface, music.playing, let lyrics = music.lyrics, lyrics.synced else { break }

            let currentTime = resolvedPlaybackTime()
            let playbackRate = max(Double(music.playbackRate), 0.25)
            let sleepDuration: Double
            if let nextBoundary = snapshot.nextTransitionTime {
                let rawDelay = max((nextBoundary - currentTime) / playbackRate, 0)
                sleepDuration = min(
                    max(rawDelay + 0.004, MacLyricsAnimationSpec.timelineMinSleepSeconds),
                    MacLyricsAnimationSpec.timelineCapSleepSeconds
                )
            } else {
                sleepDuration = MacLyricsAnimationSpec.timelineCapSleepSeconds
            }
            try? await Task.sleep(for: .seconds(sleepDuration))
        }
    }

    private func refreshSnapshot(animatedScroll: Bool) {
        guard let lyrics = music.lyrics, !items.isEmpty else {
            snapshot = .empty
            return
        }
        let nextSnapshot = MacLyricPlaybackSnapshot.evaluate(
            items: items,
            synced: lyrics.synced,
            playbackTime: resolvedPlaybackTime()
        )
        let focalChanged = nextSnapshot.focalItemIndex != snapshot.focalItemIndex
        let oldFocal = snapshot.focalItemIndex
        snapshot = nextSnapshot

        if focalChanged && !isUserBrowsing {
            let shouldAnimate = animatedScroll && hasSnappedInitialScroll && !itemFrames.isEmpty
            previousFocalIndex = shouldAnimate ? oldFocal : nil
            syncAutoScrollTarget(animated: shouldAnimate)
        } else if (!animatedScroll || !hasSnappedInitialScroll) && !isUserBrowsing {
            syncAutoScrollTarget(animated: false)
        }
    }

    private func idealScrollY(for itemIndex: Int) -> CGFloat? {
        guard itemIndex >= 0, itemIndex < items.count, viewportSize.height > 0 else { return nil }
        let itemID = items[itemIndex].id
        guard let frame = itemFrames[itemID] else { return nil }
        return frame.midY - viewportSize.height * style.anchorFraction
    }

    private func syncAutoScrollTarget(animated: Bool) {
        guard let lyrics = music.lyrics, lyrics.synced else {
            allowAnimatedScroll = false
            autoScrollY = 0
            return
        }
        guard let focalIndex = snapshot.focalItemIndex, let target = idealScrollY(for: focalIndex) else { return }
        hasSnappedInitialScroll = true
        if animated {
            allowAnimatedScroll = true
            autoScrollY = target
        } else {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                allowAnimatedScroll = false
                previousFocalIndex = nil
                autoScrollY = target
            }
        }
    }

    private func scrollBounds(synced: Bool) -> (minTotal: CGFloat, maxTotal: CGFloat) {
        let firstAnchor = synced ? (idealScrollY(for: 0) ?? 0) : 0
        let lastAnchor = synced ? (idealScrollY(for: max(items.count - 1, 0)) ?? 0) : 0
        let minTotal = min(0, firstAnchor)
        let naturalMax = max(0, contentHeight - viewportSize.height)
        let maxTotal = max(minTotal, max(naturalMax, lastAnchor))
        return (minTotal, maxTotal)
    }

    private func handleScrollWheel(deltaY: CGFloat, isDiscrete: Bool, isEnded: Bool, synced: Bool) {
        guard !items.isEmpty, viewportSize.height > 0 else { return }
        let (minTotal, maxTotal) = scrollBounds(synced: synced)
        let minManual = minTotal - autoScrollY
        let maxManual = maxTotal - autoScrollY

        let deltaOffset = -deltaY
        var proposed = manualScrollOffset + deltaOffset
        if !isDiscrete {
            if proposed < minManual {
                let excess = proposed - minManual
                proposed = minManual + excess * MacLyricsAnimationSpec.rubberBandFactor
            } else if proposed > maxManual {
                let excess = proposed - maxManual
                proposed = maxManual + excess * MacLyricsAnimationSpec.rubberBandFactor
            }
        } else {
            proposed = min(max(proposed, minManual), maxManual)
        }

        manualScrollOffset = proposed
        isUserBrowsing = true

        if isEnded && (manualScrollOffset < minManual || manualScrollOffset > maxManual) {
            let clamped = min(max(manualScrollOffset, minManual), maxManual)
            withAnimation(.spring(duration: 0.42, bounce: 0.16)) {
                manualScrollOffset = clamped
            }
        }

        scheduleBrowseResume(synced: synced)
    }

    private func scheduleBrowseResume(synced: Bool) {
        browseResumeTask?.cancel()
        guard synced else { return }
        browseResumeTask = Task {
            try? await Task.sleep(for: .seconds(MacLyricsAnimationSpec.manualBrowseResumeDelaySeconds))
            guard !Task.isCancelled else { return }
            withAnimation(.spring(duration: 0.62, bounce: 0.12)) {
                isUserBrowsing = false
                manualScrollOffset = 0
                previousFocalIndex = nil
                syncAutoScrollTarget(animated: true)
            }
        }
    }

    private func handleTap(on item: MacLyricItem, synced: Bool) {
        guard synced, case .line(let payload) = item.kind, let time = payload.start else { return }
        browseResumeTask?.cancel()
        pendingSeek = (
            time: time,
            expiresAt: Date().addingTimeInterval(MacLyricsAnimationSpec.seekOverrideDurationSeconds)
        )
        withAnimation(.spring(duration: 0.54, bounce: 0.12)) {
            isUserBrowsing = false
            manualScrollOffset = 0
            previousFocalIndex = nil
        }
        music.seek(to: time)
        refreshSnapshot(animatedScroll: true)
    }
}

/** Renders a single lyric line or collapsing interlude with hover unblur, word sweep, and ruby readings. */
private struct MacAppleMusicLyricRow: View {
    let item: MacLyricItem
    let style: MacAppleMusicLyricsView.Style
    let readingStyle: JapaneseLyricReading
    let showTranslation: Bool
    let isSynced: Bool
    let isActive: Bool
    let isTrailingGlow: Bool
    let isFocal: Bool
    let isPast: Bool
    let blurDistance: Int
    let isUserBrowsing: Bool
    let isHovered: Bool
    let isPlaying: Bool
    let isActiveSurface: Bool
    let playbackTimeProvider: () -> Double
    let onHoverChanged: (Bool) -> Void
    let onTapLine: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct VisualState: Equatable {
        let isActive: Bool
        let isFocal: Bool
        let isHovered: Bool
        let isUserBrowsing: Bool
        let blurDistance: Int
    }

    var body: some View {
        switch item.kind {
        case .interlude(let start, let end):
            MacAppleMusicInterludeDots(
                start: start,
                end: end,
                isActive: isActive,
                isPlaying: isPlaying,
                isActiveSurface: isActiveSurface,
                dotSize: style.interludeDotSize,
                playbackTimeProvider: playbackTimeProvider
            )
            .padding(.horizontal, style.horizontalPadding)
            .padding(.vertical, isActive ? style.lineSpacing * 0.45 : 0)
            .animation(.spring(duration: 0.48, bounce: 0.14), value: isActive)

        case .line(let payload):
            lyricLineRow(payload: payload)
        }
    }

    private func lyricLineRow(payload: MacLyricLinePayload) -> some View {
        let visualState = VisualState(
            isActive: isActive,
            isFocal: isFocal,
            isHovered: isHovered,
            isUserBrowsing: isUserBrowsing,
            blurDistance: blurDistance
        )

        let highlighted = isActive || isFocal
        let blurRadius = MacLyricBlurMetrics.blurRadius(
            distance: blurDistance,
            maxBlur: style.maxBlur,
            isSynced: isSynced,
            isUserBrowsing: isUserBrowsing,
            isHovered: isHovered
        )

        let lineOpacity: Double = {
            if !isSynced { return isHovered ? 1.0 : MacLyricsAnimationSpec.unsyncedLineOpacity }
            if highlighted { return 1.0 }
            if isHovered { return MacLyricsAnimationSpec.hoveredLineOpacity }
            return isPast ? MacLyricsAnimationSpec.pastLineOpacity : MacLyricsAnimationSpec.upcomingLineOpacity
        }()

        let scaleValue: CGFloat = (isSynced && !highlighted) ? style.inactiveScale : 1.0
        let alignment: HorizontalAlignment = payload.duet ? .trailing : .leading
        let scaleAnchor: UnitPoint = payload.duet ? .trailing : .leading

        let rubyPieces = (readingStyle != .off && payload.ruby.map(\.text).joined() == payload.text)
            ? payload.ruby
            : []
        let alignedRubySpans: [MacLyricRubyWordAligner.AlignedSpan]? = (!rubyPieces.isEmpty && !payload.mainWords.isEmpty)
            ? MacLyricRubyWordAligner.align(text: payload.text, ruby: rubyPieces, words: payload.mainWords)
            : nil
        let showFallbackLineKana = (rubyPieces.isEmpty || (!payload.mainWords.isEmpty && alignedRubySpans == nil))
            && readingStyle != .off
            && !(payload.katakana ?? "").isEmpty

        let useWordTimeline = isSynced && (isActive || isFocal || isTrailingGlow) && !payload.mainWords.isEmpty

        return VStack(alignment: alignment, spacing: 5) {
            if showFallbackLineKana, let katakana = payload.katakana {
                Text(readingStyle.text(katakana))
                    .font(.system(size: style.kanaSize + 1, weight: .semibold))
                    .foregroundStyle(.white.opacity(lineOpacity * 0.78))
            }

            mainLineContent(
                payload: payload,
                rubyPieces: rubyPieces,
                alignedRubySpans: alignedRubySpans,
                useWordTimeline: useWordTimeline,
                lineOpacity: lineOpacity
            )

            if isSynced && (isActive || isTrailingGlow) && !payload.backgroundWords.isEmpty {
                backgroundVocalLine(words: payload.backgroundWords)
            }

            if showTranslation, !payload.text.isEmpty, let translation = payload.translation, !translation.isEmpty {
                Text(translation)
                    .font(.system(size: style.translationSize, weight: .semibold))
                    .foregroundStyle(.white.opacity(highlighted ? 0.72 : (isHovered ? 0.65 : lineOpacity * 0.75)))
            }
        }
        .multilineTextAlignment(payload.duet ? .trailing : .leading)
        .scaleEffect(scaleValue, anchor: scaleAnchor)
        .frame(maxWidth: .infinity, alignment: payload.duet ? .trailing : .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(.white.opacity(isHovered ? 0.085 : 0))
        )
        .padding(.horizontal, max(style.horizontalPadding - 10, 0))
        .padding(.vertical, max(style.lineSpacing * 0.5 - 6, 2))
        .blur(radius: blurRadius > 0.05 ? blurRadius : 0)
        .animation(.spring(duration: 0.52, bounce: 0.10), value: visualState)
        .contentShape(.rect)
        .onHover(perform: onHoverChanged)
        .onTapGesture(perform: onTapLine)
        .modifier(MacLyricLinkPointer(enabled: isSynced && payload.start != nil))
    }

    @ViewBuilder
    private func mainLineContent(
        payload: MacLyricLinePayload,
        rubyPieces: [MacLyricRubyInput],
        alignedRubySpans: [MacLyricRubyWordAligner.AlignedSpan]?,
        useWordTimeline: Bool,
        lineOpacity: Double
    ) -> some View {
        let baseFont = Font.system(size: style.fontSize, weight: .heavy)
        let effectiveLineEnd = payload.end ?? payload.mainWords.last.map { $0.start + $0.duration }
        let exitOpacity = isHovered ? MacLyricsAnimationSpec.hoveredLineOpacity : MacLyricsAnimationSpec.pastLineOpacity

        if useWordTimeline {
            let hasInlineRuby = alignedRubySpans != nil
            TimelineView(.animation(minimumInterval: 1 / 60, paused: !isActiveSurface || !isPlaying)) { _ in
                wordTimedText(payload: payload, alignedRubySpans: alignedRubySpans)
                    .font(baseFont)
                    .foregroundStyle(.white)
                    .lineSpacing(hasInlineRuby ? style.kanaSize + 4 : 0)
                    .padding(.top, hasInlineRuby ? style.kanaSize + 4 : 0)
                    .textRenderer(
                        MacAppleMusicLyricRenderer(
                            playbackTime: playbackTimeProvider(),
                            lineEnd: effectiveLineEnd,
                            unsungOpacity: MacLyricsAnimationSpec.upcomingLineOpacity,
                            exitTargetOpacity: exitOpacity,
                            exitFadeDuration: MacLyricsAnimationSpec.activePostFadeGraceSeconds,
                            maxLift: style.maxLift,
                            featherWidth: style.featherWidth,
                            glowRadius: style.glowRadius,
                            hasRuby: hasInlineRuby,
                            kanaSize: style.kanaSize,
                            rubyOpacity: 0.78,
                            reduceMotion: reduceMotion || !isActiveSurface
                        )
                    )
            }
            .transition(.identity)
        } else {
            let hasInlineRuby = !rubyPieces.isEmpty
            staticLineText(payload: payload, rubyPieces: rubyPieces)
                .font(baseFont)
                .foregroundStyle(.white.opacity(lineOpacity))
                .modifier(RubyLayout(on: hasInlineRuby, kanaSize: style.kanaSize, opacity: 0.78, color: .white.opacity(lineOpacity)))
                .shadow(
                    color: (isSynced && isActive) ? .white.opacity(MacLyricsAnimationSpec.lineGlowOpacity) : .clear,
                    radius: (isSynced && isActive) ? 10 : 0
                )
                .transition(.identity)
        }
    }

    private func backgroundVocalLine(words: [MacLyricWordSegment]) -> some View {
        let backingEnd = words.last.map { $0.start + $0.duration }
        let exitOpacity = (isHovered ? MacLyricsAnimationSpec.hoveredLineOpacity : MacLyricsAnimationSpec.pastLineOpacity) * 0.34
        return TimelineView(.animation(minimumInterval: 1 / 60, paused: !isActiveSurface || !isPlaying)) { _ in
            words.reduce(Text("")) { combined, segment in
                combined + Text(segment.text).customAttribute(
                    MacLyricWordMark(wordIndex: segment.wordIndex, start: segment.start, duration: segment.duration)
                )
            }
            .font(.system(size: style.backgroundVocalSize, weight: .semibold))
            .foregroundStyle(.white)
            .textRenderer(
                MacAppleMusicLyricRenderer(
                    playbackTime: playbackTimeProvider(),
                    lineEnd: backingEnd,
                    unsungOpacity: MacLyricsAnimationSpec.upcomingLineOpacity * 0.34,
                    exitTargetOpacity: exitOpacity,
                    exitFadeDuration: MacLyricsAnimationSpec.activePostFadeGraceSeconds,
                    maxLift: style.maxLift * 0.65,
                    featherWidth: style.featherWidth * 0.75,
                    glowRadius: style.glowRadius * 0.7,
                    hasRuby: false,
                    kanaSize: style.kanaSize,
                    rubyOpacity: 0,
                    reduceMotion: reduceMotion || !isActiveSurface
                )
            )
            .opacity(0.84)
        }
        .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .leading)))
    }

    private func wordTimedText(
        payload: MacLyricLinePayload,
        alignedRubySpans: [MacLyricRubyWordAligner.AlignedSpan]?
    ) -> Text {
        if let spans = alignedRubySpans {
            return spans.reduce(Text("")) { combined, span in
                var piece = Text(span.text)
                if let rubyId = span.rubyId, let kana = span.kana {
                    piece = piece.customAttribute(RubyMark(id: rubyId, kana: readingStyle.text(kana)))
                }
                if let wordIndex = span.wordIndex, wordIndex < payload.mainWords.count {
                    let word = payload.mainWords[wordIndex]
                    piece = piece.customAttribute(
                        MacLyricWordMark(wordIndex: word.wordIndex, start: word.start, duration: word.duration)
                    )
                }
                return combined + piece
            }
        }

        return payload.mainWords.reduce(Text("")) { combined, segment in
            combined + Text(segment.text).customAttribute(
                MacLyricWordMark(wordIndex: segment.wordIndex, start: segment.start, duration: segment.duration)
            )
        }
    }

    private func staticLineText(payload: MacLyricLinePayload, rubyPieces: [MacLyricRubyInput]) -> Text {
        guard !rubyPieces.isEmpty else {
            return Text(payload.text.isEmpty ? "♪" : payload.text)
        }
        return rubyPieces.enumerated().reduce(Text("")) { combined, entry in
            let (index, piece) = entry
            if let kana = piece.kana {
                return combined + Text(piece.text).customAttribute(RubyMark(id: index, kana: readingStyle.text(kana)))
            }
            return combined + Text(piece.text)
        }
    }
}

private struct MacLyricLinkPointer: ViewModifier {
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.pointerStyle(.link)
        } else {
            content
        }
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
                MacLyricsAmbientBackdrop(
                    coverId: music.current?.coverId,
                    baseTint: tint,
                    isPlaying: music.playing,
                    scrimOpacity: 0.38
                )
                if let t = music.current {
                    Color.clear
                        .frame(width: g.size.width * 0.5, height: g.size.height)
                        .overlay { CoverArt(id: t.coverId, radius: 0, maxPixel: 1400).aspectRatio(1, contentMode: .fill) }
                        .clipped()
                        .mask { LinearGradient(stops: [.init(color: .black, location: 0.35), .init(color: .black.opacity(0.6), location: 0.65), .init(color: .black.opacity(0.18), location: 0.85), .init(color: .clear, location: 1)], startPoint: .leading, endPoint: .trailing) }
                }
                MacAppleMusicLyricsView(
                    style: .stage,
                    readingStyle: style,
                    showTranslation: translate,
                    isActiveSurface: true
                )
                .padding(.leading, g.size.width * 0.44)
                .padding(.trailing, 42)
                .padding(.top, 16)
                .padding(.bottom, 64)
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
