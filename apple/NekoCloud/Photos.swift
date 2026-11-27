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
        LibScope.photos.offered = libs.filter(\.photos).map { .init(id: $0.id, name: $0.name) }
    }
    func canWrite(_ a: Asset) -> Bool { !viewOnly.contains(a.libraryId) }
    /** Ids of selected photos that canWrite refused. */
    var readOnly: Set<String> = []

    /** Everything here belongs to one account; a new sign-in must not see the last one's. */
    func reset() {
        deleted = []; favs = []; favsLoaded = false
        viewOnly = []; rolesLoaded = false; readOnly = []
        LibScope.photos.offered = []; LibScope.music.offered = []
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

/**
 * Which libraries Photos or Music shows, kept on this device. nil means every library, so ones added later
 * show up too; at least one stays chosen.
 */
@Observable final class LibScope {
    static let photos = LibScope("libScope.photos"), music = LibScope("libScope.music")
    struct Offer: Identifiable, Hashable { let id: String; let name: String; var count: Int? = nil }

    /** The libraries this space can show, filled by its screen. */
    var offered: [Offer] = []
    private(set) var only: Set<String>? { didSet { UserDefaults.standard.set(only.map { Array($0) }, forKey: key) } }
    private let key: String

    init(_ key: String) {
        self.key = key
        only = (UserDefaults.standard.array(forKey: key) as? [String]).map(Set.init)
    }

    private var chosen: [String] { offered.map(\.id).filter { only?.contains($0) ?? true } }
    /** Every library, also when none of the saved ones exist any more. */
    var isAll: Bool { only == nil || (!offered.isEmpty && (chosen.isEmpty || chosen.count == offered.count)) }
    func isOn(_ id: String) -> Bool { isAll || only?.contains(id) == true }

    /** lib= values for a request; empty is every library. Chosen ids no longer offered are dropped. */
    var libs: [String] {
        guard let only, !isAll else { return [] }
        if offered.isEmpty { return only.sorted() } // not loaded yet: trust the saved choice
        return chosen.isEmpty ? [] : chosen
    }

    /** "2／3 個儲存空間" while some are left out. */
    var label: String? { isAll || offered.count < 2 ? nil : "\(chosen.count)／\(offered.count) 個儲存空間" }

    func toggle(_ id: String) {
        var s = isAll ? Set(offered.map(\.id)) : Set(chosen)
        if s.contains(id) { guard s.count > 1 else { return }; s.remove(id) } else { s.insert(id) }
        only = s.count == offered.count ? nil : s
    }

    /** Everything, or (when everything is on) just the first, since one must stay. */
    func toggleAll() { only = isAll ? offered.first.map { [$0.id] } : nil }
}

/** The 儲存空間 part of a filter menu; taps keep the menu open so several can be picked. */
struct LibScopeSection: View {
    let scope: LibScope
    var unit = ""

    var body: some View {
        if !scope.offered.isEmpty {
            // Shown even for one library, so you can see where things come from; that one can't be unticked.
            let one = scope.offered.count == 1
            Section("儲存空間") {
                Toggle("全部儲存空間", isOn: Binding(get: { scope.isAll }, set: { _ in scope.toggleAll() }))
                    .disabled(one)
                ForEach(scope.offered) { l in
                    let on = scope.isOn(l.id)
                    Toggle(isOn: Binding(get: { on }, set: { _ in scope.toggle(l.id) })) {
                        Text(l.name)
                        if let n = l.count { Text("\(n) \(unit)") }
                    }
                    .disabled(on && (one || (!scope.isAll && scope.libs.count == 1)))
                }
            }
            #if os(iOS)
            .menuActionDismissBehavior(.disabled)
            #endif
        }
    }
}

/** A paged timeline query, newest first. */
@Observable final class Feed {
    var assets: [Asset] = []
    var loading = false
    /** A pull-to-refresh is running; the title row shows it, since the system spinner is hidden under the bar. */
    var refreshing = false
    var error: String?
    private var next: String?
    private var done = false
    private let load: (String?) async throws -> Timeline

    init(_ load: @escaping (String?) async throws -> Timeline) {
        self.load = load
        assert({
            let a = { (id: String, t: String) in Asset(id: id, path: id, kind: "image", takenAt: t) }
            let have = [a("b", "2026-05"), a("c", "2026-03")]
            // New "x" lands in date order; "old" is older than what is loaded, so paging brings it instead.
            return Feed.merge([a("a", "2026-06"), a("x", "2026-04"), a("old", "2026-01")] + have, into: have, done: false).map(\.id)
                == ["a", "b", "x", "c"]
        }())
    }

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

    /**
     * Pull-to-refresh: asks the NAS to rescan, then adds photos that are new in the first page to what is loaded,
     * without emptying the grid (which made it flash and lose its place).
     */
    func refresh() async {
        refreshing = true
        defer { refreshing = false }
        try? await Api.rescan(libs: LibScope.photos.libs) // an older server without it just 404s
        guard !assets.isEmpty else { return await reload() }
        do {
            let fresh = try await load(nil).assets ?? []
            let merged = Feed.merge(fresh, into: assets, done: done)
            if merged.map(\.id) != assets.map(\.id) { assets = merged }
            error = nil
        } catch is CancellationError {
        } catch { self.error = error.localizedDescription }
    }

    /**
     * [have] is newest first, as the server pages it. New photos older than the last loaded one are left out
     * (unless every page is in): paging further brings them, and adding them now would show them twice.
     */
    static func merge(_ fresh: [Asset], into have: [Asset], done: Bool) -> [Asset] {
        let known = Set(have.map(\.id))
        let floor = done ? "" : (have.last?.takenAt ?? "")
        let added = fresh.filter { !known.contains($0.id) && ($0.takenAt ?? "") >= floor }
        return added.isEmpty ? have : (added + have).sorted { ($0.takenAt ?? "") > ($1.takenAt ?? "") }
    }

    /** What is loaded plus [local] photos the NAS lacks, placed by date; those older than the last loaded one wait for paging, as in `merge`. */
    func visible(with local: [Asset]) -> [Asset] { local.isEmpty ? visible : Feed.merge(local, into: visible, done: done) }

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
    var zoomingIn = true
    var selecting = false
    /** One-shot scroll target for jumping from a month card. */
    var position: String?
    /** Cached months + representative cover asset IDs so switching to 年/月 is instant (0 ms). */
    var months: [Month] = []
    var monthCovers: [String: String] = [:]
    private var monthsLoaded = false

    static func makeFeed(_ f: Int) -> Feed {
        let libs = LibScope.photos.libs
        return Feed { try await Api.timeline(cursor: $0, kind: f == 1 ? "image" : f == 2 ? "video" : nil, fav: f == 3, libs: libs) }
    }

    /** The library choice changed: start the feed, months and covers over. */
    func scopeChanged() {
        feed = Home.makeFeed(filter); position = nil
        months = []; monthCovers = [:]; monthsLoaded = false
        Task { await loadMonths() }
    }

    func switchView(to next: LibraryView) {
        guard next != view else { return }
        zoomingIn = next.rawValue > view.rawValue
        withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
            view = next
        }
    }

    func loadMonths() async {
        guard !monthsLoaded else { return }
        if let list = try? await Api.months(libs: LibScope.photos.libs) {
            months = list
            monthsLoaded = true
        }
    }

    func cover(for cursor: String) async -> String? {
        if let hit = monthCovers[cursor] { return hit }
        if let id = try? await Api.timeline(cursor: cursor, libs: LibScope.photos.libs, limit: 1).assets?.first?.id {
            monthCovers[cursor] = id
            return id
        }
        return nil
    }

    func reset() {
        filter = 0
        feed = Home.makeFeed(0)
        view = .all
        zoomingIn = true
        selecting = false
        position = nil
        months = []
        monthCovers = [:]
        monthsLoaded = false
    }

    func jump(to month: String) async {
        switchView(to: .all)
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

private let columnSteps = [1, 3, 5, 9, 13]

private struct GridSection: Identifiable {
    let id: String
    let yearText: String
    let monthText: String? // non-nil for 9-col month sections ("2026年 9月"), nil for 13-col year sections ("2026年")
    let items: [Asset]
}

/** Groups chronologically ordered assets into contiguous month (9-col) or year (13-col) blocks in O(N). */
private func groupChronologically(_ shown: [Asset], byYear: Bool) -> [GridSection] {
    var out: [GridSection] = []
    var currentKey = ""
    var currentItems: [Asset] = []

    func flush() {
        guard !currentItems.isEmpty else { return }
        let year: String
        let month: String?
        if currentKey.count >= 4 {
            year = "\(currentKey.prefix(4))年"
            if !byYear, currentKey.count >= 7, let m = Int(currentKey.dropFirst(5).prefix(2)) {
                month = "\(m)月"
            } else {
                month = nil
            }
        } else {
            year = "日期不明"
            month = nil
        }
        out.append(GridSection(id: "\(currentKey)-\(out.count)", yearText: year, monthText: month, items: currentItems))
        currentItems = []
    }

    for a in shown {
        let iso = a.takenAt ?? ""
        let key: String
        if byYear {
            key = iso.count >= 4 ? String(iso.prefix(4)) : ""
        } else {
            key = iso.count >= 7 ? String(iso.prefix(7)) : ""
        }
        if key != currentKey {
            flush()
            currentKey = key
        }
        currentItems.append(a)
    }
    flush()
    return out
}

/** Non-observed tracker that coalesces visible day updates and records currently visible IDs for pinch previews. */
private final class VisibleDayTracker {
    private var visibleDays: [String: String] = [:]
    private var visibleIds: Set<String> = []
    private var pendingTask: Task<Void, Never>?

    func appeared(_ id: String, takenAt: String?, onRange: ((String) -> Void)?) {
        visibleIds.insert(id)
        guard onRange != nil else { return }
        if let day = dayPrefix(takenAt) {
            visibleDays[id] = day
            schedule(onRange)
        }
    }

    func disappeared(_ id: String, onRange: ((String) -> Void)?) {
        visibleIds.remove(id)
        guard onRange != nil else { return }
        if visibleDays.removeValue(forKey: id) != nil {
            schedule(onRange)
        }
    }

    /** Returns a compact ~48-item slice around what's currently visible on screen for progressive pinch cross-fade. */
    func previewWindow(in shown: [Asset], oldestFirst: Bool, count: Int = 48) -> [Asset] {
        guard !shown.isEmpty else { return [] }
        if shown.count <= count { return shown }
        if let firstIdx = shown.firstIndex(where: { visibleIds.contains($0.id) }) {
            let start = max(0, min(firstIdx, shown.count - count))
            return Array(shown[start..<min(start + count, shown.count)])
        }
        return oldestFirst ? Array(shown.suffix(count)) : Array(shown.prefix(count))
    }

    func reset() {
        visibleDays.removeAll()
        visibleIds.removeAll()
        pendingTask?.cancel()
        pendingTask = nil
    }

    private func schedule(_ onRange: ((String) -> Void)?) {
        guard pendingTask == nil, let onRange else { return }
        pendingTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard let self else { return }
            self.pendingTask = nil
            let text = Self.formatRange(self.visibleDays.values)
            if !text.isEmpty { onRange(text) }
        }
    }

    private func dayPrefix(_ iso: String?) -> String? {
        guard let iso, iso.count >= 10 else { return nil }
        return String(iso.prefix(10))
    }

    private static func formatRange<C: Collection>(_ days: C) -> String where C.Element == String {
        guard let lo = days.min(), let hi = days.max() else { return "" }
        guard let a = parseYMD(lo), let b = parseYMD(hi) else { return "" }
        let start = "\(a.0)年\(a.1)月\(a.2)日"
        if a == b { return start }
        return start + "～" + (a.0 == b.0 ? "" : "\(b.0)年") + "\(b.1)月\(b.2)日"
    }

    private static func parseYMD(_ s: String) -> (Int, Int, Int)? {
        let p = s.split(separator: "-")
        guard p.count == 3, let y = Int(p[0]), let m = Int(p[1]), let d = Int(p[2]) else { return nil }
        return (y, m, d)
    }
}

/**
 * Square tiles as in Photos: pinch with live visual scale feedback to step between 1, 3, 5 and 7 columns
 * (and zoom out into Months past 7), long-press for a menu, newest photos at the bottom when [oldestFirst].
 */
struct PhotoGrid<Header: View>: View {
    let list: [Asset]
    var oldestFirst = false
    var onNearEnd: (() -> Void)? = nil
    var onRemove: ((Asset) -> Void)? = nil
    /** nil when not selecting; a tap then toggles a photo instead of opening it. */
    var selection: Binding<Set<String>?> = .constant(nil)
    /** One-shot scroll target (e.g. jumping from a month card); never written back during scrolling. */
    var position: Binding<String?>? = nil
    /** Formatted date range of photos currently visible on screen, coalesced off the scroll hot path. */
    var onRange: ((String) -> Void)? = nil
    /** Called when pinching out past the widest column density (e.g. 7 -> Months). */
    var onZoomOut: (() -> Void)? = nil
    /** External zoom scale for 年/月/全部 transitions, applied inside the ScrollView so bottom-bar bleed never clips. */
    var viewScale: CGFloat = 1.0
    /** Below the last row, e.g. the memories under the newest photos. */
    var footer: AnyView? = nil
    @ViewBuilder var header: Header
    @AppStorage("columns") private var columns = 3
    @State private var width: CGFloat = 402
    @State private var adding: Asset?
    @State private var deleting: Asset?
    /** A photo that is only on this device; the NAS viewer cannot open it. */
    @State private var opening: Asset?
    @Environment(\.cloudBadges) private var badges
    @State private var tracker = VisibleDayTracker()
    /** Continuous visible column density while pinching (nil when settled); always scaled >= 1.0 so edges never show black bars. */
    @State private var liveCols: CGFloat?
    @State private var pinchStartCols: CGFloat = 3
    @State private var pinchAnchor: UnitPoint = .center
    @State private var lastSteppedCols = 3
    @Environment(\.photoNamespace) private var ns

    var body: some View {
        let shown = oldestFirst ? Array(list.reversed()) : list
        let triggerId: String? = shown.isEmpty ? nil : (oldestFirst ? shown[min(24, shown.count - 1)].id : shown[max(0, shown.count - 25)].id)
        let edgeId: String? = oldestFirst ? shown.first?.id : shown.last?.id

        // Continuous Apple Photos zoom math:
        // Pick the ceiling step >= activeCols so `zoomScale = renderStep / activeCols` is ALWAYS >= 1.0 (zero side black bars, zero ghosting!).
        let activeCols = liveCols ?? CGFloat(columns)
        let renderStep = columnSteps.first { CGFloat($0) >= activeCols - 0.001 } ?? columnSteps.last!
        let zoomScale = CGFloat(renderStep) / max(activeCols, 1)
        let n = max(renderStep, Int(width / (402 / CGFloat(renderStep))))
        let tileGap: CGFloat = n >= 11 ? 0.5 : n >= 7 ? 1 : 2
        let compactTile = activeCols >= 6.5
        let pillOpacity = min(max((activeCols - 6.2) / 1.8, 0), 1)

        ScrollViewReader { proxy in
            ScrollView {
                header
                Group {
                    if renderStep >= 9 {
                        let sections = groupChronologically(shown, byYear: activeCols >= 10.5)
                        LazyVStack(spacing: tileGap) {
                            ForEach(sections) { sec in
                                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: tileGap), count: n), spacing: tileGap) {
                                    ForEach(sec.items) { a in
                                        cell(a, shown: shown, triggerId: triggerId, edgeId: edgeId, compact: compactTile)
                                    }
                                }
                                .overlay(alignment: .topLeading) {
                                    if pillOpacity > 0.01 {
                                        sectionPill(year: sec.yearText, month: sec.monthText)
                                            .opacity(Double(pillOpacity))
                                            .padding(.leading, 12)
                                            .padding(.top, 8)
                                            .allowsHitTesting(false)
                                    }
                                }
                            }
                        }
                    } else {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: tileGap), count: n), spacing: tileGap) {
                            ForEach(shown) { a in
                                cell(a, shown: shown, triggerId: triggerId, edgeId: edgeId, compact: compactTile)
                            }
                        }
                    }
                }
                .scaleEffect(zoomScale * viewScale, anchor: pinchAnchor)
                footer
            }
            .softTopEdge()
            .defaultScrollAnchor(oldestFirst ? .bottom : .top)
            .defaultScrollAnchor(oldestFirst ? .bottom : nil, for: .sizeChanges) // older pages arrive above without moving what is on screen
            .onChange(of: position?.wrappedValue) {
                guard let target = position?.wrappedValue else { return }
                proxy.scrollTo(target, anchor: .top)
                position?.wrappedValue = nil
            }
        }
        .onDisappear { tracker.reset() }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .simultaneousGesture(
            MagnifyGesture()
                .onChanged { v in
                    if liveCols == nil {
                        pinchStartCols = CGFloat(columns)
                        lastSteppedCols = columns
                    }
                    pinchAnchor = v.startAnchor
                    let raw = max(v.magnification, 0.05)
                    let minC = CGFloat(columnSteps.first!)
                    let maxC = CGFloat(columnSteps.last!)
                    let next = min(max(pinchStartCols / raw, minC), maxC)
                    liveCols = next
                    let nearest = columnSteps.min(by: { abs(CGFloat($0) - next) < abs(CGFloat($1) - next) }) ?? columns
                    if nearest != lastSteppedCols {
                        lastSteppedCols = nearest
                        columns = nearest // keeps top-bar date subtitle synced live during pinch!
                    }
                }
                .onEnded { v in
                    guard let cur = liveCols else { return }
                    let target: Int
                    if abs(cur - pinchStartCols) < 0.35 && abs(v.magnification - 1) > 0.12 {
                        // Quick light pinch nudges one step in the pinch direction.
                        let idx = columnSteps.indices.min(by: { abs(CGFloat(columnSteps[$0]) - pinchStartCols) < abs(CGFloat(columnSteps[$1]) - pinchStartCols) }) ?? 1
                        if v.magnification > 1, idx > 0 { target = columnSteps[idx - 1] }
                        else if v.magnification < 1, idx < columnSteps.count - 1 { target = columnSteps[idx + 1] }
                        else { target = columnSteps[idx] }
                    } else {
                        target = columnSteps.min(by: { abs(CGFloat($0) - cur) < abs(CGFloat($1) - cur) }) ?? columns
                    }
                    // Keep the same renderStep throughout the settle spring, then swap cleanly at exact tile-size parity.
                    let settleTarget: CGFloat = cur > CGFloat(target) ? CGFloat(target) + 0.002 : CGFloat(target)
                    columns = target
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                        liveCols = settleTarget
                    } completion: {
                        liveCols = nil
                    }
                }
        )
        .sensoryFeedback(.selection, trigger: columns)
        .sheet(item: $adding) { AlbumPicker(ids: [$0.id]) }
        .sheet(item: $opening) { LocalViewer(asset: $0) } // not fullScreenCover: that is iOS only
        .confirmationDialog("刪除這個項目？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("刪除", role: .destructive) {
                guard let a = deleting else { return }
                Task { await attempt { try await Api.deletePhoto(a.id); Marks.shared.deleted.insert(a.id); onRemove?(a) } }
            }
            Button("取消", role: .cancel) {}
        } message: { Text("會移到「最近刪除」，之後可以還原。") }
    }

    /** Floating dark rounded-rectangle badge on the left of 9-col (2026年 9月) and 13-col (2026年) sections. */
    private func sectionPill(year: String, month: String?) -> some View {
        HStack(spacing: 4) {
            if let month {
                Text(year).foregroundStyle(.white.opacity(0.65))
                Text(month).foregroundStyle(.white)
            } else {
                Text(year).foregroundStyle(.white)
            }
        }
        .font(.system(size: 16, weight: .semibold))
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(.black.opacity(0.75), in: .rect(cornerRadius: 8))
    }

    private func cell(_ a: Asset, shown: [Asset], triggerId: String?, edgeId: String?, compact: Bool = false) -> some View {
        Color.clear.aspectRatio(1, contentMode: .fit)
            .overlay { Thumb(asset: a, compact: compact) }
            .overlay(alignment: .bottomLeading) {
                if badges && !compact { CloudBadge(state: a.isLocal ? Backup.shared.cloud(a.id) : .synced) }
            }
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
                    guard !a.isLocal else { return } // the selection bar's actions all go to the NAS
                    if sel.contains(a.id) { sel.remove(a.id) } else { sel.insert(a.id) }
                    if !Marks.shared.canWrite(a) { Marks.shared.readOnly.insert(a.id) } // the selection bar only sees ids
                    selection.wrappedValue = sel
                } else if a.isLocal {
                    opening = a
                } else if let i = shown.firstIndex(where: { $0.id == a.id }) {
                    openViewer(shown, i, onRemove: onRemove)
                }
            }
            .contextMenu {
                if !a.isLocal { // these all go to the NAS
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
                }
            } preview: {
                RemoteImage(url: Api.thumbURL(a.id), fit: true)
                    .aspectRatio(CGFloat(a.width ?? 1) / CGFloat(max(a.height ?? 1, 1)), contentMode: .fit)
                    .frame(width: 320)
            }
            .accessibilityAddTraits(selection.wrappedValue?.contains(a.id) == true ? .isSelected : [])
            .onAppear {
                tracker.appeared(a.id, takenAt: a.takenAt, onRange: onRange)
                if a.id == triggerId || a.id == edgeId { onNearEnd?() }
            }
            .onDisappear {
                tracker.disappeared(a.id, onRange: onRange)
            }
    }
}
extension PhotoGrid where Header == EmptyView {
    init(list: [Asset], oldestFirst: Bool = false, onNearEnd: (() -> Void)? = nil, onRemove: ((Asset) -> Void)? = nil,
         selection: Binding<Set<String>?> = .constant(nil), position: Binding<String?>? = nil, onRange: ((String) -> Void)? = nil,
         onZoomOut: (() -> Void)? = nil, viewScale: CGFloat = 1.0, footer: AnyView? = nil) {
        self.init(list: list, oldestFirst: oldestFirst, onNearEnd: onNearEnd, onRemove: onRemove, selection: selection, position: position, onRange: onRange, onZoomOut: onZoomOut, viewScale: viewScale, footer: footer) { EmptyView() }
    }
}

