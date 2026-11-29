import SwiftUI
import AVKit
import MapKit
#if os(iOS)
import UIKit
import Photos
#endif

/** Full-screen photos: swipe between them, pinch or double-tap to zoom, play videos. */
struct ViewerScreen: View {
    @State private var v = Viewer.shared
    @State private var marks = Marks.shared
    @State private var position: String?
    @State private var currentIndex: Int
    @State private var chrome = true
    @State private var zoomed = false
    @State private var scrubbing = false
    @State private var info = false
    @State private var picking = false
    @State private var sharing = false
    @State private var backingUp = false
    @State private var playingMotion = false
    @State private var editing: Asset?

    init() {
        let v = Viewer.shared
        let idx = max(0, min(v.index, max(0, v.list.count - 1)))
        _currentIndex = State(initialValue: idx)
        _position = State(initialValue: v.list[safe: idx]?.id)
    }

    private var current: Asset? {
        #if os(iOS)
        return v.list[safe: currentIndex] ?? v.list.first { $0.id == position }
        #else
        return v.list.first { $0.id == position } ?? v.list[safe: v.index]
        #endif
    }

    var body: some View {
        #if os(iOS)
        iosBody
        #else
        macBody
        #endif
    }

    #if os(iOS)
    private var iosBody: some View {
        NavigationStack {
            ZStack {
                (chrome ? Color.page : .black).ignoresSafeArea()

                // Pure 120Hz UIKit horizontal paging + native UIScrollView pinch/double-tap zoom + downward drag-to-dismiss.
                IOSViewerPager(
                    list: v.list,
                    index: $currentIndex,
                    scrubbing: scrubbing,
                    onTap: { withAnimation(.easeOut(duration: 0.2)) { chrome.toggle() } },
                    onIndexChanged: { idx in
                        playingMotion = false
                        if let a = v.list[safe: idx] {
                            position = a.id
                            v.current = a.id
                            v.index = idx
                            let fallback: UIImage? = (!a.isLocal ? Api.thumbURL(a.id).flatMap {
                                ImageStore.shared.cached($0, maxPixel: 1024) ?? ImageStore.shared.cached($0, maxPixel: 256)
                            }.map { UIImage(cgImage: $0) } : nil)
                            HeroFlightCoordinator.shared.syncCurrentAsset(a, fallbackImage: fallback)
                        }
                    }
                )
                .ignoresSafeArea()

                // Active video or motion clip overlay (only instantiated when active item is a video / motion playback).
                if let a = current, !scrubbing, !v.hidingForFlight {
                    if a.isVideo {
                        VideoPage(asset: a, active: true)
                            .ignoresSafeArea()
                            .id(a.id)
                    } else if playingMotion, let url = Api.motionURL(a.id) {
                        ClipPlayer(url: url) { playingMotion = false }
                            .ignoresSafeArea()
                            .id("motion-\(a.id)")
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if v.list.count > 1 {
                    IOSFilmstrip(
                        list: v.list,
                        index: $currentIndex,
                        scrubbing: $scrubbing
                    )
                    .frame(height: stripH)
                    .padding(.vertical, 8)
                    .opacity(chrome ? 1 : 0)
                    .allowsHitTesting(chrome)
                }
            }
            .toolbar { if let a = current { toolbar(a) } }
            .toolbar(chrome ? .visible : .hidden, for: .navigationBar)
            .toolbar(chrome ? .visible : .hidden, for: .bottomBar)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbarBackground(.hidden, for: .bottomBar)
            .navigationBarTitleDisplayMode(.inline)
            .statusBarHidden(!chrome)
        }
        .tint(.primary)
        .onAppear {
            if position == nil { position = v.list[safe: currentIndex]?.id }
            HeroFlightCoordinator.shared.viewerDidAppear()
        }
        .onChange(of: currentIndex) { _, idx in
            playingMotion = false
            guard let a = v.list[safe: idx] else { return }
            if position != a.id { position = a.id }
            v.current = a.id
            v.index = idx
            let fallback: UIImage? = (!a.isLocal ? Api.thumbURL(a.id).flatMap {
                ImageStore.shared.cached($0, maxPixel: 1024) ?? ImageStore.shared.cached($0, maxPixel: 256)
            }.map { UIImage(cgImage: $0) } : nil)
            HeroFlightCoordinator.shared.syncCurrentAsset(a, fallbackImage: fallback)
        }
        .task { await marks.loadRoles() }
        .sheet(isPresented: $info) { if let a = current { InfoSheet(asset: a) } }
        .sheet(isPresented: $picking) { if let a = current { AlbumPicker(ids: [a.id]) } }
        .editorCover($editing)
    }
    #endif

    #if os(macOS)
    private var macBody: some View {
        NavigationStack {
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(v.list) { a in
                        Group {
                            if a.isVideo { VideoPage(asset: a, active: a.id == position && !scrubbing && !v.hidingForFlight) }
                            else if playingMotion && a.id == position, let url = Api.motionURL(a.id) { ClipPlayer(url: url) { playingMotion = false } }
                            else { ZoomImage(asset: a, active: a.id == position, zoomed: a.id == position ? $zoomed : .constant(false), light: scrubbing) }
                        }
                        .containerRelativeFrame([.horizontal, .vertical])
                        .contentShape(.rect)
                        .onTapGesture { withAnimation(.easeOut(duration: 0.2)) { chrome.toggle() } }
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $position)
            .scrollIndicators(.hidden)
            .scrollDisabled(zoomed || v.hidingForFlight)
            .ignoresSafeArea()
            .background((chrome ? Color.page : .black).ignoresSafeArea())
            .onChange(of: position) {
                zoomed = false
                playingMotion = false
                v.current = position
            }
            // The viewer window stays open, so a photo opened from the grid arrives here.
            .onChange(of: v.current) { if v.current != position { position = v.current } }
            .safeAreaInset(edge: .bottom) {
                if v.list.count > 1 {
                    Filmstrip(list: v.list, position: $position, scrubbing: $scrubbing, visible: chrome)
                        .opacity(chrome ? 1 : 0)
                        .allowsHitTesting(chrome)
                }
            }
            .toolbar { if let a = current { toolbar(a) } }
        }
        .tint(.primary)
        .onAppear { if position == nil { position = v.list[safe: v.index]?.id } }
        .task { await marks.loadRoles() }
        .onKeyPress(.leftArrow) { step(-1); return .handled }
        .onKeyPress(.rightArrow) { step(1); return .handled }
        .onExitCommand { close() }
        .sheet(isPresented: $info) { if let a = current { InfoSheet(asset: a) } }
        .sheet(isPresented: $picking) { if let a = current { AlbumPicker(ids: [a.id]) } }
        .editorCover($editing)
    }
    #endif

    private func close() {
        #if os(iOS)
        HeroFlightCoordinator.shared.dismiss()
        #else
        v.open = false
        #endif
    }

    private func step(_ d: Int) {
        guard let i = v.list.firstIndex(where: { $0.id == position }), v.list.indices.contains(i + d) else { return }
        withAnimation { position = v.list[i + d].id }
    }

    @ToolbarContentBuilder private func toolbar(_ a: Asset) -> some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button { close() } label: { Image(systemName: "chevron.left") }.accessibilityLabel("返回")
        }
        ToolbarItem(placement: .principal) {
            // As in Photos: the place on top when there is one, then the day and time.
            VStack(spacing: 0) {
                Text(a.place ?? a.date.map { dayLabel($0) } ?? "日期不明").font(.subheadline.weight(.semibold))
                if let d = a.date {
                    Text((a.place != nil ? dayLabel(d) + " " : "") + d.formatted(date: .omitted, time: .shortened)).font(.caption)
                }
            }
            .padding(.horizontal, 18).padding(.vertical, 5)
            .glassCapsule()
        }
        ToolbarItem(placement: .primaryAction) {
            Menu {
                if a.deletedAt == nil && !a.isLocal {
                    Button("加入相簿", systemImage: "rectangle.stack.badge.plus") { picking = true }
                }
                if a.motion == true && !a.isVideo && !a.isLocal { // the clip comes from the NAS
                    Button(playingMotion ? "停止動態" : "播放動態", systemImage: "livephoto") { playingMotion.toggle() }
                }
                Button("資訊", systemImage: "info.circle") { info = true }
            } label: { Image(systemName: "ellipsis") }
            .accessibilityLabel("更多")
        }
        #if os(iOS)
        let bottom = ToolbarItemPlacement.bottomBar
        #else
        let bottom = ToolbarItemPlacement.automatic
        #endif
        // Spacers split the bar into Photos' three glass groups: share, the middle three, delete.
        ToolbarItemGroup(placement: bottom) {
            if a.deletedAt != nil {
                if marks.canWrite(a) {
                    Button("還原") { Task { await restore(a) } }
                    Spacer()
                    ViewerDeleteButton(permanent: true) { Task { await delete(a) } }
                }
            } else {
                Button { Task { await share(a) } } label: { Image(systemName: "square.and.arrow.up") }.accessibilityLabel("分享").disabled(sharing)
                Spacer()
                if a.isLocal {
                    let cloud = Backup.shared.cloud(a.id)
                    Button { Task { await backupLocal(a) } } label: {
                        Image(systemName: cloud == .synced ? "checkmark.icloud.fill" : "icloud.and.arrow.up")
                    }
                    .accessibilityLabel(cloud == .synced ? "已備份到 NAS" : "立即備份到 NAS")
                    .disabled(backingUp || cloud == .uploading || cloud == .synced)
                } else {
                    let fav = marks.favs.contains(a.id)
                    Button { Task { await marks.toggleFav(a.id) } } label: { Image(systemName: fav ? "heart.fill" : "heart") }.accessibilityLabel(fav ? "取消我的最愛" : "加入我的最愛")
                }
                Button { info = true } label: { Image(systemName: "info.circle") }.accessibilityLabel("資訊")
                if marks.canWrite(a) && !a.isVideo && !a.isLocal {
                    Button { editing = a } label: { Image(systemName: "slider.horizontal.3") }.accessibilityLabel("編輯")
                }
                Spacer()
                if a.isLocal {
                    Button { Task { await deleteLocal(a) } } label: { Image(systemName: "trash") }
                        .accessibilityLabel("從這台裝置刪除")
                } else if marks.canWrite(a) {
                    ViewerDeleteButton(permanent: false) { Task { await delete(a) } }
                }
            }
        }
    }

