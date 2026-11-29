import SwiftUI
import QuickLook
import PhotosUI
import UniformTypeIdentifiers

// MARK: - Folder Browser (Apple iOS Files Folder Screen)

struct DriveScreen: View {
    @State var lib: String
    let dir: String
    @Binding var path: [Route]

    @AppStorage("files.viewMode") private var viewModeRaw = FilesViewMode.list.rawValue
    @AppStorage("files.sort") private var sortRaw = FilesSort.name.rawValue
    @AppStorage("files.ascending") private var ascending = true
    @AppStorage("files.grouping") private var groupingRaw = FilesGrouping.none.rawValue
    @AppStorage("files.foldersFirst") private var foldersFirst = true

    @State private var cache = FilesCache.shared
    @State private var entries: [Entry]?
    @State private var childListings: [String: [Entry]] = [:]
    @State private var error: String?
    @State private var preview: URL?
    @State private var searchQuery = ""
    @State private var searchScope = 0 // 0 = this folder, 1 = whole library
    @State private var libraryHits: [Entry]?
    @State private var searching = false

    @State private var expandedDirs: Set<String> = []
    @State private var downloadingPaths: Set<String> = []

    @State private var selecting = false
    @State private var selected: Set<String> = []
    @State private var busyAction = false

    @State private var importing = false
    @State private var importFolders = false
    @State private var filter = FileFilter()
    @State private var pickingPhotos = false
    @State private var pickedPhotos: [PhotosPickerItem] = []
    @State private var uploading: String?

    @State private var naming = false
    @State private var newName = ""
    @State private var renaming: Entry?
    @State private var deletingEntries: [Entry]?
    @State private var movingEntries: [Entry]?
    @State private var infoEntry: Entry?
    @State private var sharingEntry: Entry?
    @State private var sharingLibrary = false

    init(lib: String, dir: String, path: Binding<[Route]>) {
        self._lib = State(initialValue: lib)
        self.dir = dir
        self._path = path
        self._entries = State(initialValue: FilesCache.shared.entries(lib: lib, dir: dir))
    }

    private var libs: [Library] { cache.libs }
    private var viewMode: FilesViewMode { FilesViewMode(rawValue: viewModeRaw) ?? .list }
    private var sort: FilesSort { FilesSort(rawValue: sortRaw) ?? .name }
    private var grouping: FilesGrouping { FilesGrouping(rawValue: groupingRaw) ?? .none }
    private var currentLib: Library? { libs.first { $0.id == lib } }
    private var libName: String { currentLib?.name ?? "" }
    private var role: String? { currentLib?.role }
    private var canWrite: Bool { role != "view" }
    private var here: String { dir.isEmpty ? "." : dir }
    private var titleText: String {
        if selecting {
            return selected.isEmpty ? "選取項目" : "已選取 \(selected.count) 個項目"
        }
        return dir.isEmpty ? libName : String(dir.split(separator: "/").last ?? "")
    }

    private var visibleEntries: [Entry] {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty && searchScope == 1, let hits = libraryHits {
            return sortEntries(hits.filter(filter.keeps), by: sort, ascending: ascending, foldersFirst: foldersFirst)
        }
        var base = (entries ?? []).filter { !$0.name.hasPrefix(".neko") && filter.keeps($0) }
        if !trimmed.isEmpty {
            let q = trimmed.lowercased()
            base = base.filter { $0.name.lowercased().contains(q) }
        }
        return sortEntries(base, by: sort, ascending: ascending, foldersFirst: foldersFirst)
    }

    var body: some View {
        let items = visibleEntries
        let groups = groupEntries(items, by: grouping)

        contentArea(items: items, groups: groups)
            .overlay { emptyOverlay(items: items) }
            .navigationTitle(titleText)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchQuery, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "搜尋")
            #else
            .searchable(text: $searchQuery, prompt: "搜尋")
            #endif
            .toolbarTitleMenu { folderTitleMenu }
            .searchScopes($searchScope) {
                Text("此資料夾").tag(0)
                Text(libName.isEmpty ? "整個儲存空間" : libName).tag(1)
            }
            .toolbar { driveToolbar(items: items) }
            #if os(iOS)
            .toolbar(selecting ? .hidden : .automatic, for: .tabBar)
            .navigationBarBackButtonHidden(selecting)
            #endif
            .onChange(of: lib) {
                entries = cache.entries(lib: lib, dir: dir)
                childListings = [:]
                expandedDirs = []
            }
            .task(id: lib) { await load() }
            .task(id: "\(searchQuery)#\(searchScope)") { await runLibrarySearch() }
            .reloadable { await load() }
            .quickLookPreview($preview)
            #if os(macOS)
            .dropDestination(for: URL.self) { urls, _ in
                guard canWrite else { return false }
                Task { await uploadPicked(urls) }
                return true
            }
            #endif
            // One importer for files and folders: a second .fileImporter on the same view never presents.
            .fileImporter(isPresented: $importing, allowedContentTypes: importFolders ? [.folder] : [.item], allowsMultipleSelection: true) { r in
                if case .success(let urls) = r { Task { await uploadPicked(urls) } }
            }
            .photosPicker(isPresented: $pickingPhotos, selection: $pickedPhotos, matching: .any(of: [.images, .videos]))
            .onChange(of: pickedPhotos) {
                guard !pickedPhotos.isEmpty else { return }
                let chosen = pickedPhotos
                pickedPhotos = []
                Task { await uploadPhotos(chosen) }
            }
            .sheet(isPresented: $sharingLibrary) {
                LibraryMembersSheet(lib: lib, name: libName)
            }
            .sheet(item: $infoEntry) { e in
                FileInfoSheet(lib: lib, libName: libName, entry: e, canWrite: canWrite) {
                    Task { await load() }
                }
            }
            .sheet(item: $sharingEntry) { e in
                ItemShareSheet(lib: lib, path: e.path, name: e.name, dir: e.dir, canWrite: canWrite)
            }
            .sheet(isPresented: Binding(get: { movingEntries != nil }, set: { if !$0 { movingEntries = nil } })) {
                if let list = movingEntries {
                    FileMoveSheet(lib: lib, libName: libName, items: list, currentDir: dir) {
                        movingEntries = nil
                        exitSelect()
                        Task { await load() }
                    }
                }
            }
            .alert("新增資料夾", isPresented: $naming) {
                TextField("未命名資料夾", text: $newName)
                Button("建立") {
                    let n = newName.trimmingCharacters(in: .whitespaces)
                    guard !n.isEmpty else { return }
                    Task { await attempt { try await Api.mkdir(lib, join(n)); await load() } }
                }
                Button("取消", role: .cancel) {}
            }
            .alert("重新命名", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("名稱", text: $newName)
                Button("儲存") {
                    guard let e = renaming else { return }
                    let n = newName.trimmingCharacters(in: .whitespaces)
                    guard !n.isEmpty, n != e.name else { return }
                    let dest = parentPath(of: e.path).isEmpty ? n : parentPath(of: e.path) + "/" + n
                    Task { await attempt { try await Api.move(lib, from: e.path, to: dest); await load() } }
                }
                Button("取消", role: .cancel) {}
            }
            .confirmationDialog(deleteTitle, isPresented: Binding(get: { deletingEntries != nil }, set: { if !$0 { deletingEntries = nil } }), titleVisibility: .visible) {
                Button("刪除", role: .destructive) {
                    let targets = deletingEntries ?? []
                    deletingEntries = nil
                    Task { await deleteItems(targets) }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("刪除的項目會移到「最近刪除」，並在 30 天後永久刪除。")
            }
    }

