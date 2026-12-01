import SwiftUI
import CoreImage.CIFilterBuiltins

// MARK: - Models (the /api/admin/* contract, hand-written like the other admin-only shapes)

nonisolated struct AdminStore: Codable, Sendable, Hashable, Identifiable {
    let id: String
    let name: String
    let path: String
    var available = false
    var total: Int64 = 0
    var free: Int64 = 0
    var assets = 0
    /** Indexes photos and videos; nil from older servers. */
    var photos: Bool? = nil
    var photoFolder: String? = nil
    var used: Int64 { max(total - free, 0) }
    var fraction: Double { total > 0 ? Double(used) / Double(total) : 0 }
}

nonisolated struct AdminCounts: Codable, Sendable, Hashable {
    var users = 0, libraries = 0, assets = 0, missing = 0
}

nonisolated struct AdminSystem: Codable, Sendable, Hashable {
    var version = "", os = "", startedAt = "", database = ""
    var counts = AdminCounts()
    var jobs: [String: Int] = [:]
    var storage: [AdminStore] = []
    var failed: Int { jobs["failed"] ?? 0 }
    var queued: Int { jobs["queued"] ?? 0 }
    var offline: [AdminStore] { storage.filter { !$0.available } }
    /** What needs a person: each unreachable storage, plus the failed jobs as one item. */
    var problems: Int { offline.count + (failed > 0 ? 1 : 0) }
}

nonisolated struct AdminUser: Codable, Sendable, Hashable, Identifiable {
    let id: String
    let username: String
    var isAdmin = false
    var createdAt = ""
    var lastLogin: String? = nil
}

nonisolated struct AdminJob: Codable, Sendable, Hashable, Identifiable {
    let id: Int64
    var kind = ""
    var status = ""
    var attempts = 0
    var error = ""
    var updatedAt = ""
}

nonisolated struct AdminSession: Codable, Sendable, Hashable, Identifiable {
    let id: String
    var username = ""
    var deviceName = ""
    var platform = ""
    var lastSeenAt = ""
    var current = false
}

nonisolated struct AdminConnect: Codable, Sendable, Hashable {
    var mode = "standard"
    var funnelUrl = "", wanUrl = "", lanUrl = ""
    var requireApproval = true
    var adminLanOnly = false
    var publicURL: String { mode == "funnel" ? funnelUrl : wanUrl }
}

nonisolated struct AdminFunnel: Codable, Sendable, Hashable {
    var tailscale = "", dnsName = "", funnel = "", publicDns = "", https = "", error = ""
}

nonisolated struct AdminPairCreated: Codable, Sendable, Hashable {
    let id: String
    let uri: String
    var expiresAt = ""
}

nonisolated struct AdminPair: Codable, Sendable, Hashable, Identifiable {
    let id: String
    var status = ""
    var username = ""
    var deviceName = ""
    var platform = ""
    var verifyCode = ""
    var expiresAt = ""
    /** "482917" read aloud as "482 917". */
    var spacedCode: String { verifyCode.count == 6 ? "\(verifyCode.prefix(3)) \(verifyCode.suffix(3))" : verifyCode }
}

private nonisolated struct Probe: Decodable { var ok = false, error = "", latencyMs = 0 }
private nonisolated struct Retried: Decodable { var retried = 0 }

// MARK: - Model

@Observable final class AdminModel {
    var system: AdminSystem?
    var jobs: [AdminJob]?
    var users: [AdminUser]?
    var sessions: [AdminSession]?
    var connect: AdminConnect?
    var funnel: AdminFunnel?
    var pairId: String?
    var pair: AdminPair?
    var pending: [AdminPair] = []
    var jobFilter = JobFilter.all

    enum JobFilter: String, CaseIterable, Identifiable {
        case all = "全部", failed = "失敗", active = "進行中", done = "完成"
        var id: Self { self }
    }

    func count(_ f: JobFilter) -> Int { (jobs ?? []).filter { matches($0, f) }.count }
    func matches(_ j: AdminJob, _ f: JobFilter) -> Bool {
        switch f {
        case .all: true
        case .failed: j.status == "failed"
        case .active: j.status == "running" || j.status == "queued"
        case .done: j.status == "done"
        }
    }

    // Background refreshes stay quiet; failures surface when a person acts.
    func loadSystem() async { if let v: AdminSystem = try? await Api.get("/admin/system") { system = v } }
    func loadJobs() async { if let v: [AdminJob] = try? await Api.get("/admin/jobs") { jobs = v } }
    func loadUsers() async { if let v: [AdminUser] = try? await Api.get("/admin/users") { users = v } }
    func loadPending() async { if let v: [AdminPair] = try? await Api.get("/admin/pairs/pending") { pending = v } }
    func loadSessions() async { if let v: [AdminSession] = try? await Api.get("/admin/sessions") { sessions = v } }
    func loadConnect() async {
        if let v: AdminConnect = try? await Api.get("/admin/connect") { connect = v }
        if connect?.mode == "funnel", let f: AdminFunnel = try? await Api.get("/admin/connect/funnel") { funnel = f }
    }
    func loadAll() async {
        async let a: Void = loadSystem()
        async let b: Void = loadJobs()
        async let c: Void = loadUsers()
        async let d: Void = loadSessions()
        async let e: Void = loadConnect()
        _ = await (a, b, c, d, e)
    }

    func retryFailed() async {
        await attempt {
            let r: Retried = try JSONDecoder().decode(Retried.self, from: try await Api.sendData("POST", "/admin/jobs/retry"))
            Toast.shared.show("已重新排入 \(r.retried) 個工作")
            await loadJobs(); await loadSystem()
        }
    }

    /** Drops failed jobs the admin chose to ignore: one, or all when [id] is nil. */
    func dismissFailed(_ id: Int64? = nil) async {
        await attempt {
            try await Api.send("DELETE", id.map { "/admin/jobs/\($0)" } ?? "/admin/jobs")
            if id == nil { Toast.shared.show("已清除失敗的工作") }
            await loadJobs(); await loadSystem()
        }
    }

    @discardableResult
    func putConnect(_ body: [String: Any]) async -> Bool {
        var ok = false
        await attempt {
            connect = try JSONDecoder().decode(AdminConnect.self, from: try await Api.sendData("PUT", "/admin/connect", body))
            await loadConnect()
            ok = true
        }
        return ok
    }

