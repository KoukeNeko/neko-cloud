import SwiftUI
import QuickLook
#if os(iOS)
import UIKit
import Photos
#endif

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
        LibScope.photos.offered = []; LibScope.music.forget()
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
    static let photos = LibScope("libScope.photos"), music = LibScope("libScope.music", sync: true)
    struct Offer: Identifiable, Hashable { let id: String; let name: String; var count: Int? = nil }

    /** The libraries this space can show, filled by its screen. */
    var offered: [Offer] = []
    /** Kept on this device; music's is also kept on the NAS for every device, once the NAS can (sync). */
    private(set) var only: Set<String>? { didSet { UserDefaults.standard.set(only.map { Array($0) }, forKey: key) } }
    private let key: String
    private let sync: Bool
    /** The NAS keeps the music choice; an older one leaves it to each device. */
    private var onNAS = false
    /** Choices still on their way to the NAS; a summary fetched meanwhile may hold the old one. */
    private var saving = 0

    init(_ key: String, sync: Bool = false) {
        self.key = key
        self.sync = sync
        only = (UserDefaults.standard.array(forKey: key) as? [String]).map(Set.init)
    }

    /** Music: the libraries offered and the choice the NAS keeps ([] is every library), from a summary. */
    func adopt(_ s: MusicSummary) {
        if offered != s.sources { offered = s.sources }
        guard let saved = s.musicLibs else { onNAS = false; return }
        onNAS = true
        // The choice this device made before the NAS kept one goes up once, unless another device already chose.
        let sent = key + ".sent"
        if !UserDefaults.standard.bool(forKey: sent) {
            if saved.isEmpty, only != nil, !isAll {
                return choose(only) { UserDefaults.standard.set(true, forKey: sent) }
            }
            UserDefaults.standard.set(true, forKey: sent)
        }
        let next = saved.isEmpty ? nil : Set(saved)
        if saving == 0, only != next { only = next }
    }

    /** Music: the choice belongs to the account; the next one's summary brings its own. */
    func forget() { offered = []; only = nil; onNAS = false }

    private func choose(_ next: Set<String>?, then saved: @escaping () -> Void = {}) {
        let before = only
        only = next
        guard sync, onNAS else { return }
        saving += 1
        Task {
            defer { saving -= 1 }
            do {
                try await Api.setMusicSources(next.map(Array.init) ?? [])
                saved()
            } catch {
                if only == next { only = before } // not saved: show the choice the NAS still has
            }
        }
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


    func toggle(_ id: String) {
        var s = isAll ? Set(offered.map(\.id)) : Set(chosen)
        if s.contains(id) { guard s.count > 1 else { return }; s.remove(id) } else { s.insert(id) }
        choose(s.count == offered.count ? nil : s)
    }

    /** Everything, or (when everything is on) just the first, since one must stay. */
    func toggleAll() { choose(isAll ? offered.first.map { [$0.id] } : nil) }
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

    /** A [position] that means "the newest photo", sent when the Photos tab is tapped again. */
    static let newest = "\u{0}newest"

    /** The Photos tab was tapped while showing: back to 全部, at the newest photo. */
    func showNewest() {
        if view != .all { switchView(to: .all) }
        position = Home.newest
    }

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
    /** Hides ViewerScreen without tearing it down while the UIKit GPU hero flight or interactive drag runs. */
    var hidingForFlight = false
    /** The photo on screen, so closing flies solidly back into its tile. */
    var current: String?
    /** Exact window-space frame of ZoomImage's page container inside ViewerScreen. */
    @ObservationIgnored var pageRect: CGRect = .zero
    /** Called after the viewer removes an item (deleted or restored), so the page can drop it too. */
    var onRemove: ((Asset) -> Void)?

    var currentAsset: Asset? {
        if let cur = current, let hit = list.first(where: { $0.id == cur }) { return hit }
        return list[safe: index]
    }
}

func openViewer(_ list: [Asset], _ i: Int, onRemove: ((Asset) -> Void)? = nil) {
    let v = Viewer.shared
    v.hidingForFlight = false
    v.list = list; v.index = i; v.current = list[safe: i]?.id; v.onRemove = onRemove; v.open = true
}

#if os(iOS)
/**
 * Zero-stutter 120Hz UIKit/Core Animation hero flight coordinator for Apple Photos-style transitions:
 * - Runs open flight, interactive drag-down, and close flight purely in UIKit on the key UIWindow
 *   (0 SwiftUI layout passes per frame, 0ms tap latency, ViewerScreen mounted AFTER open flight lands
 *   and torn down AFTER close flight lands!).
 * - Keeps the active tile hollow (black in dark mode / white in light mode) on ZoomablePhotoGridController
 *   for the entire flight & viewing lifecycle, including when swiping to a different photo inside ViewerScreen.
 */
final class HeroFlightCoordinator {
    static let shared = HeroFlightCoordinator()

    private weak var activeGrid: ZoomablePhotoGridController?
    private var overlayWindowView: UIView?
    private var backdropView: UIView?
    private var heroImageView: UIImageView?
    private var currentSourceRect: CGRect?
    private var currentHeroImage: UIImage?
    private var currentAsset: Asset?
    private var isAnimating = false
    private var isDragging = false
    private var dragBaseDest: CGRect = .zero
    private var lastDragRect: CGRect = .zero
    private var lastBackdropAlpha: CGFloat = 1.0

    private init() {}

