import AppKit
import ApplicationServices
import Foundation
import Sauce

public enum PasteOutcome: Sendable {
    case pasted
    case copiedOnlyMissingPermission
    case copiedOnlyAutoPasteDisabled
    case failedMissingFiles
    case failedMissingPayload
}

public final class PasteEngine: @unchecked Sendable {
    private let blobStorage: BlobStorage
    private let monitor: ClipboardMonitor
    private let hotKeyManager: HotKeyManager
    private let pasteboard: NSPasteboard

    public init(
        blobStorage: BlobStorage,
        monitor: ClipboardMonitor,
        hotKeyManager: HotKeyManager,
        pasteboard: NSPasteboard = .general
    ) {
        self.blobStorage = blobStorage
        self.monitor = monitor
        self.hotKeyManager = hotKeyManager
        self.pasteboard = pasteboard
    }

    public static func hasAccessibilityPermission() -> Bool {
        AXIsProcessTrusted()
    }

    public static func requestAccessibilityPermissionPrompt() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    public static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Writes the clip item's payload back to the system pasteboard without triggering re-capture.
    /// Validates and loads the full payload BEFORE clearing the clipboard so a failure never wipes the user's current clipboard.
    @discardableResult
    public func writeToPasteboard(item: ClipItem, plainTextOnly: Bool) -> PasteOutcome {
        switch item.kind {
        case .file:
            let existingURLs = item.fileEntries
                .filter { $0.existsOnDisk }
                .map { URL(fileURLWithPath: $0.path) as NSURL }
            guard !existingURLs.isEmpty else {
                return .failedMissingFiles
            }
            monitor.markInternalWrite()
            pasteboard.clearContents()
            pasteboard.writeObjects(existingURLs)
            monitor.markInternalWrite()
            return .pasted

        case .image:
            guard let imageBlob = item.imageBlob,
                  let data = blobStorage.loadData(relativePath: imageBlob),
                  !data.isEmpty else {
                return .failedMissingPayload
            }
            let image = NSImage(data: data)
            monitor.markInternalWrite()
            pasteboard.clearContents()
            if let image {
                pasteboard.writeObjects([image])
                // Also attach raw PNG bytes so browsers/chat apps receive crisp lossless data
                if imageBlob.hasSuffix(".png") {
                    pasteboard.setData(data, forType: .png)
                }
            } else {
                pasteboard.setData(data, forType: .png)
            }
            monitor.markInternalWrite()
            return .pasted

        case .richText:
            let fullPlain = blobStorage.loadFullPlainText(for: item)
            let rtfData = plainTextOnly ? nil : item.rtfBlob.flatMap { blobStorage.loadData(relativePath: $0) }
            let htmlData = plainTextOnly ? nil : item.htmlBlob.flatMap { blobStorage.loadData(relativePath: $0) }
            guard !fullPlain.isEmpty || rtfData != nil || htmlData != nil else {
                return .failedMissingPayload
            }
            monitor.markInternalWrite()
            pasteboard.clearContents()
            if plainTextOnly {
                pasteboard.setString(fullPlain, forType: .string)
            } else {
                let pbItem = NSPasteboardItem()
                pbItem.setString(fullPlain, forType: .string)
                if let rtfData {
                    pbItem.setData(rtfData, forType: .rtf)
                }
                if let htmlData {
                    pbItem.setData(htmlData, forType: .html)
                }
                pasteboard.writeObjects([pbItem])
            }
            monitor.markInternalWrite()
            return .pasted

        case .text, .code, .link, .color:
            let fullPlain = blobStorage.loadFullPlainText(for: item)
            guard !fullPlain.isEmpty else {
                return .failedMissingPayload
            }
            monitor.markInternalWrite()
            pasteboard.clearContents()
            pasteboard.setString(fullPlain, forType: .string)
            monitor.markInternalWrite()
            return .pasted
        }
    }

    /// Writes item to pasteboard, hides the drawer, and synthesizes ⌘V into the previously focused app.
    public func paste(
        item: ClipItem,
        plainTextOnly: Bool,
        targetApp: NSRunningApplication?,
        autoPaste: Bool,
        hidePanel: () -> Void
    ) -> PasteOutcome {
        let writeOutcome = writeToPasteboard(item: item, plainTextOnly: plainTextOnly)
        guard writeOutcome == .pasted else {
            return writeOutcome
        }

        hidePanel()

        guard autoPaste else {
            return .copiedOnlyAutoPasteDisabled
        }
        guard Self.hasAccessibilityPermission() else {
            return .copiedOnlyMissingPermission
        }

        hotKeyManager.suppressBriefly(seconds: 0.3)

        // Wait briefly after panel.orderOut(nil) so macOS finishes restoring Key Window to the target editor
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            // Re-activate target app if focus shifted away
            if let targetApp,
               NSWorkspace.shared.frontmostApplication?.processIdentifier != targetApp.processIdentifier {
                targetApp.activate(options: [])
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                    Self.sendCommandV()
                }
            } else {
                Self.sendCommandV()
            }
        }
        return .pasted
    }

    private static func sendCommandV() {
        // Match Maccy's proven CGEvent recipe: combinedSessionState + left-Command hardware mask (0x000008) + cgSessionEventTap
        guard let source = CGEventSource(stateID: .combinedSessionState) else { return }
        source.setLocalEventsFilterDuringSuppressionState(
            [.permitLocalMouseEvents, .permitSystemDefinedEvents],
            state: .eventSuppressionStateSuppressionInterval
        )

        // Resolve V keycode dynamically for the active macOS keyboard layout (QWERTY/Dvorak/Colemak/etc.)
        let vKeyCode = Sauce.shared.keyCode(for: .v)

        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: false) else {
            return
        }

        // Explicitly set Command + NX_DEVICELCMDKEYMASK (0x000008) so Electron/VS Code/Chromium/native apps all accept ⌘V
        let cmdFlags = CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | 0x000008)
        keyDown.flags = cmdFlags
        keyUp.flags = cmdFlags

        keyDown.post(tap: .cgSessionEventTap)
        keyUp.post(tap: .cgSessionEventTap)
    }
}
