import SwiftUI

/** "N 年前的今天" and trips, loaded once a day; the story player reads them from here. */
@Observable final class Memories {
    static let shared = Memories()
    var list: [Memory] = []
    /** The memory the story player shows, nil while it is closed. */
    var open: Int? { didSet { if open == nil { playing = nil } } }
    /** A one-off story (an album's slideshow, a person's photos) played instead of [list]. */
    private(set) var playing: [Memory]?
    private var loadedDay: Date?

    /** What the story player steps through. */
    var stories: [Memory] { playing ?? list }

    /** Plays [assets] as a full-screen story, as the web's 播放. */
    func play(title: String, subtitle: String, _ assets: [Asset]) {
        guard !assets.isEmpty else { return }
        playing = [Memory(kind: "play", title: title, subtitle: subtitle, assets: assets)]
        open = 0
    }

    func load() async {
        let today = Calendar.current.startOfDay(for: .now)
        guard loadedDay != today, let all = try? await Api.memories() else { return }
        list = all.filter { !($0.assets ?? []).isEmpty }
        loadedDay = today
    }

    func reset() { list = []; open = nil; loadedDay = nil }
}

/** One big card per memory, swiped sideways with the next one peeking in. */
struct MemoriesStrip: View {
    @State private var memories = Memories.shared

    var body: some View {
        if !memories.list.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("回憶").font(.title2.bold()).padding(.horizontal, 16)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 10) {
                        ForEach(memories.list.indices, id: \.self) { i in
                            Button { memories.open = i } label: { MemoryCard(memory: memories.list[i]) }
                                .buttonStyle(.plain)
                                .containerRelativeFrame(.horizontal) { w, _ in memories.list.count > 1 ? w - 60 : w - 32 }
                        }
                    }
                    .scrollTargetLayout()
                }
                .contentMargins(.horizontal, 16, for: .scrollContent)
                .scrollTargetBehavior(.viewAligned)
            }
            .padding(.top, 24).padding(.bottom, 12)
        }
    }
}

private struct MemoryCard: View {
    let memory: Memory
    var body: some View {
        let assets = memory.assets ?? []
        let cover = assets.first { !$0.isVideo } ?? assets.first
        RemoteImage(url: cover.flatMap { Api.thumbURL($0.id) }, maxPixel: 1024)
            .overlay { LinearGradient(stops: [.init(color: .clear, location: 0.4), .init(color: .black.opacity(0.7), location: 1)], startPoint: .top, endPoint: .bottom) }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(memory.title).font(.title.bold()).lineLimit(1)
                    Text("\(memory.subtitle) · \(assets.count) 項").font(.subheadline).opacity(0.85).lineLimit(1)
                }
                .foregroundStyle(.white).padding(.leading, 18).padding(.trailing, 72).padding(.bottom, 16)
            }
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: "play.fill").font(.title3).foregroundStyle(.white)
                    .frame(width: 44, height: 44).glassBackground()
                    .padding(14)
            }
            .frame(height: 232)
            .clipShape(.rect(cornerRadius: 22))
            .contentShape(.rect)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(memory.title)，\(memory.subtitle)")
            .accessibilityAddTraits(.isButton)
    }
}

private let slideSeconds = 4.5

/**
 * Full-screen story: photos advance on their own with a slow zoom, segments on top show progress.
 * Tap right/left for next/previous, hold to pause, swipe down to close.
 */
struct StoryScreen: View {
    @State private var memories = Memories.shared
    @State private var mi: Int
    @State private var pi = 0
    @State private var progress = 0.0
    @State private var paused = false
    @State private var sharing = false
    /** Kept from when the story opened, so it doesn't switch while the cover slides away. */
    @State private var list: [Memory]
    @Environment(\.dismiss) private var dismiss

    init(start: Int) {
        _mi = State(initialValue: start)
        _list = State(initialValue: Memories.shared.stories)
    }

