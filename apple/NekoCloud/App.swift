import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

@main
struct NekoCloudApp: App {
    init() {
        #if os(iOS)
        Backup.registerBackgroundTask()
        #endif
        LanRoute.start()
    }
    var body: some Scene {
        WindowGroup {
            Root()
                // The system Camera opens nekocloud://pair links from the web's QR code here.
                .onOpenURL { url in if Auth.shared.session == nil { PairFlow.shared.start(url.absoluteString) } }
        }
        #if os(macOS)
        .defaultSize(width: 1200, height: 800)
        .commands { MacCommands() }
        #else
        .backgroundTask(.urlSession(BackupUploads.sessionId)) { await BackupUploads.shared.events() }
        #endif
        // A separate #if: a postfix #if above may hold modifiers only.
        #if os(macOS)
        Window("相片", id: Viewer.windowId) {
            ViewerScreen()
                .frame(minWidth: 640, minHeight: 480)
                .onDisappear { Viewer.shared.open = false } // closed with the window's own button
        }
        .defaultSize(width: 1100, height: 760)
        .restorationBehavior(.disabled)
        .commandsRemoved() // opened from a photo only, not from the Window menu
        Settings { MacSettings() }
        #endif
    }
}

#if os(macOS)
extension Viewer { static let windowId = "viewer" }

/**
 * What the menu bar acts on: the main window last brought to the front. Kept here rather than as a focused
 * value, because the menu bar's commands are built once and never see a focused value arrive.
 */
struct RootNav {
    let select: (Int) -> Void
    let open: (Route) -> Void
    static var current: RootNav?
}

struct MacCommands: Commands {
    private let tabs = ["相片", "相簿", "音樂", "檔案", "搜尋"]

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            SettingsLink { Text("我的帳號") }.keyboardShortcut(",")
        }
        CommandGroup(before: .sidebar) {
            ForEach(tabs.indices, id: \.self) { i in
                Button(tabs[i]) { RootNav.current?.select(i) }
                    .keyboardShortcut(KeyEquivalent(Character(String(i + 1))))
            }
            Divider()
        }
        CommandMenu("控制") { MacPlaybackMenu() }
    }
}

/**
 * Music.app's 控制 menu. The menu bar doesn't follow the player's state, so the items stay enabled and do nothing
 * while no song is loaded. Space plays and pauses from a song table: here it would take spaces from text fields.
 */
private struct MacPlaybackMenu: View {
    private var music: Music { .shared }

    var body: some View {
        Button("播放／暫停") { music.toggle() }
        Button("下一首") { if music.current != nil { music.next() } }.keyboardShortcut(.rightArrow)
        Button("上一首") { if music.current != nil { music.previous() } }.keyboardShortcut(.leftArrow)
        Divider()
        Button("提高音量") { music.volume = min(1, (music.volume * 10 + 1).rounded() / 10) }.keyboardShortcut(.upArrow)
        Button("降低音量") { music.volume = max(0, (music.volume * 10 - 1).rounded() / 10) }.keyboardShortcut(.downArrow)
        Divider()
        Button("前往目前歌曲") { if let id = music.current?.albumId { RootNav.current?.open(.musicAlbum(id)) } }
            .keyboardShortcut("l")
    }
}
#endif

/**
 * QR pairing, kept outside the views: the one-time code is spent on claim, so leaving the
 * login screen while waiting for web approval must not drop the polling.
 */
@Observable final class PairFlow {
    static let shared = PairFlow()
    private(set) var verifyCode: String?
    private(set) var busy = false
    var error: String?
    private var task: Task<Void, Never>?

