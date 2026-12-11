import Foundation

public enum ClipKind: String, Codable, CaseIterable, Sendable {
    case text
    case richText
    case code
    case link
    case color
    case image
    case file

    public var displayName: String {
        switch self {
        case .text: return "文本"
        case .richText: return "富文本"
        case .code: return "代码"
        case .link: return "链接"
        case .color: return "颜色"
        case .image: return "图片"
        case .file: return "文件"
        }
    }

    public var symbolName: String {
        switch self {
        case .text: return "doc.plaintext"
        case .richText: return "doc.richtext"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .link: return "link"
        case .color: return "paintpalette"
        case .image: return "photo"
        case .file: return "doc.on.doc"
        }
    }

    public var defaultAccentHex: String {
        switch self {
        case .text: return "#4F8EF7"
        case .richText: return "#7C5CFF"
        case .code: return "#0EA5E9"
        case .link: return "#2563EB"
        case .color: return "#EC4899"
        case .image: return "#10B981"
        case .file: return "#F59E0B"
        }
    }
}

public struct FileEntry: Codable, Hashable, Sendable {
    public let path: String
    public let name: String
    public let fileSize: Int64?
    public let uti: String?
    public let isDirectory: Bool

    public init(path: String, name: String, fileSize: Int64?, uti: String?, isDirectory: Bool) {
        self.path = path
        self.name = name
        self.fileSize = fileSize
        self.uti = uti
        self.isDirectory = isDirectory
    }

    public var existsOnDisk: Bool {
        FileManager.default.fileExists(atPath: path)
    }
}

public struct Pinboard: Identifiable, Hashable, Codable, Sendable {
    public let id: Int64
    public var name: String
    public var colorHex: String
    public var sortOrder: Int
    public let createdAt: Date

    public init(id: Int64, name: String, colorHex: String, sortOrder: Int, createdAt: Date) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
        self.sortOrder = sortOrder
        self.createdAt = createdAt
    }
}

public struct ClipDraft: Sendable {
    public var kind: ClipKind
    public var contentHash: String
    public var previewText: String
    public var searchableText: String
    public var plainTextInline: String?
    public var plainTextBlob: String?
    public var rtfBlob: String?
    public var htmlBlob: String?
    public var imageBlob: String?
    public var thumbnailBlob: String?
    public var fileEntries: [FileEntry]
    public var characterCount: Int
    public var byteSize: Int64
    public var imageWidth: Int?
    public var imageHeight: Int?
    public var colorHex: String?
    public var linkHost: String?
    public var customTitle: String?
    public var linkTitle: String?
    public var linkDescription: String?
    public var linkFaviconBlob: String?
    public var linkImageBlob: String?
    public var sourceAppBundleID: String?
    public var sourceAppName: String?
    public var sourceAppColorHex: String?
    public var createdAt: Date

    public init(
        kind: ClipKind,
        contentHash: String,
        previewText: String,
        searchableText: String,
        plainTextInline: String? = nil,
        plainTextBlob: String? = nil,
        rtfBlob: String? = nil,
        htmlBlob: String? = nil,
        imageBlob: String? = nil,
        thumbnailBlob: String? = nil,
        fileEntries: [FileEntry] = [],
        characterCount: Int = 0,
        byteSize: Int64 = 0,
        imageWidth: Int? = nil,
        imageHeight: Int? = nil,
        colorHex: String? = nil,
        linkHost: String? = nil,
        customTitle: String? = nil,
        linkTitle: String? = nil,
        linkDescription: String? = nil,
        linkFaviconBlob: String? = nil,
        linkImageBlob: String? = nil,
        sourceAppBundleID: String? = nil,
        sourceAppName: String? = nil,
        sourceAppColorHex: String? = nil,
        createdAt: Date = Date()
    ) {
        self.kind = kind
        self.contentHash = contentHash
        self.previewText = previewText
        self.searchableText = searchableText
        self.plainTextInline = plainTextInline
        self.plainTextBlob = plainTextBlob
        self.rtfBlob = rtfBlob
        self.htmlBlob = htmlBlob
        self.imageBlob = imageBlob
        self.thumbnailBlob = thumbnailBlob
        self.fileEntries = fileEntries
        self.characterCount = characterCount
        self.byteSize = byteSize
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.colorHex = colorHex
        self.linkHost = linkHost
        self.customTitle = customTitle
        self.linkTitle = linkTitle
        self.linkDescription = linkDescription
        self.linkFaviconBlob = linkFaviconBlob
        self.linkImageBlob = linkImageBlob
        self.sourceAppBundleID = sourceAppBundleID
        self.sourceAppName = sourceAppName
        self.sourceAppColorHex = sourceAppColorHex
        self.createdAt = createdAt
    }
}

public struct ClipItem: Identifiable, Hashable, Sendable {
    public let id: Int64
    public let kind: ClipKind
    public let contentHash: String
    public let previewText: String
    public let plainTextInline: String?
    public let plainTextBlob: String?
    public let rtfBlob: String?
    public let htmlBlob: String?
    public let imageBlob: String?
    public let thumbnailBlob: String?
    public let fileEntries: [FileEntry]
    public let characterCount: Int
    public let byteSize: Int64
    public let imageWidth: Int?
    public let imageHeight: Int?
    public let colorHex: String?
    public let linkHost: String?
    public var customTitle: String?
    public var linkTitle: String?
    public var linkDescription: String?
    public var linkFaviconBlob: String?
    public var linkImageBlob: String?
    public let sourceAppBundleID: String?
    public let sourceAppName: String?
    public let sourceAppColorHex: String?
    public var pinboardID: Int64?
    public let createdAt: Date
    public let updatedAt: Date