    /** Watches a pairing code so the 連線 page can show the device that scanned it. */
    func pollPair() async {
        guard let id = pairId else { return }
        guard let p: AdminPair = try? await Api.get("/pair/\(id)") else { return }
        pair = p
        switch p.status {
        case "approved": Toast.shared.show("\(p.deviceName.isEmpty ? "新裝置" : p.deviceName) 已登入"); pairId = nil; pair = nil; await loadSessions()
        case "rejected", "expired": pairId = nil; pair = nil
        default: break
        }
    }

    func decide(_ p: AdminPair, approve: Bool) async {
        await attempt {
            try await Api.send("POST", "/pair/\(p.id)/\(approve ? "approve" : "reject")")
            pairId = nil; pair = nil
            pending.removeAll { $0.id == p.id }
            if approve { await loadSessions() }
        }
    }
}

// MARK: - Shell

/** The administrator's own full-screen shell: five native tabs and a close button back to the app. */
struct AdminShell: View {
    private enum Page: Hashable { case overview, storage, connect, users, jobs }
    @State private var m = AdminModel()
    @State private var page = Page.overview

    var body: some View {
        TabView(selection: $page) {
            Tab("總覽", systemImage: "chart.bar.xaxis", value: Page.overview) {
                NavigationStack { OverviewPage(m: m, showFailed: { m.jobFilter = .failed; page = .jobs }, showStorage: { page = .storage }) }
            }
            Tab("儲存", systemImage: "externaldrive", value: Page.storage) { NavigationStack { StoragePage(m: m) } }
            Tab("連線", systemImage: "network", value: Page.connect) { NavigationStack { ConnectPage(m: m) } }
                .badge(m.pending.count)
            Tab("使用者", systemImage: "person.2", value: Page.users) { NavigationStack { UsersPage(m: m) } }
            Tab("工作", systemImage: "list.bullet.rectangle", value: Page.jobs) { NavigationStack { JobsPage(m: m) } }
                .badge(m.system?.failed ?? 0)
        }
        .keepAdminTabBarVisible()
        .task {
            await m.loadAll()
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                await m.pollPair()
                await m.loadPending()
                tick += 1
                if tick % 3 == 0 { await m.loadSystem(); await m.loadJobs() }
            }
        }
    }
}

private extension View {
    /** A large-title page with the close button every admin page carries. */
    func adminPage(_ title: String, subtitle: String? = nil) -> some View { modifier(AdminPageBar(title: title, subtitle: subtitle)) }

    func grouped() -> some View {
        #if os(iOS)
        listStyle(.insetGrouped)
        #else
        self
        #endif
    }

    /** Prevents AdminShell's tab bar from inheriting MainShell's onScrollDown minimization on iOS 26+. */
    @ViewBuilder func keepAdminTabBarVisible() -> some View {
        #if os(iOS)
        if #available(iOS 26.0, *) {
            tabBarMinimizeBehavior(.never)
        } else {
            self
        }
        #else
        self
        #endif
    }

    /** Floating Liquid Glass pill container on iOS 26+ with a material fallback on older OS versions. */
    @ViewBuilder func savePillChrome() -> some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            glassEffect(.regular.interactive(), in: .capsule)
        } else {
            background(.ultraThinMaterial, in: .capsule)
                .overlay(Capsule().strokeBorder(.primary.opacity(0.12), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.25), radius: 14, y: 6)
        }
    }
}

private struct AdminPageBar: ViewModifier {
    let title: String
    let subtitle: String?
    @Environment(\.dismiss) private var dismiss
    func body(content: Content) -> some View {
        let page = content.navigationTitle(title).toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("關閉", systemImage: "xmark") { dismiss() } }
        }
        if #available(iOS 26, macOS 11, *), let subtitle { page.navigationSubtitle(subtitle) } else { page }
    }
}

private struct Pill: View {
    let text: String, color: Color
    var body: some View {
        Text(text).font(.footnote.weight(.semibold)).foregroundStyle(color)
            .padding(.horizontal, 10).padding(.vertical, 3).background(color.opacity(0.15), in: .capsule)
    }
}

/** An app-wide icon tile, like Settings draws. */
private struct Tile: View {
    let icon: String, color: Color
    var size: CGFloat = 32
    var body: some View {
        Image(systemName: icon).font(.system(size: size / 2)).foregroundStyle(.white)
            .frame(width: size, height: size).background(color.gradient, in: .rect(cornerRadius: size / 4))
    }
}

/** The capacity bar the web admin uses. */
private struct Meter: View {
    let fraction: Double
    var body: some View {
        let color: Color = fraction > 0.95 ? .red : fraction > 0.85 ? .orange : .accent
        Capsule().fill(Color.secondary.opacity(0.25))
            .overlay(alignment: .leading) {
                GeometryReader { g in Capsule().fill(color).frame(width: g.size.width * min(max(fraction, 0), 1)) }
            }
            .frame(height: 9).accessibilityElement().accessibilityLabel("已使用 \(Int(fraction * 100))%")
    }
}

private struct StoreRow: View {
    let store: AdminStore
    var chevron = true
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Circle().fill(store.available ? Color.green : Color.red).frame(width: 9, height: 9)
                VStack(alignment: .leading, spacing: 1) {
                    Text(store.name).font(.headline)
                    Text(store.path).font(.footnote.monospaced()).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if chevron { Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary) }
            }
            if store.available {
                Meter(fraction: store.fraction)
                HStack {
                    Text("\(Text(fmtBytes(store.used)).fontWeight(.semibold).foregroundStyle(.primary)) / \(fmtBytes(store.total))")
                    Spacer()
                    Text("\(store.assets.formatted()) 項相片與影片")
                }.font(.footnote).foregroundStyle(.secondary)
            } else {
                Text("無法存取資料夾。請確認磁碟已掛載。").font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4).contentShape(.rect)
    }
}

private func ago(_ s: String?) -> String {
    guard let d = s.flatMap(parseDate) else { return "" }
    let f = RelativeDateTimeFormatter()
    f.locale = Locale(identifier: "zh_TW"); f.unitsStyle = .short
    return f.localizedString(for: d, relativeTo: .now)
}

func copyText(_ s: String) {
    #if os(iOS)
    UIPasteboard.general.string = s
    #else
    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s, forType: .string)
    #endif
    Toast.shared.show("已複製")
}

// MARK: - 總覽

private struct OverviewPage: View {
    let m: AdminModel
    let showFailed: () -> Void
    let showStorage: () -> Void

