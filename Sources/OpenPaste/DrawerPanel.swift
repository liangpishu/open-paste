import AppKit
import Carbon
import SwiftUI

/// Ensures clicks in a non-activating panel are delivered immediately without requiring an extra activation click.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}

/// Borderless, non-activating panel that slides up from the bottom of the active screen
/// (including over full-screen Spaces) without stealing activation from the frontmost app.
final class NonActivatingDrawerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isMovable = false
        animationBehavior = .none
    }
}

@MainActor
final class DrawerWindowController {
    private var panel: NonActivatingDrawerPanel?
    private var globalClickMonitor: Any?
    private var localKeyMonitor: Any?
    private var localScrollMonitor: Any?
    private var isVisible = false
    private let panelHeight: CGFloat = 348

    private weak var appState: AppState?
    private var lastFrontmostApp: NSRunningApplication?

    init(appState: AppState) {
        self.appState = appState
    }

    var isShown: Bool { isVisible }

    func toggle() {
        if isVisible {
            hide()
        } else {
            show()
        }
    }

    func show() {
        guard let appState else { return }

        // Remember the frontmost app before presenting the drawer
        let currentFront = NSWorkspace.shared.frontmostApplication
        if currentFront?.bundleIdentifier != Bundle.main.bundleIdentifier {
            lastFrontmostApp = currentFront
        }
        appState.targetApp = lastFrontmostApp
        appState.prepareForPresentation()

        let screen = activeScreenForCursor()
        let screenFrame = screen.frame
        let startRect = NSRect(
            x: screenFrame.minX,
            y: screenFrame.minY - panelHeight,
            width: screenFrame.width,
            height: panelHeight
        )
        let targetRect = NSRect(
            x: screenFrame.minX,
            y: screenFrame.minY,
            width: screenFrame.width,
            height: panelHeight
        )

        if panel == nil {
            let newPanel = NonActivatingDrawerPanel(contentRect: startRect)
            let rootView = DrawerView(
                appState: appState,
                onDismiss: { [weak self] in self?.hide() }
            )
            let hosting = FirstMouseHostingView(rootView: rootView)
            hosting.frame = NSRect(origin: .zero, size: targetRect.size)
            hosting.autoresizingMask = [.width, .height]
            newPanel.contentView = hosting
            self.panel = newPanel
        }

        guard let panel else { return }
        panel.setFrame(startRect, display: false)
        panel.alphaValue = 0.0
        // orderFrontRegardless + makeKey keeps the frontmost app active while letting the panel receive keys
        panel.orderFrontRegardless()
        panel.makeKey()
        isVisible = true

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.22
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(targetRect, display: true)
            panel.animator().alphaValue = 1.0
        }

