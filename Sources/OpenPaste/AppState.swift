import AppKit
import Combine
import Foundation
import OpenPasteCore

enum DrawerTab: Hashable {
    case all
    case kind(ClipKind)
    case pinboard(Int64)
}

@MainActor
final class AppState: ObservableObject {
    let database: DatabaseManager
    let blobStorage: BlobStorage
    let settings: SettingsStore
    let monitor: ClipboardMonitor
    let hotKeyManager: HotKeyManager
    let pasteEngine: PasteEngine

    @Published var clips: [ClipItem] = []
    @Published var pinboards: [Pinboard] = []
    @Published var searchQuery: String = ""
    @Published var selectedTab: DrawerTab = .all
    @Published var selectedClipID: Int64?
    @Published var isSearchFocused: Bool = false
    @Published var previewingItem: ClipItem?
    @Published var isCreatingPinboard: Bool = false
    @Published var toastMessage: String?
    @Published var isMonitoringPaused: Bool = false
    @Published var hasAccessibilityPermission: Bool = PasteEngine.hasAccessibilityPermission()
    @Published var totalSavedCount: Int = 0
    @Published var diskUsageBytes: Int64 = 0

    weak var targetApp: NSRunningApplication?
    var onOpenSettings: (() -> Void)?
    var onShortcutChanged: (() -> Void)?

    private var cancellables = Set<AnyCancellable>()
    private let pageSize = 60
    private var currentOffset = 0
    private var hasMorePages = false
    private var toastDismissTask: Task<Void, Never>?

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
        reloadPinboards()
        reloadClips()
        refreshStats()
    }

    private func setupBindings() {
        monitor.onClipCaptured = { [weak self] _ in
            Task { @MainActor in
                self?.reloadClips(preserveSelection: false)
                self?.refreshStats()
            }
        }

        monitor.onThumbnailUpdated = { [weak self] _, _ in
            Task { @MainActor in
                self?.reloadClips(preserveSelection: true)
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
    }

    func prepareForPresentation() {
        hasAccessibilityPermission = PasteEngine.hasAccessibilityPermission()
        isSearchFocused = false
        previewingItem = nil
        if !searchQuery.isEmpty {
            searchQuery = ""
        }
        reloadPinboards()
        reloadClips(query: "", tab: selectedTab, preserveSelection: false)
    }

    func reloadPinboards() {
        pinboards = (try? database.fetchPinboards()) ?? []
        if case .pinboard(let id) = selectedTab, !pinboards.contains(where: { $0.id == id }) {
            selectedTab = .all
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
        currentOffset = 0

        let (kindsFilter, pinboardID) = activeFilters(for: effectiveTab)
        let fetched = (try? database.fetchClips(
            query: effectiveQuery,
            kinds: kindsFilter,
            pinboardID: pinboardID,
            limit: pageSize,
            offset: 0
        )) ?? []

        clips = fetched
        currentOffset = fetched.count
        hasMorePages = fetched.count == pageSize

        if preserveSelection, let previousSelected, clips.contains(where: { $0.id == previousSelected }) {
            selectedClipID = previousSelected
        } else {
            selectedClipID = clips.first?.id
        }
    }

    func loadMoreIfNeeded(currentItem: ClipItem) {
        guard hasMorePages, let last = clips.last, last.id == currentItem.id else { return }
        let (kindsFilter, pinboardID) = activeFilters(for: selectedTab)
        let more = (try? database.fetchClips(
            query: searchQuery,
            kinds: kindsFilter,
            pinboardID: pinboardID,
            limit: pageSize,
            offset: currentOffset
        )) ?? []
        if !more.isEmpty {
            clips.append(contentsOf: more)
            currentOffset += more.count
        }
        hasMorePages = more.count == pageSize
    }

    func refreshStats() {
        totalSavedCount = (try? database.totalClipCount()) ?? 0
        diskUsageBytes = blobStorage.totalDiskUsageBytes()
        hasAccessibilityPermission = PasteEngine.hasAccessibilityPermission()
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

    func pasteSelectedClip(plainTextOnly: Bool, hidePanel: () -> Void) {
        guard let item = selectedClip else { return }
        pasteItem(item, plainTextOnly: plainTextOnly, hidePanel: hidePanel)
    }

    func pasteItem(at index: Int, plainTextOnly: Bool, hidePanel: () -> Void) {
        guard clips.indices.contains(index) else { return }
        pasteItem(clips[index], plainTextOnly: plainTextOnly, hidePanel: hidePanel)
    }

    func pasteItem(_ item: ClipItem, plainTextOnly: Bool, hidePanel: () -> Void) {
        let effectivePlainOnly = plainTextOnly || settings.pasteAsPlainTextByDefault
        let outcome = pasteEngine.paste(
            item: item,
            plainTextOnly: effectivePlainOnly,
            targetApp: targetApp,
            autoPaste: settings.autoPasteEnabled,
            hidePanel: hidePanel
        )

        switch outcome {
        case .pasted:
            promoteToTopAndRefresh(item)
        case .copiedOnlyMissingPermission:
            promoteToTopAndRefresh(item)
            showToast("已复制到剪贴板（授予辅助功能权限后可自动粘贴）")
        case .copiedOnlyAutoPasteDisabled:
            promoteToTopAndRefresh(item)
            showToast("已复制到剪贴板")
        case .failedMissingFiles:
            showToast("原文件已被移动或删除，无法粘贴")
        case .failedMissingPayload:
            showToast("内容文件缺失，无法粘贴")
        }
    }

    func copyOnly(_ item: ClipItem, plainTextOnly: Bool, hidePanel: () -> Void) {
        let outcome = pasteEngine.writeToPasteboard(item: item, plainTextOnly: plainTextOnly)
        switch outcome {
        case .pasted:
            promoteToTopAndRefresh(item)
            hidePanel()
        case .failedMissingFiles:
            showToast("原文件已被移动或删除")
        case .failedMissingPayload:
            showToast("内容文件缺失")
        default:
            promoteToTopAndRefresh(item)
            hidePanel()
        }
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
        reloadClips(preserveSelection: true)
    }

    func createPinboard(name: String, colorHex: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let created = try? database.createPinboard(name: trimmed, colorHex: colorHex) {
            reloadPinboards()
            selectedTab = .pinboard(created.id)
        }
    }

    func deletePinboard(_ pinboard: Pinboard) {
        try? database.deletePinboard(id: pinboard.id)
        reloadPinboards()
        reloadClips(preserveSelection: false)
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
