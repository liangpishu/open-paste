import AppKit
import Carbon
import OpenPasteCore
import SwiftUI

struct SettingsView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var settings: SettingsStore

    @State private var newBundleID = ""
    @State private var showClearAllConfirm = false
    @State private var isRecordingHotKey = false

    private let hotKeyPresets: [(String, HotKeyConfig)] = [
        ("⇧⌘V（推荐，同 Paste）", .defaultShiftCommandV),
        ("⌥⌘V", HotKeyConfig(keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(cmdKey | optionKey))),
        ("⌃⌘V", HotKeyConfig(keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(cmdKey | controlKey))),
        ("⇧⌥V", HotKeyConfig(keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(shiftKey | optionKey)))
    ]

    var body: some View {
        TabView {
            generalTab
                .tabItem {
                    Label("通用", systemImage: "gearshape")
                }

            storageTab
                .tabItem {
                    Label("存储与历史", systemImage: "internaldrive")
                }

            privacyTab
                .tabItem {
                    Label("隐私忽略", systemImage: "hand.raised")
                }
        }
        .frame(width: 500, height: 370)
        .padding(14)
        .onAppear {
            appState.refreshStats()
        }
    }

    private var generalTab: some View {
        Form {
            Section("唤起快捷键") {
                HStack {
                    Text("当前快捷键")
                    Spacer()
                    Text(settings.hotKey.displayString)
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color.accentColor.opacity(0.14))
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }

                Picker("快速切换预设", selection: $settings.hotKey) {
                    ForEach(hotKeyPresets, id: \.1.displayString) { label, config in
                        Text(label).tag(config)
                    }
                }
            }

            Section("粘贴行为") {
                Toggle("选中卡片后自动粘贴到原应用", isOn: $settings.autoPasteEnabled)
                Toggle("默认以纯文本粘贴（去除富文本样式）", isOn: $settings.pasteAsPlainTextByDefault)
                Toggle("登录 macOS 时自动启动", isOn: $settings.launchAtLogin)
            }

            Section("辅助功能权限") {
                HStack {
                    Image(systemName: appState.hasAccessibilityPermission ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(appState.hasAccessibilityPermission ? .green : .orange)
                    Text(appState.hasAccessibilityPermission ? "已授权：回车自动粘贴已启用" : "未授权：仅写入剪贴板，需手动 ⌘V")
                        .font(.system(size: 12.5))
                    Spacer()
                    if !appState.hasAccessibilityPermission {
                        Button("前往授权") {
                            PasteEngine.requestAccessibilityPermissionPrompt()
                            PasteEngine.openAccessibilitySettings()
                        }
                    }
                    Button("刷新状态") {
                        appState.refreshStats()
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var storageTab: some View {
        Form {
            Section("容量与保护") {
                Picker("最大保留历史条数（不含固定分组）", selection: $settings.maxHistoryCount) {
                    Text("200 条").tag(200)
                    Text("500 条").tag(500)
                    Text("1,000 条").tag(1000)
                    Text("3,000 条").tag(3000)
                    Text("5,000 条").tag(5000)
                }

                HStack {
                    Text("当前已存条目")
                    Spacer()
                    Text("\(appState.totalSavedCount) 条")
                        .foregroundStyle(.secondary)
                }

                HStack {
                    Text("本地附件与图片缓存")
                    Spacer()
                    Text(ClipItem.formatBytes(appState.diskUsageBytes))
                        .foregroundStyle(.secondary)
                }
            }

            Section("清理操作") {
                HStack {
                    Button("清空未固定历史") {
                        appState.clearHistory(keepPinned: true)
                    }
                    Spacer()
                    Button("清空全部历史（含固定分组）", role: .destructive) {
                        showClearAllConfirm = true
                    }
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("确定清空全部历史记录吗？", isPresented: $showClearAllConfirm) {
            Button("全部清空", role: .destructive) {
                appState.clearHistory(keepPinned: false)
            }
            Button("取消", role: .cancel) {}
        }
    }

    private var privacyTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("来自以下应用的复制内容将被自动忽略（密码管理器默认已忽略，同时会自动过滤系统隐藏标记内容）：")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)

            List {
                ForEach(settings.ignoredBundleIDs, id: \.self) { bundleID in
                    HStack {
                        if let icon = AppColorExtractor.shared.appIcon(forBundleID: bundleID) {
                            Image(nsImage: icon)
                                .resizable()
                                .frame(width: 18, height: 18)
                        }
                        Text(bundleID)
                            .font(.system(size: 12, design: .monospaced))
                        Spacer()
                        Button(role: .destructive) {
                            settings.ignoredBundleIDs.removeAll { $0 == bundleID }
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .foregroundStyle(.red.opacity(0.8))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))

            HStack(spacing: 8) {
                TextField("输入 Bundle ID（如 com.tencent.xinWeChat）", text: $newBundleID)
                    .textFieldStyle(.roundedBorder)
                Button("添加") {
                    let trimmed = newBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty, !settings.ignoredBundleIDs.contains(trimmed) else { return }
                    settings.ignoredBundleIDs.append(trimmed)
                    newBundleID = ""
                }
                .disabled(newBundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }
}