    var body: some View {
        let sys = m.system
        let problems = sys?.problems ?? 0
        List {
            Section {
                NavigationLink {
                    ServerUpdatesPage()
                } label: {
                    Label("伺服器更新", systemImage: "arrow.down.circle")
                }
            }
            if let sys {
                Section {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack(spacing: 14) {
                            Image(systemName: problems > 0 ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                                .font(.system(size: 28)).foregroundStyle(problems > 0 ? .orange : .green)
                                .frame(width: 56, height: 56).background((problems > 0 ? Color.orange : .green).opacity(0.15), in: .rect(cornerRadius: 18))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(problems > 0 ? "有 \(problems) 個問題需要處理" : "運作正常").font(.title3.bold())
                                Text(summary(sys)).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                        if sys.failed > 0 {
                            Button { Task { await m.retryFailed() } } label: {
                                Label("重試 \(sys.failed) 個失敗的工作", systemImage: "arrow.clockwise").frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent).controlSize(.large).buttonBorderShape(.capsule)
                        }
                    }
                    .padding(.vertical, 6)
                }
                if problems > 0 {
                    Section("需要處理") {
                        ForEach(sys.offline) { s in
                            Button(action: showStorage) {
                                HStack(spacing: 12) {
                                    Tile(icon: "externaldrive.badge.xmark", color: .red)
                                    VStack(alignment: .leading) {
                                        Text("「\(s.name)」無法存取").foregroundStyle(.primary)
                                        Text(s.path).font(.footnote.monospaced()).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                                }
                            }
                        }
                        ForEach((m.jobs ?? []).filter { $0.status == "failed" }.prefix(1)) { j in
                            HStack(alignment: .top, spacing: 12) {
                                Tile(icon: "exclamationmark.circle.fill", color: .orange)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("\(jobName(j.kind)) \(Text("#\(j.id)").font(.subheadline.monospaced()).foregroundStyle(.secondary))")
                                    if !j.error.isEmpty { Text(j.error).font(.footnote.monospaced()).foregroundStyle(.secondary).lineLimit(3) }
                                }
                            }
                        }
                        if sys.failed > 0 {
                            Button(action: showFailed) {
                                HStack {
                                    Text("查看全部 \(sys.failed) 個失敗的工作")
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                                }
                            }
                        }
                    }
                }
                Section {
                    ForEach(sys.storage) { s in Button(action: showStorage) { StoreRow(store: s) }.buttonStyle(.plain) }
                } header: { HStack { Text("儲存空間"); Spacer(); Text("\(sys.storage.count) 個") } }
                if problems == 0 {
                    Section("狀態") {
                        Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                            GridRow { readout("相片與影片", sys.counts.assets); readout("排隊中", sys.queued) }
                            Divider()
                            GridRow { readout("失敗的工作", sys.failed); readout("使用者", sys.counts.users) }
                        }
                    }
                }
            }
        }
        .grouped()
        .overlay { if m.system == nil { ProgressView() } }
        .adminPage("總覽", subtitle: sys.map { "\($0.database) · \($0.os)\(uptime($0))" })
        .reloadable { await m.loadSystem(); await m.loadJobs() }
    }

    private func readout(_ title: String, _ n: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.footnote).foregroundStyle(.secondary)
            Text(n.formatted()).font(.title.weight(.semibold)).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 10)
    }

    private func uptime(_ s: AdminSystem) -> String {
        guard let start = parseDate(s.startedAt) else { return "" }
        let f = DateComponentsFormatter()
        f.allowedUnits = [.day, .hour, .minute]; f.maximumUnitCount = 1; f.unitsStyle = .full
        f.calendar = Calendar(identifier: .gregorian); f.calendar?.locale = Locale(identifier: "zh_TW")
        return f.string(from: start, to: .now).map { " · 已運作 \($0)" } ?? ""
    }

    private func summary(_ s: AdminSystem) -> String {
        if s.problems == 0 { return "儲存空間、背景程式與工作佇列都沒有問題。" }
        var parts = s.offline.map { "「\($0.name)」無法存取" }
        if s.failed > 0 { parts.append("\(s.failed) 個工作失敗") }
        return parts.joined(separator: " · ")
    }
}

private struct ServerUpdatesPage: View {
    @State private var info: ServerUpdateStatus?
    @State private var error: String?
    @State private var busy = false
    @State private var confirming: UpdateScope?
    private var active: Bool { info?.state == "queued" || info?.state == "running" }
    // A separate worker process lets the API update alone and the background work follow later.
    private var background: String { info?.background ?? "" }
    private var split: Bool { !background.isEmpty }

