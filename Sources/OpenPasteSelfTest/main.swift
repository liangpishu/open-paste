import AppKit
import Foundation
import OpenPasteCore

struct SelfTestFailure: Error, CustomStringConvertible {
    let description: String
}

func assertEqual<T: Equatable>(_ a: T, _ b: T, _ message: String = "", file: String = #fileID, line: Int = #line) throws {
    guard a == b else {
        throw SelfTestFailure(description: "[\(file):\(line)] Expected \(a) == \(b). \(message)")
    }
}

func assertTrue(_ condition: Bool, _ message: String = "", file: String = #fileID, line: Int = #line) throws {
    guard condition else {
        throw SelfTestFailure(description: "[\(file):\(line)] Assertion failed. \(message)")
    }
}

func makeSandbox() throws -> (tempDir: URL, blobs: BlobStorage, db: DatabaseManager) {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("OpenPasteSelfTest-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    let blobs = try BlobStorage(baseDirectory: tempDir.appendingPathComponent("blobs", isDirectory: true))
    let db = try DatabaseManager(databaseURL: tempDir.appendingPathComponent("test.sqlite"))
    return (tempDir, blobs, db)
}

func testContentClassification() throws {
    let colorHex = ContentClassifier.classifyText("#3b82f6", hasRichPayload: false)
    try assertEqual(colorHex.kind, .color)
    try assertEqual(colorHex.colorHex, "#3B82F6")

    let shortHex = ContentClassifier.classifyText("#fff", hasRichPayload: false)
    try assertEqual(shortHex.kind, .color)
    try assertEqual(shortHex.colorHex, "#FFFFFF")

    let rgbColor = ContentClassifier.classifyText("rgb(16, 185, 129)", hasRichPayload: false)
    try assertEqual(rgbColor.kind, .color)
    try assertEqual(rgbColor.colorHex, "#10B981")

    let link = ContentClassifier.classifyText("https://www.github.com/apple/swift", hasRichPayload: false)
    try assertEqual(link.kind, .link)
    try assertEqual(link.linkHost, "github.com")

    let rich = ContentClassifier.classifyText("Hello Rich World", hasRichPayload: true)
    try assertEqual(rich.kind, .richText)

    let code = ContentClassifier.classifyText("func greet() -> String {\n    return \"hi\"\n}", hasRichPayload: false)
    try assertEqual(code.kind, .code)

    let plain = ContentClassifier.classifyText("今天下午三点开会讨论需求", hasRichPayload: false)
    try assertEqual(plain.kind, .text)
}

func testDatabaseInsertSearchDeduplicateAndDelete() throws {
    let (tempDir, _, db) = try makeSandbox()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let draft1 = ClipDraft(
        kind: .text,
        contentHash: ContentClassifier.sha256Hex("text:Hello OpenPaste Clipboard"),
        previewText: "Hello OpenPaste Clipboard",
        searchableText: "Hello OpenPaste Clipboard",
        plainTextInline: "Hello OpenPaste Clipboard",
        characterCount: 25,
        byteSize: 25,
        sourceAppName: "Notes"
    )
    let (item1, _) = try db.insertClip(draft1, maxHistoryCount: 100)

    let draft2 = ClipDraft(
        kind: .text,
        contentHash: ContentClassifier.sha256Hex("text:本地剪贴板中文搜索测试"),
        previewText: "本地剪贴板中文搜索测试",
        searchableText: "本地剪贴板中文搜索测试",
        plainTextInline: "本地剪贴板中文搜索测试",
        characterCount: 11,
        byteSize: 33,
        sourceAppName: "WeChat"
    )
    let (item2, _) = try db.insertClip(draft2, maxHistoryCount: 100)

    let enMatches = try db.fetchClips(query: "OpenP")
    try assertEqual(enMatches.count, 1)
    try assertEqual(enMatches.first?.id, item1.id)

    let zhMatches = try db.fetchClips(query: "中文搜索")
    try assertEqual(zhMatches.count, 1)
    try assertEqual(zhMatches.first?.id, item2.id)

    let appMatches = try db.fetchClips(query: "WeChat")
    try assertEqual(appMatches.count, 1)
    try assertEqual(appMatches.first?.id, item2.id)

    let touched = try db.touchIfExists(
        contentHash: draft1.contentHash,
        sourceAppBundleID: nil,
        sourceAppName: "Safari",
        sourceAppColorHex: "#007AFF",
        timestamp: Date().addingTimeInterval(5)
    )
    try assertEqual(touched?.id, item1.id)
    let ordered = try db.fetchClips()
    try assertEqual(ordered.first?.id, item1.id)

    _ = try db.deleteClip(id: item1.id)
    let remaining = try db.fetchClips()
    try assertEqual(remaining.count, 1)
    try assertEqual(remaining.first?.id, item2.id)

    // Multi-kind filtering test
    let richDraft = ClipDraft(
        kind: .richText,
        contentHash: ContentClassifier.sha256Hex("rich:styled"),
        previewText: "styled",
        searchableText: "styled",
        plainTextInline: "styled"
    )
    _ = try db.insertClip(richDraft, maxHistoryCount: 100)
    let onlyRich = try db.fetchClips(kinds: [.richText])
    try assertEqual(onlyRich.count, 1)
    try assertEqual(onlyRich.first?.kind, .richText)

    let textBucket = try db.fetchClips(kinds: [.text, .code, .color])
    try assertEqual(textBucket.count, 1)
    try assertEqual(textBucket.first?.kind, .text)

    // Promoting an older item moves it back to index 0
    try db.promoteClipToTop(id: item2.id, timestamp: Date().addingTimeInterval(100))
    let reordered = try db.fetchClips()
    try assertEqual(reordered.first?.id, item2.id)

    // countClips matches filtered totals
    try assertEqual(try db.countClips(), 2)
    try assertEqual(try db.countClips(kinds: [.richText]), 1)
    try assertEqual(try db.countClips(query: "中文搜索"), 1)
}

func testFailedPastePreservesExistingClipboard() throws {
    let (tempDir, blobs, db) = try makeSandbox()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let settings = SettingsStore()
    let hotKey = HotKeyManager()
    let testPB = NSPasteboard.withUniqueName()
    defer { testPB.releaseGlobally() }

    testPB.clearContents()
    testPB.setString("KEEP_ME_SAFE", forType: .string)

    let monitor = ClipboardMonitor(database: db, blobStorage: blobs, settings: settings, pasteboard: testPB)
    let engine = PasteEngine(blobStorage: blobs, monitor: monitor, hotKeyManager: hotKey, pasteboard: testPB)

    let missingFileClip = ClipItem(
        id: 999,
        kind: .file,
        contentHash: "missing",
        previewText: "ghost.pdf",
        plainTextInline: nil,
        plainTextBlob: nil,
        rtfBlob: nil,
        htmlBlob: nil,
        imageBlob: nil,
        thumbnailBlob: nil,
        fileEntries: [FileEntry(path: "/nonexistent/path/ghost.pdf", name: "ghost.pdf", fileSize: 100, uti: nil, isDirectory: false)],
        characterCount: 9,
        byteSize: 100,
        imageWidth: nil,
        imageHeight: nil,
        colorHex: nil,
        linkHost: nil,
        sourceAppBundleID: nil,
        sourceAppName: nil,
        sourceAppColorHex: nil,
        pinboardID: nil,
        createdAt: Date(),
        updatedAt: Date()
    )

    let outcome = engine.writeToPasteboard(item: missingFileClip, plainTextOnly: false)
    try assertEqual(outcome, .failedMissingFiles)
    try assertEqual(testPB.string(forType: .string), "KEEP_ME_SAFE", "Clipboard must not be wiped when paste fails")

    let missingImageClip = ClipItem(
        id: 1000,
        kind: .image,
        contentHash: "missing-img",
        previewText: "img",
        plainTextInline: nil,
        plainTextBlob: nil,
        rtfBlob: nil,
        htmlBlob: nil,
        imageBlob: "does-not-exist.png",
        thumbnailBlob: nil,
        fileEntries: [],
        characterCount: 0,
        byteSize: 0,
        imageWidth: 100,
        imageHeight: 100,
        colorHex: nil,
        linkHost: nil,
        sourceAppBundleID: nil,
        sourceAppName: nil,
        sourceAppColorHex: nil,
        pinboardID: nil,
        createdAt: Date(),
        updatedAt: Date()
    )

    let imgOutcome = engine.writeToPasteboard(item: missingImageClip, plainTextOnly: false)
    try assertEqual(imgOutcome, .failedMissingPayload)
    try assertEqual(testPB.string(forType: .string), "KEEP_ME_SAFE", "Clipboard must not be wiped when image blob is missing")

    // Corrupted image blob (non-decodable bytes) must also fail without wiping existing clipboard
    let corruptBlob = try blobs.saveData(Data("not-a-valid-png-image".utf8), ext: "png")
    let corruptImageClip = ClipItem(
        id: 1001,
        kind: .image,
        contentHash: "corrupt-img",
        previewText: "corrupt",
        plainTextInline: nil,
        plainTextBlob: nil,
        rtfBlob: nil,
        htmlBlob: nil,
        imageBlob: corruptBlob,
        thumbnailBlob: nil,
        fileEntries: [],
        characterCount: 0,
        byteSize: 21,
        imageWidth: 100,
        imageHeight: 100,
        colorHex: nil,
        linkHost: nil,
        sourceAppBundleID: nil,
        sourceAppName: nil,
        sourceAppColorHex: nil,
        pinboardID: nil,
        createdAt: Date(),
        updatedAt: Date()
    )
    let corruptOutcome = engine.writeToPasteboard(item: corruptImageClip, plainTextOnly: false)
    try assertEqual(corruptOutcome, .failedMissingPayload)
    try assertEqual(testPB.string(forType: .string), "KEEP_ME_SAFE", "Clipboard must not be wiped when image fails to decode")
}

func testRichTextContentHashDiffersForSameLengthColors() throws {
    let redHTML = Data("<span style=\"color:#FF0000\">Hello</span>".utf8)
    let greenHTML = Data("<span style=\"color:#00FF00\">Hello</span>".utf8)
    try assertEqual(redHTML.count, greenHTML.count)
    try assertTrue(ContentClassifier.sha256Hex(redHTML) != ContentClassifier.sha256Hex(greenHTML))
}

func testRetentionPrunesExpiredUnpinnedAndKeepsPinnedAndFresh() throws {
    let (tempDir, blobs, db) = try makeSandbox()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let board = try db.createPinboard(name: "永久收藏", colorHex: "#10B981")
    let now = Date()
    let twentyDaysAgo = now.addingTimeInterval(-20 * 86_400)
    let threeDaysAgo = now.addingTimeInterval(-3 * 86_400)
    let fourteenDaysCutoff = now.addingTimeInterval(-14 * 86_400)

    let expiredBlob = try blobs.saveText(String(repeating: "expired ", count: 5000), ext: "txt")
    let (expiredUnpinned, _) = try db.insertClip(
        ClipDraft(
            kind: .text,
            contentHash: ContentClassifier.sha256Hex("expired-unpinned"),
            previewText: "20天前未固定",
            searchableText: "20天前未固定",
            plainTextBlob: expiredBlob,
            createdAt: twentyDaysAgo
        ),
        maxHistoryCount: 100
    )

    let (expiredPinned, _) = try db.insertClip(
        ClipDraft(
            kind: .text,
            contentHash: ContentClassifier.sha256Hex("expired-pinned"),
            previewText: "20天前已固定",
            searchableText: "20天前已固定",
            plainTextInline: "20天前已固定",
            createdAt: twentyDaysAgo
        ),
        maxHistoryCount: 100
    )
    try db.assignPinboard(clipID: expiredPinned.id, pinboardID: board.id)

    let (freshUnpinned, _) = try db.insertClip(
        ClipDraft(
            kind: .text,
            contentHash: ContentClassifier.sha256Hex("fresh-unpinned"),
            previewText: "3天前未固定",
            searchableText: "3天前未固定",
            plainTextInline: "3天前未固定",
            createdAt: threeDaysAgo
        ),
        maxHistoryCount: 100
    )

    let prunedBlobs = try db.pruneExpiredUnpinned(olderThan: fourteenDaysCutoff)
    try assertEqual(prunedBlobs, [expiredBlob])
    blobs.delete(relativePaths: prunedBlobs)
    try assertEqual(blobs.loadText(relativePath: expiredBlob), nil)

    let remainingIDs = Set(try db.fetchClips().map(\.id))
    try assertTrue(!remainingIDs.contains(expiredUnpinned.id), "Expired unpinned clip must be pruned")
    try assertTrue(remainingIDs.contains(expiredPinned.id), "Expired pinned clip must be preserved")
    try assertTrue(remainingIDs.contains(freshUnpinned.id), "Fresh unpinned clip must be preserved")
}

func testLinkMetadataCustomTitleSearchAndUnpinRefresh() throws {
    let (tempDir, blobs, db) = try makeSandbox()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let twentyDaysAgo = Date().addingTimeInterval(-20 * 86_400)
    let (linkItem, _) = try db.insertClip(
        ClipDraft(
            kind: .link,
            contentHash: ContentClassifier.sha256Hex("link:https://github.com/liangpishu/open-paste"),
            previewText: "https://github.com/liangpishu/open-paste",
            searchableText: "https://github.com/liangpishu/open-paste",
            plainTextInline: "https://github.com/liangpishu/open-paste",
            linkHost: "github.com",
            createdAt: twentyDaysAgo
        ),
        maxHistoryCount: 100
    )

    let faviconPath = try blobs.saveData(Data([0x89, 0x50, 0x4E, 0x47]), ext: "png")
    _ = try db.updateLinkMetadata(clipID: linkItem.id, linkTitle: "OpenPaste — macOS Clipboard Manager", faviconBlob: faviconPath)
    try db.updateCustomTitle(clipID: linkItem.id, customTitle: "UAT 发布仓库")

    let byLinkTitle = try db.fetchClips(query: "Clipboard Manager")
    try assertEqual(byLinkTitle.count, 1)
    try assertEqual(byLinkTitle.first?.linkTitle, "OpenPaste — macOS Clipboard Manager")
    try assertEqual(byLinkTitle.first?.linkFaviconBlob, faviconPath)

    let byCustomTitle = try db.fetchClips(query: "UAT 发布")
    try assertEqual(byCustomTitle.count, 1)
    try assertEqual(byCustomTitle.first?.customTitle, "UAT 发布仓库")

    // Default favorite pinboard creation + unpin refreshes updated_at so old clip doesn't immediately expire
    let favBoard = try db.ensureDefaultFavoritePinboard()
    try assertEqual(favBoard.name, "常用收藏")
    try db.assignPinboard(clipID: linkItem.id, pinboardID: favBoard.id)
    try assertEqual(try db.countUnpinnedAffected(retentionDays: 14, maxHistoryCount: 100), 0)

    try db.assignPinboard(clipID: linkItem.id, pinboardID: nil)
    // After unpinning, updated_at is refreshed to now -> 0 clips affected by 14-day retention!
    try assertEqual(try db.countUnpinnedAffected(retentionDays: 14, maxHistoryCount: 100), 0)

    // Deleting the clip returns its favicon blob path too
    let removedBlobs = try db.deleteClip(id: linkItem.id)
    try assertTrue(removedBlobs.contains(faviconPath))
}

func testAffectedEstimationAndLoopbackFilter() throws {
    let (tempDir, _, db) = try makeSandbox()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let oldDate = Date().addingTimeInterval(-30 * 86_400)
    for i in 0..<3 {
        _ = try db.insertClip(
            ClipDraft(
                kind: .text,
                contentHash: ContentClassifier.sha256Hex("old-\(i)"),
                previewText: "old \(i)",
                searchableText: "old \(i)",
                plainTextInline: "old \(i)",
                createdAt: oldDate
            ),
            maxHistoryCount: 100
        )
    }
    try assertEqual(try db.countUnpinnedAffected(retentionDays: 14, maxHistoryCount: 100), 3)
    try assertEqual(try db.countUnpinnedAffected(retentionDays: 0, maxHistoryCount: 100), 0)

    try assertTrue(LinkMetadataFetcher.shouldSkipHost("localhost"))
    try assertTrue(LinkMetadataFetcher.shouldSkipHost("127.0.0.1"))
    try assertTrue(!LinkMetadataFetcher.shouldSkipHost("github.com"))
}

func testFTSTitleOverwriteAndClearLeavesZeroStaleMatches() throws {
    let (tempDir, _, db) = try makeSandbox()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let (clip, _) = try db.insertClip(
        ClipDraft(
            kind: .link,
            contentHash: ContentClassifier.sha256Hex("fts-title-test"),
            previewText: "https://example.org/docs",
            searchableText: "https://example.org/docs",
            plainTextInline: "https://example.org/docs",
            linkHost: "example.org"
        ),
        maxHistoryCount: 100
    )

    try db.updateCustomTitle(clipID: clip.id, customTitle: "AlphaReleaseNotes")
    try assertEqual(try db.fetchClips(query: "AlphaReleaseNotes").count, 1)

    // Rename custom title -> old title must disappear completely from FTS + LIKE
    try db.updateCustomTitle(clipID: clip.id, customTitle: "BetaProductionDoc")
    try assertEqual(try db.fetchClips(query: "AlphaReleaseNotes").count, 0, "Old custom title must not remain searchable in FTS")
    try assertEqual(try db.fetchClips(query: "BetaProductionDoc").count, 1)

    // Clear custom title -> previous custom title must return 0 matches
    try db.updateCustomTitle(clipID: clip.id, customTitle: nil)
    try assertEqual(try db.fetchClips(query: "BetaProductionDoc").count, 0, "Cleared custom title must not remain searchable in FTS")

    // Updating link_title overwrites previous FTS link_title cleanly
    _ = try db.updateLinkMetadata(clipID: clip.id, linkTitle: "InitialWebTitle", faviconBlob: nil)
    try assertEqual(try db.fetchClips(query: "InitialWebTitle").count, 1)
    _ = try db.updateLinkMetadata(clipID: clip.id, linkTitle: "RefreshedWebTitle", faviconBlob: nil)
    try assertEqual(try db.fetchClips(query: "InitialWebTitle").count, 0, "Old link title must not remain searchable after refresh")
    try assertEqual(try db.fetchClips(query: "RefreshedWebTitle").count, 1)
}

func testDeletePinboardRefreshesUpdatedAtForGraceWindow() throws {
    let (tempDir, _, db) = try makeSandbox()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let board = try db.createPinboard(name: "临时收藏分组", colorHex: "#F59E0B")
    let twentyFiveDaysAgo = Date().addingTimeInterval(-25 * 86_400)
    let (oldClip, _) = try db.insertClip(
        ClipDraft(
            kind: .text,
            contentHash: ContentClassifier.sha256Hex("old-pinned-before-board-delete"),
            previewText: "25天前收藏的账号信息",
            searchableText: "25天前收藏的账号信息",
            plainTextInline: "25天前收藏的账号信息",
            createdAt: twentyFiveDaysAgo
        ),
        maxHistoryCount: 100
    )
    try db.assignPinboard(clipID: oldClip.id, pinboardID: board.id)
    try assertEqual(try db.countClips(pinboardID: board.id), 1)

    // Deleting the pinboard unpins the clip AND refreshes updated_at so 14-day retention won't wipe it
    try db.deletePinboard(id: board.id)
    try assertEqual(try db.countUnpinnedAffected(retentionDays: 14, maxHistoryCount: 100), 0)

    let cutoff = Date().addingTimeInterval(-14 * 86_400)
    _ = try db.pruneExpiredUnpinned(olderThan: cutoff)
    let remaining = try db.fetchClips()
    try assertEqual(remaining.count, 1)
    try assertEqual(remaining.first?.id, oldClip.id)
    try assertEqual(remaining.first?.pinboardID, nil)
}

func testLinkMetadataPrivateAndSensitiveURLFiltering() throws {
    let shouldSkip = [
        "http://localhost:3000/dashboard",
        "http://127.0.0.1:8080/api",
        "http://10.0.1.5/gitlab/project",
        "http://192.168.1.10/admin",
        "http://172.16.0.12/jira/browse/ABC-1",
        "http://100.64.1.2/tailscale",
        "http://169.254.169.254/latest/meta-data",
        "http://intranet/wiki",
        "https://nas.local/share",
        "https://service.corp.internal/status",
        "https://user:pass@example.com/private",
        "https://example.com/account/reset-password/xyz",
        "https://example.com/email/unsubscribe?id=42",
        "https://example.com/auth?token=abc123",
        "https://example.com/callback?access_token=secret",
        "https://s3.amazonaws.com/bucket/file?X-Amz-Signature=deadbeef"
    ]
    for raw in shouldSkip {
        let url = URL(string: raw)!
        try assertTrue(LinkMetadataFetcher.shouldSkipURL(url), "Expected shouldSkipURL == true for \(raw)")
    }

    let shouldAllow = [
        "https://github.com/liangpishu/open-paste",
        "https://developer.apple.com/documentation/linkpresentation?language=objc",
        "https://example.com/search?postcode=100000&hotkey=1"
    ]
    for raw in shouldAllow {
        let url = URL(string: raw)!
        try assertTrue(!LinkMetadataFetcher.shouldSkipURL(url), "Expected shouldSkipURL == false for \(raw)")
    }
}

func testLargeTextBlobOffloadingAndCleanup() throws {
    let (tempDir, blobs, db) = try makeSandbox()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let bigText = String(repeating: "OpenPaste大文本性能测试1234567890\n", count: 3500)
    try assertTrue(bigText.utf8.count > ContentClassifier.inlineTextThresholdBytes)

    let blobPath = try blobs.saveText(bigText, ext: "txt")
    let draft = ClipDraft(
        kind: .text,
        contentHash: ContentClassifier.sha256Hex("text:\(bigText)"),
        previewText: ContentClassifier.makePreviewText(from: bigText),
        searchableText: ContentClassifier.makeSearchableText(from: bigText),
        plainTextInline: nil,
        plainTextBlob: blobPath,
        characterCount: bigText.count,
        byteSize: Int64(bigText.utf8.count)
    )

    let (item, _) = try db.insertClip(draft, maxHistoryCount: 100)
    try assertEqual(item.plainTextInline, nil)
    try assertEqual(item.plainTextBlob, blobPath)
    try assertTrue(item.previewText.count <= ContentClassifier.previewMaxCharacters + 2)
    try assertEqual(blobs.loadFullPlainText(for: item), bigText)

    let removedBlobs = try db.deleteClip(id: item.id)
    try assertEqual(removedBlobs, [blobPath])
    blobs.delete(relativePaths: removedBlobs)
    try assertEqual(blobs.loadText(relativePath: blobPath), nil)
}

func testPinboardProtectsClipFromHistoryPruning() throws {
    let (tempDir, _, db) = try makeSandbox()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let board = try db.createPinboard(name: "常用模板", colorHex: "#3B82F6")
    let pinnedDraft = ClipDraft(
        kind: .text,
        contentHash: ContentClassifier.sha256Hex("pinned-item"),
        previewText: "重要模板内容",
        searchableText: "重要模板内容",
        plainTextInline: "重要模板内容",
        characterCount: 6,
        byteSize: 18,
        createdAt: Date().addingTimeInterval(-1000)
    )
    let (pinnedItem, _) = try db.insertClip(pinnedDraft, maxHistoryCount: 50)
    try db.assignPinboard(clipID: pinnedItem.id, pinboardID: board.id)

    for i in 0..<55 {
        let d = ClipDraft(
            kind: .text,
            contentHash: ContentClassifier.sha256Hex("item-\(i)"),
            previewText: "条目 \(i)",
            searchableText: "条目 \(i)",
            plainTextInline: "条目 \(i)",
            characterCount: 5,
            byteSize: 10,
            createdAt: Date().addingTimeInterval(Double(i))
        )
        _ = try db.insertClip(d, maxHistoryCount: 50)
    }

    let pinnedList = try db.fetchClips(pinboardID: board.id)
    try assertEqual(pinnedList.count, 1)
    try assertEqual(pinnedList.first?.id, pinnedItem.id)
    try assertEqual(try db.totalClipCount(), 51)
}

func testRichTextNormalizerClampsFontAndFixesDarkModeContrast() throws {
    let darkTextOnBlack = NSMutableAttributedString(
        string: "Huge Black Heading",
        attributes: [
            .font: NSFont.boldSystemFont(ofSize: 48),
            .foregroundColor: NSColor.black
        ]
    )
    let rtfData = try darkTextOnBlack.data(
        from: NSRange(location: 0, length: darkTextOnBlack.length),
        documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]
    )

    let normalized = RichTextNormalizer.previewAttributedString(
        rtfData: rtfData,
        htmlData: nil,
        cacheKey: "unit-test-rtf",
        isDarkMode: true
    )

    try assertTrue(normalized != nil, "Normalized attributed string should not be nil")
    let attrs = normalized!.attributes(at: 0, effectiveRange: nil)
    let font = attrs[.font] as? NSFont
    try assertTrue(font != nil)
    try assertTrue(font!.pointSize <= 14.5, "Font size should be clamped <= 14.5pt")

    let fg = (attrs[.foregroundColor] as? NSColor)?.usingColorSpace(.sRGB)
    try assertTrue(fg != nil)
    try assertTrue(fg!.redComponent > 0.7, "Black text should be lifted to high-contrast light text in dark mode")
}

