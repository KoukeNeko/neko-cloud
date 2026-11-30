import SwiftUI
import Photos
#if os(iOS)
import BackgroundTasks
import UIKit
#endif

/**
 * Camera-roll backup to the NAS. nekod places each file by the device's rules and skips what it already has,
 * so this only lists the photo library, asks which items are missing, and uploads those.
 */
@Observable final class Backup {
    static let shared = Backup()
    static let taskId = "cloud.neko.app.backup"
    #if os(iOS)
    static let platform = "ios"
    #else
    static let platform = "macos"
    #endif

    private let d = UserDefaults.standard
    var enabled: Bool { didSet { d.set(enabled, forKey: "backup.enabled") } }
    var library: String { didSet { d.set(library, forKey: "backup.library") } }
    var deviceName: String { didSet { d.set(deviceName, forKey: "backup.name") } }
    /** Inside the library; empty means the default folder for this device. */
    var folder: String { didSet { d.set(folder, forKey: "backup.folder") } }
    var byMonth: Bool { didSet { d.set(byMonth, forKey: "backup.byMonth") } }
    var rename: Bool { didSet { d.set(rename, forKey: "backup.rename") } }
    var defaultFolder: String { defaultBackupFolder(platform: Self.platform, name: deviceName) }
    let deviceId: String

    var running = false
    var pending: Int?
    var total = 0
    var error: String?
    var lastRun: Date? { didSet { d.set(lastRun, forKey: "backup.last") } }

    /** Device photos and videos the NAS is not known to have, newest first; the Photos grid shows `localAssets` beside the NAS ones. */
    private var local: [Item] = [] { didSet { localAssets = local.filter { !$0.source.hasSuffix(":live") }.map { $0.photo(library: library) } } }
    private(set) var localAssets: [Asset] = []
    /** The source being sent now, and those sent this run that the grid has not swapped for their NAS copy yet. */
    private var uploading: String?
    private(set) var finished: Set<String> = []
    private var looked: Date?

    /** NAS assets this device's photos were backed up as; the others show as only on the NAS. */
    private(set) var onDevice: Set<String> = []

    func cloud(_ source: String) -> Cloud { uploading == source ? .uploading : finished.contains(source) ? .synced : .waiting }
    func cloud(_ a: Asset) -> Cloud { a.isLocal ? cloud(a.id) : onDevice.contains(a.id) ? .synced : .remote }

    /** Once the grid has the NAS copies, the device ones that were sent go away. */
    func settle() {
        local.removeAll { finished.contains($0.source) }
        finished = []
    }

    /** Removes a deleted device photo from the local list immediately. */
    func removeLocal(_ source: String) {
        let base = source.hasSuffix(":live") ? String(source.dropLast(5)) : source
        local.removeAll { $0.source == base || $0.source == "\(base):live" }
        finished.remove(base)
        finished.remove("\(base):live")
    }

    /** Immediately backs up a single device photo (including its Live Photo paired video) to the NAS. */
    func backupOne(_ source: String) async throws {
        if library.isEmpty {
            let libs = try await Api.libraries()
            if let pick = libs.first(where: \.photos) ?? libs.first {
                library = pick.id
            } else {
                throw ApiError(message: "請先到「帳號 › 相片備份」選擇備份位置。")
            }
        }
        try await syncDevice()
        let base = source.hasSuffix(":live") ? String(source.dropLast(5)) : source
        var targets = local.filter { $0.source == base || $0.source == "\(base):live" }
        if targets.isEmpty, let ph = LocalImage.asset(base) {
            targets = Self.items(for: ph)
        }
        guard !targets.isEmpty else { throw ApiError(message: "這台裝置上已找不到這張相片。") }

        for item in targets {
            uploading = item.source
            defer { if uploading == item.source { uploading = nil } }
            let file = try await Self.export(item)
            try await Api.backupUpload(deviceId, source: item.source, name: item.resource.originalFilename, file: file, taken: item.taken)
            finished.insert(item.source)
        }
        if let p = pending, p > 0 { pending = p - 1 }
    }

