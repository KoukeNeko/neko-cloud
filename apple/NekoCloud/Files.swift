import SwiftUI
import QuickLook
import UniformTypeIdentifiers

// MARK: - In-Memory Cache & Smart Prefetch (instant folder navigation, zero black flash)

@Observable final class FilesCache {
    static let shared = FilesCache()

    var libs: [Library] = []
    var starred: [Entry]?
    var recent: [Entry]?
    /** 最近's items with their latest action (the web's activity/recent), for 首頁 and 最近項目. */
    var recentItems: [RecentItem]?
    var shared: [SharedFileItem]?
    var trash: [TrashItem]?
    @ObservationIgnored private var listings: [String: [Entry]] = [:]
    @ObservationIgnored private var inFlight: Set<String> = []

    private func key(_ lib: String, _ dir: String) -> String {
        let d = (dir.isEmpty || dir == ".") ? "" : dir
        return "\(lib):\(d)"
    }

    func entries(lib: String, dir: String) -> [Entry]? {
        listings[key(lib, dir)]
    }

    func store(_ entries: [Entry], lib: String, dir: String) {
        listings[key(lib, dir)] = entries
    }

    func fetchList(lib: String, dir: String) async throws -> [Entry] {
        let here = dir.isEmpty ? "." : dir
        let es = try await Api.list(lib, here)
        listings[key(lib, dir)] = es
        return es
    }

    /** Prefetches one folder silently if not already cached or in flight. */
    func prefetch(lib: String, dir: String) async {
        let k = key(lib, dir)
        guard listings[k] == nil, !inFlight.contains(k) else { return }
        inFlight.insert(k)
        defer { inFlight.remove(k) }
        let here = dir.isEmpty ? "." : dir
        if let es = try? await Api.list(lib, here) {
            listings[k] = es
        }
    }

    /** Prefetches up to [limit] subfolders with bounded concurrency (3 at a time). */
    func prefetchFolders(lib: String, paths: [String], limit: Int = 8) async {
        let targets = Array(paths.filter { listings[key(lib, $0)] == nil }.prefix(limit))
        guard !targets.isEmpty else { return }
        var idx = 0
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<min(3, targets.count) {
                let p = targets[idx]; idx += 1
                group.addTask { await self.prefetch(lib: lib, dir: p) }
            }
            while idx < targets.count {
                await group.next()
                if Task.isCancelled { break }
                let p = targets[idx]; idx += 1
                group.addTask { await self.prefetch(lib: lib, dir: p) }
            }
        }
    }

    /** Prefetches library roots + Recents + Shared in background from the Browse home. */
    func prefetchBrowseHome() async {
        let currentLibs = libs
        let needRecent = recent == nil
        let needShared = shared == nil
        await withTaskGroup(of: Void.self) { group in
            for l in currentLibs {
                let id = l.id
                group.addTask { await self.prefetch(lib: id, dir: "") }
            }
            if needRecent {
                group.addTask { await self.prefetchRecent() }
            }
            if needShared {
                group.addTask { await self.prefetchShared() }
            }
        }
    }

    private func prefetchRecent() async {
        if let r = try? await Api.recentFiles() { recent = r }
    }

    private func prefetchShared() async {
        if let s = try? await Api.sharedWithMe() { shared = s }
    }

    func reset() {
        libs = []
        starred = nil
        recent = nil
        recentItems = nil
        shared = nil
        trash = nil
        listings = [:]
        inFlight = []
    }
}

// MARK: - 最近 and 首頁 data

/** A 最近 row: the item as it is now, with its latest action (the server's recentItem). */
struct RecentItem: Codable, Sendable, Hashable, Identifiable {
    var name: String
    var path: String
    var dir: Bool = false
    var size: Int64 = 0
    var mtime: String = ""
    var lib: String? = nil
    var asset: String? = nil
    var starred: Bool? = nil
    var owner: String? = nil
    var items: Int? = nil
    var shared: Bool? = nil
    let action: String
    let by: String
    var mine: Bool = false
    let at: String
    /** The user's opens of it in the last 7 days. */
    var opens: Int = 0
    /** Set by collapseUploads: this row stands for [n] files someone else uploaded into this folder. */
    var n: Int? = nil

    var entry: Entry { Entry(name: name, path: path, dir: dir, size: size, mtime: mtime, lib: lib, asset: asset, starred: starred, owner: owner, items: items, shared: shared) }
    var id: String { "\(lib ?? ""):\(path)" }
}

struct RecentListing: Codable, Sendable, Hashable {
    var entries: [RecentItem]? = nil
}

/**
 * The web's collapseUploads (recent.js): someone else's uploads of two or more files into one folder become
 * one folder row, at the newest upload's place; a lone upload stays a file row, and the folder's own row folds in.
 */
func collapseUploads(_ list: [RecentItem], libName: (String) -> String) -> [RecentItem] {
    func burst(_ r: RecentItem) -> String? { !r.mine && r.action == "upload" && !r.dir ? "\(r.lib ?? "")\n\(r.by)\n\(parentPath(of: r.path))" : nil }
    var count: [String: Int] = [:]
    for r in list { if let k = burst(r) { count[k, default: 0] += 1 } }
    var seen = Set<String>(), rows = Set<String>(), out: [RecentItem] = []
    for r in list {
        var row = r
        if let k = burst(r), let c = count[k], c > 1 {
            guard seen.insert(k).inserted else { continue }
            let dir = parentPath(of: r.path)
            row.path = dir
            row.name = dir.isEmpty ? libName(r.lib ?? "") : (dir as NSString).lastPathComponent
            row.dir = true
            row.size = 0
            row.n = c
        }
        if rows.insert(row.id).inserted { out.append(row) }
    }
    return out
}