    func start(_ raw: String) {
        guard !busy else { return }
        busy = true; error = nil
        task = Task {
            defer { busy = false; verifyCode = nil }
            do {
                var r = try await Api.claimPair(raw)
                // The web approves within the code's 3-minute life; poll every 2 s until then.
                for _ in 0..<90 {
                    guard case let .waiting(_, _, _, code, _) = r else { break }
                    verifyCode = code
                    try await Task.sleep(for: .seconds(2))
                    r = try await Api.pollPair(r)
                }
                switch r {
                case .done(let s): Auth.shared.set(s)
                case .waiting: error = "網頁未在時限內核准。請在網頁重新產生 QR Code 後再試一次。"
                }
            } catch is CancellationError {
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func cancel() { task?.cancel() }
}

enum Route: Hashable {
    case account, favorites, videos, people, places, deleted, shares, duplicates
    case album(String)
    case person(Person)
    case place(String)
    case folder(lib: String, dir: String, title: String)
    case drive(lib: String, dir: String)
    case filesHome, filesRecent, filesShared, filesTrash
    case search, backup, backupTarget, backupItems, allAlbums, memories
    case musicAlbum(String), musicAlbums, musicArtist(String), musicArtists, musicTracks(TrackListKind), playlists, playlist(String)
}

struct Root: View {
    @State private var auth = Auth.shared
    @State private var toast = Toast.shared
    @State private var music = Music.shared
    @State private var home = Home.shared
    @State private var tab = 0
    @State private var paths = Array(repeating: [Route](), count: 5)
    /** Pages the Files tab went back from, newest last, for its forward button. */
    @State private var filesForward: [Route] = []
    @Namespace private var photoNS
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Group {
            if auth.session == nil {
                LoginScreen()
            } else {
                main
                .bottomBarAccessory(
                    showPhotosPill: tab == 0 && paths[0].isEmpty && !home.selecting,
                    showMiniPlayer: music.current != nil
                )
                .nowPlayingCover(isPresented: $music.showNowPlaying)
                .environment(\.photoNamespace, photoNS)
                .viewerCover()
                .storyCover()
            }
        }
        #if os(iOS)
        .onChange(of: paths[3]) { old, new in trackForward(&filesForward, old: old, new: new) }
        #endif
        .overlay(alignment: .bottom) {
            if let m = toast.message {
                Text(m).font(.subheadline).padding(.horizontal, 18).padding(.vertical, 12)
                    .background(.regularMaterial, in: .capsule).shadow(color: .black.opacity(0.15), radius: 8, y: 2)
                    .padding(.bottom, 100).padding(.horizontal, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.3), value: auth.session == nil)
        .animation(.easeOut(duration: 0.2), value: toast.message)
        .onChange(of: auth.session) {
            if auth.session == nil {
                paths = Array(repeating: [], count: 5); filesForward = []; tab = 0; Viewer.shared.open = false; music.stop()
                #if os(iOS)
                HeroFlightCoordinator.shared.reset()
                #endif
            }
        }
        .onChange(of: phase) { if phase == .active && auth.session != nil { Task { await Backup.shared.runIfEnabled() } } }
    }

    /** The Mac lists every page in one sidebar, as Photos, Music and Finder do; iOS and iPadOS keep the tab bar. */
    @ViewBuilder private var main: some View {
        #if os(macOS)
        MacRoot()
        #else
                // Tapping 相片 again at its root scrolls to the newest photo (the grid is oldest-first, newest at the bottom).
                TabView(selection: Binding(get: { tab }, set: { t in
                    if t == 0 && tab == 0 && paths[0].isEmpty && !home.selecting { home.showNewest() }
                    tab = t
                })) {
                    Tab("相片", systemImage: "photo.on.rectangle.angled", value: 0) { stack(0) { PhotosScreen() } }
                    Tab("相簿", systemImage: "rectangle.stack", value: 1) { stack(1) { AlbumsScreen(path: $paths[1]) } }
                    Tab("音樂", systemImage: "music.note", value: 2) { stack(2) { MusicScreen() } }
                    Tab("檔案", systemImage: "folder", value: 3) { stack(3) { FilesScreen(path: $paths[3]).toolbar { filesHistory(root: true) } } }
                    Tab(value: 4, role: .search) { stack(4) { SearchScreen() } }
                }
                .tabViewStyle(.sidebarAdaptable)
                .detachedSearchTab()
                .minimizeTabBarOnScroll()
        #endif
    }

    private func stack<V: View>(_ i: Int, @ViewBuilder _ root: () -> V) -> some View {
        NavigationStack(path: $paths[i]) {
            root().navigationDestination(for: Route.self) { r in
                if i == 3 {
                    RouteView(route: r, path: $paths[i]).toolbar { filesHistory(root: false) }
                } else {
                    RouteView(route: r, path: $paths[i])
                }
            }
        }
    }

    /**
     * The Files app's back/forward pair. The root draws both in one glass capsule; pushed pages keep the
     * system back button (so edge-swipe back still works) and add forward beside it when there is one.
     */
    @ToolbarContentBuilder private func filesHistory(root: Bool) -> some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            if root {
                Button("上一頁", systemImage: "chevron.left") { paths[3].removeLast() }.disabled(paths[3].isEmpty)
            }
            if root || !filesForward.isEmpty {
                Button("下一頁", systemImage: "chevron.right") {
                    if let r = filesForward.last { paths[3].append(r) }
                }
                .disabled(filesForward.isEmpty)
            }
        }
    }

}

/** The page for a route; every navigation stack in the app pushes these. */
struct RouteView: View {
    let route: Route
    @Binding var path: [Route]

