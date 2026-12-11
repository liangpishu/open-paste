import AppKit
import Carbon
import SwiftUI

/// Ensures clicks in a non-activating panel are delivered immediately without requiring an extra activation click.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}

/// Top-rounded frosted glass container serving as the panel's direct contentView.
/// Renders an exact 1:1 `bounds.size` `maskImage` (avoiding `capInsets`, which macOS `NSVisualEffectView`
/// stretches elliptically across the full width) so behind-window vibrancy and window shadow match the 18pt top corners cleanly.
final class TopRoundedVisualEffectView: NSVisualEffectView {
    private let topCornerRadius: CGFloat
    private var lastMaskSize: NSSize = .zero

    init(frame frameRect: NSRect, topCornerRadius: CGFloat) {
        self.topCornerRadius = topCornerRadius
        super.init(frame: frameRect)
        material = .hudWindow
        blendingMode = .behindWindow
        state = .active
        updateMaskIfNeeded()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func layout() {
        super.layout()
        updateMaskIfNeeded()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateMaskIfNeeded()
    }

    func updateMaskIfNeeded() {
        let size = bounds.size
        guard size.width > 1, size.height > 1, size != lastMaskSize else { return }
        lastMaskSize = size
        maskImage = Self.makeTopRoundedMaskImage(size: size, radius: topCornerRadius)
        window?.invalidateShadow()
    }

    private static func makeTopRoundedMaskImage(size: NSSize, radius: CGFloat) -> NSImage {
        let r = min(radius, size.width / 2, size.height / 2)
        return NSImage(size: size, flipped: false) { rect in
            // In non-flipped AppKit coordinates, (0, 0) is bottom-left (sharp) and (w, h) is top-right (rounded).
            let path = NSBezierPath()
            path.move(to: NSPoint(x: 0, y: 0))
            path.line(to: NSPoint(x: 0, y: rect.height - r))
            path.appendArc(
                withCenter: NSPoint(x: r, y: rect.height - r),
                radius: r,
                startAngle: 180,
                endAngle: 90,
                clockwise: true
            )
            path.line(to: NSPoint(x: rect.width - r, y: rect.height))
            path.appendArc(
                withCenter: NSPoint(x: rect.width - r, y: rect.height - r),
                radius: r,
                startAngle: 90,
                endAngle: 0,
                clockwise: true
            )
            path.line(to: NSPoint(x: rect.width, y: 0))
            path.close()
            NSColor.black.setFill()
            path.fill()
            return true
        }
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
            styleMask: [.borderless, .nonactivatingPanel],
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
    private var smoothScrollTimer: Timer?
    private var targetScrollX: CGFloat?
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
                onDismiss: { [weak self] in self?.hide(immediately: false) },
                onDismissForPaste: { [weak self] in self?.hide(immediately: true) },
                onScrollToFirst: { [weak self] in self?.scrollCardsToStart(animated: true) },
                onBlurSearch: { [weak self] in self?.resignSearchFocus() }
            )
            let container = TopRoundedVisualEffectView(
                frame: NSRect(origin: .zero, size: targetRect.size),
                topCornerRadius: 18
            )
            container.autoresizingMask = [.width, .height]

            let hosting = FirstMouseHostingView(rootView: rootView)
            hosting.frame = container.bounds
            hosting.autoresizingMask = [.width, .height]
            hosting.wantsLayer = true
            hosting.layer?.backgroundColor = NSColor.clear.cgColor
            container.addSubview(hosting)

            newPanel.contentView = container
            newPanel.invalidateShadow()
            self.panel = newPanel
        }

