import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

enum TrackListKind: Hashable { case all, recent, favorites, lossless, played, top }

enum AudioFormatFilter: String, CaseIterable, Identifiable {
    case all = "全部"
    case hiRes = "高解析度"
    case lossless = "無損"
    case flac = "FLAC"
    case alac = "ALAC"
    case pcm = "WAV / AIFF"
    case dsd = "DSD"

    var id: Self { self }

    func matches(codec: String, bitDepth: Int, sampleRate: Int) -> Bool {
        let c = codec.uppercased()
        switch self {
        case .all: return true
        case .hiRes: return isHiResAudio(codec: codec, bitDepth: bitDepth, sampleRate: sampleRate)
        case .lossless: return isLosslessCodec(codec)
        case .flac: return c.contains("FLAC")
        case .alac: return c.contains("ALAC")
        case .pcm: return c.contains("WAV") || c.contains("AIF") || c.contains("PCM")
        case .dsd: return c.contains("DSD") || c.contains("DSF")
        }
    }
}

private enum MusicFilter: String, CaseIterable {
    case all = "全部"
    case albums = "專輯"
    case artists = "演出者"
    case playlists = "播放清單"
}

/** A track's or album's cover, with a note when there is none. */
struct CoverArt: View {
    let id: String?
    var radius: CGFloat = 10
    var maxPixel = 600
    var body: some View {
        Color.placeholder.aspectRatio(1, contentMode: .fit)
            .overlay {
                if id == nil {
                    Image(systemName: "music.note")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                } else {
                    RemoteImage(url: Api.coverURL(id), maxPixel: maxPixel)
                }
            }
            .clipShape(.rect(cornerRadius: radius))
    }
}

// MARK: - Main Music Screen

struct MusicScreen: View {
    @AppStorage("music.filter") private var filterRaw = MusicFilter.all.rawValue
    @State private var music = Music.shared
    @State private var cache = MusicCache.shared
    @State private var error: String?
    @State private var q = ""
    @State private var trackResults: [Track]?
    @State private var creatingPlaylist = false
    @State private var newPlaylistName = ""
    @State private var importingMusic = false

    private var filter: MusicFilter { MusicFilter(rawValue: filterRaw) ?? .all }
    private var indexing: Bool { (cache.summary?.pending ?? 0) > 0 || cache.summary?.scanning == true }
    private var albums: [MusicAlbum] { cache.albums }
    private var artists: [MusicArtist] { cache.artists }
    private var allTracks: [Track] { cache.tracks }

    var body: some View {
        Group {
            if let results = trackResults {
                searchResultsView(results)
            } else {
                // One scroll view under one title row for every filter: switching only swaps what is below it,
                // so the title and buttons stay put.
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        musicHeader
                        if let error, albums.isEmpty && allTracks.isEmpty {
                            ContentUnavailableView {
                                Label("無法載入音樂", systemImage: "exclamationmark.triangle")
                            } description: {
                                Text(error)
                            } actions: {
                                Button("重試") { Task { await load() } }
                            }
                            .containerRelativeFrame(.vertical) { h, _ in h * 0.7 }
                        } else if cache.summary?.tracks == 0, indexing {
                            let n = cache.summary?.pending ?? 0
                            EmptyState(icon: "waveform", title: "正在索引音樂", message: n > 0 ? "已找到 \(n) 首歌曲，讀取完標籤就會出現在這裡。" : "正在儲存空間中尋找音檔…")
                                .containerRelativeFrame(.vertical) { h, _ in h * 0.7 }
                        } else if cache.summary?.tracks == 0 {
                            EmptyState(icon: "music.note", title: "沒有音樂", message: "從右上角選擇音樂所在的儲存空間，裡面的音檔會自動索引。")
                                .containerRelativeFrame(.vertical) { h, _ in h * 0.7 }
                        } else {
                            switch filter {
                            case .all: homeView
                            case .albums:
                                AlbumTwoColumnGrid(albums: albums.sorted { $0.addedAt > $1.addedAt })
                                    .padding(.horizontal, 16)
                                    .padding(.bottom, 32)
                            case .artists: artistGrid
                            case .playlists: playlistList
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("音樂")
        #if os(iOS)
        // As in Apple Music: a real bar with the large title inline beside the buttons. Keeping the system bar
        // (not a hand-drawn row) is what lets a pushed page's back button appear in place and the buttons
        // cross-fade, instead of the whole bar sliding in with the page. Searching music is the Search tab's job.
        .toolbarTitleDisplayMode(.inlineLarge)
        .toolbar { musicBar }
        #else
        .searchable(text: $q, prompt: LibScope.music.isAll ? "搜尋歌曲、專輯和演出者" : "在 \(LibScope.music.libs.count) 個儲存空間中搜尋")
        .toolbar { musicToolbar }
        #endif
        .reloadable { await rescanAndLoad() }
        .onChange(of: LibScope.music.libs) {
            cache.albumDetails = [:]; cache.artistDetails = [:]
            Task { await rescanAndLoad(); await runSearch() }
        }
        .task {
            guard cache.summary == nil || albums.isEmpty else { return }
            if cache.summary == nil { await Api.$storedOnly.withValue(true) { await load() } } // last visit's lists, at once
            await rescanAndLoad()
        }
        // Listening changes while the app runs, so 最近播放 and 最常播放 are fetched each time the page shows.
        .task { await loadPlays() }
        // While songs are being indexed, keep refreshing so they appear as they are read.
        // shortcut: a track whose index job failed stays pending, so this keeps polling while the page is open; count only queued jobs if that bites.
        .task(id: indexing) {
            while indexing, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                await load()
            }
        }
        .task(id: q) { await runSearch() }
        .fileImporter(isPresented: $importingMusic, allowedContentTypes: musicUploadTypes, allowsMultipleSelection: true) { r in
            if case .success(let urls) = r { Task { await uploadMusic(urls) } }
        }
        .alert("新播放清單", isPresented: $creatingPlaylist) {
            TextField("名稱", text: $newPlaylistName)
            Button("建立") {
                let n = newPlaylistName.trimmingCharacters(in: .whitespaces)
                guard !n.isEmpty else { return }
                Task {
                    await attempt {
                        _ = try await Api.createPlaylist(n)
                        cache.playlists = (try? await Api.playlists()) ?? cache.playlists
                        Toast.shared.show("已建立「\(n)」")
                    }
                }
            }
            Button("取消", role: .cancel) {}
        }
    }

    private var sourceMenu: some View {
        Menu { LibScopeSection(scope: LibScope.music, unit: "首") } label: {
            Image(systemName: LibScope.music.isAll ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
        }
        .accessibilityLabel("音樂來源")
    }

    private var modePicker: some View {
        Picker("檢視", selection: $filterRaw) {
            ForEach(MusicFilter.allCases, id: \.rawValue) { f in
                Text(f.rawValue).tag(f.rawValue)
            }
        }
        .pickerStyle(.segmented)
    }

    /** The filter chips (iOS) and the chosen music source, at the top of the page under the bar. */
    private var musicHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            #if os(iOS)
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(MusicFilter.allCases, id: \.self) { f in filterChip(f) }
                }
                .buttonBorderShape(.capsule)
                .padding(.horizontal, TitleRow.margin)
            }
            .scrollIndicators(.hidden)
            #endif
        }
        .padding(.bottom, 16)
    }

    @ViewBuilder private func filterChip(_ f: MusicFilter) -> some View {
        if f == filter {
            Button(f.rawValue) { filterRaw = f.rawValue }.buttonStyle(.borderedProminent)
        } else {
            Button(f.rawValue) { filterRaw = f.rawValue }.buttonStyle(.bordered).tint(.secondary)
        }
    }