/** Why a file is suggested, as the web says it: "你 3 小時前開啟", "mom 昨天修改", "你這週常開啟". */
func whyLine(_ r: RecentItem) -> String {
    if let n = r.n, n > 1 { return "\(r.by) 新增了 \(n) 個項目" }
    if r.mine && r.action == "open" && r.opens >= 3 { return "你這週常開啟" }
    let verbs = ["open": "開啟", "upload": "上傳", "modify": "修改", "mkdir": "建立", "copy": "複製", "move": "搬移", "rename": "重新命名", "restore": "復原"]
    let when = parseDate(r.at)?.formatted(.relative(presentation: .named)) ?? ""
    return "\(r.mine ? "你" : r.by) \(when)\(verbs[r.action] ?? "")"
}

/** One line of 首頁's 最近活動; [n] > 1 is a run of uploads by one person into one folder. */
struct FeedLine: Identifiable {
    let a: FileActivityItem
    var n = 1
    var id: String { a.id }
}

/** The web's feedLines: consecutive uploads by the same person into the same folder collapse into one line. */
func feedLines(_ list: [FileActivityItem], max: Int = 8) -> [FeedLine] {
    var out: [FeedLine] = []
    for a in list {
        if let last = out.last?.a, a.action == "upload", last.action == "upload", last.by == a.by, last.lib == a.lib,
           parentPath(of: last.path) == parentPath(of: a.path) {
            out[out.count - 1].n += 1
        } else {
            out.append(FeedLine(a: a))
        }
    }
    return Array(out.prefix(max))
}

/** "你上傳了 12 個項目到「旅行」", "kid 修改了「預算.xlsx」". */
func feedText(_ l: FeedLine, libName: String) -> String {
    let a = l.a
    let name = "「\((a.path as NSString).lastPathComponent)」"
    let what: String
    switch a.action {
    case "upload" where l.n > 1:
        let dir = parentPath(of: a.path)
        what = "上傳了 \(l.n) 個項目到「\(dir.isEmpty ? libName : (dir as NSString).lastPathComponent)」"
    case "upload": what = "上傳了\(name)"
    case "modify": what = "修改了\(name)"
    case "mkdir": what = "建立了資料夾\(name)"
    case "copy": what = "複製了\(name)"
    case "move": what = "搬移了\(name)"
    case "rename": what = "將「\(a.detail ?? "")」重新命名為\(name)"
    case "restore": what = "復原了\(name)"
    case "delete": what = "將\(name)移到「最近刪除」"
    case "link": what = "建立了\(name)的分享連結"
    case "share": what = "與 \(a.detail ?? "其他人") 共用\(name)"
    default: what = "\(a.action)\(name)"
    }
    return (a.mine ? "你" : "\(a.by) ") + what
}

// MARK: - Filter Chips (the web's 類型, 擁有者, 修改時間 and 只看我的)

struct FileFilter: Equatable {
    var kind = ""
    var owner = ""
    var days = 0
    var mine = false
    var on: Bool { !kind.isEmpty || !owner.isEmpty || days > 0 || mine }

    func keeps(_ e: Entry) -> Bool {
        if !kind.isEmpty && fileKindGroup(e) != kind { return false }
        if !owner.isEmpty && e.owner != owner { return false }
        if mine && e.owner != Auth.shared.session?.username { return false }
        if days > 0 && (parseDate(e.mtime) ?? .distantPast) < Date.now.addingTimeInterval(-Double(days) * 86400) { return false }
        return true
    }

    static let kinds = ["資料夾", "影像", "影片", "音訊", "文件", "封存檔", "其他"]
    static let dayChoices: [(Int, String)] = [(0, "不限"), (1, "今天"), (7, "過去 7 天"), (30, "過去 30 天"), (365, "過去一年")]
}

/** A pill-shaped filter button; filled while its filter is on. */
func filterChip(_ title: String, on: Bool, menu: Bool = false) -> some View {
    HStack(spacing: 4) {
        if on { Image(systemName: "checkmark") }
        Text(title)
        if menu { Image(systemName: "chevron.down").font(.caption2.weight(.semibold)) }
    }
    .font(.subheadline.weight(.medium))
    .foregroundStyle(on ? Color.white : Color.primary)
    .padding(.horizontal, 12)
    .padding(.vertical, 7)
    .background(on ? Color.accent : Color.card, in: .capsule)
    .contentShape(.capsule)
}

struct FileFilterChips: View {
    @Binding var filter: FileFilter
    /** Owners of the listed items, for the 擁有者 menu. */
    let owners: [String]

