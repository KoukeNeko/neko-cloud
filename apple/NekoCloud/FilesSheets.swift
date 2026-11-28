import SwiftUI
import QuickLook
import UniformTypeIdentifiers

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
    @State private var pickingVersion = false
    @State private var uploadingVersion = false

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
                if !entry.dir && (canWrite || !versions.isEmpty) { versionsSection }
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
            .fileImporter(isPresented: $pickingVersion, allowedContentTypes: [.item]) { r in
                if case .success(let u) = r { Task { await uploadVersion(u) } }
            }
            .sheet(isPresented: $sharingItem) {
                ItemShareSheet(lib: lib, path: entry.path, name: entry.name, dir: entry.dir, canWrite: canWrite)
            }
            .confirmationDialog("要還原這個版本嗎？", isPresented: Binding(get: { restoringVersion != nil }, set: { if !$0 { restoringVersion = nil } }), titleVisibility: .visible) {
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

            Button {
                sharingItem = true
            } label: {
                Label("分享", systemImage: "person.crop.circle.badge.plus")
            }
        }
    }

    private var versionsSection: some View {
        Section {
            if versions.isEmpty {
                Text("沒有舊版本。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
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
            if canWrite {
                Button { pickingVersion = true } label: {
                    HStack {
                        Label(uploadingVersion ? "正在上傳…" : "上傳新版本", systemImage: "arrow.up.doc")
                        if uploadingVersion { Spacer(); ProgressView().controlSize(.small) }
                    }
                }
                .disabled(uploadingVersion)
            }
        } header: {
            Text("版本紀錄")
        } footer: {
            Text("檔案被覆寫時，舊版本會保留在這裡，最多 20 個。還原舊版本時，目前的版本也會保留。")
        }
    }

    /** The web's 上傳新版本: replaces the file in place; its current copy joins the version history. */
    private func uploadVersion(_ u: URL) async {
        uploadingVersion = true
        defer { uploadingVersion = false }
        let ok = u.startAccessingSecurityScopedResource()
        defer { if ok { u.stopAccessingSecurityScopedResource() } }
        await attempt {
            _ = try await Api.upload(lib, entry.path, file: u, replace: true)
            Toast.shared.show("已上傳新版本")
            onChanged?()
            await loadDetails()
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

    private func restoreVersion(_ v: Entry) async {
        await attempt {
            try await Api.restoreFileVersion(lib, entry.path, version: v.path)
            Toast.shared.show("已還原至所選版本")
            onChanged?()
            await loadDetails()
        }
    }
}

// MARK: - Library Folder Picker & Move Sheet

/// Reusable sheet for browsing, creating, and picking a folder inside one storage library.
struct LibraryFolderPickerSheet: View {
    let lib: String
    let libName: String
    let title: String
    let confirmTitle: String
    let blockedPaths: Set<String>
    let allowRoot: Bool
    let rootHint: String?
    let busy: Bool
    let cannotConfirm: (String) -> Bool
    let onConfirm: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var dir: String
    @State private var folders: [Entry] = []
    @State private var loading = false
    @State private var creating = false
    @State private var newFolder = ""

    init(
        lib: String,
        libName: String,
        title: String,
        confirmTitle: String,
        initialDir: String = "",
        blockedPaths: Set<String> = [],
        allowRoot: Bool = true,
        rootHint: String? = nil,
        busy: Bool = false,
        cannotConfirm: @escaping (String) -> Bool = { _ in false },
        onConfirm: @escaping (String) -> Void
    ) {
        self.lib = lib
        self.libName = libName
        self.title = title
        self.confirmTitle = confirmTitle
        self.blockedPaths = blockedPaths
        self.allowRoot = allowRoot
        self.rootHint = rootHint
        self.busy = busy
        self.cannotConfirm = cannotConfirm
        self.onConfirm = onConfirm
        let cleaned = initialDir.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        _dir = State(initialValue: cleaned)
    }

    private var confirmDisabled: Bool {
        busy || (!allowRoot && dir.isEmpty) || cannotConfirm(dir)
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
                } footer: {
                    if !allowRoot && dir.isEmpty, let rootHint {
                        Text(rootHint)
                    }
                }
            }
            .navigationTitle(title)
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

                    Button(confirmTitle) {
                        onConfirm(dir)
                    }
                    .bold()
                    .disabled(confirmDisabled)
                }
            }
            .task(id: dir) { await loadFolders() }
            .alert("新增資料夾", isPresented: $creating) {
                TextField("資料夾名稱或路徑", text: $newFolder)
                Button("建立") {
                    let n = newFolder.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                    if let err = validateBackupFolder(n) {
                        Toast.shared.show(err)
                        return
                    }
                    let target = dir.isEmpty ? n : "\(dir)/\(n)"
                    Task {
                        await attempt {
                            try await Api.mkdir(lib, target)
                            dir = target
                        }
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("可用 / 建立多層子資料夾，例如「相片/iPhone」。")
            }
        }
    }

    private static func dirsOnly(_ entries: [Entry]) -> [Entry] {
        entries.filter { $0.dir && !$0.name.hasPrefix(".neko") }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func loadFolders() async {
        let cache = FilesCache.shared
        if let cached = cache.entries(lib: lib, dir: dir) {
            folders = Self.dirsOnly(cached)
        }
        loading = true
        defer { loading = false }
        do {
            let raw = try await cache.fetchList(lib: lib, dir: dir)
            folders = Self.dirsOnly(raw)
        } catch {
            // Fall back toward library root if the initial path does not exist on the NAS yet.
            if !dir.isEmpty {
                dir = parentPath(of: dir)
                return
            }
            Toast.shared.show(error.localizedDescription)
        }
    }
}

struct FileMoveSheet: View {
    let lib: String
    let libName: String
    let items: [Entry]
    let currentDir: String
    let onMoved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var moving = false

    private var blockedPaths: Set<String> {
        Set(items.filter(\.dir).map(\.path))
    }

    private var headerTitle: String {
        if items.count == 1, let first = items.first { return "搬移「\(first.name)」" }
        return "搬移 \(items.count) 個項目"
    }

    var body: some View {
        LibraryFolderPickerSheet(
            lib: lib,
            libName: libName,
            title: headerTitle,
            confirmTitle: "搬移",
            blockedPaths: blockedPaths,
            busy: moving,
            cannotConfirm: { $0 == currentDir }
        ) { destDir in
            Task { await performMove(to: destDir) }
        }
    }

    private func performMove(to dir: String) async {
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

/**
 * Share a file or folder, as the web's dialog does (and Google Drive's): who has access, adding someone,
 * and the public link with its expiry, password and download switch.
 */
struct ItemShareSheet: View {
    let lib: String
    let path: String
    let name: String
    let dir: Bool
    let canWrite: Bool

    @Environment(\.dismiss) private var dismiss
    @State private var data: ItemMembersReply?
    @State private var users: [String] = []
    @State private var link: Share?
    @State private var linkLoaded = false

    private var members: [ItemShareMember] { data?.members ?? [] }
    private var libUsers: [ItemLibraryUser] { data?.libraryUsers ?? [] }
    private var candidates: [String] {
        let taken = Set(members.map(\.username) + libUsers.map(\.username) + [data?.owner ?? "", Auth.shared.session?.username ?? ""])
        return users.filter { !taken.contains($0) }
    }
    private var kind: String { dir ? "資料夾" : "檔案" }

    var body: some View {
        NavigationStack {
            Form {
                peopleSection
                ShareLinkSection(link: $link, loaded: linkLoaded, canWrite: canWrite, dir: dir) { await create() }
            }
            .formStyle(.grouped)
            .navigationTitle("分享「\(name)」")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() }.bold() } }
            .task { await load() }
        }
    }

    // MARK: People

    @ViewBuilder private var peopleSection: some View {
        Section {
            if let data {
                person(data.owner ?? "管理員", note: "擁有者")
                ForEach(libUsers.filter { $0.username != data.owner }) { u in
                    person(u.username, note: "\(data.library ?? "儲存空間") 的使用者") {
                        Text(u.canEdit ? "可編輯" : "可檢視").foregroundStyle(.secondary)
                    }
                }
                ForEach(members) { m in
                    person(m.username, note: "只能存取這個\(kind)") {
                        if canWrite {
                            Menu {
                                Button("可檢視", systemImage: "checkmark") {}
                                Divider()
                                Button("移除存取權", systemImage: "person.badge.minus", role: .destructive) { Task { await remove(m) } }
                            } label: {
                                Label("可檢視", systemImage: "chevron.up.chevron.down").labelStyle(.titleAndIcon)
                            }
                            .fixedSize()
                        } else {
                            Text("可檢視").foregroundStyle(.secondary)
                        }
                    }
                }
                if canWrite {
                    Menu {
                        ForEach(candidates, id: \.self) { u in Button(u) { Task { await add(u) } } }
                    } label: {
                        Label("加入使用者", systemImage: "person.badge.plus")
                    }
                    .disabled(candidates.isEmpty)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        } header: {
            Text("有存取權的使用者")
        } footer: {
            if canWrite && data != nil && candidates.isEmpty { Text("沒有其他可以加入的使用者。") }
        }
    }

    private func person(_ name: String, note: String, @ViewBuilder trailing: () -> some View = { EmptyView() }) -> some View {
        HStack(spacing: 12) {
            Avatar(name: name)
            VStack(alignment: .leading, spacing: 2) {
                Text(name == Auth.shared.session?.username ? "\(name)（你）" : name)
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            trailing()
        }
    }

    // MARK: Actions

    private func load() async {
        await attempt {
            data = try await Api.fileMembers(lib, path)
            users = (try? await Api.users()) ?? []
        }
        link = (try? await Api.shares())?.first { $0.lib == lib && $0.file == path }
        linkLoaded = true
    }

    private func add(_ username: String) async {
        await attempt {
            try await Api.addFileMember(lib, path, username: username)
            Toast.shared.show("已與 \(username) 共用")
            data = try await Api.fileMembers(lib, path)
        }
    }

    private func remove(_ m: ItemShareMember) async {
        await attempt {
            try await Api.removeFileMember(lib, path, userId: m.id)
            Toast.shared.show("已移除 \(m.username)")
            data = try await Api.fileMembers(lib, path)
        }
    }

    private func create() async {
        await attempt {
            let s = try await Api.newShare(lib: lib, path: path, days: 30) // the web's default too
            link = s
            if let u = Api.shareURL(s) { copyText(u.absoluteString) }
        }
    }
}

// MARK: - Public Link Settings

/** A public link with its expiry, password and download switch; shared by ItemShareSheet and 我的連結. */
struct ShareLinkSection: View {
    @Binding var link: Share?
    var loaded = true
    let canWrite: Bool
    var dir = false
    /** Makes a link when there is none; nil hides the button. */
    var create: (() async -> Void)? = nil

    @State private var settingPassword = false
    @State private var password = ""
    @State private var stopping = false

    var body: some View {
        Section {
            if let link, let url = Api.shareURL(link) {
                Text(url.absoluteString).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                HStack {
                    Button("複製連結", systemImage: "doc.on.doc") { copyText(url.absoluteString) }
                    Spacer()
                    ShareLink(item: url) { Label("傳送", systemImage: "square.and.arrow.up") }
                }
                .buttonStyle(.borderless)
                if canWrite { settings(link) }
            } else if loaded {
                Text("還沒有公開連結。建立後，任何擁有連結的人都不必登入就能\(dir ? "瀏覽這個資料夾" : "檢視這個檔案")。")
                    .font(.subheadline).foregroundStyle(.secondary)
                if canWrite, let create { Button("建立連結", systemImage: "link") { Task { await create() } } }
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        } header: {
            Text("公開連結")
        }
        .confirmationDialog("要停用這個連結嗎？", isPresented: $stopping, titleVisibility: .visible) {
            Button("停用連結", role: .destructive) { Task { await stop() } }
        } message: { Text("擁有此連結的人將無法再開啟。") }
    }

    @ViewBuilder private func settings(_ link: Share) -> some View {
        Picker(selection: Binding(get: { linkDays(link) }, set: { d in Task { await update(["days": d]) } })) {
            ForEach([1, 7, 30, 90], id: \.self) { Text("\($0) 天").tag($0) }
            Text("永不過期").tag(0)
            // An expiry set elsewhere that is not one of the above still shows.
            if ![0, 1, 7, 30, 90].contains(linkDays(link)) { Text("\(linkDays(link)) 天").tag(linkDays(link)) }
        } label: {
            Label { Text("到期時間"); Text(expiry(link)) } icon: { Image(systemName: "calendar") }
        }
        Toggle(isOn: Binding(get: { link.hasPassword == true || settingPassword }, set: { on in
            if on { settingPassword = true } else { settingPassword = false; password = ""; Task { await update(["password": ""], done: "已移除密碼") } }
        })) {
            Label { Text("需要密碼"); if link.hasPassword == true { Text("開啟連結前需要輸入密碼") } } icon: { Image(systemName: "lock") }
        }
        if settingPassword {
            HStack {
                SecureField("4 到 72 個字元", text: $password)
                Button("設定") { Task { await setPassword() } }.disabled(password.count < 4)
            }
        }
        Toggle(isOn: Binding(get: { link.allowDownload != false }, set: { on in Task { await update(["allowDownload": on]) } })) {
            Label { Text("允許下載"); Text("關閉後只能線上預覽") } icon: { Image(systemName: "arrow.down.circle") }
        }
        Button("停用連結", systemImage: "xmark.circle", role: .destructive) { stopping = true }
    }

    private func expiry(_ s: Share) -> String {
        guard let x = s.expiresAt, let e = parseDate(x) else { return "連結不會自動失效" }
        let left = Int(ceil(e.timeIntervalSinceNow / 86400))
        return "\(e.formatted(date: .abbreviated, time: .shortened)) 到期 · " + (left <= 0 ? "已過期" : "剩 \(left) 天")
    }

    private func update(_ body: [String: Any], done: String? = nil) async {
        guard let token = link?.token else { return }
        await attempt {
            link = try await Api.updateShare(token, body)
            if let done { Toast.shared.show(done) }
        }
    }

    private func setPassword() async {
        await update(["password": password], done: "已設定密碼")
        if link?.hasPassword == true { settingPassword = false; password = "" }
    }

    private func stop() async {
        guard let token = link?.token else { return }
        await attempt {
            try await Api.deleteShare(token)
            link = nil
            Toast.shared.show("已停用連結")
        }
    }
}

/** The link's length in days as set, as the web reads it; 0 when it never expires. */
func linkDays(_ s: Share) -> Int {
    guard let x = s.expiresAt, let e = parseDate(x), let c = parseDate(s.createdAt) else { return 0 }
    return max(1, Int((e.timeIntervalSince(c) / 86400).rounded()))
}

func linkExpired(_ s: Share) -> Bool { s.expiresAt.flatMap(parseDate).map { $0 < .now } ?? false }

/** Settings for a photo or album link, which has no people to share with. */
private struct LinkSettingsSheet: View {
    let title: String
    @State var link: Share?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form { ShareLinkSection(link: $link, canWrite: true) }
                .formStyle(.grouped)
                .navigationTitle("分享「\(title)」")
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() }.bold() } }
                .onChange(of: link == nil) { if link == nil { dismiss() } }
        }
    }
}