    private func remove(_ a: Asset) {
        v.onRemove?(a)
        guard let i = v.list.firstIndex(of: a) else { return }
        v.list.remove(at: i)
        if v.list.isEmpty {
            close()
        } else {
            let nextIdx = min(i, v.list.count - 1)
            currentIndex = nextIdx
            position = v.list[nextIdx].id
            v.index = nextIdx
            v.current = v.list[nextIdx].id
        }
    }

    private func delete(_ a: Asset) async {
        await attempt {
            try await Api.deletePhoto(a.id, permanent: a.deletedAt != nil)
            marks.deleted.insert(a.id)
            remove(a)
        }
    }

    private func backupLocal(_ a: Asset) async {
        backingUp = true
        defer { backingUp = false }
        await attempt {
            try await Backup.shared.backupOne(a.id)
            Toast.shared.show("已備份到 NAS")
        }
    }

    private func deleteLocal(_ a: Asset) async {
        do {
            try await LocalMedia.delete(a.id)
            Backup.shared.removeLocal(a.id)
            remove(a)
        } catch let e as NSError where e.domain == "PHPhotosErrorDomain" && e.code == 3072 {
            // User cancelled the native iOS PhotoKit delete confirmation.
        } catch is CancellationError {
        } catch {
            Toast.shared.show(error.localizedDescription)
        }
    }

    private func restore(_ a: Asset) async {
        await attempt {
            try await Api.restorePhoto(a.id)
            marks.deleted.remove(a.id)
            remove(a)
            Toast.shared.show("已還原")
        }
    }

    private func share(_ a: Asset) async {
        sharing = true; defer { sharing = false }
        if a.isLocal { return await attempt { presentShare([try await LocalMedia.file(a.id)]) } }
        guard let url = Api.originalURL(a.id) else { return }
        await attempt { presentShare([try await Api.download(url, name: a.name)]) }
    }
}

extension Array { subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil } }

/** Anchors the confirmation dialog directly to the toolbar button so iOS 26 morphs smoothly out of it. */
private struct ViewerDeleteButton: View {
    let permanent: Bool
    let onDelete: () -> Void
    @State private var confirm = false

    var body: some View {
        Button(role: permanent ? .destructive : nil) {
            confirm = true
        } label: {
            if permanent { Text("永久刪除") } else { Image(systemName: "trash") }
        }
        .accessibilityLabel(permanent ? "永久刪除" : "刪除")
        .confirmationDialog(
            permanent ? "要永久刪除這個項目嗎？" : "要刪除這個項目嗎？",
            isPresented: $confirm,
            titleVisibility: .visible
        ) {
            Button(permanent ? "永久刪除" : "刪除", role: .destructive, action: onDelete)
            Button("取消", role: .cancel) {}
        } message: {
            Text(permanent ? "這個項目會從 NAS 上永久移除，無法復原。" : "會移到「最近刪除」，之後可以還原。")
        }
    }
}

