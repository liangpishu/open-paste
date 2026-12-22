import AppKit
import OpenPasteCore
import SwiftUI

struct DrawerView: View {
    @ObservedObject var appState: AppState
    let onDismiss: () -> Void
    let onDismissForPaste: () -> Void
    let onScrollToFirst: () -> Void
    let onResetScrollImmediately: () -> Void
    let onBlurSearch: () -> Void

    @FocusState private var searchFieldFocused: Bool
    @State private var clockNow = Date()
    @State private var pinboardWidths: [Int64: CGFloat] = [:]
    @State private var draggingPinboardID: Int64?
    @State private var dragInitialMinX: CGFloat = 0
    @State private var dragTranslationX: CGFloat = 0
    @State private var dragStartOrder: [Int64] = []
    @Environment(\.colorScheme) private var colorScheme

    private let pinboardSpacing: CGFloat = 6
    private let pinboardColorPresets = [
        "#3B82F6", "#10B981", "#F59E0B", "#EC4899", "#8B5CF6", "#EF4444"
    ]

    /// Matches `TopRoundedVisualEffectView`'s exact 18pt top circular arc mask so SwiftUI and AppKit align subpixel-for-subpixel.
    private var drawerShape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: 18,
            bottomLeadingRadius: 0,
            bottomTrailingRadius: 0,
            topTrailingRadius: 18,
            style: .circular
        )
    }

    var body: some View {
        ZStack {
            // Subtle adaptive tint over the panel's AppKit TopRoundedVisualEffectView backdrop
            (colorScheme == .dark ? Color.black.opacity(0.24) : Color.white.opacity(0.22))
                .allowsHitTesting(false)

            VStack(spacing: 0) {
                topBar
                cardsStrip
                bottomHintBar
            }

            if let toast = appState.toastMessage {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(Color.black.opacity(0.78))
                        .clipShape(Capsule())
                        .shadow(radius: 6)
                        .padding(.bottom, 34)
                }
                .transition(.opacity.combined(with: .move(edge: .bottom)))
                .animation(.easeOut(duration: 0.18), value: appState.toastMessage)
            }

            if let previewItem = appState.previewingItem {
                QuickPreviewOverlay(
                    item: previewItem,
                    blobStorage: appState.blobStorage,
                    onClose: { appState.previewingItem = nil },
                    onPaste: { plainOnly in
                        appState.previewingItem = nil
                        appState.pasteItem(previewItem, plainTextOnly: plainOnly, hidePanel: onDismissForPaste)
                    }
                )
                .transition(.opacity)
            }

            if let renamingItem = appState.renamingItem {
                RenameClipOverlay(
                    item: renamingItem,
                    onCancel: { appState.renamingItem = nil },
                    onSave: { newTitle in
                        appState.renamingItem = nil
                        appState.updateCustomTitle(clip: renamingItem, title: newTitle)
                    }
                )
                .transition(.opacity)
            }

            if let pendingDelete = appState.deletingPinboard {
                ConfirmDeletePinboardOverlay(
                    board: pendingDelete.board,
                    clipCount: pendingDelete.clipCount,
                    retentionDays: appState.settings.retentionDays,
                    onCancel: { appState.deletingPinboard = nil },
                    onConfirm: { appState.deletePinboard(pendingDelete.board) }
                )
                .transition(.opacity)
            }
        }
        // Subtle curved top-only highlight that follows the 18pt top corners and stays cleanly inside the clipped shape
        .overlay {
            drawerShape
                .strokeBorder(
                    colorScheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.08),
                    lineWidth: 0.8
                )
                .mask(
                    VStack(spacing: 0) {
                        LinearGradient(
                            colors: [.white, .white, .clear],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: 24)
                        Spacer(minLength: 0)
                    }
                )
                .allowsHitTesting(false)
        }
        .clipShape(drawerShape)
        .onChange(of: appState.isSearchFocused) { _, focused in
            searchFieldFocused = focused
        }
        .onChange(of: searchFieldFocused) { _, focused in
            if appState.isSearchFocused != focused {
                appState.isSearchFocused = focused
            }
        }
        .onChange(of: appState.isDrawerVisible) { _, visible in
            if !visible {
                handlePinboardDragEnded()
            }
        }
        .task(id: appState.isDrawerVisible) {
            guard appState.isDrawerVisible else { return }
            clockNow = Date()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                guard !Task.isCancelled else { return }
                clockNow = Date()
            }
        }
    }

    // MARK: - Top Bar (Search + Tabs + Pinboards + Settings)

    private var topBar: some View {
        HStack(spacing: 12) {
            // Search capsule
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.secondary)

                TextField("搜索历史、来源应用或文件名…", text: $appState.searchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .focused($searchFieldFocused)

                if !appState.searchQuery.isEmpty {
                    Button {
                        appState.searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .frame(width: 240, height: 30)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        searchFieldFocused ? Color.accentColor.opacity(0.75) : Color.clear,
                        lineWidth: 1.2
                    )
            )

            // Tabs & Pinboards
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    tabPill(title: "剪贴板历史", dotHex: nil, tab: .all)
                    tabPill(title: "文本", dotHex: nil, tab: .kind(.text))
                    tabPill(title: "富文本", dotHex: nil, tab: .kind(.richText))
                    tabPill(title: "图片", dotHex: nil, tab: .kind(.image))
                    tabPill(title: "链接", dotHex: nil, tab: .kind(.link))
                    tabPill(title: "文件", dotHex: nil, tab: .kind(.file))

                    if !appState.pinboards.isEmpty {
                        Divider()
                            .frame(height: 16)
                            .padding(.horizontal, 2)

                        HStack(spacing: pinboardSpacing) {
                            ForEach(appState.pinboards) { board in
                                pinboardTabItem(board)
                            }
                        }
                        .coordinateSpace(name: "pinboards-bar")
                        .onPreferenceChange(PinboardWidthPreferenceKey.self) { widths in
                            pinboardWidths = widths
                        }
                    }

                    Button {
                        onBlurSearch()
                        appState.previewingItem = nil
                        appState.renamingItem = nil
                        appState.deletingPinboard = nil
                        appState.editingPinboard = nil
                        appState.isCreatingPinboard = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 24)
                            .background(Color.primary.opacity(0.07))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("新建 Pinboard 分组")
                    .popover(isPresented: $appState.isCreatingPinboard, arrowEdge: .bottom) {
                        PinboardEditorPopoverView(
                            title: "新建固定分组",
                            confirmLabel: "创建",
                            colorPresets: pinboardColorPresets,
                            onCancel: { appState.isCreatingPinboard = false },
                            onSubmit: { name, colorHex in
                                appState.isCreatingPinboard = false
                                appState.createPinboard(name: name, colorHex: colorHex)
                            }
                        )
                    }
                }
                .padding(.vertical, 4)
            }

            Spacer(minLength: 8)

            // Accessibility permission prompt pill if needed
            if appState.settings.autoPasteEnabled && !appState.hasAccessibilityPermission {
                Button {
                    PasteEngine.requestAccessibilityPermissionPrompt()
                    PasteEngine.openAccessibilitySettings()
                } label: {
                    Label("开启自动粘贴权限", systemImage: "hand.raised.fill")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.orange.opacity(0.14))
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("在「系统设置 → 隐私与安全性 → 辅助功能」中勾选 OpenPaste 后即可回车自动粘贴")
            }

            // Monitoring status badge if paused
            if appState.isMonitoringPaused {
                Button {
                    appState.togglePauseMonitoring()
                } label: {
                    Label("已暂停", systemImage: "pause.circle.fill")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.yellow)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.yellow.opacity(0.15))
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }

            Button {
                appState.jumpToFirst()
                onScrollToFirst()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.left.to.line")
                        .font(.system(size: 11, weight: .semibold))
                    Text("第一条")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 9)
                .frame(height: 28)
                .background(Color.primary.opacity(0.06))
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(appState.clips.isEmpty)
            .help("回到最新第一条 (⌘← 或 Home)")

            Button {
                onDismiss()
                appState.onOpenSettings?()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .background(Color.primary.opacity(0.06))
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .help("偏好设置")
        }
        .padding(.horizontal, 18)
        .frame(height: 50)
    }

    private func tabPillLabel(title: String, dotHex: String?, isActive: Bool) -> some View {
        HStack(spacing: 5) {
            if let dotHex, let ns = AppColorExtractor.nsColor(fromHex: dotHex) {
                Circle()
                    .fill(Color(nsColor: ns))
                    .frame(width: 7, height: 7)
            }
            Text(title)
                .font(.system(size: 12, weight: isActive ? .semibold : .medium))
        }
        .foregroundStyle(isActive ? Color.white : Color.primary.opacity(0.82))
        .padding(.horizontal, 11)
        .padding(.vertical, 5)
        .background(
            Capsule()
                .fill(isActive ? Color.accentColor : Color.primary.opacity(0.07))
        )
    }

    private func tabPill(title: String, dotHex: String?, tab: DrawerTab) -> some View {
        let isActive = appState.selectedTab == tab
        return Button {
            onResetScrollImmediately()
            appState.selectedTab = tab
        } label: {
            tabPillLabel(title: title, dotHex: dotHex, isActive: isActive)
        }
        .buttonStyle(.plain)
    }

    private func pinboardTabItem(_ board: Pinboard) -> some View {
        let isActive = appState.selectedTab == .pinboard(board.id)
        let isDragging = draggingPinboardID == board.id
        let offsetX = isDragging ? currentDragOffsetX(for: board.id) : 0
        let canDrag = appState.pinboards.count > 1

        // 用互斥手势区分拖拽(≥8pt)与点击：既保证单击即时切换，又避免拖完松手误切标签
        let dragGesture = DragGesture(
            minimumDistance: canDrag ? 8 : 10_000,
            coordinateSpace: .named("pinboards-bar")
        )
        .onChanged { value in
            handlePinboardDragChanged(board: board, value: value)
        }
        .onEnded { _ in
            handlePinboardDragEnded()
        }

        let tapGesture = TapGesture().onEnded {
            guard draggingPinboardID == nil else { return }
            onResetScrollImmediately()
            appState.selectedTab = .pinboard(board.id)
        }

        return tabPillLabel(title: board.name, dotHex: board.colorHex, isActive: isActive)
            .background(
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: PinboardWidthPreferenceKey.self,
                        value: [board.id: proxy.size.width]
                    )
                }
            )
            .contentShape(Capsule())
            .gesture(dragGesture.exclusively(before: tapGesture))
            .contextMenu {
                Button("编辑分组…") {
                    onBlurSearch()
                    appState.previewingItem = nil
                    appState.renamingItem = nil
                    appState.deletingPinboard = nil
                    appState.isCreatingPinboard = false
                    // 延迟到下一个 RunLoop，等 NSMenu 完全退出后再弹出气泡，避免焦点竞争
                    DispatchQueue.main.async {
                        appState.editingPinboard = board
                    }
                }
                Divider()
                Button("删除分组「\(board.name)」", role: .destructive) {
                    appState.requestDeletePinboard(board)
                }
            }
            .help(canDrag ? "按住拖动可排序，右键可编辑或删除" : "右键可编辑或删除")
            .scaleEffect(isDragging ? 1.04 : 1.0)
            .shadow(color: isDragging ? Color.black.opacity(0.28) : .clear, radius: 6, y: 2)
            .offset(x: offsetX)
            .zIndex(isDragging ? 10 : 0)
            .popover(
                isPresented: Binding(
                    get: { appState.editingPinboard?.id == board.id },
                    set: { presented in
                        if !presented && appState.editingPinboard?.id == board.id {
                            appState.editingPinboard = nil
                        }
                    }
                ),
                arrowEdge: .bottom
            ) {
                PinboardEditorPopoverView(
                    title: "编辑固定分组",
                    confirmLabel: "保存",
                    initialName: board.name,
                    initialColorHex: board.colorHex,
                    colorPresets: pinboardColorPresets,
                    onCancel: { appState.editingPinboard = nil },
                    onSubmit: { name, colorHex in
                        appState.editingPinboard = nil
                        appState.updatePinboard(board, name: name, colorHex: colorHex)
                    }
                )
            }
    }

    private func pinboardLayoutMinX(for boardID: Int64) -> CGFloat {
        var x: CGFloat = 0
        for board in appState.pinboards {
            if board.id == boardID { return x }
            x += (pinboardWidths[board.id] ?? 0) + pinboardSpacing
        }
        return x
    }

    private var totalPinboardsWidth: CGFloat {
        let widthsSum = appState.pinboards.reduce(CGFloat(0)) { $0 + (pinboardWidths[$1.id] ?? 0) }
        let gaps = CGFloat(max(0, appState.pinboards.count - 1)) * pinboardSpacing
        return widthsSum + gaps
    }

    private func clampedDesiredMinX(for boardID: Int64) -> CGFloat {
        let draggedWidth = pinboardWidths[boardID] ?? 0
        let raw = dragInitialMinX + dragTranslationX
        let maxX = max(0, totalPinboardsWidth - draggedWidth)
        return min(max(-10, raw), maxX + 10)
    }

    private func currentDragOffsetX(for boardID: Int64) -> CGFloat {
        guard draggingPinboardID == boardID else { return 0 }
        return clampedDesiredMinX(for: boardID) - pinboardLayoutMinX(for: boardID)
    }

    private func handlePinboardDragChanged(board: Pinboard, value: DragGesture.Value) {
        guard appState.pinboards.count > 1,
              appState.editingPinboard == nil,
              !appState.isCreatingPinboard,
              appState.deletingPinboard == nil else {
            return
        }
        guard let draggedWidth = pinboardWidths[board.id], draggedWidth > 0 else { return }

        if draggingPinboardID != board.id {
            onBlurSearch()
            dragInitialMinX = pinboardLayoutMinX(for: board.id)
            dragStartOrder = appState.pinboards.map(\.id)
            withAnimation(.easeOut(duration: 0.12)) {
                draggingPinboardID = board.id
            }
        }

        dragTranslationX = value.translation.width
        let desiredMinX = clampedDesiredMinX(for: board.id)
        let desiredMaxX = desiredMinX + draggedWidth

        // 右移：前沿越过右侧相邻标签中线时交换，天然带 6pt 间距滞回防抖
        while let currentIdx = appState.pinboards.firstIndex(where: { $0.id == board.id }),
              currentIdx + 1 < appState.pinboards.count {
            let nextBoard = appState.pinboards[currentIdx + 1]
            let nextWidth = pinboardWidths[nextBoard.id] ?? 0
            guard nextWidth > 0 else { break }
            let nextMidX = pinboardLayoutMinX(for: nextBoard.id) + nextWidth / 2
            if desiredMaxX > nextMidX {
                withAnimation(.interactiveSpring(response: 0.22, dampingFraction: 0.85)) {
                    appState.movePinboard(from: currentIdx, to: currentIdx + 1)
                }
            } else {
                break
            }
        }

        // 左移：左沿越过左侧相邻标签中线时交换
        while let currentIdx = appState.pinboards.firstIndex(where: { $0.id == board.id }),
              currentIdx > 0 {
            let prevBoard = appState.pinboards[currentIdx - 1]
            let prevWidth = pinboardWidths[prevBoard.id] ?? 0
            guard prevWidth > 0 else { break }
            let prevMidX = pinboardLayoutMinX(for: prevBoard.id) + prevWidth / 2
            if desiredMinX < prevMidX {
                withAnimation(.interactiveSpring(response: 0.22, dampingFraction: 0.85)) {
                    appState.movePinboard(from: currentIdx, to: currentIdx - 1)
                }
            } else {
                break
            }
        }
    }

    private func handlePinboardDragEnded() {
        guard draggingPinboardID != nil else { return }
        let changed = appState.pinboards.map(\.id) != dragStartOrder
        withAnimation(.interactiveSpring(response: 0.22, dampingFraction: 0.85)) {
            draggingPinboardID = nil
            dragInitialMinX = 0
            dragTranslationX = 0
        }
        dragStartOrder = []
        if changed {
            appState.persistPinboardOrder()
        }
    }

    // MARK: - Horizontal Cards Strip

    private var cardsStrip: some View {
        Group {
            if appState.clips.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: appState.searchQuery.isEmpty ? "doc.on.clipboard" : "magnifyingglass")
                        .font(.system(size: 32, weight: .light))
                        .foregroundStyle(.secondary)
                    Text(appState.searchQuery.isEmpty ? "暂无剪贴板记录" : "没有找到匹配「\(appState.searchQuery)」的内容")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text(appState.searchQuery.isEmpty ? "在任意应用中使用 ⌘C 复制文本、图片或文件，这里会自动收录" : "尝试更换关键词或按 Esc 清空搜索")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 0) {
                            // Dedicated 18pt leading anchor at x = 0 so scrollTo(..., anchor: .leading) preserves left breathing room
                            Color.clear
                                .frame(width: 18, height: 1)
                                .id("cards-leading-anchor")

                            LazyHStack(spacing: 14) {
                                ForEach(Array(appState.clips.enumerated()), id: \.element.id) { idx, item in
                                    ClipCardView(
                                        item: item,
                                        index: idx,
                                        isSelected: appState.selectedClipID == item.id,
                                        relativeNow: clockNow,
                                        pinboards: appState.pinboards,
                                        blobStorage: appState.blobStorage,
                                        onSelect: {
                                            onBlurSearch()
                                            appState.selectedClipID = item.id
                                        },
                                        onPaste: { plainOnly in
                                            appState.pasteItem(item, plainTextOnly: plainOnly, hidePanel: onDismissForPaste)
                                        },
                                        onCopyOnly: { plainOnly in
                                            appState.copyOnly(item, plainTextOnly: plainOnly, hidePanel: onDismiss)
                                        },
                                        onDelete: {
                                            appState.deleteClip(item)
                                        },
                                        onPreview: {
                                            appState.selectedClipID = item.id
                                            appState.previewingItem = item
                                        },
                                        onAssignPinboard: { boardID in
                                            appState.assignPinboard(clip: item, pinboardID: boardID)
                                        },
                                        onToggleFavorite: {
                                            appState.toggleFavorite(clip: item)
                                        },
                                        onRename: {
                                            appState.selectedClipID = item.id
                                            appState.renamingItem = item
                                        },
                                        onRefreshLink: {
                                            appState.refreshLinkPreview(for: item)
                                        }
                                    )
                                    .equatable()
                                    .id(item.id)
                                    .onAppear {
                                        appState.loadMoreIfNeeded(currentItem: item)
                                    }
                                }
                            }

                            Color.clear
                                .frame(width: 18, height: 1)
                        }
                        .padding(.vertical, 12)
                    }
                    .id(appState.appliedTab)
                    .onChange(of: appState.scrollToFirstToken) { _, _ in
                        withAnimation(.easeOut(duration: 0.18)) {
                            proxy.scrollTo("cards-leading-anchor", anchor: .leading)
                        }
                    }
                    .onChange(of: appState.scrollResetToken) { _, _ in
                        onResetScrollImmediately()
                        proxy.scrollTo("cards-leading-anchor", anchor: .leading)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Subtle Bottom Shortcut Hint Bar

    private var bottomHintBar: some View {
        HStack(spacing: 14) {
            hintItem("← →", "切换")
            hintItem("⌘←", "第一条")
            hintItem("↵", "粘贴")
            hintItem("⇧↵", "纯文本")
            hintItem("Space", "预览")
            hintItem("⌫", "删除")
            hintItem("⌘1–9", "速贴")
            hintItem("Esc", "关闭")
            Spacer()
            Text("共 \(appState.matchingTotalCount) 项")
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 18)
        .frame(height: 26)
    }

    private func hintItem(_ key: String, _ label: String) -> some View {
        HStack(spacing: 4) {
            Text(key)
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(Color.primary.opacity(0.07))
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
        }
    }
}

