import SwiftUI
import MapKit

/** "11月3日 – 11月9日", or one day, or nil when the album has no photos. */
private func span(_ from: String?, _ to: String?) -> String? {
    guard let a = shortDate(from) else { return nil }
    let b = shortDate(to)
    return b == nil || b == a ? a : "\(a) – \(b!)"
}

private let gold = Color(red: 1, green: 0.72, blue: 0.3)
private let violet = Color(red: 0.77, green: 0.54, blue: 0.98)
private let green = Color(red: 0.5, green: 0.79, blue: 0.58)

/** A section heading in the style of the Photos app: bold, with an optional count. */
private struct Heading: View {
    let text: String
    var body: some View {
        Text(text).font(.title3.bold()).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.top, 24).padding(.bottom, 8)
    }
}

struct AlbumsScreen: View {
    @Binding var path: NavigationPath
    @State private var albums: [Album]?
    @State private var smart = Collections()
    @State private var libs: [Library] = []
    @State private var creating = false
    @State private var name = ""

    var body: some View {
        let list = albums ?? [] // newest change first
        let covers = Array(list.filter { $0.coverId != nil }.prefix(3))
        let mine = list.filter { $0.mine && !$0.shared }
        let shared = list.filter { $0.shared || !$0.mine }
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if !covers.isEmpty { CoverPager(covers: covers).padding(.top, 4) }
                SmartTiles(c: smart)
                Heading(text: "我的相簿")
                ScrollView(.horizontal, showsIndicators: false) {
                    // shortcut: shelves are plain rows, so every cover loads at once; switch to a lazy row past a few hundred albums.
                    let shelf: [Album?] = [nil] + mine
                    LazyHGrid(rows: Array(repeating: GridItem(.fixed(shelfTile + 48), spacing: 12), count: shelf.count >= 4 ? 2 : 1), spacing: 12) {
                        ForEach(shelf.indices, id: \.self) { i in
                            if let a = shelf[i] { NavigationLink(value: Route.album(a.id)) { AlbumTile(a: a) }.buttonStyle(.plain) }
                            else { Button { creating = true } label: { NewAlbumTile() }.buttonStyle(.plain) }
                        }
                    }.padding(.horizontal, 16)
                }
                if !shared.isEmpty {
                    Heading(text: "共享相簿")
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) { ForEach(shared) { a in NavigationLink(value: Route.album(a.id)) { AlbumTile(a: a) }.buttonStyle(.plain) } }.padding(.horizontal, 16)
                    }
                }
                if !libs.isEmpty {
                    Heading(text: "NAS 上的資料夾")
                    VStack(spacing: 0) {
                        ForEach(libs) { l in
                            NavigationLink(value: Route.folder(lib: l.id, dir: "", title: l.name)) {
                                HStack {
                                    Label(l.name, systemImage: "folder")
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                                }.padding(.horizontal, 16).padding(.vertical, 13).contentShape(.rect)
                            }.buttonStyle(.plain)
                            if l.id != libs.last?.id { Divider().padding(.leading, 52) }
                        }
                    }
                    .background(Color.card, in: .rect(cornerRadius: 14)).padding(.horizontal, 16)
                }
            }
            .padding(.bottom, 24)
        }
        .navigationTitle("相簿")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { creating = true } label: { Image(systemName: "plus") }.accessibilityLabel("新相簿")
                AccountButton()
            }
        }
        .task { await load() }
        .refreshable { await load() }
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
        await attempt { libs = try await Api.libraries().filter(\.photos) }
    }
}

/** The most recently changed albums as big cards; swipe for the next. */
private struct CoverPager: View {
    let covers: [Album]

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 10) {
                ForEach(covers) { a in
                    NavigationLink(value: Route.album(a.id)) {
                        ZStack(alignment: .bottomLeading) {
                            RemoteImage(url: a.coverId.flatMap(Api.thumbURL))
                            LinearGradient(colors: [.clear, .black.opacity(0.65)], startPoint: .center, endPoint: .bottom)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("最近更新的相簿").font(.caption.bold()).foregroundStyle(.white.opacity(0.8))
                                Text(a.name).font(.title.bold()).lineLimit(2)
                                Text((["\(a.count) 張"] + [span(a.from, a.to)].compactMap { $0 }).joined(separator: " · ")).font(.footnote).foregroundStyle(.white.opacity(0.8))
                            }
                            .foregroundStyle(.white).padding(18)
                        }
                        .clipShape(.rect(cornerRadius: 22))
                        .containerRelativeFrame(.horizontal)
                    }.buttonStyle(.plain)
                }
            }.scrollTargetLayout()
        }
        .contentMargins(.horizontal, 16, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned).scrollIndicators(.hidden)
        .frame(height: 340)
    }
}