#if os(iOS)
extension UIScrollView {
    /** iOS 26 blurs a bar's edge over any scroll view it finds; the viewer shows photos clean under its floating buttons, as in Photos. */
    func hideEdgeEffects() {
        guard #available(iOS 26, *) else { return }
        topEdgeEffect.isHidden = true
        bottomEdgeEffect.isHidden = true
    }
}

// MARK: - 120Hz UIKit Photo Pager (O(1) jump to any index, native UIScrollView zoom, zero SwiftUI ForEach stall)

private final class ViewerPageCell: UICollectionViewCell, UIScrollViewDelegate {
    static let reuseId = "ViewerPageCell"

    private let scrollView = UIScrollView()
    private let imageView = UIImageView()
    private var assetId: String = ""
    private var hasFullRes = false
    private var fullTask: Task<Void, Never>?
    private var thumbTask: Task<Void, Never>?
    private var phRequestId: PHImageRequestID = PHInvalidImageRequestID
    var onSingleTap: (() -> Void)?

    var zoomScale: CGFloat { scrollView.zoomScale }
    var currentImage: UIImage? { imageView.image }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        scrollView.frame = contentView.bounds
        scrollView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scrollView.minimumZoomScale = 1.0
        scrollView.maximumZoomScale = 6.0
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.hideEdgeEffects()
        scrollView.bouncesZoom = true
        scrollView.delegate = self
        contentView.addSubview(scrollView)

