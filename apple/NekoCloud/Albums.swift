import SwiftUI
import MapKit

private let green = Color(red: 0.5, green: 0.79, blue: 0.58)
private let tile: CGFloat = 135

/**
 * The Albums tab, laid out like Photos' Collections: memories, pinned collections, albums, people, trips,
 * media types and utilities, each a section that can be folded away.
 */
struct AlbumsScreen: View {
    @Binding var path: [Route]
    @State private var albums: [Album]?
    @State private var smart = Collections()
    @State private var people: [Person] = []
    @State private var libs: [Library] = []
    @State private var memories = Memories.shared
    @State private var creating = false
    @State private var name = ""
    @State private var refreshing = false

    private var moreMenu: some View {
        Menu {
            Button("新相簿", systemImage: "plus") { creating = true }
        } label: { Image(systemName: "ellipsis") }.accessibilityLabel("更多")
    }

    var body: some View {
        let list = albums ?? [] // newest change first
        let shared = list.filter { $0.shared || !$0.mine }
        let mine = list.filter { $0.mine && !$0.shared }
        let onThisDay = memories.list.indices.filter { memories.list[$0].kind != "trip" }
        let trips = memories.list.indices.filter { memories.list[$0].kind == "trip" }
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if !onThisDay.isEmpty {
                    Shelf(title: "回憶", route: .memories) {
                        ForEach(onThisDay, id: \.self) { i in
                            Button { memories.open = i } label: { MemoryTile(memory: memories.list[i]) }
                        }
                    }
                }
                Shelf(title: "釘選") {
                    NavigationLink(value: Route.favorites) { CoverTile(title: "我的最愛", cover: smart.favorites.coverId, badge: "heart.fill") }
                    NavigationLink(value: Route.places) {
                        TileFrame(title: "地點") {
                            if let spots = smart.places.spots, !spots.isEmpty { SpotMap(spots: spots).allowsHitTesting(false) } else { Color.card }
                        }
                    }
                    NavigationLink(value: Route.videos) { CoverTile(title: "影片", cover: smart.videos.coverId, badge: "play.fill") }
                }
                Shelf(title: "相簿", route: .allAlbums) {
                    ForEach(mine) { a in NavigationLink(value: Route.album(a.id)) { CoverTile(title: a.name, cover: a.coverId) } }
                    Button { creating = true } label: {
                        TileFrame(title: "新相簿") { Color.card.overlay { Image(systemName: "plus").font(.largeTitle).foregroundStyle(Color.accent) } }
                    }
                }
                if !shared.isEmpty {
                    Shelf(title: "共用相簿") {
                        ForEach(shared) { a in NavigationLink(value: Route.album(a.id)) { CoverTile(title: a.name, cover: a.coverId) } }
                    }
                }
                if !people.isEmpty {
                    Shelf(title: "人物", route: .people) {
                        ForEach(people) { p in
                            NavigationLink(value: Route.person(p)) {
                                VStack(spacing: 6) {
                                    RemoteImage(url: Api.faceURL(p.id), maxPixel: 256).frame(width: 96, height: 96).clipShape(.circle)
                                    Text(p.name).font(.subheadline).lineLimit(1)
                                }
                                .frame(width: 100)
                            }
                        }
                    }
                }
                if !trips.isEmpty {
                    Shelf(title: "旅行") {
                        ForEach(trips, id: \.self) { i in
                            let m = memories.list[i]
                            Button { memories.open = i } label: { CoverTile(title: m.title, cover: (m.assets ?? []).first?.id) }
                        }
                    }
                }
                Rows(title: "媒體類型", items: [
                    (Route.videos, "影片", "video"),
                ])
                Rows(title: "工具", items: [
                    (Route.favorites, "我的最愛", "heart"),
                    (Route.duplicates, "重複項目", "plus.square.on.square"),
                    (Route.shares, "分享連結", "link"),
                    (Route.deleted, "最近刪除", "trash"),
                ])
                if !libs.isEmpty {
                    Rows(title: "NAS 上的資料夾", items: libs.map { (Route.folder(lib: $0.id, dir: "", title: $0.name), $0.name, "folder") })
                }
            }
            .buttonStyle(.plain)
            .padding(.vertical, 8)
        }
        .navigationTitle("相簿")
        #if os(iOS)
        // As in Photos' Collections: a large title that never collapses, beside two separate glass circles.
        .toolbar(.hidden, for: .navigationBar)
        .titleBar {
            HStack(spacing: TitleRow.gap) {
                Text("相簿").font(.largeTitle.bold())
                // The system's pull-to-refresh spinner sits under this bar where it can't be seen, so show one here.
                if refreshing { ProgressView() }
                Spacer()
                Group {
                    moreMenu.barCircle()
                    AccountButton().barCircle()
                }
                .font(.title3)
            }
            .foregroundStyle(.primary)
            .tint(.primary)
            .titleRowPadding()
        }
        #else
        .toolbar {
            ToolbarItem(placement: .primaryAction) { moreMenu }
            ToolbarItem(placement: .primaryAction) { AccountButton() }
        }
        #endif
        .task { await load() }
        .reloadable {
            refreshing = true
            defer { refreshing = false }
            try? await Api.rescan(libs: LibScope.photos.libs) // new files on the NAS show up once indexed
            await load()
        }
        .alert("新相簿", isPresented: $creating) {
            TextField("相簿名稱", text: $name)
            Button("建立") {
                let n = name; name = ""
                Task { await attempt { let id = try await Api.createAlbum(n); path.append(Route.album(id)) } }
            }
            Button("取消", role: .cancel) { name = "" }
        }
    }

    private func load() async {
        await attempt { albums = try await Api.albums() }
        await attempt { smart = try await Api.collections() }
        await attempt { people = (try await Api.people().people ?? []).filter { !$0.hidden && !$0.name.isEmpty } }
        await attempt { libs = try await Api.libraries().filter(\.photos) }
        await memories.load()
        await AlbumsCache.shared.prefetch((albums ?? []).map(\.id))
    }
}

