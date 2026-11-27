import SwiftUI
import Photos
import AVKit

/**
 * Photos from this device that the NAS does not have yet. They show in the Photos grid beside the NAS ones,
 * with a cloud in the corner that says where each one stands; the id of a local photo is its backup `source` ("ph:…").
 */
extension Asset {
    var isLocal: Bool { id.hasPrefix("ph:") }
}

extension EnvironmentValues {
    /** The Photos grid turns it on: a cloud in each tile's corner. */
    @Entry var cloudBadges = false
}

extension Backup.Item {
    func photo(library: String) -> Asset {
        let a = asset, video = a.mediaType == .video
        return Asset(id: source, libraryId: library, path: resource.originalFilename, kind: video ? "video" : "image", size: size,
                     takenAt: ISO8601DateFormatter().string(from: taken), width: a.pixelWidth, height: a.pixelHeight,
                     durationMs: video ? Int64(a.duration * 1000) : nil, thumbReady: true, motion: a.mediaSubtypes.contains(.photoLive))
    }
}

enum Cloud { case waiting, uploading, synced }

/** On the NAS (check), on this device only (arrow up), or being sent right now (the arrow pulses). */
struct CloudBadge: View {
    let state: Cloud
    var body: some View {
        Image(systemName: state == .synced ? "checkmark.icloud.fill" : "icloud.and.arrow.up")
            .font(.caption2.weight(.semibold)).foregroundStyle(.white.opacity(state == .synced ? 0.85 : 1)).shadow(radius: 2).padding(5)
            .symbolEffect(.pulse.byLayer, isActive: state == .uploading)
            .accessibilityLabel(state == .synced ? "已備份" : state == .uploading ? "備份中" : "尚未備份")
    }
}

#if os(iOS)
typealias LocalPic = UIImage
extension Image { nonisolated init(local p: LocalPic) { self.init(uiImage: p) } }
#else
typealias LocalPic = NSImage
extension Image { nonisolated init(local p: LocalPic) { self.init(nsImage: p) } }
#endif

private nonisolated final class RequestBox: @unchecked Sendable { var id = PHInvalidImageRequestID }

/** A photo from the camera roll filling its frame, like RemoteImage. [id] is the "ph:" source. */
struct LocalImage: View {
    let id: String
    var maxPixel = 512
    var fit = false
    @State private var image: Image?

    var body: some View {
        Rectangle().fill(Color.placeholder)
            .overlay { if let image { image.resizable().aspectRatio(contentMode: fit ? .fit : .fill) } }
            .clipped()
            .task(id: id) { image = await Self.load(id, maxPixel: maxPixel) }
    }

    nonisolated static func asset(_ id: String) -> PHAsset? {
        PHAsset.fetchAssets(withLocalIdentifiers: [String(id.dropFirst(3))], options: nil).firstObject
    }

    nonisolated static func load(_ id: String, maxPixel: Int) async -> Image? {
        guard let a = asset(id) else { return nil }
        let opts = PHImageRequestOptions()
        opts.deliveryMode = .highQualityFormat // one callback, not a blurry one first
        opts.resizeMode = .fast
        opts.isNetworkAccessAllowed = true
        let box = RequestBox()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                box.id = PHImageManager.default().requestImage(for: a, targetSize: CGSize(width: maxPixel, height: maxPixel), contentMode: .aspectFill, options: opts) { img, _ in
                    c.resume(returning: img.map { Image(local: $0) })
                }
            }
        } onCancel: { PHImageManager.default().cancelImageRequest(box.id) } // a tile that scrolled away
    }
}

/** Opens a photo or video that is only on this device. The NAS viewer cannot: it asks the NAS for the file. */
struct LocalViewer: View {
    let asset: Asset
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            if asset.isVideo {
                if let player { VideoPlayer(player: player) }
            } else {
                LocalImage(id: asset.id, maxPixel: 2560, fit: true).background(Color.black)
            }
            Button { dismiss() } label: { Image(systemName: "xmark.circle.fill").font(.title).symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.5)) }
                .padding().accessibilityLabel("關閉")
        }
        .task {
            guard asset.isVideo, let a = LocalImage.asset(asset.id) else { return }
            let opts = PHVideoRequestOptions()
            opts.isNetworkAccessAllowed = true
            player = await withCheckedContinuation { c in
                PHImageManager.default().requestPlayerItem(forVideo: a, options: opts) { item, _ in c.resume(returning: item.map { AVPlayer(playerItem: $0) }) }
            }
            player?.play()
        }
        .onDisappear { player?.pause() }
    }
}
