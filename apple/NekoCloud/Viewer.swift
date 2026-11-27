import SwiftUI
import AVKit
import MapKit

/** Full-screen photos: swipe between them, pinch or double-tap to zoom, play videos. Always dark. */
struct ViewerScreen: View {
    @State private var v = Viewer.shared
    @State private var marks = Marks.shared
    @State private var position: String?
    @State private var chrome = true
    @State private var zoomed = false
    @State private var confirm = false
    @State private var info = false
    @State private var picking = false
    @State private var sharing = false
    @State private var playingMotion = false
    @State private var editing: Asset?

    private var current: Asset? { v.list.first { $0.id == position } ?? v.list[safe: v.index] }

    var body: some View {
        NavigationStack {
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(v.list) { a in
                        Group {
                            if a.isVideo { VideoPage(asset: a, active: a.id == position) }
                            else if playingMotion && a.id == position, let url = Api.motionURL(a.id) { ClipPlayer(url: url) { playingMotion = false } }
                            else { ZoomImage(asset: a, zoomed: a.id == position ? $zoomed : .constant(false)) }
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
            .scrollDisabled(zoomed)
            .ignoresSafeArea()
            // As in Photos: the page colour with the bars, black when they are hidden.
            .background((chrome ? Color.page : .black).ignoresSafeArea())
            .onChange(of: position) { zoomed = false; playingMotion = false; v.current = position }
            .safeAreaInset(edge: .bottom) { if chrome && v.list.count > 1 { Filmstrip(list: v.list, position: $position) } }
            .toolbar { if let a = current { toolbar(a) } }
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(chrome ? .visible : .hidden, for: .navigationBar, .bottomBar)
            .statusBarHidden(!chrome)
            #endif
        }
        // As in Photos, the bar buttons take the label colour rather than the accent.
        .tint(.primary)
        .onAppear { position = v.list[safe: v.index]?.id }
        .task { await marks.loadRoles() }
        #if os(macOS)
        .onKeyPress(.leftArrow) { step(-1); return .handled }
        .onKeyPress(.rightArrow) { step(1); return .handled }
        #endif
        .sheet(isPresented: $info) { if let a = current { InfoSheet(asset: a) } }
        .sheet(isPresented: $picking) { if let a = current { AlbumPicker(ids: [a.id]) } }
        .editorCover($editing)
        .confirmationDialog(current?.deletedAt != nil ? "永久刪除這個項目？" : "刪除這個項目？", isPresented: $confirm, titleVisibility: .visible) {
            Button(current?.deletedAt != nil ? "永久刪除" : "刪除", role: .destructive) { if let a = current { Task { await delete(a) } } }
            Button("取消", role: .cancel) {}
        } message: {
            Text(current?.deletedAt != nil ? "檔案會從 NAS 上移除，無法復原。" : "會移到「最近刪除」，之後可以還原。")
        }
    }

    private func close() { v.open = false }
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
                if a.deletedAt == nil {
                    Button("加入相簿", systemImage: "rectangle.stack.badge.plus") { picking = true }
                }
                if a.motion == true && !a.isVideo {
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
                    Button("永久刪除", role: .destructive) { confirm = true }
                }
            } else {
                Button { Task { await share(a) } } label: { Image(systemName: "square.and.arrow.up") }.accessibilityLabel("分享").disabled(sharing)
                Spacer()
                let fav = marks.favs.contains(a.id)
                Button { Task { await marks.toggleFav(a.id) } } label: { Image(systemName: fav ? "heart.fill" : "heart") }.accessibilityLabel(fav ? "取消我的最愛" : "加入我的最愛")
                Button { info = true } label: { Image(systemName: "info.circle") }.accessibilityLabel("資訊")
                if marks.canWrite(a) && !a.isVideo {
                    Button { editing = a } label: { Image(systemName: "slider.horizontal.3") }.accessibilityLabel("編輯")
                }
                Spacer()
                if marks.canWrite(a) {
                    Button { confirm = true } label: { Image(systemName: "trash") }.accessibilityLabel("刪除")
                }
            }
        }
    }

    private func remove(_ a: Asset) {
        v.onRemove?(a)
        guard let i = v.list.firstIndex(of: a) else { return }
        v.list.remove(at: i)
        if v.list.isEmpty { close() } else { position = v.list[min(i, v.list.count - 1)].id }
    }

    private func delete(_ a: Asset) async {
        await attempt {
            try await Api.deletePhoto(a.id, permanent: a.deletedAt != nil)
            marks.deleted.insert(a.id)
            remove(a)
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
        guard let url = Api.originalURL(a.id) else { return }
        sharing = true; defer { sharing = false }
        await attempt { presentShare([try await Api.download(url, name: a.name)]) }
    }
}