/** Album pages kept in memory, fetched ahead from the Albums tab so an album opens with its photos already there. */
final class AlbumsCache {
    static let shared = AlbumsCache()
    var pages: [String: AlbumPage] = [:]

    /** One at a time: this runs behind the tab, not ahead of what the user opens. */
    func prefetch(_ ids: [String], limit: Int = 8) async {
        for id in ids.prefix(limit) where pages[id] == nil {
            if Task.isCancelled { return }
            if let p = try? await Api.album(id) { pages[id] = p }
        }
    }

    func reset() { pages = [:] }
}

/** Which sections are folded, kept across launches. */
@MainActor private var folded: Set<String> {
    get { Set(UserDefaults.standard.stringArray(forKey: "albums.folded") ?? []) }
    set { UserDefaults.standard.set(Array(newValue), forKey: "albums.folded") }
}

/** A section heading as in Photos: the title (with › when it opens a page) and a round fold button. */
private struct SectionTitle: View {
    let title: String
    var route: Route?
    @Binding var open: Bool
    var body: some View {
        HStack {
            Group {
                if let route {
                    NavigationLink(value: route) {
                        HStack(spacing: 6) { Text(title); Image(systemName: "chevron.right").foregroundStyle(.secondary).font(.title3.bold()) }
                    }
                } else { Text(title) }
            }
            .font(.title2.bold())
            Spacer()
            Button {
                withAnimation(.snappy) { open.toggle() }
                if open { folded.remove(title) } else { folded.insert(title) }
            } label: {
                Image(systemName: "chevron.down").font(.subheadline.bold()).foregroundStyle(Color.accent)
                    .rotationEffect(.degrees(open ? 0 : -90))
                    .frame(width: 34, height: 34).background(Color.card, in: .circle)
            }
            .accessibilityLabel(open ? "收合" : "展開")
        }
        .padding(.horizontal, 16)
    }
}

/** A titled, foldable row of tiles that scrolls sideways. */
private struct Shelf<Content: View>: View {
    let title: String
    var route: Route? = nil
    @ViewBuilder var content: Content
    @State private var open = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: title, route: route, open: $open)
            if open {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 10) { content }.scrollTargetLayout()
                }
                .contentMargins(.horizontal, 16, for: .scrollContent)
                .scrollTargetBehavior(.viewAligned)
                .transition(.opacity)
            }
        }
        .onAppear { open = !folded.contains(title) }
    }
}

/** Two columns of plain rows with an icon, as in Photos' Media Types and Utilities. */
private struct Rows: View {
    let title: String
    let items: [(Route, String, String)]
    @State private var open = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: title, open: $open)
            if open {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    ForEach(items.indices, id: \.self) { i in
                        NavigationLink(value: items[i].0) {
                            Label { Text(items[i].1).lineLimit(1) } icon: { Image(systemName: items[i].2).foregroundStyle(.secondary) }
                                .font(.body)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .padding(.horizontal, 12)
                                .background(Color.card, in: .rect(cornerRadius: 12))
                                .contentShape(.rect)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .transition(.opacity)
            }
        }
        .onAppear { open = !folded.contains(title) }
    }
}

/** A square tile with its name on the picture. */
private struct TileFrame<Back: View>: View {
    let title: String
    var badge: String? = nil
    @ViewBuilder var back: Back
    var body: some View {
        back
            .frame(width: tile, height: tile)
            .overlay { LinearGradient(colors: [.clear, .black.opacity(0.45)], startPoint: .center, endPoint: .bottom) }
            .overlay(alignment: .bottomLeading) {
                Text(title).font(.headline).foregroundStyle(.white).lineLimit(2).shadow(radius: 3).padding(12)
            }
            .overlay(alignment: .topTrailing) {
                if let badge { Image(systemName: badge).font(.title3).foregroundStyle(.white).shadow(radius: 3).padding(10) }
            }
            .clipShape(.rect(cornerRadius: 18))
            .contentShape(.rect)
    }
}

private struct CoverTile: View {
    let title: String, cover: String?
    var badge: String? = nil
    var body: some View {
        TileFrame(title: title, badge: badge) {
            if let cover { RemoteImage(url: Api.thumbURL(cover)) } else { Color.card.overlay { Image(systemName: "photo.on.rectangle").font(.title).foregroundStyle(.tertiary) } }
        }
    }
}

/** A memory, large, as Photos shows them first; [big] fills the width with a play button, as on the 回憶 page. */
private struct MemoryTile: View {
    let memory: Memory
    var big = false
    var body: some View {
        let assets = memory.assets ?? []
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .frame(width: big ? nil : 270)
            .overlay { RemoteImage(url: (assets.first { !$0.isVideo } ?? assets.first).flatMap { Api.thumbURL($0.id) }, maxPixel: 1024) }
            .overlay { LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .center, endPoint: .bottom) }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(memory.title).font(big ? .title.bold() : .title2.bold()).lineLimit(2)
                    Text(memory.subtitle).font(.subheadline).opacity(0.9)
                }
                .foregroundStyle(.white).padding(big ? 24 : 16).padding(.trailing, big ? 56 : 0)
            }
            .overlay(alignment: .bottomTrailing) {
                if big {
                    Image(systemName: "play.fill").font(.title2).foregroundStyle(.white)
                        .frame(width: 50, height: 50).glass(.circle).padding(18)
                }
            }
            .clipShape(.rect(cornerRadius: 26))
            .contentShape(.rect)
    }
}