    private var deleteTitle: String {
        guard let list = deletingEntries else { return "" }
        if list.count == 1, let first = list.first { return "要刪除「\(first.name)」嗎？" }
        return "要刪除 \(list.count) 個項目嗎？"
    }

    // MARK: - Content (Grid vs List)

    private struct FlatRow: Identifiable {
        let entry: Entry
        let depth: Int
        var id: String { "\(depth):\(entry.path)" }
    }

    private func flattenRows(_ list: [Entry], depth: Int = 0) -> [FlatRow] {
        var out: [FlatRow] = []
        for e in list {
            out.append(FlatRow(entry: e, depth: depth))
            if e.dir && expandedDirs.contains(e.path) && depth < 4 {
                let raw = childListings[e.path] ?? cache.entries(lib: lib, dir: e.path) ?? []
                let kids = sortEntries(
                    raw.filter { !$0.name.hasPrefix(".neko") },
                    by: sort, ascending: ascending, foldersFirst: foldersFirst
                )
                out.append(contentsOf: flattenRows(kids, depth: depth + 1))
            }
        }
        return out
    }

    @ViewBuilder private func contentArea(items: [Entry], groups: [EntryGroup]) -> some View {
        if viewMode == .grid {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if showChips { chips }
                    if let uploading {
                        uploadBanner(uploading)
                            .padding(.horizontal, 16)
                            .padding(.top, 8)
                    }
                    ForEach(groups) { group in
                        if !group.title.isEmpty {
                            Text(group.title)
                                .font(.headline)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 16)
                                .padding(.top, 16)
                                .padding(.bottom, 4)
                        }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 100, maximum: 130), spacing: 12)], spacing: 14) {
                            ForEach(group.entries, id: \.path) { e in
                                gridCell(e)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.top, 10)
                    }
                    if !items.isEmpty {
                        itemCountFooter(count: items.count)
                            .padding(.top, 20)
                            .padding(.bottom, 28)
                    }
                }
            }
        } else {
            List {
                if showChips {
                    chips
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
                if let uploading {
                    Section { uploadBanner(uploading) }
                }
                ForEach(groups) { group in
                    let rows = flattenRows(group.entries)
                    if group.title.isEmpty {
                        ForEach(rows) { r in listRow(r.entry, depth: r.depth) }
                    } else {
                        Section(group.title) {
                            ForEach(rows) { r in listRow(r.entry, depth: r.depth) }
                        }
                    }
                }
                if !items.isEmpty {
                    Section {
                        itemCountFooter(count: items.count)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                }
            }
            .listStyle(.plain)
        }
    }

    private var showChips: Bool { filter.on || !(entries ?? []).isEmpty }

    private var chips: some View {
        let source = searchScope == 1 && !searchQuery.isEmpty ? (libraryHits ?? []) : (entries ?? [])
        return FileFilterChips(filter: $filter, owners: Set(source.compactMap(\.owner)).sorted())
    }

    private func uploadBanner(_ text: String) -> some View {
        HStack(spacing: 10) {
            ProgressView()
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.card, in: .rect(cornerRadius: 12))
    }

    private func itemCountFooter(count: Int) -> some View {
        VStack(spacing: 4) {
            Text("\(count) 個項目")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
            Text(dir.isEmpty && (currentLib?.free ?? 0) > 0 ? "可用空間 \(fmtBytes(currentLib?.free ?? 0))" : "與 NAS 同步")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
    }

    @ViewBuilder private func gridCell(_ e: Entry) -> some View {
        let isSel = selected.contains(e.path)
        let sub = fileGridSubtitle(e, sort: sort)
        let cell = FileGridCell(entry: e, lib: lib, subtitle: sub, selecting: selecting, selected: isSel)

        Group {
            if selecting {
                Button { toggleSelect(e) } label: { cell }
                    .buttonStyle(.plain)
            } else if e.dir {
                NavigationLink(value: Route.drive(lib: lib, dir: e.path)) { cell }
                    .buttonStyle(.plain)
            } else {
                Button { open(e) } label: { cell }
                    .buttonStyle(.plain)
            }
        }
        .contextMenu { itemContextMenu(e) } preview: { itemContextPreview(e) }
    }

    @ViewBuilder private func listRow(_ e: Entry, depth: Int = 0) -> some View {
        let isSel = selected.contains(e.path)
        let sub = searchScope == 1 && !searchQuery.isEmpty
            ? breadcrumbLabel(libName: libName, path: e.path) + (e.dir ? "" : " - \(fmtBytes(e.size))")
            : fileSubtitle(e)
        let isExpanded: Bool? = e.dir ? expandedDirs.contains(e.path) : nil
        let isDownloading = downloadingPaths.contains(e.path)
        let row = FileListRow(
            entry: e,
            lib: lib,
            subtitle: sub,
            selecting: selecting,
            selected: isSel,
            showChevron: false,
            reserveExpandGutter: true,
            expanded: isExpanded,
            onToggleExpand: e.dir ? { toggleExpand(e) } : nil,
            downloading: isDownloading,
            onCloudTap: { Task { await cloudAction(e) } }
        )

        let sepLead: CGFloat = CGFloat(depth) * 24 + (selecting ? 92 : 88)
        Group {
            if selecting {
                Button { toggleSelect(e) } label: { row }
                    .buttonStyle(.plain)
            } else if e.dir {
                Button { path.append(Route.drive(lib: lib, dir: e.path)) } label: { row }
                    .buttonStyle(.plain)
            } else {
                Button { open(e) } label: { row }
                    .buttonStyle(.plain)
            }
        }
        .padding(.leading, CGFloat(depth) * 24)
        .alignmentGuide(.listRowSeparatorLeading) { _ in sepLead }
        .listRowBackground(isSel ? Optional(Color.accent.opacity(0.12)) : nil)
        .contextMenu { itemContextMenu(e) } preview: { itemContextPreview(e) }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if canWrite && !selecting {
                Button("刪除", systemImage: "trash", role: .destructive) { deletingEntries = [e] }
            }
            if !selecting {
                Button("更多", systemImage: "ellipsis") { infoEntry = e }
                    .tint(.gray)
            }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            if !selecting {
                let on = e.starred == true
                Button(on ? "從喜好項目移除" : "加入喜好項目", systemImage: on ? "star.slash" : "star.fill") {
                    Task { await toggleStar(e) }
                }
                .tint(.orange)
            }
        }
    }

    @ViewBuilder private func itemContextMenu(_ e: Entry) -> some View {
        Button("取得資訊", systemImage: "info.circle") { infoEntry = e }
        if canWrite {
            Button("重新命名", systemImage: "pencil") { newName = e.name; renaming = e }
            Button("複製一份", systemImage: "plus.square.on.square") { Task { await duplicate([e]) } }
            Button("搬移", systemImage: "folder") { movingEntries = [e] }
        }
        let isStarred = e.starred == true
        Button(isStarred ? "從喜好項目移除" : "加入喜好項目", systemImage: isStarred ? "star.slash" : "star") {
            Task { await toggleStar(e) }
        }
        Divider()
        if !e.dir {
            Button("分享", systemImage: "square.and.arrow.up") { Task { await shareFile(e) } }
        } else {
            Button("下載 ZIP", systemImage: "doc.zipper") { Task { await downloadZip([e]) } }
        }
        Button("分享連結與權限", systemImage: "person.crop.circle.badge.plus") { sharingEntry = e }
        if canWrite {
            Divider()
            Button("刪除", systemImage: "trash", role: .destructive) { deletingEntries = [e] }
        }
    }

    @ViewBuilder private func itemContextPreview(_ e: Entry) -> some View {
        VStack(spacing: 12) {
            FileItemGraphic(entry: e, lib: lib, size: 140)
            VStack(spacing: 4) {
                Text(e.name)
                    .font(.headline)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                Text(fileKindLabel(e) + (e.dir ? "" : " · \(fmtBytes(e.size))"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(24)
        .frame(minWidth: 240)
    }

    // MARK: - Title Menu (iOS 26 Files "資料夾名稱 ⌄" Popover)

    @ViewBuilder private var folderTitleMenu: some View {
        if !libName.isEmpty {
            Section {
                Label(libName, systemImage: currentLib?.photos == true ? "photo.on.rectangle" : "icloud")
            }
        }
        Section {
            if !dir.isEmpty {
                Button("下載 ZIP", systemImage: "icloud.and.arrow.down") {
                    let current = Entry(name: titleText, path: dir, dir: true, lib: lib)
                    Task { await downloadZip([current]) }
                }
            }
            if canWrite {
                Button("新增資料夾", systemImage: "folder.badge.plus") { newName = ""; naming = true }
                Button("上傳檔案", systemImage: "arrow.up.doc") { importFolders = false; importing = true }
                Button("上傳資料夾", systemImage: "square.and.arrow.up.on.square") { importFolders = true; importing = true }
            }
        }
        if !dir.isEmpty {
            let current = Entry(name: titleText, path: dir, dir: true, lib: lib)
            Section {
                if canWrite {
                    Button("重新命名", systemImage: "pencil") { newName = titleText; renaming = current }
                    Button("複製一份", systemImage: "doc.on.doc") { Task { await duplicate([current]) } }
                    Button("搬移", systemImage: "folder") { movingEntries = [current] }
                }
                Button("取得資訊", systemImage: "info.circle") { infoEntry = current }
            }
        }
        #if os(iOS)
        if role == "owner" {
            Section {
                Button("管理共用成員", systemImage: "person.2") { sharingLibrary = true }
            }
        }
        #endif
    }

    // MARK: - Toolbar (Apple iOS Files ••• Menu + Multi-Select Bottom Bar)

    @ToolbarContentBuilder private func driveToolbar(items: [Entry]) -> some ToolbarContent {
        if selecting {
            ToolbarItem(placement: .cancellationAction) {
                let allSelected = !items.isEmpty && selected.count == items.count
                Button(allSelected ? "取消全選" : "全選") {
                    if allSelected { selected.removeAll() }
                    else { selected = Set(items.map(\.path)) }
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("完成") { exitSelect() }.bold()
            }
            selectBottomBar(items: items)
        } else {
            ToolbarItem(placement: .primaryAction) {
                moreMenu(items: items)
            }
        }
    }

    private func moreMenu(items: [Entry]) -> some View {
        Menu {
            if !items.isEmpty {
                Button("選取", systemImage: "checkmark.circle") {
                    withAnimation(.easeInOut(duration: 0.2)) { selecting = true }
                }
            }
            if canWrite {
                Button("新增資料夾", systemImage: "folder.badge.plus") { newName = ""; naming = true }
                Button("上傳檔案", systemImage: "arrow.up.doc") { importFolders = false; importing = true }
                Button("上傳資料夾", systemImage: "square.and.arrow.up.on.square") { importFolders = true; importing = true }
                Button("選擇相片或影片", systemImage: "photo.on.rectangle") { pickingPhotos = true }
            }
            Divider()
            Picker("顯示方式", selection: $viewModeRaw) {
                ForEach(FilesViewMode.allCases, id: \.rawValue) { m in
                    Label(m.label, systemImage: m.icon).tag(m.rawValue)
                }
            }
            Divider()
            sortMenuSection
            Menu {
                Picker("使用群組", selection: $groupingRaw) {
                    ForEach(FilesGrouping.allCases, id: \.rawValue) { g in
                        Text(g.label).tag(g.rawValue)
                    }
                }
                Toggle("資料夾置頂", isOn: $foldersFirst)
            } label: {
                Label("群組：\(grouping.label)", systemImage: "rectangle.3.group")
            }
            #if os(iOS)
            if role == "owner" {
                Divider()
                Button("管理共用成員", systemImage: "person.2") { sharingLibrary = true }
            }
            #endif
            if dir.isEmpty && libs.count > 1 {
                Divider()
                Menu("切換儲存空間", systemImage: "externaldrive") {
                    Picker("儲存空間", selection: $lib) {
                        ForEach(libs) { Text($0.name).tag($0.id) }
                    }
                }
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel("檢視選項與更多")
    }

    @ViewBuilder private var sortMenuSection: some View {
        ForEach(FilesSort.allCases, id: \.rawValue) { s in
            Button {
                if sort == s { ascending.toggle() }
                else {
                    sortRaw = s.rawValue
                    ascending = (s == .name || s == .kind)
                }
            } label: {
                if sort == s {
                    Label(s.label, systemImage: "checkmark")
                    Text(ascending ? "升冪" : "降冪")
                } else {
                    Text(s.label)
                }
            }
        }
    }

    @ToolbarContentBuilder private func selectBottomBar(items: [Entry]) -> some ToolbarContent {
        let chosen = items.filter { selected.contains($0.path) }
        #if os(iOS)
        let placement = ToolbarItemPlacement.bottomBar
        #else
        let placement = ToolbarItemPlacement.automatic
        #endif
        ToolbarItemGroup(placement: placement) {
            Button {
                Task { await shareSelected(chosen) }
            } label: {
                Image(systemName: "square.and.arrow.up")
            }
            .accessibilityLabel("分享")
            .disabled(chosen.isEmpty || busyAction)

            Spacer()

            if canWrite {
                Button {
                    Task { await duplicate(chosen); exitSelect() }
                } label: {
                    Image(systemName: "plus.square.on.square")
                }
                .accessibilityLabel("複製一份")
                .disabled(chosen.isEmpty || busyAction)

                Spacer()

                Button {
                    movingEntries = chosen
                } label: {
                    Image(systemName: "folder")
                }
                .accessibilityLabel("搬移")
                .disabled(chosen.isEmpty || busyAction)

                Spacer()

                Button(role: .destructive) {
                    deletingEntries = chosen
                } label: {
                    Image(systemName: "trash")
                }
                .accessibilityLabel("刪除")
                .disabled(chosen.isEmpty || busyAction)

                Spacer()
            }

            Menu {
                Button("加入喜好項目", systemImage: "star") {
                    Task { await starSelected(chosen, on: true) }
                }
                Button("下載 ZIP", systemImage: "doc.zipper") {
                    Task { await downloadZip(chosen) }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .accessibilityLabel("更多")
            .disabled(chosen.isEmpty || busyAction)
        }
    }

    @ViewBuilder private func emptyOverlay(items: [Entry]) -> some View {
        if let error, entries == nil {
            EmptyState(icon: "exclamationmark.triangle", title: "無法開啟這個資料夾", message: error)
        } else if entries == nil {
            ProgressView()
        } else if !searchQuery.trimmingCharacters(in: .whitespaces).isEmpty && items.isEmpty && !searching {
            ContentUnavailableView.search(text: searchQuery)
        } else if items.isEmpty && filter.on {
            EmptyState(icon: "line.3.horizontal.decrease.circle", title: "沒有符合篩選條件的項目", message: "請變更篩選條件，或清除篩選。")
        } else if items.isEmpty && uploading == nil {
            EmptyState(icon: "folder", title: "沒有項目", message: canWrite ? "點一下右上角「•••」新增資料夾或上傳檔案。" : "")
        }
    }

    // MARK: - Actions

    private func toggleExpand(_ e: Entry) {
        withAnimation(.easeInOut(duration: 0.2)) {
            if expandedDirs.contains(e.path) {
                expandedDirs.remove(e.path)
            } else {
                expandedDirs.insert(e.path)
            }
        }
        if expandedDirs.contains(e.path) {
            if let cached = cache.entries(lib: lib, dir: e.path) {
                childListings[e.path] = cached
            }
            Task {
                if let fresh = try? await cache.fetchList(lib: lib, dir: e.path) {
                    childListings[e.path] = fresh
                }
            }
        }
    }

    private func cloudAction(_ e: Entry) async {
        downloadingPaths.insert(e.path)
        defer { downloadingPaths.remove(e.path) }
        if e.dir {
            await downloadZip([e])
        } else {
            await shareFile(e)
        }
    }

    private func toggleSelect(_ e: Entry) {
        if selected.contains(e.path) { selected.remove(e.path) } else { selected.insert(e.path) }
    }

    private func exitSelect() {
        withAnimation(.easeInOut(duration: 0.2)) {
            selecting = false
            selected.removeAll()
        }
    }

    private func join(_ name: String) -> String { dir.isEmpty ? name : dir + "/" + name }

    private func load() async {
        if cache.libs.isEmpty, let l = try? await Api.libraries() { cache.libs = l }
        do {
            let fresh = try await cache.fetchList(lib: lib, dir: dir)
            entries = fresh
            error = nil
            // Refresh any currently expanded inline folders.
            for p in expandedDirs {
                if let kids = try? await cache.fetchList(lib: lib, dir: p) {
                    childListings[p] = kids
                }
            }
            // Quietly prefetch top subfolders after the folder finishes settling; cache.listings is @ObservationIgnored so it causes zero re-renders.
            let subDirs = fresh.filter { $0.dir && !$0.name.hasPrefix(".neko") }.map(\.path)
            if !subDirs.isEmpty {
                Task {
                    try? await Task.sleep(for: .milliseconds(350))
                    guard !Task.isCancelled else { return }
                    await cache.prefetchFolders(lib: lib, paths: subDirs, limit: 8)
                }
            }
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func runLibrarySearch() async {
        let q = searchQuery.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty, searchScope == 1 else { libraryHits = nil; searching = false; return }
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        searching = true
        defer { searching = false }
        if let reply = try? await Api.searchFiles(q, lib: lib), !Task.isCancelled {
            libraryHits = reply.entries ?? []
        }
    }

    private func open(_ e: Entry) {
        Task {
            await attempt {
                if let u = Api.downloadURL(lib, e.path) {
                    preview = try await Api.download(u, name: e.name)
                    await Api.fileOpened(lib, e.path)
                }
            }
        }
    }

    private func shareFile(_ e: Entry) async {
        busyAction = true; defer { busyAction = false }
        await attempt {
            if let u = Api.downloadURL(lib, e.path) {
                presentShare([try await Api.download(u, name: e.name)])
            }
        }
    }

    private func shareSelected(_ chosen: [Entry]) async {
        guard !chosen.isEmpty else { return }
        if chosen.contains(where: \.dir) {
            await downloadZip(chosen)
            return
        }
        busyAction = true; defer { busyAction = false }
        await attempt {
            var urls: [URL] = []
            for e in chosen {
                if let u = Api.downloadURL(lib, e.path) {
                    urls.append(try await Api.download(u, name: e.name))
                }
            }
            if !urls.isEmpty { presentShare(urls) }
        }
    }

    private func downloadZip(_ chosen: [Entry]) async {
        guard !chosen.isEmpty, let u = Api.zipURL(lib, paths: chosen.map(\.path)) else { return }
        busyAction = true; defer { busyAction = false }
        let name = chosen.count == 1 ? "\(chosen[0].name).zip" : "Neko Cloud 下載.zip"
        await attempt {
            presentShare([try await Api.download(u, name: name)])
        }
    }

    private func toggleStar(_ e: Entry) async {
        let next = !(e.starred == true)
        await attempt {
            try await Api.setFileStarred(lib, e.path, next)
            Toast.shared.show(next ? "已加入喜好項目" : "已從喜好項目移除")
            await load()
        }
    }

    private func starSelected(_ chosen: [Entry], on: Bool) async {
        busyAction = true; defer { busyAction = false }
        await attempt {
            for e in chosen { try await Api.setFileStarred(lib, e.path, on) }
            Toast.shared.show("已將 \(chosen.count) 個項目加入喜好項目")
            exitSelect()
            await load()
        }
    }

    private func duplicate(_ chosen: [Entry]) async {
        busyAction = true; defer { busyAction = false }
        await attempt {
            for e in chosen { _ = try await Api.copyFile(lib, e.path) }
            Toast.shared.show(chosen.count == 1 ? "已複製一份" : "已複製 \(chosen.count) 個項目")
            await load()
        }
    }

    private func deleteItems(_ targets: [Entry]) async {
        busyAction = true; defer { busyAction = false }
        var done = 0
        for e in targets {
            do {
                try await Api.deleteFile(lib, e.path)
                done += 1
            } catch {
                Toast.shared.show(error.localizedDescription)
                break
            }
        }
        if done > 0 {
            Toast.shared.show(done == 1 ? "已移到「最近刪除」" : "已將 \(done) 個項目移到「最近刪除」")
            exitSelect()
            await load()
        }
    }

    /** Picked files go here by name; a picked folder goes with its whole subfolder tree. */
    private func uploadPicked(_ urls: [URL]) async {
        let scoped = urls.filter { $0.startAccessingSecurityScopedResource() }
        defer { scoped.forEach { $0.stopAccessingSecurityScopedResource() } }
        var files: [(url: URL, rel: String)] = []
        for u in urls {
            if (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                files += folderFiles(u)
            } else {
                files.append((url: u, rel: u.lastPathComponent))
            }
        }
        await uploadFiles(files)
    }

    /** Every file under [root], with its path from the folder's own name down ("旅行/第一天/a.jpg"). */
    private func folderFiles(_ root: URL) -> [(url: URL, rel: String)] {
        let rootPath = root.resolvingSymlinksInPath().path
        let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])
        var out: [(url: URL, rel: String)] = []
        while let f = walk?.nextObject() as? URL {
            guard (try? f.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            let p = f.resolvingSymlinksInPath().path
            guard p.hasPrefix(rootPath + "/") else { continue }
            out.append((url: f, rel: root.lastPathComponent + String(p.dropFirst(rootPath.count))))
        }
        return out
    }

    private func uploadFiles(_ files: [(url: URL, rel: String)]) async {
        var uploaded = 0
        var hasAudio = false
        let audioExts: Set<String> = ["mp3", "flac", "m4a", "aac", "alac", "ogg", "oga", "opus", "wav", "aif", "aiff", "dsf"]
        for (i, f) in files.enumerated() {
            let u = f.url
            uploading = "正在上傳 \(u.lastPathComponent)（\(i + 1) / \(files.count)）"
            do {
                _ = try await Api.upload(lib, join(f.rel), file: u, rename: true)
                uploaded += 1
                if audioExts.contains(u.pathExtension.lowercased()) { hasAudio = true }
            } catch {
                Toast.shared.show(error.localizedDescription)
                break
            }
        }
        uploading = nil
        await load()
        if uploaded > 0 {
            refreshAfterUpload(includeAudio: hasAudio)
        }
    }

    private func uploadPhotos(_ items: [PhotosPickerItem]) async {
        var uploaded = 0
        for (i, item) in items.enumerated() {
            uploading = "正在上傳相片（\(i + 1) / \(items.count)）"
            do {
                if let data = try await item.loadTransferable(type: Data.self) {
                    let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
                    let stamp = Int(Date().timeIntervalSince1970)
                    let name = "IMG_\(stamp)_\(i + 1).\(ext)"
                    _ = try await Api.uploadData(lib, join(name), data: data, rename: true)
                    uploaded += 1
                }
            } catch {
                Toast.shared.show(error.localizedDescription)
                break
            }
        }
        uploading = nil
        await load()
        if uploaded > 0 {
            refreshAfterUpload(includeAudio: false)
        }
    }

    /** After manual upload into a storage space, sync Recents, Photos timeline (now + after server indexing) and Music cache. */
    private func refreshAfterUpload(includeAudio: Bool) {
        FilesCache.shared.recent = nil
        FilesCache.shared.recentItems = nil
        if includeAudio {
            MusicCache.shared.summary = nil
        }
        Task {
            await Home.shared.feed.refresh()
            try? await Task.sleep(for: .seconds(2))
            await Home.shared.feed.refresh()
        }
    }
}

extension Entry: Identifiable {
    nonisolated var id: String { "\(lib ?? ""):\(path)" }
}

// MARK: - Recents Screen (Apple iOS Files "最近項目")

struct RecentFilesScreen: View {
    @Binding var path: [Route]
    @AppStorage("files.viewMode") private var viewModeRaw = FilesViewMode.list.rawValue
    @State private var cache = FilesCache.shared
    @State private var query = ""
    @State private var preview: URL?
    @State private var infoTarget: (lib: String, libName: String, entry: Entry, canWrite: Bool)?
    /** The web's 最近 chips: all, opened (by me), uploaded (by me), others (changed by someone else). */
    @State private var kind = "all"
    @State private var items: [RecentItem]? = FilesCache.shared.recentItems

    private static let kinds = [("all", "全部"), ("opened", "我開啟的"), ("uploaded", "我上傳的"), ("others", "其他人修改的")]

    private var libs: [Library] { cache.libs }
    private var viewMode: FilesViewMode { FilesViewMode(rawValue: viewModeRaw) ?? .list }
    private var libMap: [String: Library] { Dictionary(uniqueKeysWithValues: libs.map { ($0.id, $0) }) }

    private var filtered: [RecentItem] {
        let base = collapseUploads(items ?? []) { libMap[$0]?.name ?? "" }
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty ? base : base.filter { $0.name.lowercased().contains(q) }
    }

    /** Grouped by when the latest action happened, newest first, as the server orders them. */
    private func groups(_ list: [RecentItem]) -> [(title: String, items: [RecentItem])] {
        var order: [String] = []
        var buckets: [String: [RecentItem]] = [:]
        for r in list {
            let k = fileDateGroup(parseDate(r.at))
            if buckets[k] == nil { order.append(k) }
            buckets[k, default: []].append(r)
        }
        return order.map { ($0, buckets[$0] ?? []) }
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Self.kinds, id: \.0) { k in
                    Button { kind = k.0 } label: { filterChip(k.1, on: kind == k.0) }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
        }
        .buttonStyle(.plain)
    }

    var body: some View {
        let list = filtered
        let grouped = groups(list)
        Group {
            if viewMode == .grid {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        chips
                        ForEach(grouped, id: \.title) { g in
                            Text(g.title)
                                .font(.title3.bold())
                                .padding(.horizontal, 16)
                                .padding(.top, 16)
                                .padding(.bottom, 6)
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100, maximum: 130), spacing: 12)], spacing: 14) {
                                ForEach(g.items) { r in
                                    Button { open(r) } label: {
                                        FileGridCell(entry: r.entry, lib: r.lib ?? "", subtitle: whyLine(r))
                                    }
                                    .buttonStyle(.plain)
                                    .contextMenu { recentContextMenu(r) }
                                }
                            }
                            .padding(.horizontal, 14)
                        }
                    }
                    .padding(.bottom, 24)
                }
            } else {
                List {
                    chips
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    ForEach(grouped, id: \.title) { g in
                        Section(g.title) {
                            ForEach(g.items) { r in
                                let libName = libMap[r.lib ?? ""]?.name ?? ""
                                Button { open(r) } label: {
                                    FileListRow(entry: r.entry, lib: r.lib ?? "", subtitle: "\(whyLine(r))  ·  \(breadcrumbLabel(libName: libName, path: r.path))")
                                }
                                .foregroundStyle(.primary)
                                .contextMenu { recentContextMenu(r) }
                            }
                        }
                    }
                }
                .listStyle(.plain)
            }
        }
        .overlay {
            if items == nil {
                ProgressView()
            } else if list.isEmpty {
                if !query.isEmpty { ContentUnavailableView.search(text: query) }
                else { EmptyState(icon: "clock", title: "沒有最近項目", message: "你開啟或上傳的檔案，以及其他人修改的檔案，會依時間顯示在這裡。") }
            }
        }
        .navigationTitle("最近項目")
        #if os(iOS)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "搜尋")
        #else
        .searchable(text: $query, prompt: "搜尋")
        #endif
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Picker("顯示方式", selection: $viewModeRaw) {
                        ForEach(FilesViewMode.allCases, id: \.rawValue) { m in
                            Label(m.label, systemImage: m.icon).tag(m.rawValue)
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                }
            }
        }
        .task(id: kind) { await load() }
        .reloadable { await load() }
        .quickLookPreview($preview)
        .sheet(isPresented: Binding(get: { infoTarget != nil }, set: { if !$0 { infoTarget = nil } })) {
            if let t = infoTarget {
                FileInfoSheet(lib: t.lib, libName: t.libName, entry: t.entry, canWrite: t.canWrite) {
                    Task { await load() }
                }
            }
        }
    }

    @ViewBuilder private func recentContextMenu(_ r: RecentItem) -> some View {
        let libId = r.lib ?? ""
        let e = r.entry
        Button("取得資訊", systemImage: "info.circle") {
            infoTarget = (libId, libMap[libId]?.name ?? "", e, libMap[libId]?.role != "view")
        }
        Button("在所在資料夾中顯示", systemImage: "folder") {
            path.append(Route.drive(lib: libId, dir: parentPath(of: e.path)))
        }
        let on = e.starred == true
        Button(on ? "從喜好項目移除" : "加入喜好項目", systemImage: on ? "star.slash" : "star") {
            Task {
                await attempt {
                    try await Api.setFileStarred(libId, e.path, !on)
                    await load()
                }
            }
        }
        if !e.dir {
            Button("分享", systemImage: "square.and.arrow.up") {
                Task {
                    await attempt {
                        if let u = Api.downloadURL(libId, e.path) {
                            presentShare([try await Api.download(u, name: e.name)])
                        }
                    }
                }
            }
        }
    }

    private func load() async {
        await attempt {
            async let l = Api.libraries()
            async let r = Api.recentActivity(kind: kind)
            cache.libs = try await l
            let fresh = try await r
            items = fresh
            if kind == "all" { cache.recentItems = fresh }
        }
    }

    private func open(_ r: RecentItem) {
        let libId = r.lib ?? ""
        if r.dir {
            path.append(Route.drive(lib: libId, dir: r.path))
            return
        }
        Task {
            await attempt {
                if let u = Api.downloadURL(libId, r.path) {
                    preview = try await Api.download(u, name: r.name)
                    await Api.fileOpened(libId, r.path)
                }
            }
        }
    }
}

// MARK: - Shared With Me Screen (Apple iOS Files "共享")

struct SharedFilesScreen: View {
    @AppStorage("files.viewMode") private var viewModeRaw = FilesViewMode.list.rawValue
    @State private var cache = FilesCache.shared
    @State private var preview: URL?

    private var items: [SharedFileItem]? { cache.shared }
    private var viewMode: FilesViewMode { FilesViewMode(rawValue: viewModeRaw) ?? .list }

    var body: some View {
        let list = items ?? []
        Group {
            if viewMode == .grid {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 100, maximum: 130), spacing: 12)], spacing: 14) {
                        ForEach(list) { s in sharedItemLink(s, grid: true) }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 12)
                }
            } else {
                List {
                    ForEach(list) { s in sharedItemLink(s, grid: false) }
                }
                .listStyle(.plain)
            }
        }
        .overlay {
            if items == nil {
                ProgressView()
            } else if list.isEmpty {
                EmptyState(icon: "folder.badge.person.crop", title: "沒有共用的項目", message: "其他人與你共用的檔案、資料夾或相簿會顯示在這裡。")
            }
        }
        .navigationTitle("共用")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Picker("顯示方式", selection: $viewModeRaw) {
                        ForEach(FilesViewMode.allCases, id: \.rawValue) { m in
                            Label(m.label, systemImage: m.icon).tag(m.rawValue)
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                }
            }
        }
        .task { await load() }
        .reloadable { await load() }
        .quickLookPreview($preview)
    }

    @ViewBuilder private func sharedItemLink(_ s: SharedFileItem, grid: Bool) -> some View {
        let fakeEntry = Entry(
            name: s.name,
            path: s.path ?? "",
            dir: s.dir || s.kind == "library" || s.kind == "album",
            size: s.size,
            mtime: s.mtime ?? s.at,
            lib: s.lib,
            asset: s.asset,
            items: s.items,
            shared: true
        )
        let sub = s.by.isEmpty ? (s.libName ?? "") : "由 \(s.by) 共用"

        if s.kind == "album", let albumId = s.album {
            if grid {
                NavigationLink(value: Route.album(albumId)) {
                    sharedContent(fakeEntry, libId: "", sub: sub, grid: true)
                }
                .buttonStyle(.plain)
            } else {
                NavigationLink(value: Route.album(albumId)) {
                    sharedContent(fakeEntry, libId: "", sub: sub, grid: false)
                }
            }
        } else if (s.kind == "library" || s.dir), let libId = s.lib {
            if grid {
                NavigationLink(value: Route.drive(lib: libId, dir: s.path ?? "")) {
                    sharedContent(fakeEntry, libId: libId, sub: sub, grid: true)
                }
                .buttonStyle(.plain)
            } else {
                NavigationLink(value: Route.drive(lib: libId, dir: s.path ?? "")) {
                    sharedContent(fakeEntry, libId: libId, sub: sub, grid: false)
                }
            }
        } else if let libId = s.lib, let p = s.path {
            Button {
                Task {
                    await attempt {
                        if let u = Api.downloadURL(libId, p) {
                            preview = try await Api.download(u, name: s.name)
                            await Api.fileOpened(libId, p)
                        }
                    }
                }
            } label: {
                sharedContent(fakeEntry, libId: libId, sub: sub, grid: grid)
            }
            .foregroundStyle(.primary)
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder private func sharedContent(_ e: Entry, libId: String, sub: String, grid: Bool) -> some View {
        if grid {
            FileGridCell(entry: e, lib: libId, subtitle: sub)
        } else {
            FileListRow(entry: e, lib: libId, subtitle: sub, showChevron: false)
        }
    }

    private func load() async {
        await attempt { cache.shared = try await Api.sharedWithMe() }
    }
}

// MARK: - Recently Deleted Screen (Apple iOS Files "最近刪除")

struct FileTrashScreen: View {
    @AppStorage("files.viewMode") private var viewModeRaw = FilesViewMode.list.rawValue
    @State private var cache = FilesCache.shared
    @State private var selecting = false
    @State private var selected: Set<String> = []
    @State private var confirmDestroy: [TrashItem]?
    @State private var confirmEmpty = false

    private var libs: [Library] { cache.libs }
    private var items: [TrashItem]? { cache.trash }
    private var viewMode: FilesViewMode { FilesViewMode(rawValue: viewModeRaw) ?? .list }
    private var libMap: [String: Library] { Dictionary(uniqueKeysWithValues: libs.map { ($0.id, $0) }) }

    var body: some View {
        let list = items ?? []
        Group {
            if viewMode == .grid {
                ScrollView {
                    VStack(spacing: 0) {
                        if !list.isEmpty { trashBanner }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 100, maximum: 130), spacing: 12)], spacing: 14) {
                            ForEach(list, id: \.key) { t in trashGridCell(t) }
                        }
                        .padding(.horizontal, 14)
                        .padding(.top, 8)
                    }
                    .padding(.bottom, 24)
                }
            } else {
                List {
                    if !list.isEmpty {
                        Section {
                            Text("這些項目將在 30 天後永久刪除。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                                .listRowBackground(Color.clear)
                        }
                    }
                    ForEach(list, id: \.key) { t in trashListRow(t) }
                }
                .listStyle(.plain)
            }
        }
        .overlay {
            if items == nil {
                ProgressView()
            } else if list.isEmpty {
                EmptyState(icon: "trash", title: "沒有最近刪除的項目", message: "從檔案刪除的項目會保留 30 天，之後會永久刪除。")
            }
        }
        .navigationTitle(selecting ? (selected.isEmpty ? "選取項目" : "已選取 \(selected.count) 個項目") : "最近刪除")
        .toolbar { trashToolbar(list: list) }
        #if os(iOS)
        .toolbar(selecting ? .hidden : .automatic, for: .tabBar)
        .navigationBarBackButtonHidden(selecting)
        #endif
        .task { await load() }
        .reloadable { await load() }
        .confirmationDialog(
            confirmDestroy?.count == 1 ? "要永久刪除「\(confirmDestroy?.first?.name ?? "")」嗎？" : "要永久刪除 \(confirmDestroy?.count ?? 0) 個項目嗎？",
            isPresented: Binding(get: { confirmDestroy != nil }, set: { if !$0 { confirmDestroy = nil } }),
            titleVisibility: .visible
        ) {
            Button("永久刪除", role: .destructive) {
                let targets = confirmDestroy ?? []
                confirmDestroy = nil
                Task { await destroy(targets) }
            }
            Button("取消", role: .cancel) {}
        } message: { Text("此動作無法復原。") }
        .confirmationDialog("要永久刪除所有項目嗎？", isPresented: $confirmEmpty, titleVisibility: .visible) {
            Button("全部永久刪除", role: .destructive) { Task { await emptyAll() } }
            Button("取消", role: .cancel) {}
        } message: { Text("「最近刪除」中的所有項目都會永久刪除。此動作無法復原。") }
    }

    private var trashBanner: some View {
        Text("這些項目將在 30 天後永久刪除。")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
    }

    private func trashGridCell(_ t: TrashItem) -> some View {
        let e = Entry(name: t.name, path: t.path, dir: t.dir, size: t.size, mtime: t.deletedAt, lib: t.lib)
        let isSel = selected.contains(t.key)
        return Button {
            if selecting { toggle(t) }
        } label: {
            FileGridCell(entry: e, lib: t.lib, subtitle: fileShortDate(t.deletedAt), selecting: selecting, selected: isSel)
        }
        .buttonStyle(.plain)
        .contextMenu { trashContextMenu(t) }
    }

    private func trashListRow(_ t: TrashItem) -> some View {
        let e = Entry(name: t.name, path: t.path, dir: t.dir, size: t.size, mtime: t.deletedAt, lib: t.lib)
        let isSel = selected.contains(t.key)
        let libName = libMap[t.lib]?.name ?? ""
        let sub = "\(libName.isEmpty ? "" : libName + " · ")刪除於 \(fileShortDate(t.deletedAt))"
        return Button {
            if selecting { toggle(t) }
        } label: {
            FileListRow(entry: e, lib: t.lib, subtitle: sub, selecting: selecting, selected: isSel)
        }
        .buttonStyle(.plain)
        .listRowBackground(isSel ? Optional(Color.accent.opacity(0.12)) : nil)
        .contextMenu { trashContextMenu(t) }
        .swipeActions(edge: .leading) {
            Button("復原", systemImage: "arrow.uturn.backward") { Task { await restore([t]) } }
                .tint(Color.accent)
        }
        .swipeActions(edge: .trailing) {
            Button("永久刪除", systemImage: "trash", role: .destructive) { confirmDestroy = [t] }
        }
    }

    @ViewBuilder private func trashContextMenu(_ t: TrashItem) -> some View {
        Button("復原", systemImage: "arrow.uturn.backward") { Task { await restore([t]) } }
        Button("永久刪除", systemImage: "trash", role: .destructive) { confirmDestroy = [t] }
    }

    @ToolbarContentBuilder private func trashToolbar(list: [TrashItem]) -> some ToolbarContent {
        if selecting {
            ToolbarItem(placement: .cancellationAction) {
                let all = !list.isEmpty && selected.count == list.count
                Button(all ? "取消全選" : "全選") {
                    if all { selected.removeAll() } else { selected = Set(list.map(\.key)) }
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("完成") { selecting = false; selected.removeAll() }.bold()
            }
            #if os(iOS)
            let placement = ToolbarItemPlacement.bottomBar
            #else
            let placement = ToolbarItemPlacement.automatic
            #endif
            ToolbarItemGroup(placement: placement) {
                let chosen = list.filter { selected.contains($0.key) }
                Button(chosen.isEmpty ? "全部復原" : "復原") {
                    Task { await restore(chosen.isEmpty ? list : chosen) }
                }
                .disabled(list.isEmpty)
                Spacer()
                Button(chosen.isEmpty ? "全部刪除" : "刪除", role: .destructive) {
                    if chosen.isEmpty { confirmEmpty = true } else { confirmDestroy = chosen }
                }
                .disabled(list.isEmpty)
            }
        } else {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    if !list.isEmpty {
                        Button("選取", systemImage: "checkmark.circle") { selecting = true }
                        Button("全部復原", systemImage: "arrow.uturn.backward") { Task { await restore(list) } }
                        Button("全部刪除", systemImage: "trash", role: .destructive) { confirmEmpty = true }
                        Divider()
                    }
                    Picker("顯示方式", selection: $viewModeRaw) {
                        ForEach(FilesViewMode.allCases, id: \.rawValue) { m in
                            Label(m.label, systemImage: m.icon).tag(m.rawValue)
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                }
            }
        }
    }

    private func toggle(_ t: TrashItem) {
        if selected.contains(t.key) { selected.remove(t.key) } else { selected.insert(t.key) }
    }

    private func load() async {
        await attempt {
            async let l = Api.libraries()
            async let t = Api.trashFiles()
            cache.libs = try await l
            cache.trash = try await t
        }
    }

    private func restore(_ targets: [TrashItem]) async {
        var done = 0
        for t in targets {
            do {
                try await Api.restoreFile(t.lib, t.path)
                done += 1
            } catch {
                Toast.shared.show(error.localizedDescription)
                break
            }
        }
        if done > 0 {
            Toast.shared.show(done == 1 ? "已復原" : "已復原 \(done) 個項目")
            selecting = false
            selected.removeAll()
            await load()
        }
    }

    private func destroy(_ targets: [TrashItem]) async {
        var done = 0
        for t in targets {
            do {
                try await Api.deleteFile(t.lib, t.path, permanent: true)
                done += 1
            } catch {
                Toast.shared.show(error.localizedDescription)
                break
            }
        }
        if done > 0 {
            Toast.shared.show("已永久刪除")
            selecting = false
            selected.removeAll()
            await load()
        }
    }

    private func emptyAll() async {
        await attempt {
            try await Api.emptyFileTrash()
            Toast.shared.show("已永久刪除所有項目")
            selecting = false
            selected.removeAll()
            await load()
        }
    }
}

private extension TrashItem {
    var key: String { "\(lib):\(path)" }
}