    private var me: String? { Auth.shared.session?.username }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Menu {
                    Picker("類型", selection: $filter.kind) {
                        Text("所有類型").tag("")
                        ForEach(FileFilter.kinds, id: \.self) { Text($0).tag($0) }
                    }
                } label: { filterChip(filter.kind.isEmpty ? "類型" : filter.kind, on: !filter.kind.isEmpty, menu: true) }
                Menu {
                    Picker("擁有者", selection: $filter.owner) {
                        Text("所有人").tag("")
                        ForEach(owners, id: \.self) { o in Text(o == me ? "我" : o).tag(o) }
                    }
                } label: { filterChip(filter.owner.isEmpty ? "擁有者" : filter.owner == me ? "我" : filter.owner, on: !filter.owner.isEmpty, menu: true) }
                Menu {
                    Picker("修改時間", selection: $filter.days) {
                        ForEach(FileFilter.dayChoices, id: \.0) { Text($0.1).tag($0.0) }
                    }
                } label: { filterChip(filter.days == 0 ? "修改時間" : FileFilter.dayChoices.first { $0.0 == filter.days }?.1 ?? "", on: filter.days > 0, menu: true) }
                Button { filter.mine.toggle() } label: { filterChip("只看我的", on: filter.mine) }
                if filter.on {
                    Button { filter = FileFilter() } label: { filterChip("清除", on: false) }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - View / Sort / Group Preferences (mirrors Apple iOS Files app)

enum FilesViewMode: String, CaseIterable {
    case grid, list
    var label: String { self == .grid ? "圖像" : "列表" }
    var icon: String { self == .grid ? "square.grid.2x2" : "list.bullet" }
}

enum FilesSort: String, CaseIterable {
    case name, kind, date, size
    var label: String {
        switch self {
        case .name: "名稱"
        case .kind: "種類"
        case .date: "日期"
        case .size: "大小"
        }
    }
}

enum FilesGrouping: String, CaseIterable {
    case none, kind, date, size
    var label: String {
        switch self {
        case .none: "無"
        case .kind: "種類"
        case .date: "日期"
        case .size: "大小"
        }
    }
}

// MARK: - File Type & Metadata Helpers

/** The icon and tint for a file by its extension. */
func iconFor(_ name: String) -> (String, Color) {
    switch fileExtension(name) {
    case "jpg", "jpeg", "png", "heic", "heif", "gif", "webp", "tif", "tiff", "avif", "dng", "arw", "cr2", "cr3", "nef", "raf":
        ("photo", .green)
    case "mp4", "mov", "mkv", "avi", "m4v", "webm":
        ("film", .purple)
    case "mp3", "m4a", "flac", "wav", "aac", "ogg", "alac":
        ("music.note", .pink)
    case "zip", "7z", "rar", "tar", "gz", "bz2", "xz", "dmg", "iso":
        ("doc.zipper", .orange)
    case "pdf":
        ("doc.richtext", .red)
    case "xls", "xlsx", "csv", "numbers":
        ("tablecells", .green)
    case "ppt", "pptx", "key":
        ("play.rectangle", .orange)
    case "doc", "docx", "pages", "rtf", "txt", "md":
        ("doc.text", .blue)
    case "swift", "go", "kt", "rs", "js", "ts", "tsx", "jsx", "py", "json", "yaml", "yml", "xml", "html", "css", "sh", "sql":
        ("chevron.left.forwardslash.chevron.right", .indigo)
    default:
        ("doc", .gray)
    }
}

func fileExtension(_ name: String) -> String {
    (name as NSString).pathExtension.lowercased()
}

func isImageFileName(_ name: String) -> Bool {
    NekoRules.imageExtensions.contains("." + fileExtension(name))
}

func isVideoFileName(_ name: String) -> Bool {
    NekoRules.videoExtensions.contains("." + fileExtension(name))
}

func fileKindLabel(_ e: Entry) -> String {
    if e.dir { return "資料夾" }
    let ext = fileExtension(e.name)
    switch ext {
    case "jpg", "jpeg": return "JPEG 影像"
    case "png": return "PNG 影像"
    case "heic", "heif": return "HEIF 影像"
    case "gif": return "GIF 影像"
    case "webp": return "WebP 影像"
    case "dng", "arw", "cr2", "cr3", "nef", "raf": return "RAW 影像"
    case "mp4", "m4v": return "MPEG-4 影片"
    case "mov": return "QuickTime 影片"
    case "mkv", "avi", "webm": return "影片"
    case "mp3": return "MP3 音訊"
    case "m4a", "aac": return "Apple MPEG-4 音訊"
    case "flac", "wav", "alac": return "無損音訊"
    case "pdf": return "PDF 文件"
    case "doc", "docx": return "Word 文件"
    case "xls", "xlsx": return "Excel 試算表"
    case "ppt", "pptx": return "PowerPoint 簡報"
    case "pages": return "Pages 文件"
    case "numbers": return "Numbers 試算表"
    case "key": return "Keynote 簡報"
    case "txt": return "純文字文件"
    case "md": return "Markdown 文件"
    case "zip", "7z", "rar", "tar", "gz": return "ZIP 封存檔"
    case "": return "文件"
    default: return "\(ext.uppercased()) 檔案"
    }
}

func fileKindGroup(_ e: Entry) -> String {
    if e.dir { return "資料夾" }
    let ext = fileExtension(e.name)
    if isImageFileName(e.name) { return "影像" }
    if isVideoFileName(e.name) { return "影片" }
    switch ext {
    case "mp3", "m4a", "flac", "wav", "aac", "ogg", "alac": return "音訊"
    case "pdf", "doc", "docx", "pages", "rtf", "txt", "md", "xls", "xlsx", "csv", "numbers", "ppt", "pptx", "key": return "文件"
    case "zip", "7z", "rar", "tar", "gz", "bz2", "xz", "dmg", "iso": return "封存檔"
    default: return "其他"
    }
}

func fileDateGroup(_ date: Date?) -> String {
    guard let date else { return "更早" }
    let cal = Calendar.current
    if cal.isDateInToday(date) { return "今天" }
    if cal.isDateInYesterday(date) { return "昨天" }
    if let week = cal.date(byAdding: .day, value: -7, to: .now), date >= week { return "過去 7 天" }
    if let month = cal.date(byAdding: .day, value: -30, to: .now), date >= month { return "過去 30 天" }
    return monthLabel(date)
}

func fileSizeGroup(_ e: Entry) -> String {
    if e.dir { return "資料夾" }
    switch e.size {
    case ..<1_000_000: return "小於 1 MB"
    case 1_000_000..<100_000_000: return "1 MB – 100 MB"
    case 100_000_000..<1_000_000_000: return "100 MB – 1 GB"
    default: return "大於 1 GB"
    }
}

func fileShortDate(_ iso: String) -> String {
    guard let d = parseDate(iso) else { return "" }
    let c = Calendar.current.dateComponents([.year, .month, .day], from: d)
    return String(format: "%04d/%02d/%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
}

func fileSubtitle(_ e: Entry) -> String {
    let date = fileShortDate(e.mtime)
    if e.dir {
        if let n = e.items {
            return date.isEmpty ? "\(n) 個項目" : "\(date) - \(n) 個項目"
        }
        return date.isEmpty ? "資料夾" : date
    }
    let sz = fmtBytes(e.size)
    return date.isEmpty ? sz : "\(date) - \(sz)"
}

func fileGridSubtitle(_ e: Entry, sort: FilesSort) -> String {
    if e.dir {
        if let n = e.items { return "\(n) 個項目" }
        return fileShortDate(e.mtime)
    }
    switch sort {
    case .size: return fmtBytes(e.size)
    case .date: return fileShortDate(e.mtime)
    default: return "\(fileShortDate(e.mtime)) - \(fmtBytes(e.size))"
    }
}

struct EntryGroup: Identifiable {
    let id: String
    let title: String
    let entries: [Entry]
}

func sortEntries(_ list: [Entry], by sort: FilesSort, ascending: Bool, foldersFirst: Bool) -> [Entry] {
    list.sorted { a, b in
        if foldersFirst && a.dir != b.dir { return a.dir }
        let cmp: ComparisonResult
        switch sort {
        case .name:
            cmp = a.name.localizedStandardCompare(b.name)
        case .kind:
            let ka = fileKindLabel(a), kb = fileKindLabel(b)
            cmp = ka == kb ? a.name.localizedStandardCompare(b.name) : ka.localizedStandardCompare(kb)
        case .date:
            let da = a.mtime, db = b.mtime
            cmp = da == db ? a.name.localizedStandardCompare(b.name) : (da < db ? .orderedAscending : .orderedDescending)
        case .size:
            if a.size == b.size { cmp = a.name.localizedStandardCompare(b.name) }
            else { cmp = a.size < b.size ? .orderedAscending : .orderedDescending }
        }
        return ascending ? cmp == .orderedAscending : cmp == .orderedDescending
    }
}

func groupEntries(_ sorted: [Entry], by grouping: FilesGrouping) -> [EntryGroup] {
    guard grouping != .none else { return [EntryGroup(id: "", title: "", entries: sorted)] }
    var order: [String] = []
    var buckets: [String: [Entry]] = [:]
    for e in sorted {
        let key: String
        switch grouping {
        case .none: key = ""
        case .kind: key = fileKindGroup(e)
        case .date: key = fileDateGroup(parseDate(e.mtime))
        case .size: key = fileSizeGroup(e)
        }
        if buckets[key] == nil { order.append(key) }
        buckets[key, default: []].append(e)
    }
    return order.map { EntryGroup(id: $0, title: $0, entries: buckets[$0] ?? []) }
}

func parentPath(of path: String) -> String {
    guard let idx = path.lastIndex(of: "/") else { return "" }
    return String(path[..<idx])
}

func breadcrumbLabel(libName: String, path: String) -> String {
    let parent = parentPath(of: path)
    if parent.isEmpty { return libName }
    return ([libName] + parent.split(separator: "/").map(String.init)).joined(separator: " › ")
}

// MARK: - Apple iOS Files Iconic Graphics

/** Apple iOS Files folder icon matching iOS 26 slate-blue (dark) / sky-blue (light) styling. */
struct IOSFolderIcon: View {
    var size: CGFloat = 68
    var shared = false
    var isPhoto = false

    @Environment(\.colorScheme) private var scheme

    private var tabColor: Color {
        scheme == .dark ? Color(red: 0.52, green: 0.65, blue: 0.72) : Color(red: 0.25, green: 0.66, blue: 0.96)
    }
    private var bodyTop: Color {
        scheme == .dark ? Color(red: 0.68, green: 0.79, blue: 0.85) : Color(red: 0.42, green: 0.79, blue: 1.0)
    }
    private var bodyBottom: Color {
        scheme == .dark ? Color(red: 0.56, green: 0.69, blue: 0.76) : Color(red: 0.16, green: 0.56, blue: 0.94)
    }

    var body: some View {
        let w = size
        let h = size * 0.80
        let r = max(3, size * 0.10)
        ZStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 0) {
                UnevenRoundedRectangle(
                    topLeadingRadius: r * 0.9,
                    bottomLeadingRadius: 0,
                    bottomTrailingRadius: 0,
                    topTrailingRadius: r * 0.9
                )
                .fill(tabColor)
                .frame(width: w * 0.42, height: h * 0.20)
                RoundedRectangle(cornerRadius: r)
                    .fill(tabColor)
                    .frame(width: w, height: h * 0.86)
                    .offset(y: -h * 0.06)
            }
            .frame(width: w, height: h, alignment: .topLeading)

            RoundedRectangle(cornerRadius: r)
                .fill(LinearGradient(colors: [bodyTop, bodyBottom], startPoint: .top, endPoint: .bottom))
                .overlay(alignment: .top) {
                    RoundedRectangle(cornerRadius: r)
                        .stroke(.white.opacity(scheme == .dark ? 0.20 : 0.32), lineWidth: max(0.5, size * 0.015))
                        .mask(VStack(spacing: 0) { Color.white.frame(height: 2); Color.clear })
                }
                .overlay {
                    if shared {
                        Image(systemName: "person.2.fill")
                            .font(.system(size: size * 0.28, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.65))
                    } else if isPhoto {
                        Image(systemName: "photo")
                            .font(.system(size: size * 0.28, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.65))
                    }
                }
                .frame(width: w, height: h * 0.77)
                .shadow(color: size >= 60 ? .black.opacity(0.14) : .clear, radius: max(1, size * 0.04), y: max(0.5, size * 0.02))
        }
        .frame(width: w, height: h)
    }
}

/** Apple iOS Files paper document icon (crisp light paper even in dark mode, matching iOS 26 Files). */
struct IOSDocumentCard: View {
    let name: String
    var size: CGFloat = 68

