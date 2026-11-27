import SwiftUI

enum TrackListKind: Hashable { case recent, favorites }

/** A track's or album's cover, with a note when there is none. */
struct CoverArt: View {
    let id: String?
    var radius: CGFloat = 8
    var maxPixel = 600
    var body: some View {
        Color.placeholder.aspectRatio(1, contentMode: .fit)
            .overlay {
                if id == nil { Image(systemName: "music.note").font(.title2).foregroundStyle(.secondary) }
                else { RemoteImage(url: Api.coverURL(id), maxPixel: maxPixel) }
            }
            .clipShape(.rect(cornerRadius: radius))
    }
}

/** The Music tab: entry cards, artists and playlists, the album grid and the newest songs; search covers every track. */
struct MusicScreen: View {
    @State private var music = Music.shared
    @State private var summary: MusicSummary?
    @State private var albums: [MusicAlbum] = []
    @State private var recent: [Track] = []
    @State private var error: String?
    @State private var q = ""
    @State private var results: [Track]?

    var body: some View {
        Group {
            if let results {
                if results.isEmpty { ContentUnavailableView.search(text: q) }
                else { List { TrackRows(tracks: results) }.listStyle(.plain) }
            } else if let error, albums.isEmpty {
                ContentUnavailableView {
                    Label("無法載入音樂", systemImage: "exclamationmark.triangle")
                } description: { Text(error) } actions: { Button("重試") { Task { await load() } } }
            } else if summary?.tracks == 0 {
                EmptyState(icon: "music.note", title: "沒有音樂", message: "把音樂檔放進 NAS 的音樂資料夾，就會出現在這裡。")
            } else {
                home
            }
        }
        .navigationTitle("音樂")
        .subtitle(summary.map { s in "\(s.albums) 張專輯 · \(s.tracks) 首" + (s.source.map { " · \($0)" } ?? "") } ?? "")
        .searchable(text: $q, prompt: "搜尋歌曲、專輯和演出者")
        .toolbar { ToolbarItem(placement: .primaryAction) { AccountButton() } }
        .refreshable { await load() }
        .task { if summary == nil { await load() } }
        .task(id: q) {
            let t = q.trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty else { results = nil; return }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            await attempt { results = try await Api.tracks(q: t) }
        }
    }

    private var home: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(spacing: 12) {
                    NavigationLink(value: Route.musicTracks(.recent)) { EntryCard(icon: "clock.fill", title: "最近加入", count: recent.count, tint: .orange) }
                    NavigationLink(value: Route.musicTracks(.favorites)) { EntryCard(icon: "heart.fill", title: "我的最愛", count: music.favs.count, tint: .pink) }
                }
                .buttonStyle(.plain)
                HStack(spacing: 10) {
                    NavigationLink(value: Route.musicArtists) { Label("演出者", systemImage: "music.microphone") }
                    NavigationLink(value: Route.playlists) { Label("播放清單", systemImage: "music.note.list") }
                }
                .buttonStyle(.bordered).buttonBorderShape(.capsule)
                if !albums.isEmpty {
                    SectionHeader(title: "專輯", trailing: "\(albums.count) 張")
                    AlbumGrid(albums: albums)
                }
                if !recent.isEmpty {
                    SectionHeader(title: "最近加入的歌曲", trailing: nil)
                    VStack(spacing: 0) {
                        ForEach(Array(recent.prefix(8).enumerated()), id: \.element.id) { i, t in
                            TrackRow(track: t) { music.play(Array(recent.prefix(8)), at: i) }.padding(.vertical, 6)
                            Divider().padding(.leading, 56)
                        }
                    }
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 24)
        }
    }

    private func load() async {
        do {
            async let s = Api.musicSummary()
            async let a = Api.musicAlbums()
            async let t = Api.tracks()
            (summary, albums, recent) = try await (s, a, t.sorted { $0.addedAt > $1.addedAt })
            error = nil
        } catch is CancellationError {
        } catch { self.error = error.localizedDescription }
        await music.loadFavs()
    }
}

private struct EntryCard: View {
    let icon: String, title: String, count: Int, tint: Color
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Image(systemName: icon).font(.title3).foregroundStyle(.white)
                .frame(width: 40, height: 40).background(tint.gradient, in: .circle)
            Spacer(minLength: 16)
            Text(title).font(.headline)
            Text("\(count) 首").font(.subheadline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 120, alignment: .leading)
        .padding(14)
        .background(Color.card, in: .rect(cornerRadius: 20))
        .contentShape(.rect)
    }
}

private struct SectionHeader: View {
    let title: String, trailing: String?
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.title3.bold())
            Spacer()
            if let trailing { Text(trailing).font(.subheadline).foregroundStyle(.secondary) }
        }
    }
}

