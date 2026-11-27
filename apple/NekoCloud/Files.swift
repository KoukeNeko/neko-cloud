import SwiftUI
import QuickLook
import UniformTypeIdentifiers

/** The icon and tint for a file by its extension. */
func iconFor(_ name: String) -> (String, Color) {
    switch (name as NSString).pathExtension.lowercased() {
    case "jpg", "jpeg", "png", "heic", "gif", "webp", "dng", "arw", "cr2", "cr3", "nef", "raf": ("photo", .green)
    case "mp4", "mov", "mkv", "avi", "m4v": ("film", .purple)
    case "mp3", "m4a", "flac", "wav", "aac": ("music.note", .pink)
    case "zip", "7z", "rar", "tar", "gz": ("doc.zipper", .orange)
    case "pdf", "doc", "docx", "txt", "md", "pages", "xls", "xlsx", "ppt", "pptx", "key", "numbers": ("doc.text", .accent)
    default: ("doc", .gray)
    }
}

private struct FileRow: View {
    let e: Entry
    var subtitle: String? = nil
    var body: some View {
        let (icon, tint) = e.dir ? ("folder.fill", Color.accent) : iconFor(e.name)
        HStack(spacing: 12) {
            Image(systemName: icon).font(.title3).foregroundStyle(tint).frame(width: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(e.name).lineLimit(1)
                if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
        }
    }
}

private struct Hit: Hashable { let lib: Library; let e: Entry }

struct FilesScreen: View {
    @State private var libs: [Library] = []
    @State private var query = ""
    @State private var hits: [Hit]?
    @State private var searching = false
    @State private var preview: URL?

    var body: some View {
        List {
            if let hits {
                Section(searching ? "搜尋中…" : "找到 \(hits.count) 項") {
                    ForEach(hits, id: \.self) { h in
                        let where_ = ([h.lib.name] + h.e.path.split(separator: "/").dropLast().map(String.init)).joined(separator: " › ")
                        if h.e.dir {
                            NavigationLink(value: Route.drive(lib: h.lib.id, dir: h.e.path)) { FileRow(e: h.e, subtitle: where_) }
                        } else {
                            Button { open(h.lib, h.e) } label: { FileRow(e: h.e, subtitle: where_) }.foregroundStyle(.primary)
                        }
                    }
                }
            } else if !libs.isEmpty {
                // Libraries on one disk share its numbers; count each disk once.
                let disks = Dictionary(grouping: libs.filter { ($0.total ?? 0) > 0 }, by: { "\($0.total!)-\($0.free ?? 0)" }).values.map { $0[0] }
                let total = disks.reduce(0) { $0 + ($1.total ?? 0) }, used = total - disks.reduce(0) { $0 + ($1.free ?? 0) }
                Section {
                    ForEach(libs) { l in
                        NavigationLink(value: Route.drive(lib: l.id, dir: "")) {
                            VStack(alignment: .leading, spacing: 6) {
                                Label(l.name, systemImage: l.photos ? "photo.on.rectangle" : "externaldrive")
                                if let t = l.total, t > 0 {
                                    ProgressView(value: Double(t - (l.free ?? 0)), total: Double(t))
                                    Text("\(fmtBytes(t - (l.free ?? 0))) / \(fmtBytes(t))").font(.caption).foregroundStyle(.secondary)
                                }
                            }.padding(.vertical, 4)
                        }
                    }
                } header: {
                    Text("儲存空間")
                } footer: {
                    if total > 0 { Text("共 \(fmtBytes(used)) / \(fmtBytes(total))") }
                }
            }
        }
        .overlay { if hits?.isEmpty == true && !searching { ContentUnavailableView.search(text: query) } }
        .navigationTitle("檔案")
        .searchable(text: $query, prompt: "在 NAS 上搜尋檔案")
        .toolbar { ToolbarItem(placement: .primaryAction) { AccountButton() } }
        .task { await attempt { libs = try await Api.libraries() } }
        .refreshable { await attempt { libs = try await Api.libraries() } }
        // shortcut: search walks folders from the device (up to 300 per library), names only; a server search endpoint would scale to big drives.
        .task(id: query) {
            let q = query.trimmingCharacters(in: .whitespaces).lowercased()
            guard !q.isEmpty else { hits = nil; searching = false; return }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            searching = true; defer { searching = false }
            var found: [Hit] = []
            hits = []
            for l in libs {
                var queue = ["."], walked = 0
                while !queue.isEmpty && walked < 300 && !Task.isCancelled {
                    walked += 1
                    guard let es = try? await Api.list(l.id, queue.removeFirst()) else { continue }
                    for e in es where !e.name.hasPrefix(".neko") {
                        if e.dir { queue.append(e.path) }
                        if e.name.lowercased().contains(q) { found.append(Hit(lib: l, e: e)) }
                    }
                    hits = found
                }
            }
        }
        .quickLookPreview($preview)
    }