private extension View {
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
    var onRange: ((String) -> Void)? = nil
    var onZoomOut: (() -> Void)? = nil
    var viewScale: CGFloat = 1.0
    var footer: AnyView? = nil
    /** Photos from this device that are not on the NAS yet. */
    var local: [Asset] = []

    var body: some View {
        let list = feed.visible(with: local)
        Group {
            if list.isEmpty && !feed.loading {
                if let e = feed.error {
                    ContentUnavailableView {
                        Label("無法載入相片", systemImage: "exclamationmark.triangle")
                    } description: { Text(e) } actions: { Button("重試") { Task { await feed.reload() } } }
                } else { empty }
            } else {
                PhotoGrid(list: list, oldestFirst: oldestFirst, onNearEnd: { Task { await feed.more() } }, selection: selection, position: position, onRange: onRange, onZoomOut: onZoomOut, viewScale: viewScale, footer: footer)
            }
        }
        .refreshable {
            await feed.refresh()
            await Backup.shared.look(force: true)
        }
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
    @State private var backup = Backup.shared
    @State private var selection: Set<String>?
    @State private var range = VisibleDateRange()
    @AppStorage("columns") private var columns = 3

    /** Photos on this device that the NAS lacks, for the filter and storage space picked (not 我的最愛: they are not on the NAS to favourite). */
    private var locals: [Asset] {
        guard home.filter != 3, LibScope.photos.isOn(backup.library) else { return [] }
        return home.filter == 0 ? backup.localAssets : backup.localAssets.filter { $0.isVideo == (home.filter == 2) }
    }

    var body: some View {
        let isAll = home.view == .all
        ZStack {
            // Keep FeedGrid mounted so switching 年/月/全部 never tears down or hangs the LazyVGrid.
            FeedGrid(feed: home.feed, empty: home.filter == 3
                     ? EmptyState(icon: "heart", title: "還沒有我的最愛", message: "在相片上點愛心，就會出現在這裡。")
                     : EmptyState(icon: "photo.on.rectangle", title: "這裡還沒有相片", message: "開啟自動備份，或在 NAS 的相片儲存空間放入相片。"),
                     selection: $selection, oldestFirst: true, position: $home.position, onRange: { next in
                         if next != range.text { range.text = next }
                     }, onZoomOut: {
                         home.switchView(to: .months)
                     }, viewScale: isAll ? 1.0 : 0.86, local: locals)
                .environment(\.cloudBadges, true)
                .id(ObjectIdentifier(home.feed)) // a new filter or library choice is a new feed
                .opacity(isAll ? 1.0 : 0.0)
                .allowsHitTesting(isAll)

            if home.view == .months {
                MonthCards(
                    years: false,
                    onPick: { m in Task { await home.jump(to: m) } },
                    onZoomIn: { home.switchView(to: .all) },
                    onZoomOut: { home.switchView(to: .years) }
                )
                .transition(.asymmetric(
                    insertion: .scale(scale: home.zoomingIn ? 0.88 : 1.14).combined(with: .opacity),
                    removal: .scale(scale: home.zoomingIn ? 1.14 : 0.88).combined(with: .opacity)
                ))
            }

            if home.view == .years {
                MonthCards(
                    years: true,
                    onPick: { m in Task { await home.jump(to: m) } },
                    onZoomIn: { home.switchView(to: .months) },
                    onZoomOut: nil
                )
                .transition(.asymmetric(
                    insertion: .scale(scale: 1.14).combined(with: .opacity),
                    removal: .scale(scale: 1.14).combined(with: .opacity)
                ))
            }
        }
        .photosFallbackPill(show: selection == nil)
        .onChange(of: selection != nil) { home.selecting = (selection != nil) }
        .onChange(of: LibScope.photos.libs) { home.scopeChanged() }
        // When a backup run ends, bring in the NAS copies of what it sent, then drop the device ones.
        .onChange(of: backup.running) {
            guard !backup.running, !backup.finished.isEmpty else { return }
            Task { await home.feed.refresh(); backup.settle() }
        }
        .onDisappear { home.selecting = false }
        .task {
            Task { await backup.look() } // a big camera roll takes a while; the NAS photos must not wait for it
            await Marks.shared.loadFavs()
            await Marks.shared.loadRoles()
            await Memories.shared.load()
            await home.loadMonths()
        }
        #if os(iOS)
        // As in Photos: a large title on the buttons' row, with the photos blurred behind it.
        // Date range subtitle hides automatically at dense month/year zoom levels (9+ columns), where left pills show instead.
        .titleBar {
            PhotosTopHeader(
                filter: home.filter,
                refreshing: home.feed.refreshing,
                scopeLabel: LibScope.photos.label,
                showRange: home.view == .all && columns <= 5,
                range: range,
                selection: $selection,
                filterMenu: filterMenu
            )
        }
        .toolbar(.hidden, for: .navigationBar)
        .selectable($selection, toggle: false)
        #else
        .navigationTitle("相片")
        .subtitle([home.filter == 0 ? nil : filters[home.filter], LibScope.photos.label, home.view == .all && columns <= 5 && !range.text.isEmpty ? range.text : nil].compactMap { $0 }.joined(separator: " · "))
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
            LibScopeSection(scope: LibScope.photos)
        } label: {
            Image(systemName: home.filter == 0 && LibScope.photos.isAll ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
        }
        .accessibilityLabel("篩選")
    }
}

#if os(iOS)
private struct PhotosTopHeader<FilterMenu: View>: View {
    let filter: Int
    var refreshing = false
    let scopeLabel: String?
    let showRange: Bool
    let range: VisibleDateRange
    @Binding var selection: Set<String>?
    let filterMenu: FilterMenu

