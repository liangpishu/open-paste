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

/// Thread-safe one-shot latch guaranteeing completion + queue progression run exactly once,
/// even if Apple's `NSItemProvider.loadObject` hangs or fires after timeout.
private final class OnceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var didFire = false

    func tryEnter() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if didFire { return false }
        didFire = true
        return true
    }
}

/// Fetches webpage title and compact 64x64 PNG favicon using Apple's native LinkPresentation framework.
/// Strictly serialized (1 request at a time, 5s fetch timeout + 3s icon load timeout) and skips loopback,
/// private LAN hosts, credentials, and sensitive/one-time token URLs during automatic capture.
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

    public func fetch(
        urlString: String,
        allowPrivateOrSensitive: Bool = false,
        completion: @escaping @Sendable (FetchedLinkMetadata?) -> Void
    ) {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              url.host != nil else {
            completion(nil)
            return
        }

        if !allowPrivateOrSensitive && Self.shouldSkipURL(url) {
            completion(nil)
            return
        }

        lock.lock()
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

        let finishGate = OnceGate()
        let finish: @Sendable (FetchedLinkMetadata?) -> Void = { [weak self] result in
            guard finishGate.tryEnter() else { return }
            next.completion(result)
            DispatchQueue.main.async {
                self?.processNextOnMain()
            }
        }

        // Overall safety guard in case LPMetadataProvider itself ignores its timeout
        let overallTimeout = DispatchWorkItem {
            provider.cancel()
            finish(nil)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 7.5, execute: overallTimeout)

        provider.startFetchingMetadata(for: next.url) { metadata, _ in
            guard let metadata else {
                overallTimeout.cancel()
                finish(nil)
                return
            }

            let rawTitle = metadata.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanTitle = (rawTitle?.isEmpty == false) ? rawTitle : nil

            if let iconProvider = metadata.iconProvider,
               iconProvider.canLoadObject(ofClass: NSImage.self) {
                // Dedicated 3-second timeout guard so a stalled iconProvider never deadlocks the serial queue
                let iconTimeout = DispatchWorkItem {
                    overallTimeout.cancel()
                    finish(FetchedLinkMetadata(title: cleanTitle, faviconPNGData: nil))
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: iconTimeout)

                iconProvider.loadObject(ofClass: NSImage.self) { object, _ in
                    iconTimeout.cancel()
                    overallTimeout.cancel()
                    let pngData = (object as? NSImage).flatMap { Self.renderCompactFaviconPNG(from: $0) }
                    finish(FetchedLinkMetadata(title: cleanTitle, faviconPNGData: pngData))
                }
            } else {
                overallTimeout.cancel()
                finish(FetchedLinkMetadata(title: cleanTitle, faviconPNGData: nil))
            }
        }
    }

    /// Returns true if the URL should not be fetched automatically (private network, embedded credentials, or sensitive/one-time tokens).
    public static func shouldSkipURL(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased(), !host.isEmpty else { return true }
        if shouldSkipHost(host) {
            return true
        }
        // Skip URLs containing embedded username/password credentials
        if url.user != nil || url.password != nil {
            return true
        }

        // Skip likely one-time / auth / secret links so automatic GET never consumes tokens
        let pathLower = url.path.lowercased()
        let sensitivePaths = [
            "reset-password", "reset_password", "resetpassword",
            "unsubscribe", "verify-email", "verify_email",
            "magic-link", "magic_link", "one-time", "oauth/callback"
        ]
        if sensitivePaths.contains(where: { pathLower.contains($0) }) {
            return true
        }

        if let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems, !queryItems.isEmpty {
            let sensitiveParamNames: Set<String> = [
                "token", "access_token", "id_token", "refresh_token",
                "auth", "secret", "password", "passwd", "pwd",
                "signature", "sig", "api_key", "apikey", "key",
                "invite", "code", "ticket", "session", "jwt",
                "x-amz-signature", "x-amz-security-token"
            ]
            if queryItems.contains(where: { sensitiveParamNames.contains($0.name.lowercased()) }) {
                return true
            }
        }

        return false
    }

    public static func shouldSkipHost(_ host: String) -> Bool {
        let lower = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
        if lower == "localhost" || lower == "127.0.0.1" || lower == "::1" || lower == "0.0.0.0" {
            return true
        }
        // Single-label internal hostnames (e.g. http://gitlab/ or http://intranet/)
        if !lower.contains(".") && !lower.contains(":") {
            return true
        }
        let privateSuffixes = [".localhost", ".local", ".internal", ".lan", ".home", ".corp", ".intranet", ".localdomain"]
        if privateSuffixes.contains(where: { lower.hasSuffix($0) }) {
            return true
        }
        // IPv4 RFC1918, loopback, link-local, and CGNAT/Tailscale (100.64.0.0/10)
        let octets = lower.split(separator: ".").compactMap { Int($0) }
        if octets.count == 4 && octets.allSatisfy({ (0...255).contains($0) }) {
            let a = octets[0], b = octets[1]
            if a == 127 || a == 10 || a == 0 { return true }
            if a == 192 && b == 168 { return true }
            if a == 169 && b == 254 { return true }
            if a == 172 && (16...31).contains(b) { return true }
            if a == 100 && (64...127).contains(b) { return true }
        }
        // IPv6 ULA / link-local
        if lower.hasPrefix("fe80:") || lower.hasPrefix("fc") || lower.hasPrefix("fd") {
            if lower.contains(":") { return true }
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
