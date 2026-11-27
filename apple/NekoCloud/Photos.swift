import SwiftUI
import QuickLook

extension EnvironmentValues {
    /** Grid tiles and the viewer share it, so a photo zooms from its tile into the viewer and back. */
    @Entry var photoNamespace: Namespace.ID? = nil
}

/** Items deleted or favourited this session, so every open list reflects it without reloading. */
@Observable final class Marks {
    static let shared = Marks()
    var deleted: Set<String> = []
    var favs: Set<String> = []
    private var favsLoaded = false
    func loadFavs() async {
        guard !favsLoaded, let ids = try? await Api.favoriteIds() else { return }
        favs.formUnion(ids); favsLoaded = true
    }

    /** Libraries the user may only look at; their photos hide delete and restore. */
    var viewOnly: Set<String> = []
    private var rolesLoaded = false
    func loadRoles() async {
        guard !rolesLoaded, let libs = try? await Api.libraries() else { return }
        viewOnly = Set(libs.filter { $0.role == "view" }.map(\.id)); rolesLoaded = true
    }
    func canWrite(_ a: Asset) -> Bool { !viewOnly.contains(a.libraryId) }
    /** Ids of selected photos that canWrite refused. */
    var readOnly: Set<String> = []

    /** Everything here belongs to one account; a new sign-in must not see the last one's. */
    func reset() {
        deleted = []; favs = []; favsLoaded = false
        viewOnly = []; rolesLoaded = false; readOnly = []
    }

    /** Flips a favourite at once and puts it back if the NAS refuses. */
    func toggleFav(_ id: String) async {
        let on = !favs.contains(id)
        if on { favs.insert(id) } else { favs.remove(id) }
        do { try await Api.setFavorite(id, on) } catch {
            if on { favs.remove(id) } else { favs.insert(id) }
            Toast.shared.show(error.localizedDescription)
        }
    }
}

/** A paged timeline query, newest first. */
@Observable final class Feed {
    var assets: [Asset] = []
    var loading = false
    var error: String?
    private var next: String?
    private var done = false
    private let load: (String?) async throws -> Timeline

    init(_ load: @escaping (String?) async throws -> Timeline) { self.load = load }

    var visible: [Asset] {
        let gone = Marks.shared.deleted
        return gone.isEmpty ? assets : assets.filter { !gone.contains($0.id) }
    }

    func more() async {
        guard !loading, !done else { return }
        loading = true; defer { loading = false }
        do {
            let t = try await load(next)
            assets += t.assets ?? []
            next = t.next
            done = (t.next ?? "").isEmpty
            error = nil
        } catch is CancellationError {
        } catch { self.error = error.localizedDescription }
    }

    func reload() async { assets = []; next = nil; done = false; await more() }

    /** Loads pages until all of [month] ("2026-06") is in, and returns its oldest photo. */
    func loadUntil(_ month: String) async -> String? {
        while true {
            let olderLoaded = assets.last.map { ($0.takenAt ?? "") < month } ?? false
            if olderLoaded || done || error != nil { return assets.last { ($0.takenAt ?? "").hasPrefix(month) }?.id }
            if loading { try? await Task.sleep(for: .milliseconds(100)) } else { await more() }
        }
    }
}

let filters = ["全部", "相片", "影片", "我的最愛"]

enum LibraryView: Int, CaseIterable, Identifiable {
    case years, months, all
    var id: Int { rawValue }
    var label: String { ["年", "月", "全部"][rawValue] }
}

/** The Photos tab's state; kept across tab switches. */
@Observable final class Home {
    static let shared = Home()
    var filter = 0 { didSet { if filter != oldValue { feed = Home.makeFeed(filter); position = nil } } }
    var feed = Home.makeFeed(0)
    var view = LibraryView.all
    /** The photo at the top of the All grid. */
    var position: String?

    static func makeFeed(_ f: Int) -> Feed {
        Feed { try await Api.timeline(cursor: $0, kind: f == 1 ? "image" : f == 2 ? "video" : nil, fav: f == 3) }
    }

    func jump(to month: String) async {
        view = .all
        if let id = await feed.loadUntil(month) { position = id }
    }
}

/** The photo viewer covers whatever page opened it. */
@Observable final class Viewer {
    static let shared = Viewer()
    var list: [Asset] = []
    var index = 0
    var open = false
    /** The photo on screen, so closing zooms back into its tile. */
    var current: String?
    /** Called after the viewer removes an item (deleted or restored), so the page can drop it too. */
    var onRemove: ((Asset) -> Void)?
}

func openViewer(_ list: [Asset], _ i: Int, onRemove: ((Asset) -> Void)? = nil) {
    let v = Viewer.shared
    v.list = list; v.index = i; v.current = list[safe: i]?.id; v.onRemove = onRemove; v.open = true
}

/** "2026年11月" */
func monthLabel(_ d: Date) -> String {
    let c = Calendar.current.dateComponents([.year, .month], from: d)
    return "\(c.year!)年\(c.month!)月"
}

