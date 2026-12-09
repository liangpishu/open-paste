import AppKit
import SwiftUI

/// Click-through, non-activating floating HUD capsule for notifying the user when
/// a clipboard capture is skipped/fails or when pasting encounters an issue while the drawer is hidden.
@MainActor
final class FloatingNoticeHUD {
    private var panel: NSPanel?
    private var dismissTask: Task<Void, Never>?

    func show(message: String, duration: TimeInterval = 2.8) {
        dismissTask?.cancel()

        let contentView = NSHostingView(rootView: FloatingNoticeHUDView(message: message))
        let fitting = contentView.fittingSize
        let width = min(max(fitting.width + 8, 220), 540)
        let height = max(fitting.height, 38)

        let mouseLocation = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens[0]
        let visible = screen.visibleFrame
        let targetRect = NSRect(
            x: visible.midX - width / 2,
            y: visible.minY + 28,
            width: width,
            height: height
        )

        let hudPanel: NSPanel
        if let existing = panel {
            hudPanel = existing
        } else {
            let p = NSPanel(
                contentRect: targetRect,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.isFloatingPanel = true
            p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 2)
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.ignoresMouseEvents = true
            p.hidesOnDeactivate = false
            self.panel = p
            hudPanel = p
        }

        hudPanel.contentView = contentView
        hudPanel.setFrame(targetRect, display: true)
        hudPanel.alphaValue = 0.0
        hudPanel.orderFrontRegardless()

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            hudPanel.animator().alphaValue = 1.0
        }

        dismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            guard !Task.isCancelled, let self, let panel = self.panel else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.24
                panel.animator().alphaValue = 0.0
            }, completionHandler: {
                Task { @MainActor in
                    panel.orderOut(nil)
                }
            })
        }
    }
}

private struct FloatingNoticeHUDView: View {
    let message: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.orange)
            Text(message)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(2)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(
            Capsule(style: .continuous)
                .fill(Color.black.opacity(0.84))
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8)
                )
        )
    }
}
