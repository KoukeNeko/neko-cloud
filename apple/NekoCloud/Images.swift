import SwiftUI
import ImageIO
import CryptoKit

/**
 * Thumbnails, faces and originals: thread-safe RAM cache + off-main-thread disk cache & bounded decode pool.
 * Never performs disk I/O or image decoding on the main actor so scrolling stays locked at 120 fps.
 */
nonisolated final class ImageStore: @unchecked Sendable {
    static let shared = ImageStore()
    private let mem = NSCache<NSString, CGImageBox>()
    private let dir: URL
    private let pool = ImageDecodePool(maxConcurrent: 6)

    private init() {
        mem.countLimit = 1000
        mem.totalCostLimit = 120 * 1024 * 1024
        dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "thumbs")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    /** Stable cache identity including query params (critical for /api/files/download?lib=...&path=...). */
    private func cacheId(_ url: URL) -> String {
        if let q = url.query, !q.isEmpty { return "\(url.path)?\(q)" }
        return url.path
    }

    private func memKey(_ url: URL, maxPixel: Int) -> NSString {
        "\(cacheId(url))#\(maxPixel)" as NSString
    }

    /** Synchronous RAM cache lookup so already-decoded images render on frame 0 without flashing or spawning a Task. */
    func cached(_ url: URL, maxPixel: Int = 512) -> CGImage? {
        mem.object(forKey: memKey(url, maxPixel: maxPixel))?.image
    }

    /** [maxPixel] downsizes big images (originals) while decoding; [disk] keeps the bytes for next launch. */
    func image(_ url: URL, maxPixel: Int = 1024, disk: Bool = true) async -> CGImage? {
        let key = memKey(url, maxPixel: maxPixel)
        if let hit = mem.object(forKey: key) { return hit.image }
        let id = cacheId(url)
        let dedupeKey = key as String
        return await pool.load(key: dedupeKey) { [self] in
            let key = dedupeKey as NSString  // NSString isn't Sendable; rebuild it inside the closure
            if let hit = mem.object(forKey: key) { return hit.image }
            let file = Self.diskFile(dir: dir, id: id)
            var data = disk ? await Self.readDisk(file) : nil
            if data == nil {
                let (http, req) = await MainActor.run { (Api.http, Api.request(url)) }
                guard let (d, r) = try? await http.data(for: req),
                      (r as? HTTPURLResponse)?.statusCode == 200 else { return nil }
                data = d
                if disk { await Self.writeDisk(d, to: file) }
            }
            guard let data, let img = await Self.decode(data, maxPixel: maxPixel) else { return nil }
            let cost = img.width * img.height * 4
            mem.setObject(CGImageBox(img), forKey: key, cost: cost)
            return img
        }
    }

    private static func diskFile(dir: URL, id: String) -> URL {
        let hash = Insecure.MD5.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
        return dir.appending(path: hash)
    }

    @concurrent private static func readDisk(_ file: URL) async -> Data? {
        try? Data(contentsOf: file)
    }

    @concurrent private static func writeDisk(_ data: Data, to file: URL) async {
        try? data.write(to: file)
    }

    @concurrent static func decode(_ data: Data, maxPixel: Int) async -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    func clear() {
        mem.removeAllObjects()
        let target = dir
        Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: target)
            try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        }
    }
}

/** Deduplicates identical in-flight loads and bounds concurrent disk/network/decode work during fast scrolling. */
private actor ImageDecodePool {
    private let maxConcurrent: Int
    private var running = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var inFlight: [String: Task<CGImage?, Never>] = [:]

    init(maxConcurrent: Int) { self.maxConcurrent = maxConcurrent }

    func load(key: String, work: @escaping @Sendable () async -> CGImage?) async -> CGImage? {
        if let existing = inFlight[key] {
            return await existing.value
        }
        let task = Task<CGImage?, Never> {
            await acquire()
            defer { release() }
            if Task.isCancelled { return nil }
            return await work()
        }
        inFlight[key] = task
        let img = await task.value
        inFlight[key] = nil
        return img
    }

    private func acquire() async {
        if running < maxConcurrent {
            running += 1
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.resume()
        } else {
            running = max(0, running - 1)
        }
    }
}

private nonisolated final class CGImageBox: @unchecked Sendable {
    let image: CGImage
    init(_ i: CGImage) { image = i }
}

/** An image from the NAS filling its frame (cropped), with instant RAM cache hit and off-thread decode. */
struct RemoteImage: View {
    let url: URL?
    var maxPixel = 512
    var fit = false
    /** Tried after the first miss, e.g. the original of a photo the NAS cannot make a thumbnail for (HEIC without HEIF in ffmpeg). */
    var fallback: URL? = nil
    @State private var image: CGImage?

    var body: some View {
        let resolved = image ?? url.flatMap { ImageStore.shared.cached($0, maxPixel: maxPixel) }
        Rectangle().fill(Color.placeholder)
            .overlay {
                if let resolved {
                    Image(decorative: resolved, scale: 1).resizable().aspectRatio(contentMode: fit ? .fit : .fill)
                }
            }
            .clipped()
            .task(id: url) {
                guard let url else { image = nil; return }
                if let hit = ImageStore.shared.cached(url, maxPixel: maxPixel) {
                    if image !== hit { image = hit }
                    return
                }
                image = nil
                // A new photo's thumbnail may still be in the NAS queue (404): look again a few times.
                for attempt in 0..<4 {
                    if attempt > 0 { try? await Task.sleep(for: .seconds(3 * attempt)) }
                    if Task.isCancelled { return }
                    if let img = await ImageStore.shared.image(url, maxPixel: maxPixel) {
                        image = img
                        return
                    }
                    if let fallback, let img = await ImageStore.shared.image(fallback, maxPixel: maxPixel) {
                        image = img
                        return
                    }
                }
            }
    }
}

/** A grid cell: the thumbnail, with the length for videos and a mark for motion photos. */
struct Thumb: View {
    let asset: Asset
    var body: some View {
        RemoteImage(url: Api.thumbURL(asset.id), maxPixel: 300, fallback: asset.thumbReady || asset.isVideo ? nil : Api.originalURL(asset.id))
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
