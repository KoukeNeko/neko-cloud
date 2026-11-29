import SwiftUI
import ImageIO
import CryptoKit

/**
 * Thumbnails, faces and originals: thread-safe RAM cache + off-main-thread disk cache & cancellation-aware decode gate.
 * Never performs disk I/O or image decoding on the main actor; cancelled off-screen cells immediately drop from the queue.
 */
nonisolated final class ImageStore: @unchecked Sendable {
    static let shared = ImageStore()
    private let mem = NSCache<NSString, CGImageBox>()
    private let dir: URL
    private let gate = ImageConcurrencyGate(maxConcurrent: 8)
    private let http: URLSession = {
        let c = URLSessionConfiguration.default
        c.httpMaximumConnectionsPerHost = 12
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: c)
    }()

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
    @concurrent func image(_ url: URL, maxPixel: Int = 1024, disk: Bool = true, request prebuilt: URLRequest? = nil) async -> CGImage? {
        let keyStr = "\(cacheId(url))#\(maxPixel)"
        if let hit = mem.object(forKey: keyStr as NSString) { return hit.image }

        let id = cacheId(url)
        let file = Self.diskFile(dir: dir, id: id)
        // Read the disk copy before queueing: the gate's slots can all be held by slow NAS requests,
        // and a thumbnail already on the device must not wait behind them.
        var decoded = disk ? (try? Data(contentsOf: file)).flatMap { Self.decodeSync($0, maxPixel: maxPixel) } : nil
        if Task.isCancelled { return nil }
        if decoded == nil {
            guard await gate.acquire() else { return nil }
            defer { Task { await gate.release() } }
            if Task.isCancelled { return nil }
            if let hit = mem.object(forKey: keyStr as NSString) { return hit.image }
            let req: URLRequest
            if let prebuilt {
                req = prebuilt
            } else {
                req = await MainActor.run { Api.request(url) }
            }
            if Task.isCancelled { return nil }
            var reply: (Data, URLResponse)?
            do { reply = try await http.data(for: req) } catch {
                // Left home with the LAN route still set: Api.call recovers from this, so must images.
                let failure = error as? URLError ?? URLError(.unknown) // URLError is Sendable; cancellation is checked first
                if prebuilt == nil, !Task.isCancelled, let again = await MainActor.run(body: { Api.wanRetry(req, after: failure) }) {
                    reply = try? await http.data(for: again)
                }
            }
            guard let (d, r) = reply, (r as? HTTPURLResponse)?.statusCode == 200,
                  let img = Self.decodeSync(d, maxPixel: maxPixel) else { return nil }
            decoded = img
            if disk && !Task.isCancelled { try? d.write(to: file, options: .atomic) }
        }
        if Task.isCancelled { return nil }
        guard let img = decoded else { return nil }
        let cost = img.width * img.height * 4
        mem.setObject(CGImageBox(img), forKey: keyStr as NSString, cost: cost)
        return img
    }

    private static func diskFile(dir: URL, id: String) -> URL {
        let hash = Insecure.MD5.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
        return dir.appending(path: hash)
    }

    private static func decodeSync(_ data: Data, maxPixel: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    @concurrent static func decode(_ data: Data, maxPixel: Int) async -> CGImage? {
        decodeSync(data, maxPixel: maxPixel)
    }

    @concurrent func diskBytes() async -> Int64 {
        Self.computeDiskBytes(dir: dir)
    }

    static func computeDiskBytes(dir: URL) -> Int64 {
        guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]) else { return 0 }
        var total: Int64 = 0
        for case let u as URL in e {
            if let s = try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(s)
            }
        }
        return total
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