        imageView.contentMode = .scaleAspectFit
        imageView.clipsToBounds = true
        imageView.frame = scrollView.bounds
        imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scrollView.addSubview(imageView)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)

        let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)
        scrollView.addGestureRecognizer(singleTap)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        if scrollView.zoomScale <= 1.001 {
            scrollView.contentSize = scrollView.bounds.size
            imageView.frame = scrollView.bounds
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        fullTask?.cancel()
        fullTask = nil
        thumbTask?.cancel()
        thumbTask = nil
        if phRequestId != PHInvalidImageRequestID {
            PHImageManager.default().cancelImageRequest(phRequestId)
            phRequestId = PHInvalidImageRequestID
        }
        scrollView.setZoomScale(1.0, animated: false)
        scrollView.contentOffset = .zero
        imageView.image = nil
        assetId = ""
        hasFullRes = false
    }

    func resetZoom() {
        if scrollView.zoomScale > 1.001 {
            scrollView.setZoomScale(1.0, animated: false)
            scrollView.contentOffset = .zero
        }
    }

    func configure(asset: Asset, active: Bool, scrubbing: Bool) {
        let sameAsset = (assetId == asset.id)
        if !sameAsset {
            fullTask?.cancel(); fullTask = nil
            thumbTask?.cancel(); thumbTask = nil
            if phRequestId != PHInvalidImageRequestID {
                PHImageManager.default().cancelImageRequest(phRequestId)
                phRequestId = PHInvalidImageRequestID
            }
            scrollView.setZoomScale(1.0, animated: false)
            scrollView.contentOffset = .zero
            assetId = asset.id
            hasFullRes = false

            // Synchronous frame-0 RAM cache hit (256px / 1024px) -> zero blank frame on open or fast swipe!
            if !asset.isLocal, let u = Api.thumbURL(asset.id) {
                if let cg = ImageStore.shared.cached(u, maxPixel: 1024) ?? ImageStore.shared.cached(u, maxPixel: 256) {
                    imageView.image = UIImage(cgImage: cg)
                } else {
                    imageView.image = nil
                    let id = asset.id
                    thumbTask = Task { @MainActor [weak self] in
                        if let cg = await ImageStore.shared.image(u, maxPixel: 256) {
                            guard let self, self.assetId == id, !self.hasFullRes else { return }
                            self.imageView.image = UIImage(cgImage: cg)
                        }
                    }
                }
            } else if asset.isLocal {
                imageView.image = nil
                if let ph = LocalImage.asset(asset.id) {
                    let id = asset.id
                    let opts = PHImageRequestOptions()
                    opts.deliveryMode = .opportunistic
                    opts.resizeMode = .fast
                    opts.isNetworkAccessAllowed = true
                    phRequestId = PHImageManager.default().requestImage(
                        for: ph,
                        targetSize: CGSize(width: 512, height: 512),
                        contentMode: .aspectFit,
                        options: opts
                    ) { [weak self] img, _ in
                        guard let img else { return }
                        Task { @MainActor [weak self] in
                            guard let self, self.assetId == id, !self.hasFullRes else { return }
                            self.imageView.image = img
                            if active { HeroFlightCoordinator.shared.updateActiveImage(img) }
                        }
                    }
                }
            }
        }

        // Only decode full-res 2560px original for the ACTIVE photo (and never during filmstrip scrubbing!).
        if active && !scrubbing && !asset.isVideo && !hasFullRes && fullTask == nil {
            let id = asset.id
            fullTask = Task { @MainActor [weak self] in
                // Brief settle delay so rapid horizontal swiping stays locked at 120 FPS.
                try? await Task.sleep(for: .milliseconds(70))
                guard !Task.isCancelled else { return }
                let decoded: CGImage?
                if asset.isLocal {
                    decoded = await LocalMedia.cgImage(id, maxPixel: 2560)
                } else if let u = Api.originalURL(id) {
                    decoded = await ImageStore.shared.image(u, maxPixel: 2560, disk: false)
                } else {
                    decoded = nil
                }
                guard !Task.isCancelled, let self, self.assetId == id, let decoded else { return }
                let ui = UIImage(cgImage: decoded)
                self.hasFullRes = true
                self.imageView.image = ui
                HeroFlightCoordinator.shared.updateActiveImage(ui)
            }
        } else if (!active || scrubbing), let task = fullTask {
            task.cancel()
            fullTask = nil
        }

        if active, let img = imageView.image {
            HeroFlightCoordinator.shared.updateActiveImage(img)
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    @objc private func handleSingleTap() { onSingleTap?() }

    @objc private func handleDoubleTap(_ gr: UITapGestureRecognizer) {
        if scrollView.zoomScale > 1.05 {
            scrollView.setZoomScale(1.0, animated: true)
        } else {
            let pt = gr.location(in: imageView)
            let w = scrollView.bounds.width / 2.5
            let h = scrollView.bounds.height / 2.5
            scrollView.zoom(to: CGRect(x: pt.x - w / 2, y: pt.y - h / 2, width: w, height: h), animated: true)
        }
    }
}

private final class ViewerPagerController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout, UIGestureRecognizerDelegate {
    private let layout = UICollectionViewFlowLayout()
    private var cv: UICollectionView!
    private var list: [Asset] = []
    private var currentIndex: Int = 0
    private var scrubbing = false
    private var lastSize: CGSize = .zero
    private var hasPositionedInitial = false
    private var isDismissDragging = false

    var onTap: (() -> Void)?
    var onIndexChanged: ((Int) -> Void)?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        layout.scrollDirection = .horizontal
        layout.minimumLineSpacing = 0
        layout.minimumInteritemSpacing = 0

        cv = UICollectionView(frame: view.bounds, collectionViewLayout: layout)
        cv.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        cv.backgroundColor = .clear
        cv.isPagingEnabled = true
        cv.showsHorizontalScrollIndicator = false
        cv.showsVerticalScrollIndicator = false
        cv.contentInsetAdjustmentBehavior = .never
        cv.hideEdgeEffects()
        cv.dataSource = self
        cv.delegate = self
        cv.register(ViewerPageCell.self, forCellWithReuseIdentifier: ViewerPageCell.reuseId)
        view.addSubview(cv)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleDismissPan(_:)))
        pan.delegate = self
        view.addGestureRecognizer(pan)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let size = view.bounds.size
        guard size.width > 0, size.height > 0 else { return }
        if view.window != nil {
            Viewer.shared.pageRect = view.convert(view.bounds, to: nil)
        }
        if abs(size.width - lastSize.width) > 0.5 || abs(size.height - lastSize.height) > 0.5 {
            lastSize = size
            layout.itemSize = size
            layout.invalidateLayout()
            cv.contentOffset = CGPoint(x: CGFloat(currentIndex) * size.width, y: 0)
            hasPositionedInitial = true
            activateCurrentCell()
        } else if !hasPositionedInitial && !list.isEmpty {
            cv.contentOffset = CGPoint(x: CGFloat(currentIndex) * size.width, y: 0)
            hasPositionedInitial = true
            activateCurrentCell()
        }
    }

    func update(list newList: [Asset], index newIndex: Int, scrubbing: Bool) {
        let clamped = max(0, min(newIndex, max(0, newList.count - 1)))
        let idsChanged = (newList.count != list.count) || (newList.first?.id != list.first?.id) || (newList.last?.id != list.last?.id)
        let scrubChanged = (self.scrubbing != scrubbing)
        self.scrubbing = scrubbing

        if idsChanged {
            list = newList
            currentIndex = clamped
            cv.reloadData()
            if view.bounds.width > 0 {
                cv.contentOffset = CGPoint(x: CGFloat(clamped) * view.bounds.width, y: 0)
                hasPositionedInitial = true
            }
            activateCurrentCell()
        } else if clamped != currentIndex {
            currentIndex = clamped
            if view.bounds.width > 0 {
                cv.setContentOffset(CGPoint(x: CGFloat(clamped) * view.bounds.width, y: 0), animated: false)
            }
            activateCurrentCell()
        } else if scrubChanged {
            activateCurrentCell()
        }
    }

    private func activateCurrentCell() {
        for ip in cv.indexPathsForVisibleItems {
            guard ip.item < list.count, let cell = cv.cellForItem(at: ip) as? ViewerPageCell else { continue }
            cell.configure(asset: list[ip.item], active: ip.item == currentIndex, scrubbing: scrubbing)
        }
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { list.count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: ViewerPageCell.reuseId, for: indexPath) as! ViewerPageCell
        cell.onSingleTap = { [weak self] in self?.onTap?() }
        cell.configure(asset: list[indexPath.item], active: indexPath.item == currentIndex, scrubbing: scrubbing)
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
        view.bounds.size
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        let w = scrollView.bounds.width
        guard w > 0, !list.isEmpty else { return }
        let idx = max(0, min(list.count - 1, Int(round(scrollView.contentOffset.x / w))))
        if idx != currentIndex {
            if let prev = cv.cellForItem(at: IndexPath(item: currentIndex, section: 0)) as? ViewerPageCell {
                prev.resetZoom()
            }
            currentIndex = idx
            onIndexChanged?(idx)
            activateCurrentCell()
        }
    }

    // MARK: - 120Hz Native Downward Drag-to-Dismiss

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer, !scrubbing else { return false }
        if let active = cv.cellForItem(at: IndexPath(item: currentIndex, section: 0)) as? ViewerPageCell, active.zoomScale > 1.02 {
            return false
        }
        let vel = pan.velocity(in: view)
        return vel.y > 0 && abs(vel.y) > abs(vel.x) * 1.25
    }

    @objc private func handleDismissPan(_ pan: UIPanGestureRecognizer) {
        let t = pan.translation(in: view)
        let vel = pan.velocity(in: view)
        switch pan.state {
        case .began:
            isDismissDragging = true
            cv.isScrollEnabled = false
            HeroFlightCoordinator.shared.updateDrag(translation: CGSize(width: t.x, height: t.y))
        case .changed:
            guard isDismissDragging else { return }
            HeroFlightCoordinator.shared.updateDrag(translation: CGSize(width: t.x, height: t.y))
        case .ended, .cancelled, .failed:
            guard isDismissDragging else { return }
            isDismissDragging = false
            cv.isScrollEnabled = true
            let predicted = CGSize(width: t.x + vel.x * 0.22, height: t.y + vel.y * 0.22)
            HeroFlightCoordinator.shared.endDrag(translation: CGSize(width: t.x, height: t.y), predicted: predicted)
        default:
            break
        }
    }
}

private struct IOSViewerPager: UIViewControllerRepresentable {
    let list: [Asset]
    @Binding var index: Int
    let scrubbing: Bool
    let onTap: () -> Void
    let onIndexChanged: (Int) -> Void

    func makeUIViewController(context: Context) -> ViewerPagerController {
        ViewerPagerController()
    }

    func updateUIViewController(_ vc: ViewerPagerController, context: Context) {
        vc.onTap = onTap
        vc.onIndexChanged = { idx in
            if index != idx { index = idx }
            onIndexChanged(idx)
        }
        vc.update(list: list, index: index, scrubbing: scrubbing)
    }
}

// MARK: - 120Hz UIKit Filmstrip (O(1) initial scroll, 100% 256px RAM cache hit)

private final class FilmstripCell: UICollectionViewCell {
    static let reuseId = "FilmstripCell"
    private let imageView = UIImageView()
    private var assetId = ""
    private var task: Task<Void, Never>?
    private var phId: PHImageRequestID = PHInvalidImageRequestID

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = false
        contentView.clipsToBounds = false