    var body: some View {
        let subtitle = [filter == 0 ? nil : filters[filter], scopeLabel, showRange && !range.text.isEmpty ? range.text : nil]
            .compactMap { $0 }.joined(separator: " · ")
        // The title shares one centred row with the buttons, as in Albums and Music; the subtitle goes underneath.
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: TitleRow.gap) {
                Text("相片").font(.largeTitle.bold())
                // The system's pull-to-refresh spinner sits under this bar where it can't be seen, so show one here.
                if refreshing { ProgressView() }
                Spacer()
                if selection == nil {
                    filterMenu.font(.title3).barCircle()
                }
                Button(selection == nil ? "選取" : "完成") { selection = selection == nil ? [] : nil }
                    .font(.body.weight(.semibold)).padding(.horizontal, 18).frame(height: TitleRow.button).glass(.capsule)
            }
            if !subtitle.isEmpty {
                Text(subtitle)
                    .font(.headline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: subtitle.isEmpty)
        .foregroundStyle(.primary)
        .tint(.primary)
        .titleRowPadding()
    }
}
#endif

private extension View {
    /** Fallback pill on macOS and iOS < 26.1; on iOS 26.1+, App.swift hosts LibraryModePill in tabViewBottomAccessory. */
    @ViewBuilder func photosFallbackPill(show: Bool) -> some View {
        #if os(iOS)
        if #available(iOS 26.1, *) {
            self
        } else {
            safeAreaInset(edge: .bottom) {
                if show { LibraryModePill().padding(.bottom, 10) }
            }
        }
        #else
        safeAreaInset(edge: .bottom) {
            if show { LibraryModePill().padding(.bottom, 10) }
        }
        #endif
    }
}

