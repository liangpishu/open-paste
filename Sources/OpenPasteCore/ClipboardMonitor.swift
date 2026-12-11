import AppKit
import Foundation
import QuickLookThumbnailing
import UniformTypeIdentifiers

public final class ClipboardMonitor: @unchecked Sendable {
    private let database: DatabaseManager
    private let blobStorage: BlobStorage
    private let settings: SettingsStore
    private let pasteboard: NSPasteboard

    private let processingQueue = DispatchQueue(label: "com.openpaste.clipboard.processing", qos: .utility)
    private var timer: Timer?
    private var sleepObservers: [NSObjectProtocol] = []
    private var isStarted: Bool = false
    private var isSystemAsleep: Bool = false
    private var lastChangeCount: Int
    private var suppressUntil: Date = .distantPast
    private var isPaused: Bool = false

    public var onClipCaptured: ((ClipItem) -> Void)?
    public var onThumbnailUpdated: ((Int64, String) -> Void)?
    public var onLinkMetadataUpdated: ((Int64) -> Void)?
    public var onClipSkipped: ((String) -> Void)?

    /// Standard pasteboard privacy & transient marker types (nspasteboard.org convention).
    private static let concealedTypes: Set<NSPasteboard.PasteboardType> = [
        NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"),
        NSPasteboard.PasteboardType("org.nspasteboard.TransientType"),
        NSPasteboard.PasteboardType("com.agilebits.onepassword"),
        NSPasteboard.PasteboardType("de.petermaurer.TransientPasteboardType")
    ]

    public init(
        database: DatabaseManager,
        blobStorage: BlobStorage,
        settings: SettingsStore,
        pasteboard: NSPasteboard = .general
    ) {
        self.database = database
        self.blobStorage = blobStorage
        self.settings = settings
        self.pasteboard = pasteboard
        self.lastChangeCount = pasteboard.changeCount
    }

    deinit {
        stop()
    }

    public func start() {
        stop()
        isStarted = true
        isSystemAsleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
        lastChangeCount = pasteboard.changeCount
        installSleepObservers()
        if !isSystemAsleep && !isPaused {
            startPollingTimer()
        }
    }

    public func stop() {
        isStarted = false
        stopPollingTimer()
        removeSleepObservers()
    }