    var body: some View {
        List {
            Section {
                LabeledContent("目前版本", value: info?.current ?? "—")
                LabeledContent("最新穩定版", value: info?.latest.isEmpty == false ? info?.latest ?? "—" : "—")
                if split {
                    LabeledContent("背景工作版本", value: background)
                }
                Button("檢查更新") { Task { await refresh(check: true) } }
                    .disabled(busy || active)
                if let info, info.ready && !active {
                    if info.available {
                        if split {
                            Button("全部更新") { confirming = .all }.disabled(busy)
                            Button("只更新 API 與網頁") { confirming = .api }.disabled(busy)
                        } else {
                            Button("更新伺服器") { confirming = .all }.disabled(busy)
                        }
                    }
                    if split && background != info.current {
                        Button("更新背景工作") { confirming = .background }.disabled(busy)
                    }
                }
            } footer: {
                if let error { Text(error) }
                else if let info { Text(message(info)) }
            }
        }
        .grouped()
        .adminPage("伺服器更新")
        .task {
            await refresh()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                if active { await refresh() }
            }
        }
        .confirmationDialog(confirming.map { title($0) } ?? "", isPresented: Binding(
            get: { confirming != nil }, set: { if !$0 { confirming = nil } }
        ), titleVisibility: .visible, presenting: confirming) { scope in
            Button(label(scope)) {
                if let target = scope == .background ? info?.current : info?.latest {
                    Task { await apply(target, scope) }
                }
            }
            Button("取消", role: .cancel) {}
        } message: { scope in
            switch scope {
            case .all: Text(split ? "會重新啟動 API、背景工作與 ML 服務，進行中的掃描會從頭開始。" : "更新期間，Neko Cloud 與 ML 服務可能暫時無法連線。")
            case .api: Text("背景工作繼續執行舊版本，之後可在這裡更新。")
            case .background: Text("進行中的掃描與索引會中斷，之後從頭開始。")
            }
        }
    }

    private enum UpdateScope: String { case all = "", api, background }

    private func label(_ scope: UpdateScope) -> String {
        switch scope {
        case .all: split ? "全部更新" : "更新伺服器"
        case .api: "只更新 API 與網頁"
        case .background: "更新背景工作"
        }
    }

    private func title(_ scope: UpdateScope) -> String {
        let target = scope == .background ? info?.current ?? "" : info?.latest ?? ""
        return "\(label(scope))至 v\(target)？"
    }

    private func refresh(check: Bool = false) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let query: [String: String?] = check ? ["check": "1"] : [:]
            info = try await Api.get(ApiPaths.serverUpdateStatus, query)
            error = nil
        } catch {
            if !Task.isCancelled {
                self.error = active ? "正在等待伺服器重新啟動…" : error.localizedDescription
            }
        }
    }

    private func apply(_ target: String, _ scope: UpdateScope) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let data = try await Api.sendData("POST", ApiPaths.serverUpdateApply, ["target": target, "scope": scope.rawValue])
            info = try JSONDecoder().decode(ServerUpdateStatus.self, from: data)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func message(_ info: ServerUpdateStatus) -> String {
        switch info.state {
        case "queued": return "已排程更新至 v\(info.target)"
        case "running": return "正在更新至 v\(info.target)"
        case "done": return "已完成 v\(info.target) 更新"
        case "failed":
            if info.current == info.target || info.current == "v\(info.target)" {
                return "伺服器已在執行 v\(info.target)，但上次更新未通過 updater 的部署確認。"
            }
            return "更新至 v\(info.target) 失敗。請查看 updater 日誌。"
        default:
            if !info.ready { return "Compose 更新服務尚未啟用。" }
            if info.available { return "有可用更新 v\(info.latest)。" }
            if split && background != info.current { return "背景工作仍是 v\(background)" }
            return info.latest.isEmpty ? "" : "沒有可直接套用的穩定版更新。"
        }
    }
}

private func jobName(_ kind: String) -> String {
    ["scan_library": "掃描儲存空間", "index_asset": "建立縮圖與索引", "index_track": "讀取音樂資訊", "geo_asset": "查詢地點", "ml_asset": "辨識相片內容"][kind] ?? kind
}

// MARK: - 儲存

private struct StoragePage: View {
    let m: AdminModel
    @State private var removing: AdminStore?
    @State private var adding = false
    @State private var choosingPhotoFolder: AdminStore?
    @State private var savingPhotoFolder = false

    var body: some View {
        List {
            Section {
                ForEach(m.system?.storage ?? []) { s in
                    // A Menu, not a confirmation dialog: iOS 26 shows that as a popover, and a sheet
                    // requested while it is closing (the folder picker) never appears.
                    Menu {
                        Button("重新掃描") { Task { await scan(s) } }
                        if let on = s.photos {
                            Button(on ? "停止索引相片（只用於檔案）" : "索引相片與影片") { Task { await setPhotos(s, !on) } }
                        }
                        if s.photoFolder != nil {
                            Button("選擇相片資料夾…") { choosingPhotoFolder = s }
                        }
                        Button("移除儲存空間…", role: .destructive) { removing = s }
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            StoreRow(store: s)
                            if s.photos == true, let folder = s.photoFolder, !folder.isEmpty {
                                Label("相片：\(folder)", systemImage: "photo.on.rectangle")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }.buttonStyle(.plain)
                }
            } header: {
                Text("每個儲存空間對應伺服器上的一個資料夾，Neko Cloud 不會搬動或改寫裡面的檔案。").textCase(nil).font(.footnote)
            } footer: { Text("點一下儲存空間可重新掃描或移除。") }
        }
        .grouped()
        .overlay { if m.system == nil { ProgressView() } else if m.system?.storage.isEmpty == true { EmptyState(icon: "externaldrive", title: "還沒有儲存空間", message: "按右上角的 + 加入伺服器上的資料夾。") } }
        .adminPage("儲存空間")
        .toolbar { ToolbarItem(placement: .primaryAction) { Button("新增儲存空間", systemImage: "plus") { adding = true } } }
        .reloadable { await m.loadSystem() }
        .sheet(isPresented: $adding) { AddStoreSheet(m: m) }
        .sheet(item: $choosingPhotoFolder) { s in
            LibraryFolderPickerSheet(
                lib: s.id, libName: s.name, title: "選擇相片資料夾", confirmTitle: "選擇",
                initialDir: s.photoFolder ?? "", rootHint: "選擇最上層會索引整個儲存空間。",
                busy: savingPhotoFolder
            ) { folder in
                Task { await savePhotoFolder(s, folder: folder) }
            }
        }
        .confirmationDialog("要移除「\(removing?.name ?? "")」嗎？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible, presenting: removing) { s in
            Button("移除", role: .destructive) { Task { await remove(s) } }
            Button("取消", role: .cancel) {}
        } message: { _ in Text("只會從 Neko Cloud 移除，伺服器上的檔案不受影響。") }
    }

    private func scan(_ s: AdminStore) async {
        await attempt { try await Api.send("POST", "/admin/libraries/\(s.id)/scan"); Toast.shared.show("已開始掃描「\(s.name)」"); await m.loadJobs() }
    }

    private func setPhotos(_ s: AdminStore, _ on: Bool) async {
        await attempt {
            try await Api.send("PUT", "/admin/libraries/\(s.id)/photos", ["photos": on])
            Toast.shared.show(on ? "「\(s.name)」開始索引相片" : "「\(s.name)」的相片已從相片中移除")
            await m.loadSystem()
        }
    }

    private func savePhotoFolder(_ s: AdminStore, folder: String) async {
        guard !savingPhotoFolder else { return }
        savingPhotoFolder = true
        defer { savingPhotoFolder = false }
        await attempt {
            try await Api.send("PUT", "/admin/libraries/\(s.id)/photos", ["photos": true, "folder": folder])
            choosingPhotoFolder = nil
            Toast.shared.show(folder.isEmpty ? "開始索引整個儲存空間的相片" : "開始索引「\(folder)」中的相片")
            await m.loadSystem()
        }
    }

    private func remove(_ s: AdminStore) async {
        await attempt { try await Api.send("DELETE", "/admin/libraries/\(s.id)"); Toast.shared.show("已移除「\(s.name)」"); await m.loadSystem() }
    }
}

private struct AddStoreSheet: View {
    let m: AdminModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var path = ""
    @State private var owner = ""
    @State private var photos = true
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("名稱", text: $name)
                    HStack {
                        TextField("資料夾路徑", text: $path).font(.body.monospaced())
                            #if os(iOS)
                            .textInputAutocapitalization(.never).keyboardType(.URL)
                            #endif
                            .autocorrectionDisabled()
                        if error != nil { Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red) }
                    }
                    NavigationLink { ServerFolderPicker(chosen: $path, at: path) } label: { Label("選擇資料夾", systemImage: "folder") }
                } footer: {
                    if let error { Text(error).foregroundStyle(.red) }
                }
                Section {
                    Picker("擁有者", selection: $owner) {
                        Text("只有管理員").tag("")
                        ForEach(m.users ?? []) { Text($0.username).tag($0.id) }
                    }
                    Toggle("索引相片與影片", isOn: $photos)
                } footer: { Text("伺服器上的資料夾路徑，例如 /media/photos。Neko Cloud 只會索引，不會搬動檔案。") }
            }
            .formStyle(.grouped)
            .navigationTitle("新增儲存空間")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("新增") { Task { await add() } }
                        .disabled(busy || name.trimmingCharacters(in: .whitespaces).isEmpty || path.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .interactiveDismissDisabled(busy)
            .task { if m.users == nil { await m.loadUsers() } }
            .onChange(of: path) { if name.trimmingCharacters(in: .whitespaces).isEmpty { name = (path as NSString).lastPathComponent } }
        }
        .presentationDetents([.medium, .large])
    }

    private func add() async {
        busy = true; error = nil
        defer { busy = false }
        do {
            try await Api.send("POST", "/admin/libraries", ["name": name, "path": path, "photos": photos, "owner": owner])
            await m.loadSystem()
            Toast.shared.show(photos ? "已新增儲存空間，開始掃描" : "已新增儲存空間")
            dismiss()
        } catch is CancellationError {} catch { self.error = error.localizedDescription }
    }
}

