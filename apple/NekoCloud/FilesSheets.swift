import SwiftUI
import QuickLook

// MARK: - Get Info Sheet (Apple iOS Files "取得資訊")

struct FileInfoSheet: View {
    let lib: String
    let libName: String
    let entry: Entry
    let canWrite: Bool
    var onChanged: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var starred: Bool
    @State private var versions: [Entry] = []
    @State private var activities: [FileActivityItem] = []
    @State private var preview: URL?
    @State private var sharingItem = false
    @State private var restoringVersion: Entry?

    init(lib: String, libName: String, entry: Entry, canWrite: Bool, onChanged: (() -> Void)? = nil) {
        self.lib = lib
        self.libName = libName
        self.entry = entry
        self.canWrite = canWrite
        self.onChanged = onChanged
        _starred = State(initialValue: entry.starred == true)
    }

    var body: some View {
        NavigationStack {
            List {
                headerSection
                metadataSection
                actionsSection
                if !entry.dir && !versions.isEmpty { versionsSection }
                if !activities.isEmpty { activitySection }
            }
            #if os(iOS)
            .listStyle(.insetGrouped)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .navigationTitle("資訊")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }.bold()
                }
            }
            .task { await loadDetails() }
            .quickLookPreview($preview)
            .sheet(isPresented: $sharingItem) {
                ItemMembersSheet(lib: lib, path: entry.path, name: entry.name, canWrite: canWrite)
            }
            .confirmationDialog("還原這個版本？", isPresented: Binding(get: { restoringVersion != nil }, set: { if !$0 { restoringVersion = nil } }), titleVisibility: .visible) {
                Button("還原") {
                    if let v = restoringVersion {
                        Task { await restoreVersion(v) }
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("目前的版本也會保留在版本紀錄中，不會遺失。")
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var headerSection: some View {
        Section {
            VStack(spacing: 12) {
                FileItemGraphic(entry: entry, lib: lib, size: 104)
                VStack(spacing: 4) {
                    Text(entry.name)
                        .font(.title3.bold())
                        .multilineTextAlignment(.center)
                    Text(fileKindLabel(entry) + (entry.dir ? (entry.items.map { " — \($0) 個項目" } ?? "") : " — \(fmtBytes(entry.size))"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .listRowBackground(Color.clear)
        }
    }

    private var metadataSection: some View {
        Section("資訊") {
            LabeledContent("種類", value: fileKindLabel(entry))
            if entry.dir {
                if let n = entry.items { LabeledContent("包含", value: "\(n) 個項目") }
            } else {
                LabeledContent("大小", value: fmtBytes(entry.size))
            }
            LabeledContent("位置", value: breadcrumbLabel(libName: libName, path: entry.path))
            if let d = parseDate(entry.mtime) {
                LabeledContent("修改時間", value: d.formatted(date: .long, time: .shortened))
            }
            if let owner = entry.owner, !owner.isEmpty {
                LabeledContent("擁有者", value: owner)
            }
        }
    }

    private var actionsSection: some View {
        Section {
            Toggle(isOn: Binding(get: { starred }, set: { next in
                starred = next
                Task {
                    await attempt {
                        try await Api.setFileStarred(lib, entry.path, next)
                        onChanged?()
                    }
                }
            })) {
                Label {
                    Text("喜好項目")
                } icon: {
                    Image(systemName: starred ? "star.fill" : "star")
                        .foregroundStyle(.orange)
                }
            }

            Menu {
                Button("永久有效") { Task { await createLink(0) } }
                Button("7 天後到期") { Task { await createLink(7) } }
                Button("30 天後到期") { Task { await createLink(30) } }
            } label: {
                Label("建立公開分享連結", systemImage: "link")
            }

            Button {
                sharingItem = true
            } label: {
                Label("成員共用權限", systemImage: "person.2")
            }
        }
    }

    private var versionsSection: some View {
        Section("版本紀錄") {
            ForEach(versions, id: \.path) { v in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(parseDate(v.mtime)?.formatted(date: .abbreviated, time: .shortened) ?? v.name)
                            .font(.subheadline)
                        Text(fmtBytes(v.size))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("預覽") {
                        Task {
                            await attempt {
                                if let u = Api.downloadURL(lib, v.path) {
                                    preview = try await Api.download(u, name: v.name)
                                }
                            }
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    if canWrite {
                        Button("還原") { restoringVersion = v }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                    }
                }
            }
        }
    }

    private var activitySection: some View {
        Section("最近活動") {
            ForEach(activities.prefix(10)) { a in
                HStack {
                    Avatar(name: a.by, size: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(a.mine ? "你" : a.by)\(activityVerb(a))")
                            .font(.subheadline)
                        Text(parseDate(a.at)?.formatted(date: .abbreviated, time: .shortened) ?? "")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func activityVerb(_ a: FileActivityItem) -> String {
        switch a.action {
        case "upload": "上傳了這個項目"
        case "modify": "更新了內容"
        case "mkdir": "建立了資料夾"
        case "rename": "重新命名了這個項目"
        case "move": "搬移了這個項目"
        case "copy": "複製了這個項目"
        case "restore": "復原了這個項目"
        case "share": "與 \(a.detail ?? "其他人") 共用"
        case "link": "建立了分享連結"
        case "open": "開啟了這個項目"
        default: a.action
        }
    }

    private func loadDetails() async {
        async let a: [FileActivityItem] = (try? await Api.fileActivity(lib, entry.path)) ?? []
        if !entry.dir {
            versions = (try? await Api.fileVersions(lib, entry.path)) ?? []
        }
        activities = await a
    }

    private func createLink(_ days: Int) async {
        await attempt {
            if let u = try await Api.createShare(lib: lib, path: entry.path, days: days) {
                presentShare([u])
            }
        }
    }

    private func restoreVersion(_ v: Entry) async {
        await attempt {
            try await Api.restoreFileVersion(lib, entry.path, version: v.path)
            Toast.shared.show("已還原至選擇的版本")
            onChanged?()
            await loadDetails()
        }
    }
}

// MARK: - Move Destination Picker (Apple iOS Files "搬移")

struct FileMoveSheet: View {
    let lib: String
    let libName: String
    let items: [Entry]
    let currentDir: String
    let onMoved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var dir: String = ""
    @State private var folders: [Entry] = []
    @State private var loading = false
    @State private var creating = false
    @State private var newFolder = ""
    @State private var moving = false

    private var blockedPaths: Set<String> {
        Set(items.filter(\.dir).map(\.path))
    }

    private var canMoveHere: Bool {
        if moving { return false }
        if dir == currentDir { return false }
        return !blockedPaths.contains { dir == $0 || dir.hasPrefix($0 + "/") }
    }

    private var headerTitle: String {
        if items.count == 1, let first = items.first { return "搬移「\(first.name)」" }
        return "搬移 \(items.count) 個項目"
    }

    var body: some View {
        NavigationStack {
            List {
                if !dir.isEmpty {
                    Button {
                        dir = parentPath(of: dir)
                    } label: {
                        Label("回到上一層（\(parentPath(of: dir).isEmpty ? libName : String(parentPath(of: dir).split(separator: "/").last ?? ""))）", systemImage: "arrow.turn.up.left")
                    }
                }

                Section {
                    if folders.isEmpty && !loading {
                        Text("沒有子資料夾")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(folders, id: \.path) { f in
                            let disabled = blockedPaths.contains { f.path == $0 || f.path.hasPrefix($0 + "/") }
                            Button {
                                dir = f.path
                            } label: {
                                HStack(spacing: 12) {
                                    IOSFolderIcon(size: 32)
                                    Text(f.name)
                                        .foregroundStyle(disabled ? Color.secondary : Color.primary)
                                        .lineLimit(1)
                                    Spacer()
                                    if !disabled {
                                        Image(systemName: "chevron.right")
                                            .font(.footnote.weight(.semibold))
                                            .foregroundStyle(.tertiary)
                                    }
                                }
                            }
                            .disabled(disabled)
                        }
                    }
                } header: {
                    Text(dir.isEmpty ? libName : ([libName] + dir.split(separator: "/").map(String.init)).joined(separator: " › "))
                        .textCase(nil)
                }
            }
            .navigationTitle(headerTitle)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button { newFolder = ""; creating = true } label: {
                        Image(systemName: "folder.badge.plus")
                    }
                    .accessibilityLabel("新增資料夾")

                    Button("搬移") {
                        Task { await performMove() }
                    }
                    .bold()
                    .disabled(!canMoveHere)
                }
            }
            .task(id: dir) { await loadFolders() }
            .alert("新增資料夾", isPresented: $creating) {
                TextField("資料夾名稱", text: $newFolder)
                Button("建立") {
                    let n = newFolder.trimmingCharacters(in: .whitespaces)
                    guard !n.isEmpty else { return }
                    let target = dir.isEmpty ? n : "\(dir)/\(n)"
                    Task {
                        await attempt {
                            try await Api.mkdir(lib, target)
                            dir = target
                        }
                    }
                }
                Button("取消", role: .cancel) {}
            }
        }
    }

    private func loadFolders() async {
        let cache = FilesCache.shared
        if let cached = cache.entries(lib: lib, dir: dir) {
            folders = cached.filter { $0.dir && !$0.name.hasPrefix(".neko") }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        loading = true
        defer { loading = false }
        let raw = (try? await cache.fetchList(lib: lib, dir: dir)) ?? []
        folders = raw.filter { $0.dir && !$0.name.hasPrefix(".neko") }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func performMove() async {
        moving = true
        defer { moving = false }
        var done = 0
        for e in items {
            let dest = dir.isEmpty ? e.name : "\(dir)/\(e.name)"
            do {
                try await Api.move(lib, from: e.path, to: dest)
                done += 1
            } catch {
                Toast.shared.show(error.localizedDescription)
                break
            }
        }
        if done > 0 {
            Toast.shared.show(done == 1 ? "已搬移" : "已搬移 \(done) 個項目")
            dismiss()
            onMoved()
        }
    }
}

// MARK: - Item Members Sheet

struct ItemMembersSheet: View {
    let lib: String
    let path: String
    let name: String
    let canWrite: Bool

    @Environment(\.dismiss) private var dismiss
    @State private var data: ItemMembersReply?
    @State private var users: [String] = []
    @State private var adding = ""

    private var members: [ItemShareMember] { data?.members ?? [] }
    private var libUsers: [ItemLibraryUser] { data?.libraryUsers ?? [] }
    private var candidates: [String] {
        let taken = Set(members.map(\.username) + libUsers.map(\.username) + [data?.owner ?? "", Auth.shared.session?.username ?? ""])
        return users.filter { !taken.contains($0) }
    }

    var body: some View {
        NavigationStack {
            List {
                if let data {
                    Section("存取權限") {
                        HStack(spacing: 12) {
                            Avatar(name: data.owner ?? "管理員")
                            Text(data.owner ?? "管理員")
                            Spacer()
                            Text("擁有者").foregroundStyle(.secondary)
                        }
                        ForEach(libUsers) { u in
                            HStack(spacing: 12) {
                                Avatar(name: u.username)
                                Text(u.username)
                                Spacer()
                                Text(u.canEdit ? "儲存空間編輯" : "儲存空間檢視")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        ForEach(members) { m in
                            HStack(spacing: 12) {
                                Avatar(name: m.username)
                                VStack(alignment: .leading) {
                                    Text(m.username)
                                    Text("僅限此項目 · 可檢視").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .swipeActions {
                                if canWrite {
                                    Button("移除", role: .destructive) { Task { await remove(m) } }
                                }
                            }
                        }
                    }

                    if canWrite {
                        Section("與其他帳號共用（唯讀）") {
                            Picker("使用者", selection: $adding) {
                                if candidates.isEmpty { Text("沒有其他可加入的使用者").tag("") }
                                ForEach(candidates, id: \.self) { Text($0).tag($0) }
                            }
                            Button("加入") { Task { await add() } }
                                .disabled(adding.isEmpty)
                        }
                        .disabled(candidates.isEmpty)
                    }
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
            data = try await Api.fileMembers(lib, path)
            users = (try? await Api.users()) ?? []
            if !candidates.contains(adding) { adding = candidates.first ?? "" }
        }
    }

    private func add() async {
        guard !adding.isEmpty else { return }
        await attempt {
            try await Api.addFileMember(lib, path, username: adding)
            Toast.shared.show("已與 \(adding) 共用")
            await load()
        }
    }

    private func remove(_ m: ItemShareMember) async {
        await attempt {
            try await Api.removeFileMember(lib, path, userId: m.id)
            await load()
        }
    }
}

// MARK: - Library Members Sheet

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