    private var keyWindow: UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
            ?? UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows.first }.first
    }

    private func aspectFitRect(for asset: Asset?, image: UIImage?, in container: CGRect) -> CGRect {
        let box = container.width > 0 && container.height > 0 ? container : CGRect(x: 0, y: 0, width: 393, height: 852)
        let ratio: CGFloat
        if let img = image, img.size.width > 0, img.size.height > 0 {
            ratio = img.size.width / img.size.height
        } else if let a = asset, let w = a.width, let h = a.height, w > 0, h > 0 {
            ratio = CGFloat(w) / CGFloat(h)
        } else {
            ratio = 1
        }
        let fitW: CGFloat
        let fitH: CGFloat
        if box.width / box.height > ratio {
            fitH = box.height
            fitW = fitH * ratio
        } else {
            fitW = box.width
            fitH = fitW / max(ratio, 0.01)
        }
        return CGRect(
            x: box.midX - fitW / 2,
            y: box.midY - fitH / 2,
            width: fitW,
            height: fitH
        )
    }

    private func ensureOverlay(in window: UIWindow, blocking: Bool) -> (UIView, UIView, UIImageView) {
        if let host = overlayWindowView, let bg = backdropView, let iv = heroImageView {
            if host.superview !== window {
                host.frame = window.bounds
                window.addSubview(host)
            }
            host.isUserInteractionEnabled = blocking
            host.alpha = 1
            host.isHidden = false
            window.bringSubviewToFront(host)
            return (host, bg, iv)
        }
        let host = UIView(frame: window.bounds)
        host.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.backgroundColor = .clear
        host.isUserInteractionEnabled = blocking

        let bg = UIView(frame: host.bounds)
        bg.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        bg.backgroundColor = .systemBackground
        bg.alpha = 0
        host.addSubview(bg)

        let iv = UIImageView()
        iv.contentMode = .scaleAspectFill
        iv.clipsToBounds = true
        host.addSubview(iv)

        window.addSubview(host)
        overlayWindowView = host
        backdropView = bg
        heroImageView = iv
        return (host, bg, iv)
    }

    private func removeOverlay() {
        overlayWindowView?.removeFromSuperview()
        overlayWindowView = nil
        backdropView = nil
        heroImageView = nil
    }

    /** Instant 0ms GPU hero lift from a tapped UIKit photo tile -> mounts ViewerScreen only after landing! */
    func present(
        from grid: ZoomablePhotoGridController,
        list: [Asset],
        index: Int,
        sourceRect: CGRect,
        heroImage: UIImage?,
        onRemove: ((Asset) -> Void)?
    ) {
        guard !isAnimating, let asset = list[safe: index], let window = keyWindow else {
            openViewer(list, index, onRemove: onRemove)
            return
        }
        isAnimating = true
        isDragging = false
        activeGrid = grid
        currentAsset = asset
        currentSourceRect = sourceRect
        currentHeroImage = heroImage

        // Hollow out the original tile slot immediately (black in dark mode / white in light mode).
        grid.setLiftedAsset(asset.id)

        let (host, bg, iv) = ensureOverlay(in: window, blocking: true)
        iv.image = heroImage
        iv.frame = sourceRect
        bg.alpha = 0

        let targetBox = Viewer.shared.pageRect.width > 0 ? Viewer.shared.pageRect : window.bounds
        let destRect = aspectFitRect(for: asset, image: heroImage, in: targetBox)
        host.layoutIfNeeded()

        UIView.animate(
            withDuration: 0.34,
            delay: 0,
            usingSpringWithDamping: 0.88,
            initialSpringVelocity: 0.4,
            options: [.curveEaseOut]
        ) {
            iv.frame = destRect
            bg.alpha = 1
        } completion: { [weak self] _ in
            guard let self else { return }
            // Mount ViewerScreen only AFTER the 120Hz GPU flight has finished so tap & flight never stutter!
            let v = Viewer.shared
            v.hidingForFlight = false
            v.list = list
            v.index = index
            v.current = asset.id
            v.onRemove = onRemove
            v.open = true
            self.lastBackdropAlpha = 1

            // Fallback safety handoff in case viewerDidAppear already fired or is delayed.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
                self?.finishOpenHandoff()
            }
        }
    }

    /** Called from ViewerScreen.onAppear once SwiftUI has rendered frame 0 underneath the GPU hero overlay. */
    func viewerDidAppear() {
        DispatchQueue.main.async { [weak self] in
            self?.finishOpenHandoff()
        }
    }

    private func finishOpenHandoff() {
        guard isAnimating, Viewer.shared.open, !Viewer.shared.hidingForFlight else { return }
        isAnimating = false
        if !isDragging {
            removeOverlay()
        }
    }

    /** Called by ViewerScreen when user swipes sideways to a new photo: moves cutout hole & updates sourceRect. */
    func syncCurrentAsset(_ asset: Asset?, fallbackImage: UIImage?) {
        currentAsset = asset
        if let fallbackImage { currentHeroImage = fallbackImage }
        guard let id = asset?.id, let grid = activeGrid else { return }
        if let (rect, cellImg) = grid.syncLiftedAsset(id) {
            currentSourceRect = rect
            if currentHeroImage == nil, let cellImg {
                currentHeroImage = cellImg
            }
        }
    }

    /** Called by ZoomImage once full-res 2560px image decodes so drag-down & close flight use crisp resolution. */
    func updateActiveImage(_ image: UIImage) {
        currentHeroImage = image
        if isDragging {
            heroImageView?.image = image
        }
    }

    /** 120Hz interactive downward drag: pure UIKit frame + backdrop alpha, ZERO SwiftUI re-renders per frame! */
    func updateDrag(translation: CGSize) {
        guard !isAnimating, let window = keyWindow else { return }
        let (_, bg, iv) = ensureOverlay(in: window, blocking: false)
        if !isDragging {
            isDragging = true
            let box = Viewer.shared.pageRect.width > 0 ? Viewer.shared.pageRect : window.bounds
            dragBaseDest = aspectFitRect(for: currentAsset, image: currentHeroImage, in: box)
            iv.image = currentHeroImage
            iv.frame = dragBaseDest
            bg.alpha = 1
            Viewer.shared.hidingForFlight = true
        }
        let progress = min(max(translation.height / 260, 0), 1)
        let scale = max(0.54, 1.0 - progress * 0.44)
        let alpha = max(0, 1.0 - progress * 1.55)
        let w = dragBaseDest.width * scale
        let h = dragBaseDest.height * scale
        let rect = CGRect(
            x: dragBaseDest.midX + translation.width - w / 2,
            y: dragBaseDest.midY + translation.height - h / 2,
            width: w,
            height: h
        )
        iv.frame = rect
        bg.alpha = alpha
        lastDragRect = rect
        lastBackdropAlpha = alpha
    }

    func endDrag(translation: CGSize, predicted: CGSize) {
        guard isDragging else { return }
        if translation.height > 85 || predicted.height > 240 {
            isDragging = false
            dismiss(from: lastDragRect, startBackdropAlpha: lastBackdropAlpha)
        } else {
            isAnimating = true
            UIView.animate(
                withDuration: 0.30,
                delay: 0,
                usingSpringWithDamping: 0.86,
                initialSpringVelocity: 0.3,
                options: [.curveEaseOut]
            ) {
                self.heroImageView?.frame = self.dragBaseDest
                self.backdropView?.alpha = 1
            } completion: { [weak self] _ in
                guard let self else { return }
                self.isDragging = false
                self.isAnimating = false
                Viewer.shared.hidingForFlight = false
                DispatchQueue.main.async {
                    self.removeOverlay()
                }
            }
        }
    }

    /** 120Hz solid GPU close flight straight back into the hollowed tile -> tears down ViewerScreen AFTER landing! */
    func dismiss(from startRect: CGRect? = nil, startBackdropAlpha: CGFloat = 1.0) {
        guard !isAnimating else { return }
        // Refresh the target tile rect right before launching in case layout shifted.
        if let id = Viewer.shared.current, let grid = activeGrid, let (rect, cellImg) = grid.syncLiftedAsset(id) {
            currentSourceRect = rect
            if currentHeroImage == nil { currentHeroImage = cellImg }
        }
        guard let target = currentSourceRect, target.width > 1, target.height > 1, let window = keyWindow else {
            activeGrid?.setLiftedAsset(nil)
            removeOverlay()
            Viewer.shared.hidingForFlight = false
            Viewer.shared.open = false
            return
        }

        isAnimating = true
        let (_, bg, iv) = ensureOverlay(in: window, blocking: true)
        let box = Viewer.shared.pageRect.width > 0 ? Viewer.shared.pageRect : window.bounds
        let start = startRect ?? aspectFitRect(for: currentAsset ?? Viewer.shared.currentAsset, image: currentHeroImage, in: box)
        iv.image = currentHeroImage
        iv.frame = start
        bg.alpha = startBackdropAlpha

        // Hide ViewerScreen immediately (keep it alive until flight lands so teardown never drops a frame!).
        Viewer.shared.hidingForFlight = true

        UIView.animate(
            withDuration: 0.30,
            delay: 0,
            usingSpringWithDamping: 0.88,
            initialSpringVelocity: 0.4,
            options: [.curveEaseOut]
        ) {
            iv.frame = target
            bg.alpha = 0
        } completion: { [weak self] _ in
            guard let self else { return }
            // Unhide the UIKit cell right under the landed photo and drop the overlay seamlessly.
            self.activeGrid?.setLiftedAsset(nil)
            self.removeOverlay()
            self.isAnimating = false
            self.currentSourceRect = nil
            self.currentHeroImage = nil
            self.currentAsset = nil
            self.activeGrid = nil

            // Tear down ViewerScreen quietly on the next runloop tick, after the animation is 100% done!
            DispatchQueue.main.async {
                Viewer.shared.open = false
                Viewer.shared.hidingForFlight = false
            }
        }
    }

    /** Immediate cleanup (e.g. sign-out). */
    func reset() {
        activeGrid?.setLiftedAsset(nil)
        removeOverlay()
        isAnimating = false
        isDragging = false
        currentSourceRect = nil
        currentHeroImage = nil
        currentAsset = nil
        activeGrid = nil
        Viewer.shared.hidingForFlight = false
    }
}
#endif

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
    /** Pull-to-refresh handler for the UIKit iOS grid (SwiftUI fallback uses .reloadable). */
    var onRefresh: (() async -> Void)? = nil
    /** External zoom scale for 年/月/全部 transitions, applied inside the ScrollView so bottom-bar bleed never clips. */
    var viewScale: CGFloat = 1.0
    /** Below the last row, e.g. the memories under the newest photos. */
    var footer: AnyView? = nil
    @ViewBuilder var header: Header
    @AppStorage("columns") private var columns = 3
    @State private var width: CGFloat = 402
    @State private var adding: Asset?
    @State private var deleting: Asset?
    @Environment(\.cloudBadges) private var badges
    @State private var tracker = VisibleDayTracker()
    /** Continuous visible column density while pinching (nil when settled); always scaled >= 1.0 so edges never show black bars. */
    @State private var liveCols: CGFloat?
    @State private var pinchStartCols: CGFloat = 3
    @State private var pinchAnchor: UnitPoint = .center
    @State private var lastSteppedCols = 3
    @State private var safeInsets = EdgeInsets()
    @Environment(\.photoNamespace) private var ns

    var body: some View {
        let shown = oldestFirst ? Array(list.reversed()) : list
        Group {
            #if os(iOS)
            if Header.self == EmptyView.self && footer == nil {
                // Observe backup & favorite changes so UIKit visible cells refresh badges live.
                // Intentionally does NOT observe Viewer.shared so opening/swiping/closing never re-renders the grid!
                let _ = (Backup.shared.running, Backup.shared.finished.count, Marks.shared.favs.count)
                ZStack {
                    GeometryReader { g in
                        Color.clear
                            .onAppear { safeInsets = g.safeAreaInsets }
                            .onChange(of: g.safeAreaInsets) { _, v in safeInsets = v }
                    }
                    .allowsHitTesting(false)

                    IOSPhotoGridView(
                        shown: shown,
                        oldestFirst: oldestFirst,
                        columns: $columns,
                        selection: selection,
                        position: position,
                        showCloudBadges: badges,
                        viewScale: viewScale,
                        safeArea: safeInsets,
                        onNearEnd: onNearEnd,
                        onRange: onRange,
                        onRefresh: onRefresh,
                        onRemove: onRemove,
                        onAddAlbum: { adding = $0 },
                        onRequestDelete: { deleting = $0 }
                    )
                    .ignoresSafeArea()
                    .softTopEdge()
                }
            } else {
                swiftUIGrid(shown: shown)
            }
            #else
            swiftUIGrid(shown: shown)
            #endif
        }
        .sheet(item: $adding) { AlbumPicker(ids: [$0.id]) }        .confirmationDialog("要刪除這個項目嗎？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("刪除", role: .destructive) {
                guard let a = deleting else { return }
                Task { await attempt { try await Api.deletePhoto(a.id); Marks.shared.deleted.insert(a.id); onRemove?(a) } }
            }
            Button("取消", role: .cancel) {}
        } message: { Text("會移到「最近刪除」，之後可以還原。") }
    }

    @ViewBuilder
    private func swiftUIGrid(shown: [Asset]) -> some View {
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
                if target == Home.newest {
                    if let id = oldestFirst ? shown.last?.id : shown.first?.id {
                        withAnimation { proxy.scrollTo(id, anchor: oldestFirst ? .bottom : .top) }
                    }
                } else {
                    proxy.scrollTo(target, anchor: .top)
                }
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
                if badges && !compact { CloudBadge(state: Backup.shared.cloud(a)) }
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
         onZoomOut: (() -> Void)? = nil, onRefresh: (() async -> Void)? = nil, viewScale: CGFloat = 1.0, footer: AnyView? = nil) {
        self.init(list: list, oldestFirst: oldestFirst, onNearEnd: onNearEnd, onRemove: onRemove, selection: selection, position: position, onRange: onRange, onZoomOut: onZoomOut, onRefresh: onRefresh, viewScale: viewScale, footer: footer) { EmptyView() }
    }
}

#if os(iOS)
// MARK: - Native UIKit Dual-Layer Continuous Pinch-to-Zoom Photo Grid (iOS)

private func normalizedColumnStep(_ cols: Int) -> Int {
    columnSteps.min(by: { abs($0 - cols) < abs($1 - cols) }) ?? 3
}

private func formatVisibleDays<C: Collection>(_ days: C) -> String where C.Element == String {
    guard let lo = days.min(), let hi = days.max() else { return "" }
    func parse(_ s: String) -> (Int, Int, Int)? {
        let p = s.split(separator: "-")
        guard p.count == 3, let y = Int(p[0]), let m = Int(p[1]), let d = Int(p[2]) else { return nil }
        return (y, m, d)
    }
    guard let a = parse(lo), let b = parse(hi) else { return "" }
    let start = "\(a.0)年\(a.1)月\(a.2)日"
    if a == b { return start }
    return start + "～" + (a.0 == b.0 ? "" : "\(b.0)年") + "\(b.1)月\(b.2)日"
}

/**
 * High-performance single-section UICollectionViewLayout supporting all 5 Apple Photos zoom densities:
 * - 1 col: full-width aspect-ratio cards (clamped 0.65...1.45, 2pt gap)
 * - 3 / 5 cols: edge-to-edge square grid (2pt gap)
 * - 9 cols: chronological month blocks with floating "2026年 9月" dark pill (1pt gap)
 * - 13 cols: chronological year blocks with floating "2026年" dark pill (0.5pt gap)
 *
 * Uses a single section so `IndexPath(item: flatIndex, section: 0)` is invariant across all densities,
 * giving O(1) focal-photo frame lookup and O(log N) visible-rect queries during 120Hz dual-layer pinch.
 */
private final class PhotoGridLayout: UICollectionViewLayout {
    static let pillKind = "PhotoSectionPill"

    struct PillInfo {
        let index: Int
        let frame: CGRect
        let yearText: String
        let monthText: String?
    }

    private(set) var cols: Int = 3
    private(set) var items: [Asset] = []
    private(set) var pills: [PillInfo] = []
    private var itemAttrs: [UICollectionViewLayoutAttributes] = []
    private var pillAttrs: [UICollectionViewLayoutAttributes] = []
    private var contentSize: CGSize = .zero
    private var layoutWidth: CGFloat = 0