func testSoundEffectsSynthesisAndSettingsPersistence() throws {
    let copyWAV = SoundEffects.synthesizeWAV(for: .copy)
    let pasteWAV = SoundEffects.synthesizeWAV(for: .paste)

    try assertTrue(copyWAV.count > 44, "Copy WAV must contain PCM audio payload")
    try assertTrue(pasteWAV.count > 44, "Paste WAV must contain PCM audio payload")
    try assertTrue(copyWAV != pasteWAV, "Copy and paste sounds must have distinct waveforms")

    // Verify valid RIFF / WAVE / data header structure
    try assertEqual(String(data: copyWAV.subdata(in: 0..<4), encoding: .ascii), "RIFF")
    try assertEqual(String(data: copyWAV.subdata(in: 8..<12), encoding: .ascii), "WAVE")
    try assertEqual(String(data: copyWAV.subdata(in: 36..<40), encoding: .ascii), "data")

    // Verify click-free zero start & end sample
    let firstSample = copyWAV.subdata(in: 44..<46).withUnsafeBytes { $0.load(as: Int16.self).littleEndian }
    let lastSample = copyWAV.subdata(in: (copyWAV.count - 2)..<copyWAV.count).withUnsafeBytes { $0.load(as: Int16.self).littleEndian }
    try assertEqual(firstSample, 0, "Waveform must start at 0 to avoid DC click")
    try assertEqual(lastSample, 0, "Waveform must end at 0 to avoid trailing pop")

    // Verify macOS AppKit NSSound can actually decode both synthesized WAV buffers
    try assertTrue(NSSound(data: copyWAV) != nil, "NSSound must decode copy WAV cleanly")
    try assertTrue(NSSound(data: pasteWAV) != nil, "NSSound must decode paste WAV cleanly")

    // Verify SettingsStore persistence using an isolated suite
    let suiteName = "com.openpaste.selftest.\(UUID().uuidString)"
    let testDefaults = UserDefaults(suiteName: suiteName)!
    defer { testDefaults.removePersistentDomain(forName: suiteName) }

    let store1 = SettingsStore(defaults: testDefaults)
    try assertEqual(store1.soundEffectsEnabled, true)
    try assertEqual(store1.soundEffectStyle, .applePop)
    try assertEqual(store1.soundEffectVolume, 0.80)

    store1.soundEffectsEnabled = false
    store1.soundEffectStyle = .appleTactile
    store1.soundEffectVolume = 0.65

    let store2 = SettingsStore(defaults: testDefaults)
    try assertEqual(store2.soundEffectsEnabled, false)
    try assertEqual(store2.soundEffectStyle, .appleTactile)
    try assertEqual(store2.soundEffectVolume, 0.65)

    // Verify legacy "bubble" / "system" raw values migrate cleanly
    testDefaults.set("bubble", forKey: "openpaste.soundEffectStyle")
    try assertEqual(SettingsStore(defaults: testDefaults).soundEffectStyle, .applePop)
    testDefaults.set("system", forKey: "openpaste.soundEffectStyle")
    try assertEqual(SettingsStore(defaults: testDefaults).soundEffectStyle, .appleCrisp)
}

