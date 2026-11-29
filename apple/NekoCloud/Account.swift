import SwiftUI
import CoreImage.CIFilterBuiltins
#if os(iOS)
import UIKit
#else
import AppKit
#endif

// MARK: - Personal Account & Preferences Screen (about yourself)

struct AccountScreen: View {
    @State private var auth = Auth.shared
    @State private var backup = Backup.shared
    @State private var music = Music.shared
    @State private var admin = AdminAccess()

    @State private var me: User?
    @State private var health: HealthStatus?
    @State private var sessions: [SessionInfo] = []
    @State private var libraries: [Library] = []
    @State private var shareCount: Int?
    @State private var cacheBytes: Int64?
    @State private var songCacheBytes: Int64?
    @State private var photoIndex: PhotoIndexStatus?
    @State private var musicIndex: MusicSummary?
    @AppStorage(TrackCache.limitKey) private var songCacheGB = TrackCache.defaultGB

    @State private var loading = false
    @State private var probingLan = false
    @State private var showChangePassword = false
    @State private var showPairDevice = false
    @State private var confirmLogout = false

    @AppStorage("photos.cloudBadges") private var showCloudBadges = true

    private var activeSession: Session? { auth.session }
    private var isLAN: Bool { LanRoute.lan != nil }

    var body: some View {
        let s = activeSession
        let displayName = me?.username ?? s?.username ?? ""

        Form {
            identitySection(name: displayName, session: s)

            Section {
                NavigationLink {
                    MyDevicesScreen(sessions: $sessions)
                } label: {
                    accountRow(
                        icon: "laptopcomputer.and.iphone",
                        color: .indigo,
                        title: "我的裝置",
                        subtitle: currentDeviceSubtitle,
                        trailing: sessions.isEmpty ? nil : "\(sessions.count) 台"
                    )
                }

                Button { showPairDevice = true } label: {
                    accountRow(
                        icon: "qrcode",
                        color: .blue,
                        title: "配對我的新裝置",
                        subtitle: "產生單次 QR Code 登入這組帳號"
                    )
                }
                .foregroundStyle(.primary)

                Button { showChangePassword = true } label: {
                    accountRow(
                        icon: "key.fill",
                        color: .orange,
                        title: "變更密碼",
                        subtitle: "變更後會自動登出其他裝置"
                    )
                }
                .foregroundStyle(.primary)
            } header: {
                Text("帳號與安全")
            }

            Section {
                NavigationLink(value: Route.backup) {
                    accountRow(
                        icon: "icloud.and.arrow.up.fill",
                        color: .cyan,
                        title: "相片備份",
                        subtitle: backupDetailSubtitle,
                        trailing: backupStatus
                    )
                }

                NavigationLink(value: Route.shares) {
                    accountRow(
                        icon: "link",
                        color: .teal,
                        title: "我的分享連結",
                        subtitle: "公開分享的相片、相簿與檔案",
                        trailing: shareCount.map { "\($0)" }
                    )
                }

                NavigationLink {
                    MyLibrariesScreen(libraries: libraries)
                } label: {
                    accountRow(
                        icon: "externaldrive.fill",
                        color: .mint,
                        title: "我的儲存空間權限",
                        subtitle: librariesSubtitle,
                        trailing: libraries.isEmpty ? nil : "\(libraries.count) 個"
                    )
                }
            } header: {
                Text("資料與儲存空間")
            }

            Section {
                accountRow(
                    icon: "photo.on.rectangle",
                    color: .orange,
                    title: "相片",
                    subtitle: photoIndex?.scanning == true ? "掃描中" : nil,
                    trailing: indexCount(photoIndex?.indexed, photoIndex?.total)
                )
                accountRow(
                    icon: "music.note",
                    color: .pink,
                    title: "音樂",
                    subtitle: musicIndex?.scanning == true ? "掃描中" : nil,
                    trailing: indexCount(musicIndex?.tracks, musicIndex?.files)
                )
            } header: {
                Text("索引狀態")
            }

            Section {
                Toggle(isOn: $showCloudBadges) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("相片顯示備份狀態角標")
                        Text("在相片網格左下角標示已備份或待上傳").font(.footnote).foregroundStyle(.secondary)
                    }
                }

                Toggle(isOn: $music.gapless) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("音樂無縫播放（Gapless）")
                        Text("預先載入下一首歌曲，消除歌曲之間的停頓").font(.footnote).foregroundStyle(.secondary)
                    }
                }

                #if os(iOS)
                Toggle(isOn: $music.sampleRateMatching) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("對齊外接 DAC 取樣率")
                        Text("連接 USB DAC 時請求切換至音檔原生取樣率").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                #endif
            } header: {
                Text("個人使用偏好")
            }

            Section {
                HStack(spacing: 12) {
                    AccountTile(icon: "internaldrive", color: .secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("本機縮圖與封面快取")
                        Text(cacheBytes.map { fmtBytes($0) } ?? "正在計算…")
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("清除") {
                        ImageStore.shared.clear()
                        cacheBytes = 0
                        Toast.shared.show("已清除縮圖快取")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled((cacheBytes ?? 0) == 0)
                }
                HStack(spacing: 12) {
                    AccountTile(icon: "music.note", color: .secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("音樂快取")
                        Text(songCacheBytes.map { fmtBytes($0) } ?? "正在計算…")
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("清除") {
                        TrackCache.clear()
                        songCacheBytes = 0
                        Toast.shared.show("已清除音樂快取")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled((songCacheBytes ?? 0) == 0)
                }
                Picker("音樂快取上限", selection: $songCacheGB) {
                    ForEach(TrackCache.choices, id: \.self) { gb in
                        Text(gb == 0 ? "關閉" : "\(gb) GB").tag(gb)
                    }
                }
                .onChange(of: songCacheGB) {
                    let limit = TrackCache.limit
                    Task {
                        songCacheBytes = await Task.detached(priority: .utility) {
                            TrackCache.trim(to: limit)
                            return TrackCache.bytes()
                        }.value
                    }
                }
            } header: {
                Text("裝置快取")
            }

            if admin.isAdmin {
                AdminEntry(failed: admin.failed) { admin.open = true }
            }

            Section {
                Button("登出這個帳號", role: .destructive) { confirmLogout = true }
            } footer: {
                versionFooter
            }
        }
        .formStyle(.grouped)
        .navigationTitle("我的帳號")
        .adminCover(isPresented: $admin.open)
        .sheet(isPresented: $showChangePassword) {
            ChangePasswordSheet {
                Task { await reloadSessions() }
            }
        }
        .sheet(isPresented: $showPairDevice) {
            SelfPairSheet(username: displayName) {
                Task { await reloadSessions() }
            }
        }
        .task(id: s?.token) { await loadAll() }
        .refreshable { await loadAll() }
        .onChange(of: admin.open) {
            if !admin.open { Task { await admin.refreshFailed() } }
        }
        .confirmationDialog("要登出「\(displayName)」嗎？", isPresented: $confirmLogout, titleVisibility: .visible) {
            Button("登出", role: .destructive) {
                Task {
                    try? await Api.send("POST", ApiPaths.logout)
                    ImageStore.shared.clear()
                    TrackCache.clear()
                    Auth.shared.set(nil)
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("登出後會停止自動備份，並清除這台裝置上的快取。")
        }
    }

    // MARK: - Identity & Connection Hero Card

    @ViewBuilder
    private func identitySection(name: String, session s: Session?) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    Avatar(name: name, size: 58)
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 8) {
                            Text(name.isEmpty ? "已登入使用者" : name)
                                .font(.title3.bold())
                                .lineLimit(1)
                            if let isAdmin = me?.isAdmin {
                                RolePill(
                                    text: isAdmin ? "管理員" : "一般帳號",
                                    color: isAdmin ? Color.accent : .secondary
                                )
                            }
                        }
                        HStack(spacing: 6) {
                            Circle()
                                .fill(routeColor(session: s))
                                .frame(width: 8, height: 8)
                            Text(routeLabel(session: s))
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                }

                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .center, spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("目前連線位址")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(activeRouteAddress(session: s))
                                .font(.footnote.monospaced())
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                                .textSelection(.enabled)
                        }
                        Spacer(minLength: 8)
                        if let lan = s?.lanServer, !lan.isEmpty {
                            Button {
                                Task { await recheckLanRoute() }
                            } label: {
                                if probingLan {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Image(systemName: "arrow.triangle.2.circlepath")
                                        .font(.subheadline.weight(.medium))
                                }
                            }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.circle)
                            .controlSize(.small)
                            .accessibilityLabel("重新偵測區網連線")
                        }
                    }

                    if isLAN, let wan = s?.server, wan != LanRoute.lan {
                        Text("已儲存遠端位址：\(wan)")
                            .font(.caption.monospaced())
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    // MARK: - Helpers & Derived Text

    private func accountRow(
        icon: String,
        color: Color,
        title: String,
        subtitle: String? = nil,
        trailing: String? = nil
    ) -> some View {
        HStack(spacing: 12) {
            AccountTile(icon: icon, color: color)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).foregroundStyle(.primary)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if let trailing, !trailing.isEmpty {
                Text(trailing)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .contentShape(.rect)
    }

    /** Indexed / files on disk; the total is "—" until the NAS has counted them. */
    private func indexCount(_ indexed: Int?, _ total: Int?) -> String? {
        guard let indexed else { return nil }
        return "\(indexed.formatted()) / \(total.map { $0.formatted() } ?? "—")"
    }

    private var currentDeviceSubtitle: String {
        if let cur = sessions.first(where: { $0.current == true }) {
            let viaText = cur.via == "lan" ? "區網" : cur.via == "wan" ? "外網" : nil
            return [cur.deviceName, viaText].compactMap { $0 }.joined(separator: " · ")
        }
        return "查看或登出使用此帳號的裝置"
    }

    private var backupStatus: String {
        if backup.running { return backup.pending.map { "剩 \($0) 項" } ?? "正在備份" }
        if backup.library.isEmpty { return "未設定" }
        if let p = backup.pending { return p == 0 ? "已備份" : "剩 \(p) 項" }
        return backup.enabled ? "已開啟" : "已關閉"
    }

    private var backupDetailSubtitle: String {
        if let lib = libraries.first(where: { $0.id == backup.library }) {
            return "\(lib.name) › \(backup.folder.isEmpty ? backup.defaultFolder : backup.folder)"
        }
        return backup.enabled ? "自動備份已啟用" : "尚未設定備份儲存空間"
    }

    private var librariesSubtitle: String {
        if libraries.isEmpty { return loading ? "正在載入…" : "尚無可存取的儲存空間" }
        let names = libraries.prefix(2).map(\.name).joined(separator: "、")
        return libraries.count > 2 ? "\(names) 等" : names
    }

    private var versionFooter: some View {
        var parts = ["Neko Cloud 0.1.0"]
        if let ver = health?.version, !ver.isEmpty {
            parts.append("伺服器 \(ver)")
        }
        return Text(parts.joined(separator: " · "))
    }

    private func routeColor(session s: Session?) -> Color {
        if isLAN { return .green }
        if let srv = s?.server, srv.hasPrefix("https://") { return Color.accent }
        return .orange
    }

    private func routeLabel(session s: Session?) -> String {
        if isLAN { return "區網直連（已驗證本機金鑰）" }
        if let srv = s?.server, srv.hasPrefix("https://") { return "外網加密連線（HTTPS）" }
        if let srv = s?.server, srv.hasPrefix("http://") { return "區域網路 HTTP 連線" }
        return "未連線"
    }

    private func activeRouteAddress(session s: Session?) -> String {
        LanRoute.lan ?? s?.server ?? "—"
    }

    // MARK: - Data Loading

    private func loadAll() async {
        loading = true
        defer { loading = false }

        async let meTask: User? = try? await Api.get(ApiPaths.me)
        async let healthTask: HealthStatus? = try? await Api.health()
        async let sessionsTask: [SessionInfo]? = try? await Api.sessions()
        async let libsTask: [Library]? = try? await Api.libraries()
        async let sharesTask: [Share]? = try? await Api.shares()
        async let bytesTask: Int64 = await ImageStore.shared.diskBytes()
        async let adminTask: Void = await admin.refresh()
        async let photoIndexTask: PhotoIndexStatus? = try? await Api.get(ApiPaths.photosStatus)
        async let musicIndexTask: MusicSummary? = try? await Api.musicSummary()

        let (m, h, ses, libs, sh, bytes, _) = await (meTask, healthTask, sessionsTask, libsTask, sharesTask, bytesTask, adminTask)
        photoIndex = await photoIndexTask
        musicIndex = await musicIndexTask
        me = m
        health = h
        if let ses { sessions = ses }
        if let libs { libraries = libs }
        if let sh { shareCount = sh.count }
        cacheBytes = bytes
        songCacheBytes = await Task.detached(priority: .utility) { TrackCache.bytes() }.value
    }

    private func reloadSessions() async {
        if let ses = try? await Api.sessions() {
            sessions = ses
        }
    }

    private func recheckLanRoute() async {
        probingLan = true
        defer { probingLan = false }
        await LanRoute.refresh()
        if isLAN {
            Toast.shared.show("已切換至區網直連")
        } else {
            Toast.shared.show("無法連上區網位址，繼續使用外網連線")
        }
    }
}

// MARK: - Visual Components

private struct AccountTile: View {
    let icon: String
    let color: Color
    var size: CGFloat = 32

    var body: some View {
        Image(systemName: icon)
            .font(.system(size: size * 0.48, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(color.gradient, in: .rect(cornerRadius: size * 0.25))
    }
}

private struct RolePill: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 2.5)
            .background(color.opacity(0.14), in: .capsule)
    }
}