    private func open(_ l: Library, _ e: Entry) {
        Task { await attempt { if let u = Api.downloadURL(l.id, e.path) { preview = try await Api.download(u, name: e.name) } } }
    }
}

/** One folder of a library, with the library switcher, upload, new folder, rename and delete. */
struct DriveScreen: View {
    @State var lib: String
    let dir: String
    @State private var libs: [Library] = []
    @State private var entries: [Entry]?
    @State private var error: String?
    @State private var preview: URL?
    @State private var importing = false
    @State private var naming = false
    @State private var newName = ""
    @State private var renaming: Entry?
    @State private var deleting: Entry?
    @State private var uploading: String?
    @State private var sharing = false

    private var libName: String { libs.first { $0.id == lib }?.name ?? "" }
    private var role: String? { libs.first { $0.id == lib }?.role }
    private var canWrite: Bool { role != "view" } // nil: an older server without roles
    private var here: String { dir.isEmpty ? "." : dir }

    var body: some View {
        let list = (entries ?? []).filter { !$0.name.hasPrefix(".neko") }.sorted { ($0.dir ? 0 : 1, $0.name.lowercased()) < ($1.dir ? 0 : 1, $1.name.lowercased()) }
        List {
            if let uploading { Label(uploading, systemImage: "arrow.up.circle").foregroundStyle(Color.accent) }
            ForEach(list, id: \.path) { e in row(e) }
        }
        .overlay { emptyState(list.isEmpty) }
        .navigationTitle(dir.isEmpty ? libName : String(dir.split(separator: "/").last ?? ""))
        .task(id: lib) { await load() }
        .refreshable { await load() }
        .quickLookPreview($preview)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { r in
            if case .success(let urls) = r { Task { await upload(urls) } }
        }
        .toolbar { toolbar }
        .sheet(isPresented: $sharing) { LibraryMembersSheet(lib: lib, name: libName) }
        .alert("新資料夾", isPresented: $naming) {
            TextField("資料夾名稱", text: $newName)
            Button("建立") { let n = newName; Task { await attempt { try await Api.mkdir(lib, join(n)); await load() } } }
            Button("取消", role: .cancel) {}
        }
        .alert("重新命名", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("名稱", text: $newName)
            Button("儲存") {
                guard let e = renaming else { return }
                let n = newName
                Task { await attempt { try await Api.move(lib, from: e.path, to: join(n)); await load() } }
            }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("刪除「\(deleting?.name ?? "")」？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("刪除", role: .destructive) {
                guard let e = deleting else { return }
                Task { await attempt { try await Api.deleteFile(lib, e.path); await load(); Toast.shared.show("已移到垃圾桶") } }
            }
            Button("取消", role: .cancel) {}
        } message: { Text("會移到儲存空間的 .neko-trash 資料夾。") }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if dir.isEmpty && libs.count > 1 {
                Menu {
                    Picker("切換儲存空間", selection: $lib) { ForEach(libs) { Text($0.name).tag($0.id) } }
                } label: { Image(systemName: "externaldrive") }.accessibilityLabel("切換儲存空間")
            }
            #if os(iOS) // on a Mac the files live in Finder; sharing is managed on the web
            if role == "owner" {
                Button { sharing = true } label: { Image(systemName: "person.2") }.accessibilityLabel("共用")
            }
            #endif
            if canWrite {
                Menu {
                    Button("上傳檔案", systemImage: "arrow.up.doc") { importing = true }
                    Button("新資料夾", systemImage: "folder.badge.plus") { newName = ""; naming = true }
                } label: { Image(systemName: "plus") }.accessibilityLabel("新增")
            }
        }
    }

    @ViewBuilder private func emptyState(_ none: Bool) -> some View {
        if let error, entries == nil {
            EmptyState(icon: "exclamationmark.triangle", title: "無法開啟這個資料夾", message: error)
        } else if entries != nil && none {
            EmptyState(icon: "folder", title: "這個資料夾是空的", message: canWrite ? "按「新增」上傳檔案或建立資料夾。" : "")
        }
    }