/** Favourites, videos, people and places as photo tiles, then the tools. */
private struct SmartTiles: View {
    let c: Collections

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                NavigationLink(value: Route.favorites) { PhotoTile(title: "我的最愛", sub: "\(c.favorites.count) 張", cover: c.favorites.coverId, icon: "heart.fill", tint: .pink) }
                VStack(spacing: 10) {
                    NavigationLink(value: Route.videos) { PhotoTile(title: "影片", sub: "\(c.videos.count) 部", cover: c.videos.coverId, icon: "play.fill", tint: violet) }
                    NavigationLink(value: Route.people) {
                        ZStack(alignment: .bottomLeading) {
                            Color.card
                            HStack(spacing: -10) {
                                ForEach(c.people.faces ?? [], id: \.self) { id in
                                    RemoteImage(url: Api.faceURL(id), maxPixel: 128).frame(width: 32, height: 32).clipShape(.circle)
                                }
                            }.padding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                            TileText(title: "人物", sub: c.people.count > 0 ? "\(c.people.count) 位" : "還沒有認出的人", onPhoto: false)
                        }.clipShape(.rect(cornerRadius: 22))
                    }
                }
            }
            .frame(height: 220)
            let names = c.places.names ?? []
            let more = c.places.count - names.count
            let where_ = names.joined(separator: "、") + (more > 0 ? " 和另外 \(more) 個地點" : "")
            let hasMap = c.places.spots?.isEmpty == false
            NavigationLink(value: Route.places) {
                ZStack(alignment: .leading) {
                    if let spots = c.places.spots, hasMap {
                        SpotMap(spots: spots).allowsHitTesting(false)
                        LinearGradient(colors: [.black.opacity(0.55), .clear], startPoint: .leading, endPoint: .trailing)
                    } else { Color.card }
                    HStack(spacing: 12) {
                        Badge(icon: "mappin", tint: green)
                        TileText(title: "地點", sub: where_.isEmpty ? "還沒有帶位置的相片" : where_, onPhoto: hasMap, pad: false)
                    }.padding(.leading, 12)
                }
                .frame(height: 120).clipShape(.rect(cornerRadius: 22))
            }
            HStack(spacing: 10) {
                ToolChip(route: .shares, label: "分享連結", icon: "link")
                ToolChip(route: .duplicates, label: "重複項目", icon: "plus.square.on.square")
                ToolChip(route: .deleted, label: "最近刪除", icon: "trash")
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16).padding(.top, 12)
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

private struct ToolChip: View {
    let route: Route, label: String, icon: String
    var body: some View {
        NavigationLink(value: route) {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: icon).foregroundStyle(Color.accent)
                Text(label).font(.subheadline).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(12).background(Color.card, in: .rect(cornerRadius: 14))
        }
    }
}

private struct Badge: View {
    let icon: String, tint: Color
    var body: some View {
        Image(systemName: icon).font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
            .frame(width: 36, height: 36).background(tint.gradient, in: .circle)
    }
}

private struct TileText: View {
    let title: String, sub: String
    var onPhoto = true
    var pad = true
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.headline).foregroundStyle(onPhoto ? .white : .primary)
            Text(sub).font(.caption).foregroundStyle(onPhoto ? .white.opacity(0.85) : .secondary).lineLimit(1)
        }
        .padding(pad ? EdgeInsets(top: 0, leading: 14, bottom: 12, trailing: 14) : EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 14))
    }
}

/** A tile with a photo behind (dimmed so the label reads), a badge, and its name. */
private struct PhotoTile: View {
    let title: String, sub: String, cover: String?, icon: String, tint: Color
    var body: some View {
        ZStack(alignment: .topLeading) {
            if let cover {
                RemoteImage(url: Api.thumbURL(cover))
                LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .center, endPoint: .bottom)
            } else { Color.card }
            Badge(icon: icon, tint: tint).padding(12)
            TileText(title: title, sub: sub, onPhoto: cover != nil).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        }
        .clipShape(.rect(cornerRadius: 22)).contentShape(.rect)
    }
}

private let shelfTile: CGFloat = 160

/** An album on a shelf: its cover, with the people in it when shared, then its name. */
private struct AlbumTile: View {
    let a: Album
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ZStack(alignment: .bottomLeading) {
                if let c = a.coverId { RemoteImage(url: Api.thumbURL(c)) }
                else { Color.card.overlay { Image(systemName: "photo.on.rectangle").font(.title).foregroundStyle(.tertiary) } }
                if a.shared || !a.mine {
                    HStack(spacing: -12) { ForEach(Array(([a.owner] + (a.members ?? [])).prefix(3)), id: \.self) { Avatar(name: $0, size: 22) } }.padding(6)
                }
            }
            .frame(width: shelfTile, height: shelfTile).clipShape(.rect(cornerRadius: 12))
            Text(a.name).font(.subheadline).lineLimit(1).padding(.top, 6)
            Text(a.shared || !a.mine ? "\(a.mine ? "你" : a.owner) 共享 · \(a.count) 項" : "\(a.count) 項").font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(width: shelfTile, alignment: .leading).contentShape(.rect)
    }
}

private struct NewAlbumTile: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Color.card.overlay { Image(systemName: "plus").font(.largeTitle).foregroundStyle(Color.accent) }
                .frame(width: shelfTile, height: shelfTile).clipShape(.rect(cornerRadius: 12))
            Text("新相簿").font(.subheadline).padding(.top, 6)
            Text("建立並加入相片").font(.caption).foregroundStyle(.secondary)
        }
        .frame(width: shelfTile, alignment: .leading).contentShape(.rect)
    }
}

