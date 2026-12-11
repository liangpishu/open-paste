import AppKit
import KeyboardShortcuts
import OpenPasteCore
import SwiftUI

struct SettingsView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var settings: SettingsStore

    @State private var newBundleID = ""
    @State private var showClearUnpinnedConfirm = false
    @State private var showClearAllConfirm = false
    @State private var pendingRetentionChange: (days: Int, maxCount: Int, affectedCount: Int)?
    @State private var showRetentionConfirm = false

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
        .frame(width: 500, height: 520)
        .padding(14)
        .onAppear {
            appState.refreshStats()
        }
        .task {
            // Lightweight zero-I/O permission polling only while Settings is visible; exits cleanly once granted
            while !Task.isCancelled && !appState.hasAccessibilityPermission {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard !Task.isCancelled else { break }
                let isSettingsVisible = NSApp.windows.contains { $0.title == "OpenPaste 偏好设置" && $0.isVisible }
                if isSettingsVisible {
                    appState.refreshAccessibilityPermission()
                }
            }
        }
    }

    private var generalTab: some View {
        Form {
            Section("唤起快捷键") {
                KeyboardShortcuts.Recorder("唤起剪贴板抽屉", name: .toggleDrawer) { _ in
                    appState.onShortcutChanged?()
                }

                HStack {
                    Text("点击右侧录制框可直接按下任意组合键")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("恢复默认 (⇧⌘V)") {
                        KeyboardShortcuts.reset(.toggleDrawer)
                        appState.onShortcutChanged?()
                    }
                    .controlSize(.small)
                }
            }

            Section("粘贴与链接") {
                Toggle("选中卡片后自动粘贴到原应用", isOn: $settings.autoPasteEnabled)
                Toggle("默认以纯文本粘贴（去除富文本样式）", isOn: $settings.pasteAsPlainTextByDefault)
                Toggle("复制与粘贴音效反馈", isOn: $settings.soundEffectsEnabled)
                if settings.soundEffectsEnabled {
                    Picker("音效风格", selection: $settings.soundEffectStyle) {
                        ForEach(SoundEffectStyle.allCases, id: \.self) { style in
                            Text(style.displayName).tag(style)
                        }
                    }
                    HStack(spacing: 10) {
                        Text("音效音量")
                        Slider(value: $settings.soundEffectVolume, in: 0.2...1.0, step: 0.05)
                        Text("\(Int(round(settings.soundEffectVolume * 100)))%")
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 38, alignment: .trailing)
                    }
                    HStack(spacing: 8) {
                        Text("在任意软件按 ⌘C 复制或 ⌘V 粘贴都会发声")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("试听复制") {
                            SoundEffects.shared.play(
                                .copy,
                                style: settings.soundEffectStyle,
                                volume: settings.soundEffectVolume,
                                ignoreThrottle: true
                            )
                        }
                        .controlSize(.small)
                        Button("试听粘贴") {
                            SoundEffects.shared.play(
                                .paste,
                                style: settings.soundEffectStyle,
                                volume: settings.soundEffectVolume,
                                ignoreThrottle: true
                            )
                        }
                        .controlSize(.small)
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("自动获取链接网页标题与站点图标", isOn: $settings.fetchLinkMetadata)
                    Text("开启后，复制公网 http/https 链接时会由本机直接访问目标网页提取标题与图标（不经任何第三方服务器，自动跳过内网地址及含敏感 token 的链接；关闭即可保持完全离线）。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Toggle("登录 macOS 时自动启动", isOn: $settings.launchAtLogin)
            }

            Section("辅助功能权限") {
                HStack {
                    Image(systemName: appState.hasAccessibilityPermission ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(appState.hasAccessibilityPermission ? .green : .orange)
                    Text(appState.hasAccessibilityPermission ? "已授权：双击 / 回车自动粘贴已启用" : "未授权：仅写入剪贴板，需手动 ⌘V")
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
                if !appState.hasAccessibilityPermission {
                    Text("提示：如果系统设置里开关已是蓝色但仍显示未授权（重新打包后签名哈希变化），请选中列表中的 OpenPaste 点左下角「−」移除后再重新添加。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var storageTab: some View {
        let retentionDaysBinding = Binding<Int>(
            get: { settings.retentionDays },
            set: { newDays in
                guard newDays != settings.retentionDays else { return }
                let affected = appState.estimateAffectedCount(retentionDays: newDays, maxHistoryCount: settings.maxHistoryCount)
                if affected > 0 {
                    pendingRetentionChange = (days: newDays, maxCount: settings.maxHistoryCount, affectedCount: affected)
                    showRetentionConfirm = true
                } else {
                    appState.applyRetentionPolicy(retentionDays: newDays, maxHistoryCount: settings.maxHistoryCount, notifyUser: false)
                }
            }
        )

        let maxHistoryBinding = Binding<Int>(
            get: { settings.maxHistoryCount },
            set: { newMax in
                guard newMax != settings.maxHistoryCount else { return }
                let affected = appState.estimateAffectedCount(retentionDays: settings.retentionDays, maxHistoryCount: newMax)
                if affected > 0 {
                    pendingRetentionChange = (days: settings.retentionDays, maxCount: newMax, affectedCount: affected)
                    showRetentionConfirm = true
                } else {
                    appState.applyRetentionPolicy(retentionDays: settings.retentionDays, maxHistoryCount: newMax, notifyUser: false)
                }
            }
        )

        return Form {
            Section("容量与保留策略") {
                Picker("历史保留时长（不含固定分组）", selection: retentionDaysBinding) {
                    Text("1 天").tag(1)
                    Text("7 天（1 周）").tag(7)
                    Text("14 天（2 周，默认）").tag(14)
                    Text("30 天（1 个月）").tag(30)
                    Text("90 天（3 个月）").tag(90)
                    Text("365 天（1 年）").tag(365)
                    Text("永久保留").tag(0)
                }

                Picker("最大保留历史条数（不含固定分组）", selection: maxHistoryBinding) {
                    Text("200 条").tag(200)
                    Text("500 条").tag(500)
                    Text("1,000 条").tag(1000)
                    Text("3,000 条").tag(3000)
                    Text("5,000 条").tag(5000)
                }

                Text("超过保留时长或最大条数的未固定记录会自动清理并回收缓存，固定在分组中的内容永久保留。")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)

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
                        showClearUnpinnedConfirm = true
                    }
                    Spacer()
                    Button("清空全部历史（含固定分组）", role: .destructive) {
                        showClearAllConfirm = true
                    }
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(
            "调整保留策略将立即清理 \(pendingRetentionChange?.affectedCount ?? 0) 条未固定历史，是否继续？",
            isPresented: $showRetentionConfirm,
            titleVisibility: .visible
        ) {
            Button("确认调整并清理", role: .destructive) {
                if let pending = pendingRetentionChange {
                    appState.applyRetentionPolicy(
                        retentionDays: pending.days,
                        maxHistoryCount: pending.maxCount,
                        notifyUser: true
                    )
                }
                pendingRetentionChange = nil
            }
            Button("取消", role: .cancel) {
                pendingRetentionChange = nil
            }
        }
        .confirmationDialog("确定清空所有未固定历史记录吗？", isPresented: $showClearUnpinnedConfirm) {
            Button("清空未固定历史", role: .destructive) {
                appState.clearHistory(keepPinned: true)
            }
            Button("取消", role: .cancel) {}
        }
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