    func configure(items: [Asset], cols: Int, width: CGFloat) {
        let w = max(width, 1)
        let normCols = normalizedColumnStep(cols)
        self.items = items
        self.cols = normCols
        self.layoutWidth = w
        recompute(width: w)
        invalidateLayout()
    }

    func frameForItem(at index: Int) -> CGRect {
        guard index >= 0, index < itemAttrs.count else { return .zero }
        return itemAttrs[index].frame
    }

    override func prepare() {
        super.prepare()
        let w = collectionView?.bounds.width ?? layoutWidth
        if w > 0, abs(w - layoutWidth) > 0.5 {
            layoutWidth = w
            recompute(width: w)
        }
    }

    override var collectionViewContentSize: CGSize { contentSize }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
        abs(newBounds.width - layoutWidth) > 0.5
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard indexPath.section == 0, indexPath.item >= 0, indexPath.item < itemAttrs.count else { return nil }
        return itemAttrs[indexPath.item]
    }

    override func layoutAttributesForSupplementaryView(ofKind elementKind: String, at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard elementKind == Self.pillKind, indexPath.item >= 0, indexPath.item < pillAttrs.count else { return nil }
        return pillAttrs[indexPath.item]
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        var result: [UICollectionViewLayoutAttributes] = []
        let count = itemAttrs.count
        if count > 0 {
            // Binary search for first item whose maxY >= rect.minY (rows have monotonically non-decreasing minY).
            var lo = 0, hi = count
            while lo < hi {
                let mid = (lo + hi) >> 1
                if itemAttrs[mid].frame.maxY < rect.minY {
                    lo = mid + 1
                } else {
                    hi = mid
                }
            }
            // Step back one full row in case variable heights exist, then scan while minY <= rect.maxY.
            var i = max(0, lo - max(cols, 13))
            while i < count {
                let attr = itemAttrs[i]
                if attr.frame.minY > rect.maxY { break }
                if attr.frame.intersects(rect) {
                    result.append(attr)
                }
                i += 1
            }
        }
        for attr in pillAttrs where attr.frame.intersects(rect) {
            result.append(attr)
        }
        return result
    }

    private func recompute(width w: CGFloat) {
        itemAttrs.removeAll(keepingCapacity: true)
        pillAttrs.removeAll(keepingCapacity: true)
        pills.removeAll(keepingCapacity: true)

        guard !items.isEmpty, w > 0 else {
            contentSize = CGSize(width: w, height: 0)
            return
        }

        if cols == 1 {
            let gap: CGFloat = 2
            var y: CGFloat = 0
            itemAttrs.reserveCapacity(items.count)
            for (i, a) in items.enumerated() {
                let aspect: CGFloat
                if let pw = a.width, let ph = a.height, pw > 0, ph > 0 {
                    aspect = min(max(CGFloat(ph) / CGFloat(pw), 0.65), 1.45)
                } else {
                    aspect = 0.75
                }
                let h = (w * aspect).rounded()
                let attr = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: i, section: 0))
                attr.frame = CGRect(x: 0, y: y, width: w, height: h)
                itemAttrs.append(attr)
                y += h + gap
            }
            contentSize = CGSize(width: w, height: max(0, y - gap))
            return
        }

        let effectiveCols = max(cols, Int(w / (402 / CGFloat(cols))))
        let gap: CGFloat = cols >= 13 ? 0.5 : cols >= 9 ? 1.0 : 2.0
        let tile = (w - gap * CGFloat(effectiveCols - 1)) / CGFloat(effectiveCols)
        let stride = tile + gap
        itemAttrs.reserveCapacity(items.count)

        if cols >= 9 {
            let byYear = cols >= 13
            var y: CGFloat = 0
            var currentKey = ""
            var colInSection = 0
            var sectionCount = 0

            func makeLabel(for key: String) -> (String, String?) {
                if key.count >= 4 {
                    let yr = "\(key.prefix(4))年"
                    if !byYear, key.count >= 7, let m = Int(key.dropFirst(5).prefix(2)) {
                        return (yr, "\(m)月")
                    }
                    return (yr, nil)
                }
                return ("日期不明", nil)
            }

            for (i, a) in items.enumerated() {
                let iso = a.takenAt ?? ""
                let key: String
                if byYear {
                    key = iso.count >= 4 ? String(iso.prefix(4)) : ""
                } else {
                    key = iso.count >= 7 ? String(iso.prefix(7)) : ""
                }
                if i == 0 || key != currentKey {
                    if i > 0 {
                        // Finish previous section's partial row before starting new section.
                        if colInSection > 0 {
                            y += stride
                        }
                    }
                    currentKey = key
                    colInSection = 0
                    let (yr, mo) = makeLabel(for: key)
                    let pillFrame = CGRect(x: 12, y: y + 8, width: min(220, w - 24), height: 30)
                    let pAttr = UICollectionViewLayoutAttributes(
                        forSupplementaryViewOfKind: Self.pillKind,
                        with: IndexPath(item: sectionCount, section: 0)
                    )
                    pAttr.frame = pillFrame
                    pAttr.zIndex = 10
                    pillAttrs.append(pAttr)
                    pills.append(PillInfo(index: sectionCount, frame: pillFrame, yearText: yr, monthText: mo))
                    sectionCount += 1
                }

                let x = CGFloat(colInSection) * stride
                let attr = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: i, section: 0))
                attr.frame = CGRect(x: x, y: y, width: tile, height: tile)
                itemAttrs.append(attr)

                colInSection += 1
                if colInSection >= effectiveCols {
                    colInSection = 0
                    y += stride
                }
            }
            if colInSection > 0 {
                y += tile
            } else if y > 0 {
                y -= gap
            }
            contentSize = CGSize(width: w, height: max(0, y))
        } else {
            for i in 0..<items.count {
                let row = i / effectiveCols
                let col = i % effectiveCols
                let attr = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: i, section: 0))
                attr.frame = CGRect(x: CGFloat(col) * stride, y: CGFloat(row) * stride, width: tile, height: tile)
                itemAttrs.append(attr)
            }
            let rows = (items.count + effectiveCols - 1) / effectiveCols
            let totalH = rows > 0 ? CGFloat(rows) * tile + CGFloat(rows - 1) * gap : 0
            contentSize = CGSize(width: w, height: totalH)
        }
    }
}

/** Floating dark rounded-rectangle date pill for 9-col ("2026年 9月") and 13-col ("2026年") views. */
private final class PhotoSectionPillView: UICollectionReusableView {
    static let reuseId = "PhotoSectionPillView"
    private let pill = UIView()
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        pill.backgroundColor = UIColor.black.withAlphaComponent(0.75)
        pill.layer.cornerRadius = 8
        pill.layer.cornerCurve = .continuous
        pill.translatesAutoresizingMaskIntoConstraints = false
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(pill)
        pill.addSubview(label)
        NSLayoutConstraint.activate([
            pill.leadingAnchor.constraint(equalTo: leadingAnchor),
            pill.topAnchor.constraint(equalTo: topAnchor),
            label.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -10),
            label.topAnchor.constraint(equalTo: pill.topAnchor, constant: 4),
            label.bottomAnchor.constraint(equalTo: pill.bottomAnchor, constant: -4)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(year: String, month: String?) {
        let font = UIFont.systemFont(ofSize: 16, weight: .semibold)
        let attr = NSMutableAttributedString()
        if let month {
            attr.append(NSAttributedString(string: year + " ", attributes: [
                .font: font,
                .foregroundColor: UIColor.white.withAlphaComponent(0.65)
            ]))
            attr.append(NSAttributedString(string: month, attributes: [
                .font: font,
                .foregroundColor: UIColor.white
            ]))
        } else {
            attr.append(NSAttributedString(string: year, attributes: [
                .font: font,
                .foregroundColor: UIColor.white
            ]))
        }
        label.attributedText = attr
    }
}

/** Pure UIKit cell for 120Hz scrolling & zero-blank-frame dual-layer pinch transitions. */
private final class PhotoThumbCell: UICollectionViewCell {
    static let reuseId = "PhotoThumbCell"
    private static let localCache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 400
        return c
    }()
    private static let phAssetCache: NSCache<NSString, PHAsset> = {
        let c = NSCache<NSString, PHAsset>()
        c.countLimit = 1000
        return c
    }()
    private static let livePhotoSymbol = UIImage(systemName: "livephoto", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
    private static let cloudConfig = UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
    private static let checkOnSymbol: UIImage? = {
        let cfg = UIImage.SymbolConfiguration(pointSize: 20, weight: .regular)
        let palette = UIImage.SymbolConfiguration(paletteColors: [.white, UIColor(Color.accent)])
        return UIImage(systemName: "checkmark.circle.fill", withConfiguration: cfg.applying(palette))
    }()
    private static let checkOffSymbol = UIImage(systemName: "circle", withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .regular))

    private let imageView = UIImageView()
    private let durationLabel = UILabel()
    private let liveIcon = UIImageView()
    private let cloudIcon = UIImageView()
    private let selectionTint = UIView()
    private let checkIcon = UIImageView()

    private var assetId: String = ""
    private var loadedMaxPixel: Int = 0
    private var loadingTargetPixel: Int = 0
    private var loadTask: Task<Void, Never>?
    private var phRequestId: PHImageRequestID = PHInvalidImageRequestID
    private var lastCloudState: Cloud?

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = .tertiarySystemFill
        contentView.clipsToBounds = true

        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.frame = contentView.bounds
        imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        contentView.addSubview(imageView)

        selectionTint.backgroundColor = UIColor.white.withAlphaComponent(0.25)
        selectionTint.frame = contentView.bounds
        selectionTint.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        selectionTint.isHidden = true
        contentView.addSubview(selectionTint)

        durationLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        durationLabel.textColor = .white
        durationLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(durationLabel)

        liveIcon.image = Self.livePhotoSymbol
        liveIcon.tintColor = .white
        liveIcon.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(liveIcon)

        cloudIcon.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(cloudIcon)

        checkIcon.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(checkIcon)

        NSLayoutConstraint.activate([
            durationLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -5),
            durationLabel.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -5),

