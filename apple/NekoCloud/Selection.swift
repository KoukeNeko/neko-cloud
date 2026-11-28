import SwiftUI

extension View {
    /** 選取 in the toolbar (unless the page draws its own, [toggle] false); while selecting, a bottom bar to share, add to an album, make a link, or delete (or remove from [albumId]). */
    func selectable(_ selection: Binding<Set<String>?>, toggle: Bool = true, albumId: String? = nil, onRemoved: (([String]) -> Void)? = nil) -> some View {
        modifier(SelectionActions(selection: selection, toggle: toggle, albumId: albumId, onRemoved: onRemoved))
    }
}

private struct SelectionActions: ViewModifier {
    @Binding var selection: Set<String>?
    let toggle: Bool
    let albumId: String?
    let onRemoved: (([String]) -> Void)?
    @State private var confirm = false
    @State private var picking = false
    @State private var busy = false

    func body(content: Content) -> some View {
        let ids = Array(selection ?? [])
        content
            .toolbar {
                if toggle {
                    ToolbarItem(placement: .primaryAction) {
                        Button(selection == nil ? "選取" : "完成") { selection = selection == nil ? [] : nil }
                    }
                }
                if selection != nil {
                    #if os(iOS)
                    let place = ToolbarItemPlacement.bottomBar
                    #else
                    let place = ToolbarItemPlacement.automatic
                    #endif
                    ToolbarItemGroup(placement: place) {
                        Menu {
                            Button("分享檔案", systemImage: "square.and.arrow.up") { Task { await shareFiles(ids) } }
                            Menu("建立分享連結", systemImage: "link") {
                                Button("永久") { Task { await link(ids, 0) } }
                                Button("7 天") { Task { await link(ids, 7) } }
                                Button("30 天") { Task { await link(ids, 30) } }
                            }
                        } label: { Image(systemName: "square.and.arrow.up") }
                            .accessibilityLabel("分享").disabled(ids.isEmpty || busy)
                        Spacer()
                        Text(busy ? "正在準備…" : ids.isEmpty ? "選取項目" : "已選取 \(ids.count) 項").font(.subheadline.weight(.semibold))
                        Spacer()
                        Button { picking = true } label: { Image(systemName: "rectangle.stack.badge.plus") }.accessibilityLabel("加入相簿").disabled(ids.isEmpty)
                        // Removing from an album changes the album only; deleting needs edit access to every photo.
                        if albumId != nil || !ids.contains(where: { Marks.shared.readOnly.contains($0) }) {
                            Button(role: .destructive) { confirm = true } label: { Image(systemName: albumId == nil ? "trash" : "minus.circle") }
                                .accessibilityLabel(albumId == nil ? "刪除" : "從相簿移除").disabled(ids.isEmpty)
                                .confirmationDialog(albumId == nil ? "要刪除 \(ids.count) 項嗎？" : "要從相簿移除 \(ids.count) 項嗎？", isPresented: $confirm, titleVisibility: .visible) {
                                    Button(albumId == nil ? "刪除" : "從相簿移除", role: .destructive) { Task { await remove(ids) } }
                                    Button("取消", role: .cancel) {}
                                } message: {
                                    Text(albumId == nil ? "會移到「最近刪除」，之後可以還原。" : "相片本身會留在 NAS 上。")
                                }
                        }
                    }
                }
            }
            #if os(iOS)
            .toolbar(selection != nil ? .hidden : .automatic, for: .tabBar)
            #endif
            .sheet(isPresented: $picking, onDismiss: { selection = nil }) { AlbumPicker(ids: ids) }
    }

    private func remove(_ ids: [String]) async {
        var done: [String] = []
        for id in ids {
            do {
                if let albumId { try await Api.removeFromAlbum(albumId, id) } else { try await Api.deletePhoto(id); Marks.shared.deleted.insert(id) }
                done.append(id)
            } catch { Toast.shared.show(error.localizedDescription); break }
        }
        onRemoved?(done)
        selection = nil
        if albumId == nil && !done.isEmpty { Toast.shared.show("已將 \(done.count) 項移到「最近刪除」") }
    }

    private func shareFiles(_ ids: [String]) async {
        busy = true; defer { busy = false }
        await attempt {
            var files: [URL] = []
            for id in ids {
                guard let u = Api.originalURL(id) else { continue }
                files.append(try await Api.download(u))
            }
            presentShare(files)
        }
    }

    private func link(_ ids: [String], _ days: Int) async {
        await attempt { if let u = try await Api.createShare(ids: ids, days: days) { presentShare([u]) } }
    }
}