    #if os(iOS)
    /** The bar's buttons, grouped as Apple Music's: source and new playlist share a glass capsule, account apart. */
    @ToolbarContentBuilder private var musicBar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            if !LibScope.music.offered.isEmpty { sourceMenu.tint(.primary) }
            Button { newPlaylistName = ""; creatingPlaylist = true } label: { Image(systemName: "text.badge.plus") }
                .tint(.primary)
                .accessibilityLabel("新增播放清單")
            if cache.summary?.uploadLib != nil {
                Button { importingMusic = true } label: { Image(systemName: "square.and.arrow.up") }
                    .tint(.primary)
                    .accessibilityLabel("上傳音樂")
            }
        }
        if #available(iOS 26, *) { ToolbarSpacer(.fixed, placement: .topBarTrailing) }
        ToolbarItem(placement: .topBarTrailing) { AccountButton().tint(.primary) }
    }
    #endif

    @ToolbarContentBuilder private var musicToolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            modePicker.frame(maxWidth: 180)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if !LibScope.music.offered.isEmpty {
                sourceMenu.tint(.primary)
            }
            Button { newPlaylistName = ""; creatingPlaylist = true } label: {
                Image(systemName: "text.badge.plus")
            }
            .tint(.primary)
            .accessibilityLabel("新增播放清單")
            if cache.summary?.uploadLib != nil {
                Button { importingMusic = true } label: { Image(systemName: "square.and.arrow.up") }
                    .tint(.primary)
                    .accessibilityLabel("上傳音樂")
            }
            AccountButton()
                .tint(.primary)
        }
    }

    // MARK: - Filtered views

    private var artistGrid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 158), spacing: 14)], spacing: 20) {
            ForEach(artists) { a in
                NavigationLink(value: Route.musicArtist(a.id)) { ArtistPortraitCard(artist: a) }
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 32)
    }

    @ViewBuilder private var playlistList: some View {
        if cache.playlists.isEmpty {
            EmptyState(icon: "music.note.list", title: "沒有播放清單", message: "")
                .containerRelativeFrame(.vertical) { h, _ in h * 0.6 }
        } else {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(cache.playlists.sorted { $0.updatedAt > $1.updatedAt }) { p in
                    NavigationLink(value: Route.playlist(p.id)) {
                        PlaylistRow(p: p).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 32)
        }
    }

    /** A two-column shortcut tile: artwork on the left, the name beside it. */
    private func shortcut(_ title: String, route: Route, @ViewBuilder art: () -> some View) -> some View {
        NavigationLink(value: route) {
            HStack(spacing: 10) {
                art().frame(width: 52, height: 52).clipped()
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
                Spacer(minLength: 0)
            }
            .background(.fill.tertiary)
            .clipShape(.rect(cornerRadius: 6))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func symbolTile(_ symbol: String) -> some View {
        Rectangle().fill(Color.accent.gradient)
            .overlay { Image(systemName: symbol).font(.title3.weight(.semibold)).foregroundStyle(.white) }
    }

    // MARK: - 全部 View

    private var homeView: some View {
        let byId = Dictionary(albums.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let recentAlbums = albums.sorted { $0.addedAt > $1.addedAt }
        let playedAlbums = albumsOf(cache.recentPlays, byId)
        let shortcutAlbums = Array((playedAlbums + recentAlbums.filter { a in !playedAlbums.contains { $0.id == a.id } }).prefix(5))
        let mixes = dailyMixes()
        let radios = artistRadios()

        return VStack(alignment: .leading, spacing: 30) {
                LazyVGrid(columns: [GridItem(spacing: 8), GridItem(spacing: 8)], spacing: 8) {
                    shortcut("喜好項目", route: .musicTracks(.favorites)) { symbolTile("star.fill") }
                    shortcut("高解析度與無損", route: .musicTracks(.lossless)) { symbolTile("waveform") }
                    shortcut("歌曲", route: .musicTracks(.all)) { symbolTile("music.note") }
                    ForEach(shortcutAlbums) { a in
                        shortcut(a.title, route: .musicAlbum(a.id)) { CoverArt(id: a.coverId, radius: 0, maxPixel: 160) }
                    }
                }
                .padding(.horizontal, 16)

                if !mixes.isEmpty {
                    homeShelf("為你精選") {
                        ForEach(Array(mixes.enumerated()), id: \.offset) { i, mix in
                            MixCard(number: i + 1, tracks: mix) { cover in playStation(mix, first: cover) }
                        }
                    }
                }

                if !radios.isEmpty {
                    homeShelf("演出者電台") {
                        ForEach(radios, id: \.artist.id) { radio in
                            ArtistRadioCard(artist: radio.artist, related: radio.related) { playStation(radio.tracks, first: radio.artist.coverId) }
                        }
                    }
                }

                if !playedAlbums.isEmpty {
                    homeShelf("最近播放", route: .musicTracks(.played)) {
                        ForEach(playedAlbums.prefix(12)) { a in AlbumTile(album: a, size: 120, kind: true) }
                    }
                }

                if !cache.topPlays.isEmpty {
                    homeShelf("最常播放") {
                        NavigationLink(value: Route.musicTracks(.top)) {
                            VStack(alignment: .leading, spacing: 6) {
                                RoundedRectangle(cornerRadius: 12).fill(Color.accent.gradient)
                                    .frame(width: 158, height: 158)
                                    .overlay {
                                        VStack(spacing: 6) {
                                            Text("前 50").font(.title.bold())
                                            Rectangle().fill(.white.opacity(0.6)).frame(width: 90, height: 1)
                                            Text("本月").font(.caption.bold())
                                        }
                                        .foregroundStyle(.white)
                                    }
                                Text("本月播放次數最多的歌曲").font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                            }
                            .frame(width: 158, alignment: .leading)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        ForEach(albumsOf(cache.topPlays, byId).prefix(8)) { a in AlbumTile(album: a, size: 158, kind: false) }
                    }
                }

                if !recentAlbums.isEmpty {
                    homeShelf("最近加入", route: .musicAlbums) {
                        ForEach(recentAlbums.prefix(12)) { a in AlbumTile(album: a, size: 158, kind: true) }
                    }
                }

                if !artists.isEmpty {
                    homeShelf("演出者", route: .musicArtists) {
                        ForEach(artists.sorted { $0.tracks > $1.tracks }.prefix(12)) { artist in
                            NavigationLink(value: Route.musicArtist(artist.id)) {
                                VStack(spacing: 8) {
                                    CoverArt(id: artist.coverId, radius: 70, maxPixel: 300)
                                        .frame(width: 140, height: 140)
                                        .clipShape(.circle)
                                    Text(artist.name).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                                }
                                .frame(width: 140)
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if !cache.playlists.isEmpty {
                    homeShelf("播放清單", route: .playlists) {
                        ForEach(cache.playlists.sorted { $0.updatedAt > $1.updatedAt }.prefix(12)) { p in
                            NavigationLink(value: Route.playlist(p.id)) {
                                VStack(alignment: .leading, spacing: 6) {
                                    CoverArt(id: p.coverId, radius: 12, maxPixel: 400)
                                        .frame(width: 158, height: 158)
                                        .overlay(alignment: .bottomLeading) {
                                            Text(p.name).font(.title3.bold()).foregroundStyle(.white).lineLimit(2)
                                                .shadow(color: .black.opacity(0.5), radius: 4).padding(10)
                                        }
                                    Text("\(p.tracks) 首").font(.footnote).foregroundStyle(.secondary)
                                }
                                .frame(width: 158, alignment: .leading)
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(.bottom, 32)
    }

    private func homeShelf(_ title: String, route: Route? = nil, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let route {
                NavigationLink(value: route) { MusicSectionHeading(title: title, chevron: true) }.buttonStyle(.plain)
            } else {
                MusicSectionHeading(title: title)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) { content() }.padding(.horizontal, 16)
            }
        }
    }

    /** [first] is the cover's track id: starting there shows the cover already on the device instead of a random song's. */
    private func playStation(_ tracks: [Track], first: String? = nil) {
        music.play(tracks, at: tracks.firstIndex { $0.id == first }, shuffled: true)
        music.showNowPlaying = true
    }

    /** The albums of these tracks, once each, in the tracks' order. */
    private func albumsOf(_ tracks: [Track], _ byId: [String: MusicAlbum]) -> [MusicAlbum] {
        var seen = Set<String>()
        return tracks.compactMap { t in seen.insert(t.albumId).inserted ? byId[t.albumId] : nil }
    }

    /** A track's genre as a mix groups it ("" when untagged). */
    private func genreKey(_ t: Track) -> String { t.genre.trimmingCharacters(in: .whitespaces).lowercased() }

    /**
     * 每日精選: the library's genres, most listened first (then largest), three at most.
     * A mix needs a dozen songs so it plays a while.
     */
    private func dailyMixes() -> [[Track]] {
        let groups = Dictionary(grouping: allTracks.filter { !genreKey($0).isEmpty }, by: genreKey).filter { $0.value.count >= 12 }
        let listens = Dictionary(cache.topPlays.map { (genreKey($0), 1) }, uniquingKeysWith: +)
        return groups.sorted { (listens[$0.key, default: 0], $0.value.count) > (listens[$1.key, default: 0], $1.value.count) }
            .prefix(3).map(\.value)
    }

    /** 演出者電台: the most played artists (then those with most songs), each with artists of the same genre. */
    private func artistRadios() -> [(artist: MusicArtist, related: [MusicArtist], tracks: [Track])] {
        let byArtist = Dictionary(grouping: allTracks, by: \.artistId)
        let mainGenre = byArtist.mapValues { tracks in
            Dictionary(tracks.map { (genreKey($0), 1) }, uniquingKeysWith: +).filter { !$0.key.isEmpty }.max { $0.value < $1.value }?.key
        }
        let plays = Dictionary(cache.topPlays.map { ($0.artistId, 1) }, uniquingKeysWith: +)
        let ranked = artists.filter { byArtist[$0.id] != nil }
            .sorted { (plays[$0.id, default: 0], $0.tracks) > (plays[$1.id, default: 0], $1.tracks) }
        return ranked.prefix(6).map { artist in
            let genre = mainGenre[artist.id] ?? nil
            let related = genre == nil ? [] : ranked.filter { $0.id != artist.id && mainGenre[$0.id] == genre }.prefix(4).map { $0 }
            let tracks = (byArtist[artist.id] ?? []) + related.flatMap { byArtist[$0.id] ?? [] }
            return (artist, Array(related), tracks)
        }
    }

    // MARK: - Search Results

    @ViewBuilder private func searchResultsView(_ results: [Track]) -> some View {
        let trimmed = q.trimmingCharacters(in: .whitespaces).lowercased()
        let matchedAlbums = albums.filter { $0.title.lowercased().contains(trimmed) || $0.artist.lowercased().contains(trimmed) }
        let matchedArtists = artists.filter { $0.name.lowercased().contains(trimmed) }

        if results.isEmpty && matchedAlbums.isEmpty && matchedArtists.isEmpty {
            ContentUnavailableView.search(text: q)
        } else {
            List {
                if !matchedArtists.isEmpty {
                    Section("演出者") {
                        ForEach(matchedArtists.prefix(5)) { a in
                            NavigationLink(value: Route.musicArtist(a.id)) {
                                HStack(spacing: 12) {
                                    CoverArt(id: a.coverId, radius: 22, maxPixel: 160).frame(width: 44, height: 44)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(a.name).lineLimit(1)
                                        Text("演出者 · \(a.albums) 張專輯").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
                if !matchedAlbums.isEmpty {
                    Section("專輯") {
                        ForEach(matchedAlbums.prefix(6)) { a in
                            NavigationLink(value: Route.musicAlbum(a.id)) {
                                HStack(spacing: 12) {
                                    CoverArt(id: a.coverId, radius: 6, maxPixel: 160).frame(width: 44, height: 44)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(a.title).lineLimit(1)
                                        Text("專輯 · \(a.artist)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                            }
                        }
                    }
                }
                if !results.isEmpty {
                    Section("歌曲") {
                        TrackRows(tracks: results)
                    }
                }
            }
            .listStyle(.plain)
        }
    }

    private func runSearch() async {
        let t = q.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { trackResults = nil; return }
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        await attempt { trackResults = try await Api.tracks(q: t) }
    }

    private func loadPlays() async {
        guard cache.summary?.plays == true else { return }
        if let recent = try? await Api.tracks(played: "recent"), recent != cache.recentPlays { cache.recentPlays = recent }
        if let top = try? await Api.tracks(played: "top"), top != cache.topPlays { cache.topPlays = top }
    }

    /** Look again for audio files on the NAS first; the server skips libraries scanned in the last minute. */
    private func rescanAndLoad() async {
        try? await Api.rescan(libs: LibScope.music.libs)
        await load()
    }

    private func load() async {
        do {
            async let s = Api.musicSummary()
            async let a = Api.musicAlbums()
            async let ar = Api.musicArtists()
            async let t = Api.tracks()
            let (sum, albs, arts, trks) = try await (s, a, ar, t)
            // Only what changed: re-laying out every row as a pull-to-refresh ends made the page snap back
            // instead of easing up, since @Observable reports even an equal value.
            let sorted = trks.sorted { $0.addedAt > $1.addedAt }
            if cache.summary != sum { cache.summary = sum }
            LibScope.music.adopt(sum)
            if cache.albums != albs { cache.albums = albs }
            if cache.artists != arts { cache.artists = arts }
            if cache.tracks != sorted { cache.tracks = sorted }
            if error != nil { error = nil }
            await loadPlays()
            if let lists = try? await Api.playlists(), cache.playlists != lists { cache.playlists = lists }
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
        await music.loadFavs()
    }

    /** The web's pickMusicUpload: songs and .lrc lyrics go to the folder the server picks for music. */
    private func uploadMusic(_ urls: [URL]) async {
        await uploadMusicFiles(urls) { await load() }
    }
}

/** Puts audio files where the summary says uploads go, then reloads twice while the NAS reads their tags. */
func uploadMusicFiles(_ urls: [URL], reload: () async -> Void) async {
    guard let lib = MusicCache.shared.summary?.uploadLib else { return }
    let dir = MusicCache.shared.summary?.uploadDir ?? ""
    var done = 0
    for (i, u) in urls.enumerated() {
        Toast.shared.show("正在上傳 \(i + 1) / \(urls.count)：\(u.lastPathComponent)")
        let ok = u.startAccessingSecurityScopedResource()
        defer { if ok { u.stopAccessingSecurityScopedResource() } }
        do {
            _ = try await Api.upload(lib, dir.isEmpty ? u.lastPathComponent : "\(dir)/\(u.lastPathComponent)", file: u, rename: true)
            done += 1
        } catch {
            Toast.shared.show("無法上傳「\(u.lastPathComponent)」：\(error.localizedDescription)")
            return
        }
    }
    guard done > 0 else { return }
    Toast.shared.show("已上傳 \(done) 個檔案，正在讀取歌曲資訊…")
    // The NAS reads tags in the background; look again once it has had a moment.
    for s in [3, 8] {
        try? await Task.sleep(for: .seconds(s))
        await reload()
    }
}

/** Audio files and .lrc lyrics, for the music upload picker. */
let musicUploadTypes: [UTType] = [.audio] + [UTType(filenameExtension: "lrc")].compactMap { $0 }

// MARK: - Apple Music Editorial & Shelf Cards

private struct MusicSectionHeading: View {
    let title: String
    var chevron = false
    var body: some View {
        HStack(spacing: 5) {
            Text(title)
                .font(.title2.bold())
                .foregroundStyle(.primary)
            if chevron {
                Image(systemName: "chevron.right")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 16)
        .contentShape(.rect)
    }
}

/** Apple Music horizontal album shelf (IMG_2873, IMG_2874, IMG_2883). */
private struct AlbumShelf: View {
    let albums: [MusicAlbum]
    var showYear = false
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(albums) { a in
                    NavigationLink(value: Route.musicAlbum(a.id)) {
                        VStack(alignment: .leading, spacing: 6) {
                            CoverArt(id: a.coverId, radius: 10, maxPixel: 400)
                                .frame(width: 158, height: 158)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(a.title)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text(showYear && a.year > 0 ? "\(a.year) 年" : a.artist)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .frame(width: 158, alignment: .leading)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
        }
    }
}

/** Apple Music 2-column square album grid (IMG_2880, IMG_2881). */
private struct AlbumTwoColumnGrid: View {
    let albums: [MusicAlbum]
    private let cols = [GridItem(.adaptive(minimum: 156), spacing: 14)]

    var body: some View {
        LazyVGrid(columns: cols, spacing: 20) {
            ForEach(albums) { a in
                NavigationLink(value: Route.musicAlbum(a.id)) {
                    VStack(alignment: .leading, spacing: 6) {
                        CoverArt(id: a.coverId, radius: 10, maxPixel: 500)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(a.title)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(a.artist)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/** "A、B 等" from the first artists of these tracks, most frequent first. */
private func artistsLine(_ tracks: [Track]) -> String {
    let names = Dictionary(tracks.filter { !$0.artist.isEmpty }.map { ($0.artist, 1) }, uniquingKeysWith: +)
        .sorted { $0.value > $1.value }.map(\.key)
    return names.count <= 2 ? names.joined(separator: "、") : names.prefix(2).joined(separator: "、") + " 等"
}

/** 每日精選 NN: one of the mix's covers, a different one each day. */
private struct MixCard: View {
    let number: Int
    let tracks: [Track]
    let action: (String?) -> Void

    private var cover: String? {
        let covered = tracks.filter(\.hasCover)
        guard !covered.isEmpty else { return nil }
        let day = Calendar.current.ordinality(of: .day, in: .era, for: Date()) ?? 0
        return covered[(day + number) % covered.count].coverId
    }

    var body: some View {
        Button { action(cover) } label: {
            VStack(alignment: .leading, spacing: 6) {
                CoverArt(id: cover, radius: 12, maxPixel: 400)
                    .frame(width: 158, height: 158)
                    .overlay(alignment: .bottomLeading) {
                        HStack(spacing: 6) {
                            Text("每日精選")
                            Text(String(format: "%02d", number)).monospacedDigit()
                        }
                        .font(.subheadline.bold())
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.regularMaterial, in: .capsule)
                        .padding(8)
                    }
                Text(artistsLine(tracks)).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
            }
            .frame(width: 158, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/** An artist's radio: the artist's portrait between two related artists, named at the bottom. */
private struct ArtistRadioCard: View {
    let artist: MusicArtist
    let related: [MusicArtist]
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                ZStack {
                    Rectangle().fill(.fill.tertiary)
                    HStack(spacing: -22) {
                        if let left = related.first { portrait(left.coverId, size: 54) }
                        portrait(artist.coverId, size: 84).zIndex(1)
                        if related.count > 1 { portrait(related[1].coverId, size: 54) }
                    }
                    .offset(y: -12)
                    VStack(alignment: .leading) {
                        Text("電台").font(.caption2.bold()).foregroundStyle(.secondary)
                        Spacer()
                        Text(artist.name).font(.headline).foregroundStyle(.primary).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                }
                .frame(width: 158, height: 158)
                .clipShape(.rect(cornerRadius: 12))
                if !related.isEmpty {
                    Text(related.prefix(3).map(\.name).joined(separator: "、")).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            .frame(width: 158, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func portrait(_ cover: String?, size: CGFloat) -> some View {
        CoverArt(id: cover, radius: size / 2, maxPixel: 200)
            .frame(width: size, height: size)
            .clipShape(.circle)
            .overlay(Circle().stroke(.background, lineWidth: 2))
    }
}

/** An album in a home shelf; [kind] puts 專輯 above the title, as a shelf mixing kinds would. */
private struct AlbumTile: View {
    let album: MusicAlbum
    let size: CGFloat
    let kind: Bool

    var body: some View {
        NavigationLink(value: Route.musicAlbum(album.id)) {
            VStack(alignment: .leading, spacing: 6) {
                CoverArt(id: album.coverId, radius: 10, maxPixel: 400).frame(width: size, height: size)
                VStack(alignment: .leading, spacing: 2) {
                    if kind { Text("專輯").font(.caption).foregroundStyle(.secondary) }
                    Text(album.title).font(.subheadline.weight(.medium)).foregroundStyle(.primary).lineLimit(1)
                    Text(album.artist).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(width: size, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/** Apple Music "喜愛的藝人" card with circular portrait inside square backdrop (IMG_2878). */
private struct ArtistPortraitCard: View {
    let artist: MusicArtist
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                Color.card
                CoverArt(id: artist.coverId, radius: 64, maxPixel: 300)
                    .frame(width: 112, height: 112)
                    .clipShape(.circle)
                    .shadow(color: .black.opacity(0.25), radius: 8, y: 4)
            }
            .frame(width: 158, height: 158)
            .clipShape(.rect(cornerRadius: 12))

            VStack(alignment: .leading, spacing: 2) {
                Text(artist.name)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text("\(artist.albums) 張專輯 · \(artist.tracks) 首")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(width: 158, alignment: .leading)
        .contentShape(.rect)
    }
}

// MARK: - All Albums Screen (資料庫 → 專輯)

struct MusicAlbumsScreen: View {
    enum Sort: String, CaseIterable {
        case recent = "最近加入"
        case title = "標題"
        case artist = "演出者"
    }

    @State private var cache = MusicCache.shared
    @AppStorage("music.sort.albums") private var sort = Sort.recent
    @State private var formatFilter: AudioFormatFilter = .all
    @State private var q = ""

    private var availableFilters: [AudioFormatFilter] {
        AudioFormatFilter.allCases.filter { f in
            f == .all || cache.albums.contains { f.matches(codec: $0.codec, bitDepth: $0.bitDepth, sampleRate: $0.sampleRate) }
        }
    }

    private var shown: [MusicAlbum] {
        var list = cache.albums
        if formatFilter != .all {
            list = list.filter { formatFilter.matches(codec: $0.codec, bitDepth: $0.bitDepth, sampleRate: $0.sampleRate) }
        }
        let trimmed = q.trimmingCharacters(in: .whitespaces).lowercased()
        if !trimmed.isEmpty {
            list = list.filter { $0.title.lowercased().contains(trimmed) || $0.artist.lowercased().contains(trimmed) }
        }
        switch sort {
        case .recent: return list.sorted { $0.addedAt > $1.addedAt }
        case .title: return list.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .artist: return list.sorted { $0.artist.localizedStandardCompare($1.artist) == .orderedAscending }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if availableFilters.count > 1 {
                    FormatFilterBar(options: availableFilters, selection: $formatFilter)
                }
                AlbumTwoColumnGrid(albums: shown)
                    .padding(.horizontal, 20) // Apple Music's margin
            }
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .overlay {
            if shown.isEmpty {
                if !q.isEmpty { ContentUnavailableView.search(text: q) }
                else { EmptyState(icon: "square.stack", title: "沒有專輯", message: "") }
            }
        }
        .navigationTitle("專輯")
        .searchable(text: $q, prompt: "在專輯中搜尋")
        .toolbar { ToolbarItem(placement: .primaryAction) { SortMenu(sort: $sort) } }
        .task {
            if cache.albums.isEmpty {
                await attempt { cache.albums = try await Api.musicAlbums() }
            }
        }
        .reloadable {
            await attempt { cache.albums = try await Api.musicAlbums() }
        }
    }
}

// MARK: - Track Row (Apple Music star gutter + trailing ••• menu, IMG_2882)

struct TrackRow: View {
    let track: Track
    var number: Int? = nil
    let play: () -> Void
    @State private var music = Music.shared
    @State private var adding = false

    var body: some View {
        let on = music.current?.id == track.id
        let fav = music.favs.contains(track.id)

        HStack(spacing: 10) {
            Button(action: play) {
                HStack(spacing: 10) {
                    if let number {
                        HStack(spacing: 4) {
                            Image(systemName: "star.fill")
                                .font(.system(size: 8))
                                .foregroundStyle(fav ? Color.secondary : .clear)
                                .frame(width: 10)
                            Group {
                                if on {
                                    Image(systemName: "waveform")
                                        .symbolEffect(.variableColor.iterative, isActive: music.playing)
                                        .foregroundStyle(Color.accent)
                                } else {
                                    Text("\(number)")
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .frame(width: 24, alignment: .center)
                        }
                    } else {
                        // Apple Music's song row: 48pt artwork, 12pt to the text, artist alone underneath.
                        CoverArt(id: track.coverId, radius: 5, maxPixel: 144)
                            .frame(width: 48, height: 48)
                            .padding(.trailing, 2)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title)
                            .font(.body)
                            .lineLimit(1)
                            .foregroundStyle(on ? Color.accent : .primary)
                        if number == nil {
                            HStack(spacing: 5) {
                                if fav {
                                    Image(systemName: "star.fill")
                                        .font(.system(size: 9))
                                        .foregroundStyle(.secondary)
                                }
                                Text(track.artist)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                if isLosslessCodec(track.codec), let spec = shortRateSpec(bitDepth: track.bitDepth, sampleRate: track.sampleRate) {
                                    let hiRes = isHiResAudio(codec: track.codec, bitDepth: track.bitDepth, sampleRate: track.sampleRate)
                                    Text(hiRes ? "Hi-Res \(spec)" : "\(track.codec) \(spec)")
                                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                                        .foregroundStyle(hiRes ? Color.orange : .secondary)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1.5)
                                        .background((hiRes ? Color.orange : Color.secondary).opacity(0.14), in: .capsule)
                                }
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)

            Menu {
                Button(fav ? "取消喜好項目" : "加入喜好項目", systemImage: fav ? "star.slash" : "star") {
                    Task { await music.toggleFav(track.id) }
                }
                Button("插播下一首", systemImage: "text.line.first.and.arrowtriangle.forward") {
                    music.playNext(track)
                }
                Button("加入播放清單", systemImage: "text.badge.plus") {
                    adding = true
                }
                Button("下載", systemImage: "arrow.down.circle") { download() }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(width: 30, height: 30)
                    .contentShape(.rect)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("更多")
        }
        .contextMenu {
            Button(fav ? "取消喜好項目" : "加入喜好項目", systemImage: fav ? "star.slash" : "star") {
                Task { await music.toggleFav(track.id) }
            }
            Button("插播下一首", systemImage: "text.line.first.and.arrowtriangle.forward") {
                music.playNext(track)
            }
            Button("加入播放清單", systemImage: "text.badge.plus") {
                adding = true
            }
            Button("下載", systemImage: "arrow.down.circle") { download() }
        }
        .sheet(isPresented: $adding) { PlaylistPicker(trackIds: [track.id]) }
    }

    /** The original file, under its own name: the share sheet on iOS (save to Files or send), a save panel on the Mac. */
    private func download() {
        Task {
            Toast.shared.show("正在下載…")
            await attempt {
                let f = try await Api.downloadTrack(track)
                let tmp = f.deletingLastPathComponent() // Api.download's own folder for this file
                #if os(iOS)
                presentShare([f]) { try? FileManager.default.removeItem(at: tmp) }
                #else
                defer { try? FileManager.default.removeItem(at: tmp) }
                let panel = NSSavePanel()
                panel.nameFieldStringValue = f.lastPathComponent
                guard panel.runModal() == .OK, let dest = panel.url else { return }
                try? FileManager.default.removeItem(at: dest) // the panel already asked about replacing it
                try FileManager.default.moveItem(at: f, to: dest)
                Toast.shared.show("已下載「\(dest.lastPathComponent)」")
                #endif
            }
        }
    }
}

struct TrackRows: View {
    let tracks: [Track]
    var numbered = false
    var body: some View {
        ForEach(Array(tracks.enumerated()), id: \.offset) { i, t in
            TrackRow(track: t, number: numbered ? t.track : nil) { Music.shared.play(tracks, at: i) }
                .listRowInsets(numbered ? nil : musicRowInsets)
        }
    }
}

/** Apple Music's list rows: 20pt margins, 4pt above and below the artwork. */
let musicRowInsets = EdgeInsets(top: 4, leading: 20, bottom: 4, trailing: 12)

/** Apple Music's sort button: a menu of the orders this list offers, remembered per list. */
struct SortMenu<S: Hashable & RawRepresentable & CaseIterable>: View where S.RawValue == String, S.AllCases: RandomAccessCollection {
    @Binding var sort: S
    var body: some View {
        Menu {
            Picker("排序方式", selection: $sort) {
                ForEach(S.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
        } label: {
            Image(systemName: "line.3.horizontal.decrease")
        }
        .accessibilityLabel("排序")
    }
}

// MARK: - Album Detail Screen (matches Apple Music IMG_2882 & IMG_2883)

struct MusicAlbumScreen: View {
    let id: String
    @State private var cache = MusicCache.shared
    @State private var music = Music.shared
    @State private var detail: MusicAlbumDetail?
    @State private var moreByArtist: [MusicAlbum] = []
    @State private var ambient = Color(white: 0.12)
    @State private var addingAlbum = false
    @Environment(\.colorScheme) private var scheme

    private var activeDetail: MusicAlbumDetail? { detail ?? cache.albumDetails[id] }

    var body: some View {
        ScrollView {
            if let d = activeDetail {
                let a = d.album
                VStack(alignment: .leading, spacing: 0) {
                    albumHeader(album: a, tracks: d.tracks)

                    Divider().padding(.leading, 48)

                    LazyVStack(spacing: 0) {
                        ForEach(Array(d.tracks.enumerated()), id: \.offset) { i, t in
                            TrackRow(track: t, number: t.track) {
                                music.play(d.tracks, at: i)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            Divider().padding(.leading, 56)
                        }
                    }

                    // Album metadata footer (IMG_2882 / IMG_2883)
                    VStack(alignment: .leading, spacing: 3) {
                        if a.year > 0 { Text("\(a.year) 年") }
                        Text("\(a.tracks) 首歌曲，\(totalLength(a.durationMs))")
                        let spec = formatBadge(codec: a.codec, bitDepth: a.bitDepth, sampleRate: a.sampleRate)
                        if !spec.isEmpty { Text(spec) }
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .padding(.top, 16)
                    .padding(.bottom, 24)

                    if !moreByArtist.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("更多 \(a.artist) 的作品")
                                .font(.title3.bold())
                                .padding(.horizontal, 16)
                            AlbumShelf(albums: moreByArtist, showYear: true)
                        }
                        .padding(.top, 8)
                        .padding(.bottom, 24)
                    }

                    let suggestions = cache.albums.filter { $0.id != a.id && $0.artistId != a.artistId }.prefix(10)
                    if !suggestions.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("你可能也會喜歡")
                                .font(.title3.bold())
                                .padding(.horizontal, 16)
                            AlbumShelf(albums: Array(suggestions))
                        }
                        .padding(.bottom, 32)
                    }
                }
            }
        }
        .background {
            VStack(spacing: 0) {
                LinearGradient(
                    colors: [ambient.opacity(scheme == .dark ? 0.52 : 0.22), .clear],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 460)
                Spacer()
            }
            .ignoresSafeArea()
        }
        .overlay { if activeDetail == nil { ProgressView() } }
        .navigationTitle("")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    if let d = activeDetail {
                        Button("播放全部", systemImage: "play.fill") { music.play(d.tracks) }
                        Button("隨機播放", systemImage: "shuffle") { music.play(d.tracks, shuffled: true) }
                        Button("加入播放清單", systemImage: "text.badge.plus") { addingAlbum = true }
                        let allFav = albumFav(d.tracks)
                        Button(allFav ? "從喜好項目移除專輯" : "將專輯加入喜好項目", systemImage: allFav ? "star.slash" : "star") {
                            Task { await favAlbum(d.tracks, on: !allFav) }
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel("更多")
            }
        }
        .sheet(isPresented: $addingAlbum) {
            if let d = activeDetail {
                PlaylistPicker(trackIds: d.tracks.map(\.id))
            }
        }
        .task(id: id) { await load() }
    }

    private func albumHeader(album a: MusicAlbum, tracks: [Track]) -> some View {
        let lossless = losslessLabel(codec: a.codec, bitDepth: a.bitDepth, sampleRate: a.sampleRate)
        let genre = tracks.first?.genre ?? ""
        return VStack(spacing: 12) {
            CoverArt(id: a.coverId, radius: 12, maxPixel: 1000)
                .frame(width: 244, height: 244)
                .shadow(color: .black.opacity(0.32), radius: 18, y: 10)
                .padding(.top, 8)

            VStack(spacing: 4) {
                Text(a.title)
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)
                NavigationLink(value: Route.musicArtist(a.artistId)) {
                    Text(a.artist)
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)

                HStack(spacing: 5) {
                    let meta = [genre.isEmpty ? nil : genre, a.year > 0 ? "\(a.year) 年" : nil].compactMap { $0 }
                    if !meta.isEmpty {
                        Text(meta.joined(separator: " · "))
                    }
                    if let lossless {
                        if !meta.isEmpty { Text("·") }
                        Image(systemName: "waveform")
                        Text(lossless)
                    }
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20)

            // Apple Music iOS 26 3-button action row: [Shuffle] [▶ Play] [Add to Playlist] (IMG_2882)
            HStack(spacing: 14) {
                Button { music.play(tracks, shuffled: true) } label: {
                    Image(systemName: "shuffle")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 48, height: 48)
                        .background(.ultraThinMaterial, in: .circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("隨機播放")

                Button { music.play(tracks) } label: {
                    Label("播放", systemImage: "play.fill")
                        .font(.headline)
                        .foregroundStyle(scheme == .dark ? Color.black : Color.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .background(scheme == .dark ? Color.white : Color.primary, in: .capsule)
                }
                .buttonStyle(.plain)

                Button { addingAlbum = true } label: {
                    Image(systemName: "text.badge.plus")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 48, height: 48)
                        .background(.ultraThinMaterial, in: .circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("加入播放清單")

                let allFav = albumFav(tracks)
                Button { Task { await favAlbum(tracks, on: !allFav) } } label: {
                    Image(systemName: allFav ? "star.fill" : "star")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(allFav ? Color.orange : Color.primary)
                        .frame(width: 48, height: 48)
                        .background(.ultraThinMaterial, in: .circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(allFav ? "從喜好項目移除專輯" : "將專輯加入喜好項目")
            }
            .disabled(tracks.isEmpty)
            .padding(.horizontal, 24)
            .padding(.top, 6)
            .padding(.bottom, 18)
        }
        .frame(maxWidth: .infinity)
    }

    private func albumFav(_ tracks: [Track]) -> Bool { !tracks.isEmpty && tracks.allSatisfy { music.favs.contains($0.id) } }

    /** Every track of the album in or out of 喜好項目, as the web's album heart does. */
    private func favAlbum(_ tracks: [Track], on: Bool) async {
        for t in tracks where music.favs.contains(t.id) != on { await music.toggleFav(t.id) }
        if tracks.allSatisfy({ music.favs.contains($0.id) == on }) { Toast.shared.show(on ? "已將專輯加入喜好項目" : "已將專輯從喜好項目移除") }
    }

    private func load() async {
        if let cached = cache.albumDetails[id] {
            detail = cached
            ambient = await cache.ambientColor(for: cached.album.coverId)
        }
        await attempt {
            let fetched = try await Api.musicAlbum(id)
            detail = fetched
            cache.albumDetails[id] = fetched
            ambient = await cache.ambientColor(for: fetched.album.coverId)
            if let ar = try? await Api.musicArtist(fetched.album.artistId) {
                moreByArtist = ar.albums.filter { $0.id != id }
            }
        }
    }
}

// MARK: - Artist Detail & Artists List

struct MusicArtistScreen: View {
    let id: String
    @State private var cache = MusicCache.shared
    @State private var detail: MusicArtistDetail?
    @State private var tracks: [Track] = []
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ScrollView {
            if let d = detail {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(spacing: 12) {
                        CoverArt(id: d.artist.coverId, radius: 90, maxPixel: 800)
                            .frame(width: 180, height: 180)
                            .clipShape(.circle)
                            .shadow(color: .black.opacity(0.25), radius: 14, y: 6)
                        Text(d.artist.name)
                            .font(.title.bold())
                            .multilineTextAlignment(.center)
                        Text("\(d.artist.albums) 張專輯 · \(d.artist.tracks) 首歌曲")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 12) {
                            Button { Music.shared.play(tracks) } label: {
                                Label("播放", systemImage: "play.fill")
                                    .font(.headline)
                                    .foregroundStyle(scheme == .dark ? Color.black : Color.white)
                                    .frame(maxWidth: .infinity, minHeight: 46)
                                    .background(scheme == .dark ? Color.white : Color.primary, in: .capsule)
                            }
                            .buttonStyle(.plain)
                            Button { Music.shared.play(tracks, shuffled: true) } label: {
                                Label("隨機播放", systemImage: "shuffle")
                                    .font(.headline)
                                    .foregroundStyle(.primary)
                                    .frame(maxWidth: .infinity, minHeight: 46)
                                    .background(.ultraThinMaterial, in: .capsule)
                            }
                            .buttonStyle(.plain)
                        }
                        .disabled(tracks.isEmpty)
                        .padding(.horizontal, 16)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 12)

                    if !d.albums.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("專輯")
                                .font(.title2.bold())
                                .padding(.horizontal, 16)
                            AlbumShelf(albums: d.albums, showYear: true)
                        }
                    }

                    if !tracks.isEmpty {
                        VStack(alignment: .leading, spacing: 0) {
                            Text("歌曲")
                                .font(.title2.bold())
                                .padding(.horizontal, 16)
                                .padding(.bottom, 8)
                            ForEach(Array(tracks.enumerated()), id: \.offset) { i, t in
                                TrackRow(track: t) { Music.shared.play(tracks, at: i) }
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 8)
                                Divider().padding(.leading, 72)
                            }
                        }
                    }
                }
                .padding(.bottom, 32)
            }
        }
        .overlay { if detail == nil { ProgressView() } }
        .navigationTitle(detail?.artist.name ?? "")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task(id: id) {
            if let cached = cache.artistDetails[id] { detail = cached }
            await attempt {
                async let d = Api.musicArtist(id)
                async let t = Api.tracks(artist: id)
                let (ar, tr) = try await (d, t)
                detail = ar
                cache.artistDetails[id] = ar
                tracks = tr
            }
        }
    }
}

struct MusicArtistsScreen: View {
    enum Sort: String, CaseIterable {
        case name = "名稱"
        case albums = "專輯數量"
        case tracks = "歌曲數量"
    }

    @State private var cache = MusicCache.shared
    @State private var loaded = false
    @State private var q = ""
    @AppStorage("music.sort.artists") private var sort = Sort.name

    private var shown: [MusicArtist] {
        let trimmed = q.trimmingCharacters(in: .whitespaces).lowercased()
        let list = trimmed.isEmpty ? cache.artists : cache.artists.filter { $0.name.lowercased().contains(trimmed) }
        switch sort {
        case .name: return list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .albums: return list.sorted { ($0.albums, $0.tracks) > ($1.albums, $1.tracks) }
        case .tracks: return list.sorted { ($0.tracks, $0.albums) > ($1.tracks, $1.albums) }
        }
    }

    var body: some View {
        List(shown) { a in
            NavigationLink(value: Route.musicArtist(a.id)) {
                HStack(spacing: 12) {
                    CoverArt(id: a.coverId, radius: 24, maxPixel: 200)
                        .frame(width: 48, height: 48)
                        .clipShape(.circle)
                    Text(a.name).font(.body).lineLimit(2)
                }
            }
            .listRowInsets(musicRowInsets)
        }
        .listStyle(.plain)
        .toolbar { ToolbarItem(placement: .primaryAction) { SortMenu(sort: $sort) } }
        .overlay {
            if loaded && shown.isEmpty {
                if !q.isEmpty { ContentUnavailableView.search(text: q) }
                else { EmptyState(icon: "music.microphone", title: "沒有演出者", message: "") }
            }
        }
        .navigationTitle("演出者")
        .searchable(text: $q, prompt: "搜尋演出者")
        .task {
            await attempt { cache.artists = try await Api.musicArtists() }
            loaded = true
        }
    }
}

// MARK: - Songs / Recent / Favorites Track List

struct TrackListScreen: View {
    enum Sort: String, CaseIterable {
        case title = "標題"
        case artist = "演出者"
        case album = "專輯"
        case recent = "最近加入"
    }

    let kind: TrackListKind
    @State private var tracks: [Track]?
    @State private var music = Music.shared
    @State private var q = ""
    @State private var formatFilter: AudioFormatFilter = .all
    @AppStorage("music.sort.tracks") private var sort = Sort.title
    @Environment(\.colorScheme) private var scheme

    private func sorted(_ list: [Track]) -> [Track] {
        let by: (KeyPath<Track, String>) -> [Track] = { k in list.sorted { $0[keyPath: k].localizedStandardCompare($1[keyPath: k]) == .orderedAscending } }
        if kind == .played || kind == .top { return list } // the server's order is the point
        switch kind == .recent ? Sort.recent : sort {
        case .title: return by(\.title)
        case .artist: return by(\.artist)
        case .album: return by(\.album)
        case .recent: return list.sorted { $0.addedAt > $1.addedAt }
        }
    }

    private var titleText: String {
        switch kind {
        case .all: "歌曲"
        case .recent: "最近加入"
        case .favorites: "喜好項目"
        case .lossless: "高解析度與無損"
        case .played: "最近播放"
        case .top: "最常播放"
        }
    }

    var body: some View {
        let base: [Track] = switch kind {
        case .favorites: (tracks ?? []).filter { music.favs.contains($0.id) }
        case .lossless: (tracks ?? []).filter { isLosslessCodec($0.codec) }
        default: tracks ?? []
        }
        let availableFilters = AudioFormatFilter.allCases.filter { f in
            if kind == .lossless && f == .lossless { return false }
            return f == .all || base.contains { f.matches(codec: $0.codec, bitDepth: $0.bitDepth, sampleRate: $0.sampleRate) }
        }
        let filteredByFormat = formatFilter == .all ? base : base.filter {
            formatFilter.matches(codec: $0.codec, bitDepth: $0.bitDepth, sampleRate: $0.sampleRate)
        }
        let trimmed = q.trimmingCharacters(in: .whitespaces).lowercased()
        let shown = sorted(trimmed.isEmpty ? filteredByFormat : filteredByFormat.filter {
            $0.title.lowercased().contains(trimmed) || $0.artist.lowercased().contains(trimmed) || $0.album.lowercased().contains(trimmed)
        })

        List {
            if availableFilters.count > 1 {
                FormatFilterBar(options: availableFilters, selection: $formatFilter)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            }
            if !shown.isEmpty {
                HStack(spacing: 12) {
                    Button { music.play(shown) } label: {
                        Label("播放", systemImage: "play.fill")
                            .font(.headline)
                            .foregroundStyle(scheme == .dark ? Color.black : Color.white)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(scheme == .dark ? Color.white : Color.primary, in: .capsule)
                    }
                    .buttonStyle(.plain)
                    Button { music.play(shown, shuffled: true) } label: {
                        Label("隨機播放", systemImage: "shuffle")
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(.ultraThinMaterial, in: .capsule)
                    }
                    .buttonStyle(.plain)
                }
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 12, trailing: 20))

                TrackRows(tracks: shown)
            }
        }
        .listStyle(.plain)
        .overlay {
            if tracks == nil {
                ProgressView()
            } else if shown.isEmpty {
                if !q.isEmpty {
                    ContentUnavailableView.search(text: q)
                } else if kind == .favorites {
                    EmptyState(icon: "star", title: "沒有喜好項目", message: "將歌曲加入喜好項目，就會出現在這裡。")
                } else if kind == .played || kind == .top {
                    EmptyState(icon: "clock", title: "沒有播放紀錄", message: "")
                } else if kind == .lossless {
                    EmptyState(icon: "waveform", title: "沒有無損音檔", message: "將 FLAC、ALAC、WAV、AIFF 或 DSD 音樂檔案放進 NAS，就會出現在這裡。")
                } else {
                    EmptyState(icon: "music.note", title: "沒有音樂", message: "")
                }
            }
        }
        .navigationTitle(titleText)
        .toolbar {
            // 最近加入, 最近播放 and 最常播放 are orders in themselves.
            if [.all, .favorites, .lossless].contains(kind) { ToolbarItem(placement: .primaryAction) { SortMenu(sort: $sort) } }
        }
        .searchable(text: $q, prompt: "在\(titleText)中搜尋")
        .reloadable { await load() }
        .task {
            if [.all, .recent, .lossless].contains(kind) && !MusicCache.shared.tracks.isEmpty {
                tracks = kind == .recent ? MusicCache.shared.tracks : MusicCache.shared.tracks.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            }
            await load()
        }
    }

    private func load() async {
        await attempt {
            switch kind {
            case .favorites:
                tracks = try await Api.tracks(fav: true)
            case .played:
                tracks = try await Api.tracks(played: "recent")
            case .top:
                tracks = try await Api.tracks(played: "top")
            case .recent:
                let all = try await Api.tracks().sorted { $0.addedAt > $1.addedAt }
                MusicCache.shared.tracks = all
                tracks = all
            case .all, .lossless:
                let all = try await Api.tracks()
                MusicCache.shared.tracks = all.sorted { $0.addedAt > $1.addedAt }
                tracks = all.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            }
        }
    }
}

private struct FormatFilterBar: View {
    let options: [AudioFormatFilter]
    @Binding var selection: AudioFormatFilter
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(options) { f in
                    let on = selection == f
                    Button {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) { selection = f }
                    } label: {
                        Text(f.rawValue)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(on ? (scheme == .dark ? Color.black : Color.white) : .primary)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 6)
                            .background(on ? (scheme == .dark ? Color.white : Color.primary) : Color.secondary.opacity(0.14), in: .capsule)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 20)
        }
    }
}

// MARK: - Playlists

struct PlaylistsScreen: View {
    enum Sort: String, CaseIterable {
        case updated = "最近更新"
        case name = "名稱"
        case tracks = "歌曲數量"
    }

    @State private var cache = MusicCache.shared
    @AppStorage("music.sort.playlists") private var sort = Sort.updated
    @State private var loaded = false

    private var shown: [Playlist] {
        switch sort {
        case .updated: cache.playlists.sorted { $0.updatedAt > $1.updatedAt }
        case .name: cache.playlists.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .tracks: cache.playlists.sorted { $0.tracks > $1.tracks }
        }
    }
    @State private var naming = false
    @State private var name = ""
    @State private var renaming: Playlist?
    @State private var deleting: Playlist?

    var body: some View {
        List {
            ForEach(shown) { p in
                NavigationLink(value: Route.playlist(p.id)) { PlaylistRow(p: p) }
                    .listRowInsets(musicRowInsets)
                    .contextMenu {
                        Button("重新命名", systemImage: "pencil") { name = p.name; renaming = p }
                        Button("刪除", systemImage: "trash", role: .destructive) { deleting = p }
                    }
                    .swipeActions { Button("刪除", systemImage: "trash", role: .destructive) { deleting = p } }
            }
        }
        .listStyle(.plain)
        .overlay {
            if loaded && cache.playlists.isEmpty {
                EmptyState(icon: "music.note.list", title: "沒有播放清單", message: "點一下右上角「＋」建立第一個播放清單。")
            }
        }
        .navigationTitle("播放清單")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { name = ""; naming = true } label: { Image(systemName: "plus") }.accessibilityLabel("新增播放清單")
            }
            ToolbarItem(placement: .primaryAction) { SortMenu(sort: $sort) }
        }
        .reloadable { await load() }
        .task { await load() }
        .alert("新播放清單", isPresented: $naming) {
            TextField("名稱", text: $name)
            Button("建立") { Task { await attempt { _ = try await Api.createPlaylist(name.trimmingCharacters(in: .whitespaces)); await load() } } }
            Button("取消", role: .cancel) {}
        }
        .alert("重新命名", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("名稱", text: $name)
            Button("儲存") { if let p = renaming { Task { await attempt { try await Api.renamePlaylist(p.id, name.trimmingCharacters(in: .whitespaces)); await load() } } } }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("要刪除「\(deleting?.name ?? "")」嗎？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("刪除", role: .destructive) { if let p = deleting { Task { await attempt { try await Api.deletePlaylist(p.id); await load() } } } }
            Button("取消", role: .cancel) {}
        } message: { Text("歌曲本身會留在 NAS 上。") }
    }

    private func load() async {
        await attempt { cache.playlists = try await Api.playlists() }
        loaded = true
    }
}

private struct PlaylistRow: View {
    let p: Playlist
    var body: some View {
        // Apple Music's playlist rows use larger artwork than song rows.
        HStack(spacing: 14) {
            CoverArt(id: p.coverId, radius: 6, maxPixel: 200).frame(width: 64, height: 64)
            VStack(alignment: .leading, spacing: 2) {
                Text(p.name).font(.body).lineLimit(1)
                Text("\(p.tracks) 首 · \(totalLength(p.durationMs))").font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }
}

struct PlaylistScreen: View {
    let id: String
    @State private var detail: PlaylistDetail?
    @State private var renaming = false
    @State private var name = ""
    @State private var deleting = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        List {
            if let d = detail {
                VStack(spacing: 12) {
                    CoverArt(id: d.playlist.coverId, radius: 12, maxPixel: 1000)
                        .frame(width: 220, height: 220)
                        .shadow(color: .black.opacity(0.25), radius: 14, y: 6)
                    Text(d.playlist.name).font(.title2.bold()).multilineTextAlignment(.center)
                    Text("\(d.tracks.count) 首歌曲 · \(totalLength(d.tracks.reduce(0) { $0 + $1.durationMs }))")
                        .font(.subheadline).foregroundStyle(.secondary)
                    HStack(spacing: 12) {
                        Button { Music.shared.play(d.tracks) } label: {
                            Label("播放", systemImage: "play.fill")
                                .font(.headline)
                                .foregroundStyle(scheme == .dark ? Color.black : Color.white)
                                .frame(maxWidth: .infinity, minHeight: 46)
                                .background(scheme == .dark ? Color.white : Color.primary, in: .capsule)
                        }
                        .buttonStyle(.plain)
                        Button { Music.shared.play(d.tracks, shuffled: true) } label: {
                            Label("隨機播放", systemImage: "shuffle")
                                .font(.headline)
                                .foregroundStyle(.primary)
                                .frame(maxWidth: .infinity, minHeight: 46)
                                .background(.ultraThinMaterial, in: .capsule)
                        }
                        .buttonStyle(.plain)
                    }
                    .disabled(d.tracks.isEmpty)
                    .padding(.top, 4)
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

                Section {
                    ForEach(Array(d.tracks.enumerated()), id: \.element.itemId) { i, t in
                        TrackRow(track: t) { Music.shared.play(d.tracks, at: i) }
                    }
                    .onDelete { remove($0) }
                    .onMove { move($0, $1) }
                }
            }
        }
        .listStyle(.plain)
        .overlay {
            if detail == nil { ProgressView() }
            else if detail?.tracks.isEmpty == true { EmptyState(icon: "music.note.list", title: "沒有歌曲", message: "在歌曲的「•••」選單中選「加入播放清單」。") }
        }
        .navigationTitle(detail?.playlist.name ?? "")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("重新命名", systemImage: "pencil") { name = detail?.playlist.name ?? ""; renaming = true }
                    Button("刪除播放清單", systemImage: "trash", role: .destructive) { deleting = true }
                } label: { Image(systemName: "ellipsis") }.accessibilityLabel("更多")
            }
            #if os(iOS)
            ToolbarItem(placement: .primaryAction) { EditButton() }
            #endif
        }
        .task { await load() }
        .alert("重新命名", isPresented: $renaming) {
            TextField("名稱", text: $name)
            Button("儲存") { Task { await attempt { try await Api.renamePlaylist(id, name.trimmingCharacters(in: .whitespaces)); await load() } } }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("要刪除這個播放清單嗎？", isPresented: $deleting, titleVisibility: .visible) {
            Button("刪除", role: .destructive) { Task { await attempt { try await Api.deletePlaylist(id); dismiss() } } }
            Button("取消", role: .cancel) {}
        } message: { Text("歌曲本身會留在 NAS 上。") }
    }

    private func load() async { await attempt { detail = try await Api.playlist(id) } }

    private func remove(_ offsets: IndexSet) {
        guard let d = detail else { return }
        let items = offsets.compactMap { d.tracks[$0].itemId }
        detail = PlaylistDetail(playlist: d.playlist, tracks: d.tracks.enumerated().filter { !offsets.contains($0.offset) }.map(\.element))
        Task { await attempt { for i in items { try await Api.removeFromPlaylist(id, i) } }; await load() }
    }

    private func move(_ from: IndexSet, _ to: Int) {
        guard let d = detail else { return }
        var tracks = d.tracks
        tracks.move(fromOffsets: from, toOffset: to)
        detail = PlaylistDetail(playlist: d.playlist, tracks: tracks)
        Task { await attempt { try await Api.reorderPlaylist(id, tracks.compactMap(\.itemId)) }; await load() }
    }
}

/** Adds songs to a playlist, or to a new one. */
struct PlaylistPicker: View {
    let trackIds: [String]
    @Environment(\.dismiss) private var dismiss
    @State private var lists: [Playlist] = []
    @State private var naming = false
    @State private var name = ""

    var body: some View {
        NavigationStack {
            List {
                Button { naming = true } label: { Label("新播放清單", systemImage: "plus") }
                ForEach(lists) { p in
                    Button { Task { await add(p.id) } } label: { PlaylistRow(p: p) }.foregroundStyle(.primary)
                }
            }
            .navigationTitle("加入播放清單")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
            .task { await attempt { lists = try await Api.playlists() } }
            .alert("新播放清單", isPresented: $naming) {
                TextField("名稱", text: $name)
                Button("建立") { Task { await attempt { let p = try await Api.createPlaylist(name.trimmingCharacters(in: .whitespaces)); await add(p.id) } } }
                Button("取消", role: .cancel) {}
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func add(_ id: String) async {
        await attempt {
            try await Api.addToPlaylist(id, trackIds)
            Toast.shared.show("已加入播放清單")
            dismiss()
        }
    }
}