extension Array { subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil } }

private let stripH: CGFloat = 52, stripW: CGFloat = 34, stripGap: CGFloat = 6, openGap: CGFloat = 8

/**
 * The thumbnail strip, as on Android: drag it to scrub (the big photo follows the thumb in the middle, with a tick
 * per photo), tap one to go there. While it moves every thumb is a narrow sliver; once it settles the middle one
 * springs open to the photo's own shape, pushing its neighbours aside.
 */
private struct Filmstrip: View {
    let list: [Asset]
    @Binding var position: String?
    /** The thumb under the middle of the strip, kept up to date by the scroll view while it moves. */
    @State private var centered: String?
    @State private var open: String?
    @State private var dragging = false
    @State private var width: CGFloat = 400

    var body: some View {
        // Every thumb keeps a sliver's slot so the layout never changes and snapping centres exactly; the open one
        // is drawn wider than its slot and its neighbours are shifted aside to make room.
        let openAt = dragging ? nil : list.firstIndex { $0.id == open }
        let push = openAt.map { (openWidth(list[$0]) - stripW) / 2 + openGap } ?? 0
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: stripGap) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { i, a in
                        RemoteImage(url: Api.thumbURL(a.id), maxPixel: 160)
                            .frame(width: i == openAt ? openWidth(a) : stripW, height: stripH)
                            .clipShape(.rect(cornerRadius: 4))
                            .frame(width: stripW)
                            .offset(x: openAt.map { i < $0 ? -push : i > $0 ? push : 0 } ?? 0)
                            .contentShape(.rect)
                            .onTapGesture { position = a.id }
                    }
                }
                .scrollTargetLayout()
            }
            .scrollIndicators(.hidden)
            .scrollPosition(id: $centered, anchor: .center)
            .scrollTargetBehavior(.viewAligned)
            .contentMargins(.horizontal, (width - stripW) / 2, for: .scrollContent)
            .frame(height: stripH)
            .padding(.vertical, 8)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .onScrollPhaseChange { _, phase in
                let moving = phase == .tracking || phase == .interacting || phase == .decelerating
                if moving && !dragging { withAnimation(.easeOut(duration: 0.2)) { dragging = true } }
                if phase == .idle && dragging { dragging = false; reveal(proxy) }
            }
            .onChange(of: centered) {
                if dragging, let centered, centered != position { position = centered }
            }
            .sensoryFeedback(.selection, trigger: centered) { _, _ in dragging }
            .onChange(of: position, initial: true) { if !dragging { reveal(proxy) } }
        }
    }

    /** Springs the current thumb open under the middle of the strip. */
    private func reveal(_ proxy: ScrollViewProxy) {
        withAnimation(.spring(response: 0.4, dampingFraction: 0.5)) {
            open = position
            if let position { proxy.scrollTo(position, anchor: .center) }
        }
    }

    /** The open thumb takes the photo's shape, between a sliver and twice as wide as tall. */
    private func openWidth(_ a: Asset) -> CGFloat {
        guard let w = a.width, let h = a.height, w > 0, h > 0 else { return stripH }
        return min(max(stripH * CGFloat(w) / CGFloat(h), stripW), stripH * 2)
    }
}

/** The thumbnail at once, then the original; pinch, double-tap and drag (kept inside the photo's edges). */
private struct ZoomImage: View {
    let asset: Asset
    @Binding var zoomed: Bool
    @State private var thumb: CGImage?
    @State private var full: CGImage?
    @State private var scale = 1.0
    @State private var base = 1.0
    @State private var offset = CGSize.zero
    @State private var start = CGSize.zero

    var body: some View {
        GeometryReader { g in
            let img = full ?? thumb
            ZStack {
                if let img {
                    Image(decorative: img, scale: 1).resizable().aspectRatio(contentMode: .fit)
                        .scaleEffect(scale).offset(offset)
                } else {
                    ProgressView().tint(.white)
                }
            }
            .frame(width: g.size.width, height: g.size.height)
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
        .task(id: asset.id) {
            if let u = Api.thumbURL(asset.id) { thumb = await ImageStore.shared.image(u) }
            if let u = Api.originalURL(asset.id) { full = await ImageStore.shared.image(u, maxPixel: 4096, disk: false) }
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
            RemoteImage(url: Api.thumbURL(asset.id), fit: true).background(Color.black)
            if let player { VideoPlayer(player: player) }
        }
        .onChange(of: active, initial: true) {
            if active {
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
    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("名稱", value: asset.name)
                    LabeledContent("在 NAS 上的位置", value: asset.folder.isEmpty ? "（根目錄）" : asset.folder)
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
            }
            .navigationTitle("資訊")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
        }
        .presentationDetents([.medium, .large])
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