// MARK: - Grid

private let columnSteps = [3, 5, 7]

/**
 * Square tiles as in Photos: pinch to step between 3, 5 and 7 columns (more on wide screens),
 * long-press for a menu, and with [oldestFirst] the newest photos at the bottom where it opens.
 */
struct PhotoGrid<Header: View>: View {
    let list: [Asset]
    var oldestFirst = false
    var onNearEnd: (() -> Void)? = nil
    var onRemove: ((Asset) -> Void)? = nil
    /** nil when not selecting; a tap then toggles a photo instead of opening it. */
    var selection: Binding<Set<String>?> = .constant(nil)
    /** The photo at the top; set it to scroll there. */
    var position: Binding<String?>? = nil
    /** The photos on screen, as the grid scrolls. */
    var onVisible: (([Asset]) -> Void)? = nil
    /** Below the last row, e.g. the memories under the newest photos. */
    var footer: AnyView? = nil
    @ViewBuilder var header: Header
    @AppStorage("columns") private var columns = 3
    @State private var width: CGFloat = 402
    @State private var adding: Asset?
    @State private var deleting: Asset?
    @State private var byId: [String: Asset] = [:]
    @Environment(\.photoNamespace) private var ns

    var body: some View {
        let shown = oldestFirst ? Array(list.reversed()) : list
        // Tiles keep their iPhone size on wider screens, so an iPad or Mac shows more columns.
        let n = max(columns, Int(width / (402 / CGFloat(columns))))
        ScrollView {
            header
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: n), spacing: 2) {
                ForEach(Array(shown.enumerated()), id: \.element.id) { cell($0.offset, $0.element, shown) }
            }
            .scrollTargetLayout()
            footer
        }
        .softTopEdge()
        .position(position)
        .onChange(of: list.count, initial: true) {
            guard onVisible != nil else { return }
            byId = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        }
        .onScrollTargetVisibilityChange(idType: String.self) { ids in
            guard let onVisible, !ids.isEmpty else { return }
            // Sample endpoints first; O(visible) lookup instead of scanning the entire timeline.
            let visible = ids.compactMap { byId[$0] }
            if !visible.isEmpty { onVisible(visible) }
        }
        .defaultScrollAnchor(oldestFirst ? .bottom : .top)
        .defaultScrollAnchor(oldestFirst ? .bottom : nil, for: .sizeChanges) // older pages arrive above without moving what is on screen
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .simultaneousGesture(MagnifyGesture().onEnded { v in
            guard let i = columnSteps.firstIndex(of: columns) else { columns = 3; return }
            withAnimation(.spring(duration: 0.35)) {
                if v.magnification > 1.15, i > 0 { columns = columnSteps[i - 1] }
                if v.magnification < 0.87, i < columnSteps.count - 1 { columns = columnSteps[i + 1] }
            }
        })
        .sheet(item: $adding) { AlbumPicker(ids: [$0.id]) }
        .confirmationDialog("刪除這個項目？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("刪除", role: .destructive) {
                guard let a = deleting else { return }
                Task { await attempt { try await Api.deletePhoto(a.id); Marks.shared.deleted.insert(a.id); onRemove?(a) } }
            }
            Button("取消", role: .cancel) {}
        } message: { Text("會移到「最近刪除」，之後可以還原。") }
    }

    private func cell(_ i: Int, _ a: Asset, _ shown: [Asset]) -> some View {
        Color.clear.aspectRatio(1, contentMode: .fit)
            .overlay { Thumb(asset: a) }
            .overlay(alignment: .bottomTrailing) {
                if let sel = selection.wrappedValue {
                    let on = sel.contains(a.id)
                    ZStack {
                        if on { Color.white.opacity(0.25) }
                        Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.title3)
                            .symbolRenderingMode(.palette).foregroundStyle(.white, on ? Color.accent : .clear)
                            .shadow(radius: 2).padding(5)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    }
                }
            }
            .clipped()
            .contentShape(.rect)
            .transitionSource(a.id, ns)
            .onTapGesture {
                if var sel = selection.wrappedValue {
                    if sel.contains(a.id) { sel.remove(a.id) } else { sel.insert(a.id) }
                    if !Marks.shared.canWrite(a) { Marks.shared.readOnly.insert(a.id) } // the selection bar only sees ids
                    selection.wrappedValue = sel
                } else { openViewer(shown, i, onRemove: onRemove) }
            }
            .contextMenu {
                Button("分享", systemImage: "square.and.arrow.up") {
                    Task { await attempt { if let u = Api.originalURL(a.id) { presentShare([try await Api.download(u, name: a.name)]) } } }
                }
                let fav = Marks.shared.favs.contains(a.id)
                Button(fav ? "取消我的最愛" : "加入我的最愛", systemImage: fav ? "heart.slash" : "heart") { Task { await Marks.shared.toggleFav(a.id) } }
                Button("加入相簿", systemImage: "rectangle.stack.badge.plus") { adding = a }
                if Marks.shared.canWrite(a) {
                    Divider()
                    Button("刪除", systemImage: "trash", role: .destructive) { deleting = a }
                }
            } preview: {
                RemoteImage(url: Api.thumbURL(a.id), fit: true)
                    .aspectRatio(CGFloat(a.width ?? 1) / CGFloat(max(a.height ?? 1, 1)), contentMode: .fit)
                    .frame(width: 320)
            }
            .accessibilityAddTraits(selection.wrappedValue?.contains(a.id) == true ? .isSelected : [])
            .onAppear { if oldestFirst ? i < 30 : i >= shown.count - 30 { onNearEnd?() } }
    }
}
extension PhotoGrid where Header == EmptyView {
    init(list: [Asset], oldestFirst: Bool = false, onNearEnd: (() -> Void)? = nil, onRemove: ((Asset) -> Void)? = nil,
         selection: Binding<Set<String>?> = .constant(nil), position: Binding<String?>? = nil, onVisible: (([Asset]) -> Void)? = nil, footer: AnyView? = nil) {
        self.init(list: list, oldestFirst: oldestFirst, onNearEnd: onNearEnd, onRemove: onRemove, selection: selection, position: position, onVisible: onVisible, footer: footer) { EmptyView() }
    }
}