// MARK: - Change Own Password Sheet

private struct ChangePasswordSheet: View {
    let onSuccess: () -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var current = ""
    @State private var next = ""
    @State private var confirm = ""
    @State private var busy = false
    @State private var error: String?

    private var lengthValid: Bool { (8...72).contains(next.count) }
    private var matchesConfirm: Bool { !confirm.isEmpty && next == confirm }
    private var differsFromCurrent: Bool { next != current }
    private var canSubmit: Bool { !busy && !current.isEmpty && lengthValid && matchesConfirm && differsFromCurrent }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("目前的密碼", text: $current)
                        .textContentType(.password)
                } header: {
                    Text("身分驗證")
                }

                Section {
                    SecureField("新密碼（8 到 72 個字元）", text: $next)
                        .textContentType(.newPassword)
                    SecureField("再次輸入新密碼", text: $confirm)
                        .textContentType(.newPassword)
                } header: {
                    Text("設定新密碼")
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        if let error {
                            Text(error).foregroundStyle(.red)
                        } else if !next.isEmpty && !lengthValid {
                            Text("新密碼長度需為 8 到 72 個字元（目前為 \(next.count) 個字元）。").foregroundStyle(.orange)
                        } else if !next.isEmpty && !differsFromCurrent {
                            Text("新密碼不能與目前的密碼相同。").foregroundStyle(.orange)
                        } else if !confirm.isEmpty && !matchesConfirm {
                            Text("兩次輸入的新密碼不一致。").foregroundStyle(.orange)
                        }
                        Text("變更密碼後，其他裝置會立即登出，只有這台裝置保持登入。")
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("變更密碼")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(busy ? "正在儲存…" : "變更") {
                        Task { await submit() }
                    }
                    .disabled(!canSubmit)
                }
            }
            .interactiveDismissDisabled(busy)
        }
        .presentationDetents([.medium, .large])
    }

    private func submit() async {
        busy = true
        error = nil
        defer { busy = false }
        do {
            try await Api.changePassword(current: current, next: next)
            Toast.shared.show("已變更密碼，其他裝置已登出")
            onSuccess()
            dismiss()
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }
}

