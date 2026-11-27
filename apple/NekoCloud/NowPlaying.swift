import SwiftUI
import AVFoundation
import AVKit
import MediaPlayer

// MARK: - Mini Player (matches Apple Music floating bar)

struct MiniPlayer: View {
    /** Shrunk beside the minimized tab bar: only play/pause, as in Apple Music. */
    var compact = false
    /** Side margin. The tab bar accessory lays content out ~9pt past its visible glass, so it asks for more. */
    var inset: CGFloat = 14
    @State private var music = Music.shared
    @State private var swipe: CGFloat = 0
    @State private var titleWidth: CGFloat = 200

    var body: some View {
        if let t = music.current {
            HStack(spacing: 0) {
                CoverArt(id: t.coverId, radius: 5, maxPixel: 128)
                    .frame(width: 32, height: 32)
                    .padding(.trailing, 8)
                // Apple Music sets the artist the same size as the title, only lighter.
                VStack(alignment: .leading, spacing: 0) {
                    titleTape(t)
                    Text(t.artist)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Button { music.toggle() } label: {
                    Image(systemName: music.playing ? "pause.fill" : "play.fill")
                        .font(.title3)
                        .frame(width: 30, height: 30)
                }
                .accessibilityLabel(music.playing ? "暫停" : "播放")

                if !compact {
                    Button { music.next() } label: {
                        Image(systemName: "forward.fill")
                            .font(.title3)
                            .frame(width: 30, height: 30)
                    }
                    .padding(.leading, 14)
                    .accessibilityLabel("下一首")
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, inset)
            .contentShape(.rect)
            .onTapGesture { music.showNowPlaying = true }
            .gesture(changeSong)
            .accessibilityAction(named: "正在播放") { music.showNowPlaying = true }
            .accessibilityAction(named: "下一首") { music.next() }
            .accessibilityAction(named: "上一首") { music.previous(restart: false) }
        }
    }

    /**
     * Only the song title moves, like tape under the finger: the current one slides out and the next (or the
     * one before) follows in from the other side. Artist and artwork just change once the song does.
     */
    private func titleTape(_ t: Track) -> some View {
        let incoming = swipe < 0 ? neighbor(1) : swipe > 0 ? neighbor(-1) : nil
        return ZStack(alignment: .leading) {
            title(t.title).offset(x: swipe)
            if let incoming { title(incoming.title).offset(x: swipe + (swipe < 0 ? titleWidth : -titleWidth)) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { titleWidth = max($0, 1) }
    }

    private func title(_ s: String) -> some View {
        Text(s).font(.subheadline.weight(.semibold)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
    }

    /** The song a swipe goes to, as Music.next() and previous(restart: false) would pick it; nil when unknown. */
    private func neighbor(_ step: Int) -> Track? {
        let q = music.queue, i = music.index + step
        if let t = q[safe: i] { return t }
        if q.isEmpty { return nil }
        if step > 0 { return music.repeatMode != .off ? q.first : nil }
        return music.repeatMode == .all ? q.last : nil
    }

    /** Swipe left for the next song, right for the one before, as on Apple Music's mini player. */
    private var changeSong: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { v in
                guard abs(v.translation.width) > abs(v.translation.height) else { return }
                let dx = v.translation.width
                // With no song on that side, the title only gives a little.
                swipe = neighbor(dx < 0 ? 1 : -1) == nil ? dx * 0.25 : dx
            }
            .onEnded { v in
                let dx = v.predictedEndTranslation.width
                guard abs(v.translation.width) > abs(v.translation.height), abs(dx) > titleWidth / 2 else {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { swipe = 0 }
                    return
                }
                let forward = dx < 0
                let change = { if forward { music.next() } else { music.previous(restart: false) } }
                guard neighbor(forward ? 1 : -1) != nil else {
                    change()
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { swipe = 0 }
                    return
                }
                // Finish the slide, then swap the song under the incoming title so nothing jumps.
                withAnimation(.easeOut(duration: 0.18)) { swipe = forward ? -titleWidth : titleWidth } completion: {
                    var still = Transaction()
                    still.disablesAnimations = true
                    withTransaction(still) { change(); swipe = 0 }
                }
            }
    }
}

#if os(iOS)
/** The mini player in the tab bar's accessory, dropping to play/pause once the tab bar minimizes. */
@available(iOS 26.1, *)
struct MiniPlayerAccessory: View {
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    // 25 shows as Apple Music's ~16pt from the glass edge (measured from screenshots of both).
    var body: some View { MiniPlayer(compact: placement == .inline, inset: placement == .inline ? 14 : 25) }
}
#endif

// MARK: - Full-Page Now Playing Screen

extension View {
    /** Full-page Now Playing presentation (edge-to-edge, never a bottom sheet) on both iOS and macOS. */
    @ViewBuilder func nowPlayingCover(isPresented: Binding<Bool>) -> some View {
        #if os(iOS)
        fullScreenCover(isPresented: isPresented) {
            NowPlayingScreen()
                .presentationBackground(.clear)
        }
        #else
        ZStack {
            self
            if isPresented.wrappedValue {
                NowPlayingScreen()
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(20)
            }
        }
        .animation(.spring(response: 0.34, dampingFraction: 0.88), value: isPresented.wrappedValue)
        #endif
    }
}

struct NowPlayingScreen: View {
    enum Pane { case cover, lyrics, queue }
    private enum CoverDragAxis { case none, horizontal, vertical }

    @State private var music = Music.shared
    @State private var pane = Pane.cover
    @State private var scrub: Double?
    @State private var adding = false
    @State private var ambient = Color(red: 0.10, green: 0.16, blue: 0.12)
    @State private var drag: CGFloat = 0
    @State private var coverSwipe: CGFloat = 0
    @State private var coverAxis: CoverDragAxis = .none
    @State private var coverStageWidth: CGFloat = 390
    @State private var coverTransitioning = false

    var body: some View {
        ZStack {
            ambientBackdrop
            if let t = music.current {
                VStack(spacing: 0) {
                    #if os(iOS)
                    // Apple Music top drag grabber handle: pull down to close smoothly.
                    Capsule()
                        .fill(.white.opacity(0.32))
                        .frame(width: 56, height: 5)
                        .padding(.top, 6)
                        .padding(.bottom, pane == .cover ? 18 : 14)
                        .frame(maxWidth: .infinity)
                        .contentShape(.rect)
                        .gesture(closeDrag)

                    if pane != .cover {
                        compactTrackHeader(t)
                            .padding(.bottom, 14)
                            .contentShape(.rect)
                            .gesture(closeDrag)
                            .transition(.opacity)
                    }
                    #else
                    if pane == .cover {
                        HStack(spacing: 12) {
                            closeButton
                            Spacer(minLength: 8)
                            Text(t.album.isEmpty ? "正在播放" : t.album)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.75))
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            Color.clear.frame(width: 36, height: 36)
                        }
                        .padding(.top, 8)
                        .padding(.bottom, 12)
                    } else {
                        HStack(spacing: 12) {
                            closeButton
                            compactTrackHeader(t)
                        }
                        .padding(.top, 8)
                        .padding(.bottom, 14)
                        .transition(.opacity)
                    }
                    #endif

                    // Main content area: Cover OR Lyrics OR Up Next Queue
                    Group {
                        switch pane {
                        case .cover:
                            coverHero(t)
                        case .lyrics:
                            LyricsPane()
                        case .queue:
                            UpNextPane()
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    // Bottom player controls stack (shared cleanly across all 3 panes)
                    VStack(spacing: 18) {
                        if pane == .cover {
                            largeTrackHeader(t)
                                .padding(.top, 8)
                        }

                        scrubberSection(t)
                        transportControls
                        volumeBar
                        bottomModeBar
                    }
                    .padding(.top, 10)
                    .padding(.bottom, 10)
                }
                .padding(.horizontal, 26)
                #if os(macOS)
                .frame(maxWidth: 520)
                #endif
                .task(id: t.coverId) {
                    ambient = await MusicCache.shared.ambientColor(for: t.coverId)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Strictly clips the blurred ambient backdrop inside the playback page bounds (never leaks onto pages behind it).
        .mask { RoundedRectangle(cornerRadius: drag > 0 ? 55 : 0, style: .continuous).ignoresSafeArea() }
        .offset(y: drag)
        .preferredColorScheme(.dark)
        .onAppear { drag = 0 }
        .sheet(isPresented: $adding) {
            if let t = music.current { PlaylistPicker(trackIds: [t.id]) }
        }
        .onChange(of: music.current == nil) {
            if music.current == nil { music.showNowPlaying = false }
        }
    }

    #if os(iOS)
    /** Pull down from the grabber handle, header, or cover to dismiss smoothly like Apple Music. */
    private var closeDrag: some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .onChanged { drag = max(0, $0.translation.height) }
            .onEnded { v in
                if v.translation.height > 140 || v.predictedEndTranslation.height > 420 {
                    music.showNowPlaying = false
                } else {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { drag = 0 }
                }
            }
    }
    #else
    private var closeButton: some View {
        Button { music.showNowPlaying = false } label: {
            Image(systemName: "chevron.down")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background(.white.opacity(0.14), in: .circle)
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.escape, modifiers: [])
        .accessibilityLabel("關閉")
    }
    #endif

    // MARK: - Ambient Blurred Artwork Background

    private var ambientBackdrop: some View {
        GeometryReader { g in
            ZStack {
                Color.black
                if let coverId = music.current?.coverId, let url = Api.coverURL(coverId) {
                    RemoteImage(url: url, maxPixel: 256)
                        .frame(width: g.size.width, height: g.size.height)
                        .scaleEffect(1.8)
                        .blur(radius: 72)
                        .saturation(1.35)
                        .opacity(0.68)
                        .animation(.easeInOut(duration: 0.7), value: coverId)
                }
                LinearGradient(
                    colors: [ambient.opacity(0.45), .black.opacity(0.55), .black.opacity(0.72)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .frame(width: g.size.width, height: g.size.height)
            .clipped()
        }
        .ignoresSafeArea()
    }

    // MARK: - Cover Hero & Track Headers

    /** Adjacent track for horizontal cover swiping, matching Music.next() / previous(restart: false). */
    private func coverNeighbor(_ step: Int) -> Track? {
        let q = music.queue, i = music.index + step
        if let t = q[safe: i] { return t }
        if q.isEmpty { return nil }
        if step > 0 { return music.repeatMode != .off ? q.first : nil }
        return music.repeatMode == .all ? q.last : nil
    }

    private func coverHero(_ t: Track) -> some View {
        let pageStride = max(coverStageWidth, 320)
        let incoming = coverSwipe < 0 ? coverNeighbor(1) : coverSwipe > 0 ? coverNeighbor(-1) : nil
        let progress = min(abs(coverSwipe) / pageStride, 1.0)
        let playScale: CGFloat = music.playing ? 1.0 : 0.84
        let currentScale = playScale * (1.0 - 0.08 * progress)
        let incomingScale = playScale * (0.90 + 0.10 * progress)

        return GeometryReader { g in
            let side = min(max(g.size.width - 52, 180), min(g.size.height, 340))
            ZStack {
                if let incoming {
                    CoverArt(id: incoming.coverId, radius: 14, maxPixel: 1200)
                        .frame(width: side, height: side)
                        .shadow(color: .black.opacity(0.42 * (0.5 + 0.5 * progress)), radius: 26, y: 14)
                        .scaleEffect(incomingScale)
                        .opacity(0.65 + 0.35 * progress)
                        .offset(x: coverSwipe + (coverSwipe < 0 ? pageStride : -pageStride))
                        .id("incoming-\(incoming.id)")
                }

                CoverArt(id: t.coverId, radius: 14, maxPixel: 1200)
                    .frame(width: side, height: side)
                    .shadow(color: .black.opacity(0.42 * (1.0 - 0.3 * progress)), radius: 26, y: 14)
                    .scaleEffect(currentScale)
                    .opacity(1.0 - 0.22 * progress)
                    .offset(x: coverSwipe)
                    .animation(.spring(response: 0.45, dampingFraction: 0.78), value: music.playing)
                    .id("current-\(t.id)")
            }
            .frame(width: g.size.width, height: g.size.height)
            .onAppear { coverStageWidth = g.size.width }
            .onChange(of: g.size.width) { _, w in if w > 0 { coverStageWidth = w } }
        }
        // Extend to true screen edges so swiped artwork glides smoothly edge-to-edge without clipping shadows.
        .padding(.horizontal, -26)
        .contentShape(.rect)
        .gesture(coverSwipeOrDismissGesture)
        .task(id: t.id) {
            // Pre-warm adjacent covers in RAM so swiping to another album renders on frame 0.
            for step in [-1, 1] {
                if let id = coverNeighbor(step)?.coverId, let url = Api.coverURL(id) {
                    _ = await ImageStore.shared.image(url, maxPixel: 1200)
                }
            }
        }
    }

    /** Unified directional gesture: horizontal swipes change songs smoothly; downward drag dismisses on iOS. */
    private var coverSwipeOrDismissGesture: some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .onChanged { v in
                guard !coverTransitioning else { return }
                let dx = v.translation.width
                let dy = v.translation.height
                if coverAxis == .none {
                    if abs(dx) >= abs(dy) {
                        coverAxis = .horizontal
                    } else {
                        #if os(iOS)
                        coverAxis = .vertical
                        #else
                        coverAxis = .horizontal
                        #endif
                    }
                }
                switch coverAxis {
                case .horizontal:
                    let hasNeighbor = coverNeighbor(dx < 0 ? 1 : -1) != nil
                    coverSwipe = hasNeighbor ? dx : dx * 0.24
                case .vertical:
                    #if os(iOS)
                    drag = max(0, dy)
                    #endif
                case .none:
                    break
                }
            }
            .onEnded { v in
                let axis = coverAxis
                coverAxis = .none
                switch axis {
                case .vertical:
                    #if os(iOS)
                    if v.translation.height > 140 || v.predictedEndTranslation.height > 420 {
                        music.showNowPlaying = false
                    } else {
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { drag = 0 }
                    }
                    #endif
                case .horizontal:
                    guard !coverTransitioning else { return }
                    let stride = max(coverStageWidth, 320)
                    let dx = v.translation.width
                    let predicted = v.predictedEndTranslation.width
                    let commit = abs(dx) > stride * 0.26 || abs(predicted) > stride * 0.45
                    let forward = (abs(predicted) > abs(dx) ? predicted : dx) < 0

                    guard commit, coverNeighbor(forward ? 1 : -1) != nil else {
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) { coverSwipe = 0 }
                        return
                    }

                    #if os(iOS)
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    #endif
                    coverTransitioning = true
                    withAnimation(.easeOut(duration: 0.22)) {
                        coverSwipe = forward ? -stride : stride
                    } completion: {
                        var still = Transaction()
                        still.disablesAnimations = true
                        withTransaction(still) {
                            if forward {
                                music.next()
                            } else {
                                music.previous(restart: false)
                            }
                            coverSwipe = 0
                        }
                        coverTransitioning = false
                    }
                case .none:
                    break
                }
            }
    }

    private func compactTrackHeader(_ t: Track) -> some View {
        HStack(spacing: 12) {
            Button {
                withAnimation(.spring(duration: 0.35)) { pane = .cover }
            } label: {
                CoverArt(id: t.coverId, radius: 8, maxPixel: 200)
                    .frame(width: 52, height: 52)
                    .shadow(color: .black.opacity(0.3), radius: 6, y: 2)
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 2) {
                Text(t.title)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(t.artist)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.65))
                    .lineLimit(1)
            }

            Spacer(minLength: 8)
            trackActionButtons(t)
        }
    }

    private func largeTrackHeader(_ t: Track) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(t.title)
                    .font(.title3.bold())
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(t.artist)
                    .font(.body)
                    .foregroundStyle(.white.opacity(0.68))
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            trackActionButtons(t)
        }
    }

    private func trackActionButtons(_ t: Track) -> some View {
        let fav = music.favs.contains(t.id)
        return HStack(spacing: 12) {
            Button { Task { await music.toggleFav(t.id) } } label: {
                Image(systemName: fav ? "star.fill" : "star")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(.white.opacity(0.14), in: .circle)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(fav ? "取消喜好項目" : "加入喜好項目")

            Menu {
                Button(fav ? "取消喜好項目" : "加入喜好項目", systemImage: fav ? "star.slash" : "star") {
                    Task { await music.toggleFav(t.id) }
                }
                Button("加入播放清單", systemImage: "text.badge.plus") { adding = true }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(.white.opacity(0.14), in: .circle)
            }
            .accessibilityLabel("更多")
        }
    }

    // MARK: - Apple Music Thin Pill Scrubber + Lossless Badge (IMG_2884 & IMG_2885)

    private func scrubberSection(_ t: Track) -> some View {
        let dur = max(music.duration, 1)
        let at = scrub ?? music.elapsed
        let lossless = losslessLabel(codec: t.codec, bitDepth: t.bitDepth, sampleRate: t.sampleRate)
        let badge = lossless ?? (t.codec.isEmpty ? nil : t.codec)

        return VStack(spacing: 8) {
            AppleMusicBar(
                value: Binding(get: { at / dur }, set: { scrub = $0 * dur }),
                onEnd: {
                    if let s = scrub { music.seek(to: s); scrub = nil }
                }
            )

            HStack {
                Text(fmtDuration(Int64(at * 1000)))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.55))
                Spacer()
                if let badge {
                    HStack(spacing: 4) {
                        if lossless != nil {
                            Image(systemName: "waveform")
                                .font(.caption2.weight(.semibold))
                        }
                        Text(badge)
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(.white.opacity(0.78))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.white.opacity(0.12), in: .rect(cornerRadius: 6))
                }
                Spacer()
                Text("-" + fmtDuration(Int64(max(dur - at, 0) * 1000)))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.55))
            }
        }
    }