private struct RenameClipOverlay: View {
    let item: ClipItem
    let onCancel: () -> Void
    let onSave: (String?) -> Void

    @State private var draftTitle: String
    @FocusState private var fieldFocused: Bool

    init(item: ClipItem, onCancel: @escaping () -> Void, onSave: @escaping (String?) -> Void) {
        self.item = item
        self.onCancel = onCancel
        self.onSave = onSave
        // Only pre-fill existing custom title; keep automatic linkTitle as placeholder so saving unmodified won't freeze it
        _draftTitle = State(initialValue: item.customTitle ?? "")
    }

    private var placeholderText: String {
        if let linkTitle = item.linkTitle, !linkTitle.isEmpty {
            return "默认网页标题：\(linkTitle)"
        }
        return "例如：UAT 测试账号、接口文档、常用回复"
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.32)
                .ignoresSafeArea()
                .onTapGesture { onCancel() }

            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("备注标题", systemImage: "tag")
                        .font(.system(size: 13.5, weight: .semibold))
                    Spacer()
                    Text(item.kind.displayName)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }

                TextField(placeholderText, text: $draftTitle)
                    .textFieldStyle(.roundedBorder)
                    .focused($fieldFocused)
                    .onSubmit {
                        onSave(draftTitle)
                    }

                Text("保存后可在搜索框直接按备注名搜索，留空则恢复默认标题。")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)

                HStack {
                    if item.customTitle?.isEmpty == false {
                        Button("清除备注", role: .destructive) {
                            onSave(nil)
                        }
                        .controlSize(.small)
                    }
                    Spacer()
                    Button("取消") {
                        onCancel()
                    }
                    .controlSize(.small)
                    Button("保存") {
                        onSave(draftTitle)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
            .padding(16)
            .frame(width: 380)
            .background(.regularMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.32), radius: 20, y: 6)
        }
        .onAppear {
            DispatchQueue.main.async {
                fieldFocused = true
            }
        }
    }
}