/** Every memory, one wide card each, as Photos' Memories page; tapping one plays it. */
struct MemoriesScreen: View {
    @State private var memories = Memories.shared
    var body: some View {
        ScrollView {
            LazyVStack(spacing: 20) {
                ForEach(memories.list.indices, id: \.self) { i in
                    Button { memories.open = i } label: { MemoryTile(memory: memories.list[i], big: true) }
                        .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
        }
        .overlay { if memories.list.isEmpty { EmptyState(icon: "sparkles.rectangle.stack", title: "還沒有回憶", message: "相片累積得更多之後，會自動整理出回憶。") } }
        .navigationTitle("回憶")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { await memories.load() }
    }
}

/** Every album, as a grid. */
struct AllAlbumsScreen: View {
    @State private var albums: [Album]?
    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 16) {
                ForEach(albums ?? []) { a in
                    NavigationLink(value: Route.album(a.id)) {
                        VStack(alignment: .leading, spacing: 2) {
                            Color.clear.aspectRatio(1, contentMode: .fit)
                                .overlay { if let c = a.coverId { RemoteImage(url: Api.thumbURL(c)) } else { Color.card } }
                                .clipShape(.rect(cornerRadius: 12))
                            Text(a.name).font(.subheadline).lineLimit(1).padding(.top, 4)
                            Text("\(a.count) 項").font(.caption).foregroundStyle(.secondary)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(16)
        }
        .overlay { if albums?.isEmpty == true { EmptyState(icon: "rectangle.stack", title: "沒有相簿", message: "你建立的相簿和與你共用的相簿會顯示在這裡。") } }
        .navigationTitle("相簿")
        .task { await attempt { albums = try await Api.albums() } }
    }
}

/** A dot per photographed spot, sized by how many photos were taken there. */
struct SpotMap: View {
    let spots: [[Double]]
    var interactive = false
    var body: some View {
        let maxN = spots.map { $0[2] }.max() ?? 1
        Map(initialPosition: .rect(rect(spots)), interactionModes: interactive ? .all : []) {
            ForEach(spots.indices, id: \.self) { i in
                let s = spots[i], d = 8 + 14 * sqrt(s[2] / maxN)
                Annotation("", coordinate: .init(latitude: s[0], longitude: s[1])) {
                    Circle().fill(green).stroke(.white, lineWidth: 1.5).frame(width: d, height: d)
                }
            }
        }
        .mapStyle(.standard(emphasis: .muted))
    }

    private func rect(_ s: [[Double]]) -> MKMapRect {
        let r = s.map { MKMapPoint(CLLocationCoordinate2D(latitude: $0[0], longitude: $0[1])) }
            .reduce(MKMapRect.null) { $0.union(MKMapRect(origin: $1, size: MKMapSize(width: 0, height: 0))) }
        let pad = max(r.size.width, r.size.height, 200_000) * 0.6 // one spot still shows its region
        return r.insetBy(dx: -pad, dy: -pad)
    }
}

/**
 * An album: its photos, filtered by who added them or to videos, oldest or newest first, played as a slideshow;
 * the owner renames, shares with other accounts and deletes it, a member can leave it.
 */
struct AlbumScreen: View {
    let id: String
    @Environment(\.dismiss) private var dismiss
    @State private var page: AlbumPage?
    @State private var confirm = false
    @State private var selection: Set<String>?
    @State private var removed: Set<String> = []
    @State private var filter = "all" // "all", "video", or "u:<username>"
    @State private var naming = false
    @State private var draft = ""
    @State private var members = false
    @AppStorage("albumOrder") private var order = "desc"

    init(id: String) {
        self.id = id
        _page = State(initialValue: AlbumsCache.shared.pages[id])
    }

    private var album: AlbumDetail? { page?.detail }
    private var me: String { Auth.shared.session?.username ?? "" }

    /** Everyone but me who added photos, with how many, most first. */
    private var adders: [(String, Int)] {
        var n: [String: Int] = [:]
        for who in (page?.addedBy ?? [:]).values where who != me { n[who, default: 0] += 1 }
        return n.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    private var list: [Asset] {
        let all = (album?.assets ?? []).filter { !Marks.shared.deleted.contains($0.id) && !removed.contains($0.id) }
        let by = page?.addedBy ?? [:]
        let shown = all.filter { a in
            filter == "all" || (filter == "video" ? a.isVideo : by[a.id] == String(filter.dropFirst(2)))
        }
        return order == "asc" ? Array(shown.reversed()) : shown
    }

    private var caption: String {
        guard let a = album else { return "" }
        let others = ([a.owner] + (a.members ?? [])).filter { $0 != me }
        var parts = ["\(list.count) 項"]
        if !a.mine { parts.append("\(a.owner) 與你共用") } else if !others.isEmpty { parts.append("與 \(others.joined(separator: "、")) 共用") }
        return parts.joined(separator: " · ")
    }

    private var filterMenu: some View {
        Menu {
            Picker("顯示", selection: $filter) {
                Text("全部").tag("all")
                ForEach(adders, id: \.0) { p in Text("\(p.0) 加入的（\(p.1)）").tag("u:" + p.0) }
                if (album?.assets ?? []).contains(where: \.isVideo) { Text("影片").tag("video") }
            }
            Picker("排序", selection: $order) {
                Text("依拍攝時間（新到舊）").tag("desc")
                Text("依拍攝時間（舊到新）").tag("asc")
            }
        } label: {
            Image(systemName: filter == "all" ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
        }
        .accessibilityLabel("篩選")
    }

    private var moreMenu: some View {
        Menu {
            Button("播放", systemImage: "play.rectangle") {
                Memories.shared.play(title: album?.name ?? "", subtitle: dateRange(list), list)
            }
            .disabled(list.isEmpty)
            Menu("建立分享連結", systemImage: "link") {
                Button("永久") { Task { await link(0) } }
                Button("7 天") { Task { await link(7) } }
                Button("30 天") { Task { await link(30) } }
            }
            Button(album?.mine == true ? "共用成員" : "成員", systemImage: "person.2") { members = true }
            if album?.mine == true {
                Button("重新命名", systemImage: "pencil") { draft = album?.name ?? ""; naming = true }
                Button("刪除相簿", systemImage: "trash", role: .destructive) { confirm = true }
            } else if album != nil {
                Button("離開共用相簿", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) { confirm = true }
            }
        } label: { Image(systemName: "ellipsis") }.accessibilityLabel("更多")
    }

    var body: some View {
        let shown = list
        Group {
            if album != nil && shown.isEmpty && filter == "all" {
                EmptyState(icon: "photo.on.rectangle", title: "這本相簿還沒有相片", message: "檢視相片時，點一下「加入相簿」即可加入這本相簿。")
            } else {
                PhotoGrid(list: shown, onRemove: { removed.insert($0.id) }, selection: $selection) {
                    if album != nil {
                        Text(caption).font(.footnote).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.bottom, 8)
                    }
                }
            }
        }
        .navigationTitle(album?.name ?? "")
        .task { await load() }
        .selectable($selection, albumId: album?.mine == true ? id : nil, onRemoved: { removed.formUnion($0) })
        .toolbar {
            ToolbarItem(placement: .primaryAction) { filterMenu }
            ToolbarItem(placement: .primaryAction) { moreMenu }
        }
        .alert("重新命名相簿", isPresented: $naming) {
            TextField("相簿名稱", text: $draft)
            Button("儲存") { Task { await rename() } }
            Button("取消", role: .cancel) {}
        }
        .sheet(isPresented: $members, onDismiss: { Task { await load() } }) {
            if let a = album { AlbumMembersSheet(album: a) }
        }
        .confirmationDialog(album?.mine == false ? "要離開「\(album?.name ?? "")」嗎？" : "要刪除「\(album?.name ?? "")」嗎？", isPresented: $confirm, titleVisibility: .visible) {
            Button(album?.mine == false ? "離開" : "刪除", role: .destructive) { Task { await remove() } }
            Button("取消", role: .cancel) {}
        } message: {
            Text(album?.mine == false ? "這本相簿會從你的相簿中移除。之後除非擁有者再次與你共用，否則無法查看。" : "只會刪除相簿，相片仍會留在 NAS 上。成員將無法再查看這本相簿。")
        }
    }

    private func load() async {
        await attempt {
            page = try await Api.album(id)
            AlbumsCache.shared.pages[id] = page
        }
    }

    private func rename() async {
        let n = draft.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, n != album?.name else { return }
        await attempt {
            try await Api.renameAlbum(id, n)
            await load()
            Toast.shared.show("已更新名稱")
        }
    }

    /** The owner deletes the album; a member leaving uses the same call. */
    private func remove() async {
        let mine = album?.mine != false
        await attempt {
            try await Api.deleteAlbum(id)
            AlbumsCache.shared.pages[id] = nil
            Toast.shared.show(mine ? "已刪除相簿" : "已離開相簿")
            dismiss()
        }
    }

    private func link(_ days: Int) async {
        await attempt { if let u = try await Api.createShare(albumId: id, days: days) { presentShare([u]) } }
    }
}

/** Who an album is shared with; its owner adds other accounts or removes them. */
private struct AlbumMembersSheet: View {
    let album: AlbumDetail
    @Environment(\.dismiss) private var dismiss
    @State private var members: [String]
    @State private var users: [String] = []
    @State private var adding = ""
    @State private var busy = false

    init(album: AlbumDetail) {
        self.album = album
        _members = State(initialValue: album.members ?? [])
    }

    private var candidates: [String] { users.filter { $0 != album.owner && !members.contains($0) } }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        Avatar(name: album.owner)
                        Text(album.owner)
                        Spacer()
                        Text("擁有者").foregroundStyle(.secondary)
                    }
                    ForEach(members, id: \.self) { u in
                        HStack(spacing: 12) { Avatar(name: u); Text(u) }
                            .swipeActions {
                                if album.mine { Button("移除", systemImage: "person.badge.minus", role: .destructive) { Task { await remove(u) } } }
                            }
                            .contextMenu {
                                if album.mine { Button("移除", systemImage: "person.badge.minus", role: .destructive) { Task { await remove(u) } } }
                            }
                    }
                } footer: {
                    Text(members.isEmpty ? "還沒有與任何人共用。" : "成員可以查看這本相簿，也能加入相片。")
                }
                if album.mine {
                    Section("加入成員") {
                        Picker("使用者", selection: $adding) {
                            if candidates.isEmpty { Text("沒有其他使用者").tag("") }
                            ForEach(candidates, id: \.self) { Text($0).tag($0) }
                        }
                        Button("加入") { Task { await add(adding) } }.disabled(adding.isEmpty || busy)
                    }
                    .disabled(candidates.isEmpty)
                }
            }
            .navigationTitle("共用「\(album.name)」")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .task {
                guard album.mine else { return }
                await attempt { users = try await Api.users() }
                adding = candidates.first ?? ""
            }
        }
    }

    private func add(_ u: String) async {
        busy = true; defer { busy = false }
        await attempt {
            try await Api.addMember(album.id, u)
            members = (members + [u]).sorted()
            adding = candidates.first ?? ""
            Toast.shared.show("已與 \(u) 共用")
        }
    }

    private func remove(_ u: String) async {
        await attempt {
            try await Api.removeMember(album.id, u)
            members.removeAll { $0 == u }
            if adding.isEmpty { adding = candidates.first ?? "" }
            Toast.shared.show("已移除 \(u)")
        }
    }
}