    // MARK: - Transport Controls

    private var transportControls: some View {
        HStack(spacing: 54) {
            Button { music.previous() } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(.white)
            }
            .accessibilityLabel("上一首")

            Button { music.toggle() } label: {
                Image(systemName: music.playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 46))
                    .foregroundStyle(.white)
                    .frame(width: 56, height: 50)
            }
            .accessibilityLabel(music.playing ? "暫停" : "播放")

            Button { music.next() } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(.white)
            }
            .accessibilityLabel("下一首")
        }
        .buttonStyle(.plain)
        .contentTransition(.symbolEffect(.replace))
        .padding(.vertical, 4)
    }

    // MARK: - Volume Bar & Bottom 3-Button Bar (Lyrics / AirPlay / Queue)

    private var volumeBar: some View {
        HStack(spacing: 12) {
            Image(systemName: "speaker.fill")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.55))
            SystemVolumeBar()
                .frame(height: 22)
            Image(systemName: "speaker.wave.3.fill")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.55))
        }
    }

    private var bottomModeBar: some View {
        HStack {
            bottomToggle(icon: "quote.bubble", label: "歌詞", active: pane == .lyrics) {
                withAnimation(.spring(duration: 0.35)) { pane = pane == .lyrics ? .cover : .lyrics }
            }
            Spacer()
            AirPlayRouteButton()
                .frame(width: 38, height: 38)
            Spacer()
            bottomToggle(icon: "list.bullet", label: "待播清單", active: pane == .queue) {
                withAnimation(.spring(duration: 0.35)) { pane = pane == .queue ? .cover : .queue }
            }
        }
        .padding(.horizontal, 26)
        .padding(.top, 2)
    }

    private func bottomToggle(icon: String, label: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(active ? Color.black : Color.white.opacity(0.75))
                .frame(width: 38, height: 38)
                .background(active ? Color.white.opacity(0.78) : Color.clear, in: .circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

// MARK: - Sleek Capsule Scrubber Bar

private struct AppleMusicBar: View {
    @Binding var value: Double
    var onEnd: () -> Void = {}
    @State private var dragging = false

    var body: some View {
        GeometryReader { g in
            let clamped = min(max(value, 0), 1)
            let h: CGFloat = dragging ? 11 : 7
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.white.opacity(0.22))
                    .frame(height: h)
                Capsule()
                    .fill(.white.opacity(dragging ? 0.95 : 0.78))
                    .frame(width: max(h, g.size.width * clamped), height: h)
            }
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        if !dragging { withAnimation(.easeOut(duration: 0.15)) { dragging = true } }
                        value = min(max(v.location.x / max(g.size.width, 1), 0), 1)
                    }
                    .onEnded { _ in
                        withAnimation(.easeOut(duration: 0.15)) { dragging = false }
                        onEnd()
                    }
            )
        }
        .frame(height: 18)
    }
}