    private init() {
        enabled = d.bool(forKey: "backup.enabled")
        library = d.string(forKey: "backup.library") ?? ""
        #if os(iOS)
        deviceName = d.string(forKey: "backup.name") ?? UIDevice.current.model
        #else
        deviceName = d.string(forKey: "backup.name") ?? (Host.current().localizedName ?? "Mac")
        #endif
        if let id = d.string(forKey: "backup.device") { deviceId = id } else {
            deviceId = UUID().uuidString.lowercased()
            d.set(deviceId, forKey: "backup.device")
        }
        lastRun = d.object(forKey: "backup.last") as? Date
        folder = d.string(forKey: "backup.folder") ?? ""
        byMonth = d.object(forKey: "backup.byMonth") as? Bool ?? true
        rename = d.object(forKey: "backup.rename") as? Bool ?? true
    }

    /** Sends this device's rules to the NAS, which places every upload by them. */
    func syncDevice() async throws {
        guard !library.isEmpty else { return }
        try await Api.putDevice(deviceId, name: deviceName, library: library, folder: folder, byMonth: byMonth, rename: rename)
    }

    /** "家用 NAS › 手機備份/iPhone › 2026 › 11 › IMG_20261127_093000.jpg" */
    func preview(libraryName: String) -> String {
        let now = Date.now, c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: now)
        var parts = [libraryName.isEmpty ? "（未選擇）" : libraryName] + (folder.isEmpty ? defaultFolder : folder).split(separator: "/").map(String.init)
        if byMonth { parts += [String(format: "%04d", c.year!), String(format: "%02d", c.month!)] }
        parts.append(rename ? String(format: "IMG_%04d%02d%02d_%02d%02d%02d.jpg", c.year!, c.month!, c.day!, c.hour!, c.minute!, c.second!) : "IMG_0001.HEIC")
        return parts.joined(separator: " › ")
    }

    func runIfEnabled() async { if enabled && !library.isEmpty { await run() } }

    func run() async {
        guard !running, !library.isEmpty else { return }
        running = true; error = nil
        defer { running = false; uploading = nil }
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited else { error = "沒有取用相片的權限。請到「設定」允許 App 取用你的相片。"; return }
        do {
            let missing = try await scan()
            let sending = await BackupUploads.shared.settle()
            for item in missing where !sending.contains(item.source) {
                try Task.checkCancellation()
                uploading = item.source
                let file = try await Self.export(item)
                try await Api.backupUpload(deviceId, source: item.source, name: item.resource.originalFilename, file: file, taken: item.taken)
                finished.insert(item.source)
                pending = (pending ?? 1) - 1
            }
            lastRun = .now
        } catch is CancellationError {
        } catch { self.error = error.localizedDescription }
    }

    /** Lists the camera roll and asks the NAS which of it is already there; returns the rest, which also fills `local`. */
    private func scan() async throws -> [Item] {
        try await syncDevice()
        let items = await Self.items()
        total = items.count
        var missing: [Item] = []
        var sent: Set<String> = []
        for start in stride(from: 0, to: items.count, by: 200) {
            let batch = Array(items[start..<min(start + 200, items.count)])
            let reply = try await Api.backupCheck(deviceId, batch.map { ($0.source, $0.size) })
            let done = reply.done ?? []
            missing += zip(batch, done).filter { !$1 }.map(\.0)
            sent.formUnion((reply.assets ?? []).filter { !$0.isEmpty })
            pending = missing.count + (items.count - start - batch.count)
        }
        pending = missing.count
        finished = []
        onDevice = sent
        local = missing
        return missing
    }

    /**
     * For the Photos grid: this device's photos, whether or not backup is set up, so they can be viewed beside the
     * NAS ones. With a backup place, those the NAS already has are left out (its copy shows instead); without one,
     * or when the NAS cannot be asked, every device photo shows. Nothing is sent.
     */
    func look(force: Bool = false) async {
        guard !running, force || looked.map({ Date.now.timeIntervalSince($0) > 300 }) ?? true else { return }
        looked = .now
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited else { return }
        if !library.isEmpty, (try? await scan()) != nil { return }
        finished = []
        onDevice = []
        local = await Self.items()
    }

    nonisolated struct Item: @unchecked Sendable { let source: String; let size: Int64; let taken: Date; let resource: PHAssetResource; let asset: PHAsset }

    /** Every photo and video, newest first: its main file, plus the video half of a Live Photo. */
    @concurrent nonisolated private static func items() async -> [Item] {
        let opts = PHFetchOptions()
        opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        var out: [Item] = []
        PHAsset.fetchAssets(with: opts).enumerateObjects { a, _, _ in
            out.append(contentsOf: items(for: a))
        }
        return out
    }

    nonisolated private static func items(for a: PHAsset) -> [Item] {
        let rs = PHAssetResource.assetResources(for: a)
        let taken = a.creationDate ?? .now
        let main = rs.first { $0.type == .photo || $0.type == .video } ?? rs.first
        let paired = rs.first { $0.type == .pairedVideo }
        var out: [Item] = []
        for (r, tag) in [(main, ""), (paired, ":live")] {
            guard let r else { continue }
            // fileSize is not public API, but has been readable by KVC on every iOS release with PhotoKit resources.
            let size = (r.value(forKey: "fileSize") as? NSNumber)?.int64Value ?? 0
            out.append(Item(source: "ph:\(a.localIdentifier)\(tag)", size: size, taken: taken, resource: r, asset: a))
        }
        return out
    }

    /** Writes a resource (downloading it from iCloud when needed) to the outbox, where it waits until sent. */
    @concurrent nonisolated private static func export(_ item: Item) async throws -> URL {
        let r = item.resource
        let dir = BackupUploads.outbox.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appending(path: r.originalFilename)
        let opts = PHAssetResourceRequestOptions()
        opts.isNetworkAccessAllowed = true
        try await PHAssetResourceManager.default().writeData(for: r, toFile: file, options: opts)
        return file
    }

    #if os(iOS)
    static func registerBackgroundTask() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskId, using: nil) { task in
            Task { @MainActor in
                let job = Task { await Backup.shared.runIfEnabled() }
                task.expirationHandler = { job.cancel() }
                await job.value
                task.setTaskCompleted(success: Backup.shared.error == nil)
                Backup.schedule()
            }
        }
    }

    static func schedule() {
        guard shared.enabled else { return }
        let r = BGProcessingTaskRequest(identifier: taskId)
        r.requiresNetworkConnectivity = true
        r.earliestBeginDate = .now.addingTimeInterval(15 * 60)
        try? BGTaskScheduler.shared.submit(r)
    }
    #endif
}

