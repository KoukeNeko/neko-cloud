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
            .navigationSplitViewColumnWidth(min: 260, ideal: 330, max: 440)
        } detail: {
            NavigationStack(path: $path) {
                root.navigationDestination(for: Route.self) { RouteView(route: $0, path: $path) }
            }
            // Scrolled lists end above the floating player.
            .contentMargins(.bottom, music.current == nil ? 0 : 80, for: .scrollContent)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.window)) } action: { detailFrame = $0 }
            .toolbar {
                // As the Files app's: the root draws 上一頁 and 下一頁 in one capsule; pushed pages keep the system back.
                ToolbarItemGroup(placement: .navigation) {
                    if path.isEmpty {
                        Button("上一頁", systemImage: "chevron.left") {}.disabled(true)
                    }
                    Button("下一頁", systemImage: "chevron.right") { if let r = forward.last { path.append(r) } }
                        .disabled(forward.isEmpty)
                }
            }
        }
        .inspector(isPresented: Binding(get: { playerPane != nil }, set: { if !$0 { playerPane = nil } })) {
            MacPlayerPane(kind: $playerPane).inspectorColumnWidth(min: 240, ideal: 320, max: 440)
        }
        // Defined before the player overlay so detailFrame.minX shares the overlay's origin.
        .coordinateSpace(.named(Self.window))
        // The player floats over the page, as Music.app's does. It sits over the whole window, placed
        // on the detail column, because pushed pages draw above anything layered inside that column.
        .overlay(alignment: .bottomLeading) {
            if music.current != nil, detailFrame.width > 0 {
                // Only the column's x and width: on pushed pages its frame runs past the window's bottom.
                let horizontalInset: CGFloat = detailFrame.width < 460 ? 10 : 16
                let capsuleWidth = max(detailFrame.width - horizontalInset * 2, 0)
                MacPlayerCapsule(pane: $playerPane, availableWidth: capsuleWidth)
                    .frame(width: capsuleWidth)
                    .offset(x: detailFrame.minX + horizontalInset)
                    .padding(.bottom, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.86), value: music.current == nil)
        // 全螢幕歌詞 covers the window, its toolbar included.
        .toolbar(music.showNowPlaying ? .hidden : .automatic, for: .windowToolbar)
        // The design keeps 正在播放 beside the page while something plays; closing it keeps it closed.
        .onChange(of: music.current == nil) { playerPane = music.current == nil ? nil : playerPane ?? .nowPlaying }
        .frame(minWidth: 820, minHeight: 520)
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
        VStack(spacing: 8) {
            railButton(.photos, "相片", "photo.on.rectangle", .photos)
            railButton(.music, "音樂", "music.note", .music)
            railButton(.files, "檔案", "folder", .route(.filesHome))
            Spacer()
            SettingsLink {
                Text(String(Auth.shared.session?.username.prefix(1) ?? "").uppercased())
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(LinearGradient(colors: [Color(white: 0.56), Color(white: 0.28)], startPoint: .topLeading, endPoint: .bottomTrailing), in: .circle)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("我的帳號")
            .padding(.bottom, 14)
        }
        .padding(.top, 6)
        // Wide enough that the window's three buttons sit inside the rail, not over the sidebar.
        .frame(width: 84)
        .frame(maxHeight: .infinity)
        // Darker than the sidebar beside it, so the three parts read apart from the pages.
        .background(Self.railColor.ignoresSafeArea())
    }

    private static let railColor = Color(nsColor: NSColor(name: nil) {
        $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 22 / 255, green: 22 / 255, blue: 24 / 255, alpha: 1)
            : NSColor(red: 226 / 255, green: 226 / 255, blue: 230 / 255, alpha: 1)
    })

    private func railButton(_ s: MacSection, _ title: String, _ icon: String, _ home: MacPage) -> some View {
        let on = section == s
        return RailButton(title: title, icon: icon, on: on, tint: s == .music ? .musicAccent : .accent) { if !on { page = home } }
    }

    private var sidebar: some View {
        // Under 音樂 the chosen row is drawn grey, as Music.app's is, in place of the system's accent highlight.
        List(selection: Binding<MacPage?>(get: { section == .music ? nil : page }, set: { if let p = $0 { page = p } })) {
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
                    .padding(.trailing, 10)
                }
                Section(isExpanded: $musicOpen) {
                    playlistRow("喜好項目", "\(music.favs.count) 首", .route(.musicTracks(.favorites))) {
                        Image(systemName: "heart.fill").font(.system(size: 17)).foregroundStyle(.white)
                            .frame(maxWidth: .infinity, maxHeight: .infinity).background(macLovedGradient)
                    }
                    ForEach(musicCache.playlists) { p in
                        playlistRow(p.name, "\(p.tracks) 首", .route(.playlist(p.id))) { CoverArt(id: p.coverId, radius: 0, maxPixel: 120) }
                    }
                } header: {
                    HStack {
                        Text("播放清單")
                        Spacer()
                        Button("新播放清單", systemImage: "plus") { newPlaylist = ""; naming = true }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.plain)
                    }
                    .padding(.trailing, 10)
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
        .tint(section == .music ? Color.musicAccent : Color.accent)
        .alert("新播放清單", isPresented: $naming) {
            TextField("名稱", text: $newPlaylist)
            Button("建立") {
                Task { await attempt { _ = try await Api.createPlaylist(newPlaylist.trimmingCharacters(in: .whitespaces)); musicCache.playlists = try await Api.playlists() } }
            }
            Button("取消", role: .cancel) {}
        }
    }

    @State private var naming = false
    @State private var newPlaylist = ""

    private func row(_ title: String, _ icon: String, _ p: MacPage) -> some View {
        Label { Text(title) } icon: { SidebarIcon(name: icon, red: section == .music) }
            .tag(p)
            .listRowBackground(chosenBackground(p))
    }

    @ViewBuilder private func chosenBackground(_ p: MacPage) -> some View {
        if section == .music && page == p {
            RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.1)).padding(.horizontal, 10)
        }
    }

    /** A playlist in the sidebar, with its cover and how many songs it has. */
    private func playlistRow<Art: View>(_ title: String, _ count: String, _ p: MacPage, @ViewBuilder art: () -> Art) -> some View {
        HStack(spacing: 10) {
            art().frame(width: 40, height: 40).clipShape(.rect(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Text(count).font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .tag(p)
        .listRowBackground(chosenBackground(p))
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
        if music.favs.isEmpty { await music.loadFavs() } // 喜好項目's count
        if musicCache.playlists.isEmpty, let v = try? await Api.playlists() { musicCache.playlists = v }
        // The music source menu offers every library; the summary lists them.
        if let s = try? await Api.musicSummary() {
            musicCache.summary = s
            LibScope.music.adopt(s)
        }
    }
}

/**
 * One of the rail's three parts, drawn as Discord's server list is: a round icon that becomes a rounded square in
 * its colour under the pointer and while chosen, with a white pill at the rail's edge, short on hover and tall when chosen.
 */
private struct RailButton: View {
    let title: String
    let icon: String
    let on: Bool
    let tint: Color
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        let lit = on || hover
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(lit ? Color.white : Color.secondary)
                .frame(width: 48, height: 48)
                .background(lit ? AnyShapeStyle(tint) : AnyShapeStyle(Color.primary.opacity(0.08)), in: .rect(cornerRadius: lit ? 16 : 24))
                .frame(maxWidth: .infinity)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .leading) {
            UnevenRoundedRectangle(bottomTrailingRadius: 4, topTrailingRadius: 4)
                .fill(.primary)
                .frame(width: 4, height: on ? 40 : hover ? 20 : 0)
                .opacity(on || hover ? 1 : 0)
        }
        .onHover { hover = $0 }
        .animation(.spring(response: 0.25, dampingFraction: 0.8), value: lit)
        .animation(.spring(response: 0.25, dampingFraction: 0.8), value: on)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/** A sidebar row's icon: red under 音樂, as Music.app's are, and white on the selected row. */
private struct SidebarIcon: View {
    let name: String
    let red: Bool
    @Environment(\.backgroundProminence) private var prominence
    var body: some View {
        if red {
            Image(systemName: name).foregroundStyle(prominence == .increased ? Color.white : Color.musicAccent)
        } else {
            Image(systemName: name)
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