    var body: some View {
        switch route {
        case .account: AccountScreen()
        case .favorites:
            FeedScreen(title: "我的最愛", empty: EmptyState(icon: "star", title: "還沒有我的最愛", message: "點一下相片上的愛心，相片就會出現在這裡。"),
                       feed: Feed { try await Api.timeline(cursor: $0, fav: true) })
        case .videos:
            FeedScreen(title: "影片", empty: EmptyState(icon: "film", title: "沒有影片", message: "NAS 上的影片會出現在這裡。"),
                       feed: Feed { try await Api.timeline(cursor: $0, kind: "video") })
        case .people: PeopleScreen()
        case .places: PlacesScreen()
        case .deleted: DeletedScreen()
        case .album(let id): AlbumScreen(id: id)
        case .person(let p): PersonScreen(person: p)
        case .shares: LinksScreen()
        case .duplicates: DuplicatesScreen()
        case .place(let name):
            FeedScreen(title: name, empty: EmptyState(icon: "mappin", title: "沒有相片", message: ""),
                       feed: Feed { try await Api.timeline(cursor: $0, place: name) })
        case .folder(let lib, let dir, let title): FolderScreen(lib: lib, dir: dir, title: title)
        case .drive(let lib, let dir): DriveScreen(lib: lib, dir: dir, path: $path)
        #if os(macOS)
        case .filesHome: MacFilesHome(path: $path)
        #else
        case .filesHome: FilesHomeScreen(path: $path)
        #endif
        case .filesRecent: RecentFilesScreen(path: $path)
        case .filesShared: SharedFilesScreen()
        case .filesTrash: FileTrashScreen()
        case .search: SearchScreen()
        case .backup: BackupScreen()
        case .backupTarget: BackupTargetScreen()
        case .backupItems: BackupItemsScreen()
        case .allAlbums: AllAlbumsScreen()
        case .memories: MemoriesScreen()
        #if os(macOS)
        case .musicAlbum(let id): MacAlbumPage(id: id)
        case .musicAlbums: MacAlbumsPage()
        case .musicArtist(let id): MacArtistPage(id: id)
        case .musicArtists: MacArtistsPage()
        case .musicTracks(let kind): MacSongsPage(kind: kind)
        case .playlists: MacPlaylistsPage()
        case .playlist(let id): MacPlaylistPage(id: id)
        #else
        case .musicAlbum(let id): MusicAlbumScreen(id: id)
        case .musicAlbums: MusicAlbumsScreen()
        case .musicArtist(let id): MusicArtistScreen(id: id)
        case .musicArtists: MusicArtistsScreen()
        case .musicTracks(let kind): TrackListScreen(kind: kind)
        case .playlists: PlaylistsScreen()
        case .playlist(let id): PlaylistScreen(id: id)
        #endif
        }
    }
}

/**
 * Keeps [forward] in step with a navigation path, newest last: going back saves the pages left,
 * going forward walks them, and going anywhere else forgets them, as a browser does.
 */
func trackForward(_ forward: inout [Route], old: [Route], new: [Route]) {
    if new.count < old.count, old.starts(with: new) {
        forward += old[new.count...].reversed()
    } else if new.count > old.count, new.starts(with: old) {
        for r in new[old.count...] {
            if forward.last == r { forward.removeLast() } else { forward = []; break }
        }
    } else {
        forward = []
    }
}

private extension View {
    /** Detaches Tab(role: .search) into the standalone circular search button on iOS 26/27+. */
    @ViewBuilder func detachedSearchTab() -> some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            tabViewSearchActivation(.searchTabSelection)
        } else {
            self
        }
    }

    /** Minimizes the tab bar on scroll just like Apple Photos / Music on iOS 26/27+. */
    @ViewBuilder func minimizeTabBarOnScroll() -> some View {
        #if os(iOS)
        if #available(iOS 26.0, *) {
            tabBarMinimizeBehavior(.onScrollDown)
        } else {
            self
        }
        #else
        self
        #endif
    }

    /**
     * Native iOS 26/27 bottom accessory: shows the Photos 年/月/全部 pill on the Photos root (so it smoothly
     * collapses between the minimized tab icon and search circle just like Apple Photos / Apple Music),
     * or the MiniPlayer everywhere else while music is playing.
     */
    @ViewBuilder func bottomBarAccessory(showPhotosPill: Bool, showMiniPlayer: Bool) -> some View {
        #if os(iOS)
        if #available(iOS 26.1, *) {
            tabViewBottomAccessory(isEnabled: showPhotosPill || showMiniPlayer) {
                if showPhotosPill {
                    LibraryModePill(inAccessory: true)
                } else if showMiniPlayer {
                    MiniPlayerAccessory()
                }
            }
        } else {
            safeAreaInset(edge: .bottom) { if showMiniPlayer { MiniPlayer().padding(.vertical, 10).background(.bar) } }
        }
        #else
        self // the Mac plays from the capsule over the page (MacPlayerCapsule)
        #endif
    }

    /**
     * Full-screen photo viewer: on iOS, ViewerScreen mounts in a root overlay only AFTER HeroFlightCoordinator's
     * 120Hz UIKit GPU lift finishes (and tears down only AFTER the close flight lands!), keeping tap latency at 0ms
     * without ever invalidating Root or TabView. On macOS, opens in its own window.
     */
    @ViewBuilder func viewerCover() -> some View {
        #if os(iOS)
        ZStack {
            self
            ViewerOverlayHost()
        }
        #else
        MacViewerHost { self }
        #endif
    }
}

