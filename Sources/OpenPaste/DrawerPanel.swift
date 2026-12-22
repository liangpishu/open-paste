import AppKit
import Carbon
import OpenPasteCore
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
        // Disable CPU WindowServer shadow recomputation so CoreAnimation runs at native 120Hz ProMotion
        hasShadow = false
        hidesOnDeactivate = false
        isMovable = false
        animationBehavior = .none
    }
}

@MainActor
final class DrawerWindowController {
    private var panel: NonActivatingDrawerPanel?
    private var slideContainer: TopRoundedVisualEffectView?
    private var globalClickMonitor: Any?
    private var localKeyMonitor: Any?
    private var localScrollMonitor: Any?
    private var textBeginEditingObserver: NSObjectProtocol?
    private var smoothScrollTimer: Timer?
    private var targetScrollX: CGFloat?
    private var isVisible = false
    private var animationGeneration = 0
    private var collapseInitialSearchSelection = false
    private let panelHeight: CGFloat = 348

    private weak var appState: AppState?
    private var lastFrontmostApp: NSRunningApplication?

    init(appState: AppState) {
        self.appState = appState
    }

    var isShown: Bool { isVisible }

    /// Silently constructs the hidden drawer panel, Retina corner mask, SwiftUI view hierarchy,
    /// and initial source-app icon cache shortly after launch so the very first `⇧⌘V` opens instantly.
    func prewarm() {
        guard panel == nil, !isVisible, let appState else { return }
        let screen = activeScreenForCursor()
        ensurePanelCreated(for: screen.frame, appState: appState)
        panel?.contentView?.layoutSubtreeIfNeeded()

        // Warm icon cache for the first few unique source apps (instant header rendering on first open)
        var seen = Set<String>()
        for clip in appState.clips.prefix(10) {
            if let bid = clip.sourceAppBundleID, seen.insert(bid).inserted {
                _ = AppColorExtractor.shared.appIcon(forBundleID: bid)
                if seen.count >= 6 { break }
            }
        }
    }

    func toggle() {
        if isVisible {
            hide()
        } else {
            show()
        }
    }

    private func ensurePanelCreated(for screenFrame: NSRect, appState: AppState) {
        guard panel == nil else { return }
        let targetRect = NSRect(
            x: screenFrame.minX,
            y: screenFrame.minY,
            width: screenFrame.width,
            height: panelHeight
        )
        let newPanel = NonActivatingDrawerPanel(contentRect: targetRect)
        let drawerView = DrawerView(
            appState: appState,
            onDismiss: { [weak self] in self?.hide(immediately: false) },
            onDismissForPaste: { [weak self] in self?.hide(immediately: true) },
            onScrollToFirst: { [weak self] in self?.scrollCardsToStart(animated: true) },
            onResetScrollImmediately: { [weak self] in self?.scrollCardsToStart(animated: false) },
            onBlurSearch: { [weak self] in self?.resignSearchFocus() }
        )

        let rootView = NSView(frame: NSRect(origin: .zero, size: targetRect.size))
        rootView.wantsLayer = true
        rootView.layer?.masksToBounds = true
        rootView.layer?.backgroundColor = NSColor.clear.cgColor
        rootView.autoresizingMask = [.width, .height]

        let container = TopRoundedVisualEffectView(
            frame: rootView.bounds,
            topCornerRadius: 18
        )
        container.wantsLayer = true
        container.autoresizingMask = [.width, .height]

        let hosting = FirstMouseHostingView(rootView: drawerView)
        hosting.frame = container.bounds
        hosting.autoresizingMask = [.width, .height]
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        container.addSubview(hosting)

        rootView.addSubview(container)
        newPanel.contentView = rootView
        self.panel = newPanel
        self.slideContainer = container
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
        let targetRect = NSRect(
            x: screenFrame.minX,
            y: screenFrame.minY,
            width: screenFrame.width,
            height: panelHeight
        )

        ensurePanelCreated(for: screenFrame, appState: appState)
        guard let panel, let slideContainer, let containerLayer = slideContainer.layer else { return }

        animationGeneration &+= 1
        containerLayer.removeAllAnimations()
        // Reset transform to identity BEFORE any frame update (required by CoreAnimation)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        containerLayer.transform = CATransform3DIdentity
        containerLayer.opacity = 1.0
        CATransaction.commit()

        if panel.frame != targetRect {
            panel.setFrame(targetRect, display: false)
        }
        // Always start at the newest (first) card when reopening the drawer
        scrollCardsToStart(animated: false)

        // orderFrontRegardless + makeKey keeps the frontmost app active while letting the panel receive keys
        panel.alphaValue = 1.0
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

        // Native GPU CoreAnimation slide-up (runs at full 120Hz ProMotion with zero WindowServer frame-resize IPC)
        let startTransform = CATransform3DMakeTranslation(0, -panelHeight * 0.72, 0)
        let slideAnim = CABasicAnimation(keyPath: "transform")
        slideAnim.fromValue = NSValue(caTransform3D: startTransform)
        slideAnim.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        slideAnim.duration = 0.21
        slideAnim.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)

        let fadeAnim = CABasicAnimation(keyPath: "opacity")
        fadeAnim.fromValue = Float(0.0)
        fadeAnim.toValue = Float(1.0)
        fadeAnim.duration = 0.14
        fadeAnim.timingFunction = CAMediaTimingFunction(name: .easeOut)

        containerLayer.add(slideAnim, forKey: "drawerSlide")
        containerLayer.add(fadeAnim, forKey: "drawerFade")