// MARK: - Native AirPlay Route Picker (IMG_2886)

private struct AirPlayRouteButton: View {
    var body: some View {
        #if os(iOS)
        IOSAirPlayPicker()
        #else
        Image(systemName: "airplayaudio")
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(.white.opacity(0.75))
        #endif
    }
}

#if os(iOS)
private struct IOSAirPlayPicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.tintColor = UIColor.white.withAlphaComponent(0.75)
        v.activeTintColor = UIColor.white
        v.prioritizesVideoDevices = false
        return v
    }
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
#endif

// MARK: - System Volume Bar (controls iPhone hardware volume cleanly on iOS)

private struct SystemVolumeBar: View {
    #if os(iOS)
    @State private var volume: Double = Double(AVAudioSession.sharedInstance().outputVolume)
    @State private var volumeSlider: UISlider?

    var body: some View {
        ZStack {
            HiddenVolumeBridge { slider in volumeSlider = slider }
                .frame(width: 1, height: 1)
                .opacity(0.001)
            AppleMusicBar(
                value: Binding(
                    get: { volume },
                    set: { next in
                        volume = next
                        volumeSlider?.value = Float(next)
                    }
                )
            )
        }
        .onAppear {
            volume = Double(AVAudioSession.sharedInstance().outputVolume)
        }
    }
    #else
    @State private var volume = 0.75
    var body: some View {
        AppleMusicBar(value: $volume)
    }
    #endif
}