struct PeopleScreen: View {
    @State private var people: People?

    var body: some View {
        let list = people?.people?.filter { !$0.hidden } ?? []
        Group {
            if people != nil && list.isEmpty {
                EmptyState(icon: "person.2", title: "還沒有辨識出的人物", message: people?.enabled == true ? "NAS 分析相片後，人物會出現在這裡。" : "NAS 尚未開啟人物辨識。")
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 16)], spacing: 16) {
                        ForEach(list) { p in
                            NavigationLink(value: Route.person(p)) {
                                VStack(spacing: 4) {
                                    RemoteImage(url: Api.faceURL(p.id), maxPixel: 256).aspectRatio(1, contentMode: .fit).clipShape(.circle)
                                    Text(p.name.isEmpty ? "未命名" : p.name).font(.subheadline).lineLimit(1)
                                    Text("\(p.count) 項").font(.caption).foregroundStyle(.secondary)
                                }
                            }.buttonStyle(.plain)
                        }
                    }.padding(16)
                }
            }
        }
        .navigationTitle("人物")
        .task { await attempt { people = try await Api.people() } }
    }
}

/** Places: a full-screen map with a photo on each spot; nearby photos merge into one pin with a count. */
struct PlacesScreen: View {
    @State private var all: [Asset]?
    @State private var region: MKCoordinateRegion?
    @State private var width: CGFloat = 400
    @State private var picked: PlaceCluster?
    @State private var camera: MapCameraPosition = .automatic
    @State private var didFrame = false
    @AppStorage("placesSatellite") private var satellite = false
    @AppStorage("placesSource") private var source = 0 // 0 all, 1 NAS only, 2 this device only
    @AppStorage("placesList") private var showList = true
    @AppStorage("placesHeat") private var heat = false
    @State private var year = "" // "" every year
    @State private var kind = "" // "", "image" or "video"
    @State private var favOnly = false
    @State private var focus: String?
    @State private var locating = false
    @State private var showMe = false