#if os(iOS)
/** Isolated observer so Viewer.shared.open / hidingForFlight never re-renders TabView or PhotoGrid! */
private struct ViewerOverlayHost: View {
    @State private var v = Viewer.shared

    var body: some View {
        if v.open {
            ViewerScreen()
                .opacity(v.hidingForFlight ? 0 : 1)
                .zIndex(30)
        }
    }
}
#else
/** The viewer gets its own window, so it can be resized or go full screen next to the library. */
private struct MacViewerHost<Content: View>: View {
    @State private var v = Viewer.shared
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @ViewBuilder let content: () -> Content

    var body: some View {
        content().onChange(of: v.open) {
            if v.open { openWindow(id: Viewer.windowId) } else { dismissWindow(id: Viewer.windowId) }
        }
    }
}
#endif

struct LoginScreen: View {
    @State private var server = Auth.shared.lastServer.replacingOccurrences(of: "http://", with: "")
    @State private var user = ""
    @State private var pass = ""
    @State private var busy = false
    @State private var loginError: String?
    @State private var pair = PairFlow.shared
    private var error: String? { loginError ?? pair.error }

    var body: some View {
        NavigationStack {
            if let code = pair.verifyCode {
                Form {
                    Section {
                        VStack(spacing: 16) {
                            Text("等待網頁核准").font(.title2.bold())
                            Text("請確認電腦網頁上顯示相同的核對碼，再按「核准並登入」。").font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                            Text(code).font(.system(size: 44, design: .monospaced))
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 8)
                    }
                    .listRowBackground(Color.clear)
                    Section { Button("取消", role: .cancel) { pair.cancel() }.frame(maxWidth: .infinity) }
                }
                .formStyle(.grouped).frame(maxWidth: 520).frame(maxWidth: .infinity)
            } else {
                form
            }
        }
    }

