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
    }
}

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
                case .waiting: error = "等待網頁核准逾時，請重新產生 QR Code。"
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
    case filesRecent, filesShared, filesTrash
    case search, backup, backupTarget, allAlbums, memories
    case musicAlbum(String), musicAlbums, musicArtist(String), musicArtists, musicTracks(TrackListKind), playlists, playlist(String)
}

struct Root: View {
    @State private var auth = Auth.shared
    @State private var viewer = Viewer.shared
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
                TabView(selection: $tab) {
                    Tab("相片", systemImage: "photo.on.rectangle.angled", value: 0) { stack(0) { PhotosScreen() } }
                    Tab("相簿", systemImage: "rectangle.stack", value: 1) { stack(1) { AlbumsScreen(path: $paths[1]) } }
                    Tab("音樂", systemImage: "music.note", value: 2) { stack(2) { MusicScreen() } }
                    Tab("檔案", systemImage: "folder", value: 3) { stack(3) { FilesScreen(path: $paths[3]).toolbar { filesHistory(root: true) } } }
                    Tab(value: 4, role: .search) { stack(4) { SearchScreen() } }
                }
                .tabViewStyle(.sidebarAdaptable)
                .detachedSearchTab()
                .minimizeTabBarOnScroll()
                .tint(tab == 2 ? Color.musicAccent : nil)
                .bottomBarAccessory(
                    showPhotosPill: tab == 0 && paths[0].isEmpty && !home.selecting,
                    showMiniPlayer: music.current != nil
                )
                .nowPlayingCover(isPresented: $music.showNowPlaying)
                .environment(\.photoNamespace, photoNS)
                .viewerCover(isPresented: $viewer.open, from: viewer.current, in: photoNS)
                .storyCover()
            }
        }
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
        .onChange(of: auth.session) { if auth.session == nil { paths = Array(repeating: [], count: 5); filesForward = []; tab = 0; viewer.open = false; music.stop() } }
        .onChange(of: phase) { if phase == .active && auth.session != nil { Task { await Backup.shared.runIfEnabled() } } }
        .onChange(of: paths[3]) { old, new in
            if new.count < old.count, old.starts(with: new) {
                filesForward += old[new.count...].reversed()
            } else if new.count > old.count, new.starts(with: old) {
                // Going forward walks the saved pages; going anywhere else forgets them, as a browser does.
                for r in new[old.count...] {
                    if filesForward.last == r { filesForward.removeLast() } else { filesForward = []; break }
                }
            } else {
                filesForward = []
            }
        }
    }

    private func stack<V: View>(_ i: Int, @ViewBuilder _ root: () -> V) -> some View {
        NavigationStack(path: $paths[i]) {
            root().navigationDestination(for: Route.self) { r in
                if i == 3 {
                    destination(r, $paths[i]).toolbar { filesHistory(root: false) }
                } else {
                    destination(r, $paths[i])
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

    @ViewBuilder private func destination(_ r: Route, _ path: Binding<[Route]>) -> some View {
        switch r {
        case .account: AccountScreen()
        case .favorites:
            FeedScreen(title: "我的最愛", empty: EmptyState(icon: "star", title: "還沒有我的最愛", message: "在相片上點星號，就會出現在這裡。"),
                       feed: Feed { try await Api.timeline(cursor: $0, fav: true) })
        case .videos:
            FeedScreen(title: "影片", empty: EmptyState(icon: "film", title: "沒有影片", message: "NAS 上的影片會出現在這裡。"),
                       feed: Feed { try await Api.timeline(cursor: $0, kind: "video") })
        case .people: PeopleScreen()
        case .places: PlacesScreen()
        case .deleted: DeletedScreen()
        case .album(let id): AlbumScreen(id: id)
        case .person(let p): PersonScreen(person: p)
        case .shares: SharesScreen()
        case .duplicates: DuplicatesScreen()
        case .place(let name):
            FeedScreen(title: name, empty: EmptyState(icon: "mappin", title: "沒有相片", message: ""),
                       feed: Feed { try await Api.timeline(cursor: $0, place: name) })
        case .folder(let lib, let dir, let title): FolderScreen(lib: lib, dir: dir, title: title)
        case .drive(let lib, let dir): DriveScreen(lib: lib, dir: dir, path: path)
        case .filesRecent: RecentFilesScreen(path: path)
        case .filesShared: SharedFilesScreen()
        case .filesTrash: FileTrashScreen()
        case .search: SearchScreen()
        case .backup: BackupScreen()
        case .backupTarget: BackupTargetScreen()
        case .allAlbums: AllAlbumsScreen()
        case .memories: MemoriesScreen()
        case .musicAlbum(let id): MusicAlbumScreen(id: id)
        case .musicAlbums: MusicAlbumsScreen()
        case .musicArtist(let id): MusicArtistScreen(id: id)
        case .musicArtists: MusicArtistsScreen()
        case .musicTracks(let kind): TrackListScreen(kind: kind)
        case .playlists: PlaylistsScreen()
        case .playlist(let id): PlaylistScreen(id: id)
        }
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
        safeAreaInset(edge: .bottom) { if showMiniPlayer { MiniPlayer().padding(.vertical, 8).background(.bar) } }
        #endif
    }

    /**
     * Full-screen photo viewer: on iOS, presents in a root overlay with Apple Photos' solid hero flight
     * (photo lifts solidly out of its tile leaving a page-background cutout hole, follows interactive
     * drag-down over the live grid, and flies solidly back into its tile without fading). On macOS, a large sheet.
     */
    @ViewBuilder func viewerCover(isPresented: Binding<Bool>, from id: String?, in ns: Namespace.ID) -> some View {
        #if os(iOS)
        ZStack {
            self
            ViewerHeroOverlay()
        }
        #else
        sheet(isPresented: isPresented, onDismiss: {
            Viewer.shared.presenting = false
            Viewer.shared.ownerId = nil
        }) {
            ViewerScreen().frame(minWidth: 900, minHeight: 640)
        }
        #endif
    }
}

#if os(iOS)
/** Root-level iOS photo viewer host implementing Apple Photos' solid hero lift, drag-down, and fly-back transition. */
private struct ViewerHeroOverlay: View {
    @State private var v = Viewer.shared

    var body: some View {
        if v.phase != .closed {
            GeometryReader { geo in
                let screen = geo.frame(in: .global)
                let showLive = (v.phase == .open && !v.isDraggingDown)
                let showHero = (v.phase == .opening || v.phase == .closing || v.isDraggingDown)

                ZStack {
                    // Fading backdrop behind the flying photo so dragging/closing reveals the live grid & hollow slot.
                    Color.page
                        .opacity(v.backdropOpacity)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)

                    // Live interactive viewer (horizontal paging, zoom, video, filmstrip, toolbars).
                    // Stays hit-testable during interactive drag-down so the active DragGesture tracks cleanly.
                    ViewerScreen()
                        .opacity(showLive ? 1 : 0)
                        .allowsHitTesting(v.phase == .open)

                    // Solid flying hero photo: alpha stays 1.0 throughout open, drag-down, and close flights!
                    if showHero {
                        let rect = currentHeroRect(screen: screen)
                        HeroFlightImage(asset: v.currentAsset, image: v.heroImage)
                            .frame(width: max(rect.width, 1), height: max(rect.height, 1))
                            .clipped()
                            .position(x: rect.midX - screen.minX, y: rect.midY - screen.minY)
                            .allowsHitTesting(false)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
            .ignoresSafeArea()
            .zIndex(30)
        }
    }

    private func currentHeroRect(screen: CGRect) -> CGRect {
        if v.isDraggingDown {
            let base = v.destRect(in: v.pageRect.width > 0 ? v.pageRect : screen)
            let w = base.width * v.dragScale
            let h = base.height * v.dragScale
            return CGRect(
                x: base.midX + v.dragOffset.width - w / 2,
                y: base.midY + v.dragOffset.height - h / 2,
                width: w,
                height: h
            )
        }
        return v.heroRect
    }
}

private struct HeroFlightImage: View {
    let asset: Asset?
    let image: UIImage?

    var body: some View {
        if let image {
            Image(uiImage: image)
                .resizable()
                .aspectRatio(contentMode: .fill)
        } else if let asset, !asset.isLocal, let u = Api.thumbURL(asset.id),
                  let cg = ImageStore.shared.cached(u, maxPixel: 1024) ?? ImageStore.shared.cached(u, maxPixel: 256) {
            Image(decorative: cg, scale: 1)
                .resizable()
                .aspectRatio(contentMode: .fill)
        } else if let asset {
            Thumb(asset: asset, maxPixel: 256, compact: true)
        } else {
            Color.placeholder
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
                        Text("在電腦開 Neko Cloud 網頁，從右上角選「掃碼配對手機」，再用 iPhone 的相機掃描畫面上的 QR Code。").font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        #else
                        Text("在 Neko Cloud 網頁右上角選「掃碼配對手機」並複製配對連結，貼到下方「NAS 位址」即可登入。").font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        #endif
                        if pair.busy { ProgressView() }
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 8)
                }
                .listRowBackground(Color.clear)
                Section {
                    TextField("NAS 位址", text: Binding(get: { server }, set: { v in
                        // A pasted pairing link signs in directly.
                        if v.trimmingCharacters(in: .whitespaces).hasPrefix("nekocloud://pair?") { loginError = nil; pair.start(v) } else { server = v }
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

struct AccountScreen: View {
    @State private var confirm = false
    @State private var backup = Backup.shared
    @State private var admin = AdminAccess()
    var body: some View {
        let s = Auth.shared.session
        Form {
            Section {
                HStack(spacing: 14) {
                    Avatar(name: s?.username ?? "", size: 52)
                    VStack(alignment: .leading) {
                        Text(s?.username ?? "").font(.headline)
                        Text(s?.server ?? "").font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                NavigationLink(value: Route.backup) {
                    HStack {
                        Label("相片備份", systemImage: "icloud.and.arrow.up")
                        Spacer()
                        Text(backupStatus).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
            if admin.isAdmin {
                AdminEntry(failed: admin.failed) { admin.open = true }
            }
            Section {
                Button("清除縮圖快取") { ImageStore.shared.clear(); Toast.shared.show("已清除縮圖快取") }
                Button("登出", role: .destructive) { confirm = true }
            } footer: { Text("版本 0.1.0") }
        }
        .formStyle(.grouped)
        .navigationTitle("帳號")
        .adminCover(isPresented: $admin.open)
        .task(id: s?.token) { await admin.refresh() }
        .onChange(of: admin.open) { if !admin.open { Task { await admin.refreshFailed() } } }
        .confirmationDialog("登出？", isPresented: $confirm, titleVisibility: .visible) {
            Button("登出", role: .destructive) {
                Task { try? await Api.send("POST", "/logout"); ImageStore.shared.clear(); Auth.shared.set(nil) }
            }
            Button("取消", role: .cancel) {}
        } message: { Text("會停止自動備份") }
    }

    private var backupStatus: String {
        if backup.running { return backup.pending.map { "剩 \($0) 項" } ?? "備份中" }
        if backup.library.isEmpty { return "未設定" }
        if let p = backup.pending { return p == 0 ? "已備份" : "剩 \(p) 項" }
        return backup.enabled ? "已開啟" : "已關閉"
    }
}

/** The system share sheet for downloaded files or a link. */
func presentShare(_ items: [Any]) {
    #if os(iOS)
    guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first, var top = scene.keyWindow?.rootViewController else { return }
    while let p = top.presentedViewController { top = p }
    let vc = UIActivityViewController(activityItems: items, applicationActivities: nil)
    vc.popoverPresentationController?.sourceView = top.view
    vc.popoverPresentationController?.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.maxY - 80, width: 1, height: 1)
    top.present(vc, animated: true)
    #else
    guard let view = NSApp.keyWindow?.contentView else { return }
    NSSharingServicePicker(items: items).show(relativeTo: CGRect(x: view.bounds.midX, y: 40, width: 1, height: 1), of: view, preferredEdge: .minY)
    #endif
}