        installMonitors()
    }

    func hide(immediately: Bool = false) {
        guard isVisible, let panel else { return }
        isVisible = false
        appState?.isDrawerVisible = false
        stopSmoothScroll()
        removeMonitors()
        if appState?.previewingItem != nil { appState?.previewingItem = nil }
        if appState?.renamingItem != nil { appState?.renamingItem = nil }
        if appState?.deletingPinboard != nil { appState?.deletingPinboard = nil }
        if appState?.isCreatingPinboard == true { appState?.isCreatingPinboard = false }
        if appState?.editingPinboard != nil { appState?.editingPinboard = nil }

        animationGeneration &+= 1
        let gen = animationGeneration

        if immediately || slideContainer?.layer == nil {
            // Immediately release Key Window back to the target app so synthetic ⌘V lands in its editor
            if let layer = slideContainer?.layer {
                layer.removeAllAnimations()
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                layer.transform = CATransform3DIdentity
                layer.opacity = 1.0
                CATransaction.commit()
            }
            panel.orderOut(nil)
            return
        }

        guard let containerLayer = slideContainer?.layer else {
            panel.orderOut(nil)
            return
        }

        let currentTransform = containerLayer.presentation()?.transform ?? containerLayer.transform
        let currentOpacity = containerLayer.presentation()?.opacity ?? containerLayer.opacity
        let endTransform = CATransform3DMakeTranslation(0, -panelHeight * 0.72, 0)

        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            Task { @MainActor in
                guard let self, self.animationGeneration == gen, !self.isVisible else { return }
                self.panel?.orderOut(nil)
                if let layer = self.slideContainer?.layer {
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    layer.transform = CATransform3DIdentity
                    layer.opacity = 1.0
                    CATransaction.commit()
                }
            }
        }

        let slideAnim = CABasicAnimation(keyPath: "transform")
        slideAnim.fromValue = NSValue(caTransform3D: currentTransform)
        slideAnim.toValue = NSValue(caTransform3D: endTransform)
        slideAnim.duration = 0.14
        slideAnim.timingFunction = CAMediaTimingFunction(name: .easeIn)

        let fadeAnim = CABasicAnimation(keyPath: "opacity")
        fadeAnim.fromValue = currentOpacity
        fadeAnim.toValue = Float(0.0)
        fadeAnim.duration = 0.12
        fadeAnim.timingFunction = CAMediaTimingFunction(name: .easeIn)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        containerLayer.transform = endTransform
        containerLayer.opacity = 0.0
        CATransaction.commit()

        containerLayer.add(slideAnim, forKey: "drawerSlide")
        containerLayer.add(fadeAnim, forKey: "drawerFade")
        CATransaction.commit()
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

        textBeginEditingObserver = NotificationCenter.default.addObserver(
            forName: NSText.didBeginEditingNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let textView = notification.object as? NSTextView
            Task { @MainActor [weak self] in
                guard let self, self.isVisible, self.collapseInitialSearchSelection,
                      let textView, textView.window == self.panel else { return }
                self.collapseSearchSelectionToEndIfNeeded(textView: textView)
            }
        }
    }

    private func removeMonitors() {
        collapseInitialSearchSelection = false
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
        if let textBeginEditingObserver {
            NotificationCenter.default.removeObserver(textBeginEditingObserver)
            self.textBeginEditingObserver = nil
        }
    }

    /// Translates vertical mouse wheel (with 120Hz smooth inertia) and vertical trackpad scroll
    /// into fast, silky horizontal card scrolling while leaving native horizontal swipes untouched.
    private func handleLocalScrollWheel(_ event: NSEvent, appState: AppState) -> NSEvent? {
        guard let panel, event.window == panel else { return event }
        guard appState.previewingItem == nil,
              appState.renamingItem == nil,
              appState.deletingPinboard == nil,
              !appState.isCreatingPinboard,
              appState.editingPinboard == nil else { return event }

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
        if clipView.bounds.origin.x > maxX {
            stopSmoothScroll()
            clipView.scroll(to: NSPoint(x: maxX, y: clipView.bounds.origin.y))
            scrollView.reflectScrolledClipView(clipView)
        }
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
        collapseInitialSearchSelection = false
        appState?.isSearchFocused = false
        panel?.makeFirstResponder(nil)
    }

    /// Cancels AppKit's automatic select-all when a non-empty `NSTextField` receives focus via type-to-search,
    /// placing the caret cleanly at the end so the second typed character never overwrites the first.
    private func collapseSearchSelectionToEndIfNeeded(textView: NSTextView? = nil) {
        guard collapseInitialSearchSelection else { return }
        guard let tv = textView ?? (panel?.firstResponder as? NSTextView),
              tv.window == panel,
              !tv.hasMarkedText() else {
            return
        }
        let end = (tv.string as NSString).length
        guard end > 0 else { return }
        if tv.selectedRange().length == end {
            tv.setSelectedRange(NSRange(location: end, length: 0))
        }
        collapseInitialSearchSelection = false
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

        // 2. While the Pinboard create/edit popover is open (whether events arrive via panel or child NSPopoverWindow):
        //    Esc closes only the popover, Cmd+A/C/X/V/Z edits text, and all other keys go untouched to the TextField!
        if appState.isCreatingPinboard || appState.editingPinboard != nil {
            if keyCode == kVK_Escape {
                appState.isCreatingPinboard = false
                appState.editingPinboard = nil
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
                collapseInitialSearchSelection = false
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
            // Synchronous fallback for blazing-fast typing: collapse auto-select-all right before the 2nd key lands
            collapseSearchSelectionToEndIfNeeded(textView: textView)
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
                collapseInitialSearchSelection = true
                appState.isSearchFocused = true
                appState.searchQuery.append(chars)
                DispatchQueue.main.async { [weak self] in
                    self?.collapseSearchSelectionToEndIfNeeded()
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
                    self?.collapseSearchSelectionToEndIfNeeded()
                }
                return nil
            }
            return event
        }
    }
}