private struct PinboardEditorPopoverView: View {
    let title: String
    let confirmLabel: String
    let colorPresets: [String]
    let onCancel: () -> Void
    let onSubmit: (String, String) -> Void

    @State private var name: String
    @State private var selectedColor: String
    @State private var showCustomPicker: Bool = false
    @State private var hue: Double = 0.58
    @State private var saturation: Double = 0.76
    @State private var brightness: Double = 0.96
    @State private var hexInput: String
    @FocusState private var fieldFocused: Bool

    init(
        title: String,
        confirmLabel: String,
        initialName: String = "",
        initialColorHex: String? = nil,
        colorPresets: [String],
        onCancel: @escaping () -> Void,
        onSubmit: @escaping (String, String) -> Void
    ) {
        self.title = title
        self.confirmLabel = confirmLabel
        self.colorPresets = colorPresets
        self.onCancel = onCancel
        self.onSubmit = onSubmit
        let initialColor = (initialColorHex?.isEmpty == false ? initialColorHex! : nil)
            ?? colorPresets.first
            ?? "#3B82F6"
        _name = State(initialValue: initialName)
        _selectedColor = State(initialValue: initialColor)
        _hexInput = State(initialValue: initialColor)
        if let hsb = Self.hexToHSB(initialColor) {
            _hue = State(initialValue: hsb.h)
            _saturation = State(initialValue: hsb.s)
            _brightness = State(initialValue: hsb.b)
        }
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isCustomColorActive: Bool {
        !colorPresets.contains(where: { $0.caseInsensitiveCompare(selectedColor) == .orderedSame })
    }

    private static let rainbowColors: [Color] = [
        Color(hue: 0.0 / 6.0, saturation: 1.0, brightness: 1.0),
        Color(hue: 1.0 / 6.0, saturation: 1.0, brightness: 1.0),
        Color(hue: 2.0 / 6.0, saturation: 1.0, brightness: 1.0),
        Color(hue: 3.0 / 6.0, saturation: 1.0, brightness: 1.0),
        Color(hue: 4.0 / 6.0, saturation: 1.0, brightness: 1.0),
        Color(hue: 5.0 / 6.0, saturation: 1.0, brightness: 1.0),
        Color(hue: 6.0 / 6.0, saturation: 1.0, brightness: 1.0)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
            TextField("例如：常用代码、邮箱模板", text: $name)
                .textFieldStyle(.roundedBorder)
                .frame(width: 224)
                .focused($fieldFocused)
                .onSubmit {
                    guard !trimmedName.isEmpty else { return }
                    onSubmit(trimmedName, selectedColor)
                }

            HStack(spacing: 8) {
                ForEach(colorPresets, id: \.self) { hex in
                    let color = AppColorExtractor.nsColor(fromHex: hex).map { Color(nsColor: $0) } ?? .blue
                    let isSelected = selectedColor.caseInsensitiveCompare(hex) == .orderedSame
                    Circle()
                        .fill(color)
                        .frame(width: 18, height: 18)
                        .overlay(
                            Circle()
                                .strokeBorder(Color.white, lineWidth: isSelected ? 2 : 0)
                        )
                        .onTapGesture {
                            selectPreset(hex)
                        }
                }

                // Rainbow custom color picker toggle at the end of the presets
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        showCustomPicker.toggle()
                    }
                } label: {
                    ZStack {
                        Circle()
                            .fill(
                                AngularGradient(
                                    gradient: Gradient(colors: Self.rainbowColors),
                                    center: .center
                                )
                            )
                            .frame(width: 18, height: 18)

                        if isCustomColorActive || showCustomPicker {
                            let activeColor = AppColorExtractor.nsColor(fromHex: selectedColor).map { Color(nsColor: $0) }
                                ?? Color(hue: hue, saturation: saturation, brightness: brightness)
                            Circle()
                                .fill(activeColor)
                                .frame(width: 12, height: 12)
                                .overlay(
                                    Circle()
                                        .strokeBorder(Color.white, lineWidth: 1.5)
                                )
                        } else {
                            Circle()
                                .fill(Color(nsColor: .windowBackgroundColor))
                                .frame(width: 7, height: 7)
                        }
                    }
                }
                .buttonStyle(.plain)
                .help("自定义颜色")
            }