            liveIcon.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -5),
            liveIcon.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 5),

            cloudIcon.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 5),
            cloudIcon.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -5),

            checkIcon.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -5),
            checkIcon.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -5)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func cancelPendingLoad() {
        loadTask?.cancel()
        loadTask = nil
        loadingTargetPixel = 0
        if phRequestId != PHInvalidImageRequestID {
            PHImageManager.default().cancelImageRequest(phRequestId)
            phRequestId = PHInvalidImageRequestID
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        cancelPendingLoad()
        assetId = ""
        loadedMaxPixel = 0
        imageView.image = nil
        if lastCloudState == .uploading {
            cloudIcon.removeAllSymbolEffects()
            lastCloudState = nil
        }
        contentView.alpha = 1
    }

    /** Hides the tile contents while the full-screen viewer has lifted this photo out, leaving a clean page-background cutout. */
    func setLifted(_ lifted: Bool) {
        contentView.alpha = lifted ? 0 : 1
    }

    var currentImage: UIImage? { imageView.image }
    var needsAsyncLoad: Bool { imageView.image == nil && loadTask == nil && phRequestId == PHInvalidImageRequestID }

    func configure(
        asset: Asset,
        compact: Bool,
        highRes: Bool,
        showCloudBadges: Bool,
        selecting: Bool,
        selected: Bool,
        lifted: Bool = false,
        deferAsyncLoad: Bool = false
    ) {
        let targetMaxPixel = highRes ? 1024 : 256
        let sameAsset = (assetId == asset.id)
        let alreadySatisfied = sameAsset && (loadedMaxPixel >= targetMaxPixel || loadingTargetPixel >= targetMaxPixel)

        if !alreadySatisfied {
            cancelPendingLoad()
            assetId = asset.id

            if asset.isLocal {
                let px = highRes ? 1024 : 512
                let cacheKey = "\(asset.id)#\(px)"
                if let cached = Self.localCache.object(forKey: cacheKey as NSString) {
                    imageView.image = cached
                    loadedMaxPixel = targetMaxPixel
                } else {
                    if !sameAsset {
                        let fallbackKey = "\(asset.id)#512" as NSString
                        imageView.image = Self.localCache.object(forKey: fallbackKey)
                        loadedMaxPixel = imageView.image != nil ? 256 : 0
                    }
                    if !deferAsyncLoad {
                        startLocalLoad(id: asset.id, px: px, targetMaxPixel: targetMaxPixel, cacheKey: cacheKey)
                    }
                }
            } else if let url = Api.thumbURL(asset.id) {
                if let cg = ImageStore.shared.cached(url, maxPixel: targetMaxPixel) {
                    imageView.image = UIImage(cgImage: cg)
                    loadedMaxPixel = targetMaxPixel
                } else {
                    // Instant 256px fallback when zooming 3 -> 1 col so there is ZERO blank frame while 1024px decodes!
                    if highRes, let cgLow = ImageStore.shared.cached(url, maxPixel: 256) {
                        imageView.image = UIImage(cgImage: cgLow)
                        loadedMaxPixel = 256
                    } else if !sameAsset {
                        imageView.image = nil
                        loadedMaxPixel = 0
                    }
                    if !deferAsyncLoad {
                        startRemoteLoad(asset: asset, url: url, targetMaxPixel: targetMaxPixel)
                    }
                }
            }
        }

        updateOverlays(
            asset: asset,
            compact: compact,
            showCloudBadges: showCloudBadges,
            selecting: selecting,
            selected: selected,
            lifted: lifted
        )
    }

    func updateOverlays(
        asset: Asset,
        compact: Bool,
        showCloudBadges: Bool,
        selecting: Bool,
        selected: Bool,
        lifted: Bool = false
    ) {
        // Video duration & live photo icon (hidden at dense 9/13-col zoom or during selection checkmark)
        let showDuration = !compact && !selecting && asset.isVideo
        durationLabel.isHidden = !showDuration
        if showDuration { durationLabel.text = fmtDuration(asset.durationMs) }

        liveIcon.isHidden = compact || asset.motion != true

        // Cloud sync badge
        if showCloudBadges && !compact {
            let state = Backup.shared.cloud(asset)
            cloudIcon.isHidden = false
            if lastCloudState != state {
                let wasUploading = (lastCloudState == .uploading)
                lastCloudState = state
                cloudIcon.image = UIImage(systemName: state.symbol, withConfiguration: Self.cloudConfig)
                cloudIcon.tintColor = UIColor.white.withAlphaComponent(state == .synced || state == .remote ? 0.85 : 1.0)
                if wasUploading { cloudIcon.removeAllSymbolEffects() }
                if state == .uploading {
                    cloudIcon.addSymbolEffect(.pulse.byLayer, options: .repeating)
                }
            }
        } else {
            cloudIcon.isHidden = true
        }

        // Selection state
        if selecting {
            selectionTint.isHidden = !selected
            checkIcon.isHidden = false
            if selected {
                checkIcon.image = Self.checkOnSymbol
            } else {
                checkIcon.image = Self.checkOffSymbol
                checkIcon.tintColor = .white
            }
        } else {
            selectionTint.isHidden = true
            checkIcon.isHidden = true
        }

        accessibilityLabel = asset.name
        accessibilityTraits = selected ? [.image, .selected] : [.image]
        contentView.alpha = lifted ? 0 : 1
    }

    private func startLocalLoad(id: String, px: Int, targetMaxPixel: Int, cacheKey: String) {
        loadingTargetPixel = targetMaxPixel
        if let ph = Self.phAssetCache.object(forKey: id as NSString) {
            requestPHImage(ph: ph, id: id, px: px, targetMaxPixel: targetMaxPixel, cacheKey: cacheKey)
        } else {
            loadTask = Task.detached(priority: .userInitiated) { [weak self] in
                guard let ph = LocalImage.asset(id) else { return }
                if Task.isCancelled { return }
                await MainActor.run { [weak self] in
                    Self.phAssetCache.setObject(ph, forKey: id as NSString)
                    guard let self, self.assetId == id else { return }
                    self.loadTask = nil
                    self.requestPHImage(ph: ph, id: id, px: px, targetMaxPixel: targetMaxPixel, cacheKey: cacheKey)
                }
            }
        }
    }

    private func requestPHImage(ph: PHAsset, id: String, px: Int, targetMaxPixel: Int, cacheKey: String) {
        let opts = PHImageRequestOptions()
        opts.deliveryMode = .highQualityFormat
        opts.resizeMode = .fast
        opts.isNetworkAccessAllowed = true
        phRequestId = PHImageManager.default().requestImage(
            for: ph,
            targetSize: CGSize(width: px, height: px),
            contentMode: .aspectFill,
            options: opts
        ) { [weak self] img, _ in
            guard let img else { return }
            Task { @MainActor [weak self] in
                Self.localCache.setObject(img, forKey: cacheKey as NSString)
                guard let self, self.assetId == id else { return }
                self.imageView.image = img
                self.loadedMaxPixel = targetMaxPixel
                self.loadingTargetPixel = 0
                self.phRequestId = PHInvalidImageRequestID
            }
        }
    }

    private func startRemoteLoad(asset: Asset, url: URL, targetMaxPixel: Int) {
        loadingTargetPixel = targetMaxPixel
        let id = asset.id
        let primaryReq = Api.request(url)
        let fallbackURL: URL? = (asset.thumbReady || asset.isVideo) ? nil : Api.originalURL(id)
        let fallbackReq = fallbackURL.map { Api.request($0) }

        loadTask = Task(priority: .userInitiated) { [weak self] in
            for attempt in 0..<4 {
                if attempt > 0 { try? await Task.sleep(for: .seconds(3 * attempt)) }
                if Task.isCancelled { return }
                if let cg = await ImageStore.shared.image(url, maxPixel: targetMaxPixel, request: primaryReq) {
                    if Task.isCancelled { return }
                    let uiImg = UIImage(cgImage: cg)
                    await MainActor.run { [weak self] in
                        guard let self, self.assetId == id else { return }
                        self.imageView.image = uiImg
                        self.loadedMaxPixel = targetMaxPixel
                        self.loadingTargetPixel = 0
                        self.loadTask = nil
                    }
                    return
                }
                if let fallbackURL, let cg = await ImageStore.shared.image(fallbackURL, maxPixel: targetMaxPixel, request: fallbackReq) {
                    if Task.isCancelled { return }
                    let uiImg = UIImage(cgImage: cg)
                    await MainActor.run { [weak self] in
                        guard let self, self.assetId == id else { return }
                        self.imageView.image = uiImg
                        self.loadedMaxPixel = targetMaxPixel
                        self.loadingTargetPixel = 0
                        self.loadTask = nil
                    }
                    return
                }
            }
            await MainActor.run { [weak self] in
                guard let self, self.assetId == id else { return }
                self.loadingTargetPixel = 0
                self.loadTask = nil
            }
        }
    }
}

/** Lightweight aspect-ratio preview for native long-press context menus. */
private final class PhotoContextPreviewController: UIViewController {
    private let asset: Asset
    private let imageView = UIImageView()

    init(asset: Asset) {
        self.asset = asset
        super.init(nibName: nil, bundle: nil)
        let w = CGFloat(asset.width ?? 1)
        let h = CGFloat(max(asset.height ?? 1, 1))
        let ratio = min(max(h / max(w, 1), 0.5), 1.8)
        preferredContentSize = CGSize(width: 320, height: (320 * ratio).rounded())
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .tertiarySystemFill
        imageView.contentMode = .scaleAspectFit
        imageView.frame = view.bounds
        imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(imageView)

        if let url = Api.thumbURL(asset.id) {
            if let cg = ImageStore.shared.cached(url, maxPixel: 1024) ?? ImageStore.shared.cached(url, maxPixel: 256) {
                imageView.image = UIImage(cgImage: cg)
            }
            Task { @MainActor [weak self] in
                if let cg = await ImageStore.shared.image(url, maxPixel: 1024) {
                    self?.imageView.image = UIImage(cgImage: cg)
                }
            }
        }
    }
}

/**
 * Dual-layer UICollectionView engine implementing Apple Photos' fluid continuous multi-step pinch zoom:
 * - Two UICollectionViews (`primaryCV`, `secondaryCV`) with exact focal-photo scale & viewport alignment.
 * - Edge-clamped horizontal target + "bottom layer always has scale >= 1.0 at alpha = 1.0" invariant
 *   guarantees ZERO side black bars, ZERO dark dip, and ZERO upward scroll jump on every column!
 * - Continuous multi-step handoff across 1 ↔ 3 ↔ 5 ↔ 9 ↔ 13 without lifting fingers.
 */
final class ZoomablePhotoGridController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate, UIGestureRecognizerDelegate {
    private var primaryLayout = PhotoGridLayout()
    private var secondaryLayout = PhotoGridLayout()
    private var primaryCV: UICollectionView!
    private var secondaryCV: UICollectionView!
    private let stageView = UIView()
    private let selectionHaptic = UISelectionFeedbackGenerator()
    private var refreshControl: UIRefreshControl?

    // Data & configuration
    private var shown: [Asset] = []
    private var shownIds: [String] = []
    private var oldestFirst: Bool = false
    private var currentCols: Int = 3
    private var selection: Set<String>? = nil
    private var showCloudBadges: Bool = false
    private var currentViewScale: CGFloat = 1.0
    private var swiftUISafeArea: EdgeInsets = EdgeInsets()