/** An album: its photos, with delete for the owner. */
struct AlbumScreen: View {
    let id: String
    @Environment(\.dismiss) private var dismiss
    @State private var album: AlbumDetail?
    @State private var confirm = false
    @State private var selection: Set<String>?
    @State private var removed: Set<String> = []

    var body: some View {
        let list = (album?.assets ?? []).filter { !Marks.shared.deleted.contains($0.id) && !removed.contains($0.id) }
        Group {
            if album != nil && list.isEmpty {
                EmptyState(icon: "photo.on.rectangle", title: "這本相簿是空的", message: "在相片的檢視畫面按「加入相簿」。")
            } else {
                PhotoGrid(list: list, onRemove: { removed.insert($0.id) }, selection: $selection) {
                    if let a = album {
                        Text("\(list.count) 項" + (a.mine ? "" : " · \(a.owner) 共享給你")).font(.footnote).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.bottom, 8)
                    }
                }
            }
        }
        .navigationTitle(album?.name ?? "")
        .task { await attempt { album = try await Api.album(id) } }
        .selectable($selection, albumId: album?.mine == true ? id : nil, onRemoved: { removed.formUnion($0) })
        .toolbar {
            Menu {
                Menu("建立分享連結", systemImage: "link") {
                    Button("永久") { Task { await link(0) } }
                    Button("7 天") { Task { await link(7) } }
                    Button("30 天") { Task { await link(30) } }
                }
                if album?.mine == true { Button("刪除相簿", systemImage: "trash", role: .destructive) { confirm = true } }
            } label: { Image(systemName: "ellipsis") }.accessibilityLabel("更多")
        }
        .confirmationDialog("刪除「\(album?.name ?? "")」？", isPresented: $confirm, titleVisibility: .visible) {
            Button("刪除", role: .destructive) { Task { await attempt { try await Api.deleteAlbum(id); dismiss() } } }
            Button("取消", role: .cancel) {}
        } message: { Text("只刪除相簿，相片本身會留在 NAS 上。成員也會看不到這本相簿。") }
    }

    private func link(_ days: Int) async {
        await attempt { if let u = try await Api.createShare(albumId: id, days: days) { presentShare([u]) } }
    }
}

struct PeopleScreen: View {
    @State private var people: People?

    var body: some View {
        let list = people?.people?.filter { !$0.hidden } ?? []
        Group {
            if people != nil && list.isEmpty {
                EmptyState(icon: "person.2", title: "還沒有認出的人", message: people?.enabled == true ? "NAS 分析相片後，人物會出現在這裡。" : "NAS 沒有開啟人物辨識。")
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 16)], spacing: 16) {
                        ForEach(list) { p in
                            NavigationLink(value: Route.person(p)) {
                                VStack(spacing: 4) {
                                    RemoteImage(url: Api.faceURL(p.id), maxPixel: 256).aspectRatio(1, contentMode: .fit).clipShape(.circle)
                                    Text(p.name.isEmpty ? "未命名" : p.name).font(.subheadline).lineLimit(1)
                                    Text("\(p.count) 張").font(.caption).foregroundStyle(.secondary)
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

/** Places: every photographed spot on a map, then the place names. */
struct PlacesScreen: View {
    @State private var smart: Collections?
    @State private var assets: [Asset] = []

    var body: some View {
        let names = Dictionary(grouping: assets.compactMap(\.place), by: { $0 }).sorted { $0.value.count > $1.value.count }
        List {
            if let spots = smart?.places.spots, !spots.isEmpty {
                SpotMap(spots: spots, interactive: true).frame(height: 300).listRowInsets(EdgeInsets())
            }
            if !names.isEmpty {
                Section("地點") {
                    ForEach(names, id: \.key) { e in
                        NavigationLink(value: Route.place(e.key)) { LabeledContent { Text("\(e.value.count) 張") } label: { Label(e.key, systemImage: "mappin.and.ellipse") } }
                    }
                }
            }
        }
        .overlay { if smart != nil && smart?.places.spots?.isEmpty != false { EmptyState(icon: "map", title: "還沒有帶位置的相片", message: "有 GPS 資訊的相片會出現在這裡。") } }
        .navigationTitle("地點")
        .task {
            await attempt { smart = try await Api.collections() }
            await attempt { assets = try await Api.places() }
        }
    }
}

struct DeletedScreen: View {
    @State private var list: [Asset]?
    var body: some View {
        Group {
            if let list, list.isEmpty {
                EmptyState(icon: "trash", title: "沒有最近刪除的項目", message: "刪除的相片會先放在這裡，可以還原。")
            } else {
                PhotoGrid(list: list ?? [], onRemove: { a in self.list?.removeAll { $0.id == a.id } }) {
                    Text("項目不會自動清除。永久刪除後就無法復原。").font(.footnote).foregroundStyle(.secondary)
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