/** Browses folders on the server (the setup wizard's /admin/folders) to fill in a library path. */
private struct ServerFolderPicker: View {
    private nonisolated struct Listing: Decodable {
        nonisolated struct Dir: Decodable { let name: String; let path: String; var library: String? }
        let path: String
        let parent: String
        var library: String?
        let dirs: [Dir]
    }
    @Binding var chosen: String
    @State var at: String
    @Environment(\.dismiss) private var dismiss
    @State private var here: Listing?
    @State private var error: String?

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red) }
            if let h = here {
                if !h.parent.isEmpty {
                    Button { at = h.parent } label: { Label("上一層", systemImage: "arrow.turn.left.up") }
                }
                ForEach(h.dirs, id: \.path) { d in
                    Button { at = d.path } label: {
                        HStack {
                            Label(d.name, systemImage: "folder")
                            Spacer()
                            if let l = d.library { Text("已是「\(l)」").font(.footnote).foregroundStyle(.secondary) }
                        }
                    }
                }
                if h.dirs.isEmpty { Text("沒有子資料夾").foregroundStyle(.secondary) }
            } else if error == nil {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .navigationTitle(here.map { ($0.path as NSString).lastPathComponent } ?? "選擇資料夾")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .safeAreaInset(edge: .bottom) {
            if let p = here?.path { Text(p).font(.footnote.monospaced()).foregroundStyle(.secondary).padding(8) }
        }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("選擇") { if let p = here?.path { chosen = p; dismiss() } }
                    .disabled(here == nil || here?.library != nil) // already a library
            }
        }
        .task(id: at) {
            do {
                here = try await Api.get("/admin/folders", ["path": at.trimmingCharacters(in: .whitespaces).isEmpty ? nil : at])
                error = nil
            } catch is CancellationError {} catch { self.error = error.localizedDescription }
        }
    }
}

// MARK: - 連線與裝置

private struct ConnectPage: View {
    let m: AdminModel
    @State private var edited: AdminConnect?
    @State private var saving = false
    @State private var pairing = false
    @State private var editing = false
    @State private var draft = ""
    @State private var revoke: AdminSession?

    private var displayed: AdminConnect? { edited ?? m.connect }

    private var hasChanges: Bool {
        guard let d = edited, let s = m.connect else { return false }
        return d.mode != s.mode
            || d.funnelUrl != s.funnelUrl
            || d.wanUrl != s.wanUrl
            || d.requireApproval != s.requireApproval
            || d.adminLanOnly != s.adminLanOnly
    }