    // Callbacks
    var onColumnsChanged: ((Int) -> Void)?
    var onSelectionChanged: ((Set<String>?) -> Void)?
    var onNearEnd: (() -> Void)?
    var onRange: ((String) -> Void)?
    var onRefresh: (() async -> Void)?
    var onRemove: ((Asset) -> Void)?
    var onAddAlbum: ((Asset) -> Void)?
    var onRequestDelete: ((Asset) -> Void)?
    var onClearPosition: (() -> Void)?

    // Scroll & pagination bookkeeping
    private var hasScrolledToInitialBottom = false
    private var userHasScrolled = false
    private var lastNearEndCount = -1
    private var lastLayoutSize: CGSize = .zero
    private var rangeTask: Task<Void, Never>?
    private var lastEmittedRange: String = ""
    private var pendingJumpId: String?
    private var liftedAssetId: String?
    private var isFastScrolling = false
    private var fastScrollResumeTask: Task<Void, Never>?
    private var lastScrollOffsetY: CGFloat = 0
    private var lastScrollTimestamp: CFTimeInterval = 0

    // Active dual-layer pinch state
    private var isPinching = false
    private var isSettling = false
    private var settleCompletion: (() -> Void)?
    private var focalIndex: Int = 0
    private var primaryFocalViewport: CGPoint = .zero
    private var secondaryFocalViewport: CGPoint = .zero
    private var fromCols: Int = 3
    private var secondaryCols: Int? = nil
    private var stepStartScale: CGFloat = 1.0
    private var lastProgress: CGFloat = 0
    private var lastTargetRatio: CGFloat = 1
    private let pinchSensitivity: CGFloat = 1.15

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        view.clipsToBounds = true

        stageView.frame = view.bounds
        stageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        stageView.backgroundColor = .clear
        stageView.clipsToBounds = true
        view.addSubview(stageView)

        primaryCV = makeCollectionView(layout: primaryLayout)
        secondaryCV = makeCollectionView(layout: secondaryLayout)
        secondaryCV.isHidden = true
        secondaryCV.isUserInteractionEnabled = false
        secondaryCV.isScrollEnabled = false

        stageView.addSubview(primaryCV)
        stageView.addSubview(secondaryCV)

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        pinch.delegate = self
        stageView.addGestureRecognizer(pinch)

