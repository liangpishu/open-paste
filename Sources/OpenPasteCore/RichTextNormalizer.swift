import AppKit
import Foundation

public enum RichTextNormalizer {
    private static let cache: NSCache<NSString, NSAttributedString> = {
        let c = NSCache<NSString, NSAttributedString>()
        c.countLimit = 200
        c.totalCostLimit = 32 * 1024 * 1024
        return c
    }()

    /// Pure in-memory O(1) cache lookup with zero disk I/O — safe to call from SwiftUI `body`.
    public static func cachedPreview(cacheKey: String, isDarkMode: Bool) -> NSAttributedString? {
        let fullKey = "\(cacheKey)-\(isDarkMode ? "dark" : "light")" as NSString
        return cache.object(forKey: fullKey)
    }

    /// Produces a clean, readable NSAttributedString suitable for compact Paste-style cards.
    /// Preserves emphasis (bold/italic/underline/strikethrough/monospace) while clamping font sizes
    /// and fixing low-contrast foreground colors against the active dark/light appearance.
    public static func previewAttributedString(
        rtfData: Data?,
        htmlData: Data?,
        cacheKey: String,
        isDarkMode: Bool,
        maxCharacters: Int = 420
    ) -> NSAttributedString? {
        let fullKey = "\(cacheKey)-\(isDarkMode ? "dark" : "light")" as NSString
        if let cached = cache.object(forKey: fullKey) {
            return cached
        }

        let raw: NSAttributedString?
        if let rtfData, !rtfData.isEmpty {
            raw = try? NSAttributedString(
                data: rtfData,
                options: [.documentType: NSAttributedString.DocumentType.rtf],
                documentAttributes: nil
            )
        } else if let htmlData, !htmlData.isEmpty {
            // Cap raw HTML size to avoid slow WebKit/CoreText parsing on gigantic web pages
            let cappedData = htmlData.count > 128 * 1024 ? htmlData.prefix(128 * 1024) : htmlData
            raw = try? NSAttributedString(
                data: Data(cappedData),
                options: [
                    .documentType: NSAttributedString.DocumentType.html,
                    .characterEncoding: String.Encoding.utf8.rawValue
                ],
                documentAttributes: nil
            )
        } else {
            raw = nil
        }

        guard let raw, raw.length > 0 else { return nil }

        let trimmed = trimWhitespace(raw, maxLength: maxCharacters)
        guard trimmed.length > 0 else { return nil }

        let result = NSMutableAttributedString(attributedString: trimmed)
        let fullRange = NSRange(location: 0, length: result.length)
        let defaultColor = isDarkMode ? NSColor.white.withAlphaComponent(0.92) : NSColor.black.withAlphaComponent(0.88)
        let fontManager = NSFontManager.shared

        result.enumerateAttributes(in: fullRange, options: []) { attrs, range, _ in
            // 1. Remove heavy background fill blocks & attachments that break card layout
            if attrs[.backgroundColor] != nil {
                result.removeAttribute(.backgroundColor, range: range)
            }
            if attrs[.attachment] != nil {
                result.removeAttribute(.attachment, range: range)
            }

            // 2. Clamp font size while retaining bold/italic/monospace traits
            let originalFont = (attrs[.font] as? NSFont) ?? NSFont.systemFont(ofSize: 12.5)
            let clampedSize = min(max(originalFont.pointSize, 11.0), 14.5)
            let traits = fontManager.traits(of: originalFont)

            var normalizedFont: NSFont
            if traits.contains(.fixedPitchFontMask) {
                normalizedFont = NSFont.monospacedSystemFont(
                    ofSize: min(clampedSize, 12.5),
                    weight: traits.contains(.boldFontMask) ? .semibold : .regular
                )
            } else {
                let weight: NSFont.Weight = traits.contains(.boldFontMask) ? .semibold : .regular
                normalizedFont = NSFont.systemFont(ofSize: clampedSize, weight: weight)
                if traits.contains(.italicFontMask) {
                    normalizedFont = fontManager.convert(normalizedFont, toHaveTrait: .italicFontMask)
                }
            }
            result.addAttribute(.font, value: normalizedFont, range: range)

            // 3. Fix contrast for dark/light mode
            if let fg = attrs[.foregroundColor] as? NSColor {
                if hasPoorContrast(fg, isDarkMode: isDarkMode) {
                    result.addAttribute(.foregroundColor, value: defaultColor, range: range)
                }
            } else {
                result.addAttribute(.foregroundColor, value: defaultColor, range: range)
            }

            // 4. Normalize paragraph spacing so multi-paragraph rich text stays compact
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 2.0
            paragraph.paragraphSpacing = 4.0
            paragraph.lineBreakMode = .byWordWrapping
            result.addAttribute(.paragraphStyle, value: paragraph, range: range)
        }

        let estimatedCost = max(256, result.length * 16)
        cache.setObject(result, forKey: fullKey, cost: estimatedCost)
        return result
    }

    private static func trimWhitespace(_ input: NSAttributedString, maxLength: Int) -> NSAttributedString {
        let nsStr = input.string as NSString
        var start = 0
        var end = nsStr.length
        let ws = CharacterSet.whitespacesAndNewlines

        while start < end,
              let scalar = UnicodeScalar(nsStr.character(at: start)),
              ws.contains(scalar) {
            start += 1
        }
        while end > start,
              let scalar = UnicodeScalar(nsStr.character(at: end - 1)),
              ws.contains(scalar) {
            end -= 1
        }
        guard end > start else { return NSAttributedString() }
        let length = min(end - start, maxLength)
        let sub = input.attributedSubstring(from: NSRange(location: start, length: length))
        if end - start > maxLength {
            let mutable = NSMutableAttributedString(attributedString: sub)
            mutable.append(NSAttributedString(string: "…"))
            return mutable
        }
        return sub
    }

    private static func hasPoorContrast(_ color: NSColor, isDarkMode: Bool) -> Bool {
        guard let rgb = color.usingColorSpace(.sRGB) else { return true }
        if rgb.alphaComponent < 0.35 { return true }
        let lum = 0.2126 * rgb.redComponent + 0.7152 * rgb.greenComponent + 0.0722 * rgb.blueComponent
        if isDarkMode {
            // Too dark to read on dark card surface
            return lum < 0.32
        } else {
            // Too light to read on light card surface
            return lum > 0.72
        }
    }
}