    public init(
        id: Int64,
        kind: ClipKind,
        contentHash: String,
        previewText: String,
        plainTextInline: String?,
        plainTextBlob: String?,
        rtfBlob: String?,
        htmlBlob: String?,
        imageBlob: String?,
        thumbnailBlob: String?,
        fileEntries: [FileEntry],
        characterCount: Int,
        byteSize: Int64,
        imageWidth: Int?,
        imageHeight: Int?,
        colorHex: String?,
        linkHost: String?,
        customTitle: String? = nil,
        linkTitle: String? = nil,
        linkDescription: String? = nil,
        linkFaviconBlob: String? = nil,
        linkImageBlob: String? = nil,
        sourceAppBundleID: String?,
        sourceAppName: String?,
        sourceAppColorHex: String?,
        pinboardID: Int64?,
        createdAt: Date,
        updatedAt: Date
    ) {
        self.id = id
        self.kind = kind
        self.contentHash = contentHash
        self.previewText = previewText
        self.plainTextInline = plainTextInline
        self.plainTextBlob = plainTextBlob
        self.rtfBlob = rtfBlob
        self.htmlBlob = htmlBlob
        self.imageBlob = imageBlob
        self.thumbnailBlob = thumbnailBlob
        self.fileEntries = fileEntries
        self.characterCount = characterCount
        self.byteSize = byteSize
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.colorHex = colorHex
        self.linkHost = linkHost
        self.customTitle = customTitle
        self.linkTitle = linkTitle
        self.linkDescription = linkDescription
        self.linkFaviconBlob = linkFaviconBlob
        self.linkImageBlob = linkImageBlob
        self.sourceAppBundleID = sourceAppBundleID
        self.sourceAppName = sourceAppName
        self.sourceAppColorHex = sourceAppColorHex
        self.pinboardID = pinboardID
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var hasRichPayload: Bool {
        rtfBlob != nil || htmlBlob != nil
    }

    public var allBlobPaths: [String] {
        [plainTextBlob, rtfBlob, htmlBlob, imageBlob, thumbnailBlob, linkFaviconBlob, linkImageBlob].compactMap { $0 }
    }

    public var accentColorHex: String {
        if kind == .color, let hex = colorHex {
            return hex
        }
        return sourceAppColorHex ?? kind.defaultAccentHex
    }

    public func relativeDateText(now: Date = Date()) -> String {
        let delta = now.timeIntervalSince(updatedAt)
        if delta < 45 {
            return "刚刚"
        }
        if delta < 3600 {
            let mins = max(1, Int(delta / 60))
            return "\(mins) 分钟前"
        }
        let calendar = Calendar.current
        if calendar.isDateInToday(updatedAt) {
            return "今天 \(Self.timeFormatter.string(from: updatedAt))"
        }
        if calendar.isDateInYesterday(updatedAt) {
            return "昨天 \(Self.timeFormatter.string(from: updatedAt))"
        }
        if calendar.component(.year, from: updatedAt) == calendar.component(.year, from: now) {
            return Self.monthDayTimeFormatter.string(from: updatedAt)
        }
        return Self.yearMonthDayFormatter.string(from: updatedAt)
    }

    public var exactDateText: String {
        Self.exactFormatter.string(from: updatedAt)
    }

    public var metaFooterText: String {
        switch kind {
        case .image:
            let dims: String
            if let w = imageWidth, let h = imageHeight {
                dims = "\(w) × \(h)"
            } else {
                dims = "图片"
            }
            if byteSize > 0 {
                return "\(dims) · \(Self.formatBytes(byteSize))"
            }
            return dims
        case .file:
            let count = fileEntries.count
            let totalBytes = fileEntries.compactMap(\.fileSize).reduce(0, +)
            if count > 1 {
                if totalBytes > 0 {
                    return "\(count) 个文件 · \(Self.formatBytes(totalBytes))"
                }
                return "\(count) 个文件"
            }
            if let first = fileEntries.first {
                if first.isDirectory {
                    return "文件夹"
                }
                if let size = first.fileSize {
                    return Self.formatBytes(size)
                }
            }
            return "文件"
        case .link:
            return linkHost ?? "链接"
        case .color:
            return colorHex ?? previewText
        case .richText:
            return "富文本 · \(Self.formatCharCount(characterCount))"
        case .code:
            return "代码 · \(Self.formatCharCount(characterCount))"
        case .text:
            return Self.formatCharCount(characterCount)
        }
    }

    private static let byteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useBytes, .useKB, .useMB, .useGB]
        return formatter
    }()

    public static func formatBytes(_ bytes: Int64) -> String {
        byteFormatter.string(fromByteCount: bytes)
    }

    public static func formatCharCount(_ count: Int) -> String {
        if count >= 10_000 {
            let wan = Double(count) / 10_000.0
            return String(format: "%.1f 万字符", wan)
        }
        return "\(count) 字符"
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    private static let monthDayTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM/dd HH:mm"
        return f
    }()

    private static let yearMonthDayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy/MM/dd"
        return f
    }()

    private static let exactFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()
}