        installMonitors()
    }

    func hide() {
        guard isVisible, let panel else { return }
        isVisible = false
        removeMonitors()
        appState?.previewingItem = nil

        let currentFrame = panel.frame
        let hiddenRect = NSRect(
            x: currentFrame.minX,
            y: currentFrame.minY - panelHeight,
            width: currentFrame.width,
            height: panelHeight
        )

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.16
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().setFrame(hiddenRect, display: true)
            panel.animator().alphaValue = 0.0
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, !self.isVisible else { return }
                self.panel?.orderOut(nil)
            }
        })
    }

    private func activeScreenForCursor() -> NSScreen {
        let mouseLocation = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) }) {
            return screen
        }
        return NSScreen.main ?? NSScreen.screens[0]
    }

    private func installMonitors() {
        removeMonitors()

        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isVisible, let panel = self.panel else { return }
                // Don't dismiss if a preview sheet or menu is interacting inside panel bounds
                let mouseLoc = NSEvent.mouseLocation
                if !panel.frame.contains(mouseLoc) {
                    self.hide()
                }
            }
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isVisible, let appState = self.appState else {
                return event
            }
            return self.handleLocalKeyDown(event, appState: appState)
        }

        localScrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, self.isVisible, let appState = self.appState else {
                return event
            }
            return self.handleLocalScrollWheel(event, appState: appState)
        }
    }

    private func removeMonitors() {
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
        if let localScrollMonitor {
            NSEvent.removeMonitor(localScrollMonitor)
            self.localScrollMonitor = nil
        }
    }

    /// Translates vertical mouse wheel (and vertical trackpad scroll) into smooth horizontal card scrolling,
    /// while leaving native horizontal swipes and preview overlays untouched.
    private func handleLocalScrollWheel(_ event: NSEvent, appState: AppState) -> NSEvent? {
        guard let panel, event.window == panel else { return event }
        guard appState.previewingItem == nil, !appState.isCreatingPinboard else { return event }

        // Only redirect when pointer is inside the cards strip (below the 50pt top toolbar)
        if event.locationInWindow.y > panel.frame.height - 50 {
            return event
        }

        let dy = event.scrollingDeltaY
        let dx = event.scrollingDeltaX
        guard dy != 0, abs(dy) > abs(dx) else {
            return event
        }

        guard let scrollView = findCardsScrollView(in: panel.contentView) else {
            return event
        }

        let deltaX: CGFloat
        if event.hasPreciseScrollingDeltas {
            deltaX = -dy
        } else {
            // Discrete mouse wheel step: amplify into a crisp horizontal stride
            let scaled = -dy * 3.5
            if abs(scaled) < 44 {
                deltaX = scaled >= 0 ? 44 : -44
            } else {
                deltaX = scaled
            }
        }

        let clipView = scrollView.contentView
        let docWidth = scrollView.documentView?.frame.width ?? 0
        let visibleWidth = clipView.bounds.width
        let maxX = max(0, docWidth - visibleWidth)
        guard maxX > 0 else { return nil }

        let currentOrigin = clipView.bounds.origin
        let targetX = min(max(0, currentOrigin.x + deltaX), maxX)
        clipView.scroll(to: NSPoint(x: targetX, y: currentOrigin.y))
        scrollView.reflectScrolledClipView(clipView)
        return nil
    }

    private func findCardsScrollView(in root: NSView?) -> NSScrollView? {
        guard let root else { return nil }
        var candidates: [NSScrollView] = []
        var stack: [NSView] = [root]
        while let view = stack.popLast() {
            if let sv = view as? NSScrollView, sv.frame.height > 150, sv.documentView != nil {
                candidates.append(sv)
            }
            stack.append(contentsOf: view.subviews)
        }
        return candidates.max(by: { ($0.documentView?.frame.width ?? 0) < ($1.documentView?.frame.width ?? 0) })
    }

    private func handleLocalKeyDown(_ event: NSEvent, appState: AppState) -> NSEvent? {
        // Don't hijack keys when user is typing in the "New Pinboard" alert/sheet or Settings window
        if event.window != panel {
            return event
        }

        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let keyCode = Int(event.keyCode)

        // Esc: close preview -> clear search -> close drawer
        if keyCode == kVK_Escape {
            if appState.previewingItem != nil {
                appState.previewingItem = nil
                return nil
            }
            if !appState.searchQuery.isEmpty {
                appState.searchQuery = ""
                appState.isSearchFocused = false
                return nil
            }
            hide()
            return nil
        }

        // ⌘F: focus search field
        if flags == .command && keyCode == kVK_ANSI_F {
            appState.isSearchFocused = true
            return nil
        }

        // ⌘1 .. ⌘9: instant paste 1st..9th visible card
        if flags == .command || flags == [.command, .shift] {
            let numberKeyCodes = [
                kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3,
                kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6,
                kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9
            ]
            if let index = numberKeyCodes.firstIndex(of: keyCode) {
                let plainOnly = flags.contains(.shift)
                appState.pasteItem(at: index, plainTextOnly: plainOnly) { [weak self] in
                    self?.hide()
                }
                return nil
            }
        }

        // ⌘⌫: delete selected card even while search field is focused
        if flags == .command && (keyCode == kVK_Delete || keyCode == kVK_ForwardDelete) {
            appState.deleteSelectedClip()
            return nil
        }

        // Enter / ⇧Enter: paste selected card immediately (works even when search box is focused!)
        if keyCode == kVK_Return || keyCode == kVK_ANSI_KeypadEnter {
            if appState.isCreatingPinboard {
                return event
            }
            let plainOnly = flags.contains(.shift)
            appState.pasteSelectedClip(plainTextOnly: plainOnly) { [weak self] in
                self?.hide()
            }
            return nil
        }

        // If user is actively editing the search bar, let standard text keys pass through,
        // and explicitly route Cmd+A/C/X/V/Z because non-activating panels bypass NSApp.mainMenu.
        if let textView = panel?.firstResponder as? NSTextView {
            if flags == .command {
                switch keyCode {
                case kVK_ANSI_A:
                    textView.selectAll(nil)
                    return nil
                case kVK_ANSI_C:
                    textView.copy(nil)
                    return nil
                case kVK_ANSI_X:
                    textView.cut(nil)
                    return nil
                case kVK_ANSI_V:
                    textView.paste(nil)
                    return nil
                case kVK_ANSI_Z:
                    textView.undoManager?.undo()
                    return nil
                default:
                    break
                }
            } else if flags == [.command, .shift], keyCode == kVK_ANSI_Z {
                textView.undoManager?.redo()
                return nil
            }

            if keyCode == kVK_DownArrow || keyCode == kVK_Tab {
                appState.isSearchFocused = false
                panel?.makeFirstResponder(nil)
                return nil
            }
            if keyCode == kVK_LeftArrow && appState.searchQuery.isEmpty {
                appState.selectPrevious()
                return nil
            }
            if keyCode == kVK_RightArrow && appState.searchQuery.isEmpty {
                appState.selectNext()
                return nil
            }
            return event
        }

        // Card navigation mode (default when drawer opens)
        switch keyCode {
        case kVK_LeftArrow:
            appState.selectPrevious()
            return nil
        case kVK_RightArrow:
            appState.selectNext()
            return nil
        case kVK_Space:
            appState.togglePreviewForSelected()
            return nil
        case kVK_Delete, kVK_ForwardDelete:
            appState.deleteSelectedClip()
            return nil
        default:
            // Type-to-search: any printable character immediately focuses search and enters it
            if flags.isEmpty || flags == .shift,
               let chars = event.characters,
               !chars.isEmpty,
               chars.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) {
                appState.isSearchFocused = true
                appState.searchQuery.append(chars)
                return nil
            }
            return event
        }
    }
}
