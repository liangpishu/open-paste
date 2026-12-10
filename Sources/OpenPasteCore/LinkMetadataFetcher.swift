import AppKit
import Foundation
import LinkPresentation

public struct FetchedLinkMetadata: Sendable {
    public let title: String?
    public let faviconPNGData: Data?

    public init(title: String?, faviconPNGData: Data?) {
        self.title = title
        self.faviconPNGData = faviconPNGData
    }
}

/// Fetches webpage title and compact 64x64 PNG favicon using Apple's native LinkPresentation framework.
/// Strictly serialized (1 request at a time, 5s timeout) and skips loopback addresses to avoid memory/CPU spikes.
public final class LinkMetadataFetcher: @unchecked Sendable {
    public static let shared = LinkMetadataFetcher()

    private struct PendingRequest {
        let url: URL
        let completion: @Sendable (FetchedLinkMetadata?) -> Void
    }

    private let lock = NSLock()
    private var queue: [PendingRequest] = []
    private var isFetching = false

    private init() {}

    public func fetch(urlString: String, completion: @escaping @Sendable (FetchedLinkMetadata?) -> Void) {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host?.lowercased(),
              !Self.shouldSkipHost(host) else {
            completion(nil)
            return
        }

        lock.lock()
        // Cap backlog so rapid bulk link copying doesn't pile up stale fetches
        if queue.count >= 8 {
            let dropped = queue.removeFirst()
            dropped.completion(nil)
        }
        queue.append(PendingRequest(url: url, completion: completion))
        let shouldStart = !isFetching
        if shouldStart {
            isFetching = true
        }
        lock.unlock()

        if shouldStart {
            DispatchQueue.main.async { [weak self] in
                self?.processNextOnMain()
            }
        }
    }

    private func processNextOnMain() {
        lock.lock()
        guard !queue.isEmpty else {
            isFetching = false
            lock.unlock()
            return
        }
        let next = queue.removeFirst()
        lock.unlock()

        let provider = LPMetadataProvider()
        provider.timeout = 5.0
        provider.shouldFetchSubresources = true

        provider.startFetchingMetadata(for: next.url) { [weak self] metadata, _ in
            guard let self else {
                next.completion(nil)
                return
            }
            guard let metadata else {
                next.completion(nil)
                DispatchQueue.main.async { self.processNextOnMain() }
                return
            }

            let rawTitle = metadata.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanTitle = (rawTitle?.isEmpty == false) ? rawTitle : nil

            if let iconProvider = metadata.iconProvider,
               iconProvider.canLoadObject(ofClass: NSImage.self) {
                iconProvider.loadObject(ofClass: NSImage.self) { object, _ in
                    let pngData = (object as? NSImage).flatMap { Self.renderCompactFaviconPNG(from: $0) }
                    next.completion(FetchedLinkMetadata(title: cleanTitle, faviconPNGData: pngData))
                    DispatchQueue.main.async { self.processNextOnMain() }
                }
            } else {
                next.completion(FetchedLinkMetadata(title: cleanTitle, faviconPNGData: nil))
                DispatchQueue.main.async { self.processNextOnMain() }
            }
        }
    }

    public static func shouldSkipHost(_ host: String) -> Bool {
        if host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "0.0.0.0" {
            return true
        }
        if host.hasSuffix(".localhost") {
            return true
        }
        return false
    }

    /// Downscales any fetched icon to a crisp 64x64 PNG (~2-4 KB) using thread-safe CoreGraphics.
    private static func renderCompactFaviconPNG(from image: NSImage, dimension: Int = 64) -> Data? {
        var rect = CGRect(x: 0, y: 0, width: dimension, height: dimension)
        guard let cgImage = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else {
            return nil
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: dimension,
            height: dimension,
            bitsPerComponent: 8,
            bytesPerRow: dimension * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        ctx.interpolationQuality = .high
        let srcW = CGFloat(cgImage.width)
        let srcH = CGFloat(cgImage.height)
        let target = CGFloat(dimension)
        let scale = min(target / max(1, srcW), target / max(1, srcH))
        let drawW = srcW * scale
        let drawH = srcH * scale
        let drawRect = CGRect(x: (target - drawW) / 2, y: (target - drawH) / 2, width: drawW, height: drawH)
        ctx.draw(cgImage, in: drawRect)

        guard let outCG = ctx.makeImage() else { return nil }
        let rep = NSBitmapImageRep(cgImage: outCG)
        return rep.representation(using: .png, properties: [:])
    }
}
