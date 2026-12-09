import CryptoKit
import Foundation

public struct ContentClassification: Sendable {
    public let kind: ClipKind
    public let colorHex: String?
    public let linkHost: String?

    public init(kind: ClipKind, colorHex: String? = nil, linkHost: String? = nil) {
        self.kind = kind
        self.colorHex = colorHex
        self.linkHost = linkHost
    }
}

public enum ContentClassifier {
    public static let inlineTextThresholdBytes = 32 * 1024
    public static let previewMaxCharacters = 500
    public static let ftsMaxCharacters = 40_000

    public static func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func sha256Hex(_ string: String) -> String {
        sha256Hex(Data(string.utf8))
    }

    public static func makePreviewText(from text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .newlines)
        guard trimmed.count > previewMaxCharacters else {
            return trimmed
        }
        let endIndex = trimmed.index(trimmed.startIndex, offsetBy: previewMaxCharacters)
        return String(trimmed[..<endIndex]) + "…"
    }

    public static func makeSearchableText(from text: String) -> String {
        guard text.count > ftsMaxCharacters else { return text }
        let endIndex = text.index(text.startIndex, offsetBy: ftsMaxCharacters)
        return String(text[..<endIndex])
    }

    public static func classifyText(_ rawText: String, hasRichPayload: Bool) -> ContentClassification {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)

        // 1. Color literal (e.g. #3B82F6, #FFF, rgb(59, 130, 246))
        if trimmed.count <= 40, let hex = parseColorHex(trimmed) {
            return ContentClassification(kind: .color, colorHex: hex)
        }

        // 2. Single-line URL
        if !trimmed.contains("\n"), trimmed.count <= 2048, let host = parseURLHost(trimmed) {
            return ContentClassification(kind: .link, linkHost: host)
        }

        // 3. Rich text (when RTF or HTML payload exists and isn't purely a single URL/color)
        if hasRichPayload {
            return ContentClassification(kind: .richText)
        }

        // 4. Lightweight code snippet heuristic
        if looksLikeCode(trimmed) {
            return ContentClassification(kind: .code)
        }

        return ContentClassification(kind: .text)
    }

    public static func parseURLHost(_ string: String) -> String? {
        guard string.hasPrefix("http://") || string.hasPrefix("https://"),
              let url = URL(string: string),
              let host = url.host,
              !host.isEmpty else {
            return nil
        }
        return host.replacingOccurrences(of: "^www\\.", with: "", options: .regularExpression)
    }

    public static func parseColorHex(_ input: String) -> String? {
        let s = input.trimmingCharacters(in: .whitespacesAndNewlines)

        // #RGB, #RRGGBB, #RRGGBBAA
        if s.hasPrefix("#") {
            let hexPart = String(s.dropFirst())
            let isHex = hexPart.allSatisfy { $0.isHexDigit }
            guard isHex else { return nil }
            if hexPart.count == 3 {
                let chars = Array(hexPart)
                let expanded = "\(chars[0])\(chars[0])\(chars[1])\(chars[1])\(chars[2])\(chars[2])"
                return "#\(expanded.uppercased())"
            }
            if hexPart.count == 6 || hexPart.count == 8 {
                return "#\(hexPart.uppercased())"
            }
            return nil
        }

        // rgb(r, g, b) or rgba(r, g, b, a)
        let lower = s.lowercased()
        if (lower.hasPrefix("rgb(") || lower.hasPrefix("rgba(")) && lower.hasSuffix(")") {
            guard let openIdx = lower.firstIndex(of: "("),
                  let closeIdx = lower.lastIndex(of: ")") else { return nil }
            let inside = lower[lower.index(after: openIdx)..<closeIdx]
            let parts = inside
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 3 || parts.count == 4,
                  let r = Int(parts[0]), (0...255).contains(r),
                  let g = Int(parts[1]), (0...255).contains(g),
                  let b = Int(parts[2]), (0...255).contains(b) else {
                return nil
            }
            return String(format: "#%02X%02X%02X", r, g, b)
        }

        return nil
    }

    private static func looksLikeCode(_ text: String) -> Bool {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count >= 2 || text.contains("{") || text.contains("=>") else {
            return false
        }
        let sample = String(text.prefix(600))
        var score = 0
        let keywords = [
            "func ", "import ", "struct ", "class ", "enum ",
            "const ", "let ", "var ", "function ", "return ",
            "export ", "interface ", "type ", "def ", "SELECT ",
            "async ", "await ", "=>", "->", "&&", "||", "!==", "==="
        ]
        for kw in keywords where sample.contains(kw) {
            score += 1
        }
        if sample.contains("{") && sample.contains("}") {
            score += 1
        }
        if sample.contains(";") && lines.count >= 2 {
            score += 1
        }
        if sample.hasPrefix("```") || (sample.hasPrefix("{") && sample.hasSuffix("}")) {
            score += 2
        }
        return score >= 2
    }
}