// MARK: - My Logged-in Devices Screen

private struct MyDevicesScreen: View {
    @Binding var sessions: [SessionInfo]
    @State private var loaded = false
    @State private var revoking: SessionInfo?

    var body: some View {
        List {
            if let current = sessions.first(where: { $0.current == true }) {
                Section("這台裝置") {
                    sessionRow(current, isCurrent: true)
                }
            }

            let others = sessions.filter { $0.current != true }
            if !others.isEmpty {
                Section {
                    ForEach(others) { s in
                        sessionRow(s, isCurrent: false)
                            .swipeActions {
                                Button("登出", role: .destructive) {
                                    revoking = s
                                }
                            }
                    }
                } header: {
                    Text("其他已登入裝置（\(others.count)）")
                } footer: {
                    Text("向左滑動或點選裝置即可遠端登出。閒置超過 30 天的裝置會自動過期。")
                }
            } else if loaded {
                Section {
                    Text("目前沒有其他裝置登入這組帳號。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("其他裝置")
                }
            }
        }
        #if os(iOS)
        .listStyle(.insetGrouped)
        #endif
        .overlay {
            if !loaded && sessions.isEmpty { ProgressView() }
        }
        .navigationTitle("我的裝置")
        .refreshable { await reload() }
        .task { await reload() }
        .confirmationDialog(
            "要登出「\(revoking?.deviceName ?? "這台裝置")」嗎？",
            isPresented: Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } }),
            titleVisibility: .visible,
            presenting: revoking
        ) { s in
            Button("登出裝置", role: .destructive) {
                Task { await revoke(s) }
            }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("登出後，該裝置需要重新輸入密碼或掃描 QR Code 配對才能存取。")
        }
    }

    @ViewBuilder
    private func sessionRow(_ s: SessionInfo, isCurrent: Bool) -> some View {
        let content = HStack(spacing: 12) {
            AccountTile(icon: platformIcon(s.platform), color: isCurrent ? Color.accent : .gray, size: 38)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(s.deviceName?.isEmpty == false ? s.deviceName! : "已登入裝置")
                        .font(.body.weight(.medium))
                    if isCurrent {
                        RolePill(text: "目前使用", color: .green)
                    }
                }
                Text(metaLine(s))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if let ip = s.lastIp, !ip.isEmpty {
                    Text(ip)
                        .font(.caption.monospaced())
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: 4)
            if !isCurrent {
                Image(systemName: "rectangle.portrait.and.arrow.right")
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 3)

        if isCurrent {
            content
        } else {
            Button { revoking = s } label: { content }
                .buttonStyle(.plain)
        }
    }

    private func reload() async {
        await attempt {
            sessions = try await Api.sessions()
            loaded = true
        }
    }

    private func revoke(_ s: SessionInfo) async {
        await attempt {
            try await Api.revokeSession(s.id)
            sessions.removeAll { $0.id == s.id }
            Toast.shared.show("已登出 \(s.deviceName ?? "裝置")")
        }
    }

    private func metaLine(_ s: SessionInfo) -> String {
        var parts: [String] = []
        if let via = s.via, !via.isEmpty {
            parts.append(via == "lan" ? "區網連線" : via == "wan" ? "外網連線" : via)
        }
        if let seen = relativeTime(s.lastSeenAt), !seen.isEmpty {
            parts.append("最後活動 \(seen)")
        }
        return parts.joined(separator: " · ")
    }

    private func platformIcon(_ platform: String?) -> String {
        let p = (platform ?? "").lowercased()
        if p.contains("win") { return "desktopcomputer" }
        if p.contains("mac") { return "laptopcomputer" }
        if p.contains("ipad") || p.contains("tablet") { return "ipad" }
        if p.contains("web") { return "globe" }
        return "iphone"
    }
}