    @Environment(\.colorScheme) private var scheme

    private var paperFill: Color {
        scheme == .dark ? Color(white: 0.92) : .white
    }

    var body: some View {
        let (icon, tint) = iconFor(name)
        let ext = fileExtension(name).uppercased()
        let w = size * 0.78
        let h = size
        let r = max(3.5, size * 0.10)
        let fold = max(7, size * 0.22)

        ZStack {
            RoundedRectangle(cornerRadius: r)
                .fill(paperFill)
                .overlay(
                    RoundedRectangle(cornerRadius: r)
                        .stroke(Color.black.opacity(scheme == .dark ? 0.18 : 0.10), lineWidth: 0.5)
                )
                .shadow(color: size >= 60 ? .black.opacity(0.14) : .clear, radius: max(1, size * 0.03), y: max(0.5, size * 0.02))

            VStack(spacing: max(1.5, size * 0.04)) {
                Image(systemName: icon)
                    .font(.system(size: size * 0.34, weight: .medium))
                    .foregroundStyle(tint)
                if !ext.isEmpty && size >= 40 {
                    Text(String(ext.prefix(5)))
                        .font(.system(size: max(7, size * 0.14), weight: .bold, design: .rounded))
                        .foregroundStyle(Color(white: 0.45))
                        .lineLimit(1)
                }
            }
            .padding(.top, size >= 40 ? size * 0.06 : 0)
        }
        .overlay(alignment: .topTrailing) {
            Path { p in
                p.move(to: CGPoint(x: 0, y: 0))
                p.addLine(to: CGPoint(x: fold, y: fold))
                p.addLine(to: CGPoint(x: 0, y: fold))
                p.closeSubpath()
            }
            .fill(Color.black.opacity(0.10))
            .frame(width: fold, height: fold)
            .clipShape(.rect(cornerRadius: r * 0.3))
        }
        .frame(width: w, height: h)
    }
}

private extension Color {
    static let filesPaper: Color = {
        #if os(iOS)
        Color(uiColor: .secondarySystemGroupedBackground)
        #else
        Color(nsColor: .controlBackgroundColor)
        #endif
    }()
}

/** Unified file/folder visual for Grid, List and Inspector headers. */
struct FileItemGraphic: View {
    let entry: Entry
    let lib: String
    var size: CGFloat = 68