private struct AlbumGrid: View {
    let albums: [MusicAlbum]
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 14)], spacing: 18) {
            ForEach(albums) { a in
                NavigationLink(value: Route.musicAlbum(a.id)) {
                    VStack(alignment: .leading, spacing: 4) {
                        CoverArt(id: a.coverId, radius: 10)
                        Text(a.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text(a.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/** A song: cover (or its number in an album), title, artist and length, and a heart. Tap to play. */
struct TrackRow: View {
    let track: Track
    var number: Int? = nil
    let play: () -> Void
    @State private var music = Music.shared
    @State private var adding = false

    var body: some View {
        let on = music.current?.id == track.id
        let fav = music.favs.contains(track.id)
        HStack(spacing: 12) {
            Button(action: play) {
                HStack(spacing: 12) {
                    if let number {
                        Group {
                            if on { Image(systemName: "waveform").symbolEffect(.variableColor.iterative, isActive: music.playing).foregroundStyle(Color.accent) }
                            else { Text("\(number)").monospacedDigit().foregroundStyle(.secondary) }
                        }
                        .frame(width: 26)
                    } else {
                        CoverArt(id: track.coverId, radius: 6, maxPixel: 128).frame(width: 44, height: 44)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title).lineLimit(1).foregroundStyle(on ? Color.accent : .primary)
                        Text(number == nil ? "\(track.artist) · \(fmtDuration(track.durationMs))" : fmtDuration(track.durationMs))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            Button { Task { await music.toggleFav(track.id) } } label: {
                Image(systemName: fav ? "heart.fill" : "heart").foregroundStyle(fav ? Color.pink : .secondary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(fav ? "取消我的最愛" : "加入我的最愛")
        }
        .contextMenu {
            Button("加入播放清單", systemImage: "text.badge.plus") { adding = true }
            Button(fav ? "取消我的最愛" : "加入我的最愛", systemImage: fav ? "heart.slash" : "heart") { Task { await music.toggleFav(track.id) } }
        }
        .sheet(isPresented: $adding) { PlaylistPicker(trackIds: [track.id]) }
    }
}

/** Rows for a list of songs; tapping one plays the list from there. */
struct TrackRows: View {
    let tracks: [Track]
    var numbered = false
    var body: some View {
        ForEach(Array(tracks.enumerated()), id: \.offset) { i, t in
            TrackRow(track: t, number: numbered ? t.track : nil) { Music.shared.play(tracks, at: i) }
        }
    }
}

/** 播放全部 and 隨機播放 under a header. */
private struct PlayButtons: View {
    let tracks: [Track]
    var body: some View {
        HStack(spacing: 12) {
            Button { Music.shared.play(tracks) } label: { Label("播放全部", systemImage: "play.fill").frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent)
            Button { Music.shared.play(tracks, shuffled: true) } label: { Label("隨機播放", systemImage: "shuffle").frame(maxWidth: .infinity) }
                .buttonStyle(.bordered)
        }
        .controlSize(.large)
        .disabled(tracks.isEmpty)
    }
}

/** Cover, title lines and play buttons above a list of songs. */
private struct ListHeader<Sub: View>: View {
    let cover: String?
    var round = false
    let title: String
    @ViewBuilder var sub: Sub
    let tracks: [Track]
    var body: some View {
        VStack(spacing: 10) {
            CoverArt(id: cover, radius: round ? 200 : 14, maxPixel: 1000).frame(maxWidth: 260).shadow(color: .black.opacity(0.18), radius: 12, y: 6)
            Text(title).font(.title2.bold()).multilineTextAlignment(.center)
            sub
            PlayButtons(tracks: tracks).padding(.top, 6)
        }
        .frame(maxWidth: .infinity)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }
}

struct MusicAlbumScreen: View {
    let id: String
    @State private var detail: MusicAlbumDetail?

    var body: some View {
        List {
            if let d = detail {
                let a = d.album
                ListHeader(cover: a.coverId, title: a.title, sub: {
                    NavigationLink(value: Route.musicArtist(a.artistId)) { Text(a.artist).font(.title3).foregroundStyle(Color.accent) }.buttonStyle(.plain)
                    Text([a.year > 0 ? "\(a.year)" : nil, "\(a.tracks) 首", totalLength(a.durationMs)].compactMap { $0 }.joined(separator: " · "))
                        .font(.subheadline).foregroundStyle(.secondary)
                    Text(formatBadge(codec: a.codec, bitDepth: a.bitDepth, sampleRate: a.sampleRate))
                        .font(.caption.weight(.semibold).monospaced()).padding(.horizontal, 8).padding(.vertical, 3)
                        .overlay(Capsule().stroke(.secondary.opacity(0.5)))
                        .foregroundStyle(.secondary)
                }, tracks: d.tracks)
                Section { TrackRows(tracks: d.tracks, numbered: true) }
            }
        }
        .listStyle(.plain)
        .overlay { if detail == nil { ProgressView() } }
        .navigationTitle(detail?.album.title ?? "")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { await attempt { detail = try await Api.musicAlbum(id) } }
    }
}

struct MusicArtistScreen: View {
    let id: String
    @State private var detail: MusicArtistDetail?
    @State private var tracks: [Track] = []

    var body: some View {
        List {
            if let d = detail {
                ListHeader(cover: d.artist.coverId, round: true, title: d.artist.name, sub: {
                    Text("\(d.artist.albums) 張專輯 · \(d.artist.tracks) 首").font(.subheadline).foregroundStyle(.secondary)
                }, tracks: tracks)
                if !d.albums.isEmpty {
                    Section("專輯") { AlbumGrid(albums: d.albums).padding(.vertical, 6) }.listRowSeparator(.hidden)
                }
                Section("歌曲") { TrackRows(tracks: tracks) }
            }
        }
        .listStyle(.plain)
        .overlay { if detail == nil { ProgressView() } }
        .navigationTitle(detail?.artist.name ?? "")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task {
            await attempt {
                async let d = Api.musicArtist(id)
                async let t = Api.tracks(artist: id)
                (detail, tracks) = try await (d, t)
            }
        }
    }
}

struct MusicArtistsScreen: View {
    @State private var artists: [MusicArtist]?
    var body: some View {
        List(artists ?? []) { a in
            NavigationLink(value: Route.musicArtist(a.id)) {
                HStack(spacing: 12) {
                    CoverArt(id: a.coverId, radius: 30, maxPixel: 200).frame(width: 52, height: 52)
                    VStack(alignment: .leading) {
                        Text(a.name)
                        Text("\(a.albums) 張專輯 · \(a.tracks) 首").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .overlay { if artists?.isEmpty == true { EmptyState(icon: "music.microphone", title: "沒有演出者", message: "") } }
        .navigationTitle("演出者")
        .task { await attempt { artists = try await Api.musicArtists() } }
    }
}

/** 最近加入 or 我的最愛. */
struct TrackListScreen: View {
    let kind: TrackListKind
    @State private var tracks: [Track]?
    @State private var music = Music.shared

    var body: some View {
        // Favourites unmarked here drop out at once.
        let shown = kind == .favorites ? (tracks ?? []).filter { music.favs.contains($0.id) } : tracks ?? []
        List {
            if !shown.isEmpty {
                PlayButtons(tracks: shown).listRowSeparator(.hidden)
                TrackRows(tracks: shown)
            }
        }
        .listStyle(.plain)
        .overlay {
            if tracks == nil { ProgressView() }
            else if shown.isEmpty {
                kind == .favorites ? EmptyState(icon: "heart", title: "沒有我的最愛", message: "在歌曲上點愛心，就會出現在這裡。") : EmptyState(icon: "music.note", title: "沒有音樂", message: "")
            }
        }
        .navigationTitle(kind == .favorites ? "我的最愛" : "最近加入")
        .refreshable { await load() }
        .task { await load() }
    }

    private func load() async {
        await attempt {
            tracks = kind == .favorites ? try await Api.tracks(fav: true) : try await Api.tracks().sorted { $0.addedAt > $1.addedAt }
        }
    }
}

// MARK: - Playlists

struct PlaylistsScreen: View {
    @State private var lists: [Playlist]?
    @State private var naming = false
    @State private var name = ""
    @State private var renaming: Playlist?
    @State private var deleting: Playlist?

    var body: some View {
        List {
            ForEach(lists ?? []) { p in
                NavigationLink(value: Route.playlist(p.id)) { PlaylistRow(p: p) }
                    .contextMenu {
                        Button("重新命名", systemImage: "pencil") { name = p.name; renaming = p }
                        Button("刪除", systemImage: "trash", role: .destructive) { deleting = p }
                    }
                    .swipeActions { Button("刪除", systemImage: "trash", role: .destructive) { deleting = p } }
            }
        }
        .overlay { if lists?.isEmpty == true { EmptyState(icon: "music.note.list", title: "沒有播放清單", message: "") } }
        .navigationTitle("播放清單")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { name = ""; naming = true } label: { Image(systemName: "plus") }.accessibilityLabel("新增播放清單")
            }
        }
        .refreshable { await load() }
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
        .confirmationDialog("刪除「\(deleting?.name ?? "")」？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("刪除", role: .destructive) { if let p = deleting { Task { await attempt { try await Api.deletePlaylist(p.id); await load() } } } }
            Button("取消", role: .cancel) {}
        } message: { Text("歌曲本身會留在 NAS 上。") }
    }

    private func load() async { await attempt { lists = try await Api.playlists() } }
}

private struct PlaylistRow: View {
    let p: Playlist
    var body: some View {
        HStack(spacing: 12) {
            CoverArt(id: p.coverId, radius: 8, maxPixel: 200).frame(width: 52, height: 52)
            VStack(alignment: .leading) {
                Text(p.name).lineLimit(1)
                Text("\(p.tracks) 首 · \(totalLength(p.durationMs))").font(.caption).foregroundStyle(.secondary)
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

    var body: some View {
        List {
            if let d = detail {
                ListHeader(cover: d.playlist.coverId, title: d.playlist.name, sub: {
                    Text("\(d.tracks.count) 首 · \(totalLength(d.tracks.reduce(0) { $0 + $1.durationMs }))").font(.subheadline).foregroundStyle(.secondary)
                }, tracks: d.tracks)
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
            else if detail?.tracks.isEmpty == true { EmptyState(icon: "music.note.list", title: "沒有歌曲", message: "在歌曲上長按，選「加入播放清單」。") }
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
        .confirmationDialog("刪除這個播放清單？", isPresented: $deleting, titleVisibility: .visible) {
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
