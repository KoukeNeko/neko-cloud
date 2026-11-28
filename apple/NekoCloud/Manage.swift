import SwiftUI

/** A person's photos, with rename, merge into someone else, and hide. */
struct PersonScreen: View {
    let person: Person
    @Environment(\.dismiss) private var dismiss
    @State private var feed: Feed
    @State private var name: String
    @State private var naming = false
    @State private var draft = ""
    @State private var merging = false
    @State private var selection: Set<String>?

    init(person: Person) {
        self.person = person
        _name = State(initialValue: person.name)
        _feed = State(initialValue: Feed { try await Api.timeline(cursor: $0, person: person.id) })
    }

    var body: some View {
        FeedGrid(feed: feed, empty: EmptyState(icon: "person", title: "沒有相片", message: ""), selection: $selection)
            .selectable($selection)
            .navigationTitle(name.isEmpty ? "未命名" : name)
            .toolbar {
                Menu {
                    Button("重新命名", systemImage: "pencil") { draft = name; naming = true }
                    Button("合併到…", systemImage: "person.2") { merging = true }
                    Button("隱藏", systemImage: "eye.slash") {
                        Task { await attempt { try await Api.hidePerson(person.id, true); dismiss() } }
                    }
                } label: { Image(systemName: "ellipsis") }.accessibilityLabel("更多")
            }
            .alert("重新命名", isPresented: $naming) {
                TextField("名稱", text: $draft)
                Button("儲存") {
                    let n = draft.trimmingCharacters(in: .whitespaces)
                    Task { await attempt { try await Api.renamePerson(person.id, n); name = n } }
                }
                Button("取消", role: .cancel) {}
            }
            .sheet(isPresented: $merging) {
                PersonPicker(excluding: person.id) { into in
                    Task { await attempt { try await Api.mergePerson(person.id, into: into.id); dismiss() } }
                }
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

/** Groups of identical files: keep the first of each, move the rest to recently deleted. */
struct DuplicatesScreen: View {
    @State private var groups: [[Asset]]?
    @State private var confirm: [[Asset]]?

    var body: some View {
        let list = (groups ?? []).map { $0.filter { !Marks.shared.deleted.contains($0.id) } }.filter { $0.count > 1 }
        let extra = list.reduce(0) { $0 + $1.count - 1 }
        List {
            if !list.isEmpty {
                Section { Text("以下是內容完全相同的檔案。每組會保留一份，其餘移到「最近刪除」。").font(.footnote).foregroundStyle(.secondary) }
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
                        Text("\(g.count) 份 · \(fmtBytes(g[0].size))")
                        Spacer()
                        if g.dropFirst().allSatisfy({ Marks.shared.canWrite($0) }) {
                            Button("只保留一份") { confirm = [g] }.font(.footnote).textCase(nil)
                        }
                    }
                }
            }
        }
        .overlay { if groups != nil && list.isEmpty { EmptyState(icon: "plus.square.on.square", title: "沒有重複的相片", message: "內容完全相同的檔案會出現在這裡。") } }
        .navigationTitle("重複的相片")
        .toolbar { if extra > 0 { Button("清理全部") { confirm = list.filter { $0.dropFirst().allSatisfy { Marks.shared.canWrite($0) } } } } }
        .task { await Marks.shared.loadRoles(); await attempt { groups = try await Api.duplicates() } }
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
}