private extension View {
    @ViewBuilder func position(_ p: Binding<String?>?) -> some View {
        if let p { scrollPosition(id: p, anchor: .top) } else { self }
    }
    @ViewBuilder func transitionSource(_ id: String, _ ns: Namespace.ID?) -> some View {
        if let ns { matchedTransitionSource(id: id, in: ns) } else { self }
    }
}

extension View {
    /** Photos run under the bar, blurred most at the very top and clear by its lower edge, as in Photos. */
    @ViewBuilder func softTopEdge() -> some View {
        if #available(iOS 26, macOS 26, *) { scrollEdgeEffectStyle(.soft, for: .top) } else { self }
    }

    /** The line under the title (iOS 26 and the Mac). */
    @ViewBuilder func subtitle(_ s: String) -> some View {
        #if os(iOS)
        if #available(iOS 26, *) { navigationSubtitle(s) } else { self }
        #else
        navigationSubtitle(s)
        #endif
    }
}

/** A feed as a grid, with its empty and error states. */
struct FeedGrid: View {
    let feed: Feed
    var empty = EmptyState(icon: "photo.on.rectangle", title: "這裡還沒有相片", message: "開啟自動備份，或在 NAS 的相片儲存空間放入相片。")
    var selection: Binding<Set<String>?> = .constant(nil)
    var oldestFirst = false
    var position: Binding<String?>? = nil
    var onVisible: (([Asset]) -> Void)? = nil
    var footer: AnyView? = nil

    var body: some View {
        let list = feed.visible
        Group {
            if list.isEmpty && !feed.loading {
                if let e = feed.error {
                    ContentUnavailableView {
                        Label("無法載入相片", systemImage: "exclamationmark.triangle")
                    } description: { Text(e) } actions: { Button("重試") { Task { await feed.reload() } } }
                } else { empty }
            } else {
                PhotoGrid(list: list, oldestFirst: oldestFirst, onNearEnd: { Task { await feed.more() } }, selection: selection, position: position, onVisible: onVisible, footer: footer)
            }
        }
        .refreshable { await feed.reload() }
        .task { if feed.assets.isEmpty { await feed.more() } }
    }
}

// MARK: - Library

/** Isolated observable so updating the visible date range while scrolling only re-renders the header, never the grid. */
@Observable private final class VisibleDateRange {
    var text = ""
}

struct PhotosScreen: View {
    @State private var home = Home.shared
    @State private var selection: Set<String>?
    @State private var range = VisibleDateRange()