func testOpenGraphParserAndDatabaseDescriptionAndImageLifecycle() throws {
    let html1 = """
    <html><head>
      <title>Fallback Title</title>
      <meta property="og:title" content="MediAsas &amp; Kaotim" />
      <meta content="Essential medical protection from RM54/month &mdash; Cashless&#39;s best." property="og:description" />
      <meta property="og:image" content="/assets/og-cover.jpg" />
    </head><body>ignored</body></html>
    """
    let parsed1 = LinkMetadataFetcher.parseOpenGraph(
        from: html1,
        baseURL: URL(string: "https://uat3-mediasas.kaotim.my/getquote/abc")
    )
    try assertEqual(parsed1.title, "MediAsas & Kaotim")
    try assertEqual(parsed1.description, "Essential medical protection from RM54/month — Cashless's best.")
    try assertEqual(parsed1.imageURL?.absoluteString, "https://uat3-mediasas.kaotim.my/assets/og-cover.jpg")

    let html2 = """
    <html><head>
      <title>Plain &quot;Docs&quot;</title>
      <meta name="description" content="Standard meta description fallback" />
    </head></html>
    """
    let parsed2 = LinkMetadataFetcher.parseOpenGraph(from: html2, baseURL: URL(string: "https://example.org/docs"))
    try assertEqual(parsed2.title, "Plain \"Docs\"")
    try assertEqual(parsed2.description, "Standard meta description fallback")
    try assertEqual(parsed2.imageURL, nil)

    // Verify DB v4 link_description FTS search + overwrite + obsolete og:image blob cleanup
    let (tempDir, blobs, db) = try makeSandbox()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let (clip, _) = try db.insertClip(
        ClipDraft(
            kind: .link,
            contentHash: ContentClassifier.sha256Hex("og-db-test"),
            previewText: "https://uat3-mediasas.kaotim.my/getquote/123",
            searchableText: "https://uat3-mediasas.kaotim.my/getquote/123",
            plainTextInline: "https://uat3-mediasas.kaotim.my/getquote/123",
            linkHost: "uat3-mediasas.kaotim.my"
        ),
        maxHistoryCount: 100
    )

    let fav1 = try blobs.saveData(Data([0x89, 0x50, 0x4E, 0x47, 0x01]), ext: "png")
    let img1 = try blobs.saveData(Data([0x89, 0x50, 0x4E, 0x47, 0x02]), ext: "png")
    let obsolete1 = try db.updateLinkMetadata(
        clipID: clip.id,
        linkTitle: "MediAsas by Kaotim",
        linkDescription: "Essential medical protection from RM54",
        faviconBlob: fav1,
        imageBlob: img1
    )
    try assertEqual(obsolete1, [])

    let byDesc = try db.fetchClips(query: "RM54")
    try assertEqual(byDesc.count, 1)
    try assertEqual(byDesc.first?.linkDescription, "Essential medical protection from RM54")
    try assertEqual(byDesc.first?.linkImageBlob, img1)

    // Refresh description + image -> old description disappears from FTS and old image blob is returned for cleanup
    let img2 = try blobs.saveData(Data([0x89, 0x50, 0x4E, 0x47, 0x03]), ext: "png")
    let obsolete2 = try db.updateLinkMetadata(
        clipID: clip.id,
        linkTitle: nil,
        linkDescription: "Updated Cashless Admission Coverage",
        faviconBlob: nil,
        imageBlob: img2
    )
    try assertEqual(obsolete2, [img1])
    try assertEqual(try db.fetchClips(query: "RM54").count, 0, "Stale OG description must not remain in FTS")
    try assertEqual(try db.fetchClips(query: "Cashless").count, 1)

    let deletedBlobs = try db.deleteClip(id: clip.id)
    try assertTrue(deletedBlobs.contains(fav1))
    try assertTrue(deletedBlobs.contains(img2))
}