/**
 * Apple Photos iOS 26/27 Liquid Glass pill (年 / 月 / 全部) with tap, drag-scrub, and tactile feedback.
 * When hosted inside tabViewBottomAccessory (`inAccessory: true`), the system provides the outer Liquid Glass
 * capsule and morphs it smoothly down between the minimized tab icon and search circle on scroll.
 */
struct LibraryModePill: View {
    var inAccessory = false
    @State private var home = Home.shared
    @Namespace private var ns
    @State private var pressing = false
    @State private var pillWidth: CGFloat = 220

    var body: some View {
        let bar = HStack(spacing: 2) {
            ForEach(LibraryView.allCases) { mode in
                let active = home.view == mode
                Text(mode.label)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.primary.opacity(active ? 1.0 : 0.76))
                    .frame(maxWidth: inAccessory ? .infinity : nil, minHeight: 36, maxHeight: inAccessory ? .infinity : nil)
                    .frame(minWidth: inAccessory ? 0 : 74)
                    .background {
                        if active {
                            Capsule()
                                .fill(Color.primary.opacity(pressing ? 0.24 : 0.16))
                                .scaleEffect(pressing ? 1.03 : 1.0)
                                .matchedGeometryEffect(id: "libraryModePill", in: ns)
                        }
                    }
                    .contentShape(.capsule)
            }
        }
        .padding(inAccessory ? 3 : 4)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { pillWidth = max($0, 1) }
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { v in
                    if !pressing { pressing = true }
                    let idx = min(max(Int((v.location.x / pillWidth) * CGFloat(LibraryView.allCases.count)), 0), LibraryView.allCases.count - 1)
                    let target = LibraryView.allCases[idx]
                    if target != home.view { home.switchView(to: target) }
                }
                .onEnded { v in
                    let idx = min(max(Int((v.location.x / pillWidth) * CGFloat(LibraryView.allCases.count)), 0), LibraryView.allCases.count - 1)
                    let target = LibraryView.allCases[idx]
                    if target != home.view { home.switchView(to: target) }
                    pressing = false
                }
        )
        .sensoryFeedback(.selection, trigger: home.view)
        .accessibilityElement(children: .contain)

        if inAccessory {
            bar
        } else {
            bar
                .glass(.capsule)
                .scaleEffect(pressing ? 1.04 : 1.0)
                .animation(.spring(response: 0.24, dampingFraction: 0.75), value: pressing)
        }
    }
}