        imageView.contentMode = .scaleAspectFill
        imageView.backgroundColor = .tertiarySystemFill
        imageView.layer.cornerRadius = 4
        imageView.layer.cornerCurve = .continuous
        imageView.clipsToBounds = true
        imageView.frame = contentView.bounds
        contentView.addSubview(imageView)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func prepareForReuse() {
        super.prepareForReuse()
        task?.cancel(); task = nil
        if phId != PHInvalidImageRequestID {
            PHImageManager.default().cancelImageRequest(phId)
            phId = PHInvalidImageRequestID
        }
        assetId = ""
        imageView.image = nil
        imageView.frame = contentView.bounds
        layer.zPosition = 0
    }

    func applyGeometry(width: CGFloat, shiftX: CGFloat, isOpen: Bool) {
        let h = contentView.bounds.height
        let cx = contentView.bounds.width / 2 + shiftX
        imageView.frame = CGRect(x: cx - width / 2, y: 0, width: width, height: h)
        layer.zPosition = isOpen ? 1 : 0
    }

    func configure(asset: Asset) {
        guard assetId != asset.id else { return }
        task?.cancel(); task = nil
        if phId != PHInvalidImageRequestID {
            PHImageManager.default().cancelImageRequest(phId)
            phId = PHInvalidImageRequestID
        }
        assetId = asset.id

        if !asset.isLocal, let u = Api.thumbURL(asset.id) {
            // Uses the exact 256px RAM cache already populated by the grid -> zero extra decodes!
            if let cg = ImageStore.shared.cached(u, maxPixel: 256) {
                imageView.image = UIImage(cgImage: cg)
            } else {
                imageView.image = nil
                let id = asset.id
                let req = Api.request(u)
                task = Task(priority: .utility) { [weak self] in
                    if let cg = await ImageStore.shared.image(u, maxPixel: 256, request: req) {
                        let uiImg = UIImage(cgImage: cg)
                        await MainActor.run { [weak self] in
                            guard let self, self.assetId == id else { return }
                            self.imageView.image = uiImg
                        }
                    }
                }
            }
        } else if asset.isLocal {
            imageView.image = nil
            let id = asset.id
            task = Task.detached(priority: .utility) { [weak self] in
                guard let ph = LocalImage.asset(id), !Task.isCancelled else { return }
                await MainActor.run { [weak self] in
                    guard let self, self.assetId == id else { return }
                    let opts = PHImageRequestOptions()
                    opts.deliveryMode = .highQualityFormat
                    opts.resizeMode = .fast
                    opts.isNetworkAccessAllowed = true
                    self.phId = PHImageManager.default().requestImage(
                        for: ph,
                        targetSize: CGSize(width: 160, height: 160),
                        contentMode: .aspectFill,
                        options: opts
                    ) { [weak self] img, _ in
                        guard let img else { return }
                        Task { @MainActor [weak self] in
                            guard let self, self.assetId == id else { return }
                            self.imageView.image = img
                        }
                    }
                }
            }
        }
    }
}

private final class FilmstripHostView: UIView, UICollectionViewDataSource, UICollectionViewDelegate {
    private let layout = UICollectionViewFlowLayout()
    private var cv: UICollectionView!
    private let haptic = UISelectionFeedbackGenerator()
    private let itemWidth: CGFloat = stripW
    private let itemHeight: CGFloat = stripH
    private let gap: CGFloat = stripGap
    private var stride: CGFloat { itemWidth + gap }

    private var list: [Asset] = []
    private var currentIndex: Int = 0
    private var expanded = true
    private var isUserDragging = false
    private var lastWidth: CGFloat = 0
    private var hasPositioned = false

