#if os(macOS)
import SwiftUI
import AppKit

/** 檔案's 首頁 on the Mac: suggested files as Finder icons, their folders, and the activity column on the right. */
struct MacFilesHome: View {
    @Binding var path: [Route]
    @State private var cache = FilesCache.shared
    @State private var home = Snapshot()
    @State private var loaded = false
    @State private var selection: String?
    @State private var preview: URL?
    @State private var wide = true
    @FocusState private var focused: Bool

    /** One page margin, shared by both columns, so headings and content start on the same lines. */
    private static let margin: CGFloat = 24

    /** Built once per load, so a redraw does not parse dates or regroup the feed. */
    struct Snapshot {
        struct Suggestion: Identifiable { let item: RecentItem; let why: String; var id: String { item.id } }
        struct Folder: Identifiable { let lib: String; let path: String; let sub: String; var id: String { lib + "\n" + path } }
        struct Line: Identifiable { let line: FeedLine; let text: String; let at: Date?; var id: String { line.id } }
        struct Day: Identifiable { let title: String; let lines: [Line]; var id: String { title } }
        var suggestions: [Suggestion] = []
        var folders: [Folder] = []
        var days: [Day] = []
    }

    var body: some View {
        Group {
            if wide {
                HStack(spacing: 0) {
                    ScrollView { main }
                    Divider()
                    ScrollView { activity }.frame(width: 340)
                }
            } else {
                ScrollView {
                    main
                    Divider().padding(.horizontal, Self.margin)
                    activity
                }
            }
        }
        .onGeometryChange(for: Bool.self) { $0.size.width >= 820 } action: { wide = $0 }
        .contentShape(.rect)
        .onTapGesture { selection = nil }
        // Focusable so Space reaches the page once a tile is picked, as in Finder.
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(.space) {
            guard let s = selectedItem else { return .ignored }
            Task { await quickLook(s.entry) }
            return .handled
        }
        .navigationTitle("首頁")
        .task { rebuild(feed: nil); await load() }
        .reloadable { await load() }
        .quickLookPreview($preview)
    }

    private var selectedItem: RecentItem? { home.suggestions.first { $0.id == selection }?.item }

    // MARK: Suggestions and folders