/** Cancellation-aware semaphore: fast-scrolling cancels queued off-screen cells immediately instead of starving visible ones. */
private actor ImageConcurrencyGate {
    private let maxConcurrent: Int
    private var running = 0
    private var waiters: [(id: UUID, cont: CheckedContinuation<Bool, Never>)] = []

    init(maxConcurrent: Int) { self.maxConcurrent = maxConcurrent }

    func acquire() async -> Bool {
        if Task.isCancelled { return false }
        if running < maxConcurrent {
            running += 1
            return true
        }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                if Task.isCancelled {
                    cont.resume(returning: false)
                } else {
                    waiters.append((id, cont))
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    private func cancelWaiter(_ id: UUID) {
        if let idx = waiters.firstIndex(where: { $0.id == id }) {
            let entry = waiters.remove(at: idx)
            entry.cont.resume(returning: false)
        }
    }

    func release() {
        while !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.cont.resume(returning: true)
            return
        }
        running = max(0, running - 1)
    }
}

private nonisolated final class CGImageBox: @unchecked Sendable {
    let image: CGImage
    init(_ i: CGImage) { image = i }
}

/** An image from the NAS filling its frame (cropped), with instant RAM cache hit and off-thread decode. */
struct RemoteImage: View {
    private struct LoadID: Equatable {
        let url: URL?
        let maxPixel: Int
        let active: Bool
    }

    let url: URL?
    var maxPixel = 512
    var fit = false
    /** Tried after the first miss, e.g. the original of a photo the NAS cannot make a thumbnail for (HEIC without HEIF in ffmpeg). */
    var fallback: URL? = nil
    @Environment(\.scenePhase) private var phase
    @State private var displayed: (url: URL, maxPixel: Int, image: CGImage)?

    var body: some View {
        let current = displayed?.url == url ? displayed?.image : nil
        let resolved = current ?? url.flatMap { ImageStore.shared.cached($0, maxPixel: maxPixel) }
        Rectangle().fill(Color.placeholder)
            .overlay {
                if let resolved {
                    Image(decorative: resolved, scale: 1).resizable().aspectRatio(contentMode: fit ? .fit : .fill)
                }
            }
            .clipped()
            .task(id: LoadID(url: url, maxPixel: maxPixel, active: phase == .active)) {
                guard phase == .active, let url else { return }
                if let hit = ImageStore.shared.cached(url, maxPixel: maxPixel) {
                    if displayed?.url != url || displayed?.image !== hit { displayed = (url, maxPixel, hit) }
                    return
                }
                if current != nil && displayed?.maxPixel == maxPixel { return }
                // A new photo's thumbnail may still be in the NAS queue (404): look again a few times.
                for attempt in 0..<4 {
                    if attempt > 0 { try? await Task.sleep(for: .seconds(3 * attempt)) }
                    if Task.isCancelled { return }
                    if let img = await ImageStore.shared.image(url, maxPixel: maxPixel) {
                        if !Task.isCancelled { displayed = (url, maxPixel, img) }
                        return
                    }
                    if let fallback, let img = await ImageStore.shared.image(fallback, maxPixel: maxPixel) {
                        if !Task.isCancelled { displayed = (url, maxPixel, img) }
                        return
                    }
                }
            }
    }
}

/** A grid cell: the thumbnail, with the length for videos and a mark for motion photos (hidden at dense zoom). */
struct Thumb: View {
    let asset: Asset
    var maxPixel = 256
    var compact = false
    var body: some View {
        picture
            .overlay(alignment: .bottomTrailing) {
                if !compact && asset.isVideo {
                    Text(fmtDuration(asset.durationMs)).font(.caption2.weight(.semibold)).foregroundStyle(.white)
                        .shadow(radius: 2).padding(5)
                }
            }
            .overlay(alignment: .topTrailing) {
                if !compact && asset.motion == true { Image(systemName: "livephoto").font(.caption).foregroundStyle(.white).shadow(radius: 2).padding(5) }
            }
            .accessibilityLabel(asset.name)
    }

    @ViewBuilder private var picture: some View {
        if asset.isLocal { LocalImage(id: asset.id, maxPixel: maxPixel * 2) } // 3x screens: 256 px would be soft
        else { RemoteImage(url: Api.thumbURL(asset.id), maxPixel: maxPixel, fallback: asset.thumbReady || asset.isVideo ? nil : Api.originalURL(asset.id)) }
    }
}