    private func startPollingTimer() {
        stopPollingTimer()
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            self?.pollPasteboard()
        }
        // Allow macOS timer coalescing to reduce idle power wakeups
        timer.tolerance = 0.08
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopPollingTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func installSleepObservers() {
        removeSleepObservers()
        let nc = NSWorkspace.shared.notificationCenter
        let sleepNames: [NSNotification.Name] = [
            NSWorkspace.willSleepNotification,
            NSWorkspace.screensDidSleepNotification
        ]
        let wakeNames: [NSNotification.Name] = [
            NSWorkspace.didWakeNotification,
            NSWorkspace.screensDidWakeNotification
        ]
        for name in sleepNames {
            let obs = nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                guard let self, self.isStarted else { return }
                self.isSystemAsleep = true
                self.stopPollingTimer()
            }
            sleepObservers.append(obs)
        }
        for name in wakeNames {
            let obs = nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                guard let self, self.isStarted, self.isSystemAsleep else { return }
                self.isSystemAsleep = false
                if !self.isPaused && self.timer == nil {
                    self.lastChangeCount = self.pasteboard.changeCount
                    self.startPollingTimer()
                }
            }
            sleepObservers.append(obs)
        }
    }

    private func removeSleepObservers() {
        let nc = NSWorkspace.shared.notificationCenter
        for obs in sleepObservers {
            nc.removeObserver(obs)
        }
        sleepObservers.removeAll()
    }

    public func setPaused(_ paused: Bool) {
        isPaused = paused
        if paused {
            stopPollingTimer()
        } else {
            lastChangeCount = pasteboard.changeCount
            if isStarted && !isSystemAsleep && timer == nil {
                startPollingTimer()
            }
        }
    }

    /// Prevents the monitor from re-capturing clipboard content written by OpenPaste itself.
    public func markInternalWrite() {
        lastChangeCount = pasteboard.changeCount
        suppressUntil = Date().addingTimeInterval(0.6)
    }

    private func pollPasteboard() {
        let currentCount = pasteboard.changeCount
        guard currentCount != lastChangeCount else { return }
        lastChangeCount = currentCount

        if isPaused || Date() < suppressUntil {
            return
        }

        // Check concealed / transient privacy markers immediately on the snapshot
        let types = Set(pasteboard.types ?? [])
        if !types.isDisjoint(with: Self.concealedTypes) {
            return
        }

        // Capture source app metadata on main thread while it is still frontmost
        let frontApp = NSWorkspace.shared.frontmostApplication
        let bundleID = frontApp?.bundleIdentifier
        let appName = frontApp?.localizedName

        if let bundleID {
            if bundleID == Bundle.main.bundleIdentifier {
                return
            }
            if settings.ignoredBundleIDs.contains(bundleID) {
                return
            }
        }

        // Resolve app accent color on the main thread (cached O(1) per bundleID) so AppKit is never called off-main
        let appColorHex = AppColorExtractor.shared.accentColorHex(forBundleID: bundleID)

        // Snapshot raw pasteboard data quickly so the user can copy again without race conditions
        let snapshot = captureSnapshot(bundleID: bundleID, appName: appName, appColorHex: appColorHex)
        guard let snapshot else { return }

        processingQueue.async { [weak self] in
            self?.processSnapshot(snapshot)
        }
    }

    private struct PasteboardSnapshot: Sendable {
        let bundleID: String?
        let appName: String?
        let appColorHex: String?
        let fileURLs: [URL]
        let plainText: String?
        let rtfData: Data?
        let htmlData: Data?
        let imageData: Data?
        let imageExt: String?
        let capturedAt: Date
    }

    private func captureSnapshot(bundleID: String?, appName: String?, appColorHex: String?) -> PasteboardSnapshot? {
        // 1. Files copied from Finder / apps (resolves file:///.file/id=... reference URLs cleanly)
        var fileURLs: [URL] = []
        if let urls = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] {
            fileURLs = urls.map(\.standardizedFileURL)
        } else if let items = pasteboard.pasteboardItems {
            for item in items {
                if let urlString = item.string(forType: .fileURL),
                   let url = URL(string: urlString),
                   url.isFileURL {
                    fileURLs.append(url.standardizedFileURL)
                }
            }
        }

        // 2. Text / Rich Text
        let plainText = pasteboard.string(forType: .string)
        let rtfData = pasteboard.data(forType: .rtf)
        let htmlData = pasteboard.data(forType: .html)

        // 3. Images — always inspect image payloads even if a screenshot tool also attached a temp file URL.
        // Prefer compressed PNG/JPEG over huge raw Retina TIFFs.
        var imageData: Data?
        var imageExt: String?
        if let png = pasteboard.data(forType: .png), !png.isEmpty {
            imageData = png
            imageExt = "png"
        } else if let jpg = pasteboard.data(forType: NSPasteboard.PasteboardType("public.jpeg")), !jpg.isEmpty {
            imageData = jpg
            imageExt = "jpg"
        } else if let tiff = pasteboard.data(forType: .tiff), !tiff.isEmpty {
            imageData = tiff
            imageExt = "tiff"
        } else if let heic = pasteboard.data(forType: NSPasteboard.PasteboardType("public.heic")), !heic.isEmpty {
            imageData = heic
            imageExt = "heic"
        } else if fileURLs.isEmpty, let nsImage = NSImage(pasteboard: pasteboard),
                  let tiff = nsImage.tiffRepresentation, !tiff.isEmpty {
            imageData = tiff
            imageExt = "tiff"
        }

        if fileURLs.isEmpty && plainText == nil && rtfData == nil && htmlData == nil && imageData == nil {
            return nil
        }

        return PasteboardSnapshot(
            bundleID: bundleID,
            appName: appName,
            appColorHex: appColorHex,
            fileURLs: fileURLs,
            plainText: plainText,
            rtfData: rtfData,
            htmlData: htmlData,
            imageData: imageData,
            imageExt: imageExt,
            capturedAt: Date()
        )
    }

    private func processSnapshot(_ snapshot: PasteboardSnapshot) {
        let appColorHex = snapshot.appColorHex
        let maxHistory = settings.maxHistoryCount

        do {
            // Case A: File URLs — if a screenshot tool (like WeCom/WeChat) put BOTH raw image bytes AND a single
            // temporary image file URL (e.g. inside Caches/Temporary/WeCom), store it as a real image clip so it
            // stays previewable & pasteable even after the temp file disappears.
            if !snapshot.fileURLs.isEmpty {
                let isTempScreenshotWithImage = snapshot.imageData != nil
                    && snapshot.fileURLs.count == 1
                    && looksLikeSingleImageFilename(snapshot.fileURLs[0].lastPathComponent)
                if !isTempScreenshotWithImage {
                    try handleFiles(snapshot, appColorHex: appColorHex, maxHistory: maxHistory)
                    return
                }
            }

            // Case B: Image vs Text disambiguation
            // Strip invisible attachment placeholder U+FFFC (￼) that WeCom/WeChat/Notes attach alongside images.
            let cleanedText = (snapshot.plainText ?? "")
                .replacingOccurrences(of: "\u{FFFC}", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)

            let preferImage = snapshot.imageData != nil && (
                cleanedText.isEmpty ||
                looksLikeSingleImageFilename(cleanedText)
            )

            if preferImage, let imageData = snapshot.imageData {
                try handleImage(
                    imageData: imageData,
                    ext: snapshot.imageExt ?? "png",
                    snapshot: snapshot,
                    appColorHex: appColorHex,
                    maxHistory: maxHistory
                )
                return
            }

            // Case C: Text / Rich Text / Link / Color / Code
            if !cleanedText.isEmpty || snapshot.rtfData != nil || snapshot.htmlData != nil {
                try handleText(snapshot, appColorHex: appColorHex, maxHistory: maxHistory)
                return
            }

            // Fallback: Image if somehow plain text failed
            if let imageData = snapshot.imageData {
                try handleImage(
                    imageData: imageData,
                    ext: snapshot.imageExt ?? "png",
                    snapshot: snapshot,
                    appColorHex: appColorHex,
                    maxHistory: maxHistory
                )
            }
        } catch {
            notifySkipped("剪贴板内容保存失败：\(error.localizedDescription)")
        }
    }

    private func notifySkipped(_ reason: String) {
        DispatchQueue.main.async { [weak self] in
            self?.onClipSkipped?(reason)
        }
    }

    private func handleFiles(_ snapshot: PasteboardSnapshot, appColorHex: String?, maxHistory: Int) throws {
        let paths = snapshot.fileURLs.map(\.path)
        let hash = ContentClassifier.sha256Hex("files:\(paths.joined(separator: "\n"))")

        if let existing = try database.touchIfExists(
            contentHash: hash,
            sourceAppBundleID: snapshot.bundleID,
            sourceAppName: snapshot.appName,
            sourceAppColorHex: appColorHex,
            timestamp: snapshot.capturedAt
        ) {
            DispatchQueue.main.async { [weak self] in
                self?.onClipCaptured?(existing)
            }
            return
        }

        let fm = FileManager.default
        var entries: [FileEntry] = []
        var totalSize: Int64 = 0

        for url in snapshot.fileURLs {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey, .contentTypeKey])
            let isDir = values?.isDirectory ?? false
            let size = isDir ? nil : values?.fileSize.map { Int64($0) }
            if let size { totalSize += size }
            let uti = values?.contentType?.identifier
            let name = fm.displayName(atPath: url.path)
            entries.append(FileEntry(
                path: url.path,
                name: name.isEmpty ? url.lastPathComponent : name,
                fileSize: size,
                uti: uti,
                isDirectory: isDir
            ))
        }

        let preview = entries.map(\.name).joined(separator: "\n")
        let draft = ClipDraft(
            kind: .file,
            contentHash: hash,
            previewText: ContentClassifier.makePreviewText(from: preview),
            searchableText: ContentClassifier.makeSearchableText(from: paths.joined(separator: "\n")),
            fileEntries: entries,
            characterCount: preview.count,
            byteSize: totalSize,
            sourceAppBundleID: snapshot.bundleID,
            sourceAppName: snapshot.appName,
            sourceAppColorHex: appColorHex,
            createdAt: snapshot.capturedAt
        )

        let (inserted, pruned) = try database.insertClip(draft, maxHistoryCount: maxHistory)
        blobStorage.delete(relativePaths: pruned)

        DispatchQueue.main.async { [weak self] in
            self?.onClipCaptured?(inserted)
        }

        // Generate QuickLook thumbnail asynchronously for the first file
        if let firstURL = snapshot.fileURLs.first {
            generateQuickLookThumbnail(for: firstURL, clipID: inserted.id)
        }
    }

    private func handleImage(
        imageData: Data,
        ext: String,
        snapshot: PasteboardSnapshot,
        appColorHex: String?,
        maxHistory: Int
    ) throws {
        // Allow up to 200 MB raw uncompressed Retina TIFF before converting to compact PNG
        let rawInputLimit = ext == "tiff" ? max(settings.maxImageBytes * 4, 200 * 1024 * 1024) : settings.maxImageBytes
        guard imageData.count <= rawInputLimit else {
            notifySkipped("图片体积过大（\(ClipItem.formatBytes(Int64(imageData.count)))），未收录到剪贴板历史")
            return
        }

        // Convert raw TIFF screenshots (often 50-80 MB on 5K displays) to PNG before checking final size & storing
        var payloadToStore = imageData
        var finalExt = ext
        if ext == "tiff", let rep = NSBitmapImageRep(data: imageData),
           let pngData = rep.representation(using: .png, properties: [:]) {
            payloadToStore = pngData
            finalExt = "png"
        }

        guard payloadToStore.count <= settings.maxImageBytes else {
            notifySkipped("图片超过 \(ClipItem.formatBytes(Int64(settings.maxImageBytes))) 上限，未收录到剪贴板历史")
            return
        }

        let hash = ContentClassifier.sha256Hex(payloadToStore)
        if let existing = try database.touchIfExists(
            contentHash: hash,
            sourceAppBundleID: snapshot.bundleID,
            sourceAppName: snapshot.appName,
            sourceAppColorHex: appColorHex,
            timestamp: snapshot.capturedAt
        ) {
            DispatchQueue.main.async { [weak self] in
                self?.onClipCaptured?(existing)
            }
            return
        }

        let imageBlob = try blobStorage.saveData(payloadToStore, ext: finalExt)
        var thumbBlob: String?
        var width: Int?
        var height: Int?

        if let thumbResult = BlobStorage.makeImageThumbnail(from: payloadToStore, maxDimension: 520) {
            thumbBlob = try blobStorage.saveData(thumbResult.thumbnailData, ext: "png")
            width = thumbResult.width
            height = thumbResult.height
        }

        let dimLabel = (width != nil && height != nil) ? "\(width!) × \(height!) 图片" : "图片"
        let draft = ClipDraft(
            kind: .image,
            contentHash: hash,
            previewText: dimLabel,
            searchableText: "\(dimLabel) \(snapshot.appName ?? "")",
            imageBlob: imageBlob,
            thumbnailBlob: thumbBlob,
            byteSize: Int64(payloadToStore.count),
            imageWidth: width,
            imageHeight: height,
            sourceAppBundleID: snapshot.bundleID,
            sourceAppName: snapshot.appName,
            sourceAppColorHex: appColorHex,
            createdAt: snapshot.capturedAt
        )

        let (inserted, pruned) = try database.insertClip(draft, maxHistoryCount: maxHistory)
        blobStorage.delete(relativePaths: pruned)

        DispatchQueue.main.async { [weak self] in
            self?.onClipCaptured?(inserted)
        }
    }

    private func handleText(_ snapshot: PasteboardSnapshot, appColorHex: String?, maxHistory: Int) throws {
        var plainText = snapshot.plainText ?? ""
        if plainText.isEmpty, let rtf = snapshot.rtfData,
           let attr = try? NSAttributedString(data: rtf, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil) {
            plainText = attr.string
        }
        guard !plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }

        let textByteCount = plainText.utf8.count
        guard textByteCount <= settings.maxTextBytes else {
            notifySkipped("文本过大（\(ClipItem.formatBytes(Int64(textByteCount)))，上限 \(ClipItem.formatBytes(Int64(settings.maxTextBytes)))），未收录到剪贴板历史")
            return
        }

        let hasRich = (snapshot.rtfData != nil && !(snapshot.rtfData?.isEmpty ?? true))
            || (snapshot.htmlData != nil && !(snapshot.htmlData?.isEmpty ?? true))

        let classification = ContentClassifier.classifyText(plainText, hasRichPayload: hasRich)

        // Hash combines plain text + actual SHA-256 of RTF/HTML content so style/color edits never collide
        let hashInput: String
        if classification.kind == .richText {
            let rtfHash = snapshot.rtfData.map { ContentClassifier.sha256Hex($0) } ?? ""
            let htmlHash = snapshot.htmlData.map { ContentClassifier.sha256Hex($0) } ?? ""
            hashInput = "rich:\(plainText):\(rtfHash):\(htmlHash)"
        } else {
            hashInput = "text:\(plainText)"
        }
        let hash = ContentClassifier.sha256Hex(hashInput)

        if let existing = try database.touchIfExists(
            contentHash: hash,
            sourceAppBundleID: snapshot.bundleID,
            sourceAppName: snapshot.appName,
            sourceAppColorHex: appColorHex,
            timestamp: snapshot.capturedAt
        ) {
            DispatchQueue.main.async { [weak self] in
                self?.onClipCaptured?(existing)
            }
            // Backfill metadata for pre-v1.1 links or links missing OG details
            if existing.kind == .link && settings.fetchLinkMetadata
                && (existing.linkTitle == nil || (existing.linkDescription == nil && existing.linkImageBlob == nil)) {
                fetchAndStoreLinkMetadata(urlString: plainText, clipID: existing.id, allowPrivateOrSensitive: false)
            }
            return
        }

        // Cold/hot separation: offload texts > 32KB to blob file so SQLite stays tiny and fast
        var plainInline: String?
        var plainBlob: String?
        if textByteCount <= ContentClassifier.inlineTextThresholdBytes {
            plainInline = plainText
        } else {
            plainBlob = try blobStorage.saveText(plainText, ext: "txt")
        }

        var rtfBlob: String?
        if let rtf = snapshot.rtfData, !rtf.isEmpty, rtf.count <= settings.maxTextBytes {
            rtfBlob = try blobStorage.saveData(rtf, ext: "rtf")
        }

        var htmlBlob: String?
        if let html = snapshot.htmlData, !html.isEmpty, html.count <= settings.maxTextBytes {
            htmlBlob = try blobStorage.saveData(html, ext: "html")
        }

        let draft = ClipDraft(
            kind: classification.kind,
            contentHash: hash,
            previewText: ContentClassifier.makePreviewText(from: plainText),
            searchableText: ContentClassifier.makeSearchableText(from: plainText),
            plainTextInline: plainInline,
            plainTextBlob: plainBlob,
            rtfBlob: rtfBlob,
            htmlBlob: htmlBlob,
            characterCount: plainText.count,
            byteSize: Int64(textByteCount),
            colorHex: classification.colorHex,
            linkHost: classification.linkHost,
            sourceAppBundleID: snapshot.bundleID,
            sourceAppName: snapshot.appName,
            sourceAppColorHex: appColorHex,
            createdAt: snapshot.capturedAt
        )

        let (inserted, pruned) = try database.insertClip(draft, maxHistoryCount: maxHistory)
        blobStorage.delete(relativePaths: pruned)

        DispatchQueue.main.async { [weak self] in
            self?.onClipCaptured?(inserted)
        }

        if inserted.kind == .link && settings.fetchLinkMetadata {
            fetchAndStoreLinkMetadata(urlString: plainText, clipID: inserted.id, allowPrivateOrSensitive: false)
        }
    }

    /// Manually refreshes link title & favicon for an existing link clip (user-initiated, so intranet links are allowed).
    public func refreshLinkMetadata(for item: ClipItem, completion: ((Bool) -> Void)? = nil) {
        guard item.kind == .link else {
            completion?(false)
            return
        }
        let fullURL = blobStorage.loadFullPlainText(for: item)
        fetchAndStoreLinkMetadata(
            urlString: fullURL,
            clipID: item.id,
            allowPrivateOrSensitive: true,
            completion: completion
        )
    }

    private func fetchAndStoreLinkMetadata(
        urlString: String,
        clipID: Int64,
        allowPrivateOrSensitive: Bool,
        completion: ((Bool) -> Void)? = nil
    ) {
        LinkMetadataFetcher.shared.fetch(urlString: urlString, allowPrivateOrSensitive: allowPrivateOrSensitive) { [weak self] metadata in
            guard let self else { return }
            guard let metadata, metadata.hasAnyMetadata else {
                if let completion {
                    DispatchQueue.main.async { completion(false) }
                }
                return
            }
            self.processingQueue.async {
                var faviconBlob: String?
                if let pngData = metadata.faviconPNGData {
                    faviconBlob = try? self.blobStorage.saveData(pngData, ext: "png")
                }
                var imageBlob: String?
                if let previewPNG = metadata.previewImagePNGData {
                    imageBlob = try? self.blobStorage.saveData(previewPNG, ext: "png")
                }
                let obsoleteBlobs = (try? self.database.updateLinkMetadata(
                    clipID: clipID,
                    linkTitle: metadata.title,
                    linkDescription: metadata.description,
                    faviconBlob: faviconBlob,
                    imageBlob: imageBlob
                )) ?? []
                if !obsoleteBlobs.isEmpty {
                    self.blobStorage.delete(relativePaths: obsoleteBlobs)
                }
                DispatchQueue.main.async {
                    self.onLinkMetadataUpdated?(clipID)
                    completion?(true)
                }
            }
        }
    }

    private func generateQuickLookThumbnail(for fileURL: URL, clipID: Int64) {
        let request = QLThumbnailGenerator.Request(
            fileAt: fileURL,
            size: CGSize(width: 440, height: 320),
            scale: 2.0,
            representationTypes: .thumbnail
        )
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] representation, _ in
            guard let self, let cgImage = representation?.cgImage else { return }
            let rep = NSBitmapImageRep(cgImage: cgImage)
            guard let pngData = rep.representation(using: .png, properties: [:]) else { return }
            self.processingQueue.async {
                if let thumbPath = try? self.blobStorage.saveData(pngData, ext: "png") {
                    try? self.database.updateThumbnailBlob(clipID: clipID, thumbnailBlob: thumbPath)
                    DispatchQueue.main.async {
                        self.onThumbnailUpdated?(clipID, thumbPath)
                    }
                }
            }
        }
    }

    private func looksLikeSingleImageFilename(_ text: String) -> Bool {
        guard !text.contains("\n"), text.count < 180 else { return false }
        let lower = text.lowercased()
        let exts = [".png", ".jpg", ".jpeg", ".gif", ".webp", ".heic", ".tiff", ".bmp"]
        return exts.contains { lower.hasSuffix($0) }
    }
}
