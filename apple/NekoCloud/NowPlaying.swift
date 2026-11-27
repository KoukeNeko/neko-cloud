import SwiftUI

/** The bar above the tabs while something is queued; tap it for Now Playing. */
struct MiniPlayer: View {
    @State private var music = Music.shared

    var body: some View {
        if let t = music.current {
            HStack(spacing: 10) {
                CoverArt(id: t.coverId, radius: 6, maxPixel: 128).frame(width: 32, height: 32)
                VStack(alignment: .leading, spacing: 0) {
                    Text(t.title).font(.subheadline.weight(.medium)).lineLimit(1)
                    Text(t.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Button { music.toggle() } label: { Image(systemName: music.playing ? "pause.fill" : "play.fill").frame(width: 30, height: 30) }
                    .accessibilityLabel(music.playing ? "暫停" : "播放")
                Button { music.next() } label: { Image(systemName: "forward.fill").frame(width: 30, height: 30) }
                    .accessibilityLabel("下一首")
            }
            .font(.title3)
            .buttonStyle(.plain)
            .padding(.horizontal, 14)
            .contentShape(.rect)
            .onTapGesture { music.showNowPlaying = true }
            .accessibilityAction(named: "正在播放") { music.showNowPlaying = true }
        }
    }
}

/** Now Playing: the cover (or lyrics, or Up Next), the song, a scrubber and the controls. */
struct NowPlayingScreen: View {
    enum Pane { case cover, lyrics, queue }
    @State private var music = Music.shared
    @State private var pane = Pane.cover
    @State private var scrub: Double?
    @State private var adding = false

    var body: some View {
        VStack(spacing: 18) {
            if let t = music.current {
                Group {
                    switch pane {
                    case .cover:
                        CoverArt(id: t.coverId, radius: 14, maxPixel: 1200)
                            .shadow(color: .black.opacity(0.25), radius: 20, y: 10)
                            .scaleEffect(music.playing ? 1 : 0.86)
                            .animation(.spring(duration: 0.4), value: music.playing)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    case .lyrics: LyricsPane()
                    case .queue: UpNextPane()
                    }
                }
                .frame(maxHeight: .infinity)

                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t.title).font(.title3.bold()).lineLimit(1)
                        Text(t.artist).font(.title3).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    let fav = music.favs.contains(t.id)
                    Button { Task { await music.toggleFav(t.id) } } label: { Image(systemName: fav ? "heart.fill" : "heart").foregroundStyle(fav ? Color.pink : .primary) }
                        .accessibilityLabel(fav ? "取消我的最愛" : "加入我的最愛")
                    Menu {
                        Button("加入播放清單", systemImage: "text.badge.plus") { adding = true }
                    } label: { Image(systemName: "ellipsis.circle") }
                        .accessibilityLabel("更多")
                }
                .font(.title2)
                .buttonStyle(.plain)

                VStack(spacing: 4) {
                    Slider(value: Binding(get: { scrub ?? music.elapsed }, set: { scrub = $0 }), in: 0...max(music.duration, 1)) { editing in
                        if !editing, let s = scrub { music.seek(to: s); scrub = nil }
                    }
                    let at = scrub ?? music.elapsed
                    HStack {
                        Text(fmtDuration(Int64(at * 1000)))
                        Spacer()
                        Text("-" + fmtDuration(Int64(max(music.duration - at, 0) * 1000)))
                    }
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }

                HStack(spacing: 50) {
                    Button { music.previous() } label: { Image(systemName: "backward.fill") }.accessibilityLabel("上一首")
                    Button { music.toggle() } label: { Image(systemName: music.playing ? "pause.fill" : "play.fill").font(.system(size: 46)).frame(width: 56) }
                        .accessibilityLabel(music.playing ? "暫停" : "播放")
                    Button { music.next() } label: { Image(systemName: "forward.fill") }.accessibilityLabel("下一首")
                }
                .font(.largeTitle)
                .buttonStyle(.plain)
                .contentTransition(.symbolEffect(.replace))

                HStack {
                    toggle("shuffle", "隨機播放", music.shuffle) { music.setShuffle(!music.shuffle) }
                    Spacer()
                    toggle("quote.bubble", "歌詞", pane == .lyrics) { withAnimation { pane = pane == .lyrics ? .cover : .lyrics } }
                    Spacer()
                    toggle("list.bullet", "待播清單", pane == .queue) { withAnimation { pane = pane == .queue ? .cover : .queue } }
                    Spacer()
                    toggle(music.repeatMode == .one ? "repeat.1" : "repeat", "重複播放", music.repeatMode != .off) { music.cycleRepeat() }
                }
                .font(.title3)
                .padding(.horizontal, 12)
            }
        }
        .padding(.horizontal, 28).padding(.top, 36).padding(.bottom, 12)
        .presentationDragIndicator(.visible)
        .sheet(isPresented: $adding) { if let t = music.current { PlaylistPicker(trackIds: [t.id]) } }
        .onChange(of: music.current == nil) { if music.current == nil { music.showNowPlaying = false } }
    }

    private func toggle(_ icon: String, _ label: String, _ on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).frame(width: 40, height: 34)
                .foregroundStyle(on ? Color.accent : .secondary)
                .background(on ? Color.accent.opacity(0.15) : .clear, in: .rect(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/** Synced lyrics follow the song (tap a line to jump there); plain lyrics just scroll. */
private struct LyricsPane: View {
    @State private var music = Music.shared

    var body: some View {
        if let l = music.lyrics, !l.lines.isEmpty {
            let cur = l.current(at: music.elapsed)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: l.synced ? 20 : 6) {
                        ForEach(l.lines) { line in
                            Text(line.text.isEmpty ? "♪" : line.text)
                                .font(l.synced ? .title2.bold() : .body)
                                .foregroundStyle(!l.synced || line.id == cur ? .primary : .secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(.rect)
                                .onTapGesture { if let t = line.time { music.seek(to: t) } }
                                .id(line.id)
                        }
                    }
                    .padding(.vertical, l.synced ? 140 : 8)
                }
                .scrollIndicators(.hidden)
                .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.12), .init(color: .black, location: 0.88), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
                .onChange(of: cur, initial: true) { withAnimation(.easeInOut(duration: 0.4)) { proxy.scrollTo(cur, anchor: .center) } }
            }
        } else {
            ContentUnavailableView(music.lyrics == nil ? "載入歌詞中" : "沒有歌詞", systemImage: "quote.bubble")
        }
    }
}

private struct UpNextPane: View {
    @State private var music = Music.shared

    var body: some View {
        let next = Array(music.upNext)
        if next.isEmpty {
            ContentUnavailableView("沒有待播歌曲", systemImage: "list.bullet")
        } else {
            List {
                Section("待播清單") {
                    ForEach(Array(next.enumerated()), id: \.offset) { i, t in
                        Button { music.jump(toUpNext: i) } label: {
                            HStack(spacing: 12) {
                                CoverArt(id: t.coverId, radius: 6, maxPixel: 128).frame(width: 40, height: 40)
                                VStack(alignment: .leading) {
                                    Text(t.title).lineLimit(1)
                                    Text(t.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                        }
                        .foregroundStyle(.primary)
                    }
                    .onMove { music.moveUpNext($0, to: $1) }
                    .onDelete { music.removeUpNext($0) }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }
}
