import Carbon
import Combine
import Foundation
import ServiceManagement

public struct HotKeyConfig: Codable, Equatable, Hashable, Sendable {
    public var keyCode: UInt32
    public var modifiers: UInt32 // Carbon modifier flags (cmdKey, shiftKey, optionKey, controlKey)

    public init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    /// Default: ⇧⌘V (Shift + Command + V)
    public static let defaultShiftCommandV = HotKeyConfig(
        keyCode: UInt32(kVK_ANSI_V),
        modifiers: UInt32(cmdKey | shiftKey)
    )

    public var displayString: String {
        var parts = ""
        if (modifiers & UInt32(controlKey)) != 0 { parts += "⌃" }
        if (modifiers & UInt32(optionKey)) != 0 { parts += "⌥" }
        if (modifiers & UInt32(shiftKey)) != 0 { parts += "⇧" }
        if (modifiers & UInt32(cmdKey)) != 0 { parts += "⌘" }
        parts += Self.keyCodeToString(keyCode)
        return parts
    }

    public static func keyCodeToString(_ keyCode: UInt32) -> String {
        let map: [UInt32: String] = [
            UInt32(kVK_ANSI_A): "A", UInt32(kVK_ANSI_B): "B", UInt32(kVK_ANSI_C): "C",
            UInt32(kVK_ANSI_D): "D", UInt32(kVK_ANSI_E): "E", UInt32(kVK_ANSI_F): "F",
            UInt32(kVK_ANSI_G): "G", UInt32(kVK_ANSI_H): "H", UInt32(kVK_ANSI_I): "I",
            UInt32(kVK_ANSI_J): "J", UInt32(kVK_ANSI_K): "K", UInt32(kVK_ANSI_L): "L",
            UInt32(kVK_ANSI_M): "M", UInt32(kVK_ANSI_N): "N", UInt32(kVK_ANSI_O): "O",
            UInt32(kVK_ANSI_P): "P", UInt32(kVK_ANSI_Q): "Q", UInt32(kVK_ANSI_R): "R",
            UInt32(kVK_ANSI_S): "S", UInt32(kVK_ANSI_T): "T", UInt32(kVK_ANSI_U): "U",
            UInt32(kVK_ANSI_V): "V", UInt32(kVK_ANSI_W): "W", UInt32(kVK_ANSI_X): "X",
            UInt32(kVK_ANSI_Y): "Y", UInt32(kVK_ANSI_Z): "Z",
            UInt32(kVK_ANSI_0): "0", UInt32(kVK_ANSI_1): "1", UInt32(kVK_ANSI_2): "2",
            UInt32(kVK_ANSI_3): "3", UInt32(kVK_ANSI_4): "4", UInt32(kVK_ANSI_5): "5",
            UInt32(kVK_ANSI_6): "6", UInt32(kVK_ANSI_7): "7", UInt32(kVK_ANSI_8): "8",
            UInt32(kVK_ANSI_9): "9",
            UInt32(kVK_Space): "Space"
        ]
        return map[keyCode] ?? "Key(\(keyCode))"
    }
}

public final class SettingsStore: ObservableObject, @unchecked Sendable {
    public static let defaultIgnoredBundleIDs: [String] = [
        "com.1password.1password",
        "com.agilebits.onepassword7",
        "com.apple.keychainaccess",
        "com.apple.Passwords",
        "com.bitwarden.desktop",
        "org.keepassxc.keepassxc",
        "com.dashlane.Dashlane",
        "com.lastpass.LastPass"
    ]

    private let defaults: UserDefaults

    @Published public var maxHistoryCount: Int {
        didSet { defaults.set(maxHistoryCount, forKey: Keys.maxHistoryCount) }
    }

    @Published public var maxTextBytes: Int {
        didSet { defaults.set(maxTextBytes, forKey: Keys.maxTextBytes) }
    }

    @Published public var maxImageBytes: Int {
        didSet { defaults.set(maxImageBytes, forKey: Keys.maxImageBytes) }
    }

    @Published public var autoPasteEnabled: Bool {
        didSet { defaults.set(autoPasteEnabled, forKey: Keys.autoPasteEnabled) }
    }

    @Published public var pasteAsPlainTextByDefault: Bool {
        didSet { defaults.set(pasteAsPlainTextByDefault, forKey: Keys.pasteAsPlainTextByDefault) }
    }

    @Published public var ignoredBundleIDs: [String] {
        didSet { defaults.set(ignoredBundleIDs, forKey: Keys.ignoredBundleIDs) }
    }

    @Published public var hotKey: HotKeyConfig {
        didSet {
            if let data = try? JSONEncoder().encode(hotKey) {
                defaults.set(data, forKey: Keys.hotKey)
            }
            onHotKeyChanged?(hotKey)
        }
    }

    @Published public var launchAtLogin: Bool {
        didSet {
            defaults.set(launchAtLogin, forKey: Keys.launchAtLogin)
            applyLaunchAtLogin(launchAtLogin)
        }
    }

    public var onHotKeyChanged: ((HotKeyConfig) -> Void)?

    private enum Keys {
        static let maxHistoryCount = "openpaste.maxHistoryCount"
        static let maxTextBytes = "openpaste.maxTextBytes"
        static let maxImageBytes = "openpaste.maxImageBytes"
        static let autoPasteEnabled = "openpaste.autoPasteEnabled"
        static let pasteAsPlainTextByDefault = "openpaste.pasteAsPlainTextByDefault"
        static let ignoredBundleIDs = "openpaste.ignoredBundleIDs"
        static let hotKey = "openpaste.hotKey"
        static let launchAtLogin = "openpaste.launchAtLogin"
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let savedMax = defaults.integer(forKey: Keys.maxHistoryCount)
        self.maxHistoryCount = savedMax > 0 ? savedMax : 1000

        let savedText = defaults.integer(forKey: Keys.maxTextBytes)
        self.maxTextBytes = savedText > 0 ? savedText : 10 * 1024 * 1024

        let savedImage = defaults.integer(forKey: Keys.maxImageBytes)
        self.maxImageBytes = savedImage > 0 ? savedImage : 50 * 1024 * 1024

        if defaults.object(forKey: Keys.autoPasteEnabled) != nil {
            self.autoPasteEnabled = defaults.bool(forKey: Keys.autoPasteEnabled)
        } else {
            self.autoPasteEnabled = true
        }

        self.pasteAsPlainTextByDefault = defaults.bool(forKey: Keys.pasteAsPlainTextByDefault)

        if let savedIgnored = defaults.stringArray(forKey: Keys.ignoredBundleIDs) {
            self.ignoredBundleIDs = savedIgnored
        } else {
            self.ignoredBundleIDs = Self.defaultIgnoredBundleIDs
        }

        if let data = defaults.data(forKey: Keys.hotKey),
           let decoded = try? JSONDecoder().decode(HotKeyConfig.self, from: data) {
            self.hotKey = decoded
        } else {
            self.hotKey = .defaultShiftCommandV
        }

        self.launchAtLogin = defaults.bool(forKey: Keys.launchAtLogin)
    }

    private func applyLaunchAtLogin(_ enabled: Bool) {
        // SMAppService requires running from an app bundle; fail silently during swift run CLI dev
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            // Ignore when unsigned or running outside /Applications
        }
    }
}