    var body: some View {
        let c = displayed
        List {
            ForEach(m.pending) { pending($0) }
            if let c {
                Section {
                    Picker("連線方式", selection: Binding(
                        get: { c.mode },
                        set: { v in updateDraft { $0.mode = v } }
                    )) {
                        Text("Tailscale Funnel").tag("funnel")
                        Text("標準連線").tag("standard")
                    }
                    .pickerStyle(.segmented).labelsHidden()
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                } header: { Text("連線方式") } footer: {
                    Text(c.mode == "funnel" ? "不需購買網域或開放連接埠，經由 Tailscale 對外連線。" : "使用 DuckDNS、自有網域，或只在區網內使用。")
                }
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 10) {
                            Circle().fill(c.publicURL.isEmpty ? Color.secondary : .green).frame(width: 9, height: 9)
                            Text(c.publicURL.isEmpty ? "尚未設定外網網址" : c.publicURL).font(.callout.monospaced().weight(.semibold)).textSelection(.enabled)
                        }
                        if c.mode == "standard", c.publicURL.hasPrefix("https://") {
                            Label("不經第三方中繼", systemImage: "lock.fill").font(.footnote.weight(.semibold)).foregroundStyle(.green)
                        }
                    }
                    if !c.lanUrl.isEmpty { LabeledContent("區網直連位址") { Text(c.lanUrl.replacingOccurrences(of: "http://", with: "")).font(.callout.monospaced()) } }
                    if !c.publicURL.isEmpty { Button("複製網址") { copyText(c.publicURL) } }
                    Button("檢測連線") { Task { await probe(c) } }
                    Button("變更網址…") { draft = c.publicURL; editing = true }
                }
                if c.mode == "funnel", let f = m.funnel { funnelSection(f) }
                Section {
                    toggle("新裝置掃碼後需經核准", "掃描 QR Code 後，需由管理員按「核准」才會登入", c.requireApproval) { $0.requireApproval = $1 }
                    toggle("管理介面僅限區網存取", "外網只開放一般 App 與公開分享連結", c.adminLanOnly) { $0.adminLanOnly = $1 }
                } header: { Text("安全防護") }
            }
            Section {
                ForEach(m.sessions ?? []) { s in
                    HStack(spacing: 12) {
                        Tile(icon: icon(s.platform), color: .gray, size: 40)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(s.deviceName.isEmpty ? "已登入裝置" : s.deviceName)
                            Text([s.username, s.current ? "這台裝置" : ago(s.lastSeenAt)].joined(separator: " · ")).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .swipeActions { if !s.current { Button("登出", role: .destructive) { revoke = s } } }
                }
            } header: { Text("已登入裝置（\(m.sessions?.count ?? 0)）") } footer: { Text("向左滑動可登出裝置。閒置超過 30 天的裝置會自動過期。") }
        }
        .grouped()
        #if os(iOS)
        .toolbarVisibility(.visible, for: .navigationBar)
        .toolbarVisibility(.visible, for: .tabBar)
        #endif
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if hasChanges {
                savePill
                    .padding(.horizontal, 16)
                    .padding(.bottom, 10)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.34, dampingFraction: 0.84), value: hasChanges)
        .onAppear {
            if edited == nil, let current = m.connect { edited = current }
        }
        .onChange(of: m.connect) { oldValue, newValue in
            guard let newValue else { return }
            if edited == nil || edited == oldValue {
                edited = newValue
            }
        }
        .adminPage("連線與裝置", subtitle: c.map { c in
            let host = URL(string: c.publicURL)?.host() ?? ""
            return (c.mode == "funnel" ? "Tailscale Funnel" : "標準連線") + (host.isEmpty ? "" : "（\(host)）")
        })
        .toolbar { ToolbarItem(placement: .primaryAction) { Button("掃碼配對新裝置", systemImage: "qrcode") { pairing = true } } }
        .reloadable {
            await m.loadConnect()
            await m.loadSessions()
            if !hasChanges, let current = m.connect { edited = current }
        }
        .sheet(isPresented: $pairing) { PairSheet(m: m) }
        .alert("變更網址", isPresented: $editing) {
            TextField("https://", text: $draft)
                #if os(iOS)
                .textInputAutocapitalization(.never).keyboardType(.URL)
                #endif
            Button("套用") {
                let value = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                updateDraft { c in
                    if c.mode == "funnel" { c.funnelUrl = value } else { c.wanUrl = value }
                }
            }
            Button("取消", role: .cancel) {}
        } message: { Text("外網網址需以 https:// 開頭；留空表示不設定。按下底部的「儲存變更」後才會生效。") }
        .confirmationDialog("要登出「\(revoke?.deviceName ?? "")」嗎？", isPresented: Binding(get: { revoke != nil }, set: { if !$0 { revoke = nil } }), titleVisibility: .visible, presenting: revoke) { s in
            Button("登出裝置", role: .destructive) {
                Task { await attempt { try await Api.send("DELETE", "/admin/sessions/\(s.id)"); await m.loadSessions() } }
            }
            Button("取消", role: .cancel) {}
        } message: { _ in Text("登出後，該裝置需要重新登入。") }
    }

    private var savePill: some View {
        HStack(spacing: 10) {
            Button {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                    edited = m.connect
                }
            } label: {
                Text("復原")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
            }
            .buttonStyle(.plain)
            .disabled(saving)

            Button {
                Task { await saveChanges() }
            } label: {
                HStack(spacing: 6) {
                    if saving {
                        ProgressView().controlSize(.small).tint(.white)
                    } else {
                        Image(systemName: "checkmark")
                            .font(.subheadline.weight(.bold))
                    }
                    Text(saving ? "正在儲存…" : "儲存變更")
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .background(Color.accent, in: .capsule)
            }
            .buttonStyle(.plain)
            .disabled(saving)
        }
        .padding(.leading, 6)
        .padding(.trailing, 5)
        .padding(.vertical, 5)
        .savePillChrome()
    }

    private func updateDraft(_ mutate: (inout AdminConnect) -> Void) {
        var next = edited ?? m.connect ?? AdminConnect()
        mutate(&next)
        withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
            edited = next
        }
    }

    private func saveChanges() async {
        guard !saving, let d = edited, let s = m.connect else { return }
        var patch: [String: Any] = [:]
        if d.mode != s.mode { patch["mode"] = d.mode }
        if d.funnelUrl != s.funnelUrl { patch["funnelUrl"] = d.funnelUrl }
        if d.wanUrl != s.wanUrl { patch["wanUrl"] = d.wanUrl }
        if d.requireApproval != s.requireApproval { patch["requireApproval"] = d.requireApproval }
        if d.adminLanOnly != s.adminLanOnly { patch["adminLanOnly"] = d.adminLanOnly }
        guard !patch.isEmpty else { return }

        saving = true
        defer { saving = false }
        let ok = await m.putConnect(patch)
        if ok {
            edited = m.connect
            Toast.shared.show("已儲存連線設定")
        }
    }

    private func pending(_ p: AdminPair) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Tile(icon: icon(p.platform), color: .orange, size: 40)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(p.deviceName.isEmpty ? "新裝置" : p.deviceName) 要求登入").font(.headline)
                        Text("以 \(p.username) 的帳號 · 驗證碼 \(Text(p.spacedCode).font(.subheadline.monospaced()).foregroundStyle(.primary))").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 8) {
                    Button { Task { await m.decide(p, approve: false) } } label: { Text("拒絕").frame(maxWidth: .infinity) }.buttonStyle(.bordered)
                    Button { Task { await m.decide(p, approve: true) } } label: { Label("核准並登入", systemImage: "checkmark").frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent)
                }
                .controlSize(.large).buttonBorderShape(.capsule)
            }
            .padding(.vertical, 4)
        }
        .listRowBackground(Color.orange.opacity(0.15))
    }

    private func funnelSection(_ f: AdminFunnel) -> some View {
        Section("Tailscale") {
            LabeledContent("Tailscale", value: ["ok": "已連線", "missing": "未安裝", "logged_out": "尚未登入", "stopped": "已停止"][f.tailscale] ?? f.tailscale)
            LabeledContent("Funnel", value: ["on": "已開啟", "off": "未開啟", "wrong_target": "指向錯誤", "unknown": "未知"][f.funnel] ?? f.funnel)
            if f.tailscale == "logged_out" { Button("登入 Tailscale") { Task { await funnelAction("login") } } }
            if f.tailscale == "stopped" { Button("啟動 Tailscale") { Task { await funnelAction("up") } } }
            if f.tailscale == "ok", f.funnel != "on" { Button("開啟 Funnel") { Task { await funnelAction("enable") } } }
            if !f.error.isEmpty { Text(f.error).font(.footnote).foregroundStyle(.red) }
        }
    }

    private func funnelAction(_ a: String) async {
        await attempt { try await Api.send("POST", "/admin/connect/funnel/\(a)"); Toast.shared.show("已送出"); await m.loadConnect() }
    }

    private func toggle(_ title: String, _ sub: String, _ on: Bool, _ set: @escaping (inout AdminConnect, Bool) -> Void) -> some View {
        Toggle(isOn: Binding(get: { on }, set: { v in updateDraft { set(&$0, v) } })) {
            VStack(alignment: .leading) { Text(title); Text(sub).font(.footnote).foregroundStyle(.secondary) }
        }
    }

    private func probe(_ c: AdminConnect) async {
        await attempt {
            let r = try JSONDecoder().decode(Probe.self, from: try await Api.sendData("POST", "/admin/connect/probe", ["url": c.publicURL]))
            Toast.shared.show(r.ok ? "連線正常（\(r.latencyMs) ms）" : r.error)
        }
    }

    private func icon(_ platform: String) -> String {
        let p = platform.lowercased()
        if p.contains("win") { return "desktopcomputer" }
        if p.contains("mac") { return "laptopcomputer" }
        if p.contains("ipad") || p.contains("tablet") { return "ipad" }
        return "iphone"
    }
}

