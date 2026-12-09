import Foundation
import KeyboardShortcuts

public extension KeyboardShortcuts.Name {
    static let toggleDrawer = Self("toggleDrawer", default: .init(.v, modifiers: [.command, .shift]))
}

public final class HotKeyManager: @unchecked Sendable {
    private var suppressUntil: Date = .distantPast

    public init() {}

    public func register(handler: @escaping () -> Void) {
        KeyboardShortcuts.onKeyDown(for: .toggleDrawer) { [weak self] in
            guard let self, Date() >= self.suppressUntil else { return }
            handler()
        }
    }

    public func unregister() {
        KeyboardShortcuts.disable(.toggleDrawer)
    }

    /// Briefly ignores hotkey callbacks (e.g. while synthesizing ⌘V after ⇧Enter).
    public func suppressBriefly(seconds: TimeInterval = 0.25) {
        suppressUntil = Date().addingTimeInterval(seconds)
    }

    public var currentDisplayString: String {
        KeyboardShortcuts.getShortcut(for: .toggleDrawer)?.description ?? "未设置"
    }
}