    var body: some View {
        Group {
            if home.view == .all {
                FeedGrid(feed: home.feed, empty: home.filter == 3
                         ? EmptyState(icon: "heart", title: "還沒有我的最愛", message: "在相片上點愛心，就會出現在這裡。")
                         : EmptyState(icon: "photo.on.rectangle", title: "這裡還沒有相片", message: "開啟自動備份，或在 NAS 的相片儲存空間放入相片。"),
                         selection: $selection, oldestFirst: true, position: $home.position, onVisible: { assets in
                             let next = dateRange(assets)
                             if next != range.text { range.text = next }
                         })
                    .id(home.filter)
            } else {
                MonthCards(years: home.view == .years) { m in Task { await home.jump(to: m) } }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if selection == nil {
                LibraryModePill(selection: $home.view)
                    .padding(.bottom, 10)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: home.view)
        .task { await Marks.shared.loadFavs(); await Marks.shared.loadRoles(); await Memories.shared.load() }
        #if os(iOS)
        // As in Photos: a large title on the buttons' row, with the photos blurred behind it.
        .titleBar {
            PhotosTopHeader(
                filter: home.filter,
                showRange: home.view == .all,
                range: range,
                selection: $selection,
                filterMenu: filterMenu
            )
        }
        .toolbar(.hidden, for: .navigationBar)
        .selectable($selection, toggle: false)
        #else
        .navigationTitle("相片")
        .subtitle([home.filter == 0 ? nil : filters[home.filter], home.view == .all && !range.text.isEmpty ? range.text : nil].compactMap { $0 }.joined(separator: " · "))
        .toolbar {
            ToolbarItem(placement: .primaryAction) { filterMenu }
            ToolbarItem(placement: .primaryAction) { AccountButton() }
        }
        .selectable($selection)
        #endif
    }

    private static let filterIcons = ["square.grid.3x3", "photo", "video", "heart"]

    private var filterMenu: some View {
        Menu {
            Picker("篩選", selection: $home.filter) {
                ForEach(filters.indices, id: \.self) { i in
                    Label(filters[i], systemImage: Self.filterIcons[i]).tag(i)
                }
            }
        } label: {
            Image(systemName: home.filter == 0 ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
        }
        .accessibilityLabel("篩選")
    }
}

#if os(iOS)
private struct PhotosTopHeader<FilterMenu: View>: View {
    let filter: Int
    let showRange: Bool
    let range: VisibleDateRange
    @Binding var selection: Set<String>?
    let filterMenu: FilterMenu

    var body: some View {
        let subtitle = [filter == 0 ? nil : filters[filter], showRange && !range.text.isEmpty ? range.text : nil]
            .compactMap { $0 }.joined(separator: " · ")
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text("相片").font(.largeTitle.bold())
                if !subtitle.isEmpty { Text(subtitle).font(.headline) }
            }
            Spacer()
            HStack(spacing: 10) {
                if selection == nil {
                    filterMenu.font(.title3).frame(width: 46, height: 46).glass(.circle)
                }
                Button(selection == nil ? "選取" : "完成") { selection = selection == nil ? [] : nil }
                    .font(.body.weight(.semibold)).padding(.horizontal, 18).frame(height: 46).glass(.capsule)
            }
        }
        .foregroundStyle(.primary)
        .tint(.primary)
        .padding(.horizontal, 20).padding(.top, 4).padding(.bottom, 12)
    }
}
#endif

/** Apple Photos iOS 26/27 Liquid Glass bottom pill (年 / 月 / 全部) with sliding glass highlight. */
private struct LibraryModePill: View {
    @Binding var selection: LibraryView
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 2) {
            ForEach(LibraryView.allCases) { mode in
                let active = selection == mode
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
                        selection = mode
                    }
                } label: {
                    Text(mode.label)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.primary.opacity(active ? 1.0 : 0.78))
                        .frame(minWidth: 74, minHeight: 38)
                        .background {
                            if active {
                                Capsule()
                                    .fill(Color.primary.opacity(0.16))
                                    .matchedGeometryEffect(id: "libraryModePill", in: ns)
                            }
                        }
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .glass(.capsule)
    }
}

#if os(iOS)
private extension View {
    /** A bar the photos scroll under; iOS 26 blurs them behind it as Photos does, earlier versions get a fading material. */
    @ViewBuilder func titleBar(@ViewBuilder _ bar: () -> some View) -> some View {
        if #available(iOS 26, *) {
            safeAreaBar(edge: .top, content: bar)
        } else {
            overlay(alignment: .top) {
                bar().background {
                    Rectangle().fill(.ultraThinMaterial)
                        .mask(LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom))
                        .ignoresSafeArea(edges: .top).allowsHitTesting(false)
                }
            }
        }
    }
}
#endif

/** "2026年10月31日～11月3日" for the photos given; one day shows once. */
func dateRange(_ assets: [Asset]) -> String {
    let dates = assets.compactMap(\.date)
    guard let lo = dates.min(), let hi = dates.max() else { return "" }
    let a = Calendar.current.dateComponents([.year, .month, .day], from: lo)
    let b = Calendar.current.dateComponents([.year, .month, .day], from: hi)
    let start = "\(a.year!)年\(a.month!)月\(a.day!)日"
    if a == b { return start }
    return start + "～" + (a.year == b.year ? "" : "\(b.year!)年") + "\(b.month!)月\(b.day!)日"
}

/** 年 and 月: a card per year or month, oldest at the top; tapping one opens All at that month. */
private struct MonthCards: View {
    let years: Bool
    let onPick: (String) -> Void
    @State private var months: [Month] = []

    private struct Card: Identifiable { let id: String; let title: String; let sub: String; let count: Int; let cursor: String; let month: String }