    private func row(_ e: Entry) -> some View {
        Group {
            if e.dir {
                NavigationLink(value: Route.drive(lib: lib, dir: e.path)) { FileRow(e: e) }
            } else {
                Button { open(e) } label: {
                    FileRow(e: e, subtitle: "\(fmtBytes(e.size)) · \(parseDate(e.mtime)?.formatted(date: .abbreviated, time: .omitted) ?? "")")
                }.foregroundStyle(.primary)
            }
        }
        .contextMenu {
            if !e.dir { Button("分享", systemImage: "square.and.arrow.up") { Task { await share(e) } } }
            if canWrite {
                Button("重新命名", systemImage: "pencil") { newName = e.name; renaming = e }
                Button("刪除", systemImage: "trash", role: .destructive) { deleting = e }
            }
        }
        .swipeActions { if canWrite { Button("刪除", systemImage: "trash", role: .destructive) { deleting = e } } }
    }

    private func join(_ name: String) -> String { dir.isEmpty ? name : dir + "/" + name }

    private func load() async {
        if libs.isEmpty { libs = (try? await Api.libraries()) ?? [] }
        do { entries = try await Api.list(lib, here); error = nil } catch is CancellationError {} catch { self.error = error.localizedDescription; entries = nil }
    }

    private func open(_ e: Entry) {
        Task { await attempt { if let u = Api.downloadURL(lib, e.path) { preview = try await Api.download(u, name: e.name) } } }
    }

    private func share(_ e: Entry) async {
        await attempt { if let u = Api.downloadURL(lib, e.path) { presentShare([try await Api.download(u, name: e.name)]) } }
    }

    private func upload(_ urls: [URL]) async {
        var skipped = 0
        for (i, u) in urls.enumerated() {
            uploading = "上傳到 \(libName) · \(i + 1) / \(urls.count)"
            let ok = u.startAccessingSecurityScopedResource()
            defer { if ok { u.stopAccessingSecurityScopedResource() } }
            do { if try await !Api.upload(lib, join(u.lastPathComponent), file: u) { skipped += 1 } } catch { Toast.shared.show(error.localizedDescription); break }
        }
        uploading = nil
        if skipped > 0 { Toast.shared.show("\(skipped) 個檔案已經存在，沒有上傳") }
        await load()
    }
}

/** Who else can open a library, for its owner: change a member's level, remove them, or add someone. */
struct LibraryMembersSheet: View {
    let lib: String
    let name: String
    @Environment(\.dismiss) private var dismiss
    @State private var data: LibraryMembers?
    @State private var users: [String] = []
    @State private var adding = ""
    @State private var addEdit = false

    private var members: [LibraryMember] { data?.members ?? [] }
    private var candidates: [String] { users.filter { u in u != data?.owner && !members.contains { $0.username == u } } }

    var body: some View {
        NavigationStack {
            List {
                if let data {
                    Section {
                        HStack(spacing: 12) {
                            Avatar(name: data.owner ?? "管理員")
                            Text(data.owner ?? "管理員")
                            Spacer()
                            Text("擁有者").foregroundStyle(.secondary)
                        }
                        ForEach(members) { m in
                            HStack(spacing: 12) {
                                Avatar(name: m.username)
                                Picker(m.username, selection: Binding(get: { m.canEdit }, set: { v in Task { await put(m.username, v) } })) {
                                    Text("可以檢視").tag(false)
                                    Text("可以編輯").tag(true)
                                }
                            }
                            .contextMenu { Button("移除", systemImage: "person.badge.minus", role: .destructive) { Task { await remove(m) } } }
                            .swipeActions { Button("移除", systemImage: "person.badge.minus", role: .destructive) { Task { await remove(m) } } }
                        }
                    }
                    Section("加入成員") {
                        Picker("使用者", selection: $adding) {
                            if candidates.isEmpty { Text("沒有其他使用者").tag("") }
                            ForEach(candidates, id: \.self) { Text($0).tag($0) }
                        }
                        Picker("權限", selection: $addEdit) {
                            Text("可以檢視").tag(false)
                            Text("可以編輯").tag(true)
                        }
                        Button("加入") { Task { await put(adding, addEdit) } }.disabled(adding.isEmpty)
                    }
                    .disabled(candidates.isEmpty)
                }
            }
            .navigationTitle("共用「\(name)」")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .task { await load() }
        }
    }

    private func load() async {
        await attempt {
            data = try await Api.libraryMembers(lib)
            users = try await Api.users()
            if !candidates.contains(adding) { adding = candidates.first ?? "" }
        }
    }

    private func put(_ user: String, _ canEdit: Bool) async {
        await attempt { try await Api.putLibraryMember(lib, user, canEdit: canEdit); await load() }
    }

    private func remove(_ m: LibraryMember) async {
        await attempt { try await Api.removeLibraryMember(lib, m.id); await load() }
    }
}