#if os(iOS)
private struct HiddenVolumeBridge: UIViewRepresentable {
    let onSlider: (UISlider) -> Void
    func makeUIView(context: Context) -> MPVolumeView {
        let v = MPVolumeView(frame: .zero)
        v.alpha = 0.01
        if let s = v.subviews.compactMap({ $0 as? UISlider }).first {
            Task { @MainActor in onSlider(s) }
        }
        return v
    }
    func updateUIView(_ uiView: MPVolumeView, context: Context) {}
}
#endif

// MARK: - Synced Lyrics Pane (matches Apple Music IMG_2884)

private struct LyricsPane: View {
    @State private var music = Music.shared

    var body: some View {
        if let l = music.lyrics, !l.lines.isEmpty {
            let cur = l.current(at: music.elapsed)
            let beforeFirst = l.synced && cur == nil
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: l.synced ? 22 : 10) {
                        if beforeFirst {
                            HStack(spacing: 8) {
                                ForEach(0..<3, id: \.self) { i in
                                    Circle()
                                        .fill(.white.opacity(i == 0 ? 0.85 : 0.3))
                                        .frame(width: 10, height: 10)
                                }
                            }
                            .padding(.bottom, 6)
                        }
                        ForEach(l.lines) { line in
                            let active = !l.synced || line.id == cur
                            Text(line.text.isEmpty ? "♪" : line.text)
                                .font(l.synced ? .system(size: 28, weight: .bold) : .title3.weight(.semibold))
                                .foregroundStyle(active ? .white : .white.opacity(0.32))
                                .scaleEffect(active ? 1.0 : 0.97, anchor: .leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(.rect)
                                .onTapGesture { if let t = line.time { music.seek(to: t) } }
                                .animation(.easeInOut(duration: 0.3), value: active)
                                .id(line.id)
                        }
                    }
                    .padding(.vertical, l.synced ? 120 : 16)
                }
                .scrollIndicators(.hidden)
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .black, location: 0.08),
                            .init(color: .black, location: 0.86),
                            .init(color: .clear, location: 1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .onChange(of: cur, initial: true) {
                    guard let cur else { return }
                    withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) {
                        proxy.scrollTo(cur, anchor: .center)
                    }
                }
            }
        } else {
            VStack(spacing: 10) {
                Image(systemName: "quote.bubble")
                    .font(.largeTitle)
                    .foregroundStyle(.white.opacity(0.4))
                Text(music.lyrics == nil ? "載入歌詞中…" : "沒有歌詞")
                    .font(.headline)
                    .foregroundStyle(.white.opacity(0.6))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - Up Next Queue Pane (matches Apple Music IMG_2885)

private struct UpNextPane: View {
    @State private var music = Music.shared

    var body: some View {
        let next = Array(music.upNext)
        VStack(alignment: .leading, spacing: 14) {
            // Pill mode toggles row: Shuffle, Repeat, AutoPlay (∞) — IMG_2885
            HStack(spacing: 12) {
                queuePill(icon: "shuffle", label: "隨機播放", on: music.shuffle) {
                    music.setShuffle(!music.shuffle)
                }
                queuePill(icon: music.repeatMode == .one ? "repeat.1" : "repeat", label: "重複播放", on: music.repeatMode != .off) {
                    music.cycleRepeat()
                }
                queuePill(icon: "infinity", label: "自動播放", on: music.autoPlay) {
                    music.autoPlay.toggle()
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("繼續播放")
                    .font(.headline)
                    .foregroundStyle(.white)
                Text(music.autoPlay ? "播完清單後自動播放相似音樂" : "待播清單中共有 \(next.count) 首歌曲")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.6))
            }

            if next.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: music.autoPlay ? "infinity" : "list.bullet")
                        .font(.title2)
                        .foregroundStyle(.white.opacity(0.4))
                    Text(music.autoPlay ? "這首歌結束後將自動接續播放" : "沒有待播歌曲")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.6))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(Array(next.enumerated()), id: \.offset) { i, t in
                        HStack(spacing: 12) {
                            Button { music.jump(toUpNext: i) } label: {
                                HStack(spacing: 12) {
                                    CoverArt(id: t.coverId, radius: 6, maxPixel: 128)
                                        .frame(width: 44, height: 44)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(t.title)
                                            .font(.body)
                                            .foregroundStyle(.white)
                                            .lineLimit(1)
                                        Text(t.artist)
                                            .font(.caption)
                                            .foregroundStyle(.white.opacity(0.6))
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 4)
                                }
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)

                            Image(systemName: "line.3.horizontal")
                                .font(.body)
                                .foregroundStyle(.white.opacity(0.45))
                        }
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 5, leading: 0, bottom: 5, trailing: 0))
                        .listRowSeparatorTint(.white.opacity(0.12))
                    }
                    .onMove { music.moveUpNext($0, to: $1) }
                    .onDelete { music.removeUpNext($0) }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0),
                            .init(color: .black, location: 0.90),
                            .init(color: .clear, location: 1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            }
        }
    }

    private func queuePill(icon: String, label: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(on ? Color.black : Color.white)
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .background(on ? Color.white.opacity(0.75) : Color.white.opacity(0.14), in: .capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