// MARK: - 我的連結 (the web's 我分享的連結)

/** Every public link the user made, of files, folders, photos and albums: copy, change, or turn off. */
struct LinksScreen: View {
    private enum Show: Hashable { case all, live, expired }
    @State private var links: [Share]?
    @State private var show = Show.all
    @State private var tuning: Share?
    @State private var stopping: Share?

    var body: some View {
        let all = links ?? []
        let live = all.filter { !linkExpired($0) }
        let shown = show == .all ? all : show == .live ? live : all.filter(linkExpired)
        List {
            if !all.isEmpty {
                Picker("顯示", selection: $show) {
                    Text("全部 \(all.count)").tag(Show.all)
                    Text("有效 \(live.count)").tag(Show.live)
                    Text("已過期 \(all.count - live.count)").tag(Show.expired)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            ForEach(shown) { s in
                Button { tuning = s } label: { row(s) }
                    .foregroundStyle(.primary)
                    .contextMenu {
                        Button("複製連結", systemImage: "doc.on.doc") { copy(s) }
                        if let u = Api.shareURL(s) {
                            Button("傳送", systemImage: "square.and.arrow.up") { presentShare([u]) }
                        }
                        Button("設定", systemImage: "slider.horizontal.3") { tuning = s }
                        Divider()
                        Button("停用連結", systemImage: "link.badge.minus", role: .destructive) { stopping = s }
                    }
                    .swipeActions(edge: .leading) {
                        Button("複製連結", systemImage: "doc.on.doc") { copy(s) }.tint(Color.accent)
                    }
                    .swipeActions(edge: .trailing) {
                        Button("停用連結", systemImage: "link.badge.minus", role: .destructive) { stopping = s }
                    }
            }
        }
        .overlay {
            if links == nil {
                ProgressView()
            } else if shown.isEmpty {
                EmptyState(icon: "link", title: all.isEmpty ? "沒有分享連結" : "沒有符合的連結",
                           message: all.isEmpty ? "在檔案、資料夾、相片或相簿的分享選項中建立連結，就能傳給沒有帳號的人。" : "")
            }
        }
        .navigationTitle("我的連結")
        .task { await load() }
        .refreshable { await load() }
        .sheet(item: $tuning, onDismiss: { Task { await load() } }) { s in
            if let lib = s.lib, let file = s.file {
                ItemShareSheet(lib: lib, path: file, name: s.title, dir: fileExtension(file).isEmpty, canWrite: true)
            } else {
                LinkSettingsSheet(title: s.title, link: s)
            }
        }
        .confirmationDialog("要停用「\(stopping?.title ?? "")」的連結嗎？", isPresented: Binding(get: { stopping != nil }, set: { if !$0 { stopping = nil } }), titleVisibility: .visible) {
            Button("停用連結", role: .destructive) {
                if let s = stopping { Task { await stop(s) } }
            }
            Button("取消", role: .cancel) {}
        } message: { Text("擁有此連結的人將無法再開啟。") }
    }

    private func row(_ s: Share) -> some View {
        let icon: (String, Color)
        if let f = s.file {
            icon = fileExtension(f).isEmpty ? ("folder.fill", Color.accent) : iconFor(f)
        } else {
            icon = s.albumId != nil ? ("rectangle.stack.fill", Color.accent) : ("photo.on.rectangle", Color.green)
        }
        return HStack(spacing: 12) {
            Image(systemName: icon.0)
                .font(.title3)
                .foregroundStyle(icon.1)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(s.title).lineLimit(1).truncationMode(.middle)
                    if s.hasPassword == true {
                        Image(systemName: "lock.fill").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                Text(detail(s))
                    .font(.caption)
                    .foregroundStyle(linkExpired(s) ? Color.red : Color.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }

    /** "剩 3 天 · 12 次瀏覽 · 建立於 5月2日". */
    private func detail(_ s: Share) -> String {
        var parts: [String] = []
        if s.file?.hasPrefix(NekoRules.trashDir + "/") == true { parts.append("在「最近刪除」中") }
        if let e = s.expiresAt.flatMap(parseDate) {
            let left = Int(ceil(e.timeIntervalSinceNow / 86400))
            parts.append(left <= 0 ? "已過期" : "剩 \(left) 天")
        } else {
            parts.append("永不過期")
        }
        parts.append("\(s.views ?? 0) 次瀏覽")
        if let c = shortDate(s.createdAt) { parts.append("建立於 \(c)") }
        return parts.joined(separator: " · ")
    }

    private func copy(_ s: Share) {
        if let u = Api.shareURL(s) { copyText(u.absoluteString) }
    }

    private func load() async {
        await attempt { links = try await Api.shares() }
    }

    private func stop(_ s: Share) async {
        await attempt {
            try await Api.deleteShare(s.token)
            links?.removeAll { $0.token == s.token }
            Toast.shared.show("已停用連結")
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
                                    Text("可檢視").tag(false)
                                    Text("可編輯").tag(true)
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
                            Text("可檢視").tag(false)
                            Text("可編輯").tag(true)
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
