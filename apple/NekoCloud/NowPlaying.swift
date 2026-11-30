import SwiftUI
import AVFoundation
import AVKit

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
                // Kept on while the player is open, for following lyrics; it sleeps again once closed.
                .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
                .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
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

enum JapaneseLyricReading: String, CaseIterable {
    case off, hiragana, katakana

    var title: String {
        switch self {
        case .off: "關閉"
        case .hiragana: "平假名"
        case .katakana: "片假名"
        }
    }

    func text(_ reading: String) -> String {
        guard self == .hiragana else { return reading }
        return String(String.UnicodeScalarView(reading.decomposedStringWithCanonicalMapping.unicodeScalars.map { scalar in
            switch scalar.value {
            case 0x30A1...0x30F6, 0x30FD...0x30FE: return Unicode.Scalar(scalar.value - 0x60) ?? scalar
            default: return scalar
            }
        })).precomposedStringWithCanonicalMapping
    }
}

struct NowPlayingScreen: View {
    enum Pane { case cover, lyrics, queue }
    private enum CoverDragAxis { case none, horizontal, vertical }

    @State private var music = Music.shared
    @State private var pane = Pane.cover
    @AppStorage("showJapaneseLyricKatakana") private var hadKatakanaEnabled = false
    @AppStorage("japaneseLyricReading") private var japaneseLyricReading = ""
    @State private var scrub: Double?
    @State private var adding = false
    @State private var showSignalPath = false
    @State private var ambient = Color(red: 0.10, green: 0.16, blue: 0.12)
    @State private var drag: CGFloat = 0
    @State private var safeInsets = EdgeInsets()
    @State private var screenHeight: CGFloat = 852
    @State private var coverSwipe: CGFloat = 0
    @State private var coverAxis: CoverDragAxis = .none
    @State private var coverStageWidth: CGFloat = 390
    @State private var coverTransitioning = false

    private var readingStyle: Binding<JapaneseLyricReading> {
        Binding {
            JapaneseLyricReading(rawValue: japaneseLyricReading) ?? (hadKatakanaEnabled ? .katakana : .off)
        } set: { style in
            japaneseLyricReading = style.rawValue
        }
    }

    var body: some View {
        let safeTop = safeInsets.top
        let safeBottom = safeInsets.bottom
        let pullT = min(max(drag / 50, 0), 1)
        let dismissProgress = min(max(drag / max(screenHeight * 0.55, 1), 0), 1)
        // At rest, sit below Dynamic Island (safeTop + 6); as the sheet pulls down from y = 0,
        // smoothly ease the grabber to ~14pt inside the rounded top edge, just like Apple Music.
        let topPad = (safeTop + 6) * (1 - pullT) + 14 * pullT

        ZStack {
            // Invisible safe-area probe (stays inside safe area so safeAreaInsets reports real Dynamic Island / Home Indicator values).
            GeometryReader { g in
                Color.clear
                    .onAppear {
                        safeInsets = g.safeAreaInsets
                        screenHeight = g.size.height + g.safeAreaInsets.top + g.safeAreaInsets.bottom
                    }
                    .onChange(of: g.safeAreaInsets) { _, v in
                        safeInsets = v
                        screenHeight = g.size.height + v.top + v.bottom
                    }
            }
            .allowsHitTesting(false)

            #if os(iOS)
            if drag > 0 {
                Color.black
                    .opacity(0.45 * (1 - dismissProgress))
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }
            #endif

            ZStack {
                ambientBackdrop
                if let t = music.current {
                    VStack(spacing: 0) {
                        #if os(iOS)
                        // Apple Music top drag grabber handle: pull down to close smoothly.
                        Capsule()
                            .fill(.white.opacity(0.32))
                            .frame(width: 56, height: 5)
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
                                LyricsPane(readingStyle: readingStyle.wrappedValue)
                                    .task(id: music.lyricRevision) { await music.loadLyricVersions() }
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
                            bottomModeBar
                        }
                        .padding(.top, 10)
                        .padding(.bottom, safeBottom + 10)
                    }
                    .padding(.top, topPad)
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
            // Full-screen card (from y = 0) clips ambient blur & rounds corners cleanly without ever slicing the top!
            .clipShape(RoundedRectangle(cornerRadius: 42 * pullT, style: .continuous))
            .offset(y: drag)
            .ignoresSafeArea()
        }
        .onAppear { drag = 0 }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $adding) {
            if let t = music.current { PlaylistPicker(trackIds: [t.id]) }
        }
        .sheet(isPresented: $showSignalPath) {
            if let t = music.current {
                SignalPathSheet(track: t)
            }
        }
        .onChange(of: music.current == nil) {
            if music.current == nil { music.showNowPlaying = false }
        }
    }

