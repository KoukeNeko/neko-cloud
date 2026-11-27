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
    let deviceId: String

    var running = false
    var pending: Int?
    var total = 0
    var error: String?
    var lastRun: Date? { didSet { d.set(lastRun, forKey: "backup.last") } }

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
    }

    func runIfEnabled() async { if enabled && !library.isEmpty { await run() } }

    func run() async {
        guard !running, !library.isEmpty else { return }
        running = true; error = nil
        defer { running = false }
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited else { error = "沒有存取相片的權限"; return }
        do {
            try await Api.putDevice(deviceId, name: deviceName, library: library, folder: "", byMonth: true, rename: true)
            let items = await Self.items()
            total = items.count
            var missing: [Item] = []
            for start in stride(from: 0, to: items.count, by: 200) {
                let batch = Array(items[start..<min(start + 200, items.count)])
                let done = try await Api.backupCheck(deviceId, batch.map { ($0.source, $0.size) })
                missing += zip(batch, done).filter { !$1 }.map(\.0)
                pending = missing.count + (items.count - start - batch.count)
            }
            pending = missing.count
            for item in missing {
                try Task.checkCancellation()
                let file = try await Self.export(item)
                defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
                try await Api.backupUpload(deviceId, source: item.source, name: item.resource.originalFilename, file: file, taken: item.taken)
                pending = (pending ?? 1) - 1
            }
            lastRun = .now
        } catch is CancellationError {
        } catch { self.error = error.localizedDescription }
    }

    nonisolated struct Item: @unchecked Sendable { let source: String; let size: Int64; let taken: Date; let resource: PHAssetResource }

    /** Every photo and video, newest first: its main file, plus the video half of a Live Photo. */
    @concurrent nonisolated private static func items() async -> [Item] {
        let opts = PHFetchOptions()
        opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        var out: [Item] = []
        PHAsset.fetchAssets(with: opts).enumerateObjects { a, _, _ in
            let rs = PHAssetResource.assetResources(for: a)
            let taken = a.creationDate ?? .now
            let main = rs.first { $0.type == .photo || $0.type == .video } ?? rs.first
            let paired = rs.first { $0.type == .pairedVideo }
            for (r, tag) in [(main, ""), (paired, ":live")] {
                guard let r else { continue }
                // fileSize is not public API, but has been readable by KVC on every iOS release with PhotoKit resources.
                let size = (r.value(forKey: "fileSize") as? NSNumber)?.int64Value ?? 0
                out.append(Item(source: "ph:\(a.localIdentifier)\(tag)", size: size, taken: taken, resource: r))
            }
        }
        return out
    }

    /** Writes a resource (downloading it from iCloud when needed) to a temporary file. */
    @concurrent nonisolated private static func export(_ item: Item) async throws -> URL {
        let r = item.resource
        let dir = FileManager.default.temporaryDirectory.appending(path: "backup-\(UUID().uuidString)")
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

struct BackupScreen: View {
    @State private var b = Backup.shared
    @State private var libs: [Library] = []
    @State private var naming = false
    @State private var name = ""

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    Image(systemName: b.running ? "arrow.triangle.2.circlepath" : b.pending == 0 ? "checkmark.icloud.fill" : "icloud.and.arrow.up")
                        .font(.system(size: 28)).foregroundStyle(Color.accent).symbolEffect(.rotate, isActive: b.running).frame(width: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(status).font(.headline)
                        if let e = b.error { Text(e).font(.subheadline).foregroundStyle(.red) }
                        else if let last = b.lastRun { Text("\(b.total) 項 · 最後一次 \(last.formatted(date: .abbreviated, time: .shortened))").font(.subheadline).foregroundStyle(.secondary) }
                    }
                }.padding(.vertical, 4)
                Button("立即備份") { Task { await b.run() } }.disabled(b.running || b.library.isEmpty)
            }
            Section {
                Toggle("自動備份", isOn: $b.enabled)
                Picker("備份到", selection: $b.library) {
                    if b.library.isEmpty { Text("未選擇").tag("") }
                    ForEach(libs) { Text($0.name).tag($0.id) }
                }
                Button { name = b.deviceName; naming = true } label: { LabeledContent("裝置名稱", value: b.deviceName) }.foregroundStyle(.primary)
            } footer: {
                Text("新的相片會放在「\(defaultBackupFolder(platform: Backup.platform, name: b.deviceName))」，依拍攝日期分年／月資料夾並改名。裝置上的檔案不會被刪除。")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("備份")
        .toolbar { ToolbarItem(placement: .primaryAction) { AccountButton() } }
        .task {
            await attempt { libs = try await Api.libraries() }
            if b.library.isEmpty, let l = libs.first(where: \.photos) ?? libs.first { b.library = l.id }
        }
        .onChange(of: b.enabled) {
            #if os(iOS)
            if b.enabled { Backup.schedule() }
            #endif
            if b.enabled { Task { await b.run() } }
        }
        .alert("裝置名稱", isPresented: $naming) {
            TextField("裝置名稱", text: $name)
            Button("儲存") {
                if let err = validateDeviceName(name) { Toast.shared.show(err) }
                else { b.deviceName = name.trimmingCharacters(in: .whitespacesAndNewlines) }
            }
            Button("取消", role: .cancel) {}
        }
    }

    private var status: String {
        if b.running { return b.pending.map { "正在備份 · 剩 \($0) 項" } ?? "檢查中" }
        if b.library.isEmpty { return "還沒有選擇備份位置" }
        if let p = b.pending { return p == 0 ? "已全部備份" : "剩 \(p) 項等待備份" }
        return b.enabled ? "自動備份已開啟" : "自動備份已關閉"
    }
}
