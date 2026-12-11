import AppKit
import Foundation
import LinkPresentation

public struct FetchedLinkMetadata: Sendable {
    public let title: String?
    public let description: String?
    public let faviconPNGData: Data?
    public let previewImagePNGData: Data?

    public init(
        title: String?,
        description: String? = nil,
        faviconPNGData: Data?,
        previewImagePNGData: Data? = nil
    ) {
        self.title = title
        self.description = description
        self.faviconPNGData = faviconPNGData
        self.previewImagePNGData = previewImagePNGData
    }

    public var hasAnyMetadata: Bool {
        title != nil || description != nil || faviconPNGData != nil || previewImagePNGData != nil
    }
}

public struct ParsedHTMLOpenGraph: Sendable, Equatable {
    public let title: String?
    public let description: String?
    public let imageURL: URL?

    public init(title: String?, description: String?, imageURL: URL?) {
        self.title = title
        self.description = description
        self.imageURL = imageURL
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

/// Thread-safe mutable result box used to combine LinkPresentation + lightweight HTML `<head>` OG parsing.
private final class FetchAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private var lpTitle: String?
    private var lpFavicon: Data?
    private var lpImage: Data?
    private var htmlOG: ParsedHTMLOpenGraph?
    private var fallbackOGImage: Data?

    func setLPTitle(_ title: String?) {
        lock.lock()
        lpTitle = title
        lock.unlock()
    }

    func setLPFavicon(_ favicon: Data?) {
        lock.lock()
        lpFavicon = favicon
        lock.unlock()
    }

    func setLPImage(_ image: Data?) {
        lock.lock()
        lpImage = image
        lock.unlock()
    }

    func setHTMLOG(_ og: ParsedHTMLOpenGraph?) {
        lock.lock()
        htmlOG = og
        lock.unlock()
    }

    func setFallbackOGImage(_ data: Data?) {
        lock.lock()
        fallbackOGImage = data
        lock.unlock()
    }

    func needsFallbackImage() -> URL? {
        lock.lock()
        defer { lock.unlock() }
        guard lpImage == nil else { return nil }
        return htmlOG?.imageURL
    }

    func buildResult() -> FetchedLinkMetadata? {
        lock.lock()
        defer { lock.unlock() }
        let result = FetchedLinkMetadata(
            title: lpTitle ?? htmlOG?.title,
            description: htmlOG?.description,
            faviconPNGData: lpFavicon,
            previewImagePNGData: lpImage ?? fallbackOGImage
        )
        return result.hasAnyMetadata ? result : nil
    }
}

/// URLSession redirect guard that prevents automatic fetches from following redirects into private/intranet hosts.
private final class SafeRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let allowPrivateOrSensitive: Bool