    #if os(iOS)
    private func finishDragDismiss() {
        withAnimation(.easeOut(duration: 0.22)) {
            drag = max(screenHeight, 900)
        } completion: {
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) {
                music.showNowPlaying = false
            }
        }
    }

    /** Pull down from the grabber handle, header, or cover to dismiss smoothly like Apple Music. */
    private var closeDrag: some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .onChanged { drag = max(0, $0.translation.height) }
            .onEnded { v in
                if v.translation.height > 140 || v.predictedEndTranslation.height > 420 {
                    finishDragDismiss()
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
                        finishDragDismiss()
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
                if pane == .lyrics, music.lyricVersions.count > 1 {
                    @Bindable var music = music
                    Menu("歌詞來源", systemImage: "text.quote") {
                        Picker("歌詞來源", selection: $music.selectedLyrics) {
                            // Carry each version into its row: a stale row re-read by index crashes once the next track empties the list.
                            ForEach(Array(music.lyricVersions.enumerated()), id: \.offset) { index, version in
                                Text(version.sourceName ?? "歌詞版本 \(index + 1)").tag(index)
                            }
                        }
                    }
                    Divider()
                }
                if pane == .lyrics, music.lyrics?.hasKatakana == true {
                    Menu("日文讀音", systemImage: "character.bubble") {
                        Picker("日文讀音", selection: readingStyle) {
                            ForEach(JapaneseLyricReading.allCases, id: \.self) { style in
                                Text(style.title).tag(style)
                            }
                        }
                    }
                    Divider()
                }
                Button(fav ? "取消喜好項目" : "加入喜好項目", systemImage: fav ? "star.slash" : "star") {
                    Task { await music.toggleFav(t.id) }
                }
                Button("加入播放清單", systemImage: "text.badge.plus") { adding = true }
                Divider()
                Button("訊號路徑與音質", systemImage: "waveform.path.ecg") {
                    music.refreshAudioRoute()
                    showSignalPath = true
                }
                Menu("睡眠定時器", systemImage: "moon.zzz") {
                    Button("播完這首停止") { music.setSleepAfterCurrentTrack() }
                    Button("15 分鐘") { music.setSleepTimer(minutes: 15) }
                    Button("30 分鐘") { music.setSleepTimer(minutes: 30) }
                    Button("60 分鐘") { music.setSleepTimer(minutes: 60) }
                    if music.hasActiveSleepTimer {
                        Divider()
                        Button("關閉定時器", role: .destructive) { music.clearSleepTimer() }
                    }
                }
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

    // MARK: - Apple Music Thin Pill Scrubber + Interactive Signal Path Badge

    private func scrubberSection(_ t: Track) -> some View {
        let dur = max(music.duration, 1)
        let at = scrub ?? music.elapsed
        let lossless = losslessLabel(codec: t.codec, bitDepth: t.bitDepth, sampleRate: t.sampleRate)
        let spec = shortRateSpec(bitDepth: t.bitDepth, sampleRate: t.sampleRate)
        let quality = music.signalQuality(for: t)
        let primaryLabel = lossless ?? (t.codec.isEmpty ? "音質資訊" : t.codec)

        return VStack(spacing: 8) {
            WavyScrubber(
                value: Binding(get: { at / dur }, set: { scrub = $0 * dur }),
                moving: music.playing && scrub == nil,
                loopStart: music.abStart.map { min(max($0 / dur, 0), 1) },
                loopEnd: music.abEnd.map { min(max($0 / dur, 0), 1) },
                onEnd: {
                    if let s = scrub { music.seek(to: s); scrub = nil }
                }
            )

            HStack(spacing: 6) {
                Text(fmtDuration(Int64(at * 1000)))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.55))
                Spacer(minLength: 4)

                // Interactive Roon-style Signal Path pill
                Button {
                    music.refreshAudioRoute()
                    showSignalPath = true
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(quality.color)
                            .frame(width: 6, height: 6)
                        if lossless != nil {
                            Image(systemName: "waveform")
                                .font(.caption2.weight(.semibold))
                        }
                        Text(primaryLabel)
                            .font(.caption2.weight(.semibold))
                        if let spec, isLosslessCodec(t.codec) {
                            Text(spec)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.white.opacity(0.62))
                        }
                    }
                    .foregroundStyle(.white.opacity(0.88))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3.5)
                    .background(.white.opacity(0.13), in: .capsule)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("檢視訊號路徑與音質")

                if music.hasActiveABLoop {
                    Button { music.clearLoop() } label: {
                        HStack(spacing: 3) {
                            Text(music.abEnd != nil ? "A↔B" : "A…")
                                .font(.caption2.weight(.bold).monospacedDigit())
                            Image(systemName: "xmark")
                                .font(.system(size: 8, weight: .bold))
                        }
                        .foregroundStyle(.black)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3.5)
                        .background(Color.white.opacity(0.88), in: .capsule)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("取消 A-B 循環")
                }

                if music.playbackRate != 1.0 {
                    Button { showSignalPath = true } label: {
                        Text(String(format: "%.2gx", music.playbackRate))
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.88))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3.5)
                            .background(.white.opacity(0.16), in: .capsule)
                    }
                    .buttonStyle(.plain)
                }

                if music.hasActiveSleepTimer {
                    Button { showSignalPath = true } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "moon.zzz.fill")
                                .font(.system(size: 9))
                            if music.sleepAfterTrack {
                                Text("本曲結束")
                            } else {
                                Text(fmtDuration(Int64(music.sleepRemaining) * 1000))
                            }
                        }
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.88))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3.5)
                        .background(.white.opacity(0.16), in: .capsule)
                    }
                    .buttonStyle(.plain)
                }

                Spacer(minLength: 4)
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

    // MARK: - Bottom 3-Button Bar (Lyrics / AirPlay / Queue)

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