            if showCustomPicker {
                customColorPickerPanel
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            HStack {
                Spacer()
                Button("取消") {
                    onCancel()
                }
                Button(confirmLabel) {
                    guard !trimmedName.isEmpty else { return }
                    onSubmit(trimmedName, selectedColor)
                }
                .buttonStyle(.borderedProminent)
                .disabled(trimmedName.isEmpty)
            }
        }
        .padding(14)
        .onAppear {
            DispatchQueue.main.async {
                fieldFocused = true
            }
        }
    }

    private var customColorPickerPanel: some View {
        let currentColor = Color(hue: hue, saturation: saturation, brightness: brightness)
        return VStack(spacing: 8) {
            // 2D Saturation × Brightness color pad
            GeometryReader { geo in
                let w = max(1, geo.size.width)
                let h = max(1, geo.size.height)
                ZStack {
                    Color(hue: hue, saturation: 1, brightness: 1)
                    LinearGradient(colors: [.white, .clear], startPoint: .leading, endPoint: .trailing)
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)

                    Circle()
                        .fill(currentColor)
                        .frame(width: 12, height: 12)
                        .overlay(
                            Circle()
                                .strokeBorder(Color.white, lineWidth: 2)
                        )
                        .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
                        .position(
                            x: min(max(0, saturation * w), w),
                            y: min(max(0, (1.0 - brightness) * h), h)
                        )
                }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.8)
                )
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            saturation = min(max(0, value.location.x / w), 1)
                            brightness = min(max(0, 1.0 - value.location.y / h), 1)
                            syncHexFromHSB()
                        }
                )
            }
            .frame(width: 224, height: 108)

            // Hue rainbow slider
            GeometryReader { geo in
                let w = max(1, geo.size.width)
                ZStack {
                    Capsule()
                        .fill(
                            LinearGradient(
                                gradient: Gradient(colors: Self.rainbowColors),
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(height: 11)
                        .overlay(
                            Capsule()
                                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.7)
                        )

                    Circle()
                        .fill(Color(hue: hue, saturation: 1, brightness: 1))
                        .frame(width: 14, height: 14)
                        .overlay(
                            Circle()
                                .strokeBorder(Color.white, lineWidth: 2)
                        )
                        .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                        .position(
                            x: min(max(7, hue * w), w - 7),
                            y: geo.size.height / 2
                        )
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            hue = min(max(0, value.location.x / w), 0.9999)
                            syncHexFromHSB()
                        }
                )
            }
            .frame(width: 224, height: 16)

            // Live swatch + editable #HEX input
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(currentColor)
                    .frame(width: 22, height: 22)
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.16), lineWidth: 0.8)
                    )

                TextField("#3B82F6", text: $hexInput)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11.5, design: .monospaced))
                    .onChange(of: hexInput) { _, newValue in
                        applyTypedHex(newValue)
                    }
                    .onSubmit {
                        guard !trimmedName.isEmpty else { return }
                        onSubmit(trimmedName, selectedColor)
                    }
            }
            .frame(width: 224)
        }
        .padding(.top, 2)
    }

    private func selectPreset(_ hex: String) {
        selectedColor = hex
        hexInput = hex
        if let hsb = Self.hexToHSB(hex) {
            hue = hsb.h
            saturation = hsb.s
            brightness = hsb.b
        }
    }

    private func syncHexFromHSB() {
        let hex = Self.hsbToHex(hue: hue, saturation: saturation, brightness: brightness)
        selectedColor = hex
        if hexInput.caseInsensitiveCompare(hex) != .orderedSame {
            hexInput = hex
        }
    }

    private func applyTypedHex(_ raw: String) {
        let cleaned = raw.trimmingCharacters(in: CharacterSet(charactersIn: "# \t\n")).uppercased()
        guard cleaned.count == 6,
              cleaned.unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "0123456789ABCDEF").contains($0) }) else {
            return
        }
        let normalized = "#\(cleaned)"
        selectedColor = normalized
        if let hsb = Self.hexToHSB(normalized) {
            hue = hsb.h
            saturation = hsb.s
            brightness = hsb.b
        }
    }

    private static func hsbToHex(hue: Double, saturation: Double, brightness: Double) -> String {
        let h = min(max(0, hue), 1) * 6.0
        let s = min(max(0, saturation), 1)
        let v = min(max(0, brightness), 1)
        let c = v * s
        let x = c * (1.0 - abs(h.truncatingRemainder(dividingBy: 2.0) - 1.0))
        let m = v - c
        let (r1, g1, b1): (Double, Double, Double) = switch Int(floor(h)) % 6 {
        case 0: (c, x, 0)
        case 1: (x, c, 0)
        case 2: (0, c, x)
        case 3: (0, x, c)
        case 4: (x, 0, c)
        default: (c, 0, x)
        }
        let r = Int(round(min(1, max(0, r1 + m)) * 255))
        let g = Int(round(min(1, max(0, g1 + m)) * 255))
        let b = Int(round(min(1, max(0, b1 + m)) * 255))
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    private static func hexToHSB(_ hex: String) -> (h: Double, s: Double, b: Double)? {
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else { return nil }
        let r = Double((value >> 16) & 0xFF) / 255.0
        let g = Double((value >> 8) & 0xFF) / 255.0
        let b = Double(value & 0xFF) / 255.0
        let maxC = max(r, g, b)
        let minC = min(r, g, b)
        let delta = maxC - minC

        var h = 0.0
        if delta > 0 {
            if maxC == r {
                h = ((g - b) / delta).truncatingRemainder(dividingBy: 6.0)
            } else if maxC == g {
                h = ((b - r) / delta) + 2.0
            } else {
                h = ((r - g) / delta) + 4.0
            }
            h /= 6.0
            if h < 0 { h += 1.0 }
        }
        let s = maxC == 0 ? 0 : delta / maxC
        return (h, s, maxC)
    }
}