    var body: some View {
        if entry.dir {
            IOSFolderIcon(size: size, shared: entry.shared == true)
        } else if let asset = entry.asset, !asset.isEmpty {
            mediaThumb(url: Api.thumbURL(asset))
        } else if isImageFileName(entry.name), entry.size > 0, entry.size <= 2_500_000, let url = Api.downloadURL(lib, entry.path) {
            mediaThumb(url: url)
        } else {
            IOSDocumentCard(name: entry.name, size: size)
        }
    }

    private func mediaThumb(url: URL?) -> some View {
        let r = max(6, size * 0.12)
        return RemoteImage(url: url, maxPixel: size > 60 ? 256 : 128)
            .frame(width: size, height: size)
            .clipShape(.rect(cornerRadius: r))
            .overlay(
                RoundedRectangle(cornerRadius: r)
                    .stroke(Color.primary.opacity(0.10), lineWidth: 0.5)
            )
            .overlay(alignment: .bottomTrailing) {
                if isVideoFileName(entry.name) {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: max(12, size * 0.24)))
                        .foregroundStyle(.white)
                        .shadow(radius: 2)
                        .padding(max(3, size * 0.06))
                }
            }
            .shadow(color: size >= 60 ? .black.opacity(0.10) : .clear, radius: max(1, size * 0.04), y: max(0.5, size * 0.02))
    }
}

