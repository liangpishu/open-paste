import AppKit
import OpenPasteCore
import SwiftUI

@main
@MainActor
final class OpenPasteAppDelegate: NSObject, NSApplicationDelegate {
    private var appState: AppState!
    private var drawerController: DrawerWindowController!
    private var noticeHUD = FloatingNoticeHUD()
    private var statusItem: NSStatusItem!
    private var settingsWindow: NSWindow?

    static func main() {
        let app = NSApplication.shared
        let delegate = OpenPasteAppDelegate()
        app.delegate = delegate
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Run as menu-bar accessory app: no Dock icon, never steals menu bar or exits full-screen spaces
        NSApp.setActivationPolicy(.accessory)
        setupEditMainMenu()

        do {
            appState = try AppState()
        } catch {
            let alert = NSAlert()
            alert.messageText = "OpenPaste 初始化失败"
            alert.informativeText = error.localizedDescription
            alert.runModal()
            NSApp.terminate(nil)
            return
        }

        drawerController = DrawerWindowController(appState: appState)
        appState.onOpenSettings = { [weak self] in
            self?.openSettingsWindow()
        }
        appState.onShortcutChanged = { [weak self] in
            self?.updateStatusBarTooltipAndMenu()
        }
        appState.onGlobalNotice = { [weak self] message in
            guard let self else { return }
            // When the drawer is closed (or just closed after pasting), surface a non-intrusive floating HUD
            if !self.drawerController.isShown {
                self.noticeHUD.show(message: message)
            }
        }

        // Start clipboard monitoring
        appState.monitor.start()

        // Register global hotkey via KeyboardShortcuts (default ⇧⌘V)
        appState.hotKeyManager.register { [weak self] in
            Task { @MainActor in
                self?.drawerController.toggle()
            }
        }

        setupStatusBarItem()

        // Silently prewarm the hidden drawer & app icons shortly after launch so first ⇧⌘V opens instantly
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.drawerController?.prewarm()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        appState?.stopSoundMonitor()
        appState?.monitor.stop()
        appState?.hotKeyManager.unregister()
    }

    /// Installs standard Edit menu key equivalents (⌘A/C/V/X/Z) so TextFields in Settings and popovers work natively.
    private func setupEditMainMenu() {
        let mainMenu = NSMenu()
        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApp.mainMenu = mainMenu
    }

    private func setupStatusBarItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            let image = NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: "OpenPaste")
            image?.isTemplate = true
            button.image = image
        }
        updateStatusBarTooltipAndMenu()
    }

    private func updateStatusBarTooltipAndMenu() {
        statusItem?.button?.toolTip = "OpenPaste (\(appState.hotKeyManager.currentDisplayString))"
        rebuildStatusMenu()
    }

    private func rebuildStatusMenu() {
        let menu = NSMenu()

        let openItem = NSMenuItem(
            title: "打开剪贴板抽屉 (\(appState.hotKeyManager.currentDisplayString))",
            action: #selector(toggleDrawerFromMenu),
            keyEquivalent: ""
        )
        openItem.target = self
        menu.addItem(openItem)

        let pauseTitle = appState.isMonitoringPaused ? "恢复监听剪贴板" : "暂停监听剪贴板"
        let pauseItem = NSMenuItem(title: pauseTitle, action: #selector(togglePauseFromMenu), keyEquivalent: "")
        pauseItem.target = self
        menu.addItem(pauseItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "偏好设置…", action: #selector(openSettingsFromMenu), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let clearItem = NSMenuItem(title: "清空未固定历史", action: #selector(clearUnpinnedFromMenu), keyEquivalent: "")
        clearItem.target = self
        menu.addItem(clearItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出 OpenPaste", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    @objc private func toggleDrawerFromMenu() {
        drawerController.toggle()
    }

    @objc private func togglePauseFromMenu() {
        appState.togglePauseMonitoring()
        if let button = statusItem.button {
            let symbol = appState.isMonitoringPaused ? "doc.on.clipboard.fill" : "doc.on.clipboard"
            let img = NSImage(systemSymbolName: symbol, accessibilityDescription: "OpenPaste")
            img?.isTemplate = true
            button.image = img
            button.appearsDisabled = appState.isMonitoringPaused
        }
        rebuildStatusMenu()
    }

    @objc private func openSettingsFromMenu() {
        openSettingsWindow()
    }

    @objc private func clearUnpinnedFromMenu() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "确定清空所有未固定历史记录吗？"
        alert.informativeText = "固定在分组（Pinboards）中的内容将被保留，此操作无法撤销。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "取消")
        let confirmButton = alert.addButton(withTitle: "清空未固定历史")
        confirmButton.hasDestructiveAction = true
        confirmButton.keyEquivalent = ""
        if alert.runModal() == .alertSecondButtonReturn {
            appState.clearHistory(keepPinned: true)
        }
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    private func openSettingsWindow() {
        appState.refreshStats()
        if let settingsWindow {
            settingsWindow.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 540),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "OpenPaste 偏好设置"
        window.center()
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(
            rootView: SettingsView(appState: appState, settings: appState.settings)
        )
        self.settingsWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
