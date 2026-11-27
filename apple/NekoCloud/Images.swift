import SwiftUI
import ImageIO
import CryptoKit

/**
 * Thumbnails, faces and originals: memory cache, plus a disk cache for small images.
 * Only 2xx responses are kept; a 404 (thumbnail not made yet) is tried again next time.
 */
final class ImageStore {
    static let shared = ImageStore()
    private let mem = NSCache<NSString, CGImageBox>()
    private let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "thumbs")

    private init() {
        mem.countLimit = 600
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    /** [maxPixel] downsizes big images (originals) while decoding; [disk] keeps the bytes for next launch. */
    func image(_ url: URL, maxPixel: Int = 1024, disk: Bool = true) async -> CGImage? {
        let key = "\(url.path)#\(maxPixel)" as NSString
        if let hit = mem.object(forKey: key) { return hit.image }
        let file = dir.appending(path: Insecure.MD5.hash(data: Data(url.path.utf8)).map { String(format: "%02x", $0) }.joined())
        var data = disk ? try? Data(contentsOf: file) : nil
        if data == nil {
            guard let (d, r) = try? await Api.http.data(for: Api.request(url)), (r as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            data = d
            if disk { try? d.write(to: file) }
        }
        guard let data, let img = await Self.decode(data, maxPixel: maxPixel) else { return nil }
        mem.setObject(CGImageBox(img), forKey: key)
        return img
    }

    @concurrent nonisolated static func decode(_ data: Data, maxPixel: Int) async -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceThumbnailMaxPixelSize: maxPixel, kCGImageSourceShouldCacheImmediately: true]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    func clear() {
        mem.removeAllObjects()
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
}

private final class CGImageBox { let image: CGImage; init(_ i: CGImage) { image = i } }

/** An image from the NAS filling its frame (cropped), with a placeholder until it loads. */
struct RemoteImage: View {
    let url: URL?
    var maxPixel = 512
    var fit = false
    /** Tried after the first miss, e.g. the original of a photo the NAS cannot make a thumbnail for (HEIC without HEIF in ffmpeg). */
    var fallback: URL? = nil
    @State private var image: CGImage?

    var body: some View {
        Rectangle().fill(Color.placeholder)
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: fit ? .fit : .fill)
                }
            }
            .clipped()
            .task(id: url) {
                guard let url else { return }
                // A new photo's thumbnail may still be in the NAS queue (404): look again a few times.
                for attempt in 0..<4 {
                    if attempt > 0 { try? await Task.sleep(for: .seconds(3 * attempt)) }
                    if Task.isCancelled { return }
                    image = await ImageStore.shared.image(url, maxPixel: maxPixel)
                    if image != nil { return }
                    if let fallback {
                        image = await ImageStore.shared.image(fallback, maxPixel: maxPixel)
                        if image != nil { return }
                    }
                }
            }
    }
}

/** A grid cell: the thumbnail, with the length for videos and a mark for motion photos. */
struct Thumb: View {
    let asset: Asset
    var body: some View {
        RemoteImage(url: Api.thumbURL(asset.id), fallback: asset.thumbReady || asset.isVideo ? nil : Api.originalURL(asset.id))
            .overlay(alignment: .bottomTrailing) {
                if asset.isVideo {
                    Text(fmtDuration(asset.durationMs)).font(.caption2.weight(.semibold)).foregroundStyle(.white)
                        .shadow(radius: 2).padding(5)
                }
            }
            .overlay(alignment: .topTrailing) {
                if asset.motion == true { Image(systemName: "livephoto").font(.caption).foregroundStyle(.white).shadow(radius: 2).padding(5) }
            }
            .accessibilityLabel(asset.name)
    }
}
