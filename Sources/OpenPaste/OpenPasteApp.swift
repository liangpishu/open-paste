import AppKit
import OpenPasteCore
import SwiftUI

@main
@MainActor
final class OpenPasteAppDelegate: NSObject, NSApplicationDelegate {
    private var appState: AppState!
    private var drawerController: DrawerWindowController!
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

        // Start clipboard monitoring
        appState.monitor.start()

        // Register global hotkey (default ⇧⌘V) and observe updates
        registerCurrentHotKey()
        appState.settings.onHotKeyChanged = { [weak self] _ in
            Task { @MainActor in
                self?.registerCurrentHotKey()
                self?.rebuildStatusMenu()
            }
        }

        setupStatusBarItem()
    }

    func applicationWillTerminate(_ notification: Notification) {
        appState?.monitor.stop()
        appState?.hotKeyManager.unregister()
    }

    private func registerCurrentHotKey() {
        appState.hotKeyManager.register(config: appState.settings.hotKey) { [weak self] in
            Task { @MainActor in
                self?.drawerController.toggle()
            }
        }
    }

    private func setupStatusBarItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            let image = NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: "OpenPaste")
            image?.isTemplate = true
            button.image = image
            button.toolTip = "OpenPaste (\(appState.settings.hotKey.displayString))"
        }
        rebuildStatusMenu()
    }

    private func rebuildStatusMenu() {
        let menu = NSMenu()

        let openItem = NSMenuItem(
            title: "打开剪贴板抽屉 (\(appState.settings.hotKey.displayString))",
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
        appState.clearHistory(keepPinned: true)
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    private func openSettingsWindow() {
        if let settingsWindow {
            settingsWindow.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 410),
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