/** A QR code a new device scans to sign in; the device then shows up on the 連線 page for approval. */
private struct PairSheet: View {
    let m: AdminModel
    @Environment(\.dismiss) private var dismiss
    @State private var created: AdminPairCreated?
    /** Who the device signs in as: nil until the users load, "" for the signed-in admin. */
    @State private var userId: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                if let users = m.users, users.count > 1 {
                    Picker("配對給", selection: Binding(get: { userId ?? "" }, set: { userId = $0 })) {
                        ForEach(users) { u in
                            Text(u.username == Auth.shared.session?.username ? "\(u.username)（你）" : u.username).tag(u.id)
                        }
                    }
                    .pickerStyle(.menu)
                }
                Text("在新裝置的 Neko Cloud 中選擇「掃描配對」，然後掃描下方的 QR Code。").font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                if let created, let img = qr(created.uri) {
                    img.interpolation(.none).resizable().scaledToFit().frame(width: 232, height: 232)
                        .padding(16).background(.white, in: .rect(cornerRadius: 28))
                    if let p = m.pair, !p.verifyCode.isEmpty {
                        Text(p.spacedCode).font(.system(size: 26, weight: .semibold, design: .monospaced)).tracking(3)
                    }
                    if let exp = parseDate(created.expiresAt) {
                        TimelineView(.periodic(from: .now, by: 1)) { ctx in
                            let left = max(Int(exp.timeIntervalSince(ctx.date)), 0)
                            Text(left > 0 ? "\(left / 60) 分 \(left % 60) 秒後失效 · 只能使用一次" : "已失效，請關閉後重新產生")
                                .font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                } else {
                    ProgressView().frame(height: 232)
                }
                Spacer()
            }
            .padding(.top, 8).padding(.horizontal, 24)
            .navigationTitle("掃碼配對新裝置")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .task {
                if m.users == nil { await m.loadUsers() }
                userId = m.users?.first { $0.username == Auth.shared.session?.username }?.id ?? ""
            }
            // A new code for each choice: a code is bound to its user when made.
            .task(id: userId) {
                guard let uid = userId else { return }
                created = nil
                await attempt {
                    let body: [String: Any] = uid.isEmpty ? [:] : ["userId": uid]
                    let c = try JSONDecoder().decode(AdminPairCreated.self, from: try await Api.sendData("POST", "/pair/create", body))
                    created = c; m.pairId = c.id
                }
            }
        }
        .presentationDetents([.large])
    }

    private func qr(_ s: String) -> Image? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(s.utf8); f.correctionLevel = "M"
        guard let out = f.outputImage?.transformed(by: .init(scaleX: 10, y: 10)), let cg = CIContext().createCGImage(out, from: out.extent) else { return nil }
        return Image(decorative: cg, scale: 1)
    }
}

// MARK: - 使用者

private struct UsersPage: View {
    let m: AdminModel
    @State private var adding = false
    @State private var resetting: AdminUser?
    @State private var password = ""
    @State private var deleting: AdminUser?