#if os(iOS)
extension View {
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

/** 年 and 月: cached cards with pinch-to-zoom feedback; tapping a card opens All at that month. */
private struct MonthCards: View {
    let years: Bool
    let onPick: (String) -> Void
    var onZoomIn: (() -> Void)? = nil
    var onZoomOut: (() -> Void)? = nil
    @State private var home = Home.shared
    @State private var pinchScale: CGFloat = 1.0
    @State private var pinchAnchor: UnitPoint = .center

    private struct Card: Identifiable { let id: String; let title: String; let sub: String; let count: Int; let cursor: String; let month: String }

    var body: some View {
        let months = home.months
        let cards: [Card] = years
            ? Dictionary(grouping: months, by: { String($0.month.prefix(4)) }).map { y, ms in
                let newest = ms.max { $0.month < $1.month }!
                return Card(id: y, title: "\(y)年", sub: "", count: ms.reduce(0) { $0 + $1.count }, cursor: newest.cursor, month: newest.month)
            }.sorted { $0.id < $1.id }
            : months.reversed().map { m in
                Card(id: m.month, title: "\(Int(m.month.suffix(2)) ?? 0)月", sub: "\(String(m.month.prefix(4)))年", count: m.count, cursor: m.cursor, month: m.month)
            }
        ScrollView {
            LazyVStack(spacing: 14) {
                ForEach(cards) { c in
                    Button { onPick(c.month) } label: { CardView(title: c.title, sub: c.sub, count: c.count, cursor: c.cursor, tall: years) }
                        .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            .scaleEffect(pinchScale, anchor: pinchAnchor)
            .opacity(Double(1.0 - min(abs(pinchScale - 1.0) * 1.4, 0.45)))
        }
        .softTopEdge()
        .defaultScrollAnchor(.bottom)
        .simultaneousGesture(
            MagnifyGesture()
                .onChanged { v in
                    pinchAnchor = v.startAnchor
                    let raw = v.magnification
                    pinchScale = raw >= 1
                        ? 1 + min(raw - 1, 0.4) * 0.7
                        : max(0.76, 1 - (1 - raw) * 0.7)
                }
                .onEnded { v in
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                        pinchScale = 1.0
                    }
                    if v.magnification > 1.15 { onZoomIn?() }
                    else if v.magnification < 0.85 { onZoomOut?() }
                }
        )
        .task { await home.loadMonths() }
    }

    private struct CardView: View {
        let title: String, sub: String, count: Int, cursor: String, tall: Bool
        @State private var home = Home.shared
        var body: some View {
            let cover = home.monthCovers[cursor]
            ZStack(alignment: .topLeading) {
                RemoteImage(url: cover.flatMap(Api.thumbURL), maxPixel: 800)
                LinearGradient(colors: [.black.opacity(0.48), .clear], startPoint: .top, endPoint: .center)
                VStack(alignment: .leading, spacing: 0) {
                    if !sub.isEmpty { Text(sub).font(.subheadline.weight(.semibold)).opacity(0.85) }
                    Text(title).font(.system(size: tall ? 34 : 28, weight: .bold))
                    Text("\(count) 項").font(.footnote).opacity(0.85)
                }
                .foregroundStyle(.white).padding(16)
            }
            .frame(height: tall ? 300 : 220).clipShape(.rect(cornerRadius: 22))
            .contentShape(.rect)
            .task(id: cursor) { _ = await home.cover(for: cursor) }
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