/**
 * Backup uploads go through a background session: a file keeps sending after the app is suspended, and iOS
 * relaunches the app when it ends. Its copy waits in [outbox] until then.
 */
nonisolated final class BackupUploads: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let shared = BackupUploads()
    static let sessionId = "cloud.neko.app.backup.upload"
    static let outbox: URL = {
        var d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "backup-outbox")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        var v = URLResourceValues()
        v.isExcludedFromBackup = true // copies of photos already in the library
        try? d.setResourceValues(v)
        return d
    }()

    private let lock = NSLock()
    private var waiting: [Int: CheckedContinuation<Int, Error>] = [:]
    private var eventsDone: (() -> Void)?
    private var made: URLSession?
    /** One per process: a second session with the same identifier would not get this one's events. */
    private var session: URLSession {
        lock.withLock {
            if let made { return made }
            let c = URLSessionConfiguration.background(withIdentifier: Self.sessionId)
            c.sessionSendsLaunchEvents = true
            let s = URLSession(configuration: c, delegate: self, delegateQueue: nil)
            made = s
            return s
        }
    }

    /**
     * Uploads still under way (from a run the app was suspended in), by source. Outbox copies nothing is sending
     * are removed once an hour old, which spares one a single-photo backup is still exporting.
     */
    func settle() async -> Set<String> {
        var sending = Set<String>(), kept = Set<String>()
        for t in await session.allTasks {
            guard let (source, dir) = Self.parse(t.taskDescription) else { continue }
            sending.insert(source); kept.insert(dir)
        }
        let stale = Date.now.addingTimeInterval(-3600)
        for d in (try? FileManager.default.contentsOfDirectory(at: Self.outbox, includingPropertiesForKeys: [.creationDateKey])) ?? []
        where !kept.contains(d.lastPathComponent) && (try? d.resourceValues(forKeys: [.creationDateKey]).creationDate).flatMap { $0 } ?? .distantPast < stale {
            try? FileManager.default.removeItem(at: d)
        }
        return sending
    }

    /** Signed out: stops every upload, which carry the old token, and drops the copies waiting. */
    func reset() {
        session.getAllTasks { $0.forEach { $0.cancel() } }
        try? FileManager.default.removeItem(at: Self.outbox)
        try? FileManager.default.createDirectory(at: Self.outbox, withIntermediateDirectories: true)
    }

    /** Starts sending [file] and waits for the reply's status code; cancelling stops the wait, not the upload. */
    func send(_ req: URLRequest, file: URL, source: String) async throws -> Int {
        try Task.checkCancellation()
        let task = session.uploadTask(with: req, fromFile: file)
        task.taskDescription = source + "\t" + file.deletingLastPathComponent().lastPathComponent
        let id = task.taskIdentifier
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                lock.withLock { waiting[id] = c }
                task.resume()
            }
        } onCancel: {
            lock.withLock { waiting.removeValue(forKey: id) }?.resume(throwing: CancellationError())
        }
    }

    /** For a relaunch by the system: reconnects to the session and returns once its finished uploads are handled. */
    func events() async {
        await withCheckedContinuation { c in
            lock.withLock { eventsDone = { c.resume() } }
            _ = session
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let (_, dir) = Self.parse(task.taskDescription) { try? FileManager.default.removeItem(at: Self.outbox.appending(path: dir)) }
        guard let c = lock.withLock({ waiting.removeValue(forKey: task.taskIdentifier) }) else { return }
        if let error { c.resume(throwing: error) } else { c.resume(returning: (task.response as? HTTPURLResponse)?.statusCode ?? 0) }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        lock.withLock { () -> (() -> Void)? in defer { eventsDone = nil }; return eventsDone }?()
    }

    private static func parse(_ description: String?) -> (String, String)? {
        guard let parts = description?.split(separator: "\t", maxSplits: 1), parts.count == 2 else { return nil }
        return (String(parts[0]), String(parts[1]))
    }
}

