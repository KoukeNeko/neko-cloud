import SwiftUI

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

    var visible: [Asset] { let gone = Marks.shared.deleted; return assets.filter { !gone.contains($0.id) } }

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
        .onScrollTargetVisibilityChange(idType: String.self) { ids in
            guard let onVisible else { return }
            let on = Set(ids)
            onVisible(list.filter { on.contains($0.id) })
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

struct PhotosScreen: View {
    @State private var home = Home.shared
    @State private var selection: Set<String>?
    /** The days of the photos on screen, under the title. */
    @State private var range = ""

    var body: some View {
        // The filter in use shows under the title, so a narrowed library is never mistaken for everything.
        let subtitle = [home.filter == 0 ? nil : filters[home.filter], home.view == .all && !range.isEmpty ? range : nil].compactMap { $0 }.joined(separator: " · ")
        Group {
            if home.view == .all {
                FeedGrid(feed: home.feed, empty: home.filter == 3
                         ? EmptyState(icon: "heart", title: "還沒有我的最愛", message: "在相片上點愛心，就會出現在這裡。")
                         : EmptyState(icon: "photo.on.rectangle", title: "這裡還沒有相片", message: "開啟自動備份，或在 NAS 的相片儲存空間放入相片。"),
                         selection: $selection, oldestFirst: true, position: $home.position, onVisible: { range = dateRange($0) },
                         footer: home.filter == 0 ? AnyView(MemoriesStrip()) : nil)
                    .id(home.filter)
            } else {
                MonthCards(years: home.view == .years) { m in Task { await home.jump(to: m) } }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if selection == nil {
                Picker("檢視", selection: $home.view) { ForEach(LibraryView.allCases) { Text($0.label).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 260).padding(.bottom, 8)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: home.view)
        .task { await Marks.shared.loadFavs(); await Marks.shared.loadRoles(); await Memories.shared.load() }
        #if os(iOS)
        // As in Photos: a large title on the buttons' row, with the photos blurred behind it.
        .titleBar { header("相片", subtitle) }
        .toolbar(.hidden, for: .navigationBar)
        .selectable($selection, toggle: false)
        #else
        .navigationTitle("相片")
        .subtitle(subtitle)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                NavigationLink(value: Route.search) { Image(systemName: "magnifyingglass") }.accessibilityLabel("搜尋")
            }
            ToolbarItem(placement: .primaryAction) { filterMenu }
            ToolbarItem(placement: .primaryAction) { AccountButton() }
        }
        .selectable($selection)
        #endif
    }

    private var filterMenu: some View {
        Menu {
            Picker("篩選", selection: $home.filter) { ForEach(filters.indices, id: \.self) { Text(filters[$0]).tag($0) } }
        } label: {
            Image(systemName: home.filter == 0 ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
        }
        .accessibilityLabel("篩選")
    }


    #if os(iOS)
    private func header(_ title: String, _ subtitle: String) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.largeTitle.bold())
                if !subtitle.isEmpty { Text(subtitle).font(.headline) }
            }
            Spacer()
            HStack(spacing: 10) {
                if selection == nil {
                    NavigationLink(value: Route.search) { Image(systemName: "magnifyingglass") }.accessibilityLabel("搜尋")
                        .font(.title3).frame(width: 46, height: 46).glass(.circle)
                    filterMenu.font(.title3).frame(width: 46, height: 46).glass(.circle)
                    AccountButton().font(.title3).frame(width: 46, height: 46).glass(.circle)
                }
                Button(selection == nil ? "選取" : "完成") { selection = selection == nil ? [] : nil }
                    .font(.body.weight(.semibold)).padding(.horizontal, 18).frame(height: 46).glass(.capsule)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 20).padding(.top, 4).padding(.bottom, 12)
    }
    #endif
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

struct SearchScreen: View {
    @State private var q = ""
    @State private var result: [Asset]?
    @State private var searching = false
    @State private var people: [Person] = []
    @State private var places: [String] = []
    @State private var selection: Set<String>?

    var body: some View {
        Group {
            if let result {
                if result.isEmpty && !searching {
                    ContentUnavailableView.search(text: q)
                } else {
                    PhotoGrid(list: result.filter { !Marks.shared.deleted.contains($0.id) }, selection: $selection)
                }
            } else {
                List {
                    if !people.isEmpty {
                        Section("人物") {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 14) {
                                    ForEach(people) { p in
                                        NavigationLink(value: Route.person(p)) {
                                            VStack {
                                                RemoteImage(url: Api.faceURL(p.id), maxPixel: 256).frame(width: 64, height: 64).clipShape(.circle)
                                                Text(p.name).font(.caption).lineLimit(1)
                                            }.frame(width: 70)
                                        }.buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                    }
                    if !places.isEmpty {
                        Section("地點") {
                            ForEach(places, id: \.self) { name in NavigationLink(value: Route.place(name)) { Label(name, systemImage: "mappin.and.ellipse") } }
                        }
                    }
                }
            }
        }
        .selectable($selection)
        .navigationTitle("搜尋")
        .searchable(text: $q, prompt: "搜尋相片、地點和資料夾")
        .task {
            people = (try? await Api.people().people)?.filter { !$0.hidden && !$0.name.isEmpty } ?? []
            places = (try? await Api.collections().places.names) ?? []
        }
        .task(id: q) {
            let t = q.trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty else { result = nil; return }
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            searching = true; defer { searching = false }
            await attempt { result = try await Api.search(t).assets ?? [] }
        }
    }
}
