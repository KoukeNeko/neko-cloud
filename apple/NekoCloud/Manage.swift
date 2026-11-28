import SwiftUI

/**
 * A person's photos: all of them, those with the person they appear with most, or those of them alone;
 * played as a memory, made into an album, renamed, merged into someone else, or hidden.
 */
struct PersonScreen: View {
    let person: Person
    @Environment(\.dismiss) private var dismiss
    @State private var feed: Feed
    @State private var name: String
    @State private var naming = false
    @State private var draft = ""
    @State private var merging = false
    @State private var selection: Set<String>?
    @State private var friend: Person?
    @State private var chip = "all" // "all", "with", "only"
    @State private var albumNaming = false
    @State private var albumName = ""
    @State private var working = false
    @State private var created: String?

    init(person: Person) {
        self.person = person
        _name = State(initialValue: person.name)
        _feed = State(initialValue: PersonScreen.feed(person.id, "all", nil))
    }

    private static func feed(_ id: String, _ chip: String, _ friend: String?) -> Feed {
        Feed { try await PersonScreen.page(id, chip, friend, cursor: $0, limit: NekoRules.defaultTimelineLimit) }
    }

    private static func page(_ id: String, _ chip: String, _ friend: String?, cursor: String?, limit: Int) async throws -> Timeline {
        try await Api.timeline(cursor: cursor, person: id, with: chip == "with" ? friend : nil, only: chip == "only", limit: limit)
    }

    private var label: String { name.isEmpty ? "未命名" : name }
    private var friendName: String { friend.map { $0.name.isEmpty ? "未命名的人" : $0.name } ?? "" }

    private var filterMenu: some View {
        Menu {
            Picker("顯示", selection: $chip) {
                Text("全部").tag("all")
                if friend != nil { Text("與\(friendName)合照").tag("with") }
                Text("只有\(name.isEmpty ? "這個人" : name)").tag("only")
            }
        } label: {
            Image(systemName: chip == "all" ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
        }
        .accessibilityLabel("篩選")
    }

    private var moreMenu: some View {
        Menu {
            Button("播放回憶", systemImage: "play.rectangle") { Task { await play() } }
            Button("建立相簿", systemImage: "rectangle.stack.badge.plus") { albumName = name; albumNaming = true }
            Divider()
            Button("重新命名", systemImage: "pencil") { draft = name; naming = true }
            Button("合併到…", systemImage: "person.2") { merging = true }
            Button("隱藏", systemImage: "eye.slash") {
                Task { await attempt { try await Api.hidePerson(person.id, true); dismiss() } }
            }
        } label: { Image(systemName: "ellipsis") }.accessibilityLabel("更多")
    }

    var body: some View {
        FeedGrid(feed: feed, empty: EmptyState(icon: "person", title: "沒有相片", message: chip == "all" ? "" : "試試其他篩選條件。"), selection: $selection)
            .id(chip) // a new feed loads its first page when the grid appears
            .selectable($selection)
            .navigationTitle(label)
            .subtitle(chip == "with" ? "與\(friendName)合照" : chip == "only" ? "只有\(label)" : "")
            .toolbar {
                ToolbarItem(placement: .primaryAction) { filterMenu }
                ToolbarItem(placement: .primaryAction) { moreMenu }
            }
            .disabled(working)
            .task {
                guard let p = try? await Api.person(person.id) else { return }
                friend = (p.with ?? []).first { !$0.name.isEmpty } ?? p.with?.first
            }
            .onChange(of: chip) { feed = PersonScreen.feed(person.id, chip, friend?.id) }
            .alert("重新命名", isPresented: $naming) {
                TextField("名稱", text: $draft)
                Button("儲存") {
                    let n = draft.trimmingCharacters(in: .whitespaces)
                    Task { await attempt { try await Api.renamePerson(person.id, n); name = n } }
                }
                Button("取消", role: .cancel) {}
            }
            .alert("建立相簿", isPresented: $albumNaming) {
                TextField("相簿名稱", text: $albumName)
                Button("建立") { Task { await makeAlbum() } }
                Button("取消", role: .cancel) {}
            } message: { Text("目前顯示的相片會加入新相簿。") }
            .sheet(isPresented: $merging) {
                PersonPicker(excluding: person.id) { into in
                    Task { await attempt { try await Api.mergePerson(person.id, into: into.id); dismiss() } }
                }
            }
            .navigationDestination(item: $created) { AlbumScreen(id: $0) }
    }

    /** The first 60 photos of the current filter, as a story. */
    private func play() async {
        await attempt {
            let list = try await PersonScreen.page(person.id, chip, friend?.id, cursor: nil, limit: 60).assets ?? []
            Memories.shared.play(title: label, subtitle: dateRange(list), list)
        }
    }

    /** Every photo of the current filter, a page at a time, into a new album. */
    private func makeAlbum() async {
        let n = albumName.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        working = true; defer { working = false }
        await attempt {
            var ids: [String] = [], cursor: String?
            repeat {
                let t = try await PersonScreen.page(person.id, chip, friend?.id, cursor: cursor, limit: NekoRules.maxTimelineLimit)
                ids += (t.assets ?? []).map(\.id)
                cursor = (t.next ?? "").isEmpty ? nil : t.next
            } while cursor != nil && ids.count < NekoRules.maxShareAssets
            let id = try await Api.createAlbum(n)
            if !ids.isEmpty { try await Api.addToAlbum(id, ids) }
            Toast.shared.show("已建立相簿")
            created = id
        }
    }
}

/** Picks the person to merge into. */
private struct PersonPicker: View {
    let excluding: String
    let onPick: (Person) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var people: [Person] = []

