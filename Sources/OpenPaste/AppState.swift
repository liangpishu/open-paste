import AppKit
import Combine
import Foundation
import OpenPasteCore

enum DrawerTab: Hashable {
    case all
    case kind(ClipKind)
    case pinboard(Int64)
}

struct PendingPinboardDeletion: Equatable {
    let board: Pinboard
    let clipCount: Int
}

@MainActor
final class AppState: ObservableObject {
    let database: DatabaseManager
    let blobStorage: BlobStorage
    let settings: SettingsStore
    let monitor: ClipboardMonitor
    let hotKeyManager: HotKeyManager
    let pasteEngine: PasteEngine
    private let globalPasteSoundMonitor = GlobalPasteSoundMonitor()

    @Published var clips: [ClipItem] = []
    @Published var pinboards: [Pinboard] = []
    @Published var searchQuery: String = ""
    @Published var selectedTab: DrawerTab = .all
    @Published var selectedClipID: Int64?
    @Published var isSearchFocused: Bool = false
    @Published var previewingItem: ClipItem?
    @Published var renamingItem: ClipItem?
    @Published var deletingPinboard: PendingPinboardDeletion?
    @Published var isCreatingPinboard: Bool = false
    @Published var editingPinboard: Pinboard?
    @Published var toastMessage: String?
    @Published var scrollToFirstToken: Int = 0
    @Published var scrollResetToken: Int = 0
    @Published private(set) var appliedTab: DrawerTab = .all
    @Published var isDrawerVisible: Bool = false
    @Published var isMonitoringPaused: Bool = false
    @Published var hasAccessibilityPermission: Bool = PasteEngine.hasAccessibilityPermission()
    @Published var matchingTotalCount: Int = 0
    @Published var totalSavedCount: Int = 0
    @Published var diskUsageBytes: Int64 = 0

    weak var targetApp: NSRunningApplication?
    var onOpenSettings: (() -> Void)?
    var onShortcutChanged: (() -> Void)?
    var onGlobalNotice: ((String) -> Void)?

    private var cancellables = Set<AnyCancellable>()
    private let pageSize = 60
    private var currentOffset = 0
    private var queryGeneration = 0
    private var appliedSearchQuery: String = ""
    private var hasMorePages = false
    private var isLoadingMore = false
    private var fetchTask: Task<Void, Never>?
    private var pinboardTask: Task<Void, Never>?
    private var pinboardGeneration = 0
    private var maintenanceTask: Task<Void, Never>?
    private var maintenanceGeneration = 0
    private var statsTask: Task<Void, Never>?
    private var toastDismissTask: Task<Void, Never>?
    private var maintenanceTimer: Timer?