    @Environment(\.dismiss) private var dismiss

    private var filtered: Bool { source != 0 || !year.isEmpty || !kind.isEmpty || favOnly }

    private var filterMenu: some View {
        Menu {
            Picker("顯示", selection: $source) {
                Text("全部").tag(0)
                Text("僅 NAS").tag(1)
                Text("僅離線").tag(2)
            }
            Picker("類型", selection: $kind) {
                Text("相片和影片").tag("")
                Text("只看相片").tag("image")
                Text("只看影片").tag("video")
            }
            Toggle("只看我的最愛", systemImage: "heart", isOn: $favOnly)
            Picker("年份", selection: $year) {
                Text("全部年份").tag("")
                ForEach(years, id: \.self) { Text($0).tag($0) }
            }
            .pickerStyle(.menu)
            Divider()
            Toggle("熱度圖", systemImage: "flame", isOn: $heat)
        } label: {
            Image(systemName: filtered ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
        }
        .accessibilityLabel("篩選")
    }

    private var satelliteButton: some View {
        Button { satellite.toggle() } label: { Image(systemName: satellite ? "map" : "globe.asia.australia") }
            .accessibilityLabel(satellite ? "標準地圖" : "衛星地圖")
    }

    private var listButton: some View {
        Button { withAnimation(.snappy) { showList.toggle() } } label: { Image(systemName: showList ? "list.bullet.circle.fill" : "list.bullet") }
            .accessibilityLabel(showList ? "隱藏畫面中的地點" : "顯示畫面中的地點")
    }

    private var locateButton: some View {
        Button { Task { await locate() } } label: { Image(systemName: showMe ? "location.fill" : "location") }
            .accessibilityLabel("我的位置")
            .disabled(locating)
    }

    /** Photos with a position from the chosen source, before the year, type and favourite filters. */
    private var located: [Asset] {
        let nas = source == 2 ? [] : all ?? []
        let device = source == 1 ? [] : Backup.shared.localAssets
        return (nas + device).filter { $0.lat != nil && $0.lon != nil && !Marks.shared.deleted.contains($0.id) }
    }

    private var years: [String] {
        Set(located.compactMap { a in a.takenAt.map { String($0.prefix(4)) } }).filter { $0.count == 4 }.sorted(by: >)
    }

    private var points: [Asset] {
        let favs = Marks.shared.favs
        return located.filter { a in
            (year.isEmpty || (a.takenAt ?? "").hasPrefix(year)) && (kind.isEmpty || a.kind == kind) && (!favOnly || favs.contains(a.id))
        }
    }

    var body: some View {
        let pts = points
        let clusters = cluster(pts)
        let inView = showList ? placesInView(pts) : []
        let spots = heat ? heatSpots(pts) : []
        Map(position: $camera, interactionModes: .all) {
            // Drawn first, so overlays stay under the pins.
            ForEach(spots) { s in
                MapCircle(center: s.center, radius: s.radius).foregroundStyle(heatColor.opacity(s.alpha))
            }
            if showMe { UserAnnotation() }
            ForEach(clusters) { c in
                Annotation("", coordinate: c.center, anchor: .bottom) {
                    Button {
                        picked = c
                    } label: {
                        PlacePin(cluster: c)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(c.items.count) 個項目")
                }
            }
        }
        .mapStyle(satellite
            ? .hybrid(elevation: .realistic, pointsOfInterest: .excludingAll)
            : .standard(elevation: .realistic, pointsOfInterest: .excludingAll))
        .mapControls { MapCompass(); MapScaleView() }
        .onMapCameraChange(frequency: .onEnd) { ctx in
            region = ctx.region
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .ignoresSafeArea()
        .overlay {
            if all != nil && pts.isEmpty {
                EmptyState(icon: "map", title: filtered ? "沒有符合篩選條件的相片" : "沒有含位置資訊的相片",
                           message: filtered ? "請變更篩選條件後再試一次。" : "含有 GPS 位置資訊的相片會出現在地圖上。")
                    .background(.regularMaterial, in: .rect(cornerRadius: 20)).padding(32)
            }
        }
        .overlay(alignment: .bottom) { if !inView.isEmpty { placeStrip(inView) } }
        #if os(iOS)
        // With any nav bar over it, MapKit draws a frosted strip it offers no switch for. As in Photos: no bar, only
        // floating glass buttons where the bar's would be.
        .toolbar(.hidden, for: .navigationBar)
        .overlay(alignment: .top) {
            HStack(spacing: TitleRow.gap) {
                Button { dismiss() } label: { Image(systemName: "chevron.backward") }.barCircle().accessibilityLabel("返回")
                Spacer()
                locateButton.barCircle()
                listButton.barCircle()
                filterMenu.barCircle()
                satelliteButton.barCircle()
            }
            .font(.title3)
            .foregroundStyle(.primary)
            .tint(.primary)
            .titleRowPadding()
        }
        .background(KeepSwipeBack())
        #else
        .navigationTitle("地點")
        .toolbar {
            ToolbarItem(placement: .primaryAction) { locateButton }
            ToolbarItem(placement: .primaryAction) { listButton }
            ToolbarItem(placement: .primaryAction) { filterMenu }
            ToolbarItem(placement: .primaryAction) { satelliteButton }
        }
        #endif
        .navigationDestination(item: $picked) { cluster in
            PlaceClusterScreen(cluster: cluster)
        }
        .task {
            await Marks.shared.loadFavs()
            await attempt { all = try await Api.places() }
            frame(points) // after the NAS answers or fails, so device-only photos still get a view
            // The NAS has no push, so while the map is open, ask again: newly indexed or backed-up photos appear.
            while (try? await Task.sleep(for: .seconds(30))) != nil {
                if let fresh = try? await Api.places(), fresh != all { all = fresh }
                frame(points)
            }
        }
        .task {
            // Device photos: listed when Photos opens, but Places may come first; look() itself waits 5 minutes between scans.
            while !Task.isCancelled {
                await Backup.shared.look()
                try? await Task.sleep(for: .seconds(60))
            }
        }
        .onChange(of: pts.count) { frame(points) }
        .onChange(of: source) { didFrame = false; frame(points) } // device photos can be far from the NAS ones
        .onChange(of: "\(year)|\(kind)|\(favOnly)") { didFrame = false; frame(points) } // as on the web, a filter refits the map
    }

    /** Places by name (or by a ~1 km cell when unnamed) whose centre is on screen, most photos first. */
    private func placesInView(_ pts: [Asset]) -> [PlaceCluster] {
        guard let region else { return [] }
        var groups: [String: [Asset]] = [:]
        for a in pts {
            let key = a.place ?? String(format: "%.2f,%.2f", a.lat ?? 0, a.lon ?? 0)
            groups[key, default: []].append(a)
        }
        let halfLat = region.span.latitudeDelta / 2, halfLon = region.span.longitudeDelta / 2
        let shown = groups.values.map { PlaceCluster(items: $0.sorted { ($0.takenAt ?? "") > ($1.takenAt ?? "") }) }.filter { c in
            let p = c.center
            return abs(p.latitude - region.center.latitude) <= halfLat && abs(p.longitude - region.center.longitude) <= halfLon
        }
        return Array(shown.sorted { $0.items.count > $1.items.count }.prefix(60))
    }

    /** As on the web: the first tap moves the map to a place, the second opens its photos. */
    private func placeStrip(_ places: [PlaceCluster]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 10) {
                ForEach(places) { c in
                    Button { tapPlace(c) } label: {
                        HStack(spacing: 10) {
                            Thumb(asset: c.items[0], compact: true).frame(width: 44, height: 44).clipShape(.rect(cornerRadius: 9))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(c.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                                Text("\(c.items.count) 項").font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: 160, alignment: .leading)
                        }
                        .padding(8).padding(.trailing, 6)
                        .overlay { if focus == c.id { RoundedRectangle(cornerRadius: 16).stroke(Color.accent, lineWidth: 2) } }
                        .glass(.rect(cornerRadius: 16))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(c.title)，\(c.items.count) 項")
                    .task(id: c.id) { if c.name == nil { await PlaceNames.shared.look(at: c.center) } }
                    .accessibilityHint(focus == c.id ? "查看相片" : "移到這個地點")
                }
            }
        }
        .contentMargins(.horizontal, 16, for: .scrollContent)
        .frame(height: 64)
        .padding(.bottom, 12)
        .accessibilityLabel("畫面中的地點")
    }

    private func tapPlace(_ c: PlaceCluster) {
        if focus == c.id { picked = c; return }
        focus = c.id
        let lats = c.items.compactMap(\.lat), lons = c.items.compactMap(\.lon)
        guard let a = lats.min(), let b = lats.max(), let x = lons.min(), let y = lons.max() else { return }
        let span = MKCoordinateSpan(latitudeDelta: max((b - a) * 1.6, 0.02), longitudeDelta: max((y - x) * 1.6, 0.02))
        withAnimation { camera = .region(MKCoordinateRegion(center: c.center, span: span)) }
    }

    /**
     * A heat-like layer: photos bucketed into ~28-point cells at the current zoom, one soft warm circle per busy
     * cell, more opaque where more photos were taken. Only cells near the view are drawn, at most 400.
     */
    private func heatSpots(_ pts: [Asset]) -> [HeatSpot] {
        guard let region, !pts.isEmpty else { return [] }
        let cellLon = max(region.span.longitudeDelta / Double(max(width, 1)) * 28, 1e-6)
        let cellLat = max(cellLon * cos(region.center.latitude * .pi / 180), 1e-6)
        let halfLat = region.span.latitudeDelta, halfLon = region.span.longitudeDelta // a screen's margin each way
        var cells: [String: (lat: Double, lon: Double, n: Int)] = [:]
        for a in pts {
            guard let lat = a.lat, let lon = a.lon,
                  abs(lat - region.center.latitude) <= halfLat, abs(lon - region.center.longitude) <= halfLon else { continue }
            let key = "\(Int(floor(lat / cellLat))):\(Int(floor(lon / cellLon)))"
            let c = cells[key] ?? (0, 0, 0)
            cells[key] = (c.lat + lat, c.lon + lon, c.n + 1)
        }
        let top = cells.values.sorted { $0.n > $1.n }.prefix(400)
        let maxN = Double(top.first?.n ?? 1)
        let radius = cellLat * 111_000 * 1.1 // metres; neighbouring circles overlap into a glow
        return top.map { c in
            let n = Double(c.n)
            return HeatSpot(center: CLLocationCoordinate2D(latitude: c.lat / n, longitude: c.lon / n),
                            radius: radius * (0.7 + 0.6 * sqrt(n / maxN)), alpha: 0.12 + 0.38 * sqrt(n / maxN))
        }
    }

    /** Asks for the position once (when-in-use) and centres the map on it. */
    private func locate() async {
        locating = true
        defer { locating = false }
        #if os(iOS)
        let session = CLServiceSession(authorization: .whenInUse)
        defer { session.invalidate() }
        #else
        let manager = CLLocationManager() // no CLServiceSession on the Mac; kept alive while the updates run
        manager.requestWhenInUseAuthorization()
        defer { _ = manager }
        #endif
        do {
            for try await u in CLLocationUpdate.liveUpdates() {
                if u.authorizationDenied || u.authorizationDeniedGlobally {
                    Toast.shared.show("無法取得你的位置。請在「設定」中允許 Neko Cloud 使用定位服務後再試一次。")
                    return
                }
                guard let loc = u.location else { continue }
                showMe = true
                withAnimation { camera = .region(MKCoordinateRegion(center: loc.coordinate, latitudinalMeters: 20_000, longitudinalMeters: 20_000)) }
                return
            }
        } catch {
            Toast.shared.show("無法取得你的位置。請稍後再試一次。")
        }
    }

    private func frame(_ pts: [Asset]) {
        guard !didFrame, let initial = Self.initialRegion(for: pts) else { return }
        didFrame = true
        region = initial
        camera = .region(initial)
    }

    /** Computes a single initial bounding region so Map never stays in .automatic (which snaps back on zoom). */
    private static func initialRegion(for pts: [Asset]) -> MKCoordinateRegion? {
        let lats = pts.compactMap(\.lat)
        let lons = pts.compactMap(\.lon)
        guard let minLat = lats.min(), let maxLat = lats.max(),
              let minLon = lons.min(), let maxLon = lons.max() else { return nil }
        let center = CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2, longitude: (minLon + maxLon) / 2)
        let latDelta = min(max((maxLat - minLat) * 1.35, 0.02), 140)
        let lonDelta = min(max((maxLon - minLon) * 1.35, 0.02), 280)
        return MKCoordinateRegion(center: center, span: MKCoordinateSpan(latitudeDelta: latDelta, longitudeDelta: lonDelta))
    }

    /** Merges pins closer than about 88 points at the current zoom. */
    private func cluster(_ pts: [Asset]) -> [PlaceCluster] {
        guard !pts.isEmpty else { return [] }
        guard let region else { return [] }
        let cellLon = max(region.span.longitudeDelta / Double(max(width, 1)) * 88, 1e-6)
        let cellLat = max(cellLon * cos(region.center.latitude * .pi / 180), 1e-6)
        var cells: [String: [Asset]] = [:]
        for a in pts { cells["\(Int(floor(a.lat! / cellLat))):\(Int(floor(a.lon! / cellLon)))", default: []].append(a) }
        return cells.values.map { PlaceCluster(items: $0.sorted { ($0.takenAt ?? "") > ($1.takenAt ?? "") }) }
    }
}

/** One circle of the Places heat layer. */
struct HeatSpot: Identifiable {
    let center: CLLocationCoordinate2D
    let radius: CLLocationDistance
    let alpha: Double
    var id: String { "\(center.latitude),\(center.longitude)" }
}

/** The web's warm heat colour. */
private let heatColor = Color(red: 0.93, green: 0.55, blue: 0.49)

/** Town names from the system geocoder for map spots the NAS has not named (photos still only on this device). */
@Observable final class PlaceNames {
    static let shared = PlaceNames()
    private var names: [String: String] = [:]
    private var asked: Set<String> = []