    var body: some View {
        NavigationStack {
            List(people.filter { $0.id != excluding && !$0.hidden }) { p in
                Button { dismiss(); onPick(p) } label: {
                    HStack(spacing: 12) {
                        RemoteImage(url: Api.faceURL(p.id), maxPixel: 128).frame(width: 40, height: 40).clipShape(.circle)
                        VStack(alignment: .leading) {
                            Text(p.name.isEmpty ? "未命名" : p.name)
                            Text("\(p.count) 項").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }.foregroundStyle(.primary)
            }
            .navigationTitle("合併到")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
            .task { await attempt { people = try await Api.people().people ?? [] } }
        }
    }
}

/** Public links made from albums or photos: open, share again, or stop sharing. */
struct SharesScreen: View {
    @State private var shares: [Share]?
    @Environment(\.openURL) private var openURL

    var body: some View {
        List {
            ForEach(shares ?? []) { s in
                Button { if let u = Api.shareURL(s) { openURL(u) } } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.title)
                        Text(["\(s.count) 項", s.expiresAt.flatMap(shortDate).map { "\($0) 到期" } ?? "永久"].joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .foregroundStyle(.primary)
                .contextMenu {
                    Button("分享", systemImage: "square.and.arrow.up") { if let u = Api.shareURL(s) { presentShare([u]) } }
                    Button("停止分享", systemImage: "link.badge.minus", role: .destructive) { Task { await stop(s) } }
                }
                .swipeActions { Button("停止分享", role: .destructive) { Task { await stop(s) } } }
            }
        }
        .overlay { if shares?.isEmpty == true { EmptyState(icon: "link", title: "沒有分享連結", message: "選取相片，或從相簿的選單建立分享連結。") } }
        .navigationTitle("分享連結")
        .task { await attempt { shares = try await Api.shares() } }
        .refreshable { await attempt { shares = try await Api.shares() } }
    }

    private func stop(_ s: Share) async {
        await attempt { try await Api.deleteShare(s.token); shares?.removeAll { $0.token == s.token } }
    }
}

/** How alike photos must look to be grouped, as on the web. */
private let duplicateLevels = [("0.97", "嚴格", "幾乎一模一樣才算"), ("0.95", "標準", "連拍和重新儲存的檔案"), ("0.92", "寬鬆", "構圖相近也算")]

/** Groups of identical or similar photos: keep the first of each, move the rest to recently deleted, or say they are not duplicates. */
struct DuplicatesScreen: View {
    @State private var groups: [[Asset]]?
    @State private var kinds: [String: String] = [:] // first asset id → "same" or "similar"
    @State private var confirm: [[Asset]]?
    @AppStorage("dupThreshold") private var threshold = "0.95"

    private var levelMenu: some View {
        Menu {
            Picker("比對方式", selection: $threshold) {
                ForEach(duplicateLevels, id: \.0) { l in Text(l.1).tag(l.0) }
            }
        } label: { Image(systemName: "slider.horizontal.3") }
        .accessibilityLabel("比對方式")
    }

    var body: some View {
        let list = (groups ?? []).map { $0.filter { !Marks.shared.deleted.contains($0.id) } }.filter { $0.count > 1 }
        let extra = list.reduce(0) { $0 + $1.count - 1 }
        let level = duplicateLevels.first { $0.0 == threshold } ?? duplicateLevels[1]
        List {
            if !list.isEmpty {
                Section {
                    Text("以下是內容相同或相似的相片。每組會保留第一份，其餘移到「最近刪除」。目前的比對方式為「\(level.1)」：\(level.2)。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            ForEach(list, id: \.first!.id) { g in
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Array(g.enumerated()), id: \.element.id) { i, a in
                                VStack(alignment: .leading, spacing: 2) {
                                    Thumb(asset: a).frame(width: 110, height: 110).clipShape(.rect(cornerRadius: 10))
                                        .onTapGesture { openViewer(g, i) }
                                    Text(i == 0 ? "保留" : a.folder.isEmpty ? "（根目錄）" : a.folder).font(.caption).foregroundStyle(i == 0 ? Color.accent : .secondary).lineLimit(1)
                                    Text(a.name).font(.caption).lineLimit(1)
                                }.frame(width: 110)
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text("\(g.count) 份 · \(kinds[g[0].id] == "similar" ? "相似" : "檔案完全相同")")
                        Spacer()
                        Button("不是重複") { Task { await dismissGroup(g) } }.font(.footnote).textCase(nil)
                        if g.dropFirst().allSatisfy({ Marks.shared.canWrite($0) }) {
                            Button("只保留一份") { confirm = [g] }.font(.footnote).textCase(nil)
                        }
                    }
                    .buttonStyle(.borderless)
                }
            }
        }
        .overlay { if groups != nil && list.isEmpty { EmptyState(icon: "plus.square.on.square", title: "沒有重複的相片", message: "內容相同的檔案，以及同一小時內拍下、內容幾乎相同的相片會出現在這裡。") } }
        .navigationTitle("重複的相片")
        .toolbar {
            ToolbarItem(placement: .primaryAction) { levelMenu }
            if extra > 0 {
                ToolbarItem(placement: .primaryAction) {
                    Button("清理全部") { confirm = list.filter { $0.dropFirst().allSatisfy { Marks.shared.canWrite($0) } } }
                }
            }
        }
        .task(id: threshold) { await Marks.shared.loadRoles(); await load() }
        .confirmationDialog("要移除 \((confirm ?? []).reduce(0) { $0 + $1.count - 1 }) 份重複項目嗎？", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }), titleVisibility: .visible) {
            Button("移除", role: .destructive) {
                let ids = (confirm ?? []).flatMap { $0.dropFirst().map(\.id) }
                Task {
                    for id in ids {
                        do { try await Api.deletePhoto(id); Marks.shared.deleted.insert(id) } catch { Toast.shared.show(error.localizedDescription); break }
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: { Text("每組保留第一份，其餘移到「最近刪除」，之後可以還原。") }
    }

    private func load() async {
        await attempt {
            let r = try await Api.duplicates(threshold: threshold)
            let g = r.groups ?? []
            var k: [String: String] = [:]
            for (i, x) in g.enumerated() { if let first = x.first { k[first.id] = r.kinds?[safe: i] ?? "same" } }
            kinds = k
            groups = g
        }
    }

    /** Tells the NAS these are different photos, so the group no longer shows. */
    private func dismissGroup(_ g: [Asset]) async {
        await attempt {
            try await Api.dismissDuplicates(g.map(\.id))
            groups?.removeAll { $0.first?.id == g.first?.id }
            Toast.shared.show("已標示為不是重複")
        }
    }
}