func testUpdatePinboardPreservesOrderAndPinnedClips() throws {
    let (tempDir, _, db) = try makeSandbox()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let first = try db.createPinboard(name: "工作链接", colorHex: "#3B82F6")
    let second = try db.createPinboard(name: "旧名称", colorHex: "#10B981")

    let (clip, _) = try db.insertClip(
        ClipDraft(
            kind: .text,
            contentHash: ContentClassifier.sha256Hex("clip-in-renamed-board"),
            previewText: "已收藏的测试账号",
            searchableText: "已收藏的测试账号",
            plainTextInline: "已收藏的测试账号"
        ),
        maxHistoryCount: 100
    )
    try db.assignPinboard(clipID: clip.id, pinboardID: second.id)

    let updated = try db.updatePinboard(id: second.id, name: "常用测试账号", colorHex: "#A855F7")
    try assertTrue(updated != nil, "Updating existing pinboard must return updated model")
    try assertEqual(updated?.id, second.id)
    try assertEqual(updated?.name, "常用测试账号")
    try assertEqual(updated?.colorHex, "#A855F7")
    try assertEqual(updated?.sortOrder, second.sortOrder)

    // Verify order and persistence in database
    let boards = try db.fetchPinboards()
    try assertEqual(boards.map(\.id), [first.id, second.id])
    try assertEqual(boards[1].name, "常用测试账号")
    try assertEqual(boards[1].colorHex, "#A855F7")

    // Verify clips pinned to this board remain intact
    let pinnedClips = try db.fetchClips(pinboardID: second.id)
    try assertEqual(pinnedClips.count, 1)
    try assertEqual(pinnedClips.first?.id, clip.id)

    // Updating a missing pinboard returns nil cleanly
    let missing = try db.updatePinboard(id: 999_999, name: "不存在", colorHex: "#FFFFFF")
    try assertEqual(missing, nil)
}

