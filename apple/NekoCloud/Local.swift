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
                     durationMs: video ? Int64(a.duration * 1000) : nil, thumbReady: true,
                     lat: a.location?.coordinate.latitude, lon: a.location?.coordinate.longitude, motion: a.mediaSubtypes.contains(.photoLive))
    }
}

enum Cloud {
    case waiting, uploading, synced, remote

    /** On this device and the NAS (check), only on the NAS (hollow), or only on this device (arrow up). */
    var symbol: String {
        switch self {
        case .synced: "checkmark.icloud.fill"
        case .remote: "icloud"
        case .waiting, .uploading: "icloud.and.arrow.up"
        }
    }
}

/** Where a photo is; the arrow pulses while it is being sent. */
struct CloudBadge: View {
    let state: Cloud
    var body: some View {
        let settled = state == .synced || state == .remote
        Image(systemName: state.symbol)
            .font(.caption2.weight(.semibold)).foregroundStyle(.white.opacity(settled ? 0.85 : 1)).shadow(radius: 2).padding(5)
            .symbolEffect(.pulse.byLayer, isActive: state == .uploading)
            .accessibilityLabel(state == .synced ? "已備份" : state == .remote ? "只在 NAS 上" : state == .uploading ? "正在備份" : "尚未備份")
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

    // @concurrent: with approachable concurrency a plain nonisolated async func runs on the caller's (main) actor.
    @concurrent nonisolated static func load(_ id: String, maxPixel: Int) async -> Image? {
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

/** What the viewer needs for a device photo, in place of the NAS's thumb, original and video URLs. */
enum LocalMedia {
    /** The photo's bytes decoded like a NAS original (ImageIO applies the EXIF orientation), for zooming. */
    @concurrent nonisolated static func cgImage(_ id: String, maxPixel: Int) async -> CGImage? {
        guard let a = LocalImage.asset(id) else { return nil }
        let opts = PHImageRequestOptions()
        opts.deliveryMode = .highQualityFormat
        opts.isNetworkAccessAllowed = true
        let data: Data? = await withCheckedContinuation { c in
            PHImageManager.default().requestImageDataAndOrientation(for: a, options: opts) { d, _, _, _ in c.resume(returning: d) }
        }
        guard let data else { return nil }
        return await ImageStore.decode(data, maxPixel: maxPixel)
    }

    static func player(_ id: String) async -> AVPlayer? {
        guard let a = LocalImage.asset(id) else { return nil }
        let opts = PHVideoRequestOptions()
        opts.isNetworkAccessAllowed = true
        let item: AVPlayerItem? = await withCheckedContinuation { c in
            PHImageManager.default().requestPlayerItem(forVideo: a, options: opts) { item, _ in c.resume(returning: item) }
        }
        return item.map { AVPlayer(playerItem: $0) }
    }

    /** The original file in a temporary folder, for sharing. */
    static func file(_ id: String) async throws -> URL {
        guard let a = LocalImage.asset(id), let r = PHAssetResource.assetResources(for: a).first(where: { $0.type == .photo || $0.type == .video })
        else { throw ApiError(message: "這台裝置上已找不到這張相片。") }
        let dir = FileManager.default.temporaryDirectory.appending(path: "share-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appending(path: r.originalFilename)
        let opts = PHAssetResourceRequestOptions()
        opts.isNetworkAccessAllowed = true
        try await PHAssetResourceManager.default().writeData(for: r, toFile: file, options: opts)
        return file
    }

    /** Deletes a device photo from the system Photo Library (iOS prompts the user natively). */
    static func delete(_ id: String) async throws {
        guard let a = LocalImage.asset(id) else { throw ApiError(message: "這台裝置上已找不到這張相片。") }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.deleteAssets([a] as NSArray)
        }
    }
}