    private var form: some View {
            Form {
                Section {
                    VStack(spacing: 12) {
                        Image(systemName: "cloud.fill").font(.system(size: 44)).foregroundStyle(Color.accent)
                        Text("連線到你的 NAS").font(.title2.bold())
                        #if os(iOS)
                        Text("在電腦上開啟 Neko Cloud 網頁，從右上角選擇「掃碼配對手機」，再用 iPhone 的相機掃描畫面上的 QR Code。").font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        #else
                        Text("在 Neko Cloud 網頁右上角選擇「掃碼配對手機」並複製配對連結，再按「貼上配對連結」。").font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        #endif
                        if pair.busy { ProgressView() }
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 8)
                }
                .listRowBackground(Color.clear)
                #if os(macOS)
                Section {
                    Button("貼上配對連結", systemImage: "doc.on.clipboard") {
                        let s = NSPasteboard.general.string(forType: .string) ?? ""
                        loginError = nil
                        pair.start(s.range(of: "nekocloud://pair?").map { String(s[$0.lowerBound...]) } ?? s)
                    }
                    .disabled(pair.busy)
                }
                #endif
                Section {
                    TextField("NAS 位址", text: Binding(get: { server }, set: { v in
                        // A pasted pairing link signs in directly, even when pasted after the remembered address.
                        if let r = v.range(of: "nekocloud://pair?") { loginError = nil; pair.start(String(v[r.lowerBound...])) } else { server = v }
                    }), prompt: Text("nas.local:8080 或貼上配對連結"))
                        .textContentType(.URL)
                    #if os(iOS)
                        .keyboardType(.URL).textInputAutocapitalization(.never)
                    #endif
                    TextField("帳號", text: $user)
                        .textContentType(.username)
                    #if os(iOS)
                        .textInputAutocapitalization(.never)
                    #endif
                    SecureField("密碼", text: $pass).textContentType(.password).onSubmit(go)
                } footer: {
                    if let error { Text(error).foregroundStyle(.red) }
                }
                .autocorrectionDisabled()
                Section {
                    Button(action: go) {
                        HStack { Spacer(); if busy { ProgressView() } else { Text("登入").bold() }; Spacer() }
                    }
                    .disabled(server.isEmpty || user.isEmpty || pass.isEmpty)
                }
            }
            .formStyle(.grouped)
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
    }

    private func go() {
        guard !busy, !pair.busy, !server.isEmpty, !user.isEmpty, !pass.isEmpty else { return }
        busy = true; loginError = nil; pair.error = nil
        Task {
            do { Auth.shared.set(try await Api.login(server: server, user: user.trimmingCharacters(in: .whitespaces), password: pass)) }
            catch { self.loginError = error.localizedDescription }
            busy = false
        }
    }
}

/** The system share sheet for downloaded files or a link; on iOS [done] runs once the sheet closes. */
func presentShare(_ items: [Any], done: (() -> Void)? = nil) {
    #if os(iOS)
    guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first, var top = scene.keyWindow?.rootViewController else { done?(); return }
    while let p = top.presentedViewController { top = p }
    let vc = UIActivityViewController(activityItems: items, applicationActivities: nil)
    vc.completionWithItemsHandler = { _, _, _, _ in done?() }
    vc.popoverPresentationController?.sourceView = top.view
    vc.popoverPresentationController?.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.maxY - 80, width: 1, height: 1)
    top.present(vc, animated: true)
    #else
    guard let view = NSApp.keyWindow?.contentView else { return }
    NSSharingServicePicker(items: items).show(relativeTo: CGRect(x: view.bounds.midX, y: 40, width: 1, height: 1), of: view, preferredEdge: .minY)
    #endif
}