    init(allowPrivateOrSensitive: Bool) {
        self.allowPrivateOrSensitive = allowPrivateOrSensitive
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let url = request.url,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            completionHandler(nil)
            return
        }
        if !allowPrivateOrSensitive && LinkMetadataFetcher.shouldSkipURL(url) {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

/// Fetches webpage title, OG description, compact 64x64 PNG favicon, and compact 160px OG preview thumbnail.
/// Combines Apple's native `LinkPresentation` with a lightweight capped-64KB `<head>` OpenGraph parser.
/// Strictly serialized (1 URL at a time, strict timeouts) and skips loopback, private LAN hosts,
/// credentials, and sensitive/one-time token URLs during automatic capture.
public final class LinkMetadataFetcher: @unchecked Sendable {
    public static let shared = LinkMetadataFetcher()

    private struct PendingRequest {
        let url: URL
        let allowPrivateOrSensitive: Bool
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
        queue.append(PendingRequest(url: url, allowPrivateOrSensitive: allowPrivateOrSensitive, completion: completion))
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

        let accumulator = FetchAccumulator()
        let finishGate = OnceGate()
        let group = DispatchGroup()

        let finish: @Sendable () -> Void = { [weak self] in
            guard finishGate.tryEnter() else { return }
            next.completion(accumulator.buildResult())
            DispatchQueue.main.async {
                self?.processNextOnMain()
            }
        }

        // Overall safety guard so neither LinkPresentation nor HTML/image downloads can ever stall the serial queue
        let overallTimeout = DispatchWorkItem {
            provider.cancel()
            finish()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8.5, execute: overallTimeout)

        // 1. Native Apple LinkPresentation (title, favicon, og:image)
        group.enter()
        provider.startFetchingMetadata(for: next.url) { metadata, _ in
            guard let metadata else {
                group.leave()
                return
            }

            let rawTitle = metadata.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanTitle = (rawTitle?.isEmpty == false) ? rawTitle : nil
            accumulator.setLPTitle(cleanTitle)

            let assetGroup = DispatchGroup()

            if let iconProvider = metadata.iconProvider,
               iconProvider.canLoadObject(ofClass: NSImage.self) {
                assetGroup.enter()
                Self.loadImage(from: iconProvider, timeout: 3.0) { image in
                    let rendered = image.flatMap { Self.renderCompactPNG(from: $0, maxDimension: 64, forceSquare: true) }
                    accumulator.setLPFavicon(rendered)
                    assetGroup.leave()
                }
            }

            if let imageProvider = metadata.imageProvider,
               imageProvider.canLoadObject(ofClass: NSImage.self) {
                assetGroup.enter()
                Self.loadImage(from: imageProvider, timeout: 3.0) { image in
                    let rendered = image.flatMap { Self.renderCompactPNG(from: $0, maxDimension: 180, forceSquare: false) }
                    accumulator.setLPImage(rendered)
                    assetGroup.leave()
                }
            }

            assetGroup.notify(queue: DispatchQueue.global(qos: .utility)) {
                group.leave()
            }
        }

        // 2. Lightweight capped HTML `<head>` fetch in parallel for `og:description` (which LPLinkMetadata does not expose)
        //    plus fallback `og:title` / `og:image`.
        group.enter()
        Self.fetchHTMLOpenGraph(url: next.url, allowPrivateOrSensitive: next.allowPrivateOrSensitive) { parsed in
            accumulator.setHTMLOG(parsed)
            group.leave()
        }

        group.notify(queue: DispatchQueue.global(qos: .utility)) {
            if let fallbackURL = accumulator.needsFallbackImage(),
               (next.allowPrivateOrSensitive || !Self.shouldSkipURL(fallbackURL)) {
                Self.fetchImageThumbnail(url: fallbackURL, allowPrivateOrSensitive: next.allowPrivateOrSensitive) { data in
                    accumulator.setFallbackOGImage(data)
                    overallTimeout.cancel()
                    finish()
                }
            } else {
                overallTimeout.cancel()
                finish()
            }
        }
    }

    private static func loadImage(
        from itemProvider: NSItemProvider,
        timeout: TimeInterval,
        completion: @escaping @Sendable (NSImage?) -> Void
    ) {
        let gate = OnceGate()
        let timeoutWork = DispatchWorkItem {
            guard gate.tryEnter() else { return }
            completion(nil)
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: timeoutWork)

        itemProvider.loadObject(ofClass: NSImage.self) { object, _ in
            timeoutWork.cancel()
            guard gate.tryEnter() else { return }
            completion(object as? NSImage)
        }
    }

    private static func makeEphemeralSession(allowPrivateOrSensitive: Bool, timeout: TimeInterval) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout + 1.0
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.httpAdditionalHeaders = [
            "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15",
            "Accept": "text/html,application/xhtml+xml;q=0.9,*/*;q=0.8"
        ]
        return URLSession(
            configuration: config,
            delegate: SafeRedirectDelegate(allowPrivateOrSensitive: allowPrivateOrSensitive),
            delegateQueue: nil
        )
    }

    private static func fetchHTMLOpenGraph(
        url: URL,
        allowPrivateOrSensitive: Bool,
        completion: @escaping @Sendable (ParsedHTMLOpenGraph?) -> Void
    ) {
        let session = makeEphemeralSession(allowPrivateOrSensitive: allowPrivateOrSensitive, timeout: 4.0)
        var request = URLRequest(url: url)
        request.timeoutInterval = 4.0

        let task = session.dataTask(with: request) { data, response, _ in
            defer { session.finishTasksAndInvalidate() }
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let data, !data.isEmpty else {
                completion(nil)
                return
            }
            if let mime = http.mimeType?.lowercased(),
               !mime.contains("html") && !mime.contains("xml") {
                completion(nil)
                return
            }
            let capped = data.count > 96 * 1024 ? data.prefix(96 * 1024) : data
            let html = String(data: capped, encoding: .utf8)
                ?? String(data: capped, encoding: .isoLatin1)
            guard let html, !html.isEmpty else {
                completion(nil)
                return
            }
            let effectiveBase = http.url ?? url
            completion(parseOpenGraph(from: html, baseURL: effectiveBase))
        }
        task.resume()
    }

    private static func fetchImageThumbnail(
        url: URL,
        allowPrivateOrSensitive: Bool,
        completion: @escaping @Sendable (Data?) -> Void
    ) {
        let session = makeEphemeralSession(allowPrivateOrSensitive: allowPrivateOrSensitive, timeout: 3.0)
        var request = URLRequest(url: url)
        request.timeoutInterval = 3.0
        request.setValue("image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")

        let task = session.dataTask(with: request) { data, response, _ in
            defer { session.finishTasksAndInvalidate() }
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let data, !data.isEmpty, data.count <= 4 * 1024 * 1024,
                  let image = NSImage(data: data) else {
                completion(nil)
                return
            }
            completion(renderCompactPNG(from: image, maxDimension: 180, forceSquare: false))
        }
        task.resume()
    }

    /// Parses `og:title`, `og:description` (with `twitter:description` and `meta[name=description]` fallbacks),
    /// and `og:image` from an HTML document's `<head>`. Handles arbitrary attribute ordering and HTML entities.
    public static func parseOpenGraph(from html: String, baseURL: URL?) -> ParsedHTMLOpenGraph {
        let headSlice: String
        if let headEnd = html.range(of: "</head>", options: .caseInsensitive) {
            headSlice = String(html[..<headEnd.upperBound])
        } else {
            headSlice = html
        }

        var metaByKey: [String: String] = [:]
        if let metaRegex = try? NSRegularExpression(pattern: "<meta\\b[^>]*>", options: [.caseInsensitive, .dotMatchesLineSeparators]) {
            let nsHead = headSlice as NSString
            let matches = metaRegex.matches(in: headSlice, range: NSRange(location: 0, length: nsHead.length))
            for match in matches {
                let tag = nsHead.substring(with: match.range)
                let attrs = extractHTMLAttributes(from: tag)
                let key = (attrs["property"] ?? attrs["name"])?.lowercased()
                if let key, let rawContent = attrs["content"] {
                    let cleaned = cleanText(decodeHTMLEntities(rawContent))
                    if !cleaned.isEmpty, metaByKey[key] == nil {
                        metaByKey[key] = cleaned
                    }
                }
            }
        }

        var title = metaByKey["og:title"] ?? metaByKey["twitter:title"]
        if title == nil,
           let titleRegex = try? NSRegularExpression(pattern: "<title\\b[^>]*>(.*?)</title>", options: [.caseInsensitive, .dotMatchesLineSeparators]) {
            let nsHead = headSlice as NSString
            if let match = titleRegex.firstMatch(in: headSlice, range: NSRange(location: 0, length: nsHead.length)),
               match.numberOfRanges >= 2 {
                let raw = nsHead.substring(with: match.range(at: 1))
                let cleaned = cleanText(decodeHTMLEntities(raw))
                if !cleaned.isEmpty {
                    title = cleaned
                }
            }
        }

        let rawDescription = metaByKey["og:description"]
            ?? metaByKey["twitter:description"]
            ?? metaByKey["description"]
        let description = rawDescription.map { desc -> String in
            if desc.count > 260 {
                let idx = desc.index(desc.startIndex, offsetBy: 260)
                return String(desc[..<idx]) + "…"
            }
            return desc
        }

        var imageURL: URL?
        if let rawImage = metaByKey["og:image"] ?? metaByKey["og:image:secure_url"] ?? metaByKey["twitter:image"] {
            if let resolved = URL(string: rawImage, relativeTo: baseURL)?.absoluteURL,
               let scheme = resolved.scheme?.lowercased(),
               scheme == "http" || scheme == "https" {
                imageURL = resolved
            }
        }

        return ParsedHTMLOpenGraph(title: title, description: description, imageURL: imageURL)
    }

    private static func extractHTMLAttributes(from tag: String) -> [String: String] {
        // Matches key="value", key='value', or key=unquoted
        guard let regex = try? NSRegularExpression(
            pattern: "([a-zA-Z0-9_:-]+)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s\"'=<>`]+))",
            options: [.dotMatchesLineSeparators]
        ) else {
            return [:]
        }
        let nsTag = tag as NSString
        var result: [String: String] = [:]
        for match in regex.matches(in: tag, range: NSRange(location: 0, length: nsTag.length)) {
            let key = nsTag.substring(with: match.range(at: 1)).lowercased()
            let valRange: NSRange
            if match.range(at: 2).location != NSNotFound {
                valRange = match.range(at: 2)
            } else if match.range(at: 3).location != NSNotFound {
                valRange = match.range(at: 3)
            } else if match.range(at: 4).location != NSNotFound {
                valRange = match.range(at: 4)
            } else {
                continue
            }
            result[key] = nsTag.substring(with: valRange)
        }
        return result
    }

    private static func decodeHTMLEntities(_ input: String) -> String {
        guard input.contains("&") else { return input }
        var output = input
        // Decode numeric entities &#NNN; and &#xHHH;
        if let regex = try? NSRegularExpression(pattern: "&#(x[0-9a-fA-F]+|[0-9]+);", options: []) {
            let ns = output as NSString
            let matches = regex.matches(in: output, range: NSRange(location: 0, length: ns.length))
            for match in matches.reversed() {
                let codeStr = ns.substring(with: match.range(at: 1))
                let codePoint: UInt32?
                if codeStr.hasPrefix("x") || codeStr.hasPrefix("X") {
                    codePoint = UInt32(codeStr.dropFirst(), radix: 16)
                } else {
                    codePoint = UInt32(codeStr, radix: 10)
                }
                if let cp = codePoint, let scalar = UnicodeScalar(cp) {
                    output = (output as NSString).replacingCharacters(in: match.range, with: String(scalar))
                }
            }
        }
        let named: [(String, String)] = [
            ("&nbsp;", " "),
            ("&quot;", "\""),
            ("&apos;", "'"),
            ("&#39;", "'"),
            ("&lt;", "<"),
            ("&gt;", ">"),
            ("&mdash;", "—"),
            ("&ndash;", "–"),
            ("&hellip;", "…"),
            ("&amp;", "&")
        ]
        for (entity, replacement) in named {
            output = output.replacingOccurrences(of: entity, with: replacement)
        }
        return output
    }

    private static func cleanText(_ input: String) -> String {
        input
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// Returns true if the URL should not be fetched automatically (private network, embedded credentials, or sensitive/one-time tokens).
    public static func shouldSkipURL(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased(), !host.isEmpty else { return true }
        if shouldSkipHost(host) {
            return true
        }
        if url.user != nil || url.password != nil {
            return true
        }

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
        if !lower.contains(".") && !lower.contains(":") {
            return true
        }
        let privateSuffixes = [".localhost", ".local", ".internal", ".lan", ".home", ".corp", ".intranet", ".localdomain"]
        if privateSuffixes.contains(where: { lower.hasSuffix($0) }) {
            return true
        }
        let octets = lower.split(separator: ".").compactMap { Int($0) }
        if octets.count == 4 && octets.allSatisfy({ (0...255).contains($0) }) {
            let a = octets[0], b = octets[1]
            if a == 127 || a == 10 || a == 0 { return true }
            if a == 192 && b == 168 { return true }
            if a == 169 && b == 254 { return true }
            if a == 172 && (16...31).contains(b) { return true }
            if a == 100 && (64...127).contains(b) { return true }
        }
        if lower.hasPrefix("fe80:") || lower.hasPrefix("fc") || lower.hasPrefix("fd") {
            if lower.contains(":") { return true }
        }
        return false
    }

    /// Downscales any fetched icon/OG image cleanly using thread-safe CoreGraphics.
    private static func renderCompactPNG(from image: NSImage, maxDimension: Int, forceSquare: Bool) -> Data? {
        var rect = CGRect(x: 0, y: 0, width: maxDimension, height: maxDimension)
        guard let cgImage = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else {
            return nil
        }

        let srcW = CGFloat(max(1, cgImage.width))
        let srcH = CGFloat(max(1, cgImage.height))
        let limit = CGFloat(maxDimension)
        let scale = min(1.0, min(limit / srcW, limit / srcH))

        let outW: Int
        let outH: Int
        let drawRect: CGRect
        if forceSquare {
            outW = maxDimension
            outH = maxDimension
            let fitScale = min(limit / srcW, limit / srcH)
            let drawW = srcW * fitScale
            let drawH = srcH * fitScale
            drawRect = CGRect(x: (limit - drawW) / 2, y: (limit - drawH) / 2, width: drawW, height: drawH)
        } else {
            outW = max(1, Int(round(srcW * scale)))
            outH = max(1, Int(round(srcH * scale)))
            drawRect = CGRect(x: 0, y: 0, width: CGFloat(outW), height: CGFloat(outH))
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: outW * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        ctx.interpolationQuality = .high
        ctx.draw(cgImage, in: drawRect)

        guard let outCG = ctx.makeImage() else { return nil }
        let rep = NSBitmapImageRep(cgImage: outCG)
        return rep.representation(using: .png, properties: [:])
    }
}