    /** About 1 km, so nearby cluster centres share one lookup. */
    private static func key(_ c: CLLocationCoordinate2D) -> String { String(format: "%.2f,%.2f", c.latitude, c.longitude) }

    func name(at c: CLLocationCoordinate2D) -> String? { names[Self.key(c)] }

    func look(at c: CLLocationCoordinate2D) async {
        let key = Self.key(c)
        guard asked.insert(key).inserted else { return }
        let location = CLLocation(latitude: c.latitude, longitude: c.longitude)
        var found: String?
        if #available(iOS 26, macOS 26, *) {
            found = (try? await MKReverseGeocodingRequest(location: location)?.mapItems.first)?.addressRepresentations?.cityName
        } else {
            let p = try? await CLGeocoder().reverseGeocodeLocation(location).first
            found = p?.locality ?? p?.subAdministrativeArea ?? p?.administrativeArea
        }
        if let found, !found.isEmpty {
            names[key] = found
        } else {
            asked.remove(key) // offline or throttled: ask again when the card shows next time
        }
    }
}

struct PlaceCluster: Identifiable, Hashable {
    let items: [Asset]
    var id: String { items[0].id }
    var center: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: items.compactMap(\.lat).reduce(0, +) / Double(items.count),
                               longitude: items.compactMap(\.lon).reduce(0, +) / Double(items.count))
    }
    var title: String { name ?? PlaceNames.shared.name(at: center) ?? "地點相片" }

    /** The most common place name, else the most common folder name; nil for photos only on this device, which have neither. */
    var name: String? {
        let places: [String] = items.compactMap(\.place).filter { !$0.isEmpty }
        let folders: [String] = items.compactMap { a in a.folder.split(separator: "/").last.map(String.init) }
        return Self.mostCommon(places) ?? Self.mostCommon(folders)
    }

    private static func mostCommon(_ xs: [String]) -> String? {
        var counts: [String: Int] = [:]
        for x in xs { counts[x, default: 0] += 1 }
        return counts.max { $0.value < $1.value }?.key
    }
}