    var body: some View {
        if let m = list[safe: mi] {
            let photos = Array(((m.assets ?? []).filter { !$0.isVideo }.isEmpty ? m.assets ?? [] : (m.assets ?? []).filter { !$0.isVideo }).prefix(30))
            let a = photos[min(pi, photos.count - 1)]
            GeometryReader { g in
                ZStack {
                    Color.black
                    // Each slide cross-fades in and zooms slowly while it shows.
                    StorySlide(asset: a, zoom: 1 + 0.08 * progress)
                        .id(a.id)
                        .transition(.opacity.animation(.easeInOut(duration: 0.6)))
                    VStack(spacing: 0) {
                        LinearGradient(colors: [.black.opacity(0.6), .clear], startPoint: .top, endPoint: .bottom).frame(height: 200)
                        Spacer()
                        LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom).frame(height: 240)
                    }
                    .allowsHitTesting(false)
                }
                .frame(width: g.size.width, height: g.size.height)
                .contentShape(.rect)
                .onTapGesture { p in if p.x > g.size.width * 0.3 { next(photos.count) } else { prev() } }
                .onLongPressGesture(minimumDuration: 0.25) {} onPressingChanged: { paused = $0 }
                .simultaneousGesture(DragGesture(minimumDistance: 30).onEnded { v in if v.translation.height > 80 { dismiss() } })
            }
            .ignoresSafeArea()
            .overlay(alignment: .top) { topBar(m, photos.count) }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(m.title).font(.largeTitle.weight(.semibold))
                    Text(m.subtitle).font(.title3).opacity(0.85)
                }
                .foregroundStyle(.white).padding(.horizontal, 20).padding(.bottom, 28)
                .id(mi).transition(.opacity)
                .allowsHitTesting(false)
            }
            #if os(iOS)
            .statusBarHidden()
            #endif
            .preferredColorScheme(.dark)
            .task(id: "\(mi)-\(pi)-\(paused)") { await run(photos.count) }
            .confirmationDialog("分享這段回憶", isPresented: $sharing, titleVisibility: .visible) {
                Button("永久") { Task { await share(m, 0) } }
                Button("7 天") { Task { await share(m, 7) } }
                Button("30 天") { Task { await share(m, 30) } }
                Button("取消", role: .cancel) {}
            }
        } else {
            Color.black.onAppear { dismiss() }
        }
    }

    private func topBar(_ m: Memory, _ count: Int) -> some View {
        VStack(spacing: 6) {
            HStack(spacing: 3) {
                ForEach(0..<count, id: \.self) { i in
                    Capsule().fill(.white.opacity(0.35))
                        .overlay(alignment: .leading) {
                            GeometryReader { g in Capsule().fill(.white).frame(width: g.size.width * (i < pi ? 1 : i == pi ? progress : 0)) }
                        }
                        .frame(height: 3)
                }
            }
            HStack(spacing: 20) {
                Spacer()
                Button { sharing = true } label: { Image(systemName: "link") }.accessibilityLabel("分享這段回憶")
                Button {
                    let all = m.assets ?? []
                    memories.open = nil
                    // The viewer can only cover the app once the story has gone.
                    Task { try? await Task.sleep(for: .milliseconds(500)); openViewer(all, 0) }
                } label: { Image(systemName: "square.grid.2x2") }.accessibilityLabel("查看所有相片")
                Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel("關閉")
            }
            .font(.title3).imageScale(.large).foregroundStyle(.white).buttonStyle(.plain)
            .padding(.trailing, 8)
            .frame(height: 44)
        }
        .padding(.horizontal, 12).padding(.top, 8)
    }

    /** Fills the bar and moves on; a pause keeps where it got to. */
    private func run(_ count: Int) async {
        guard !paused else { return }
        let start = Date.now, from = progress
        while progress < 1 {
            try? await Task.sleep(for: .milliseconds(33))
            if Task.isCancelled { return }
            progress = min(from + Date.now.timeIntervalSince(start) / slideSeconds, 1)
        }
        next(count)
    }

    private func next(_ count: Int) {
        if pi < count - 1 { go(mi, pi + 1) }
        else if mi < list.count - 1 { go(mi + 1, 0) }
        else { dismiss() }
    }

    private func prev() {
        if pi > 0 { go(mi, pi - 1) } else if mi > 0 { go(mi - 1, 0) } else { go(mi, 0) }
    }

    private func go(_ m: Int, _ p: Int) {
        withAnimation(.easeInOut(duration: 0.6)) { mi = m; pi = p }
        progress = 0
    }

    private func share(_ m: Memory, _ days: Int) async {
        await attempt { if let u = try await Api.createShare(ids: (m.assets ?? []).map(\.id), title: m.title, days: days) { presentShare([u]) } }
    }
}

private struct StorySlide: View {
    let asset: Asset
    let zoom: Double
    @State private var image: CGImage?
    var body: some View {
        GeometryReader { g in
            ZStack {
                if let image {
                    Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fill)
                        .frame(width: g.size.width, height: g.size.height)
                        .scaleEffect(zoom)
                        .clipped()
                }
            }
        }
        .task(id: asset.id) {
            if let u = Api.thumbURL(asset.id) { image = await ImageStore.shared.image(u) }
            if let u = Api.originalURL(asset.id), let full = await ImageStore.shared.image(u, maxPixel: 2048, disk: false) { image = full }
        }
    }
}

extension View {
    func storyCover() -> some View { modifier(StoryCover()) }

    /** A glass capsule, for a label floating in the bar. */
    @ViewBuilder func glassCapsule() -> some View {
        if #available(iOS 26, macOS 26, *) { glassEffect(.regular, in: .capsule) } else { background(.ultraThinMaterial, in: .capsule) }
    }

    /** Liquid Glass where the system has it, a material circle before that. */
    @ViewBuilder func glassBackground() -> some View {
        if #available(iOS 26, macOS 26, *) { glassEffect(.regular, in: .circle) } else { background(.ultraThinMaterial, in: .circle) }
    }
}

private struct StoryCover: ViewModifier {
    @State private var memories = Memories.shared
    func body(content: Content) -> some View {
        let shown = Binding(get: { memories.open != nil }, set: { if !$0 { memories.open = nil } })
        #if os(iOS)
        content.fullScreenCover(isPresented: shown) { StoryScreen(start: memories.open ?? 0) }
        #else
        content.sheet(isPresented: shown) { StoryScreen(start: memories.open ?? 0).frame(minWidth: 700, minHeight: 800) }
        #endif
    }
}