        guard let panel else { return }
        // Always start at the newest (first) card when reopening the drawer
        scrollCardsToStart(animated: false)
        panel.setFrame(startRect, display: false)
        panel.invalidateShadow()
        panel.alphaValue = 0.0
        // orderFrontRegardless + makeKey keeps the frontmost app active while letting the panel receive keys
        panel.orderFrontRegardless()
        panel.makeKey()
        // Prevent AppKit from auto-focusing the search TextField on panel presentation
        resignSearchFocus()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isVisible, self.appState?.isSearchFocused == false else { return }
            self.resignSearchFocus()
        }
        isVisible = true
        appState.isDrawerVisible = true

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.22
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(targetRect, display: true)
            panel.animator().alphaValue = 1.0
        }

        installMonitors()
    }

    func hide(immediately: Bool = false) {
        guard isVisible, let panel else { return }
        isVisible = false
        appState?.isDrawerVisible = false
        stopSmoothScroll()
        removeMonitors()
        appState?.previewingItem = nil
        appState?.renamingItem = nil
        appState?.deletingPinboard = nil
        appState?.isCreatingPinboard = false

        if immediately {
            // Immediately release Key Window back to the target app so synthetic ⌘V lands in its editor
            panel.orderOut(nil)
            panel.alphaValue = 0.0
            return
        }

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
                let mouseLoc = NSEvent.mouseLocation
                // Keep drawer open when clicking inside the panel or any attached child popover window
                let inChildWindow = panel.childWindows?.contains(where: { $0.isVisible && $0.frame.contains(mouseLoc) }) ?? false
                if !panel.frame.contains(mouseLoc) && !inChildWindow {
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

    /// Translates vertical mouse wheel (with 120Hz smooth inertia) and vertical trackpad scroll
    /// into fast, silky horizontal card scrolling while leaving native horizontal swipes untouched.
    private func handleLocalScrollWheel(_ event: NSEvent, appState: AppState) -> NSEvent? {
        guard let panel, event.window == panel else { return event }
        guard appState.previewingItem == nil,
              appState.renamingItem == nil,
              appState.deletingPinboard == nil,
              !appState.isCreatingPinboard else { return event }

        // Only redirect when pointer is inside the cards strip (below the 50pt top toolbar)
        if event.locationInWindow.y > panel.frame.height - 50 {
            return event
        }

        let dy = event.scrollingDeltaY
        let dx = event.scrollingDeltaX
        guard dy != 0, abs(dy) > abs(dx) else {
            if dx != 0 {
                stopSmoothScroll()
            }
            return event
        }

        guard let scrollView = findCardsScrollView(in: panel.contentView) else {
            return event
        }

        let clipView = scrollView.contentView
        let docWidth = scrollView.documentView?.frame.width ?? 0
        let visibleWidth = clipView.bounds.width
        let maxX = max(0, docWidth - visibleWidth)
        guard maxX > 0 else { return nil }

        if event.hasPreciseScrollingDeltas {
            // Trackpad vertical swipe: native momentum frames already arrive at 60/120Hz, boost slightly for brisk feel
            stopSmoothScroll()
            let currentOrigin = clipView.bounds.origin
            let targetX = min(max(0, currentOrigin.x - dy * 1.45), maxX)
            clipView.scroll(to: NSPoint(x: targetX, y: currentOrigin.y))
            scrollView.reflectScrolledClipView(clipView)
        } else {
            // Discrete mouse wheel: accumulate targetX and ease smoothly at 120Hz for buttery inertia
            let rawStep = -dy * 10.0
            let stride: CGFloat = abs(rawStep) < 130 ? (rawStep >= 0 ? 130 : -130) : rawStep
            let base = targetScrollX ?? clipView.bounds.origin.x
            targetScrollX = min(max(0, base + stride), maxX)
            startSmoothScrollIfNeeded()
        }
        return nil
    }

    func resignSearchFocus() {
        appState?.isSearchFocused = false
        panel?.makeFirstResponder(nil)
    }

    func scrollCardsToStart(animated: Bool) {
        guard let panel, let scrollView = findCardsScrollView(in: panel.contentView) else { return }
        if !animated {
            stopSmoothScroll()
            let clipView = scrollView.contentView
            clipView.scroll(to: NSPoint(x: 0, y: clipView.bounds.origin.y))
            scrollView.reflectScrolledClipView(clipView)
            return
        }
        targetScrollX = 0
        startSmoothScrollIfNeeded()
    }

    /// Minimal scroll-into-view for keyboard `← / →` navigation using exact card geometry (18pt margin, 256pt card, 14pt spacing).
    /// Leaves the strip completely stationary if the target card is already fully inside the viewport,
    /// and glides just enough to reveal the card (never yanking it to screen center).
    private func ensureSelectedCardVisible(in appState: AppState) {
        guard let panel,
              let selectedID = appState.selectedClipID,
              let idx = appState.clips.firstIndex(where: { $0.id == selectedID }),
              let scrollView = findCardsScrollView(in: panel.contentView) else {
            return
        }

        let cardWidth: CGFloat = 256
        let cardSpacing: CGFloat = 14
        let edgeMargin: CGFloat = 18
        let cardMinX = edgeMargin + CGFloat(idx) * (cardWidth + cardSpacing)
        let cardMaxX = cardMinX + cardWidth
        let desiredLeft = max(0, cardMinX - edgeMargin)
        let desiredRight = cardMaxX + edgeMargin

        let clipView = scrollView.contentView
        let visibleWidth = clipView.bounds.width
        let docWidth = scrollView.documentView?.frame.width ?? 0
        let maxX = max(0, docWidth - visibleWidth)
        let effectiveMinX = targetScrollX ?? clipView.bounds.origin.x
        let effectiveMaxX = effectiveMinX + visibleWidth

        if desiredLeft < effectiveMinX {
            targetScrollX = min(max(0, desiredLeft), maxX)
            startSmoothScrollIfNeeded()
        } else if desiredRight > effectiveMaxX {
            targetScrollX = min(max(0, desiredRight - visibleWidth), maxX)
            startSmoothScrollIfNeeded()
        }
    }

    private func startSmoothScrollIfNeeded() {
        guard smoothScrollTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.stepSmoothScroll()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        smoothScrollTimer = timer
    }

    private func stepSmoothScroll() {
        guard let panel,
              let target = targetScrollX,
              let scrollView = findCardsScrollView(in: panel.contentView) else {
            stopSmoothScroll()
            return
        }

        let clipView = scrollView.contentView
        let docWidth = scrollView.documentView?.frame.width ?? 0
        let maxX = max(0, docWidth - clipView.bounds.width)
        let clampedTarget = min(max(0, target), maxX)
        let currentOrigin = clipView.bounds.origin
        let diff = clampedTarget - currentOrigin.x

        if abs(diff) < 0.75 {
            clipView.scroll(to: NSPoint(x: clampedTarget, y: currentOrigin.y))
            scrollView.reflectScrolledClipView(clipView)
            stopSmoothScroll()
            return
        }

        let nextX = currentOrigin.x + diff * 0.24
        clipView.scroll(to: NSPoint(x: nextX, y: currentOrigin.y))
        scrollView.reflectScrolledClipView(clipView)
    }

    private func stopSmoothScroll() {
        smoothScrollTimer?.invalidate()
        smoothScrollTimer = nil
        targetScrollX = nil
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

    private func handleStandardTextEditShortcut(
        textView: NSTextView,
        flags: NSEvent.ModifierFlags,
        keyCode: Int
    ) -> Bool {
        if flags == .command {
            switch keyCode {
            case kVK_ANSI_A: textView.selectAll(nil); return true
            case kVK_ANSI_C: textView.copy(nil); return true
            case kVK_ANSI_X: textView.cut(nil); return true
            case kVK_ANSI_V: textView.paste(nil); return true
            case kVK_ANSI_Z: textView.undoManager?.undo(); return true
            default: return false
            }
        }
        if flags == [.command, .shift], keyCode == kVK_ANSI_Z {
            textView.undoManager?.redo()
            return true
        }
        return false
    }

    private func handleQuickPasteShortcut(
        flags: NSEvent.ModifierFlags,
        keyCode: Int,
        appState: AppState
    ) -> Bool {
        guard flags == .command || flags == [.command, .shift] else { return false }
        let numberKeyCodes = [
            kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3,
            kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6,
            kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9
        ]
        guard let index = numberKeyCodes.firstIndex(of: keyCode) else { return false }
        let plainOnly = flags.contains(.shift)
        appState.pasteItem(at: index, plainTextOnly: plainOnly) { [weak self] in
            self?.hide(immediately: true)
        }
        return true
    }

    private func handleLocalKeyDown(_ event: NSEvent, appState: AppState) -> NSEvent? {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let keyCode = Int(event.keyCode)

        // 1. Respect active IME composition (Chinese Pinyin / Japanese / Korean) in panel or popover:
        //    never steal Space, Enter, Esc, Arrows, or Backspace while marked text is active.
        let activeTextView = (event.window?.firstResponder as? NSTextView) ?? (panel?.firstResponder as? NSTextView)
        if let activeTextView, activeTextView.hasMarkedText() {
            return event
        }

        // 2. While the "New Pinboard" popover is open (whether events arrive via panel or child NSPopoverWindow):
        //    Esc closes only the popover, Cmd+A/C/X/V/Z edits text, and all other keys go untouched to the TextField!
        if appState.isCreatingPinboard {
            if keyCode == kVK_Escape {
                appState.isCreatingPinboard = false
                return nil
            }
            if let activeTextView,
               handleStandardTextEditShortcut(textView: activeTextView, flags: flags, keyCode: keyCode) {
                return nil
            }
            return event
        }

        // 3. Never hijack keys directed at other windows (Settings, alerts, etc.)
        if event.window != panel {
            return event
        }

        // 4. Esc: close active modal overlay -> clear search -> close drawer
        if keyCode == kVK_Escape {
            if appState.deletingPinboard != nil {
                appState.deletingPinboard = nil
                return nil
            }
            if appState.renamingItem != nil {
                appState.renamingItem = nil
                return nil
            }
            if appState.previewingItem != nil {
                appState.previewingItem = nil
                return nil
            }
            if !appState.searchQuery.isEmpty {
                appState.searchQuery = ""
                resignSearchFocus()
                return nil
            }
            hide()
            return nil
        }

        // 5. Delete-pinboard confirmation overlay is strictly modal (block all other keys)
        if appState.deletingPinboard != nil {
            return nil
        }

        // 6. Inline rename overlay: route Cmd+A/C/X/V/Z; pass all other keys untouched to its TextField
        if appState.renamingItem != nil {
            if let textView = panel?.firstResponder as? NSTextView,
               handleStandardTextEditShortcut(textView: textView, flags: flags, keyCode: keyCode) {
                return nil
            }
            return event
        }

        // 7. Quick Preview overlay is active:
        //    Space closes; Enter / ⇧Enter pastes previewed item; ⌘C/⌘A copy selectable preview text; block stray shortcuts.
        if let previewItem = appState.previewingItem {
            if flags.isEmpty && keyCode == kVK_Space {
                appState.previewingItem = nil
                return nil
            }
            if keyCode == kVK_Return || keyCode == kVK_ANSI_KeypadEnter {
                let plainOnly = flags.contains(.shift)
                appState.previewingItem = nil
                appState.pasteItem(previewItem, plainTextOnly: plainOnly) { [weak self] in
                    self?.hide(immediately: true)
                }
                return nil
            }
            if flags == .command && (keyCode == kVK_ANSI_C || keyCode == kVK_ANSI_A) {
                return event
            }
            return nil
        }

        // 7. Search bar focused: preserve native text editing (including ⌘⌫ and ⌘← when non-empty)
        //    while keeping Paste-style fast Enter / ⌘1–9 paste.
        if let textView = panel?.firstResponder as? NSTextView {
            if handleStandardTextEditShortcut(textView: textView, flags: flags, keyCode: keyCode) {
                return nil
            }
            if flags == .command && keyCode == kVK_ANSI_F {
                return nil
            }
            if handleQuickPasteShortcut(flags: flags, keyCode: keyCode, appState: appState) {
                return nil
            }
            if keyCode == kVK_Return || keyCode == kVK_ANSI_KeypadEnter {
                let plainOnly = flags.contains(.shift)
                appState.pasteSelectedClip(plainTextOnly: plainOnly) { [weak self] in
                    self?.hide(immediately: true)
                }
                return nil
            }
            if keyCode == kVK_DownArrow || keyCode == kVK_Tab {
                resignSearchFocus()
                return nil
            }
            if (flags.isEmpty && keyCode == kVK_Home)
                || (flags == .command && keyCode == kVK_LeftArrow && appState.searchQuery.isEmpty) {
                appState.jumpToFirst()
                scrollCardsToStart(animated: true)
                return nil
            }
            if flags == .command && (keyCode == kVK_Delete || keyCode == kVK_ForwardDelete) && appState.searchQuery.isEmpty {
                appState.deleteSelectedClip()
                return nil
            }
            if flags.isEmpty && keyCode == kVK_Space && appState.searchQuery.isEmpty {
                resignSearchFocus()
                appState.togglePreviewForSelected()
                return nil
            }
            if flags.isEmpty && keyCode == kVK_LeftArrow && appState.searchQuery.isEmpty {
                appState.selectPrevious()
                ensureSelectedCardVisible(in: appState)
                return nil
            }
            if flags.isEmpty && keyCode == kVK_RightArrow && appState.searchQuery.isEmpty {
                appState.selectNext()
                ensureSelectedCardVisible(in: appState)
                return nil
            }
            return event
        }

        // 8. Default card navigation mode
        if (flags == .command && keyCode == kVK_LeftArrow) || (flags.isEmpty && keyCode == kVK_Home) {
            appState.jumpToFirst()
            scrollCardsToStart(animated: true)
            return nil
        }
        if flags == .command && keyCode == kVK_ANSI_F {
            appState.isSearchFocused = true
            return nil
        }
        if handleQuickPasteShortcut(flags: flags, keyCode: keyCode, appState: appState) {
            return nil
        }
        if flags == .command && (keyCode == kVK_Delete || keyCode == kVK_ForwardDelete) {
            appState.deleteSelectedClip()
            return nil
        }
        if keyCode == kVK_Return || keyCode == kVK_ANSI_KeypadEnter {
            let plainOnly = flags.contains(.shift)
            appState.pasteSelectedClip(plainTextOnly: plainOnly) { [weak self] in
                self?.hide(immediately: true)
            }
            return nil
        }

        switch keyCode {
        case kVK_LeftArrow:
            appState.selectPrevious()
            ensureSelectedCardVisible(in: appState)
            return nil
        case kVK_RightArrow:
            appState.selectNext()
            ensureSelectedCardVisible(in: appState)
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