/** iOS Files Grid cell (Icon view). */
struct FileGridCell: View {
    let entry: Entry
    let lib: String
    let subtitle: String
    var selecting = false
    var selected = false

    var body: some View {
        VStack(spacing: 6) {
            ZStack(alignment: .bottomTrailing) {
                FileItemGraphic(entry: entry, lib: lib, size: 74)
                    .frame(width: 82, height: 78)
                    .opacity(selecting && selected ? 0.82 : 1)

                if selecting {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(selected ? Color.white : Color.secondary, selected ? Color.accent : Color.filesPaper.opacity(0.9))
                        .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
                        .offset(x: 4, y: 4)
                } else if entry.starred == true {
                    Image(systemName: "star.fill")
                        .font(.caption2)
                        .foregroundStyle(.white)
                        .padding(4)
                        .background(Color.orange, in: .circle)
                        .shadow(radius: 1.5)
                        .offset(x: 2, y: 2)
                }
            }

            VStack(spacing: 2) {
                Text(entry.name)
                    .font(.footnote)
                    .foregroundStyle(selected ? Color.white : Color.primary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(selected ? Color.accent : .clear, in: .rect(cornerRadius: 5))

                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .padding(.vertical, 6)
        .contentShape(.rect)
    }
}

/** iOS Files List row matching iOS 26 Files app: aligned disclosure gutter, icon, name + date-size, trailing cloud action. */
struct FileListRow: View {
    let entry: Entry
    let lib: String
    var subtitle: String? = nil
    var selecting = false
    var selected = false
    var showChevron = false
    var reserveExpandGutter = false
    var expanded: Bool? = nil
    var onToggleExpand: (() -> Void)? = nil
    var downloading = false
    var onCloudTap: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 8) {
            if selecting {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(selected ? Color.accent : Color.secondary)
                    .frame(width: 24)
            } else if let expanded, let onToggleExpand {
                Button(action: onToggleExpand) {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.accent)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .frame(width: 20, height: 32)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
            } else if reserveExpandGutter {
                Color.clear
                    .frame(width: 20, height: 1)
            }

            HStack(spacing: 14) {
                FileItemGraphic(entry: entry, lib: lib, size: 44)
                    .frame(width: 46, height: 44)

                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.name)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    HStack(spacing: 5) {
                        Text(subtitle ?? fileSubtitle(entry))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        if entry.starred == true {
                            Image(systemName: "star.fill")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
                        if entry.shared == true {
                            Image(systemName: "person.2.fill")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Spacer(minLength: 4)

            if !selecting {
                if downloading {
                    ProgressView()
                        .controlSize(.small)
                } else if let onCloudTap {
                    Button(action: onCloudTap) {
                        Image(systemName: "icloud.and.arrow.down")
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .frame(width: 28, height: 28)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("下載")
                } else if showChevron && entry.dir {
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(.vertical, 4)
        .contentShape(.rect)
    }
}

// MARK: - Browse Home (Apple iOS Files "瀏覽" Screen)

struct FilesScreen: View {
    @Binding var path: [Route]
    @State private var cache = FilesCache.shared
    @State private var query = ""
    @State private var searchHits: [Entry]?
    @State private var searchTruncated = false
    @State private var searching = false
    @State private var preview: URL?
    @State private var infoTarget: (lib: String, libName: String, entry: Entry, canWrite: Bool)?
    @State private var shareTarget: (lib: String, entry: Entry, canWrite: Bool)?
    @State private var favoritesExpanded = true
    @State private var locationsExpanded = true
    @State private var browseMoreExpanded = true
    @State private var loaded = false

    private var libs: [Library] { cache.libs }
    private var starred: [Entry] { cache.starred ?? [] }
    private var trashCount: Int { cache.trash?.count ?? 0 }

    private var libMap: [String: Library] {
        Dictionary(uniqueKeysWithValues: libs.map { ($0.id, $0) })
    }

    var body: some View {
        List {
            if let hits = searchHits {
                searchResultsSection(hits)
            } else {
                favoritesSection
                locationsSection
                browseMoreSection
            }
        }
        .listStyle(.sidebar)
        .overlay {
            if searchHits?.isEmpty == true && !searching {
                ContentUnavailableView.search(text: query)
            }
        }
        .navigationTitle("檔案")
        #if os(iOS)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "搜尋")
        #else
        .searchable(text: $query, prompt: "搜尋")
        #endif
        .toolbar { browseToolbar }
        .task { await loadAll() }
        .refreshable { await loadAll() }
        .task(id: query) { await runSearch() }
        .quickLookPreview($preview)
        .sheet(isPresented: Binding(get: { shareTarget != nil }, set: { if !$0 { shareTarget = nil } })) {
            if let t = shareTarget {
                ItemShareSheet(lib: t.lib, path: t.entry.path, name: t.entry.name, dir: t.entry.dir, canWrite: t.canWrite)
            }
        }
        .sheet(isPresented: Binding(get: { infoTarget != nil }, set: { if !$0 { infoTarget = nil } })) {
            if let t = infoTarget {
                FileInfoSheet(lib: t.lib, libName: t.libName, entry: t.entry, canWrite: t.canWrite) {
                    Task { await loadAll() }
                }
            }
        }
    }

    @ToolbarContentBuilder private var browseToolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Menu {
                Button("重新整理", systemImage: "arrow.clockwise") {
                    Task { await loadAll() }
                }
                Divider()
                Button("帳號", systemImage: "person.crop.circle") {
                    path.append(Route.account)
                }
            } label: {
                Image(systemName: "ellipsis")
            }
            .accessibilityLabel("更多")
        }
    }

    @ViewBuilder private var browseMoreSection: some View {
        Section(isExpanded: $browseMoreExpanded) {
            NavigationLink(value: Route.filesHome) {
                Label {
                    Text("首頁")
                } icon: {
                    Image(systemName: "house")
                        .foregroundStyle(Color.accent)
                }
            }
            NavigationLink(value: Route.filesRecent) {
                Label {
                    Text("最近項目")
                } icon: {
                    Image(systemName: "clock")
                        .foregroundStyle(Color.accent)
                }
            }
            NavigationLink(value: Route.filesShared) {
                Label {
                    Text("共用")
                } icon: {
                    Image(systemName: "person.2")
                        .foregroundStyle(Color.accent)
                }
            }
            NavigationLink(value: Route.shares) {
                Label {
                    Text("我的連結")
                } icon: {
                    Image(systemName: "link")
                        .foregroundStyle(Color.accent)
                }
            }
        } header: {
            Text("檢視")
                .font(.title3.bold())
                .foregroundStyle(.primary)
                .textCase(nil)
        }
    }

    @ViewBuilder private var locationsSection: some View {
        Section(isExpanded: $locationsExpanded) {
            ForEach(libs) { l in
                NavigationLink(value: Route.drive(lib: l.id, dir: "")) {
                    Label {
                        Text(l.name)
                            .lineLimit(1)
                    } icon: {
                        Image(systemName: l.photos ? "photo.on.rectangle" : "icloud")
                            .foregroundStyle(Color.accent)
                    }
                }
            }

            NavigationLink(value: Route.filesTrash) {
                HStack {
                    Label {
                        Text("最近刪除")
                    } icon: {
                        Image(systemName: "trash")
                            .foregroundStyle(Color.accent)
                    }
                    Spacer()
                    if trashCount > 0 {
                        Text("\(trashCount)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text("位置")
                .font(.title3.bold())
                .foregroundStyle(.primary)
                .textCase(nil)
        }
    }

    @ViewBuilder private var favoritesSection: some View {
        Section(isExpanded: $favoritesExpanded) {
            if starred.isEmpty {
                if loaded {
                    Label("按住檔案或資料夾，然後選擇「加入喜好項目」。", systemImage: "star")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else {
                ForEach(starred, id: \.self) { e in
                    let libId = e.lib ?? ""
                    let libName = libMap[libId]?.name ?? ""
                    let whereText = breadcrumbLabel(libName: libName, path: e.path)
                    Group {
                        if e.dir {
                            NavigationLink(value: Route.drive(lib: libId, dir: e.path)) {
                                favoriteRow(e, subtitle: whereText)
                            }
                        } else {
                            Button { openEntry(libId, e) } label: {
                                favoriteRow(e, subtitle: whereText)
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
                                Task { await shareEntry(libId, e) }
                            }
                        }
                        Button("分享連結與權限", systemImage: "person.crop.circle.badge.plus") {
                            shareTarget = (libId, e, libMap[libId]?.role != "view")
                        }
                        Button("從喜好項目移除", systemImage: "star.slash", role: .destructive) {
                            Task { await unstar(libId, e) }
                        }
                    }
                    .swipeActions {
                        Button("移除", systemImage: "star.slash", role: .destructive) {
                            Task { await unstar(libId, e) }
                        }
                    }
                }
            }
        } header: {
            Text("喜好項目")
                .font(.title3.bold())
                .foregroundStyle(.primary)
                .textCase(nil)
        }
    }

    private func favoriteRow(_ e: Entry, subtitle: String) -> some View {
        let (icon, tint) = e.dir ? ("folder.fill", Color.accent) : iconFor(e.name)
        return HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.body)
                .foregroundStyle(tint)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(e.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 1)
    }

    @ViewBuilder private func searchResultsSection(_ hits: [Entry]) -> some View {
        Section {
            ForEach(hits, id: \.self) { e in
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
                        Button { openEntry(libId, e) } label: {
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
                            Task { await shareEntry(libId, e) }
                        }
                    }
                    Button("分享連結與權限", systemImage: "person.crop.circle.badge.plus") {
                        shareTarget = (libId, e, libMap[libId]?.role != "view")
                    }
                    let isStarred = e.starred == true
                    Button(isStarred ? "從喜好項目移除" : "加入喜好項目", systemImage: isStarred ? "star.slash" : "star") {
                        Task {
                            await attempt {
                                try await Api.setFileStarred(libId, e.path, !isStarred)
                                await loadAll()
                            }
                        }
                    }
                }
            }
        } header: {
            Text(searching ? "正在搜尋…" : searchTruncated ? "找到超過 \(hits.count) 個項目" : "找到 \(hits.count) 個項目")
        }
    }

    private func loadAll() async {
        async let fetchedLibs = try? Api.libraries()
        async let fetchedStars = try? Api.starredFiles()
        async let fetchedTrash = try? Api.trashFiles()
        if let l = await fetchedLibs { cache.libs = l }
        if let s = await fetchedStars { cache.starred = s }
        if let t = await fetchedTrash { cache.trash = t }
        loaded = true

        // Prefetch library roots, starred folders, Recents and Shared quietly after initial settle.
        Task {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            await cache.prefetchBrowseHome()
            for e in starred where e.dir {
                if let lid = e.lib, !lid.isEmpty {
                    await cache.prefetch(lib: lid, dir: e.path)
                }
            }
        }
    }

    private func runSearch() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { searchHits = nil; searchTruncated = false; searching = false; return }
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        searching = true
        defer { searching = false }
        do {
            let reply = try await Api.searchFiles(q)
            if !Task.isCancelled {
                searchHits = reply.entries ?? []
                searchTruncated = reply.truncated == true
            }
        } catch is CancellationError {
        } catch {
            Toast.shared.show(error.localizedDescription)
        }
    }

    private func openEntry(_ libId: String, _ e: Entry) {
        Task {
            await attempt {
                if let u = Api.downloadURL(libId, e.path) {
                    preview = try await Api.download(u, name: e.name)
                    await Api.fileOpened(libId, e.path)
                }
            }
        }
    }

    private func shareEntry(_ libId: String, _ e: Entry) async {
        await attempt {
            if let u = Api.downloadURL(libId, e.path) {
                presentShare([try await Api.download(u, name: e.name)])
            }
        }
    }

    private func unstar(_ libId: String, _ e: Entry) async {
        await attempt {
            try await Api.setFileStarred(libId, e.path, false)
            cache.starred?.removeAll { $0.lib == libId && $0.path == e.path }
        }
    }
}

// MARK: - Files Home (the web's 首頁)

/** Folders and files the user is likely after, and what changed lately in every library they can see. */
struct FilesHomeScreen: View {
    @Binding var path: [Route]
    @State private var cache = FilesCache.shared
    @State private var feed: [FileActivityItem]?
    @State private var preview: URL?

    private struct Folder: Identifiable {
        let lib: String
        let path: String
        let sub: String
        var shared = false
        var id: String { lib + "\n" + path }
    }

    private func libName(_ id: String) -> String { cache.libs.first { $0.id == id }?.name ?? "" }

    /** Where my recent files live, then folders shared with me, most recent first. */
    private var folders: [Folder] {
        var seen = Set<String>()
        var out: [Folder] = []
        for r in cache.recentItems ?? [] {
            let lib = r.lib ?? ""
            let p = r.dir ? r.path : parentPath(of: r.path)
            guard !p.isEmpty, !p.hasPrefix(".neko"), seen.insert(lib + "\n" + p).inserted else { continue }
            out.append(Folder(lib: lib, path: p, sub: breadcrumbLabel(libName: libName(lib), path: p)))
        }
        for s in cache.shared ?? [] where s.kind == "item" && s.dir {
            guard let lib = s.lib, let p = s.path, seen.insert(lib + "\n" + p).inserted else { continue }
            out.append(Folder(lib: lib, path: p, sub: "由 \(s.by) 共用", shared: true))
        }
        return Array(out.prefix(4))
    }

    var body: some View {
        let fold = folders
        let files = Array((cache.recentItems ?? []).filter { !$0.dir }.prefix(4))
        let lines = feedLines(feed ?? [])
        List {
            if !fold.isEmpty {
                Section("建議資料夾") {
                    ForEach(fold) { f in folderRow(f) }
                }
            }
            Section("建議檔案") {
                if files.isEmpty {
                    Text("你開啟或上傳的檔案，以及其他人修改的檔案，會出現在這裡。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(files) { r in
                        Button { open(r.entry) } label: {
                            FileListRow(entry: r.entry, lib: r.lib ?? "", subtitle: whyLine(r))
                        }
                        .foregroundStyle(.primary)
                    }
                }
            }
            Section("最近活動") {
                if lines.isEmpty {
                    Text(feed == nil ? "正在載入…" : "沒有最近活動。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(lines) { l in
                        Button { tap(l) } label: { feedRow(l) }
                            .foregroundStyle(.primary)
                    }
                }
            }
        }
        #if os(iOS)
        .listStyle(.insetGrouped)
        #endif
        .navigationTitle("首頁")
        .task { await load() }
        .refreshable { await load() }
        .quickLookPreview($preview)
    }

    private func folderRow(_ f: Folder) -> some View {
        NavigationLink(value: Route.drive(lib: f.lib, dir: f.path)) {
            HStack(spacing: 12) {
                IOSFolderIcon(size: 34, shared: f.shared)
                VStack(alignment: .leading, spacing: 2) {
                    Text((f.path as NSString).lastPathComponent)
                        .lineLimit(1)
                    Text(f.sub)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
    }

    private func feedRow(_ l: FeedLine) -> some View {
        HStack(spacing: 12) {
            Avatar(name: l.a.by, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(feedText(l, libName: libName(l.a.lib)))
                    .font(.subheadline)
                    .lineLimit(2)
                Text(parseDate(l.a.at)?.formatted(.relative(presentation: .named)) ?? "")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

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

    private func open(_ e: Entry) {
        let libId = e.lib ?? ""
        Task {
            await attempt {
                if let u = Api.downloadURL(libId, e.path) {
                    preview = try await Api.download(u, name: e.name)
                    await Api.fileOpened(libId, e.path)
                }
            }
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
        feed = await f ?? []
    }
}