    var body: some View {
        let cards: [Card] = years
            ? Dictionary(grouping: months, by: { String($0.month.prefix(4)) }).map { y, ms in
                let newest = ms.max { $0.month < $1.month }!
                return Card(id: y, title: y, sub: "", count: ms.reduce(0) { $0 + $1.count }, cursor: newest.cursor, month: newest.month)
            }.sorted { $0.id < $1.id }
            : months.reversed().map { m in
                Card(id: m.month, title: "\(Int(m.month.suffix(2)) ?? 0)月", sub: String(m.month.prefix(4)), count: m.count, cursor: m.cursor, month: m.month)
            }
        ScrollView {
            LazyVStack(spacing: 14) {
                ForEach(cards) { c in
                    Button { onPick(c.month) } label: { CardView(title: c.title, sub: c.sub, count: c.count, cursor: c.cursor, tall: years) }
                        .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
        }
        .defaultScrollAnchor(.bottom)
        .task { await attempt { months = try await Api.months() } }
    }

    private struct CardView: View {
        let title: String, sub: String, count: Int, cursor: String, tall: Bool
        @State private var cover: String?
        var body: some View {
            ZStack(alignment: .topLeading) {
                RemoteImage(url: cover.flatMap(Api.thumbURL), maxPixel: 1024)
                LinearGradient(colors: [.black.opacity(0.5), .clear], startPoint: .top, endPoint: .center)
                VStack(alignment: .leading, spacing: 0) {
                    if !sub.isEmpty { Text(sub).font(.subheadline.weight(.semibold)).opacity(0.85) }
                    Text(title).font(.system(size: tall ? 34 : 28, weight: .bold))
                    Text("\(count) 項").font(.footnote).opacity(0.85)
                }
                .foregroundStyle(.white).padding(16)
            }
            .frame(height: tall ? 300 : 220).clipShape(.rect(cornerRadius: 20))
            .contentShape(.rect)
            .task { cover = try? await Api.timeline(cursor: cursor, limit: 1).assets?.first?.id }
        }
    }
}

/** 我的最愛, 影片, a person, a place: a filtered timeline. */
struct FeedScreen: View {
    let title: String
    let empty: EmptyState
    @State var feed: Feed
    @State private var selection: Set<String>?
    var body: some View { FeedGrid(feed: feed, empty: empty, selection: $selection).selectable($selection).navigationTitle(title) }
}

enum UniversalSearchScope: String, CaseIterable, Identifiable {
    case all = "全部"
    case photos = "相片"
    case music = "音樂"
    case files = "檔案"
    var id: String { rawValue }
}

/** Universal Search across Photos (assets, albums, people, places), Music (artists, albums, tracks), and Files. */
struct SearchScreen: View {
    @State private var q = ""
    @State private var scope = UniversalSearchScope.all
    @State private var searching = false
    @State private var hasSearched = false

    // Server search results
    @State private var photoHits: [Asset] = []
    @State private var trackHits: [Track] = []
    @State private var fileHits: [Entry] = []
    @State private var fileTruncated = false

    // Discovery / local filter sources
    @State private var people: [Person] = []
    @State private var places: [String] = []
    @State private var photoAlbums: [Album] = []
    @State private var musicCache = MusicCache.shared
    @State private var filesCache = FilesCache.shared

    // Interactions
    @State private var selection: Set<String>?
    @State private var preview: URL?
    @State private var infoTarget: (lib: String, libName: String, entry: Entry, canWrite: Bool)?

    private var trimmed: String { q.trimmingCharacters(in: .whitespaces) }
    private var visiblePhotos: [Asset] { photoHits.filter { !Marks.shared.deleted.contains($0.id) } }
    private var libMap: [String: Library] { Dictionary(uniqueKeysWithValues: filesCache.libs.map { ($0.id, $0) }) }

    private var matchedPeople: [Person] {
        guard !trimmed.isEmpty else { return [] }
        return people.filter { $0.name.localizedCaseInsensitiveContains(trimmed) }
    }
    private var matchedPlaces: [String] {
        guard !trimmed.isEmpty else { return [] }
        return places.filter { $0.localizedCaseInsensitiveContains(trimmed) }
    }
    private var matchedPhotoAlbums: [Album] {
        guard !trimmed.isEmpty else { return [] }
        return photoAlbums.filter { $0.name.localizedCaseInsensitiveContains(trimmed) }
    }
    private var matchedArtists: [MusicArtist] {
        guard !trimmed.isEmpty else { return [] }
        return musicCache.artists.filter { $0.name.localizedCaseInsensitiveContains(trimmed) }
    }
    private var matchedMusicAlbums: [MusicAlbum] {
        guard !trimmed.isEmpty else { return [] }
        return musicCache.albums.filter {
            $0.title.localizedCaseInsensitiveContains(trimmed) || $0.artist.localizedCaseInsensitiveContains(trimmed)
        }
    }

    var body: some View {
        Group {
            if trimmed.isEmpty {
                discoveryView
            } else {
                switch scope {
                case .all: allResultsView
                case .photos: photosScopeView
                case .music: musicScopeView
                case .files: filesScopeView
                }
            }
        }
        .selectable($selection, toggle: scope == .photos && !trimmed.isEmpty && !visiblePhotos.isEmpty)
        .navigationTitle("搜尋")
        .searchable(text: $q, prompt: "搜尋相片、音樂和檔案")
        .searchScopes($scope) {
            ForEach(UniversalSearchScope.allCases) { s in
                Text(s.rawValue).tag(s)
            }
        }
        .onChange(of: scope) { if scope != .photos { selection = nil } }
        .onChange(of: q) { if trimmed.isEmpty { selection = nil } }
        .task { await loadDiscovery() }
        .task(id: q) { await runUniversalSearch() }
        .quickLookPreview($preview)
        .sheet(isPresented: Binding(get: { infoTarget != nil }, set: { if !$0 { infoTarget = nil } })) {
            if let t = infoTarget {
                FileInfoSheet(lib: t.lib, libName: t.libName, entry: t.entry, canWrite: t.canWrite) {
                    Task { await runUniversalSearch() }
                }
            }
        }
    }

    // MARK: - Discovery (Empty Query)

    @ViewBuilder private var discoveryView: some View {
        List {
            if scope == .all {
                Section("快捷項目") {
                    NavigationLink(value: Route.favorites) { Label("我的最愛相片", systemImage: "heart") }
                    NavigationLink(value: Route.videos) { Label("影片", systemImage: "video") }
                    NavigationLink(value: Route.musicTracks(.favorites)) { Label("最愛歌曲", systemImage: "star") }
                    NavigationLink(value: Route.filesRecent) { Label("最近檔案", systemImage: "clock") }
                }
            }

            if (scope == .all || scope == .photos) && !people.isEmpty {
                Section("人物") {
                    peopleStrip(people)
                }
            }

            if (scope == .all || scope == .music) && !musicCache.artists.isEmpty {
                Section("音樂演出者") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 14) {
                            ForEach(musicCache.artists.prefix(12)) { a in
                                NavigationLink(value: Route.musicArtist(a.id)) {
                                    VStack(spacing: 6) {
                                        CoverArt(id: a.coverId, radius: 32, maxPixel: 256).frame(width: 64, height: 64)
                                        Text(a.name).font(.caption).lineLimit(1)
                                    }
                                    .frame(width: 72)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }

            if scope == .music && !musicCache.albums.isEmpty {
                Section("最近加入的專輯") {
                    ForEach(musicCache.albums.prefix(8)) { a in
                        musicAlbumRow(a)
                    }
                }
            }

            if (scope == .all || scope == .files), let recent = filesCache.recent, !recent.isEmpty {
                Section("最近檔案") {
                    ForEach(Array(recent.prefix(scope == .files ? 15 : 5)), id: \.self) { e in
                        fileHitRow(e)
                    }
                }
            }

            if scope == .files && !filesCache.libs.isEmpty {
                Section("儲存空間") {
                    ForEach(filesCache.libs) { l in
                        NavigationLink(value: Route.drive(lib: l.id, dir: "")) {
                            Label(l.name, systemImage: l.photos ? "photo.on.rectangle" : "icloud")
                        }
                    }
                }
            }

            if (scope == .all || scope == .photos) && !places.isEmpty {
                Section("地點") {
                    ForEach(Array(places.prefix(scope == .photos ? 25 : 8)), id: \.self) { name in
                        NavigationLink(value: Route.place(name)) {
                            Label(name, systemImage: "mappin.and.ellipse")
                        }
                    }
                }
            }

            if scope == .photos && !photoAlbums.isEmpty {
                Section("相簿") {
                    ForEach(photoAlbums.prefix(12)) { a in
                        photoAlbumRow(a)
                    }
                }
            }
        }
    }

    // MARK: - Universal Results (All Scope)

    @ViewBuilder private var allResultsView: some View {
        let hasPhotos = !visiblePhotos.isEmpty || !matchedPeople.isEmpty || !matchedPlaces.isEmpty || !matchedPhotoAlbums.isEmpty
        let hasMusic = !matchedArtists.isEmpty || !matchedMusicAlbums.isEmpty || !trackHits.isEmpty
        let hasFiles = !fileHits.isEmpty
        let empty = !hasPhotos && !hasMusic && !hasFiles

        if empty && searching {
            ProgressView("搜尋中…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if empty && hasSearched {
            ContentUnavailableView.search(text: q)
        } else {
            List {
                if !matchedPeople.isEmpty {
                    Section("人物") {
                        peopleStrip(matchedPeople)
                    }
                }

                if !matchedPhotoAlbums.isEmpty || !matchedPlaces.isEmpty {
                    Section("相簿與地點") {
                        ForEach(matchedPhotoAlbums.prefix(4)) { a in photoAlbumRow(a) }
                        ForEach(matchedPlaces.prefix(4), id: \.self) { name in
                            NavigationLink(value: Route.place(name)) {
                                Label(name, systemImage: "mappin.and.ellipse")
                            }
                        }
                    }
                }

                if !visiblePhotos.isEmpty {
                    Section {
                        let previewList = Array(visiblePhotos.prefix(6))
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 3), spacing: 4) {
                            ForEach(Array(previewList.enumerated()), id: \.element.id) { i, a in
                                Color.clear.aspectRatio(1, contentMode: .fit)
                                    .overlay { Thumb(asset: a) }
                                    .clipShape(.rect(cornerRadius: 8))
                                    .contentShape(.rect)
                                    .onTapGesture { openViewer(visiblePhotos, i) }
                            }
                        }
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))

                        if visiblePhotos.count > 6 {
                            Button { scope = .photos } label: {
                                HStack {
                                    Text("查看全部 \(visiblePhotos.count) 張相片")
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                                }
                            }
                            .foregroundStyle(.primary)
                        }
                    } header: {
                        HStack {
                            Text("相片")
                            Spacer()
                            Text("\(visiblePhotos.count)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }

                if hasMusic {
                    Section {
                        ForEach(matchedArtists.prefix(3)) { a in musicArtistRow(a) }
                        ForEach(matchedMusicAlbums.prefix(4)) { a in musicAlbumRow(a) }
                        TrackRows(tracks: Array(trackHits.prefix(5)))
                        if matchedArtists.count > 3 || matchedMusicAlbums.count > 4 || trackHits.count > 5 {
                            Button { scope = .music } label: {
                                HStack {
                                    Text("查看全部音樂結果")
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                                }
                            }
                            .foregroundStyle(.primary)
                        }
                    } header: {
                        Text("音樂")
                    }
                }

                if hasFiles {
                    Section {
                        ForEach(Array(fileHits.prefix(6)), id: \.self) { e in
                            fileHitRow(e)
                        }
                        if fileHits.count > 6 {
                            Button { scope = .files } label: {
                                HStack {
                                    Text(fileTruncated ? "查看超過 \(fileHits.count) 個檔案" : "查看全部 \(fileHits.count) 個檔案")
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                                }
                            }
                            .foregroundStyle(.primary)
                        }
                    } header: {
                        HStack {
                            Text("檔案")
                            Spacer()
                            Text(fileTruncated ? "\(fileHits.count)+" : "\(fileHits.count)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Dedicated Scopes

    @ViewBuilder private var photosScopeView: some View {
        let hasAny = !visiblePhotos.isEmpty || !matchedPeople.isEmpty || !matchedPlaces.isEmpty || !matchedPhotoAlbums.isEmpty
        if !hasAny && searching {
            ProgressView("搜尋中…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !hasAny && hasSearched {
            ContentUnavailableView.search(text: q)
        } else {
            PhotoGrid(list: visiblePhotos, selection: $selection) {
                if !matchedPeople.isEmpty || !matchedPhotoAlbums.isEmpty || !matchedPlaces.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        if !matchedPeople.isEmpty {
                            peopleStrip(matchedPeople).padding(.horizontal, 16)
                        }
                        if !matchedPhotoAlbums.isEmpty || !matchedPlaces.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(matchedPhotoAlbums) { a in
                                        NavigationLink(value: Route.album(a.id)) {
                                            Label(a.name, systemImage: "rectangle.stack")
                                                .font(.subheadline)
                                                .padding(.horizontal, 12).padding(.vertical, 7)
                                                .background(Color.card, in: .capsule)
                                        }.buttonStyle(.plain)
                                    }
                                    ForEach(matchedPlaces, id: \.self) { name in
                                        NavigationLink(value: Route.place(name)) {
                                            Label(name, systemImage: "mappin.and.ellipse")
                                                .font(.subheadline)
                                                .padding(.horizontal, 12).padding(.vertical, 7)
                                                .background(Color.card, in: .capsule)
                                        }.buttonStyle(.plain)
                                    }
                                }
                                .padding(.horizontal, 16)
                            }
                        }
                    }
                    .padding(.vertical, 8)
                }
            }
        }
    }

    @ViewBuilder private var musicScopeView: some View {
        let empty = matchedArtists.isEmpty && matchedMusicAlbums.isEmpty && trackHits.isEmpty
        if empty && searching {
            ProgressView("搜尋中…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if empty && hasSearched {
            ContentUnavailableView.search(text: q)
        } else {
            List {
                if !matchedArtists.isEmpty {
                    Section("演出者") {
                        ForEach(matchedArtists) { a in musicArtistRow(a) }
                    }
                }
                if !matchedMusicAlbums.isEmpty {
                    Section("專輯") {
                        ForEach(matchedMusicAlbums) { a in musicAlbumRow(a) }
                    }
                }
                if !trackHits.isEmpty {
                    Section("歌曲") {
                        TrackRows(tracks: trackHits)
                    }
                }
            }
            .listStyle(.plain)
        }
    }

    @ViewBuilder private var filesScopeView: some View {
        if fileHits.isEmpty && searching {
            ProgressView("搜尋中…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if fileHits.isEmpty && hasSearched {
            ContentUnavailableView.search(text: q)
        } else {
            List {
                Section {
                    ForEach(fileHits, id: \.self) { e in
                        fileHitRow(e)
                    }
                } header: {
                    Text(fileTruncated ? "找到超過 \(fileHits.count) 個項目" : "找到 \(fileHits.count) 個項目")
                }
            }
        }
    }

    // MARK: - Reusable Rows

    private func peopleStrip(_ list: [Person]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                ForEach(list) { p in
                    NavigationLink(value: Route.person(p)) {
                        VStack(spacing: 4) {
                            RemoteImage(url: Api.faceURL(p.id), maxPixel: 256).frame(width: 60, height: 60).clipShape(.circle)
                            Text(p.name).font(.caption).lineLimit(1)
                        }.frame(width: 68)
                    }.buttonStyle(.plain)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func photoAlbumRow(_ a: Album) -> some View {
        NavigationLink(value: Route.album(a.id)) {
            HStack(spacing: 12) {
                RemoteImage(url: a.coverId.flatMap(Api.thumbURL), maxPixel: 160)
                    .frame(width: 44, height: 44).clipShape(.rect(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 2) {
                    Text(a.name).lineLimit(1)
                    Text("相簿 · \(a.count) 項").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func musicArtistRow(_ a: MusicArtist) -> some View {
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

    private func musicAlbumRow(_ a: MusicAlbum) -> some View {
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

    @ViewBuilder private func fileHitRow(_ e: Entry) -> some View {
        let libId = e.lib ?? ""
        let libName = libMap[libId]?.name ?? ""
        let whereText = breadcrumbLabel(libName: libName, path: e.path)
        let sub = e.dir ? whereText : "\(whereText)  ·  \(fmtBytes(e.size))"
        Group {
            if e.dir {
                NavigationLink(value: Route.drive(lib: libId, dir: e.path)) {
                    FileListRow(entry: e, lib: libId, subtitle: sub)
                }
            } else {
                Button { openFile(libId, e) } label: {
                    FileListRow(entry: e, lib: libId, subtitle: sub)
                }
                .foregroundStyle(.primary)
            }
        }
        .contextMenu {
            Button("取得資訊", systemImage: "info.circle") {
                infoTarget = (libId, libName, e, libMap[libId]?.role != "view")
            }
            if !e.dir {
                Button("分享", systemImage: "square.and.arrow.up") {
                    Task {
                        await attempt {
                            if let u = Api.downloadURL(libId, e.path) {
                                presentShare([try await Api.download(u, name: e.name)])
                            }
                        }
                    }
                }
            }
            let isStarred = e.starred == true
            Button(isStarred ? "從喜好項目移除" : "加入喜好項目", systemImage: isStarred ? "star.slash" : "star") {
                Task { await attempt { try await Api.setFileStarred(libId, e.path, !isStarred) } }
            }
        }
    }

    // MARK: - Loading & Queries

    private func loadDiscovery() async {
        let needLibs = filesCache.libs.isEmpty
        let needRecent = filesCache.recent == nil
        let needMusicAlbums = musicCache.albums.isEmpty
        let needMusicArtists = musicCache.artists.isEmpty

        async let fetchedPeople = try? Api.people().people
        async let fetchedPlaces = try? Api.collections().places.names
        async let fetchedAlbums = try? Api.albums()
        async let fetchedLibs: [Library]? = needLibs ? (try? await Api.libraries()) : nil
        async let fetchedRecent: [Entry]? = needRecent ? (try? await Api.recentFiles()) : nil
        async let fetchedMusicAlbums: [MusicAlbum]? = needMusicAlbums ? (try? await Api.musicAlbums()) : nil
        async let fetchedMusicArtists: [MusicArtist]? = needMusicArtists ? (try? await Api.musicArtists()) : nil

        if let p = await fetchedPeople { people = p.filter { !$0.hidden && !$0.name.isEmpty } }
        if let pl = await fetchedPlaces { places = pl }
        if let al = await fetchedAlbums { photoAlbums = al }
        if let libs = await fetchedLibs { filesCache.libs = libs }
        if let rec = await fetchedRecent { filesCache.recent = rec }
        if let ma = await fetchedMusicAlbums { musicCache.albums = ma }
        if let mar = await fetchedMusicArtists { musicCache.artists = mar }
    }

    private func runUniversalSearch() async {
        let t = trimmed
        guard !t.isEmpty else {
            photoHits = []
            trackHits = []
            fileHits = []
            fileTruncated = false
            searching = false
            hasSearched = false
            return
        }
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        searching = true
        defer { searching = false }

        async let pRes = try? Api.search(t)
        async let mRes = try? Api.tracks(q: t)
        async let fRes = try? Api.searchFiles(t)

        let p = await pRes
        let m = await mRes
        let f = await fRes
        guard !Task.isCancelled else { return }

        photoHits = p?.assets ?? []
        trackHits = m ?? []
        fileHits = f?.entries ?? []
        fileTruncated = f?.truncated == true
        hasSearched = true
    }

    private func openFile(_ libId: String, _ e: Entry) {
        Task {
            await attempt {
                if let u = Api.downloadURL(libId, e.path) {
                    preview = try await Api.download(u, name: e.name)
                    await Api.fileOpened(libId, e.path)
                }
            }
        }
    }
}