#if os(iOS)
/** UIKit turns edge swipe-back off when the nav bar is hidden; this keeps it on while its screen is showing. */
private struct KeepSwipeBack: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Probe { Probe() }
    func updateUIViewController(_ vc: Probe, context: Context) {}

    final class Probe: UIViewController, UIGestureRecognizerDelegate {
        private weak var saved: UIGestureRecognizerDelegate?
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard let pop = navigationController?.interactivePopGestureRecognizer, pop.delegate !== self else { return }
            saved = pop.delegate
            pop.delegate = self
        }
        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            if let pop = navigationController?.interactivePopGestureRecognizer, pop.delegate === self { pop.delegate = saved }
        }
        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool { (navigationController?.viewControllers.count ?? 0) > 1 }
    }
}
#endif

/** As in Photos: the newest photo in a white frame with the count on it, pointing at the spot. */
private struct PlacePin: View {
    let cluster: PlaceCluster
    var body: some View {
        let side: CGFloat = 68
        VStack(spacing: 0) {
            Thumb(asset: cluster.items[0], compact: true) // device photos load from PhotoKit
                .frame(width: side, height: side)
                .overlay(alignment: .bottomLeading) {
                    // As in Photos: a plain white count in the bottom-left, a soft shadow keeping it readable on light photos.
                    if cluster.items.count > 1 {
                        Text(cluster.items.count.formatted())
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.5), radius: 2)
                            .padding(.leading, 6)
                            .padding(.bottom, 4)
                    }
                }
                .clipShape(.rect(cornerRadius: 11))
                .padding(3)
                .background(.white, in: .rect(cornerRadius: 14))
            Triangle().fill(.white).frame(width: 14, height: 7)
        }
        .compositingGroup()
        .shadow(color: .black.opacity(0.32), radius: 5, y: 2)
    }
}