struct BackupScreen: View {
    @State private var b = Backup.shared
    @State private var libs: [Library] = []

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    Image(systemName: b.running ? "arrow.triangle.2.circlepath" : b.pending == 0 ? "checkmark.icloud.fill" : "icloud.and.arrow.up")
                        .font(.system(size: 28)).foregroundStyle(Color.accent).symbolEffect(.rotate, isActive: b.running).frame(width: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(status).font(.headline)
                        if let e = b.error { Text(e).font(.subheadline).foregroundStyle(.red) }
                        else if let last = b.lastRun { Text("\(b.total) 項 · 上次備份 \(last.formatted(date: .abbreviated, time: .shortened))").font(.subheadline).foregroundStyle(.secondary) }
                    }
                }.padding(.vertical, 4)
                Button("立即備份") { Task { await b.run() } }.disabled(b.running || b.library.isEmpty)
                NavigationLink(value: Route.backupItems) {
                    LabeledContent("尚未備份的項目", value: "\(b.localAssets.count) 項")
                }
            }
            Section {
                Toggle("自動備份", isOn: $b.enabled)
                NavigationLink(value: Route.backupTarget) {
                    LabeledContent("備份位置", value: libs.first { $0.id == b.library }.map { "\($0.name) › \(b.folder.isEmpty ? b.defaultFolder : b.folder)" } ?? "未選擇")
                }
            } footer: {
                Text("裝置上的檔案不會被刪除。")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("備份")
        .task {
            await attempt {
                libs = try await Api.libraries()
                reconcileLibrary()
            }
        }
        .onChange(of: b.enabled) {
            #if os(iOS)
            if b.enabled { Backup.schedule() }
            #endif
            if b.enabled { Task { await b.run() } }
        }
    }

    private func reconcileLibrary() {
        if !libs.contains(where: { $0.id == b.library }) {
            b.library = libs.first(where: \.photos)?.id ?? libs.first?.id ?? ""
            if !b.library.isEmpty, b.error == "找不到這個儲存空間" { b.error = nil }
        }
    }

    private var status: String {
        if b.running { return b.pending.map { "正在備份 · 還剩 \($0) 項" } ?? "正在檢查…" }
        if b.library.isEmpty { return "尚未選擇備份位置" }
        if let p = b.pending { return p == 0 ? "已全部備份" : "還有 \(p) 項等待備份" }
        return b.enabled ? "自動備份已開啟" : "自動備份已關閉"
    }
}

/** Every device photo the NAS lacks, each with its cloud: waiting, being sent now, or sent this run. */
struct BackupItemsScreen: View {
    @State private var b = Backup.shared

    var body: some View {
        Group {
            if b.localAssets.isEmpty && !b.running {
                EmptyState(icon: "checkmark.icloud", title: "沒有尚未備份的項目", message: "這台裝置上的相片和影片都已經在 NAS 上。")
            } else {
                PhotoGrid(list: b.localAssets).environment(\.cloudBadges, true)
            }
        }
        .navigationTitle("尚未備份的項目")
        .task { await b.look() } // fills the list if nothing has scanned yet this session
    }
}

