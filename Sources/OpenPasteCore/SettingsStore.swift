import Combine
import Foundation
import ServiceManagement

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

    /// Number of days to retain unpinned clips (0 = keep forever, only bounded by maxHistoryCount). Default: 14 days (2 weeks).
    @Published public var retentionDays: Int {
        didSet { defaults.set(retentionDays, forKey: Keys.retentionDays) }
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

    /// Automatically fetch webpage title & favicon via Apple's LinkPresentation when copying http/https URLs.
    @Published public var fetchLinkMetadata: Bool {
        didSet { defaults.set(fetchLinkMetadata, forKey: Keys.fetchLinkMetadata) }
    }

    /// Subtle tactile sound feedback when capturing copies and pasting from the drawer.
    @Published public var soundEffectsEnabled: Bool {
        didSet { defaults.set(soundEffectsEnabled, forKey: Keys.soundEffectsEnabled) }
    }

    @Published public var soundEffectStyle: SoundEffectStyle {
        didSet { defaults.set(soundEffectStyle.rawValue, forKey: Keys.soundEffectStyle) }
    }

    @Published public var soundEffectVolume: Double {
        didSet {
            let clamped = min(max(0.2, soundEffectVolume), 1.0)
            if clamped != soundEffectVolume {
                soundEffectVolume = clamped
                return
            }
            defaults.set(clamped, forKey: Keys.soundEffectVolume)
        }
    }

    @Published public var ignoredBundleIDs: [String] {
        didSet { defaults.set(ignoredBundleIDs, forKey: Keys.ignoredBundleIDs) }
    }

    @Published public var launchAtLogin: Bool {
        didSet {
            defaults.set(launchAtLogin, forKey: Keys.launchAtLogin)
            applyLaunchAtLogin(launchAtLogin)
        }
    }

    private enum Keys {
        static let maxHistoryCount = "openpaste.maxHistoryCount"
        static let retentionDays = "openpaste.retentionDays"
        static let maxTextBytes = "openpaste.maxTextBytes"
        static let maxImageBytes = "openpaste.maxImageBytes"
        static let autoPasteEnabled = "openpaste.autoPasteEnabled"
        static let pasteAsPlainTextByDefault = "openpaste.pasteAsPlainTextByDefault"
        static let fetchLinkMetadata = "openpaste.fetchLinkMetadata"
        static let soundEffectsEnabled = "openpaste.soundEffectsEnabled"
        static let soundEffectStyle = "openpaste.soundEffectStyle"
        static let soundEffectVolume = "openpaste.soundEffectVolume"
        static let ignoredBundleIDs = "openpaste.ignoredBundleIDs"
        static let launchAtLogin = "openpaste.launchAtLogin"
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let savedMax = defaults.integer(forKey: Keys.maxHistoryCount)
        self.maxHistoryCount = savedMax > 0 ? savedMax : 1000

        if defaults.object(forKey: Keys.retentionDays) != nil {
            self.retentionDays = max(0, defaults.integer(forKey: Keys.retentionDays))
        } else {
            self.retentionDays = 14
        }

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

        if defaults.object(forKey: Keys.fetchLinkMetadata) != nil {
            self.fetchLinkMetadata = defaults.bool(forKey: Keys.fetchLinkMetadata)
        } else {
            self.fetchLinkMetadata = true
        }

        if defaults.object(forKey: Keys.soundEffectsEnabled) != nil {
            self.soundEffectsEnabled = defaults.bool(forKey: Keys.soundEffectsEnabled)
        } else {
            self.soundEffectsEnabled = true
        }

        if let rawStyle = defaults.string(forKey: Keys.soundEffectStyle) {
            if let parsedStyle = SoundEffectStyle(rawValue: rawStyle) {
                self.soundEffectStyle = parsedStyle
            } else if rawStyle == "system" {
                self.soundEffectStyle = .appleCrisp
            } else {
                // Upgrade legacy "bubble" default cleanly to Apple's studio pop style
                self.soundEffectStyle = .applePop
            }
        } else {
            self.soundEffectStyle = .applePop
        }

        if defaults.object(forKey: Keys.soundEffectVolume) != nil {
            let savedVol = defaults.double(forKey: Keys.soundEffectVolume)
            self.soundEffectVolume = min(max(0.2, savedVol), 1.0)
        } else {
            self.soundEffectVolume = 0.80
        }

        if let savedIgnored = defaults.stringArray(forKey: Keys.ignoredBundleIDs) {
            self.ignoredBundleIDs = savedIgnored
        } else {
            self.ignoredBundleIDs = Self.defaultIgnoredBundleIDs
        }

        if Bundle.main.bundleURL.pathExtension == "app" {
            self.launchAtLogin = (SMAppService.mainApp.status == .enabled)
        } else {
            self.launchAtLogin = defaults.bool(forKey: Keys.launchAtLogin)
        }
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