    var onSelectIndex: ((Int) -> Void)?
    var onScrubbingChanged: ((Bool) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear

        layout.scrollDirection = .horizontal
        layout.itemSize = CGSize(width: itemWidth, height: itemHeight)
        layout.minimumLineSpacing = gap
        layout.minimumInteritemSpacing = 0

        cv = UICollectionView(frame: bounds, collectionViewLayout: layout)
        cv.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        cv.backgroundColor = .clear
        cv.showsHorizontalScrollIndicator = false
        cv.decelerationRate = .fast
        cv.contentInsetAdjustmentBehavior = .never
        cv.hideEdgeEffects()
        cv.dataSource = self
        cv.delegate = self
        cv.register(FilmstripCell.self, forCellWithReuseIdentifier: FilmstripCell.reuseId)
        addSubview(cv)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func openWidth(for a: Asset) -> CGFloat {
        guard let w = a.width, let h = a.height, w > 0, h > 0 else { return itemHeight }
        return min(max(itemHeight * CGFloat(w) / CGFloat(h), itemWidth), itemHeight * 2)
    }

    private func geometry(for index: Int) -> (width: CGFloat, shiftX: CGFloat, isOpen: Bool) {
        guard expanded, currentIndex < list.count else { return (itemWidth, 0, false) }
        let ow = openWidth(for: list[currentIndex])
        let push = (ow - itemWidth) / 2 + openGap
        if index == currentIndex { return (ow, 0, true) }
        return (itemWidth, index < currentIndex ? -push : push, false)
    }

    private func layoutVisibleCells(animated: Bool, duration: TimeInterval = 0.34, damping: CGFloat = 0.78) {
        let apply = {
            for ip in self.cv.indexPathsForVisibleItems {
                guard let cell = self.cv.cellForItem(at: ip) as? FilmstripCell else { continue }
                let g = self.geometry(for: ip.item)
                cell.applyGeometry(width: g.width, shiftX: g.shiftX, isOpen: g.isOpen)
            }
        }
        if animated {
            UIView.animate(withDuration: duration, delay: 0, usingSpringWithDamping: damping, initialSpringVelocity: 0, options: [.allowUserInteraction, .beginFromCurrentState], animations: apply)
        } else {
            apply()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width
        guard w > 0 else { return }
        if abs(w - lastWidth) > 0.5 {
            lastWidth = w
            let side = max(0, (w - itemWidth) / 2)
            cv.contentInset = UIEdgeInsets(top: 0, left: side, bottom: 0, right: side)
            if !list.isEmpty {
                scrollTo(index: currentIndex, animated: false)
                layoutVisibleCells(animated: false)
                hasPositioned = true
            }
        }
    }

    func update(list newList: [Asset], index newIndex: Int) {
        let clamped = max(0, min(newIndex, max(0, newList.count - 1)))
        let listChanged = (newList.count != list.count) || (newList.first?.id != list.first?.id) || (newList.last?.id != list.last?.id)
        if listChanged {
            list = newList
            currentIndex = clamped
            expanded = true
            cv.reloadData()
            if bounds.width > 0 {
                scrollTo(index: clamped, animated: false)
                cv.layoutIfNeeded()
                layoutVisibleCells(animated: false)
                hasPositioned = true
            }
        } else if clamped != currentIndex && !isUserDragging {
            currentIndex = clamped
            expanded = true
            if bounds.width > 0 {
                scrollTo(index: clamped, animated: hasPositioned)
                layoutVisibleCells(animated: hasPositioned)
                hasPositioned = true
            }
        }
    }

    private func scrollTo(index: Int, animated: Bool) {
        let side = cv.contentInset.left
        let targetX = CGFloat(index) * stride - side
        cv.setContentOffset(CGPoint(x: targetX, y: 0), animated: animated)
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { list.count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: FilmstripCell.reuseId, for: indexPath) as! FilmstripCell
        cell.configure(asset: list[indexPath.item])
        let g = geometry(for: indexPath.item)
        cell.applyGeometry(width: g.width, shiftX: g.shiftX, isOpen: g.isOpen)
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        let idx = indexPath.item
        guard idx != currentIndex, idx < list.count else { return }
        currentIndex = idx
        expanded = true
        scrollTo(index: idx, animated: true)
        layoutVisibleCells(animated: true)
        haptic.selectionChanged()
        onSelectIndex?(idx)
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        isUserDragging = true
        expanded = false
        layoutVisibleCells(animated: true, duration: 0.16, damping: 1.0)
        haptic.prepare()
        onScrubbingChanged?(true)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard isUserDragging, !list.isEmpty else { return }
        let centerOffset = scrollView.contentOffset.x + scrollView.contentInset.left
        let idx = max(0, min(list.count - 1, Int(round(centerOffset / stride))))
        if idx != currentIndex {
            currentIndex = idx
            haptic.selectionChanged()
            onSelectIndex?(idx)
        }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate {
            finishScrub()
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        finishScrub()
    }

    private func finishScrub() {
        guard isUserDragging else { return }
        isUserDragging = false
        expanded = true
        scrollTo(index: currentIndex, animated: true)
        layoutVisibleCells(animated: true, duration: 0.34, damping: 0.72)
        onScrubbingChanged?(false)
    }
}

private struct IOSFilmstrip: UIViewRepresentable {
    let list: [Asset]
    @Binding var index: Int
    @Binding var scrubbing: Bool

    func makeUIView(context: Context) -> FilmstripHostView {
        FilmstripHostView()
    }

    func updateUIView(_ view: FilmstripHostView, context: Context) {
        view.onSelectIndex = { idx in
            if index != idx { index = idx }
        }
        view.onScrubbingChanged = { s in
            if scrubbing != s { scrubbing = s }
        }
        view.update(list: list, index: index)
    }
}
#endif

private let stripH: CGFloat = 52, stripW: CGFloat = 34, stripGap: CGFloat = 6, openGap: CGFloat = 8

/**
 * The thumbnail strip, as on Android and Apple Photos: drag it to scrub (the big photo follows the thumb in the middle,
 * with a tick per photo), tap one to jump there. Stays mounted while hidden so swiping full-screen keeps it synced.
 * While dragging, every thumb narrows to a sliver; once settled, the centred thumb springs open smoothly in place.
 */
private struct Filmstrip: View {
    let list: [Asset]
    @Binding var position: String?
    @Binding var scrubbing: Bool
    let visible: Bool

    /** Single source of truth for scroll position — never mixed with ScrollViewReader.scrollTo. */
    @State private var scroll: ScrollPosition
    private var centered: String? { scroll.viewID(type: String.self) }
    @State private var openId: String?
    @State private var expanded = true
    @State private var dragging = false
    @State private var width: CGFloat = 400

    init(list: [Asset], position: Binding<String?>, scrubbing: Binding<Bool>, visible: Bool) {
        self.list = list
        self._position = position
        self._scrubbing = scrubbing
        self.visible = visible
        let initial = position.wrappedValue ?? list.first?.id
        self._scroll = State(initialValue: initial.map { ScrollPosition(id: $0, anchor: .center) } ?? ScrollPosition(idType: String.self))
        self._openId = State(initialValue: initial)
    }

    var body: some View {
        // Every thumb keeps a fixed sliver slot so the scroll layout never shifts under the centred item;
        // the open thumb draws wider and shifts its neighbours aside symmetrically.
        let openAt = expanded ? list.firstIndex { $0.id == openId } : nil
        let push = openAt.map { (openWidth(list[$0]) - stripW) / 2 + openGap } ?? 0
        ScrollView(.horizontal) {
            LazyHStack(spacing: stripGap) {
                ForEach(Array(list.enumerated()), id: \.element.id) { i, a in
                    let isOpen = (i == openAt)
                    Thumb(asset: a, maxPixel: 160, compact: true) // compact: no overlays at this size
                        .frame(width: isOpen ? openWidth(a) : stripW, height: stripH)
                        .clipShape(.rect(cornerRadius: 4))
                        .frame(width: stripW)
                        .offset(x: openAt.map { i < $0 ? -push : i > $0 ? push : 0 } ?? 0)
                        .zIndex(isOpen ? 1 : 0)
                        .contentShape(.rect)
                        .onTapGesture {
                            guard position != a.id else { return }
                            position = a.id
                        }
                }
            }
            .scrollTargetLayout()
        }
        .scrollIndicators(.hidden)
        .scrollPosition($scroll, anchor: .center)
        .scrollTargetBehavior(.viewAligned)
        .contentMargins(.horizontal, max(0, (width - stripW) / 2), for: .scrollContent)
        .frame(height: stripH)
        .padding(.vertical, 8)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
            width = $0
            // The first scroll ran against the placeholder width; re-centre the open thumb on the real margins.
            guard !dragging, let target = position else { return }
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) { scroll.scrollTo(id: target, anchor: .center) }
        }
        .onScrollPhaseChange { _, phase in
            // Only direct user touch enters scrubbing mode; programmatic scroll/deceleration must not collapse the strip.
            if phase == .tracking || phase == .interacting {
                if !dragging {
                    dragging = true
                    scrubbing = true
                    withAnimation(.easeOut(duration: 0.16)) { expanded = false }
                }
            } else if phase == .idle && dragging {
                let target = centered ?? position
                dragging = false
                scrubbing = false
                openId = target
                if let target, target != position { position = target }
                withAnimation(.spring(response: 0.34, dampingFraction: 0.72)) {
                    expanded = true
                }
            }
        }
        .onChange(of: centered) {
            guard dragging, let c = centered else { return }
            openId = c
            if c != position { position = c }
        }
        .sensoryFeedback(.selection, trigger: centered) { _, _ in dragging }
        .onChange(of: position) {
            guard !dragging, let target = position else { return }
            if !visible {
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) {
                    scroll.scrollTo(id: target, anchor: .center)
                    openId = target
                    expanded = true
                }
                return
            }
            withAnimation(.spring(response: 0.34, dampingFraction: 0.78)) {
                openId = target
                expanded = true
                scroll.scrollTo(id: target, anchor: .center)
            }
        }
        .onChange(of: visible) {
            // Ensure hidden tracking is fully synced before fading back in.
            if visible, !dragging, let target = position, centered != target || openId != target || !expanded {
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) {
                    scroll.scrollTo(id: target, anchor: .center)
                    openId = target
                    expanded = true
                }
            }
        }
    }

    /** The open thumb takes the photo's shape, between a sliver and twice as wide as tall. */
    private func openWidth(_ a: Asset) -> CGFloat {
        guard let w = a.width, let h = a.height, w > 0, h > 0 else { return stripH }
        return min(max(stripH * CGFloat(w) / CGFloat(h), stripW), stripH * 2)
    }
}

