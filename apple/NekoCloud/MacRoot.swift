#if os(macOS)
import SwiftUI

/** A sidebar row: the two pages without a route of their own, or any route's page. */
enum MacPage: Hashable {
    case photos, music
    case route(Route)
}

/**
 * The Mac main window: one sidebar listing every page, as Photos, Music and Finder do, with the
 * chosen page in a navigation stack beside it. The pages themselves are the ones iOS pushes.
 */
struct MacRoot: View {
    @State private var page: MacPage = .photos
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

    /** ⌘1–⌘5, in the order the iOS tabs use. */
    private static let shortcutPages: [MacPage] = [.photos, .route(.allAlbums), .music, .route(.filesHome), .route(.search)]

    var body: some View {
        NavigationSplitView {
            sidebar.navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 320)
        } detail: {
            NavigationStack(path: $path) {
                withPlayer(root).navigationDestination(for: Route.self) { withPlayer(RouteView(route: $0, path: $path)) }
            }
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    if !forward.isEmpty {
                        Button("下一頁", systemImage: "chevron.right") { if let r = forward.last { path.append(r) } }
                    }
                }
            }
        }
        .inspector(isPresented: Binding(get: { playerPane != nil }, set: { if !$0 { playerPane = nil } })) {
            if let k = playerPane { MacPlayerPane(kind: k).inspectorColumnWidth(min: 280, ideal: 340, max: 460) }
        }
        .onChange(of: music.current == nil) { if music.current == nil { playerPane = nil } }
        .frame(minWidth: 760, minHeight: 520)
        .onChange(of: page) { path = []; forward = [] }
        .onChange(of: path) { old, new in trackForward(&forward, old: old, new: new) }
        .focusedSceneValue(\.rootNav, RootNav(
            select: { page = Self.shortcutPages[$0] },
            open: { r in if path.last != r { path.append(r) } }
        ))
        .task { await loadSidebar() }
    }

    private var sidebar: some View {
        List(selection: Binding<MacPage?>(get: { page }, set: { if let p = $0 { page = p } })) {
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
            Section("音樂", isExpanded: $musicOpen) {
                row("首頁", "house", .music)
                row("專輯", "square.stack", .route(.musicAlbums))
                row("演出者", "music.mic", .route(.musicArtists))
                row("歌曲", "music.note", .route(.musicTracks(.all)))
                row("播放清單", "music.note.list", .route(.playlists))
            }
            Section("檔案", isExpanded: $filesOpen) {
                row("首頁", "house", .route(.filesHome))
                row("最近項目", "clock", .route(.filesRecent))
                row("共用", "person.2", .route(.filesShared))
                ForEach(files.libs) { l in row(l.name, "externaldrive", .route(.drive(lib: l.id, dir: ""))) }
                row("最近刪除", "trash", .route(.filesTrash))
            }
            Section("這台 Mac") {
                row("備份", "arrow.triangle.2.circlepath.icloud", .route(.backup))
            }
        }
        .listStyle(.sidebar)
    }

    /** The player goes on every page of the stack: toolbar items on the split view land in the sidebar's column. */
    private func withPlayer(_ page: some View) -> some View {
        page.toolbar { if music.current != nil { MacPlayerToolbar(pane: $playerPane) } }
    }

    private func row(_ title: String, _ icon: String, _ p: MacPage) -> some View {
        Label(title, systemImage: icon).tag(p)
    }

    @ViewBuilder private var root: some View {
        switch page {
        case .photos: PhotosScreen()
        case .music: MacMusicHome()
        case .route(let r): RouteView(route: r, path: $path)
        }
    }

    private func loadSidebar() async {
        async let a = try? Api.albums()
        async let l = files.libs.isEmpty ? try? Api.libraries() : nil
        if let v = await a { albums = v }
        if let v = await l { files.libs = v }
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