// MARK: - Wavy Scrubber (Material 3 Expressive)

/**
 * The playback position as Material 3 Expressive draws it: the played part is a sine wave that flows while
 * music plays, a vertical bar is the thumb, and the rest is a flat track ending in a stop dot.
 * The wave flattens while dragging so the exact spot is easy to read.
 */
private struct WavyScrubber: View {
    @Binding var value: Double
    var moving: Bool
    var loopStart: Double? = nil
    var loopEnd: Double? = nil
    var onEnd: () -> Void = {}
    @State private var dragging = false

    private let wavelength: CGFloat = 28, stroke: CGFloat = 4, gap: CGFloat = 5

    var body: some View {
        GeometryReader { g in
            TimelineView(.animation(paused: !moving)) { timeline in
                Canvas { context, size in
                    draw(in: &context, size: size, seconds: timeline.date.timeIntervalSinceReferenceDate)
                }
            }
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
        .frame(height: 26)
        // A tick on grab, every 2% of the track while dragging, and on release.
        .sensoryFeedback(.selection, trigger: dragging ? Int(min(max(value, 0), 1) * 50) : -1)
        .accessibilityElement()
        .accessibilityLabel("播放進度")
        .accessibilityValue("\(Int(min(max(value, 0), 1) * 100))%")
        .accessibilityAdjustableAction { direction in
            value = min(max(value + (direction == .increment ? 0.05 : -0.05), 0), 1)
            onEnd()
        }
    }

    private func draw(in context: inout GraphicsContext, size: CGSize, seconds: Double) {
        let width = size.width, mid = size.height / 2
        let x = width * CGFloat(min(max(value, 0), 1))
        let amplitude: CGFloat = dragging || !moving ? 0 : 3
        let phase = CGFloat(seconds) * 1.2 * .pi
        let line = StrokeStyle(lineWidth: stroke, lineCap: .round)

        var rest = Path()
        rest.move(to: CGPoint(x: min(width, x + gap + stroke / 2), y: mid))
        rest.addLine(to: CGPoint(x: width - stroke, y: mid))
        context.stroke(rest, with: .color(.white.opacity(0.22)), style: line)
        context.fill(Path(ellipseIn: CGRect(x: width - stroke, y: mid - stroke / 2, width: stroke, height: stroke)), with: .color(.white.opacity(0.78)))

        if let a = loopStart {
            let b = loopEnd ?? max(a, Double(x / max(width, 1)))
            var loop = Path()
            loop.move(to: CGPoint(x: width * min(a, b), y: mid))
            loop.addLine(to: CGPoint(x: width * max(a, b), y: mid))
            context.stroke(loop, with: .color(Color(red: 0.20, green: 0.84, blue: 0.45).opacity(0.55)), style: line)
        }

        if x - gap > stroke / 2 {
            var wave = Path()
            wave.move(to: CGPoint(x: stroke / 2, y: mid + amplitude * sin(stroke / 2 / wavelength * 2 * .pi - phase)))
            var px = stroke / 2 + 1
            while px <= x - gap - stroke / 2 {
                let angle = px / wavelength * 2 * .pi - phase
                wave.addLine(to: CGPoint(x: px, y: mid + amplitude * sin(angle)))
                px += 1
            }
            context.stroke(wave, with: .color(.white.opacity(0.9)), style: line)
        }
        let thumbHeight: CGFloat = dragging ? 28 : 22
        context.fill(Path(roundedRect: CGRect(x: x - 2, y: mid - thumbHeight / 2, width: 4, height: thumbHeight), cornerRadius: 2), with: .color(.white))
    }
}

// MARK: - Audiophile Signal Path & Playback Controls Sheet

private struct SignalPathSheet: View {
    let track: Track
    @State private var music = Music.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let quality = music.signalQuality(for: track)
        let route = music.audioRoute
        let isLAN = LanRoute.lan != nil
        let hwRateText = route.sampleRate > 0 ? formatHz(route.sampleRate) : "自動"
        let srcRateText = track.sampleRate > 0 ? formatHz(Double(track.sampleRate)) : "未知"

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    // Honest quality verdict banner
                    HStack(spacing: 12) {
                        Circle()
                            .fill(quality.color)
                            .frame(width: 12, height: 12)
                            .shadow(color: quality.color.opacity(0.6), radius: 6)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(quality.title)
                                .font(.headline)
                            Text(verdictSubtitle(quality: quality, route: route, srcRateText: srcRateText, hwRateText: hwRateText))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(14)
                    .background(.white.opacity(0.08), in: .rect(cornerRadius: 16))

                    // Roon-style 3-node vertical signal chain
                    VStack(alignment: .leading, spacing: 0) {
                        Text("訊號路徑")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.bottom, 12)

                        signalNode(
                            icon: "doc.badge.gearshape",
                            dotColor: isLosslessCodec(track.codec) ? Color(red: 0.20, green: 0.84, blue: 0.45) : .secondary,
                            title: "來源檔案",
                            primary: detailedAudioSpec(track).isEmpty ? "音訊檔案" : detailedAudioSpec(track),
                            secondary: isLAN ? "NAS 區網直連（原檔串流，無轉碼）" : "NAS 外網連線（原檔串流，無轉碼）",
                            connectedBelow: true
                        )

                        signalNode(
                            icon: "cpu",
                            dotColor: music.playbackRate == 1.0 ? Color(red: 0.20, green: 0.84, blue: 0.45) : Color(red: 1.0, green: 0.65, blue: 0.15),
                            title: "播放與解碼引擎",
                            primary: enginePrimary(srcRateText: srcRateText, hwRateText: hwRateText),
                            secondary: engineSecondary,
                            connectedBelow: true
                        )

                        signalNode(
                            icon: route.portKind.icon,
                            dotColor: quality.color,
                            title: "輸出裝置",
                            primary: route.portName,
                            secondary: outputSecondary(route: route, hwRateText: hwRateText),
                            connectedBelow: false
                        )
                    }
                    .padding(16)
                    .background(.white.opacity(0.06), in: .rect(cornerRadius: 16))