        setContentScrollView(primaryCV, for: .all)
    }

    private func makeCollectionView(layout: PhotoGridLayout) -> UICollectionView {
        let cv = UICollectionView(frame: stageView.bounds, collectionViewLayout: layout)
        cv.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        cv.backgroundColor = .clear
        cv.alwaysBounceVertical = true
        cv.showsVerticalScrollIndicator = true
        cv.contentInsetAdjustmentBehavior = .automatic
        cv.dataSource = self
        cv.delegate = self
        cv.register(PhotoThumbCell.self, forCellWithReuseIdentifier: PhotoThumbCell.reuseId)
        cv.register(PhotoSectionPillView.self, forSupplementaryViewOfKind: PhotoGridLayout.pillKind, withReuseIdentifier: PhotoSectionPillView.reuseId)
        if #available(iOS 26.0, *) {
            cv.topEdgeEffect.style = .soft
        }
        return cv
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        applyContentInsets()
        // A title that arrives late (an album's name) grows the bar; the offset would stay put and read as scrolled,
        // collapsing the large title. Until the user scrolls, stay at the very top so it shows expanded.
        if !oldestFirst && !userHasScrolled && primaryCV != nil {
            primaryCV.contentOffset.y = -(view.safeAreaInsets.top + primaryCV.contentInset.top)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let size = view.bounds.size
        guard size.width > 0, size.height > 0 else { return }

        applyContentInsets()

        let widthChanged = abs(size.width - lastLayoutSize.width) > 0.5
        lastLayoutSize = size

        if widthChanged && !isPinching && !isSettling {
            let anchor = captureTopVisibleAnchor()
            primaryLayout.configure(items: shown, cols: currentCols, width: size.width)
            primaryCV.reloadData()
            primaryCV.layoutIfNeeded()
            if oldestFirst && !userHasScrolled && !shown.isEmpty {
                scrollToBottom(animated: false)
                hasScrolledToInitialBottom = true
            } else if let anchor {
                restoreAnchor(anchor)
            }
            scheduleRangeUpdate()
        } else if oldestFirst && !hasScrolledToInitialBottom && !shown.isEmpty {
            primaryCV.layoutIfNeeded()
            scrollToBottom(animated: false)
            hasScrolledToInitialBottom = true
            scheduleRangeUpdate()
        }

        if let target = pendingJumpId {
            pendingJumpId = nil
            performJump(to: target)
        }
    }

    func applyUpdate(
        shown newShown: [Asset],
        oldestFirst: Bool,
        columns: Int,
        selection: Set<String>?,
        position: String?,
        showCloudBadges: Bool,
        viewScale: CGFloat,
        safeArea: EdgeInsets
    ) {
        self.oldestFirst = oldestFirst
        self.swiftUISafeArea = safeArea
        let selectionChanged = (self.selection != selection)
        let badgesChanged = (self.showCloudBadges != showCloudBadges)
        self.selection = selection
        self.showCloudBadges = showCloudBadges

        // Refresh control attachment
        if onRefresh != nil && refreshControl == nil {
            let rc = UIRefreshControl()
            rc.addTarget(self, action: #selector(handleRefresh(_:)), for: .valueChanged)
            refreshControl = rc
            primaryCV.refreshControl = rc
        } else if onRefresh == nil && refreshControl != nil {
            primaryCV.refreshControl = nil
            refreshControl = nil
        }

        // External 年/月 ↔ 全部 zoom scale
        if abs(viewScale - currentViewScale) > 0.001 {
            currentViewScale = viewScale
            UIView.animate(withDuration: 0.34, delay: 0, usingSpringWithDamping: 0.86, initialSpringVelocity: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
                self.stageView.transform = CGAffineTransform(scaleX: viewScale, y: viewScale)
            }
        }

        applyContentInsets()

        let normCols = normalizedColumnStep(columns)
        let colsChangedExternally = !isPinching && !isSettling && (normCols != currentCols)
        if colsChangedExternally {
            currentCols = normCols
        }

        let idsChanged = (newShown.count != shown.count) || zip(newShown, shown).contains { $0.id != $1.id }

        if (idsChanged || colsChangedExternally) && !isPinching && !isSettling {
            let wasEmpty = shown.isEmpty
            let anchor = (oldestFirst && !wasEmpty && userHasScrolled) ? captureTopVisibleAnchor() : nil
            let wasNearBottom = oldestFirst && isNearBottom()

            shown = newShown
            if idsChanged { lastNearEndCount = -1 }

            let w = view.bounds.width
            if w > 0 {
                primaryLayout.configure(items: shown, cols: currentCols, width: w)
                primaryCV.reloadData()
                primaryCV.layoutIfNeeded()

                if oldestFirst && !shown.isEmpty && (wasEmpty || !hasScrolledToInitialBottom || (wasNearBottom && !userHasScrolled)) {
                    scrollToBottom(animated: false)
                    hasScrolledToInitialBottom = true
                } else if let anchor {
                    restoreAnchor(anchor)
                }
            }
            scheduleRangeUpdate()
        } else {
            // Same IDs & same layout: update overlays only (never cancel/restart in-flight image loads!).
            shown = newShown
            if selectionChanged || badgesChanged {
                updateVisibleCells(on: primaryCV, cols: currentCols)
            }
        }

        if position == Home.newest {
            // Tab re-tap: glide down to the newest photo, as Photos does, and stay pinned there as new ones load.
            scrollToBottom(animated: true)
            userHasScrolled = false
            hasScrolledToInitialBottom = true
            DispatchQueue.main.async { [weak self] in self?.onClearPosition?() }
        } else if let target = position {
            if view.bounds.height > 0 && !shown.isEmpty {
                performJump(to: target)
            } else {
                pendingJumpId = target
            }
        }
    }

    func setLiftedAsset(_ id: String?) {
        guard id != liftedAssetId else { return }
        liftedAssetId = id
        for ip in primaryCV.indexPathsForVisibleItems {
            guard ip.item < shown.count, let cell = primaryCV.cellForItem(at: ip) as? PhotoThumbCell else { continue }
            cell.setLifted(shown[ip.item].id == id)
        }
    }

    private func windowRect(forItemAt index: Int) -> CGRect {
        let f = primaryLayout.frameForItem(at: index)
        if primaryCV.window != nil {
            return primaryCV.convert(f, to: nil)
        }
        return CGRect(
            x: f.minX - primaryCV.contentOffset.x,
            y: f.minY - primaryCV.contentOffset.y,
            width: f.width,
            height: f.height
        )
    }

    /**
     * Synchronously scrolls the grid if `id` is off-screen, moves the black/white cutout hole to `id`,
     * and returns its exact window frame + decoded thumbnail for 120Hz UIKit hero fly-back.
     */
    func syncLiftedAsset(_ id: String) -> (CGRect, UIImage?)? {
        setLiftedAsset(id)
        guard view.bounds.height > 0, let idx = shown.firstIndex(where: { $0.id == id }) else { return nil }

        let f = primaryLayout.frameForItem(at: idx)
        let insets = primaryCV.adjustedContentInset
        let visTop = primaryCV.contentOffset.y + insets.top
        let visBottom = primaryCV.contentOffset.y + primaryCV.bounds.height - insets.bottom
        if f.minY < visTop || f.maxY > visBottom {
            let minY = -insets.top
            let maxY = max(minY, primaryLayout.collectionViewContentSize.height - primaryCV.bounds.height + insets.bottom)
            let centeredY = min(max(f.midY - primaryCV.bounds.height / 2, minY), maxY)
            primaryCV.contentOffset = CGPoint(x: 0, y: centeredY)
            primaryCV.layoutIfNeeded()
            userHasScrolled = true
            hasScrolledToInitialBottom = true
            scheduleRangeUpdate()
        }

        let rect = windowRect(forItemAt: idx)
        let cellImg = (primaryCV.cellForItem(at: IndexPath(item: idx, section: 0)) as? PhotoThumbCell)?.currentImage
        return (rect, cellImg)
    }

    private func applyContentInsets() {
        guard primaryCV != nil else { return }
        let sys = view.safeAreaInsets
        let wantTop = max(sys.top, swiftUISafeArea.top)
        let wantBottom = max(sys.bottom, swiftUISafeArea.bottom)
        let wantLeft = max(sys.left, swiftUISafeArea.leading)
        let wantRight = max(sys.right, swiftUISafeArea.trailing)

        let extra = UIEdgeInsets(
            top: max(0, wantTop - sys.top),
            left: max(0, wantLeft - sys.left),
            bottom: max(0, wantBottom - sys.bottom),
            right: max(0, wantRight - sys.right)
        )

        if primaryCV.contentInset != extra {
            let keepBottom = oldestFirst && !userHasScrolled && !shown.isEmpty
            primaryCV.contentInset = extra
            primaryCV.verticalScrollIndicatorInsets = extra
            if keepBottom && view.bounds.height > 0 {
                scrollToBottom(animated: false)
            }
        }
        if secondaryCV.contentInset != extra {
            secondaryCV.contentInset = extra
            secondaryCV.verticalScrollIndicatorInsets = extra
        }
    }

    private func captureTopVisibleAnchor() -> (id: String, viewportY: CGFloat)? {
        let visible = primaryCV.indexPathsForVisibleItems.sorted { $0.item < $1.item }
        let safeTop = primaryCV.adjustedContentInset.top
        for ip in visible {
            guard ip.item < shown.count else { continue }
            let f = primaryLayout.frameForItem(at: ip.item)
            let vy = f.minY - primaryCV.contentOffset.y
            if vy + f.height >= safeTop {
                return (shown[ip.item].id, vy)
            }
        }
        return nil
    }

    private func restoreAnchor(_ anchor: (id: String, viewportY: CGFloat)) {
        guard let newIdx = shown.firstIndex(where: { $0.id == anchor.id }) else { return }
        let f = primaryLayout.frameForItem(at: newIdx)
        let minY = -primaryCV.adjustedContentInset.top
        let maxY = max(minY, primaryLayout.collectionViewContentSize.height - primaryCV.bounds.height + primaryCV.adjustedContentInset.bottom)
        let targetY = min(max(f.minY - anchor.viewportY, minY), maxY)
        primaryCV.contentOffset = CGPoint(x: 0, y: targetY)
    }

    private func isNearBottom() -> Bool {
        let h = primaryCV.bounds.height
        guard h > 0 else { return true }
        let maxY = max(-primaryCV.adjustedContentInset.top, primaryLayout.collectionViewContentSize.height - h + primaryCV.adjustedContentInset.bottom)
        return abs(primaryCV.contentOffset.y - maxY) < 40
    }

    private func scrollToBottom(animated: Bool) {
        let h = primaryCV.bounds.height
        guard h > 0 else { return }
        let minY = -primaryCV.adjustedContentInset.top
        let maxY = max(minY, primaryLayout.collectionViewContentSize.height - h + primaryCV.adjustedContentInset.bottom)
        primaryCV.setContentOffset(CGPoint(x: 0, y: maxY), animated: animated)
    }

    private func performJump(to id: String) {
        if let idx = shown.firstIndex(where: { $0.id == id }) {
            let f = primaryLayout.frameForItem(at: idx)
            let minY = -primaryCV.adjustedContentInset.top
            let maxY = max(minY, primaryLayout.collectionViewContentSize.height - primaryCV.bounds.height + primaryCV.adjustedContentInset.bottom)
            let y = min(max(f.minY - primaryCV.adjustedContentInset.top, minY), maxY)
            primaryCV.setContentOffset(CGPoint(x: 0, y: y), animated: false)
            userHasScrolled = true
            hasScrolledToInitialBottom = true
            scheduleRangeUpdate()
        }
        DispatchQueue.main.async { [weak self] in
            self?.onClearPosition?()
        }
    }

    @objc private func handleRefresh(_ sender: UIRefreshControl) {
        guard let onRefresh else {
            sender.endRefreshing()
            return
        }
        Task { @MainActor in
            await onRefresh()
            sender.endRefreshing()
        }
    }

    // MARK: - Dual-Layer Continuous Pinch Engine

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        // Allow pinch to engage even if one finger briefly started scrolling primaryCV; `.began` then cancels scrolling cleanly.
        otherGestureRecognizer === primaryCV?.panGestureRecognizer
    }

    private func zoomTransform(scale s: CGFloat, anchor: CGPoint, moveTo target: CGPoint, viewCenter c: CGPoint) -> CGAffineTransform {
        CGAffineTransform(
            a: s, b: 0, c: 0, d: s,
            tx: (target.x - c.x) - s * (anchor.x - c.x),
            ty: (target.y - c.y) - s * (anchor.y - c.y)
        )
    }

    /** Clamps target.x so the bottom layer (whose scale >= 1.0) covers 100% of [0, W] with ZERO black side bars. */
    private func clampedTargetX(rawX: CGFloat, bottomScale: CGFloat, bottomAnchorX: CGFloat, width w: CGFloat) -> CGFloat {
        let minX = w + bottomScale * (bottomAnchorX - w)
        let maxX = bottomScale * bottomAnchorX
        return min(max(rawX, min(minX, maxX)), max(minX, maxX))
    }

    private func prepareSecondaryLayer(targetCols: Int) {
        let w = stageView.bounds.width
        let h = stageView.bounds.height
        secondaryCols = targetCols
        secondaryCV.transform = .identity
        secondaryCV.frame = stageView.bounds
        secondaryLayout.configure(items: shown, cols: targetCols, width: w)
        secondaryCV.reloadData()

        // Synchronously align focalIndex in secondaryCV to primaryFocalViewport.y before first frame renders.
        let frameB = secondaryLayout.frameForItem(at: focalIndex)
        let minY = -secondaryCV.adjustedContentInset.top
        let maxY = max(minY, secondaryLayout.collectionViewContentSize.height - h + secondaryCV.adjustedContentInset.bottom)
        let idealY = frameB.midY - primaryFocalViewport.y
        let clampedY = min(max(idealY, minY), maxY)
        secondaryCV.contentOffset = CGPoint(x: 0, y: clampedY)
        secondaryCV.layoutIfNeeded()

        secondaryFocalViewport = CGPoint(x: frameB.midX, y: frameB.midY - clampedY)
        secondaryCV.isHidden = false
    }

    private func promoteSecondaryToPrimary(newCols: Int) {
        // Detach refresh control from old primary and attach to new primary.
        let rc = refreshControl
        primaryCV.refreshControl = nil

        swap(&primaryCV, &secondaryCV)
        swap(&primaryLayout, &secondaryLayout)

        primaryCV.transform = .identity
        primaryCV.alpha = 1.0
        primaryCV.isHidden = false
        primaryCV.isUserInteractionEnabled = true
        primaryCV.refreshControl = rc

        secondaryCV.transform = .identity
        secondaryCV.alpha = 0
        secondaryCV.isHidden = true
        secondaryCV.isUserInteractionEnabled = false
        secondaryCV.isScrollEnabled = false

        stageView.bringSubviewToFront(primaryCV)
        setContentScrollView(primaryCV, for: .all)

        currentCols = newCols
        fromCols = newCols
        secondaryCols = nil
        selectionHaptic.selectionChanged()
        onColumnsChanged?(newCols)
        scheduleRangeUpdate()
    }

    private func finishSettleImmediatelyIfNeeded() {
        guard isSettling else { return }
        primaryCV.layer.removeAllAnimations()
        secondaryCV.layer.removeAllAnimations()
        let finish = settleCompletion
        settleCompletion = nil
        isSettling = false
        finish?()
    }

    @objc private func handlePinch(_ gr: UIPinchGestureRecognizer) {
        guard !shown.isEmpty, stageView.bounds.width > 0, stageView.bounds.height > 0 else { return }

        switch gr.state {
        case .began:
            finishSettleImmediatelyIfNeeded()
            isPinching = true
            userHasScrolled = true
            hasScrolledToInitialBottom = true
            primaryCV.isScrollEnabled = false
            primaryCV.setContentOffset(primaryCV.contentOffset, animated: false)
            selectionHaptic.prepare()

            let touchInStage = gr.location(in: stageView)
            let touchInPrimary = primaryCV.convert(touchInStage, from: stageView)

            if let hit = primaryCV.indexPathForItem(at: touchInPrimary), hit.item < shown.count {
                focalIndex = hit.item
            } else if let nearest = primaryCV.indexPathsForVisibleItems.min(by: { a, b in
                let fa = primaryLayout.frameForItem(at: a.item)
                let fb = primaryLayout.frameForItem(at: b.item)
                let da = hypot(fa.midX - touchInPrimary.x, fa.midY - touchInPrimary.y)
                let db = hypot(fb.midX - touchInPrimary.x, fb.midY - touchInPrimary.y)
                return da < db
            }), nearest.item < shown.count {
                focalIndex = nearest.item
            } else {
                focalIndex = max(0, min(shown.count - 1, oldestFirst ? shown.count - 1 : 0))
            }

            let frameA = primaryLayout.frameForItem(at: focalIndex)
            primaryFocalViewport = CGPoint(
                x: frameA.midX - primaryCV.contentOffset.x,
                y: frameA.midY - primaryCV.contentOffset.y
            )
            fromCols = currentCols
            secondaryCols = nil
            stepStartScale = max(gr.scale, 0.01)
            lastProgress = 0
            lastTargetRatio = 1

        case .changed:
            guard isPinching else { return }
            let w = stageView.bounds.width
            let h = stageView.bounds.height
            let viewCenter = CGPoint(x: w / 2, y: h / 2)

            // Loop supports crossing multiple steps in a single continuous gesture (e.g. 13 -> 9 -> 5 -> 3 -> 1).
            var safety = 0
            while safety < 4 {
                safety += 1
                let relScale = max(gr.scale, 0.01) / max(stepStartScale, 0.01)
                let effectiveRel = pow(relScale, pinchSensitivity)
                let curIdx = columnSteps.firstIndex(of: fromCols) ?? 1

                let desiredCols: Int?
                if effectiveRel > 1.002 {
                    desiredCols = curIdx > 0 ? columnSteps[curIdx - 1] : nil
                } else if effectiveRel < 0.998 {
                    desiredCols = curIdx < columnSteps.count - 1 ? columnSteps[curIdx + 1] : nil
                } else {
                    desiredCols = secondaryCols
                }

                guard let toCols = desiredCols else {
                    // Boundary rubber-band at 1 col (max zoom-in) or 13 cols (max zoom-out).
                    secondaryCV.isHidden = true
                    secondaryCV.transform = .identity
                    secondaryCols = nil
                    lastProgress = 0
                    let rb: CGFloat
                    if effectiveRel > 1 {
                        rb = 1 + 0.14 * tanh((effectiveRel - 1) * 1.4)
                    } else {
                        rb = 1 - 0.08 * tanh((1 - effectiveRel) * 2.0)
                    }
                    let txX = rb >= 1 ? clampedTargetX(rawX: primaryFocalViewport.x, bottomScale: rb, bottomAnchorX: primaryFocalViewport.x, width: w) : primaryFocalViewport.x
                    primaryCV.alpha = 1.0
                    primaryCV.transform = zoomTransform(
                        scale: rb,
                        anchor: primaryFocalViewport,
                        moveTo: CGPoint(x: txX, y: primaryFocalViewport.y),
                        viewCenter: viewCenter
                    )
                    break
                }

                if secondaryCols != toCols {
                    prepareSecondaryLayer(targetCols: toCols)
                }

                let frameA = primaryLayout.frameForItem(at: focalIndex)
                let frameB = secondaryLayout.frameForItem(at: focalIndex)
                let targetRatio = frameB.width / max(frameA.width, 1)
                let logRatio = log(targetRatio)
                guard abs(logRatio) > 0.0001 else { break }

                let rawP = log(effectiveRel) / logRatio
                let p = min(max(rawP, 0), 1)
                lastProgress = p
                lastTargetRatio = targetRatio

                if rawP >= 0.999 {
                    // Seamless handoff to target step; keep pinching without lifting fingers!
                    let consumedScale = pow(targetRatio, 1.0 / pinchSensitivity)
                    stepStartScale *= consumedScale
                    primaryFocalViewport = secondaryFocalViewport
                    promoteSecondaryToPrimary(newCols: toCols)
                    continue
                }

                let scaleA = pow(targetRatio, p)
                let scaleB = scaleA / targetRatio
                let easeP = p * p * (3 - 2 * p)

                let rawTargetX = primaryFocalViewport.x + (secondaryFocalViewport.x - primaryFocalViewport.x) * p
                let targetY = primaryFocalViewport.y + (secondaryFocalViewport.y - primaryFocalViewport.y) * p
                let zoomingIn = targetRatio > 1

                let targetX: CGFloat
                if zoomingIn {
                    // Layer A (scaleA >= 1.0) on bottom at alpha = 1.0; Layer B fades in on top.
                    targetX = clampedTargetX(rawX: rawTargetX, bottomScale: scaleA, bottomAnchorX: primaryFocalViewport.x, width: w)
                    stageView.bringSubviewToFront(secondaryCV)
                    primaryCV.alpha = 1.0
                    secondaryCV.alpha = easeP
                } else {
                    // Layer B (scaleB >= 1.0) on bottom at alpha = 1.0; Layer A fades out on top.
                    targetX = clampedTargetX(rawX: rawTargetX, bottomScale: scaleB, bottomAnchorX: secondaryFocalViewport.x, width: w)
                    stageView.bringSubviewToFront(primaryCV)
                    secondaryCV.alpha = 1.0
                    primaryCV.alpha = 1.0 - easeP
                }

                let targetPt = CGPoint(x: targetX, y: targetY)
                primaryCV.transform = zoomTransform(scale: scaleA, anchor: primaryFocalViewport, moveTo: targetPt, viewCenter: viewCenter)
                secondaryCV.transform = zoomTransform(scale: scaleB, anchor: secondaryFocalViewport, moveTo: targetPt, viewCenter: viewCenter)
                break
            }

        case .ended, .cancelled, .failed:
            guard isPinching else { return }
            isPinching = false

            let w = stageView.bounds.width
            let h = stageView.bounds.height
            let viewCenter = CGPoint(x: w / 2, y: h / 2)

            guard let toCols = secondaryCols, !secondaryCV.isHidden else {
                // Spring back from boundary rubber-band.
                isSettling = true
                let done = { [weak self] in
                    guard let self else { return }
                    self.primaryCV.transform = .identity
                    self.primaryCV.alpha = 1.0
                    self.primaryCV.isScrollEnabled = true
                }
                settleCompletion = done
                UIView.animate(withDuration: 0.30, delay: 0, usingSpringWithDamping: 0.86, initialSpringVelocity: 0.3, options: [.allowUserInteraction, .beginFromCurrentState]) {
                    self.primaryCV.transform = .identity
                    self.primaryCV.alpha = 1.0
                } completion: { [weak self] _ in
                    guard let self, self.isSettling else { return }
                    self.isSettling = false
                    let cb = self.settleCompletion
                    self.settleCompletion = nil
                    cb?()
                }
                return
            }

            let zoomingIn = toCols < fromCols
            let vel = gr.velocity
            let shouldCommit = (gr.state == .ended) && (
                lastProgress > 0.35 ||
                (lastProgress > 0.08 && (zoomingIn ? vel > 0.6 : vel < -0.6))
            )

            let targetRatio = lastTargetRatio
            isSettling = true

            if shouldCommit {
                let done = { [weak self] in
                    guard let self else { return }
                    self.promoteSecondaryToPrimary(newCols: toCols)
                    self.primaryCV.isScrollEnabled = true
                }
                settleCompletion = done
                let endA = zoomTransform(scale: targetRatio, anchor: primaryFocalViewport, moveTo: secondaryFocalViewport, viewCenter: viewCenter)
                UIView.animate(withDuration: 0.34, delay: 0, usingSpringWithDamping: 0.88, initialSpringVelocity: 0.4, options: [.allowUserInteraction, .beginFromCurrentState]) {
                    self.primaryCV.transform = endA
                    self.secondaryCV.transform = .identity
                    self.secondaryCV.alpha = 1.0
                    if !zoomingIn {
                        self.primaryCV.alpha = 0.0
                    }
                } completion: { [weak self] _ in
                    guard let self, self.isSettling else { return }
                    self.isSettling = false
                    let cb = self.settleCompletion
                    self.settleCompletion = nil
                    cb?()
                }
            } else {
                let done = { [weak self] in
                    guard let self else { return }
                    self.primaryCV.transform = .identity
                    self.primaryCV.alpha = 1.0
                    self.primaryCV.isScrollEnabled = true
                    self.secondaryCV.transform = .identity
                    self.secondaryCV.alpha = 0
                    self.secondaryCV.isHidden = true
                    self.secondaryCols = nil
                }
                settleCompletion = done
                let endB = zoomTransform(scale: 1 / max(targetRatio, 0.01), anchor: secondaryFocalViewport, moveTo: primaryFocalViewport, viewCenter: viewCenter)
                UIView.animate(withDuration: 0.32, delay: 0, usingSpringWithDamping: 0.88, initialSpringVelocity: 0.3, options: [.allowUserInteraction, .beginFromCurrentState]) {
                    self.primaryCV.transform = .identity
                    self.primaryCV.alpha = 1.0
                    self.secondaryCV.transform = endB
                    if zoomingIn {
                        self.secondaryCV.alpha = 0.0
                    }
                } completion: { [weak self] _ in
                    guard let self, self.isSettling else { return }
                    self.isSettling = false
                    let cb = self.settleCompletion
                    self.settleCompletion = nil
                    cb?()
                }
            }

        default:
            break
        }
    }

    // MARK: - UICollectionViewDataSource & Delegate

    func numberOfSections(in collectionView: UICollectionView) -> Int { 1 }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        shown.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: PhotoThumbCell.reuseId, for: indexPath) as! PhotoThumbCell
        let layout = (collectionView === primaryCV) ? primaryLayout : secondaryLayout
        let cols = layout.cols
        let a = shown[indexPath.item]
        cell.configure(
            asset: a,
            compact: cols >= 9,
            highRes: cols == 1,
            showCloudBadges: showCloudBadges,
            selecting: selection != nil,
            selected: selection?.contains(a.id) == true,
            lifted: collectionView === primaryCV && a.id == liftedAssetId,
            deferAsyncLoad: collectionView === primaryCV && isFastScrolling
        )
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        (cell as? PhotoThumbCell)?.cancelPendingLoad()
    }

    func collectionView(_ collectionView: UICollectionView, viewForSupplementaryElementOfKind kind: String, at indexPath: IndexPath) -> UICollectionReusableView {
        let view = collectionView.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: PhotoSectionPillView.reuseId, for: indexPath) as! PhotoSectionPillView
        let layout = (collectionView === primaryCV) ? primaryLayout : secondaryLayout
        if indexPath.item < layout.pills.count {
            let p = layout.pills[indexPath.item]
            view.configure(year: p.yearText, month: p.monthText)
        }
        return view
    }

    private func updateVisibleCells(on cv: UICollectionView, cols: Int) {
        for ip in cv.indexPathsForVisibleItems {
            guard ip.item < shown.count, let cell = cv.cellForItem(at: ip) as? PhotoThumbCell else { continue }
            let a = shown[ip.item]
            cell.updateOverlays(
                asset: a,
                compact: cols >= 9,
                showCloudBadges: showCloudBadges,
                selecting: selection != nil,
                selected: selection?.contains(a.id) == true,
                lifted: cv === primaryCV && a.id == liftedAssetId
            )
        }
    }

    private func resumeLoadingVisibleCells() {
        let cols = primaryLayout.cols
        for ip in primaryCV.indexPathsForVisibleItems {
            guard ip.item < shown.count, let cell = primaryCV.cellForItem(at: ip) as? PhotoThumbCell, cell.needsAsyncLoad else { continue }
            let a = shown[ip.item]
            cell.configure(
                asset: a,
                compact: cols >= 9,
                highRes: cols == 1,
                showCloudBadges: showCloudBadges,
                selecting: selection != nil,
                selected: selection?.contains(a.id) == true,
                lifted: a.id == liftedAssetId,
                deferAsyncLoad: false
            )
        }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard collectionView === primaryCV, !isPinching, indexPath.item < shown.count else { return }
        let a = shown[indexPath.item]
        if var sel = selection {
            guard !a.isLocal else { return }
            if sel.contains(a.id) { sel.remove(a.id) } else { sel.insert(a.id) }
            if !Marks.shared.canWrite(a) { Marks.shared.readOnly.insert(a.id) }
            selection = sel
            onSelectionChanged?(sel)
            if let cell = collectionView.cellForItem(at: indexPath) as? PhotoThumbCell {
                cell.configure(
                    asset: a,
                    compact: currentCols >= 9,
                    highRes: currentCols == 1,
                    showCloudBadges: showCloudBadges,
                    selecting: true,
                    selected: sel.contains(a.id)
                )
            }
        } else {
            let rect = windowRect(forItemAt: indexPath.item)
            let cellImg = (collectionView.cellForItem(at: indexPath) as? PhotoThumbCell)?.currentImage
            HeroFlightCoordinator.shared.present(
                from: self,
                list: shown,
                index: indexPath.item,
                sourceRect: rect,
                heroImage: cellImg,
                onRemove: onRemove
            )
        }
    }

    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint) -> UIContextMenuConfiguration? {
        guard collectionView === primaryCV, !isPinching, let ip = indexPaths.first, ip.item < shown.count else { return nil }
        let a = shown[ip.item]
        guard !a.isLocal else { return nil }

        return UIContextMenuConfiguration(
            identifier: ip as NSIndexPath,
            previewProvider: { PhotoContextPreviewController(asset: a) },
            actionProvider: { [weak self] _ in
                var actions: [UIMenuElement] = []
                actions.append(UIAction(title: "分享", image: UIImage(systemName: "square.and.arrow.up")) { _ in
                    Task { @MainActor in
                        await attempt {
                            if let u = Api.originalURL(a.id) {
                                presentShare([try await Api.download(u, name: a.name)])
                            }
                        }
                    }
                })
                let fav = Marks.shared.favs.contains(a.id)
                actions.append(UIAction(
                    title: fav ? "取消我的最愛" : "加入我的最愛",
                    image: UIImage(systemName: fav ? "heart.slash" : "heart")
                ) { _ in
                    Task { @MainActor in await Marks.shared.toggleFav(a.id) }
                })
                actions.append(UIAction(title: "加入相簿", image: UIImage(systemName: "rectangle.stack.badge.plus")) { [weak self] _ in
                    self?.onAddAlbum?(a)
                })
                if Marks.shared.canWrite(a) {
                    let del = UIAction(title: "刪除", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                        self?.onRequestDelete?(a)
                    }
                    actions.append(UIMenu(title: "", options: .displayInline, children: [del]))
                }
                return UIMenu(title: "", children: actions)
            }
        )
    }

    // MARK: - Scroll Tracking (Pagination & Visible Date Range)

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        guard scrollView === primaryCV else { return }
        userHasScrolled = true
        hasScrolledToInitialBottom = true
        lastScrollOffsetY = scrollView.contentOffset.y
        lastScrollTimestamp = CACurrentMediaTime()
        if isFastScrolling {
            endFastScrolling()
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === primaryCV, !isPinching else { return }
        let y = scrollView.contentOffset.y
        let now = CACurrentMediaTime()

        // Only velocity-gate during real user drags/flings; programmatic jumps (scrollToBottom / pagination / restoreAnchor)
        // must NEVER trigger fast-scroll deferral.
        if scrollView.isDragging || scrollView.isDecelerating {
            let dt = now - lastScrollTimestamp
            if dt > 0.012 {
                let velocity = abs(y - lastScrollOffsetY) / CGFloat(dt)
                lastScrollOffsetY = y
                lastScrollTimestamp = now
                let fastThreshold: CGFloat = scrollView.isDecelerating ? 1600 : 2600
                if velocity > fastThreshold {
                    isFastScrolling = true
                    scheduleFastScrollResume()
                } else if isFastScrolling && velocity < 850 {
                    endFastScrolling()
                }
            }
        } else {
            lastScrollOffsetY = y
            lastScrollTimestamp = now
            if isFastScrolling {
                endFastScrolling()
            }
        }
        scheduleRangeUpdate()
        checkNearEnd()
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        guard scrollView === primaryCV else { return }
        if !decelerate && isFastScrolling {
            endFastScrolling()
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        guard scrollView === primaryCV else { return }
        if isFastScrolling {
            endFastScrolling()
        }
    }

    func scrollViewDidScrollToTop(_ scrollView: UIScrollView) {
        guard scrollView === primaryCV else { return }
        if isFastScrolling {
            endFastScrolling()
        }
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        guard scrollView === primaryCV else { return }
        if isFastScrolling {
            endFastScrolling()
        }
    }

    private func scheduleFastScrollResume() {
        fastScrollResumeTask?.cancel()
        fastScrollResumeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(140))
            guard let self, !Task.isCancelled, self.isFastScrolling else { return }
            self.endFastScrolling()
        }
    }

    private func endFastScrolling() {
        fastScrollResumeTask?.cancel()
        fastScrollResumeTask = nil
        isFastScrolling = false
        resumeLoadingVisibleCells()
    }

    private func checkNearEnd() {
        guard !shown.isEmpty, let onNearEnd, lastNearEndCount != shown.count else { return }
        let offsetY = primaryCV.contentOffset.y
        let h = primaryCV.bounds.height
        let contentH = primaryLayout.collectionViewContentSize.height
        guard h > 0, contentH > 0 else { return }

        let near: Bool
        if oldestFirst {
            near = offsetY < 700
        } else {
            near = offsetY + h > contentH - 700
        }
        if near {
            lastNearEndCount = shown.count
            onNearEnd()
        }
    }

    private func scheduleRangeUpdate() {
        guard onRange != nil, rangeTask == nil else { return }
        rangeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard let self else { return }
            self.rangeTask = nil
            self.emitVisibleDateRange()
        }
    }

    private func emitVisibleDateRange() {
        guard let onRange, !shown.isEmpty else { return }
        let insets = primaryCV.adjustedContentInset
        let visibleRect = CGRect(
            x: primaryCV.contentOffset.x,
            y: primaryCV.contentOffset.y + insets.top,
            width: primaryCV.bounds.width,
            height: max(1, primaryCV.bounds.height - insets.top - insets.bottom)
        )
        var days: [String] = []
        for ip in primaryCV.indexPathsForVisibleItems {
            guard ip.item < shown.count else { continue }
            let f = primaryLayout.frameForItem(at: ip.item)
            guard f.intersects(visibleRect) else { continue }
            if let iso = shown[ip.item].takenAt, iso.count >= 10 {
                days.append(String(iso.prefix(10)))
            }
        }
        if days.isEmpty {
            for ip in primaryCV.indexPathsForVisibleItems where ip.item < shown.count {
                if let iso = shown[ip.item].takenAt, iso.count >= 10 {
                    days.append(String(iso.prefix(10)))
                }
            }
        }
        let text = formatVisibleDays(days)
        if !text.isEmpty, text != lastEmittedRange {
            lastEmittedRange = text
            onRange(text)
        }
    }
}