/** Where backups land: library, default or own folder, year/month folders, renaming by date. */
struct BackupTargetScreen: View {
    @State private var b = Backup.shared
    @State private var libs: [Library] = []
    @State private var naming = false
    @State private var pickingFolder = false
    @State private var text = ""

    var body: some View {
        let libName = libs.first { $0.id == b.library }?.name ?? ""
        Form {
            Section("新相片會存到") {
                Label(b.preview(libraryName: libName), systemImage: "folder.fill").font(.callout)
            }
            Section("這台裝置") {
                Button { text = b.deviceName; naming = true } label: { LabeledContent("裝置名稱", value: b.deviceName) }.foregroundStyle(.primary)
            }
            Section("備份到") {
                Picker("儲存空間", selection: $b.library) {
                    if !libs.contains(where: { $0.id == b.library }) {
                        Text(libs.isEmpty ? "沒有可用的儲存空間" : "未選擇").tag(b.library)
                    }
                    ForEach(libs) { Text($0.name).tag($0.id) }
                }
                .disabled(libs.isEmpty)
                Button { b.folder = ""; sync() } label: {
                    HStack {
                        VStack(alignment: .leading) { Text("預設資料夾"); Text(b.defaultFolder).font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        if b.folder.isEmpty { Image(systemName: "checkmark").foregroundStyle(Color.accent) }
                    }
                }
                .foregroundStyle(.primary)
                .accessibilityAddTraits(b.folder.isEmpty ? .isSelected : [])
                Button { pickingFolder = true } label: {
                    HStack {
                        VStack(alignment: .leading) { Text("自訂"); Text(b.folder.isEmpty ? "選擇儲存空間裡的資料夾" : b.folder).font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        if !b.folder.isEmpty { Image(systemName: "checkmark").foregroundStyle(Color.accent) }
                    }
                }
                .disabled(b.library.isEmpty)
                .foregroundStyle(.primary)
                .accessibilityAddTraits(b.folder.isEmpty ? [] : .isSelected)
            }
            Section {
                Toggle(isOn: $b.byMonth) { Text("自動建立年／月資料夾"); Text("依拍攝日期放進「2026 › 11」這類資料夾") }
                Toggle(isOn: $b.rename) { Text("依拍攝日期改名"); Text("例如 IMG_20261126_095412.jpg；同一秒拍攝的會加上 _1、_2") }
            } header: { Text("整理方式") } footer: {
                Text("變更只會套用到之後備份的檔案，已在 NAS 上的檔案不會移動。")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("備份位置")
        .task {
            await attempt {
                libs = try await Api.libraries()
                if !libs.contains(where: { $0.id == b.library }) {
                    b.library = libs.first(where: \.photos)?.id ?? libs.first?.id ?? ""
                    if !b.library.isEmpty, b.error == "找不到這個儲存空間" { b.error = nil }
                }
            }
        }
        .onChange(of: b.library) { sync() }
        .onChange(of: b.byMonth) { sync() }
        .onChange(of: b.rename) { sync() }
        .alert("裝置名稱", isPresented: $naming) {
            TextField("裝置名稱", text: $text)
            Button("儲存") {
                if let err = validateDeviceName(text) { Toast.shared.show(err) }
                else { b.deviceName = text.trimmingCharacters(in: .whitespacesAndNewlines); sync() }
            }
            Button("取消", role: .cancel) {}
        } message: { Text("這個名稱會用於預設資料夾，方便在 NAS 上分辨是哪台裝置。") }
        .sheet(isPresented: $pickingFolder) {
            LibraryFolderPickerSheet(
                lib: b.library,
                libName: libName.isEmpty ? "儲存空間" : libName,
                title: "選擇備份資料夾",
                confirmTitle: "選擇",
                initialDir: b.folder,
                allowRoot: false,
                rootHint: "請先點進一個資料夾，或點右上角新增資料夾作為備份位置。"
            ) { picked in
                b.folder = picked
                pickingFolder = false
                sync()
            }
        }
    }

    private func sync() { Task { await attempt { try await b.syncDevice() } } }
}

/** The folder rule nekod applies: no \\ : * ? " < > | and no leading dot. Returns nil if valid. */
func validateBackupFolder(_ s: String) -> String? {
    let t = s.trimmingCharacters(in: .whitespaces)
    if t.isEmpty || t.hasPrefix(".") || t.contains(where: { "\\:*?\"<>|".contains($0) }) {
        return "資料夾不能空白、不能包含 \\ : * ? \" < > |，也不能以 . 開頭"
    }
    return nil
}