    init() throws {
        self.blobStorage = try BlobStorage()
        self.database = try DatabaseManager()
        self.settings = SettingsStore()
        self.hotKeyManager = HotKeyManager()
        self.monitor = ClipboardMonitor(
            database: database,
            blobStorage: blobStorage,
            settings: settings
        )
        self.pasteEngine = PasteEngine(
            blobStorage: blobStorage,
            monitor: monitor,
            hotKeyManager: hotKeyManager
        )

        setupBindings()
        startMaintenanceTimer()
        reloadPinboards()
        reloadClips()
        // Defer background retention cleanup slightly so cold app startup stays snappy
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            self?.runRetentionMaintenance()
        }
    }

    deinit {
        maintenanceTimer?.invalidate()
    }

    private func setupBindings() {
        monitor.onClipCaptured = { [weak self] _ in
            Task { @MainActor in
                self?.playSoundIfEnabled(.copy)
                self?.reloadClips(preserveSelection: false)
                self?.refreshStats()
            }
        }

        monitor.onThumbnailUpdated = { [weak self] _, _ in
            Task { @MainActor in
                self?.reloadClips(preserveSelection: true)
            }
        }

        monitor.onLinkMetadataUpdated = { [weak self] _ in
            Task { @MainActor in
                self?.reloadClips(preserveSelection: true)
            }
        }

        monitor.onClipSkipped = { [weak self] reason in
            Task { @MainActor in
                self?.showToast(reason)
                self?.onGlobalNotice?(reason)
            }
        }

        $searchQuery
            .dropFirst()
            .debounce(for: .milliseconds(110), scheduler: RunLoop.main)
            .removeDuplicates()
            .sink { [weak self] newQuery in
                guard let self else { return }
                self.reloadClips(query: newQuery, tab: self.selectedTab, preserveSelection: false)
            }
            .store(in: &cancellables)

        $selectedTab
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] newTab in
                guard let self else { return }
                // @Published emits in willSet; pass newTab explicitly so we never query stale state
                self.reloadClips(query: self.searchQuery, tab: newTab, preserveSelection: false)
            }
            .store(in: &cancellables)

        settings.$soundEffectsEnabled
            .sink { [weak self] enabled in
                self?.updateGlobalPasteSoundMonitor(enabled: enabled)
            }
            .store(in: &cancellables)
    }

    func stopSoundMonitor() {
        globalPasteSoundMonitor.stop()
    }

    private func updateGlobalPasteSoundMonitor(enabled: Bool) {
        if enabled {
            globalPasteSoundMonitor.start { [weak self] in
                self?.playSoundIfEnabled(.paste)
            }
        } else {
            globalPasteSoundMonitor.stop()
        }
    }

    private func startMaintenanceTimer() {
        maintenanceTimer?.invalidate()
        let timer = Timer(timeInterval: 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.runRetentionMaintenance(notifyUser: false)
            }
        }
        // Coalesce hourly maintenance with system wakeups to minimize energy impact
        timer.tolerance = 300
        RunLoop.main.add(timer, forMode: .common)
        maintenanceTimer = timer
    }

    func estimateAffectedCount(retentionDays: Int, maxHistoryCount: Int) -> Int {
        (try? database.countUnpinnedAffected(retentionDays: retentionDays, maxHistoryCount: maxHistoryCount)) ?? 0
    }

    func applyRetentionPolicy(retentionDays: Int, maxHistoryCount: Int, notifyUser: Bool) {
        if settings.retentionDays != retentionDays {
            settings.retentionDays = retentionDays
        }
        if settings.maxHistoryCount != maxHistoryCount {
            settings.maxHistoryCount = maxHistoryCount
        }
        runRetentionMaintenance(retentionDays: retentionDays, maxHistoryCount: maxHistoryCount, notifyUser: notifyUser)
    }

    func runRetentionMaintenance(
        retentionDays: Int? = nil,
        maxHistoryCount: Int? = nil,
        notifyUser: Bool = false
    ) {
        let effectiveDays = retentionDays ?? settings.retentionDays
        let effectiveMax = maxHistoryCount ?? settings.maxHistoryCount
        let db = database
        let storage = blobStorage

        maintenanceTask?.cancel()
        maintenanceGeneration &+= 1
        let generation = maintenanceGeneration

        maintenanceTask = Task { [weak self] in
            let deletedCount = await Task.detached(priority: .utility) { () -> Int in
                guard !Task.isCancelled else { return 0 }
                let beforeCount = (try? db.totalClipCount()) ?? 0
                var blobsToRemove: [String] = []
                if effectiveDays > 0 {
                    let cutoff = Date().addingTimeInterval(-TimeInterval(effectiveDays) * 86_400)
                    if let expired = try? db.pruneExpiredUnpinned(olderThan: cutoff) {
                        blobsToRemove.append(contentsOf: expired)
                    }
                }
                if let overflow = try? db.pruneUnpinnedToLimit(effectiveMax) {
                    blobsToRemove.append(contentsOf: overflow)
                }
                if !blobsToRemove.isEmpty {
                    storage.delete(relativePaths: blobsToRemove)
                }
                let afterCount = (try? db.totalClipCount()) ?? beforeCount
                return max(0, beforeCount - afterCount)
            }.value

            guard !Task.isCancelled, let self, self.maintenanceGeneration == generation else { return }
            if deletedCount > 0 {
                self.reloadClips(preserveSelection: true)
                self.refreshStats()
                if notifyUser {
                    let msg = "已清理 \(deletedCount) 条历史记录"
                    self.showToast(msg)
                    self.onGlobalNotice?(msg)
                }
            }
        }
    }

    func prepareForPresentation() {
        refreshAccessibilityPermission()
        if isSearchFocused { isSearchFocused = false }
        if previewingItem != nil { previewingItem = nil }
        if renamingItem != nil { renamingItem = nil }
        if deletingPinboard != nil { deletingPinboard = nil }
        if isCreatingPinboard { isCreatingPinboard = false }
        if editingPinboard != nil { editingPinboard = nil }

        let needsResetReload = !searchQuery.isEmpty
            || !appliedSearchQuery.isEmpty
            || appliedTab != selectedTab
            || clips.isEmpty

        if !searchQuery.isEmpty {
            searchQuery = ""
        }
        if needsResetReload {
            reloadClips(query: "", tab: selectedTab, preserveSelection: false)
        } else if let firstID = clips.first?.id, selectedClipID != firstID {
            selectedClipID = firstID
        }
    }

    func jumpToFirst() {
        selectedClipID = clips.first?.id
        scrollToFirstToken &+= 1
    }

    func reloadPinboards() {
        let db = database
        pinboardTask?.cancel()
        pinboardGeneration &+= 1
        let generation = pinboardGeneration

        pinboardTask = Task { [weak self] in
            let boards = await Task.detached(priority: .userInitiated) {
                (try? db.fetchPinboards()) ?? []
            }.value
            guard !Task.isCancelled, let self, self.pinboardGeneration == generation else { return }
            if self.pinboards != boards {
                self.pinboards = boards
            }
            if case .pinboard(let id) = self.selectedTab, !boards.contains(where: { $0.id == id }) {
                self.selectedTab = .all
            }
        }
    }

    func reloadClips(
        query: String? = nil,
        tab: DrawerTab? = nil,
        preserveSelection: Bool = false
    ) {
        let effectiveQuery = query ?? searchQuery
        let effectiveTab = tab ?? selectedTab
        let previousSelected = selectedClipID
        let (kindsFilter, pinboardID) = activeFilters(for: effectiveTab)
        let db = database
        let limit = pageSize

        fetchTask?.cancel()
        queryGeneration &+= 1
        let generation = queryGeneration
        isLoadingMore = false
        fetchTask = Task { [weak self] in
            let (fetched, total) = await Task.detached(priority: .userInitiated) { () -> ([ClipItem], Int) in
                let items = (try? db.fetchClips(
                    query: effectiveQuery,
                    kinds: kindsFilter,
                    pinboardID: pinboardID,
                    limit: limit,
                    offset: 0
                )) ?? []
                let count = (try? db.countClips(
                    query: effectiveQuery,
                    kinds: kindsFilter,
                    pinboardID: pinboardID
                )) ?? items.count
                return (items, count)
            }.value

            guard !Task.isCancelled, let self, self.queryGeneration == generation else { return }
            let filterChanged = (self.appliedSearchQuery != effectiveQuery || self.appliedTab != effectiveTab)
            if self.clips != fetched {
                self.clips = fetched
            }
            if self.matchingTotalCount != total {
                self.matchingTotalCount = total
            }
            self.appliedSearchQuery = effectiveQuery
            if self.appliedTab != effectiveTab {
                self.appliedTab = effectiveTab
            }
            self.currentOffset = fetched.count
            self.hasMorePages = fetched.count < total && fetched.count == limit
            if filterChanged {
                self.scrollResetToken &+= 1
            }

            let nextSelected: Int64?
            if preserveSelection, let previousSelected, self.clips.contains(where: { $0.id == previousSelected }) {
                nextSelected = previousSelected
            } else {
                nextSelected = self.clips.first?.id
            }
            if self.selectedClipID != nextSelected {
                self.selectedClipID = nextSelected
            }
        }
    }

    func loadMoreIfNeeded(currentItem: ClipItem) {
        guard hasMorePages, !isLoadingMore, let last = clips.last, last.id == currentItem.id else { return }
        isLoadingMore = true
        let (kindsFilter, pinboardID) = activeFilters(for: selectedTab)
        let effectiveQuery = searchQuery
        let offset = currentOffset
        let generation = queryGeneration
        let limit = pageSize
        let db = database

        Task { [weak self] in
            let more = await Task.detached(priority: .userInitiated) {
                (try? db.fetchClips(
                    query: effectiveQuery,
                    kinds: kindsFilter,
                    pinboardID: pinboardID,
                    limit: limit,
                    offset: offset
                )) ?? []
            }.value

            guard let self else { return }
            self.isLoadingMore = false
            // Verify query generation & offset so stale tab/search pagination never mixes into new results
            guard self.queryGeneration == generation, self.currentOffset == offset else { return }
            if !more.isEmpty {
                let existingIDs = Set(self.clips.map(\.id))
                let uniqueMore = more.filter { !existingIDs.contains($0.id) }
                self.clips.append(contentsOf: uniqueMore)
                self.currentOffset += more.count
            }
            self.hasMorePages = more.count == limit && self.clips.count < self.matchingTotalCount
        }
    }

    /// Lightweight zero-I/O check suitable for periodic polling when Settings is visible.
    func refreshAccessibilityPermission() {
        let trusted = PasteEngine.hasAccessibilityPermission()
        if hasAccessibilityPermission != trusted {
            hasAccessibilityPermission = trusted
            if trusted && settings.soundEffectsEnabled {
                globalPasteSoundMonitor.stop()
                updateGlobalPasteSoundMonitor(enabled: true)
            }
        }
    }

    func refreshStats() {
        refreshAccessibilityPermission()
        let db = database
        let storage = blobStorage
        statsTask?.cancel()
        statsTask = Task { [weak self] in
            let (count, bytes) = await Task.detached(priority: .utility) {
                let c = (try? db.totalClipCount()) ?? 0
                let b = storage.totalDiskUsageBytes()
                return (c, b)
            }.value
            guard !Task.isCancelled, let self else { return }
            self.totalSavedCount = count
            self.diskUsageBytes = bytes
        }
    }

    // MARK: - Selection

    func selectNext() {
        guard !clips.isEmpty else { return }
        guard let currentID = selectedClipID,
              let idx = clips.firstIndex(where: { $0.id == currentID }) else {
            selectedClipID = clips.first?.id
            return
        }
        let nextIdx = min(idx + 1, clips.count - 1)
        selectedClipID = clips[nextIdx].id
        if nextIdx >= clips.count - 3, let last = clips.last {
            loadMoreIfNeeded(currentItem: last)
        }
    }

    func selectPrevious() {
        guard !clips.isEmpty else { return }
        guard let currentID = selectedClipID,
              let idx = clips.firstIndex(where: { $0.id == currentID }) else {
            selectedClipID = clips.first?.id
            return
        }
        let prevIdx = max(idx - 1, 0)
        selectedClipID = clips[prevIdx].id
    }

    func togglePreviewForSelected() {
        if previewingItem != nil {
            previewingItem = nil
            return
        }
        if let selected = selectedClip {
            previewingItem = selected
        }
    }

    var selectedClip: ClipItem? {
        guard let selectedClipID else { return clips.first }
        return clips.first(where: { $0.id == selectedClipID }) ?? clips.first
    }

    // MARK: - Paste & Copy

    /// Ensures fast typing + immediate Enter/⌘1-9 never pastes a stale pre-debounce clip.
    private func flushPendingFilterSynchronouslyIfNeeded() {
        guard searchQuery != appliedSearchQuery || selectedTab != appliedTab else { return }
        fetchTask?.cancel()
        queryGeneration &+= 1
        isLoadingMore = false

        let effectiveQuery = searchQuery
        let effectiveTab = selectedTab
        let (kindsFilter, pinboardID) = activeFilters(for: effectiveTab)
        let fetched = (try? database.fetchClips(
            query: effectiveQuery,
            kinds: kindsFilter,
            pinboardID: pinboardID,
            limit: pageSize,
            offset: 0
        )) ?? []
        let total = (try? database.countClips(
            query: effectiveQuery,
            kinds: kindsFilter,
            pinboardID: pinboardID
        )) ?? fetched.count

        clips = fetched
        matchingTotalCount = total
        appliedSearchQuery = effectiveQuery
        appliedTab = effectiveTab
        currentOffset = fetched.count
        hasMorePages = fetched.count < total && fetched.count == pageSize
        selectedClipID = fetched.first?.id
    }

    func pasteSelectedClip(plainTextOnly: Bool, hidePanel: () -> Void) {
        flushPendingFilterSynchronouslyIfNeeded()
        guard let item = selectedClip else { return }
        pasteItem(item, plainTextOnly: plainTextOnly, hidePanel: hidePanel)
    }

    func pasteItem(at index: Int, plainTextOnly: Bool, hidePanel: () -> Void) {
        flushPendingFilterSynchronouslyIfNeeded()
        guard clips.indices.contains(index) else { return }
        pasteItem(clips[index], plainTextOnly: plainTextOnly, hidePanel: hidePanel)
    }

    func pasteItem(_ item: ClipItem, plainTextOnly: Bool, hidePanel: () -> Void) {
        let effectivePlainOnly = plainTextOnly || settings.pasteAsPlainTextByDefault
        // Suppress global ⌘V sound briefly so PasteEngine's synthetic ⌘V never causes a double paste sound
        globalPasteSoundMonitor.suppressBriefly(seconds: 0.45)
        let outcome = pasteEngine.paste(
            item: item,
            plainTextOnly: effectivePlainOnly,
            targetApp: targetApp,
            autoPaste: settings.autoPasteEnabled,
            hidePanel: hidePanel
        )

        switch outcome {
        case .pasted:
            playSoundIfEnabled(.paste)
            promoteToTopAndRefresh(item)
        case .copiedOnlyMissingPermission:
            playSoundIfEnabled(.copy)
            promoteToTopAndRefresh(item)
            let msg = "已复制到剪贴板（授予辅助功能权限后可自动粘贴）"
            showToast(msg)
            onGlobalNotice?(msg)
        case .copiedOnlyAutoPasteDisabled:
            playSoundIfEnabled(.copy)
            promoteToTopAndRefresh(item)
            let msg = "已复制到剪贴板"
            showToast(msg)
            onGlobalNotice?(msg)
        case .failedMissingFiles:
            let msg = "原文件已被移动或删除，无法粘贴"
            showToast(msg)
            onGlobalNotice?(msg)
        case .failedMissingPayload:
            let msg = "内容文件缺失，无法粘贴"
            showToast(msg)
            onGlobalNotice?(msg)
        }
    }

    func copyOnly(_ item: ClipItem, plainTextOnly: Bool, hidePanel: () -> Void) {
        let outcome = pasteEngine.writeToPasteboard(item: item, plainTextOnly: plainTextOnly)
        switch outcome {
        case .pasted:
            playSoundIfEnabled(.copy)
            promoteToTopAndRefresh(item)
            hidePanel()
        case .failedMissingFiles:
            showToast("原文件已被移动或删除")
        case .failedMissingPayload:
            showToast("内容文件缺失")
        default:
            playSoundIfEnabled(.copy)
            promoteToTopAndRefresh(item)
            hidePanel()
        }
    }

    func playSoundIfEnabled(_ event: SoundEffectEvent, ignoreThrottle: Bool = false) {
        guard settings.soundEffectsEnabled else { return }
        SoundEffects.shared.play(
            event,
            style: settings.soundEffectStyle,
            volume: settings.soundEffectVolume,
            ignoreThrottle: ignoreThrottle
        )
    }

    private func promoteToTopAndRefresh(_ item: ClipItem) {
        try? database.promoteClipToTop(id: item.id, timestamp: Date())
        reloadClips(preserveSelection: false)
    }

    // MARK: - Delete & Pinboards

    func deleteSelectedClip() {
        guard let selected = selectedClip else { return }
        deleteClip(selected)
    }

    func deleteClip(_ item: ClipItem) {
        guard let idx = clips.firstIndex(where: { $0.id == item.id }) else { return }
        if let blobs = try? database.deleteClip(id: item.id) {
            blobStorage.delete(relativePaths: blobs)
        }
        clips.remove(at: idx)
        currentOffset = max(0, currentOffset - 1)
        matchingTotalCount = max(0, matchingTotalCount - 1)
        if previewingItem?.id == item.id {
            previewingItem = nil
        }
        if selectedClipID == item.id {
            if clips.indices.contains(idx) {
                selectedClipID = clips[idx].id
            } else if idx > 0 && clips.indices.contains(idx - 1) {
                selectedClipID = clips[idx - 1].id
            } else {
                selectedClipID = clips.first?.id
            }
        }
        refreshStats()
    }

    func clearHistory(keepPinned: Bool) {
        if let blobs = try? database.clearHistory(keepPinned: keepPinned) {
            blobStorage.delete(relativePaths: blobs)
        }
        reloadClips(preserveSelection: false)
        refreshStats()
        showToast(keepPinned ? "已清空未固定历史记录" : "已清空全部历史记录")
    }

    func assignPinboard(clip: ClipItem, pinboardID: Int64?) {
        try? database.assignPinboard(clipID: clip.id, pinboardID: pinboardID)
        if let pinboardID, let board = pinboards.first(where: { $0.id == pinboardID }) {
            showToast("已固定到「\(board.name)」")
        } else if pinboardID == nil {
            showToast("已取消固定")
        }
        reloadClips(preserveSelection: true)
    }

    /// One-click star toggle: pins into default "常用收藏" (creating it automatically if needed), or unpins.
    func toggleFavorite(clip: ClipItem) {
        if clip.pinboardID != nil {
            assignPinboard(clip: clip, pinboardID: nil)
            return
        }
        if let board = try? database.ensureDefaultFavoritePinboard() {
            pinboardTask?.cancel()
            pinboardGeneration &+= 1
            if !pinboards.contains(where: { $0.id == board.id }) {
                pinboards.append(board)
            }
            try? database.assignPinboard(clipID: clip.id, pinboardID: board.id)
            showToast("已收藏到「\(board.name)」")
            reloadClips(preserveSelection: true)
        }
    }

    func updateCustomTitle(clip: ClipItem, title: String?) {
        try? database.updateCustomTitle(clipID: clip.id, customTitle: title)
        let cleaned = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        showToast((cleaned?.isEmpty == false) ? "已保存备注标题" : "已清除备注标题")
        reloadClips(preserveSelection: true)
    }

    func createPinboard(name: String, colorHex: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let created = try? database.createPinboard(name: trimmed, colorHex: colorHex) {
            pinboardTask?.cancel()
            pinboardGeneration &+= 1
            pinboards.append(created)
            selectedTab = .pinboard(created.id)
        }
    }

    func updatePinboard(_ pinboard: Pinboard, name: String, colorHex: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let updated = try? database.updatePinboard(id: pinboard.id, name: trimmed, colorHex: colorHex) {
            pinboardTask?.cancel()
            pinboardGeneration &+= 1
            if let idx = pinboards.firstIndex(where: { $0.id == updated.id }) {
                pinboards[idx] = updated
            }
            showToast("已更新分组「\(updated.name)」")
        }
    }

    func movePinboard(from sourceIndex: Int, to destinationIndex: Int) {
        guard pinboards.indices.contains(sourceIndex),
              pinboards.indices.contains(destinationIndex),
              sourceIndex != destinationIndex else { return }
        let board = pinboards.remove(at: sourceIndex)
        pinboards.insert(board, at: destinationIndex)
        for idx in pinboards.indices {
            pinboards[idx].sortOrder = idx + 1
        }
    }

    func persistPinboardOrder() {
        let orderedIDs = pinboards.map(\.id)
        guard !orderedIDs.isEmpty else { return }
        pinboardTask?.cancel()
        pinboardGeneration &+= 1
        try? database.reorderPinboards(orderedIDs: orderedIDs)
    }

    func requestDeletePinboard(_ pinboard: Pinboard) {
        editingPinboard = nil
        isCreatingPinboard = false
        let count = (try? database.countClips(pinboardID: pinboard.id)) ?? 0
        deletingPinboard = PendingPinboardDeletion(board: pinboard, clipCount: count)
    }

    func deletePinboard(_ pinboard: Pinboard) {
        deletingPinboard = nil
        try? database.deletePinboard(id: pinboard.id)
        pinboardTask?.cancel()
        pinboardGeneration &+= 1
        pinboards.removeAll { $0.id == pinboard.id }
        if case .pinboard(let id) = selectedTab, id == pinboard.id {
            selectedTab = .all
        }
        reloadClips(preserveSelection: false)
        showToast("已删除分组「\(pinboard.name)」")
    }

    func refreshLinkPreview(for item: ClipItem) {
        guard item.kind == .link else { return }
        showToast("正在刷新链接预览…")
        monitor.refreshLinkMetadata(for: item) { [weak self] succeeded in
            Task { @MainActor in
                self?.showToast(succeeded ? "已更新链接预览" : "未能获取到网页标题或图标")
            }
        }
    }

    func togglePauseMonitoring() {
        isMonitoringPaused.toggle()
        monitor.setPaused(isMonitoringPaused)
    }

    func showToast(_ message: String) {
        toastDismissTask?.cancel()
        toastMessage = message
        toastDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            guard !Task.isCancelled else { return }
            self?.toastMessage = nil
        }
    }

    private func activeFilters(for tab: DrawerTab) -> ([ClipKind]?, Int64?) {
        switch tab {
        case .all:
            return (nil, nil)
        case .kind(.text):
            return ([.text, .code, .color], nil)
        case .kind(let kind):
            return ([kind], nil)
        case .pinboard(let id):
            return (nil, id)
        }
    }
}