    private var main: some View {
        VStack(alignment: .leading, spacing: 32) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    heading("建議")
                    Spacer()
                    Button("最近項目") { path.append(Route.filesRecent) }
                        .buttonStyle(.link)
                        .font(.system(size: 12))
                }
                if home.suggestions.isEmpty {
                    placeholder(loaded ? "沒有建議項目" : nil)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 140, maximum: 200), spacing: 18)], alignment: .leading, spacing: 20) {
                        ForEach(home.suggestions) { s in tile(s) }
                    }
                }
            }
            if !home.folders.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    heading("資料夾")
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 280, maximum: 420), spacing: 10)], alignment: .leading, spacing: 10) {
                        ForEach(home.folders) { f in
                            MacHomeFolderChip(folder: f) { path.append(Route.drive(lib: f.lib, dir: f.path)) }
                        }
                    }
                }
            }
        }
        .padding(Self.margin)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func tile(_ s: Snapshot.Suggestion) -> some View {
        let e = s.item.entry
        let on = selection == s.id
        return VStack(spacing: 6) {
            Color.clear
                .aspectRatio(4 / 3, contentMode: .fit)
                .overlay { tileArt(e, lib: s.item.lib ?? "") }
                .background(Color.primary.opacity(0.05))
                .clipShape(.rect(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
                .padding(3)
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(on ? 0.18 : 0), lineWidth: 3))
            Text(e.name)
                .font(.system(size: 12.5, weight: .medium))
                .lineLimit(2)
                .truncationMode(.middle)
                .multilineTextAlignment(.center)
                .foregroundStyle(on ? Color.white : Color.primary)
                .padding(.horizontal, 4)
                .background(on ? Color.accentColor : .clear, in: .rect(cornerRadius: 4))
            Text(s.why)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .contentShape(.rect)
        // Selects on the first click without waiting out the double-click interval, as Finder does.
        .onTapGesture(count: 2) { open(e) }
        .simultaneousGesture(TapGesture().onEnded { selection = s.id; focused = true })
        .contextMenu {
            Button("打開") { open(e) }
            Button("快速查看") { Task { await quickLook(e) } }
            Button("在所在資料夾中顯示") { path.append(Route.drive(lib: e.lib ?? "", dir: parentPath(of: e.path))) }
        }
        .help(e.name)
    }

    /** A photo fills the tile; anything else shows its document icon in the middle. */
    @ViewBuilder private func tileArt(_ e: Entry, lib: String) -> some View {
        if let asset = e.asset, !asset.isEmpty {
            RemoteImage(url: Api.thumbURL(asset), maxPixel: 400)
        } else if isImageFileName(e.name), e.size > 0, e.size <= 2_500_000, let u = Api.downloadURL(lib, e.path) {
            RemoteImage(url: u, maxPixel: 400)
        } else {
            IOSDocumentCard(name: e.name, size: 54)
        }
    }

    // MARK: Activity

    private var activity: some View {
        VStack(alignment: .leading, spacing: 0) {
            heading("最近活動")
                .padding(.horizontal, 8)
                .padding(.bottom, 4)
            if home.days.isEmpty {
                placeholder(loaded ? "沒有最近活動" : nil).padding(.horizontal, 8).padding(.top, 8)
            }
            ForEach(home.days) { day in
                Text(day.title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 8)
                    .padding(.top, 14)
                    .padding(.bottom, 4)
                ForEach(day.lines) { l in
                    MacHomeActivityRow(line: l) { tap(l.line) }
                }
            }
        }
        // Rows carry 8pt of hover inset, so the text lines up with the page margin.
        .padding(.vertical, Self.margin)
        .padding(.horizontal, Self.margin - 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(.system(size: 13, weight: .semibold))
    }

    @ViewBuilder private func placeholder(_ text: String?) -> some View {
        if let text {
            Text(text).font(.system(size: 12)).foregroundStyle(.secondary)
        } else {
            ProgressView().controlSize(.small)
        }
    }

    // MARK: Actions

    /** A deleted item opens 最近刪除, a run of uploads its folder, anything else the item itself. */
    private func tap(_ l: FeedLine) {
        let a = l.a
        if a.action == "delete" {
            path.append(Route.filesTrash)
        } else if l.n > 1 {
            path.append(Route.drive(lib: a.lib, dir: parentPath(of: a.path)))
        } else if a.dir {
            path.append(Route.drive(lib: a.lib, dir: a.path))
        } else {
            open(Entry(name: (a.path as NSString).lastPathComponent, path: a.path, lib: a.lib))
        }
    }

    /** Double-click opens the file in its Mac app, as Finder does. */
    private func open(_ e: Entry) {
        let lib = e.lib ?? ""
        Task {
            await attempt {
                guard let u = Api.downloadURL(lib, e.path) else { return }
                NSWorkspace.shared.open(try await Api.download(u, name: e.name))
                await Api.fileOpened(lib, e.path)
            }
        }
    }

    private func quickLook(_ e: Entry) async {
        if preview != nil { preview = nil; return }
        await attempt {
            guard let u = Api.downloadURL(e.lib ?? "", e.path) else { return }
            preview = try await Api.download(u, name: e.name)
        }
    }

    private func load() async {
        async let l = try? Api.libraries()
        async let r = try? Api.recentActivity()
        async let s = try? Api.sharedWithMe()
        async let f = try? Api.activityFeed()
        if let v = await l { cache.libs = v }
        if let v = await r { cache.recentItems = v }
        if let v = await s { cache.shared = v }
        let feed = await f ?? []
        rebuild(feed: feed)
        loaded = true
    }

    /** Derives everything the page draws; [feed] nil keeps the activity already shown. */
    private func rebuild(feed: [FileActivityItem]?) {
        let names = Dictionary(cache.libs.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let recent = cache.recentItems ?? []
        var next = Snapshot()
        next.suggestions = recent.filter { !$0.dir }.prefix(8).map { .init(item: $0, why: whyLine($0)) }

        var seen = Set<String>()
        for r in recent {
            let lib = r.lib ?? ""
            let p = r.dir ? r.path : parentPath(of: r.path)
            guard !p.isEmpty, !p.hasPrefix(".neko"), seen.insert(lib + "\n" + p).inserted else { continue }
            next.folders.append(.init(lib: lib, path: p, sub: breadcrumbLabel(libName: names[lib] ?? "", path: p)))
        }
        for s in cache.shared ?? [] where s.kind == "item" && s.dir {
            guard let lib = s.lib, let p = s.path, seen.insert(lib + "\n" + p).inserted else { continue }
            next.folders.append(.init(lib: lib, path: p, sub: "由 \(s.by) 共用"))
        }
        next.folders = Array(next.folders.prefix(4))

        if let feed {
            let cal = Calendar.current
            var days: [Snapshot.Day] = []
            for line in feedLines(feed) {
                let at = parseDate(line.a.at)
                let title = at.map { cal.isDateInToday($0) ? "今天" : cal.isDateInYesterday($0) ? "昨天" : $0.formatted(.dateTime.month().day()) } ?? ""
                // Long file names may wrap after a dot or hyphen, so a closing 」 is not left on a line of its own.
                let text = feedText(line, libName: names[line.a.lib] ?? "")
                    .replacingOccurrences(of: ".", with: ".\u{200B}")
                    .replacingOccurrences(of: "-", with: "-\u{200B}")
                let row = Snapshot.Line(line: line, text: text, at: at)
                if days.last?.title == title {
                    days[days.count - 1] = .init(title: title, lines: days[days.count - 1].lines + [row])
                } else {
                    days.append(.init(title: title, lines: [row]))
                }
            }
            next.days = days
        } else {
            next.days = home.days
        }
        home = next
    }
}

/** A suggested folder: icon, name and where it lives; the whole chip opens it. */
private struct MacHomeFolderChip: View {
    let folder: MacFilesHome.Snapshot.Folder
    let open: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                IOSFolderIcon(size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text((folder.path as NSString).lastPathComponent)
                        .font(.system(size: 13))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(folder.sub)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 10)
            .background(Color.primary.opacity(hover ? 0.09 : 0.05), in: .rect(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

/** One 最近活動 line: who, what, and when on the right; the background shows only under the pointer. */
private struct MacHomeActivityRow: View {
    let line: MacFilesHome.Snapshot.Line
    let tap: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: tap) {
            HStack(alignment: .top, spacing: 10) {
                Avatar(name: line.line.a.by, size: 24)
                Text(line.text)
                    .font(.system(size: 12.5))
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let at = line.at {
                    Text(at, format: .relative(presentation: .named))
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .padding(.top, 1)
                }
            }
            .padding(8)
            .background(Color.primary.opacity(hover ? 0.06 : 0), in: .rect(cornerRadius: 8))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}
#endif