func testReorderPinboardsPersistsOrderAndNextSortOrder() throws {
    let (tempDir, _, db) = try makeSandbox()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let a = try db.createPinboard(name: "A组", colorHex: "#3B82F6")
    let b = try db.createPinboard(name: "B组", colorHex: "#10B981")
    let c = try db.createPinboard(name: "C组", colorHex: "#F59E0B")

    let (clip, _) = try db.insertClip(
        ClipDraft(
            kind: .text,
            contentHash: ContentClassifier.sha256Hex("clip-in-reordered-board"),
            previewText: "排序后仍在 C 组",
            searchableText: "排序后仍在 C 组",
            plainTextInline: "排序后仍在 C 组"
        ),
        maxHistoryCount: 100
    )
    try db.assignPinboard(clipID: clip.id, pinboardID: c.id)

    try db.reorderPinboards(orderedIDs: [c.id, a.id, b.id])
    let reordered = try db.fetchPinboards()
    try assertEqual(reordered.map(\.id), [c.id, a.id, b.id])
    try assertEqual(reordered.map(\.sortOrder), [1, 2, 3])

    // Newly created pinboard appends cleanly after reordered boards
    let d = try db.createPinboard(name: "D组", colorHex: "#8B5CF6")
    let afterInsert = try db.fetchPinboards()
    try assertEqual(afterInsert.map(\.id), [c.id, a.id, b.id, d.id])
    try assertEqual(d.sortOrder, 4)

    // Pinned clips stay intact
    let cClips = try db.fetchClips(pinboardID: c.id)
    try assertEqual(cClips.count, 1)
    try assertEqual(cClips.first?.id, clip.id)
}

