import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

public final class BlobStorage: @unchecked Sendable {
    public let baseDirectory: URL
    private let fileManager = FileManager.default
    private let thumbnailCache = NSCache<NSString, NSImage>()

    public init(baseDirectory: URL? = nil) throws {
        if let baseDirectory {
            self.baseDirectory = baseDirectory
        } else {
            let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            self.baseDirectory = appSupport
                .appendingPathComponent("OpenPaste", isDirectory: true)
                .appendingPathComponent("blobs", isDirectory: true)
        }
        try fileManager.createDirectory(at: self.baseDirectory, withIntermediateDirectories: true)
        thumbnailCache.countLimit = 250
        thumbnailCache.totalCostLimit = 64 * 1024 * 1024
    }

    public func saveData(_ data: Data, ext: String) throws -> String {
        let cleanExt = ext.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let filename = "\(UUID().uuidString).\(cleanExt.isEmpty ? "bin" : cleanExt)"
        let targetURL = baseDirectory.appendingPathComponent(filename)
        try data.write(to: targetURL, options: .atomic)
        return filename
    }

    public func saveText(_ text: String, ext: String = "txt") throws -> String {
        guard let data = text.data(using: .utf8) else {
            throw NSError(domain: "OpenPaste.BlobStorage", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to encode UTF-8 text"])
        }
        return try saveData(data, ext: ext)
    }

    public func url(for relativePath: String) -> URL {
        baseDirectory.appendingPathComponent(relativePath)
    }

    public func loadData(relativePath: String) -> Data? {
        try? Data(contentsOf: url(for: relativePath))
    }

    public func loadText(relativePath: String) -> String? {
        guard let data = loadData(relativePath: relativePath) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func loadFullPlainText(for item: ClipItem) -> String {
        if let inline = item.plainTextInline {
            return inline
        }
        if let blob = item.plainTextBlob, let text = loadText(relativePath: blob) {
            return text
        }
        return item.previewText
    }

    /// Pure in-memory O(1) cache lookup with zero disk I/O — safe to call from SwiftUI `body`.
    public func cachedThumbnailIfLoaded(relativePath: String) -> NSImage? {
        thumbnailCache.object(forKey: relativePath as NSString)
    }

    public func loadCachedThumbnail(relativePath: String) -> NSImage? {
        let key = relativePath as NSString
        if let cached = thumbnailCache.object(forKey: key) {
            return cached
        }
        guard let data = loadData(relativePath: relativePath),
              let image = NSImage(data: data) else {
            return nil
        }
        thumbnailCache.setObject(image, forKey: key, cost: data.count)
        return image
    }

    public func delete(relativePaths: [String]) {
        for path in relativePaths where !path.isEmpty {
            thumbnailCache.removeObject(forKey: path as NSString)
            let fileURL = url(for: path)
            try? fileManager.removeItem(at: fileURL)
        }
    }

    public func deleteAll() {
        thumbnailCache.removeAllObjects()
        guard let contents = try? fileManager.contentsOfDirectory(at: baseDirectory, includingPropertiesForKeys: nil) else {
            return
        }
        for fileURL in contents {
            try? fileManager.removeItem(at: fileURL)
        }
    }

    public func totalDiskUsageBytes() -> Int64 {
        guard let contents = try? fileManager.contentsOfDirectory(
            at: baseDirectory,
            includingPropertiesForKeys: [.fileSizeKey]
        ) else {
            return 0
        }
        var total: Int64 = 0
        for fileURL in contents {
            if let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    /// Generates an efficient downsampled thumbnail directly via ImageIO without decoding the full bitmap into AppKit memory.
    public static func makeImageThumbnail(
        from imageData: Data,
        maxDimension: Int = 520
    ) -> (thumbnailData: Data, width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(imageData as CFData, nil) else {
            return nil
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = (properties?[kCGImagePropertyPixelWidth] as? Int) ?? 0
        let height = (properties?[kCGImagePropertyPixelHeight] as? Int) ?? 0

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxDimension
        ]

        guard let cgThumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }

        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            mutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(destination, cgThumb, nil)
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }

        let finalWidth = width > 0 ? width : cgThumb.width
        let finalHeight = height > 0 ? height : cgThumb.height
        return (mutableData as Data, finalWidth, finalHeight)
    }
}