/** The thumbnail at once, then the original (held back while scrubbing); pinch, double-tap and drag. */
private struct ZoomImage: View {
    let asset: Asset
    var active = false
    @Binding var zoomed: Bool
    var light = false
    @State private var thumb: CGImage?
    @State private var full: CGImage?
    @State private var scale = 1.0
    @State private var base = 1.0
    @State private var offset = CGSize.zero
    @State private var start = CGSize.zero

    var body: some View {
        GeometryReader { g in
            let syncThumb: CGImage? = (!asset.isLocal && full == nil && thumb == nil)
                ? Api.thumbURL(asset.id).flatMap { ImageStore.shared.cached($0, maxPixel: 1024) ?? ImageStore.shared.cached($0, maxPixel: 256) }
                : nil
            let img = full ?? thumb ?? syncThumb
            ZStack {
                if let img {
                    Image(decorative: img, scale: 1).resizable().aspectRatio(contentMode: .fit)
                        .scaleEffect(scale).offset(offset)
                } else if asset.isLocal {
                    // PhotoKit's own quick thumbnail until the original is in, instead of reading the file twice.
                    LocalImage(id: asset.id, fit: true).background(Color.black)
                } else {
                    ProgressView().tint(.white)
                }
            }
            .frame(width: g.size.width, height: g.size.height)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
                if active && rect.width > 0 && rect.height > 0 { Viewer.shared.pageRect = rect }
            }
            .gesture(MagnifyGesture().onChanged { v in
                scale = min(max(base * v.magnification, 1), 6)
                offset = clamp(offset, g.size, img)
            }.onEnded { _ in
                base = scale
                zoomed = scale > 1.01
                if !zoomed { reset() }
            })
            .simultaneousGesture(zoomed ? DragGesture().onChanged { v in
                offset = clamp(CGSize(width: start.width + v.translation.width, height: start.height + v.translation.height), g.size, img)
            }.onEnded { _ in start = offset } : nil)
            .onTapGesture(count: 2) {
                withAnimation(.spring(duration: 0.3)) {
                    if zoomed { reset() } else { scale = 2.5; base = 2.5; zoomed = true }
                }
            }
        }
        .onChange(of: zoomed) { if !zoomed && scale != 1 { withAnimation { reset() } } }
        .onChange(of: active) {
            #if os(iOS)
            if active, let img = full ?? thumb {
                HeroFlightCoordinator.shared.updateActiveImage(UIImage(cgImage: img))
            }
            #endif
        }
        .task(id: asset.id) {
            if !asset.isLocal, let u = Api.thumbURL(asset.id) {
                let decoded = await ImageStore.shared.image(u)
                thumb = decoded
                #if os(iOS)
                if active, let decoded, full == nil { HeroFlightCoordinator.shared.updateActiveImage(UIImage(cgImage: decoded)) }
                #endif
            }
        }
        .task(id: "\(asset.id)-\(light)") {
            guard !light, full == nil else { return }
            let decoded: CGImage?
            if asset.isLocal { decoded = await LocalMedia.cgImage(asset.id, maxPixel: 2560) }
            else if let u = Api.originalURL(asset.id) { decoded = await ImageStore.shared.image(u, maxPixel: 2560, disk: false) }
            else { decoded = nil }
            full = decoded
            #if os(iOS)
            if active, let decoded { HeroFlightCoordinator.shared.updateActiveImage(UIImage(cgImage: decoded)) }
            #endif
        }
    }

    private func reset() { scale = 1; base = 1; offset = .zero; start = .zero; zoomed = false }

    /** How far the photo may move: no further than its zoomed edges. */
    private func clamp(_ o: CGSize, _ box: CGSize, _ img: CGImage?) -> CGSize {
        guard let img else { return .zero }
        let fit = min(box.width / CGFloat(img.width), box.height / CGFloat(img.height))
        let w = CGFloat(img.width) * fit * scale, h = CGFloat(img.height) * fit * scale
        let mx = max((w - box.width) / 2, 0), my = max((h - box.height) / 2, 0)
        return CGSize(width: min(max(o.width, -mx), mx), height: min(max(o.height, -my), my))
    }
}

/** A video from the NAS; plays while its page is the one shown. */
private struct VideoPage: View {
    let asset: Asset
    let active: Bool
    @State private var player: AVPlayer?

    var body: some View {
        ZStack {
            if asset.isLocal { LocalImage(id: asset.id, fit: true).background(Color.black) }
            else { RemoteImage(url: Api.thumbURL(asset.id), fit: true).background(Color.black) }
            if let player { VideoPlayer(player: player) }
        }
        .onChange(of: active, initial: true) {
            if active {
                if player == nil, asset.isLocal {
                    Task { player = await LocalMedia.player(asset.id); if active { player?.play() } }
                    return
                }
                if player == nil, let url = Api.originalURL(asset.id) { player = authorizedPlayer(url) }
                player?.play()
            } else { player?.pause() }
        }
        .onDisappear { player?.pause(); player = nil }
    }
}

/** A motion photo's clip, played once. */
private struct ClipPlayer: View {
    let url: URL
    let onDone: () -> Void
    @State private var player: AVPlayer?
    var body: some View {
        VideoPlayer(player: player)
            .onAppear { player = authorizedPlayer(url); player?.play() }
            .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification)) { n in
                if (n.object as? AVPlayerItem) === player?.currentItem { onDone() }
            }
            .onDisappear { player?.pause() }
    }
}

func authorizedPlayer(_ url: URL) -> AVPlayer { AVPlayer(playerItem: authorizedItem(url)) }