private struct ConfirmDeletePinboardOverlay: View {
    let board: Pinboard
    let clipCount: Int
    let retentionDays: Int
    let onCancel: () -> Void
    let onConfirm: () -> Void

    private var messageText: String {
        if clipCount > 0 {
            let graceText = retentionDays > 0 ? "并重新保留 \(retentionDays) 天" : ""
            return "该分组内有 \(clipCount) 条固定内容。删除分组后，这些内容不会丢失，会退回普通剪贴板历史\(graceText)。"
        }
        return "该分组当前为空，删除后无法恢复。"
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.34)
                .ignoresSafeArea()
                .onTapGesture { onCancel() }

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text("确定删除分组「\(board.name)」吗？")
                        .font(.system(size: 13.5, weight: .semibold))
                        .lineLimit(1)
                }

                Text(messageText)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack {
                    Spacer()
                    Button("取消") {
                        onCancel()
                    }
                    .controlSize(.small)
                    Button("删除分组", role: .destructive) {
                        onConfirm()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .controlSize(.small)
                }
            }
            .padding(16)
            .frame(width: 390)
            .background(.regularMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.32), radius: 20, y: 6)
        }
    }
}

private struct PinboardWidthPreferenceKey: PreferenceKey {
    static let defaultValue: [Int64: CGFloat] = [:]

    static func reduce(value: inout [Int64: CGFloat], nextValue: () -> [Int64: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}
