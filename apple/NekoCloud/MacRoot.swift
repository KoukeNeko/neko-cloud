#if os(macOS)
import SwiftUI

/** A sidebar row: the two pages without a route of their own, or any route's page. */
enum MacPage: Hashable {
    case photos, music, radio
    case route(Route)
}

/** The three parts the rail on the window's far left switches between. */
enum MacSection: String { case photos, music, files }

/**
 * The Mac main window: a rail switching 相片, 音樂 and 檔案, the chosen part's pages in a sidebar
 * beside it, and the chosen page in a navigation stack. The pages themselves are the ones iOS pushes.
 */
struct MacRoot: View {
    @State private var page: MacPage = .photos
    @State private var musicCache = MusicCache.shared
    @State private var path: [Route] = []
    /** Pages the stack went back from, newest last, for the 下一頁 button. */
    @State private var forward: [Route] = []
    @State private var albums: [Album] = []
    @State private var files = FilesCache.shared
    @SceneStorage("sidebar.albums") private var albumsOpen = true
    @SceneStorage("sidebar.music") private var musicOpen = true
    @SceneStorage("sidebar.files") private var filesOpen = true
    @State private var music = Music.shared
    @State private var playerPane: MacPlayerPane.Kind?
    @State private var detailFrame: CGRect = .zero
    private static let window = "macWindow"

    /** ⌘1–⌘5, in the order the iOS tabs use. */
    private static let shortcutPages: [MacPage] = [.photos, .route(.allAlbums), .music, .route(.filesHome), .route(.search)]