private struct InfoSheet: View {
    let asset: Asset
    @State private var info: PhotoInfo?
    @State private var people: [Person] = []
    @State private var naming: PhotoFace?
    @State private var draft = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("名稱", value: asset.name)
                    if asset.isLocal { LabeledContent("位置", value: "只在這台裝置上") }
                    else { LabeledContent("在 NAS 上的位置", value: asset.folder.isEmpty ? "（根目錄）" : asset.folder) }
                    if let d = asset.date { LabeledContent("拍攝時間", value: d.formatted(date: .long, time: .shortened)) }
                    LabeledContent("大小", value: fmtBytes(asset.size))
                    if let w = asset.width, let h = asset.height { LabeledContent("尺寸", value: "\(w) × \(h)") }
                    if asset.isVideo { LabeledContent("長度", value: fmtDuration(asset.durationMs)) }
                }
                if let lat = asset.lat, let lon = asset.lon {
                    Section("拍攝地點") {
                        let c = CLLocationCoordinate2D(latitude: lat, longitude: lon)
                        Map(initialPosition: .region(MKCoordinateRegion(center: c, latitudinalMeters: 3000, longitudinalMeters: 3000))) { Marker(asset.place ?? "", coordinate: c) }
                            .frame(height: 220).listRowInsets(EdgeInsets())
                        if let p = asset.place { Text(p) }
                    }
                }
                if let faces = info?.faces, !faces.isEmpty {
                    Section {
                        ForEach(faces) { f in faceRow(f) }
                    } header: { Text("人物") } footer: { Text("點一下人臉，選擇已命名的人物或輸入新名字。") }
                }
                if let albums = info?.albums, !albums.isEmpty {
                    Section("相簿") {
                        ForEach(albums, id: \.id) { a in Label(a.name ?? "", systemImage: "rectangle.stack") }
                    }
                }
            }
            .navigationTitle("資訊")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .task(id: asset.id) { await load() }
            .alert("新名字", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
                TextField("名字", text: $draft)
                Button("儲存") { if let f = naming { Task { await tag(f, name: draft) } } }
                Button("取消", role: .cancel) {}
            }
        }
        .presentationDetents([.medium, .large])
    }

    /** A face, cropped from this photo, with who it is; its menu tags it. */
    private func faceRow(_ f: PhotoFace) -> some View {
        Menu {
            ForEach(people.filter { $0.id != f.person }) { p in
                Button(p.name) { Task { await tag(f, person: p) } }
            }
            Divider()
            Button("新名字…", systemImage: "plus") { draft = ""; naming = f }
        } label: {
            HStack(spacing: 12) {
                FaceCrop(asset: asset, face: f).frame(width: 40, height: 40).clipShape(.circle)
                Text((f.name ?? "").isEmpty ? "未命名" : f.name ?? "").foregroundStyle((f.name ?? "").isEmpty ? .secondary : .primary)
                Spacer()
                Image(systemName: "chevron.up.chevron.down").font(.footnote).foregroundStyle(.tertiary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func load() async {
        guard !asset.isLocal else { return }
        info = try? await Api.photoInfo(asset.id)
        if !(info?.faces ?? []).isEmpty {
            people = ((try? await Api.people())?.people ?? []).filter { !$0.name.isEmpty && !$0.hidden }.sorted { $0.name < $1.name }
        }
    }

    /**
     * As on the web: a known person takes the face; a new name renames the face's still-unnamed group,
     * or starts a new person for a face that belonged to someone named.
     */
    private func tag(_ f: PhotoFace, person: Person? = nil, name: String = "") async {
        let n = name.trimmingCharacters(in: .whitespaces)
        let known = person ?? people.first { $0.name == n }
        guard known != nil || !n.isEmpty else { return }
        await attempt {
            if let known { try await Api.assignFace(f.id, person: known.id) }
            else if let p = f.person, (f.name ?? "").isEmpty { try await Api.renamePerson(p, n) }
            else { try await Api.assignFace(f.id, name: n) }
            info = try await Api.photoInfo(asset.id)
            Toast.shared.show("已更新人物")
        }
    }
}

/** One face cut out of a photo's thumbnail by its box (x, y, w, h as fractions), with some room around it. */
private struct FaceCrop: View {
    let asset: Asset
    let face: PhotoFace
    var body: some View {
        GeometryReader { g in
            if let b = face.box, b.count == 4, b[2] > 0, b[3] > 0 {
                let side = g.size.width
                let aspect = max(asset.aspect, 0.01)
                let w = side / (max(b[2], b[3] / aspect) * 1.6) // the image's shown width
                let h = w / aspect
                let dx = w / 2 - (b[0] + b[2] / 2) * w
                let dy = h / 2 - (b[1] + b[3] / 2) * h
                RemoteImage(url: Api.thumbURL(asset.id))
                    .frame(width: w, height: h)
                    .offset(x: dx, y: dy)
                    .frame(width: side, height: side)
            } else if let p = face.person {
                RemoteImage(url: Api.faceURL(p), maxPixel: 128)
            } else {
                Image(systemName: "person.crop.circle.fill").resizable().foregroundStyle(.secondary)
            }
        }
        .clipped()
    }
}

/** Adds [ids] to an album, or to a new one. */
struct AlbumPicker: View {
    let ids: [String]
    @Environment(\.dismiss) private var dismiss
    @State private var albums: [Album] = []
    @State private var naming = false
    @State private var name = ""

    var body: some View {
        NavigationStack {
            List {
                Button { naming = true } label: { Label("新相簿", systemImage: "plus") }
                ForEach(albums.filter(\.mine)) { a in
                    Button { Task { await add(a.id) } } label: {
                        HStack {
                            RemoteImage(url: a.coverId.flatMap(Api.thumbURL)).frame(width: 44, height: 44).clipShape(.rect(cornerRadius: 10))
                            VStack(alignment: .leading) { Text(a.name); Text("\(a.count) 項").font(.caption).foregroundStyle(.secondary) }
                        }
                    }.foregroundStyle(.primary)
                }
            }
            .navigationTitle("加入相簿")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
            .task { await attempt { albums = try await Api.albums() } }
            .alert("新相簿", isPresented: $naming) {
                TextField("相簿名稱", text: $name)
                Button("建立") { Task { await attempt { let id = try await Api.createAlbum(name); await add(id) } } }
                Button("取消", role: .cancel) {}
            }
        }
    }

    private func add(_ id: String) async {
        await attempt {
            try await Api.addToAlbum(id, ids)
            Toast.shared.show("已加入相簿")
            dismiss()
        }
    }
}