let suite: [(String, () throws -> Void)] = [
    ("Content classification", testContentClassification),
    ("SQLite insert, FTS5 + CJK search, dedup, delete", testDatabaseInsertSearchDeduplicateAndDelete),
    ("Large text >32KB blob offloading & cleanup", testLargeTextBlobOffloadingAndCleanup),
    ("Pinboard protection from history pruning", testPinboardProtectsClipFromHistoryPruning),
    ("RichTextNormalizer font clamp & dark mode contrast", testRichTextNormalizerClampsFontAndFixesDarkModeContrast),
    ("Failed paste preserves existing clipboard", testFailedPastePreservesExistingClipboard),
    ("Rich text content hash differs for same-length colors", testRichTextContentHashDiffersForSameLengthColors),
    ("Retention pruning removes expired unpinned and preserves pinned/fresh", testRetentionPrunesExpiredUnpinnedAndKeepsPinnedAndFresh),
    ("Link metadata, custom title search, default favorite, and unpin grace refresh", testLinkMetadataCustomTitleSearchAndUnpinRefresh),
    ("Retention affected count estimation and loopback host skip", testAffectedEstimationAndLoopbackFilter),
    ("FTS5 title rename and clear leaves zero stale matches", testFTSTitleOverwriteAndClearLeavesZeroStaleMatches),
    ("Deleting pinboard refreshes clip updated_at for retention grace", testDeletePinboardRefreshesUpdatedAtForGraceWindow),
    ("Link metadata skips private LAN, credentials, and sensitive token URLs", testLinkMetadataPrivateAndSensitiveURLFiltering),
    ("SoundEffects WAV synthesis, NSSound decode, and settings persistence", testSoundEffectsSynthesisAndSettingsPersistence),
    ("OpenGraph HTML parser and v4 link description/image DB lifecycle", testOpenGraphParserAndDatabaseDescriptionAndImageLifecycle),
    ("Updating pinboard name/color preserves sort order and pinned clips", testUpdatePinboardPreservesOrderAndPinnedClips),
    ("Reordering pinboards persists sort_order and keeps clips intact", testReorderPinboardsPersistsOrderAndNextSortOrder)
]

var passed = 0
for (name, fn) in suite {
    do {
        try fn()
        print("PASS: \(name)")
        passed += 1
    } catch {
        fputs("FAIL: \(name) -> \(error)\n", stderr)
        exit(1)
    }
}
print("All \(passed)/\(suite.count) OpenPasteCore tests passed.")