    var body: some View {
        let me = Auth.shared.session?.username
        List {
            Section {
                ForEach(m.users ?? []) { u in
                    HStack(spacing: 12) {
                        Text(u.username.prefix(1).uppercased()).font(.system(size: 18, weight: .semibold)).foregroundStyle(.white)
                            .frame(width: 40, height: 40).background(u.isAdmin ? AnyShapeStyle(Color.accent.gradient) : AnyShapeStyle(Color.gray.gradient), in: .circle)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("\(u.username)\(Text(u.username == me ? "（你）" : "").foregroundStyle(.secondary))")
                            Text("\(u.isAdmin ? "管理員" : "一般使用者") · \(u.lastLogin.map { "最近登入 \(ago($0))" } ?? "從未登入")").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .swipeActions {
                        if u.username != me { Button("刪除", systemImage: "trash", role: .destructive) { deleting = u } }
                        Button("重設密碼", systemImage: "key") { password = ""; resetting = u }.tint(.gray)
                    }
                }
            } footer: { Text("向左滑動可重設密碼或刪除帳號。") }
        }
        .grouped()
        .overlay { if m.users == nil { ProgressView() } }
        .adminPage("使用者", subtitle: m.users.map { "\($0.count) 個帳號" })
        .toolbar { ToolbarItem(placement: .primaryAction) { Button("新增使用者", systemImage: "person.badge.plus") { adding = true } } }
        .reloadable { await m.loadUsers() }
        .sheet(isPresented: $adding) { AddUserSheet(m: m) }
        .alert("重設「\(resetting?.username ?? "")」的密碼", isPresented: Binding(get: { resetting != nil }, set: { if !$0 { resetting = nil } })) {
            SecureField("新密碼", text: $password)
            Button("重設") {
                if let u = resetting { Task { await attempt { try await Api.send("POST", "/admin/users/\(u.id)/password", ["password": password]); Toast.shared.show("已重設密碼") } } }
            }
            Button("取消", role: .cancel) {}
        } message: { Text("此使用者下次登入時需使用新密碼。") }
        .confirmationDialog("要刪除「\(deleting?.username ?? "")」嗎？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible, presenting: deleting) { u in
            Button("刪除帳號", role: .destructive) {
                Task { await attempt { try await Api.send("DELETE", "/admin/users/\(u.id)"); await m.loadUsers(); await m.loadSystem() } }
            }
            Button("取消", role: .cancel) {}
        } message: { _ in Text("這個帳號的相簿也會一起刪除，無法復原。儲存空間裡的檔案不受影響。") }
    }
}

private struct AddUserSheet: View {
    let m: AdminModel
    @Environment(\.dismiss) private var dismiss
    @State private var username = ""
    @State private var password = ""
    @State private var admin = false
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("使用者名稱", text: $username)
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                    SecureField("密碼", text: $password)
                } footer: { if let error { Text(error).foregroundStyle(.red) } }
                Section { Toggle("管理員", isOn: $admin) } footer: { Text("管理員可以使用「伺服器管理」。") }
            }
            .formStyle(.grouped)
            .navigationTitle("新增使用者")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("新增") { Task { await add() } }.disabled(busy || username.trimmingCharacters(in: .whitespaces).isEmpty || password.isEmpty)
                }
            }
            .interactiveDismissDisabled(busy)
        }
        .presentationDetents([.medium])
    }

    private func add() async {
        busy = true; error = nil
        defer { busy = false }
        do {
            try await Api.send("POST", "/admin/users", ["username": username, "password": password, "isAdmin": admin])
            await m.loadUsers(); await m.loadSystem()
            dismiss()
        } catch is CancellationError {} catch { self.error = error.localizedDescription }
    }
}

// MARK: - 工作佇列

private struct JobsPage: View {
    @Bindable var m: AdminModel

    var body: some View {
        let shown = (m.jobs ?? []).filter { m.matches($0, m.jobFilter) }
        let failed = m.count(.failed)
        List {
            // Filter and actions share one clear row, so they sit together instead of a section gap apart.
            Section {
                VStack(spacing: 12) {
                    Picker("篩選", selection: $m.jobFilter) {
                        ForEach(AdminModel.JobFilter.allCases) { Text("\($0.rawValue) \(m.count($0))").tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden()
                    if failed > 0 {
                        HStack(spacing: 10) {
                            Button { Task { await m.retryFailed() } } label: {
                                Label("重試 \(failed) 個", systemImage: "arrow.clockwise").frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            Button(role: .destructive) { Task { await m.dismissFailed() } } label: {
                                Label("全部清除", systemImage: "trash").frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered).tint(.red)
                        }
                        .controlSize(.large).buttonBorderShape(.capsule)
                    }
                }
                .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
            }
            Section {
                ForEach(shown) { j in
                    row(j).swipeActions {
                        if j.status == "failed" {
                            Button("清除", systemImage: "trash", role: .destructive) { Task { await m.dismissFailed(j.id) } }
                        }
                    }
                }
            } footer: { Text(failed > 0 ? "失敗的工作會自動重試 3 次。向左滑動可清除單一工作。" : "失敗的工作會自動重試 3 次。") }
        }
        .grouped()
        #if os(iOS)
        .listSectionSpacing(.compact)
        #endif
        .overlay { if m.jobs == nil { ProgressView() } else if shown.isEmpty { EmptyState(icon: "checkmark.circle", title: "沒有工作", message: "目前沒有符合這個篩選條件的工作。") } }
        .adminPage("工作佇列", subtitle: "掃描與縮圖在背景執行")
        .reloadable { await m.loadJobs(); await m.loadSystem() }
    }

    private func row(_ j: AdminJob) -> some View {
        let (label, color): (String, Color) = switch j.status {
        case "running": ("執行中", .orange)
        case "queued": ("排隊中", .orange)
        case "failed": ("失敗", .red)
        default: ("完成", .green)
        }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(jobName(j.kind)) \(Text("#\(j.id)").font(.subheadline.monospaced()).foregroundStyle(.secondary))")
                Spacer()
                Pill(text: label, color: color)
            }
            Text("嘗試 \(j.attempts) 次 · \(ago(j.updatedAt))").font(.footnote).foregroundStyle(.secondary)
            if !j.error.isEmpty {
                Text(j.error).font(.caption.monospaced()).foregroundStyle(.red)
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading).background(Color.red.opacity(0.12), in: .rect(cornerRadius: 10))
                    .padding(.top, 2)
            }
        }
        .padding(.vertical, 8)
    }
}

// MARK: - Entry from the account page

extension View {
    /** Opens the admin shell full screen (a sheet on the Mac). */
    @ViewBuilder func adminCover(isPresented: Binding<Bool>) -> some View {
        #if os(iOS)
        fullScreenCover(isPresented: isPresented) { AdminShell() }
        #else
        sheet(isPresented: isPresented) { AdminShell().frame(minWidth: 520, minHeight: 640) }
        #endif
    }
}

@Observable final class AdminAccess {
    var isAdmin = false
    var failed = 0
    var open = false

    func refresh() async {
        guard let me: User = try? await Api.get(ApiPaths.me), me.isAdmin == true else {
            isAdmin = false
            failed = 0
            return
        }
        isAdmin = true
        await refreshFailed()
    }

    func refreshFailed() async {
        failed = (try? await (Api.get("/admin/system") as AdminSystem).failed) ?? 0
    }
}

/** The 伺服器管理 row; only administrators get it, with the failed-job count as a badge. */
struct AdminEntry: View {
    let failed: Int
    let open: () -> Void

    var body: some View {
        Section {
            Button(action: open) {
                HStack(spacing: 12) {
                    Tile(icon: "server.rack", color: .gray)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("伺服器管理").foregroundStyle(.primary)
                        Text("儲存空間、連線與裝置、使用者").font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if failed > 0 { Text("\(failed)").font(.subheadline.weight(.semibold)).foregroundStyle(.white).padding(.horizontal, 7).frame(minWidth: 22, minHeight: 22).background(.red, in: .capsule) }
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
            }
        } footer: { Text("只有管理員看得到這一列。") }
    }
}