                    // A-B Passage Loop (for headphone/DAC auditioning)
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Label("A-B 段落循環", systemImage: "repeat")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            if let a = music.abStart {
                                Text(music.abEnd.map { "\(fmtDuration(Int64(a * 1000))) → \(fmtDuration(Int64($0 * 1000)))" } ?? "起點 \(fmtDuration(Int64(a * 1000)))")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(Color(red: 0.20, green: 0.84, blue: 0.45))
                            }
                        }

                        HStack(spacing: 10) {
                            Button { music.setLoopA() } label: {
                                Text(music.abStart == nil ? "設定起點 A" : "重設 A")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 9)
                                    .background(.white.opacity(music.abStart != nil ? 0.22 : 0.10), in: .capsule)
                            }
                            .buttonStyle(.plain)

                            Button { music.setLoopB() } label: {
                                Text(music.abEnd == nil ? "設定終點 B" : "重設 B")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 9)
                                    .background(.white.opacity(music.abEnd != nil ? 0.22 : 0.10), in: .capsule)
                            }
                            .buttonStyle(.plain)
                            .disabled(music.abStart == nil)
                            .opacity(music.abStart == nil ? 0.45 : 1)

                            if music.hasActiveABLoop {
                                Button { music.clearLoop() } label: {
                                    Image(systemName: "xmark")
                                        .font(.subheadline.weight(.semibold))
                                        .frame(width: 38, height: 36)
                                        .background(.white.opacity(0.14), in: .circle)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("取消 A-B 循環")
                            }
                        }

                        HStack(spacing: 10) {
                            Button { music.nudge(by: -5) } label: {
                                Label("-5 秒", systemImage: "gobackward.5")
                                    .font(.caption.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 7)
                                    .background(.white.opacity(0.08), in: .capsule)
                            }
                            .buttonStyle(.plain)
                            Button { music.nudge(by: 5) } label: {
                                Label("+5 秒", systemImage: "goforward.5")
                                    .font(.caption.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 7)
                                    .background(.white.opacity(0.08), in: .capsule)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(16)
                    .background(.white.opacity(0.06), in: .rect(cornerRadius: 16))

                    // Playback preferences (Gapless, Sample Rate Matching, Playback Rate, Sleep Timer)
                    VStack(alignment: .leading, spacing: 14) {
                        Toggle(isOn: $music.gapless) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("無縫播放（Gapless）")
                                    .font(.subheadline.weight(.medium))
                                Text("預先載入下一首歌曲，讓現場錄音與古典樂章無間隙銜接。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        #if os(iOS)
                        Divider().opacity(0.25)
                        Toggle(isOn: $music.sampleRateMatching) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("自動對齊硬體取樣率")
                                    .font(.subheadline.weight(.medium))
                                Text("連接 USB DAC 時，切換為音檔的原生取樣率。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        #endif

                        Divider().opacity(0.25)

                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("播放速度")
                                    .font(.subheadline.weight(.medium))
                                Spacer()
                                if music.playbackRate != 1.0 {
                                    Text("已啟用時間伸縮")
                                        .font(.caption2)
                                        .foregroundStyle(.orange)
                                }
                            }
                            Picker("播放速度", selection: $music.playbackRate) {
                                Text("0.75x").tag(Float(0.75))
                                Text("1.0x").tag(Float(1.0))
                                Text("1.25x").tag(Float(1.25))
                                Text("1.5x").tag(Float(1.5))
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                        }

                        Divider().opacity(0.25)

                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Label("睡眠定時器", systemImage: "moon.zzz")
                                    .font(.subheadline.weight(.medium))
                                Spacer()
                                if music.sleepAfterTrack {
                                    Text("播完這首停止")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                } else if music.sleepEndDate != nil {
                                    Text("剩餘 \(fmtDuration(Int64(music.sleepRemaining) * 1000))")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            HStack(spacing: 8) {
                                sleepChip("關閉", active: !music.hasActiveSleepTimer) { music.clearSleepTimer() }
                                sleepChip("本曲結束", active: music.sleepAfterTrack) { music.setSleepAfterCurrentTrack() }
                                sleepChip("15 分", active: false) { music.setSleepTimer(minutes: 15) }
                                sleepChip("30 分", active: false) { music.setSleepTimer(minutes: 30) }
                                sleepChip("60 分", active: false) { music.setSleepTimer(minutes: 60) }
                            }
                        }
                    }
                    .padding(16)
                    .background(.white.opacity(0.06), in: .rect(cornerRadius: 16))
                }
                .padding(16)
            }
            .navigationTitle("訊號路徑與音質")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
        .presentationDetents([.medium, .large])
        .onAppear { music.refreshAudioRoute() }
    }

    private func signalNode(icon: String, dotColor: Color, title: String, primary: String, secondary: String, connectedBelow: Bool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 0) {
                ZStack {
                    Circle()
                        .fill(dotColor.opacity(0.18))
                        .frame(width: 30, height: 30)
                    Image(systemName: icon)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(dotColor)
                }
                if connectedBelow {
                    Rectangle()
                        .fill(.white.opacity(0.18))
                        .frame(width: 1.5, height: 28)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(primary)
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.white)
                Text(secondary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.bottom, connectedBelow ? 10 : 0)
            Spacer(minLength: 0)
        }
    }

    private func sleepChip(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(active ? .black : .white.opacity(0.85))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7)
                .background(active ? Color.white : Color.white.opacity(0.10), in: .capsule)
        }
        .buttonStyle(.plain)
    }

    private func formatHz(_ hz: Double) -> String {
        let k = hz / 1000
        return k.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(k)) kHz" : String(format: "%.1f kHz", k)
    }

    private func verdictSubtitle(quality: SignalQuality, route: AudioRouteInfo, srcRateText: String, hwRateText: String) -> String {
        switch quality {
        case .bitPerfect:
            return "來源與輸出取樣率一致（\(hwRateText)），未經額外 DSP 處理。"
        case .losslessResampled:
            if music.playbackRate != 1.0 {
                return "正在以 \(String(format: "%.2gx", music.playbackRate)) 播放，已啟用時間伸縮。"
            }
            return "無損音檔經系統混音器輸出（來源 \(srcRateText) → 硬體 \(hwRateText)）。"
        case .bluetoothCompressed:
            return "藍牙（\(route.portName)）會重新壓縮無損音訊；改用有線耳機或 USB DAC 可獲得最佳音質。"
        case .lossy:
            return "音檔本身為有損壓縮格式（\(track.codec.isEmpty ? "Lossy" : track.codec)）。"
        }
    }

    private func enginePrimary(srcRateText: String, hwRateText: String) -> String {
        if music.playbackRate != 1.0 {
            return "倍速 DSP · \(String(format: "%.2gx", music.playbackRate))"
        }
        #if os(iOS)
        if track.sampleRate > 0 && music.audioRoute.sampleRate > 0 {
            if abs(music.audioRoute.sampleRate - Double(track.sampleRate)) < 150 {
                return "原生取樣率對齊（\(hwRateText)）"
            }
            return "CoreAudio 重取樣（\(srcRateText) → \(hwRateText)）"
        }
        #endif
        return "直通解碼（無額外 EQ / DSP）"
    }

    private var engineSecondary: String {
        if music.gapless {
            return music.gaplessPreloaded ? "無縫播放已開啟 · 下一首已預先載入" : "無縫播放已開啟"
        }
        return "無縫播放已關閉"
    }

    private func outputSecondary(route: AudioRouteInfo, hwRateText: String) -> String {
        var parts = [hwRateText, "\(route.channels) ch"]
        if route.ioBufferMs > 0 {
            parts.append(String(format: "緩衝 %.1f ms", route.ioBufferMs))
        }
        return parts.joined(separator: " · ")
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

// MARK: - Synced Lyrics Pane (matches Apple Music IMG_2884)

/** An instrumental break, drawn like the Material 3 Expressive loading indicator: one shape that
 morphs through soft burst, cookie, pentagon, pill, sunny, four-sided cookie and oval as it turns. */
private struct InterludeIndicator: View {
    let running: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // Each shape as a radius around the centre, so any two can be blended point by point.
    private static let shapes: [(Double) -> Double] = [
        { 1 + 0.12 * cos(10 * $0) },
        { 1 + 0.09 * cos(9 * $0) },
        { 1 + 0.14 * cos(5 * $0) },
        { ellipse($0, 1, 0.58) },
        { 1 + 0.07 * cos(8 * $0) },
        { 1 + 0.17 * cos(4 * $0) },
        { ellipse($0, 1, 0.8) },
    ]
    private static let morph = 0.65 // seconds per shape

    private static func ellipse(_ a: Double, _ w: Double, _ h: Double) -> Double {
        1 / ((cos(a) / w) * (cos(a) / w) + (sin(a) / h) * (sin(a) / h)).squareRoot()
    }

    var body: some View {
        TimelineView(.animation(paused: !running || reduceMotion)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate / Self.morph
            let step = Int(t.rounded(.down))
            let raw = t - Double(step)
            // Ease out with a slight overshoot, like the spring the Material indicator settles with.
            let eased = 1 + 2.2 * pow(raw - 1, 3) + 1.2 * pow(raw - 1, 2)
            let from = Self.shapes[step % Self.shapes.count], to = Self.shapes[(step + 1) % Self.shapes.count]
            let turn = Double(step) * .pi / 2 + eased * .pi / 2
            Canvas { context, size in
                let radius = min(size.width, size.height) / 2 / 1.2
                let centre = CGPoint(x: size.width / 2, y: size.height / 2)
                var path = Path()
                for i in 0...120 {
                    let a = Double(i) / 120 * 2 * .pi
                    let r = radius * (from(a) + (to(a) - from(a)) * eased)
                    let p = CGPoint(x: centre.x + r * cos(a + turn), y: centre.y + r * sin(a + turn))
                    if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                }
                path.closeSubpath()
                context.fill(path, with: .color(.white.opacity(0.85)))
            }
        }
        .frame(width: 30, height: 30)
        .accessibilityLabel("間奏")
    }
}

private struct LyricsPane: View {
    let readingStyle: JapaneseLyricReading
    @State private var music = Music.shared

    var body: some View {
        if let l = music.lyrics, !l.lines.isEmpty {
            let cur = l.current(at: music.elapsed)
            let beforeFirst = l.synced && cur == nil
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: l.synced ? 22 : 10) {
                        if beforeFirst {
                            InterludeIndicator(running: music.playing).padding(.bottom, 6)
                        }
                        ForEach(l.lines) { line in
                            let active = !l.synced || line.id == cur
                            let font: Font = l.synced ? .system(size: 28, weight: .bold) : .title3.weight(.semibold)
                            // Readings over their kanji when the server cut the line for it; older servers give one reading for the whole line.
                            let ruby = readingStyle != .off && line.ruby.map(\.text).joined() == line.text ? line.ruby : []
                            let kanaSize: CGFloat = l.synced ? 14 : 11
                            VStack(alignment: line.duet ? .trailing : .leading, spacing: 6) {
                                if ruby.isEmpty, readingStyle != .off, let kana = line.katakana, !kana.isEmpty {
                                    let reading = readingStyle.text(kana)
                                    Text(reading)
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(.white.opacity(active ? 0.78 : 0.38))
                                        .accessibilityLabel("\(readingStyle.title)讀音：\(reading)")
                                }
                                Group {
                                    if l.synced && line.id == cur && !line.words.isEmpty {
                                        // Word by word: each word brightens as it is sung, read from the player 30 times a second.
                                        TimelineView(.animation(minimumInterval: 1 / 30, paused: !music.playing)) { _ in
                                            (ruby.isEmpty ? sung(line, at: music.playbackTime) : rubyText(line, ruby, at: music.playbackTime)).font(font)
                                        }
                                    } else if l.synced && line.id == cur && line.text.isEmpty {
                                        InterludeIndicator(running: music.playing)
                                    } else {
                                        (ruby.isEmpty ? Text(line.text.isEmpty ? "♪" : line.text) : rubyText(line, ruby, at: nil))
                                            .font(font)
                                            .foregroundStyle(active ? .white : .white.opacity(0.32))
                                    }
                                }
                                .modifier(RubyLayout(on: !ruby.isEmpty, kanaSize: kanaSize, opacity: active ? 0.78 : 0.38))
                                if !line.text.isEmpty, let sub = line.translation ?? line.romanization, !sub.isEmpty {
                                    Text(sub)
                                        .font(.system(size: 17, weight: .semibold))
                                        .foregroundStyle(.white.opacity(active ? 0.7 : 0.25))
                                }
                            }
                            .multilineTextAlignment(line.duet ? .trailing : .leading)
                            .scaleEffect(active ? 1.0 : 0.97, anchor: line.duet ? .trailing : .leading)
                            .frame(maxWidth: .infinity, alignment: line.duet ? .trailing : .leading)
                            .contentShape(.rect)
                            .onTapGesture { if let t = line.time { music.seek(to: t) } }
                            .animation(.easeInOut(duration: 0.3), value: active)
                            .id(line.id)
                        }
                        if let name = l.sourceName {
                            Text("歌詞來源：\(name)")
                                .font(.footnote)
                                .foregroundStyle(.white.opacity(0.4))
                                .padding(.top, 12)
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
            .id(l.source)
        } else {
            VStack(spacing: 10) {
                Image(systemName: "quote.bubble")
                    .font(.largeTitle)
                    .foregroundStyle(.white.opacity(0.4))
                Text(music.lyrics == nil ? "正在載入歌詞…" : "沒有歌詞")
                    .font(.headline)
                    .foregroundStyle(.white.opacity(0.6))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /** The line with sung words bright, the word being sung part way, and the rest dim. */
    private func sung(_ line: Lyrics.Line, at t: Double) -> Text {
        line.words.reduce(Text("")) { text, w in
            let p = w.duration > 0 ? min(max((t - w.time) / w.duration, 0), 1) : (t >= w.time ? 1 : 0)
            let word = Text(w.text).foregroundStyle(.white.opacity(0.32 + 0.68 * p))
            return text + (w.background ? word.font(.system(size: 20, weight: .semibold)) : word)
        }
    }
}

// MARK: - Furigana

private extension LyricsPane {
    /**
     * The line as one Text with each kanji piece marked with its reading for RubyRenderer;
     * at [t], each word lit as far as it is sung, as sung() does.
     */
    func rubyText(_ line: Lyrics.Line, _ ruby: [Lyrics.Ruby], at t: Double?) -> Text {
        // Unicode scalars, not characters: piece and word lengths then always add up to the line's.
        let scalars = Array(line.text.unicodeScalars)
        var owners: [(piece: Int, word: Int?)] = ruby.enumerated().flatMap { i, piece in
            Array(repeating: (piece: i, word: Int?.none), count: piece.text.unicodeScalars.count)
        }
        let timed = t != nil && line.words.map(\.text).joined() == line.text
        if timed {
            var at = 0
            for (w, word) in line.words.enumerated() {
                for _ in word.text.unicodeScalars { owners[at].word = w; at += 1 }
            }
        }
        var text = Text("")
        var start = 0
        while start < scalars.count {
            var end = start + 1
            while end < scalars.count && owners[end] == owners[start] { end += 1 }
            let (p, w) = owners[start]
            var piece = Text(String(String.UnicodeScalarView(scalars[start..<end])))
            if let kana = ruby[p].kana { piece = piece.customAttribute(RubyMark(id: p, kana: readingStyle.text(kana))) }
            if let t {
                if let w {
                    let word = line.words[w]
                    let lit = word.duration > 0 ? min(max((t - word.time) / word.duration, 0), 1) : (t >= word.time ? 1 : 0)
                    piece = piece.foregroundStyle(.white.opacity(0.32 + 0.68 * lit))
                    if word.background { piece = piece.font(.system(size: 20, weight: .semibold)) }
                } else {
                    piece = piece.foregroundStyle(.white)
                }
            }
            text = text + piece
            start = end
        }
        return text
    }
}

/** Marks a kanji piece; runs of one piece share an id so a reading split across words is drawn once. */
struct RubyMark: TextAttribute {
    let id: Int
    let kana: String
}

/** Room above every wrapped row of the line for its readings, drawn by RubyRenderer. */
struct RubyLayout: ViewModifier {
    let on: Bool
    let kanaSize: CGFloat
    let opacity: Double
    var color: Color = .white

    func body(content: Content) -> some View {
        if on {
            content
                .textRenderer(RubyRenderer(kanaSize: kanaSize, opacity: opacity, color: color))
                .lineSpacing(kanaSize + 4)
                .padding(.top, kanaSize + 4)
        } else {
            content
        }
    }
}

/** Draws the line, then each marked piece's reading centred over it, squeezed when wider than its kanji and kept inside the line. */
private struct RubyRenderer: TextRenderer {
    let kanaSize: CGFloat
    let opacity: Double
    let color: Color

    // No side padding: SwiftUI widens the layout by it, so the last kanji of a row would spill past the frame.
    var displayPadding: EdgeInsets { EdgeInsets(top: kanaSize + 4, leading: 0, bottom: 0, trailing: 0) }

    func draw(layout: Text.Layout, in ctx: inout GraphicsContext) {
        // The lyrics scroll view clips at the text's edges, so a reading wider than the first or last kanji is pushed inside.
        let bounds = layout.reduce(CGRect.null) { $0.union($1.typographicBounds.rect) }
        for row in layout {
            ctx.draw(row)
            var order: [Int] = []
            var pieces: [Int: (kana: String, rect: CGRect)] = [:]
            for run in row {
                guard let mark = run[RubyMark.self] else { continue }
                let rect = run.typographicBounds.rect
                if let known = pieces[mark.id] {
                    pieces[mark.id]?.rect = known.rect.union(rect)
                } else {
                    order.append(mark.id)
                    pieces[mark.id] = (mark.kana, rect)
                }
            }
            for id in order {
                guard let (kana, rect) = pieces[id] else { continue }
                let reading = ctx.resolve(Text(kana).font(.system(size: kanaSize, weight: .semibold)).foregroundStyle(color.opacity(opacity)))
                let width = reading.measure(in: CGSize(width: CGFloat.infinity, height: .infinity)).width
                let drawn = min(width, rect.width + kanaSize / 2)
                let x = min(max(rect.midX, bounds.minX + drawn / 2), bounds.maxX - drawn / 2)
                var kanaCtx = ctx
                kanaCtx.translateBy(x: x, y: rect.minY)
                if width > drawn { kanaCtx.scaleBy(x: drawn / width, y: 1) }
                kanaCtx.draw(reading, at: .zero, anchor: .bottom)
            }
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
                Text(music.autoPlay ? "待播清單播完後，會自動播放相似的音樂" : "待播清單中共有 \(next.count) 首歌曲")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.6))
            }

            if next.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: music.autoPlay ? "infinity" : "list.bullet")
                        .font(.title2)
                        .foregroundStyle(.white.opacity(0.4))
                    Text(music.autoPlay ? "這首歌結束後，會自動接續播放" : "沒有待播歌曲")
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