private nonisolated struct Triangle: Shape {
    func path(in r: CGRect) -> Path {
        Path { p in p.move(to: CGPoint(x: r.minX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY)); p.addLine(to: CGPoint(x: r.midX, y: r.maxY)); p.closeSubpath() }
    }
}

/** Full-page photo grid pushed when tapping a cluster pin on the Places map. */
private struct PlaceClusterScreen: View {
    let cluster: PlaceCluster
    @State private var selection: Set<String>?

    var body: some View {
        let visible = cluster.items.filter { !Marks.shared.deleted.contains($0.id) }
        let sub = [dateRange(visible), "\(visible.count) 項"].filter { !$0.isEmpty }.joined(separator: " · ")

        PhotoGrid(list: visible, selection: $selection)
            .selectable($selection)
            .navigationTitle(cluster.title)
            .subtitle(sub)
    }
}

struct DeletedScreen: View {
    @State private var list: [Asset]?
    var body: some View {
        Group {
            if let list, list.isEmpty {
                EmptyState(icon: "trash", title: "沒有最近刪除的項目", message: "刪除的相片和影片會先移到這裡，之後可以還原。")
            } else {
                PhotoGrid(list: list ?? [], onRemove: { a in self.list?.removeAll { $0.id == a.id } }) {
                    Text("這裡的項目不會自動清除。永久刪除後將無法復原。").font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.bottom, 8)
                }
            }
        }
        .navigationTitle("最近刪除")
        .task { await attempt { list = try await Api.deleted() } }
    }
}

/** A photo library by folder: subfolders, then the photos directly in this folder. */
struct FolderScreen: View {
    let lib: String, dir: String, title: String
    @State private var folders: [Entry] = []
    @State private var feed: Feed
    @State private var selection: Set<String>?

    init(lib: String, dir: String, title: String) {
        self.lib = lib; self.dir = dir; self.title = title
        _feed = State(initialValue: Feed { try await Api.timeline(cursor: $0, lib: lib, dir: dir) })
    }

    var body: some View {
        PhotoGrid(list: feed.visible, onNearEnd: { Task { await feed.more() } }, selection: $selection) {
            if !folders.isEmpty {
                VStack(spacing: 0) {
                    ForEach(folders, id: \.path) { e in
                        NavigationLink(value: Route.folder(lib: lib, dir: e.path, title: e.name)) {
                            HStack {
                                Label(e.name, systemImage: "folder")
                                Spacer()
                                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                            }.padding(.horizontal, 16).padding(.vertical, 12).contentShape(.rect)
                        }.buttonStyle(.plain)
                        if e.path != folders.last?.path { Divider().padding(.leading, 52) }
                    }
                }
                .background(Color.card, in: .rect(cornerRadius: 14)).padding(.horizontal, 16).padding(.bottom, 12)
            }
        }
        .selectable($selection)
        .navigationTitle(title)
        .task {
            await attempt { folders = try await Api.list(lib, dir.isEmpty ? "." : dir).filter { $0.dir && !$0.name.hasPrefix(".") } }
            if feed.assets.isEmpty { await feed.more() }
        }
    }
}
