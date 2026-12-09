import AppKit
import Foundation

public final class AppColorExtractor: @unchecked Sendable {
    public static let shared = AppColorExtractor()

    private let colorCache = NSCache<NSString, NSString>()
    private let iconCache = NSCache<NSString, NSImage>()

    private init() {
        colorCache.countLimit = 200
        iconCache.countLimit = 200
    }

    public func appIcon(forBundleID bundleID: String?) -> NSImage? {
        guard let bundleID, !bundleID.isEmpty else { return nil }
        let key = bundleID as NSString
        if let cached = iconCache.object(forKey: key) {
            return cached
        }
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return nil
        }
        let icon = NSWorkspace.shared.icon(forFile: appURL.path)
        icon.size = NSSize(width: 32, height: 32)
        iconCache.setObject(icon, forKey: key)
        return icon
    }

    public func accentColorHex(forBundleID bundleID: String?) -> String? {
        guard let bundleID, !bundleID.isEmpty else { return nil }
        let key = bundleID as NSString
        if let cached = colorCache.object(forKey: key) {
            return cached as String
        }
        guard let icon = appIcon(forBundleID: bundleID),
              let hex = extractDominantAccentHex(from: icon) else {
            return nil
        }
        colorCache.setObject(hex as NSString, forKey: key)
        return hex
    }

    /// Extracts a vivid, visually pleasing dominant color from an app icon using thread-safe CoreGraphics,
    /// ignoring transparent, near-white, and near-black pixels.
    public func extractDominantAccentHex(from image: NSImage) -> String? {
        let size = 24
        var rect = CGRect(x: 0, y: 0, width: size, height: size)
        guard let cgImage = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else {
            return nil
        }

        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let context = CGContext(
            data: &pixels,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        context.interpolationQuality = .medium
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: size, height: size))

        // Bucket by hue (12 buckets of 30 deg) weighted by saturation so vivid brand colors win
        struct Bucket {
            var rSum: Double = 0
            var gSum: Double = 0
            var bSum: Double = 0
            var weightSum: Double = 0
        }
        var buckets = Array(repeating: Bucket(), count: 12)
        var fallbackR: Double = 0
        var fallbackG: Double = 0
        var fallbackB: Double = 0
        var fallbackCount: Double = 0

        for y in 0..<size {
            for x in 0..<size {
                let offset = (y * size + x) * 4
                let a = Double(pixels[offset + 3]) / 255.0
                if a < 0.45 { continue }

                // Un-premultiply alpha for accurate color saturation
                let r = min(1.0, (Double(pixels[offset]) / 255.0) / a)
                let g = min(1.0, (Double(pixels[offset + 1]) / 255.0) / a)
                let b = min(1.0, (Double(pixels[offset + 2]) / 255.0) / a)

                let maxC = max(r, g, b)
                let minC = min(r, g, b)
                let delta = maxC - minC
                let sat = maxC == 0 ? 0 : delta / maxC
                let val = maxC

                // Skip nearly pure white or pure black
                if val < 0.14 || (val > 0.94 && sat < 0.12) {
                    continue
                }

                fallbackR += r
                fallbackG += g
                fallbackB += b
                fallbackCount += 1

                if sat < 0.22 { continue }

                var hue: Double = 0
                if delta > 0 {
                    if maxC == r {
                        hue = ((g - b) / delta).truncatingRemainder(dividingBy: 6)
                    } else if maxC == g {
                        hue = ((b - r) / delta) + 2
                    } else {
                        hue = ((r - g) / delta) + 4
                    }
                    hue *= 60
                    if hue < 0 { hue += 360 }
                }
                let idx = min(11, Int(hue / 30.0))
                let weight = sat * sat * (0.4 + 0.6 * val)
                buckets[idx].rSum += r * weight
                buckets[idx].gSum += g * weight
                buckets[idx].bSum += b * weight
                buckets[idx].weightSum += weight
            }
        }

        if let best = buckets.max(by: { $0.weightSum < $1.weightSum }), best.weightSum > 0.25 {
            let r = Int(min(255, max(0, (best.rSum / best.weightSum) * 255)))
            let g = Int(min(255, max(0, (best.gSum / best.weightSum) * 255)))
            let b = Int(min(255, max(0, (best.bSum / best.weightSum) * 255)))
            return String(format: "#%02X%02X%02X", r, g, b)
        }

        if fallbackCount > 0 {
            let r = Int(min(255, max(0, (fallbackR / fallbackCount) * 255)))
            let g = Int(min(255, max(0, (fallbackG / fallbackCount) * 255)))
            let b = Int(min(255, max(0, (fallbackB / fallbackCount) * 255)))
            return String(format: "#%02X%02X%02X", r, g, b)
        }

        return nil
    }

    public static func nsColor(fromHex hex: String) -> NSColor? {
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        guard cleaned.count == 6 || cleaned.count == 8,
              let value = UInt64(cleaned, radix: 16) else {
            return nil
        }
        if cleaned.count == 6 {
            let r = CGFloat((value >> 16) & 0xFF) / 255.0
            let g = CGFloat((value >> 8) & 0xFF) / 255.0
            let b = CGFloat(value & 0xFF) / 255.0
            return NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
        } else {
            let r = CGFloat((value >> 24) & 0xFF) / 255.0
            let g = CGFloat((value >> 16) & 0xFF) / 255.0
            let b = CGFloat((value >> 8) & 0xFF) / 255.0
            let a = CGFloat(value & 0xFF) / 255.0
            return NSColor(srgbRed: r, green: g, blue: b, alpha: a)
        }
    }

    public static func isLightColor(hex: String) -> Bool {
        guard let color = nsColor(fromHex: hex)?.usingColorSpace(.sRGB) else {
            return false
        }
        let luminance = 0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent
        return luminance > 0.62
    }
}