// MARK: - Self-Service Device Pairing Sheet (Any User)

private struct SelfPairSheet: View {
    let username: String
    let onPaired: () -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var created: PairCreateReply?
    @State private var status: PairStatusReply?
    @State private var busyAction = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                Text("在另一台裝置的 Neko Cloud 選「掃描配對」，即可快速登入「\(username)」。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                if let p = status, p.status == "pending" {
                    approvalCard(p)
                } else if let created, let img = qrImage(created.uri) {
                    img.interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 224, height: 224)
                        .padding(16)
                        .background(.white, in: .rect(cornerRadius: 26))

                    if let exp = parseDate(created.expiresAt) {
                        TimelineView(.periodic(from: .now, by: 1)) { ctx in
                            let left = max(Int(exp.timeIntervalSince(ctx.date)), 0)
                            Text(left > 0 ? "\(left / 60) 分 \(left % 60) 秒後失效 · 只能使用一次" : "配對碼已失效，請重新產生")
                                .font(.footnote.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }

                    Button("重新產生 QR Code") {
                        Task { await generate() }
                    }
                    .font(.subheadline)
                } else if let error {
                    ContentUnavailableView {
                        Label("無法產生配對碼", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(error)
                    } actions: {
                        Button("重試") { Task { await generate() } }
                    }
                } else {
                    ProgressView().frame(height: 224)
                }

                Spacer()
            }
            .padding(.top, 12)
            .padding(.horizontal, 24)
            .navigationTitle("配對我的新裝置")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .task {
                await generate()
                await pollLoop()
            }
        }
        .presentationDetents([.large])
    }

    private func approvalCard(_ p: PairStatusReply) -> some View {
        VStack(spacing: 14) {
            AccountTile(icon: "iphone.and.arrow.forward", color: .orange, size: 46)
            VStack(spacing: 4) {
                Text("\(p.deviceName?.isEmpty == false ? p.deviceName! : "新裝置") 要求登入")
                    .font(.headline)
                if let code = p.verifyCode, !code.isEmpty {
                    let spaced = code.count == 6 ? "\(code.prefix(3)) \(code.suffix(3))" : code
                    Text("請核對裝置上的驗證碼：\(spaced)")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 10) {
                Button(role: .destructive) {
                    Task { await decide(p, approve: false) }
                } label: {
                    Text("拒絕").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .buttonBorderShape(.capsule)
                .disabled(busyAction)

                Button {
                    Task { await decide(p, approve: true) }
                } label: {
                    Label("核准登入", systemImage: "checkmark").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .buttonBorderShape(.capsule)
                .disabled(busyAction)
            }
        }
        .padding(18)
        .background(Color.orange.opacity(0.12), in: .rect(cornerRadius: 20))
    }

    private func generate() async {
        error = nil
        status = nil
        do {
            created = try JSONDecoder().decode(
                PairCreateReply.self,
                from: try await Api.sendData("POST", ApiPaths.pairCreate, [:])
            )
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func pollLoop() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(2))
            guard let id = created?.id else { continue }
            guard let st: PairStatusReply = try? await Api.get(ApiPaths.pairStatus(id)) else { continue }
            status = st
            switch st.status {
            case "approved":
                let dev = (st.deviceName ?? "").isEmpty ? "新裝置" : st.deviceName!
                Toast.shared.show("\(dev) 已登入")
                onPaired()
                dismiss()
                return
            case "rejected", "expired":
                return
            default:
                break
            }
        }
    }

    private func decide(_ p: PairStatusReply, approve: Bool) async {
        busyAction = true
        defer { busyAction = false }
        await attempt {
            let path = approve ? ApiPaths.pairApprove(p.id) : ApiPaths.pairReject(p.id)
            try await Api.send("POST", path)
            if approve {
                let dev = (p.deviceName ?? "").isEmpty ? "新裝置" : p.deviceName!
                Toast.shared.show("\(dev) 已登入")
                onPaired()
                dismiss()
            } else {
                status = nil
                await generate()
            }
        }
    }

    private func qrImage(_ s: String) -> Image? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(s.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage?.transformed(by: .init(scaleX: 10, y: 10)),
              let cg = CIContext().createCGImage(out, from: out.extent) else { return nil }
        return Image(decorative: cg, scale: 1)
    }
}

// MARK: - My Accessible Libraries & Roles Screen

private struct MyLibrariesScreen: View {
    let libraries: [Library]
    @State private var loaded: [Library]?

    private var shown: [Library] { loaded ?? libraries }

    var body: some View {
        List {
            if !shown.isEmpty {
                Section {
                    ForEach(shown) { lib in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 10) {
                                AccountTile(
                                    icon: lib.photos ? "photo.stack.fill" : "folder.fill",
                                    color: lib.photos ? .blue : .teal,
                                    size: 32
                                )
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(lib.name).font(.headline)
                                    Text(lib.photos ? "相片、影片、音樂與檔案" : "音樂與檔案")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 8)
                                RolePill(text: roleTitle(lib.role), color: roleColor(lib.role))
                            }

                            if let total = lib.total, total > 0, let free = lib.free {
                                let used = max(total - free, 0)
                                let frac = min(max(Double(used) / Double(total), 0), 1)
                                ProgressView(value: frac)
                                    .tint(frac > 0.9 ? .orange : Color.accent)
                                HStack {
                                    Text("已使用 \(fmtBytes(used))")
                                    Spacer()
                                    Text("可用 \(fmtBytes(free)) / \(fmtBytes(total))")
                                }
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                } footer: {
                    Text("這裡列出你的帳號可存取的 NAS 儲存空間與權限等級。")
                }
            }
        }
        #if os(iOS)
        .listStyle(.insetGrouped)
        #endif
        .overlay {
            if loaded == nil && libraries.isEmpty {
                ProgressView()
            } else if shown.isEmpty {
                EmptyState(icon: "externaldrive", title: "沒有可用的儲存空間", message: "請管理員在「伺服器管理」中為你的帳號開放儲存空間。")
            }
        }
        .navigationTitle("我的儲存空間")
        .task { await attempt { loaded = try await Api.libraries() } }
        .refreshable { await attempt { loaded = try await Api.libraries() } }
    }

    private func roleTitle(_ role: String?) -> String {
        switch role {
        case "owner": "擁有者"
        case "edit": "可編輯"
        case "view": "僅檢視"
        default: "已授權"
        }
    }

    private func roleColor(_ role: String?) -> Color {
        switch role {
        case "owner": Color.accent
        case "edit": .green
        case "view": .orange
        default: .secondary
        }
    }
}

private func relativeTime(_ iso: String?) -> String? {
    guard let d = iso.flatMap(parseDate) else { return nil }
    let f = RelativeDateTimeFormatter()
    f.locale = Locale(identifier: "zh_TW")
    f.unitsStyle = .short
    return f.localizedString(for: d, relativeTo: .now)
}