private struct IOSPhotoGridView: UIViewControllerRepresentable {
    let shown: [Asset]
    let oldestFirst: Bool
    @Binding var columns: Int
    var selection: Binding<Set<String>?>
    var position: Binding<String?>?
    let showCloudBadges: Bool
    let viewScale: CGFloat
    let safeArea: EdgeInsets
    let onNearEnd: (() -> Void)?
    let onRange: ((String) -> Void)?
    let onRefresh: (() async -> Void)?
    let onRemove: ((Asset) -> Void)?
    let onAddAlbum: (Asset) -> Void
    let onRequestDelete: (Asset) -> Void

    func makeUIViewController(context: Context) -> ZoomablePhotoGridController {
        ZoomablePhotoGridController()
    }

    func updateUIViewController(_ vc: ZoomablePhotoGridController, context: Context) {
        vc.onColumnsChanged = { next in
            if columns != next { columns = next }
        }
        vc.onSelectionChanged = { next in
            selection.wrappedValue = next
        }
        vc.onNearEnd = onNearEnd
        vc.onRange = onRange
        vc.onRefresh = onRefresh
        vc.onRemove = onRemove
        vc.onAddAlbum = onAddAlbum
        vc.onRequestDelete = onRequestDelete
        vc.onClearPosition = { position?.wrappedValue = nil }

        vc.applyUpdate(
            shown: shown,
            oldestFirst: oldestFirst,
            columns: columns,
            selection: selection.wrappedValue,
            position: position?.wrappedValue,
            showCloudBadges: showCloudBadges,
            viewScale: viewScale,
            safeArea: safeArea
        )
    }
}
#endif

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

    /** A page whose picture runs under a clear toolbar, with no blur over it, as Music.app's artist pages. */
    @ViewBuilder func clearTopEdge() -> some View {
        if #available(iOS 26, macOS 26, *) { scrollEdgeEffectHidden(true, for: .top) } else { self }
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
                PhotoGrid(
                    list: list,
                    oldestFirst: oldestFirst,
                    onNearEnd: { Task { await feed.more() } },
                    selection: selection,
                    position: position,
                    onRange: onRange,
                    onZoomOut: onZoomOut,
                    onRefresh: {
                        await feed.refresh()
                        await Backup.shared.look(force: true)
                    },
                    viewScale: viewScale,
                    footer: footer
                )
                // This device's own photos fill the grid even when the NAS fails, so say so instead of looking empty of NAS photos.
                .overlay(alignment: .bottom) {
                    if let e = feed.error {
                        Button { Task { await feed.reload() } } label: {
                            Label("無法載入 NAS 相片：\(e)　點一下重試", systemImage: "exclamationmark.triangle")
                                .font(.footnote).lineLimit(2).padding(.horizontal, 14).padding(.vertical, 10)
                        }
                        .buttonStyle(.plain)
                        .background(.regularMaterial, in: .capsule)
                        .padding(.horizontal, 16).padding(.bottom, 96) // above the tab bar
                    }
                }
            }
        }
        .reloadable {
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
    @AppStorage("photos.cloudBadges") private var showCloudBadges = true

    /** Photos on this device that the NAS lacks, for the filter and storage space picked (not 我的最愛: they are not on the NAS to favourite). */
    private var locals: [Asset] {
        guard home.filter != 3, backup.library.isEmpty || LibScope.photos.isOn(backup.library) else { return [] }
        return home.filter == 0 ? backup.localAssets : backup.localAssets.filter { $0.isVideo == (home.filter == 2) }
    }

    var body: some View {
        let isAll = home.view == .all
        ZStack {
            // Keep FeedGrid mounted so switching 年/月/全部 never tears down or hangs the LazyVGrid.
            FeedGrid(feed: home.feed, empty: home.filter == 3
                     ? EmptyState(icon: "heart", title: "還沒有我的最愛", message: "點一下相片上的愛心，相片就會出現在這裡。")
                     : EmptyState(icon: "photo.on.rectangle", title: "這裡還沒有相片", message: "開啟自動備份，或在 NAS 的相片儲存空間放入相片。"),
                     selection: $selection, oldestFirst: true, position: $home.position, onRange: { next in
                         if next != range.text { range.text = next }
                     }, onZoomOut: {
                         home.switchView(to: .months)
                     }, viewScale: isAll ? 1.0 : 0.86, local: locals)
                .environment(\.cloudBadges, showCloudBadges)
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
        .subtitle([home.filter == 0 ? nil : filters[home.filter], home.view == .all && columns <= 5 && !range.text.isEmpty ? range.text : nil].compactMap { $0 }.joined(separator: " · "))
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
    let showRange: Bool
    let range: VisibleDateRange
    @Binding var selection: Set<String>?
    let filterMenu: FilterMenu

    var body: some View {
        let subtitle = [filter == 0 ? nil : filters[filter], showRange && !range.text.isEmpty ? range.text : nil]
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
        #if os(iOS)
        // Clear of the scope switch above; below, the search field floats over the keyboard and isn't part of the
        // keyboard's safe area, so the last rows would end up under it.
        .safeAreaPadding(.top, 8)
        .safeAreaPadding(.bottom, 72)
        #endif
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
            ProgressView("正在搜尋…")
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
                        .listRowInsets(EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) // even all round, like the card's sides

                        if visiblePhotos.count > 6 {
                            Button { scope = .photos } label: {
                                HStack {
                                    Text("查看全部 \(visiblePhotos.count) 個項目")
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
            ProgressView("正在搜尋…").frame(maxWidth: .infinity, maxHeight: .infinity)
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
            ProgressView("正在搜尋…").frame(maxWidth: .infinity, maxHeight: .infinity)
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
            ProgressView("正在搜尋…").frame(maxWidth: .infinity, maxHeight: .infinity)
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