    var body: some View {
        NavigationSplitView {
            HStack(spacing: 0) {
                rail
                Divider()
                sidebar
            }
            .navigationSplitViewColumnWidth(min: 270, ideal: 300, max: 390)
        } detail: {
            NavigationStack(path: $path) {
                root.navigationDestination(for: Route.self) { RouteView(route: $0, path: $path) }
            }
            // Scrolled lists end above the floating player.
            .contentMargins(.bottom, music.current == nil ? 0 : 80, for: .scrollContent)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.window)) } action: { detailFrame = $0 }
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    if !forward.isEmpty {
                        Button("下一頁", systemImage: "chevron.right") { if let r = forward.last { path.append(r) } }
                    }
                }
            }
        }
        .inspector(isPresented: Binding(get: { playerPane != nil }, set: { if !$0 { playerPane = nil } })) {
            MacPlayerPane(kind: $playerPane).inspectorColumnWidth(min: 300, ideal: 340, max: 460)
        }
        // The player floats over the page, as Music.app's does. It sits over the whole window, placed
        // on the detail column, because pushed pages draw above anything layered inside that column.
        .overlay(alignment: .bottomLeading) {
            if music.current != nil, detailFrame.width > 0 {
                // Only the column's x and width: on pushed pages its frame runs past the window's bottom.
                MacPlayerCapsule(pane: $playerPane)
                    .padding(.horizontal, 16)
                    .frame(width: detailFrame.width)
                    .offset(x: detailFrame.minX)
                    .padding(.bottom, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.86), value: music.current == nil)
        .coordinateSpace(.named(Self.window))
        // 全螢幕歌詞 covers the window, its toolbar included.
        .toolbar(music.showNowPlaying ? .hidden : .automatic, for: .windowToolbar)
        .onChange(of: music.current == nil) { if music.current == nil { playerPane = nil } }
        .frame(minWidth: 760, minHeight: 520)
        .onChange(of: page) { path = opening.map { [$0] } ?? []; opening = nil; forward = [] }
        .onChange(of: path) { old, new in trackForward(&forward, old: old, new: new) }
        .onAppear { RootNav.current = nav }
        .onChange(of: activeState) { if activeState == .key { RootNav.current = nav } }
        .task { await loadSidebar() }
        .onChange(of: LibScope.music.libs) { Task { await reloadMacMusic() } }
    }

    @Environment(\.controlActiveState) private var activeState
    /** A page to open once the switch to another part of the window has cleared the stack. */
    @State private var opening: Route?

    private var nav: RootNav {
        RootNav(select: { page = Self.shortcutPages[$0] }, open: { r in
            // From another part of the window, the song's album opens under 音樂.
            if section != .music { opening = r; page = .music } else if path.last != r { path.append(r) }
        })
    }

    private var section: MacSection {
        switch page {
        case .photos: .photos
        case .music, .radio: .music
        case .route(let r):
            switch r {
            case .musicAlbums, .musicAlbum, .musicArtists, .musicArtist, .musicTracks, .playlists, .playlist: .music
            case .filesHome, .filesRecent, .filesShared, .drive, .filesTrash, .backup: .files
            default: .photos
            }
        }
    }

    private var rail: some View {
        VStack(spacing: 4) {
            railButton(.photos, "相片", "photo.on.rectangle", .photos)
            railButton(.music, "音樂", "music.note", .music)
            railButton(.files, "檔案", "folder", .route(.filesHome))
            Spacer()
        }
        .padding(.top, 6)
        .frame(width: 68)
    }

    private func railButton(_ s: MacSection, _ title: String, _ icon: String, _ home: MacPage) -> some View {
        let on = section == s
        return Button { if !on { page = home } } label: {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(on ? .white : .secondary)
                    .frame(width: 36, height: 36)
                    .background(on ? AnyShapeStyle(Color.accent) : AnyShapeStyle(.quaternary.opacity(0.6)), in: .rect(cornerRadius: 10))
                Text(title).font(.system(size: 10.5, weight: .medium)).foregroundStyle(on ? .primary : .secondary)
            }
            .frame(width: 60)
            .padding(.vertical, 5)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var sidebar: some View {
        List(selection: Binding<MacPage?>(get: { page }, set: { if let p = $0 { page = p } })) {
            switch section {
            case .photos:
                row("搜尋", "magnifyingglass", .route(.search))
                Section("圖庫") {
                    row("相片", "photo.on.rectangle", .photos)
                    row("回憶", "memories", .route(.memories))
                    row("人物", "person.2", .route(.people))
                    row("地點", "map", .route(.places))
                    row("我的最愛", "heart", .route(.favorites))
                    row("影片", "video", .route(.videos))
                    row("重複的相片", "plus.square.on.square", .route(.duplicates))
                    row("分享連結", "link", .route(.shares))
                    row("最近刪除", "trash", .route(.deleted))
                }
                Section("相簿", isExpanded: $albumsOpen) {
                    row("所有相簿", "rectangle.stack", .route(.allAlbums))
                    ForEach(albums) { a in row(a.name, a.shared || !a.mine ? "person.2.crop.square.stack" : "rectangle.stack", .route(.album(a.id))) }
                }
            case .music:
                row("首頁", "house", .music)
                row("電台", "dot.radiowaves.left.and.right", .radio)
                Section {
                    row("專輯", "square.stack", .route(.musicAlbums))
                    row("演出者", "music.mic", .route(.musicArtists))
                    row("歌曲", "music.note", .route(.musicTracks(.all)))
                    row("播放清單", "music.note.list", .route(.playlists))
                } header: {
                    HStack {
                        Text("資料庫")
                        Spacer()
                        MacSourceMenu()
                    }
                }
                if !musicCache.playlists.isEmpty {
                    Section("播放清單", isExpanded: $musicOpen) {
                        ForEach(musicCache.playlists) { p in
                            Label { Text(p.name) } icon: { CoverArt(id: p.coverId, radius: 4, maxPixel: 60).frame(width: 20, height: 20) }
                                .tag(MacPage.route(.playlist(p.id)))
                        }
                    }
                }
            case .files:
                Section("檔案") {
                    row("首頁", "house", .route(.filesHome))
                    row("最近項目", "clock", .route(.filesRecent))
                    row("共用", "person.2", .route(.filesShared))
                    row("最近刪除", "trash", .route(.filesTrash))
                }
                Section("位置", isExpanded: $filesOpen) {
                    ForEach(files.libs) { l in row(l.name, "externaldrive", .route(.drive(lib: l.id, dir: ""))) }
                }
                Section("這台 Mac") {
                    row("備份", "arrow.triangle.2.circlepath.icloud", .route(.backup))
                }
            }
        }
        .listStyle(.sidebar)
    }

    private func row(_ title: String, _ icon: String, _ p: MacPage) -> some View {
        Label(title, systemImage: icon).tag(p)
    }

    @ViewBuilder private var root: some View {
        switch page {
        case .photos: PhotosScreen()
        case .music: MacMusicHome()
        case .radio: MacRadioPage()
        case .route(let r): RouteView(route: r, path: $path)
        }
    }




    private func loadSidebar() async {
        async let a = try? Api.albums()
        async let l = files.libs.isEmpty ? try? Api.libraries() : nil
        if let v = await a { albums = v }
        if let v = await l { files.libs = v }
        if musicCache.playlists.isEmpty, let v = try? await Api.playlists() { musicCache.playlists = v }
        // The music source menu offers every library; the summary lists them.
        if let s = try? await Api.musicSummary() {
            musicCache.summary = s
            LibScope.music.offered = s.sources
        }
    }
}

/** The 我的帳號 window (⌘,), as Settings is on other Mac apps. */
struct MacSettings: View {
    @State private var auth = Auth.shared
    @State private var path: [Route] = []

    var body: some View {
        Group {
            if auth.session == nil {
                EmptyState(icon: "person.crop.circle", title: "尚未登入", message: "")
            } else {
                NavigationStack(path: $path) {
                    AccountScreen().navigationDestination(for: Route.self) { RouteView(route: $0, path: $path) }
                }
            }
        }
        .frame(minWidth: 560, idealWidth: 640, minHeight: 480, idealHeight: 720)
    }
}
#endif
