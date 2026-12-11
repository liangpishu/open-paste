import AppKit
import OpenPasteCore
import SwiftUI

struct ClipCardView: View, Equatable {
    let item: ClipItem
    let index: Int
    let isSelected: Bool
    let relativeNow: Date
    let pinboards: [Pinboard]
    let blobStorage: BlobStorage
    let onSelect: () -> Void
    let onPaste: (Bool) -> Void
    let onCopyOnly: (Bool) -> Void
    let onDelete: () -> Void
    let onPreview: () -> Void
    let onAssignPinboard: (Int64?) -> Void
    let onToggleFavorite: () -> Void
    let onRename: () -> Void
    let onRefreshLink: () -> Void

    static func == (lhs: ClipCardView, rhs: ClipCardView) -> Bool {
        lhs.item == rhs.item
            && lhs.index == rhs.index
            && lhs.isSelected == rhs.isSelected
            && Int(lhs.relativeNow.timeIntervalSince1970 / 30) == Int(rhs.relativeNow.timeIntervalSince1970 / 30)
            && lhs.pinboards == rhs.pinboards
    }

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovering = false
    @State private var lastTapDate: Date = .distantPast
    @State private var asyncThumbnail: NSImage?
    @State private var asyncFavicon: NSImage?
    @State private var asyncLinkImage: NSImage?
    @State private var asyncRichText: NSAttributedString?
    @State private var asyncFileIcon: NSImage?
    @State private var asyncMissingFileCount: Int = 0

    private var assetTaskID: String {
        "\(item.id)-\(item.thumbnailBlob ?? "")-\(item.linkFaviconBlob ?? "")-\(item.linkImageBlob ?? "")-\(colorScheme == .dark ? "d" : "l")"
    }

    private var headerAccentHex: String { item.accentColorHex }

    private var headerColor: Color {
        if let ns = AppColorExtractor.nsColor(fromHex: headerAccentHex) {
            return Color(nsColor: ns)
        }
        return Color.accentColor
    }

    private var headerUsesDarkText: Bool {
        AppColorExtractor.isLightColor(hex: headerAccentHex)
    }

    private var cardSurfaceColor: Color {
        colorScheme == .dark
            ? Color(white: 0.145, opacity: 0.96)
            : Color(white: 0.99, opacity: 0.97)
    }

    private var pinnedBoard: Pinboard? {
        guard let pid = item.pinboardID else { return nil }
        return pinboards.first(where: { $0.id == pid })
    }

    private var unpinActionTitle: String {
        if let board = pinnedBoard {
            return "取消固定（\(board.name)）"
        }
        return "取消固定"
    }

    var body: some View {
        VStack(spacing: 0) {
            cardHeader
            cardBody
            cardFooter
        }
        .frame(width: 256, height: 236)
        .background(cardSurfaceColor)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    isSelected
                        ? Color.accentColor
                        : (colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.08)),
                    lineWidth: isSelected ? 2.5 : 1
                )
        )
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.32 : 0.12),
            radius: 7,
            x: 0,
            y: 3
        )
        .scaleEffect(isSelected ? 1.014 : 1.0)
        .animation(.easeOut(duration: 0.13), value: isSelected)
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onHover { hovering in
            isHovering = hovering
        }
        .task(id: assetTaskID) {
            await loadCardAssetsIfNeeded()
        }
        .onTapGesture {
            let now = Date()
            let clickCount = NSApp.currentEvent?.clickCount ?? 1
            let isDoubleClick = clickCount >= 2 || now.timeIntervalSince(lastTapDate) <= NSEvent.doubleClickInterval
            if isDoubleClick {
                lastTapDate = .distantPast
                let plainOnly = NSEvent.modifierFlags.contains(.shift)
                onSelect()
                onPaste(plainOnly)
            } else {
                lastTapDate = now
                onSelect()
            }
        }
        .contextMenu {
            Button("粘贴") { onPaste(false) }
            if item.kind == .richText || item.kind == .text || item.kind == .code || item.kind == .link || item.kind == .color {
                Button("粘贴为纯文本 (⇧↵)") { onPaste(true) }
            }
            Button("仅复制到剪贴板") { onCopyOnly(false) }
            Button("预览完整内容 (Space)") { onPreview() }

            if item.kind == .link {
                if let url = URL(string: blobStorage.loadFullPlainText(for: item).trimmingCharacters(in: .whitespacesAndNewlines)) {
                    Button("在浏览器中打开") {
                        NSWorkspace.shared.open(url)
                    }
                }
                Button("刷新链接预览") {
                    onRefreshLink()
                }
            }

            Divider()

            Button(item.pinboardID == nil ? "一键收藏到「常用收藏」" : unpinActionTitle) {
                onToggleFavorite()
            }
            Button((item.customTitle?.isEmpty == false) ? "修改备注标题…" : "添加备注标题…") {
                onRename()
            }

            Menu("固定到分组") {
                if item.pinboardID != nil {
                    Button("取消固定") { onAssignPinboard(nil) }
                    Divider()
                }
                if pinboards.isEmpty {
                    Text("暂无分组（点击顶部 + 新建）")
                } else {
                    ForEach(pinboards) { board in
                        Button {
                            onAssignPinboard(board.id)
                        } label: {
                            if item.pinboardID == board.id {
                                Label(board.name, systemImage: "checkmark")
                            } else {
                                Text(board.name)
                            }
                        }
                    }
                }
            }

            if item.kind == .file, let first = item.fileEntries.first, first.existsOnDisk {
                Button("在 Finder 中显示") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: first.path)])
                }
            }

            Divider()

            Button("删除", role: .destructive) {
                onDelete()
            }
        }
    }

    // MARK: - Header (Paste-style colored bar + source app icon + relative date)

    private var cardHeader: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    if let customTitle = item.customTitle, !customTitle.isEmpty {
                        Text(customTitle)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(headerUsesDarkText ? Color.black.opacity(0.90) : Color.white)
                            .lineLimit(1)
                        Text("· \(item.kind.displayName)")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(headerUsesDarkText ? Color.black.opacity(0.60) : Color.white.opacity(0.80))
                            .lineLimit(1)
                    } else {
                        Text(item.kind.displayName)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(headerUsesDarkText ? Color.black.opacity(0.88) : Color.white)
                        if let appName = item.sourceAppName, !appName.isEmpty {
                            Text("· \(appName)")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(headerUsesDarkText ? Color.black.opacity(0.62) : Color.white.opacity(0.82))
                                .lineLimit(1)
                        }
                    }
                }
                Text(item.relativeDateText(now: relativeNow))
                    .font(.system(size: 11))
                    .foregroundStyle(headerUsesDarkText ? Color.black.opacity(0.58) : Color.white.opacity(0.8))
                    .help(item.exactDateText)
            }

            Spacer(minLength: 4)

            if let icon = AppColorExtractor.shared.appIcon(forBundleID: item.sourceAppBundleID) {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 28, height: 28)
                    .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
            } else {
                Image(systemName: item.kind.symbolName)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(headerUsesDarkText ? Color.black.opacity(0.75) : Color.white.opacity(0.92))
                    .frame(width: 28, height: 28)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 48)
        .background(
            LinearGradient(
                colors: [headerColor, headerColor.opacity(0.86)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
    }

    // MARK: - Body

    @ViewBuilder
    private var cardBody: some View {
        switch item.kind {
        case .color:
            colorCardBody
        case .image:
            imageCardBody
        case .file:
            fileCardBody
        case .link:
            linkCardBody
        case .richText:
            richTextCardBody
        case .code:
            codeCardBody
        case .text:
            plainTextCardBody
        }
    }

    private var colorCardBody: some View {
        let hex = item.colorHex ?? item.previewText
        let swatch = AppColorExtractor.nsColor(fromHex: hex).map { Color(nsColor: $0) } ?? .accentColor
        let darkText = AppColorExtractor.isLightColor(hex: hex)

        return ZStack {
            swatch
            VStack(spacing: 6) {
                Text(hex)
                    .font(.system(size: 20, weight: .bold, design: .monospaced))
                    .foregroundStyle(darkText ? Color.black.opacity(0.86) : Color.white)
                if item.previewText.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() != hex.uppercased() {
                    Text(item.previewText)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(darkText ? Color.black.opacity(0.62) : Color.white.opacity(0.82))
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var imageCardBody: some View {
        let thumbPath = item.thumbnailBlob ?? item.imageBlob
        let cachedImage = thumbPath.flatMap { blobStorage.cachedThumbnailIfLoaded(relativePath: $0) } ?? asyncThumbnail

        return ZStack {
            Color(nsColor: .underPageBackgroundColor).opacity(0.35)
            if let nsImage = cachedImage {
                Image(nsImage: nsImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .padding(8)
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "photo")
                        .font(.system(size: 28))
                        .foregroundStyle(.secondary)
                    Text("加载预览中…")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }

    private var fileCardBody: some View {
        let first = item.fileEntries.first
        let cachedThumb = item.thumbnailBlob.flatMap { blobStorage.cachedThumbnailIfLoaded(relativePath: $0) } ?? asyncThumbnail

        return VStack(spacing: 8) {
            Spacer(minLength: 2)

            if let nsImage = cachedThumb {
                Image(nsImage: nsImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxHeight: 88)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .shadow(color: .black.opacity(0.15), radius: 3, y: 1)
            } else if let icon = asyncFileIcon {
                Image(nsImage: icon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 56, height: 56)
            } else {
                Image(systemName: "doc.fill")
                    .font(.system(size: 36))
                    .foregroundStyle(.secondary)
                    .frame(width: 56, height: 56)
            }

            VStack(spacing: 3) {
                Text(first?.name ?? item.previewText)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.primary)

                if item.fileEntries.count > 1 {
                    Text("等共 \(item.fileEntries.count) 个项目")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                } else if let path = first?.path {
                    Text((path as NSString).deletingLastPathComponent)
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                if asyncMissingFileCount > 0 {
                    Label(
                        asyncMissingFileCount == item.fileEntries.count ? "原文件不存在" : "\(asyncMissingFileCount) 个文件已移动",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.orange)
                }
            }
            .padding(.horizontal, 12)

            Spacer(minLength: 2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var linkCardBody: some View {
        let cachedFavicon = item.linkFaviconBlob.flatMap { blobStorage.cachedThumbnailIfLoaded(relativePath: $0) } ?? asyncFavicon
        let cachedLinkImage = item.linkImageBlob.flatMap { blobStorage.cachedThumbnailIfLoaded(relativePath: $0) } ?? asyncLinkImage
        let hasTitle = item.linkTitle?.isEmpty == false
        let hasDescription = item.linkDescription?.isEmpty == false

        return VStack(alignment: .leading, spacing: 7) {
            if let host = item.linkHost {
                HStack(spacing: 6) {
                    if let favicon = cachedFavicon {
                        Image(nsImage: favicon)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 14, height: 14)
                            .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                    } else {
                        Image(systemName: "globe")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                    Text(host)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(Color.accentColor.opacity(0.12))
                .clipShape(Capsule())
            }

            if hasTitle || hasDescription {
                HStack(alignment: .top, spacing: 9) {
                    VStack(alignment: .leading, spacing: 3.5) {
                        if let linkTitle = item.linkTitle, !linkTitle.isEmpty {
                            Text(linkTitle)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(.primary)
                                .lineSpacing(1.5)
                                .lineLimit(hasDescription ? 2 : 3)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        if let linkDescription = item.linkDescription, !linkDescription.isEmpty {
                            Text(linkDescription)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineSpacing(1.5)
                                .lineLimit(hasTitle ? 3 : 4)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    if let ogImage = cachedLinkImage {
                        Image(nsImage: ogImage)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 56, height: 56)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.6)
                            )
                    }
                }

                Spacer(minLength: 2)

                Text(item.previewText)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(alignment: .top, spacing: 9) {
                    Text(item.previewText)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.accentColor)
                        .lineLimit(5)
                        .truncationMode(.middle)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if let ogImage = cachedLinkImage {
                        Image(nsImage: ogImage)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 56, height: 56)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.6)
                            )
                    }
                }

                Spacer(minLength: 0)
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var richTextCardBody: some View {
        let isDark = colorScheme == .dark
        let cached = RichTextNormalizer.cachedPreview(cacheKey: "clip-\(item.id)", isDarkMode: isDark) ?? asyncRichText

        return Group {
            if let attributed = cached {
                AttributedPreviewText(attributedString: attributed)
                    .allowsHitTesting(false)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 9)
            } else {
                plainTextCardBody
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .clipped()
    }

    // MARK: - Asynchronous Card Asset Loader (Zero Main-Thread Disk I/O During Scroll)

    private func loadCardAssetsIfNeeded() async {
        let storage = blobStorage
        let currentItem = item
        let isDark = colorScheme == .dark

        switch currentItem.kind {
        case .image:
            guard let thumbPath = currentItem.thumbnailBlob ?? currentItem.imageBlob else { return }
            if let cached = storage.cachedThumbnailIfLoaded(relativePath: thumbPath) {
                asyncThumbnail = cached
                return
            }
            let decoded = await Task.detached(priority: .userInitiated) {
                storage.loadCachedThumbnail(relativePath: thumbPath)
            }.value
            guard !Task.isCancelled else { return }
            asyncThumbnail = decoded

        case .file:
            let entries = currentItem.fileEntries
            let thumbPath = currentItem.thumbnailBlob
            // Only pure disk/filesystem work runs off the main thread; NSWorkspace.icon runs safely on MainActor
            let (thumb, missing) = await Task.detached(priority: .userInitiated) { () -> (NSImage?, Int) in
                let loadedThumb = thumbPath.flatMap { storage.loadCachedThumbnail(relativePath: $0) }
                let missingCount = entries.filter { !$0.existsOnDisk }.count
                return (loadedThumb, missingCount)
            }.value
            guard !Task.isCancelled else { return }
            asyncThumbnail = thumb
            asyncMissingFileCount = missing
            if thumb == nil, let firstPath = entries.first?.path {
                asyncFileIcon = NSWorkspace.shared.icon(forFile: firstPath)
            }

        case .richText:
            let cacheKey = "clip-\(currentItem.id)"
            if let cached = RichTextNormalizer.cachedPreview(cacheKey: cacheKey, isDarkMode: isDark) {
                asyncRichText = cached
                return
            }
            let rtfPath = currentItem.rtfBlob
            let htmlPath = currentItem.htmlBlob

            // Read blob bytes off main thread; parse & normalize with AppKit/NSFontManager safely on MainActor
            let (rtfBytes, htmlBytes) = await Task.detached(priority: .userInitiated) { () -> (Data?, Data?) in
                let rtf = rtfPath.flatMap { storage.loadData(relativePath: $0) }
                let html = (rtf == nil || rtf?.isEmpty == true) ? htmlPath.flatMap { storage.loadData(relativePath: $0) } : nil
                return (rtf, html)
            }.value

            guard !Task.isCancelled else { return }
            guard (rtfBytes != nil && !(rtfBytes?.isEmpty ?? true)) || (htmlBytes != nil && !(htmlBytes?.isEmpty ?? true)) else {
                return
            }
            await Task.yield()
            guard !Task.isCancelled else { return }
            asyncRichText = RichTextNormalizer.previewAttributedString(
                rtfData: rtfBytes,
                htmlData: htmlBytes,
                cacheKey: cacheKey,
                isDarkMode: isDark
            )

        case .link:
            let faviconPath = currentItem.linkFaviconBlob
            let ogImagePath = currentItem.linkImageBlob
            guard faviconPath != nil || ogImagePath != nil else { return }

            let cachedFav = faviconPath.flatMap { storage.cachedThumbnailIfLoaded(relativePath: $0) }
            let cachedImg = ogImagePath.flatMap { storage.cachedThumbnailIfLoaded(relativePath: $0) }
            if let cachedFav { asyncFavicon = cachedFav }
            if let cachedImg { asyncLinkImage = cachedImg }

            let needFav = faviconPath != nil && cachedFav == nil
            let needImg = ogImagePath != nil && cachedImg == nil
            guard needFav || needImg else { return }

            let (loadedFav, loadedImg) = await Task.detached(priority: .userInitiated) { () -> (NSImage?, NSImage?) in
                let fav = needFav ? faviconPath.flatMap { storage.loadCachedThumbnail(relativePath: $0) } : nil
                let img = needImg ? ogImagePath.flatMap { storage.loadCachedThumbnail(relativePath: $0) } : nil
                return (fav, img)
            }.value
            guard !Task.isCancelled else { return }
            if let loadedFav { asyncFavicon = loadedFav }
            if let loadedImg { asyncLinkImage = loadedImg }

        default:
            break
        }
    }

    private var codeCardBody: some View {
        Text(item.previewText)
            .font(.system(size: 11.2, design: .monospaced))
            .foregroundStyle(.primary)
            .lineSpacing(2.5)
            .lineLimit(9)
            .multilineTextAlignment(.leading)
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(
                colorScheme == .dark
                    ? Color.black.opacity(0.24)
                    : Color.black.opacity(0.035)
            )
    }

    private var plainTextCardBody: some View {
        Text(item.previewText)
            .font(.system(size: 12.5))
            .foregroundStyle(.primary)
            .lineSpacing(2.5)
            .lineLimit(8)
            .multilineTextAlignment(.leading)
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Footer

    private var cardFooter: some View {
        HStack(spacing: 6) {
            if let pinnedBoard {
                Circle()
                    .fill(AppColorExtractor.nsColor(fromHex: pinnedBoard.colorHex).map { Color(nsColor: $0) } ?? .orange)
                    .frame(width: 7, height: 7)
                    .help("已固定到「\(pinnedBoard.name)」")
            }

            Text(item.metaFooterText)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer(minLength: 4)

            if item.pinboardID != nil || isHovering {
                Button {
                    onToggleFavorite()
                } label: {
                    Image(systemName: item.pinboardID != nil ? "star.fill" : "star")
                        .font(.system(size: 10.5))
                        .foregroundStyle(item.pinboardID != nil ? Color.orange : Color.secondary)
                }
                .buttonStyle(.plain)
                .help(item.pinboardID == nil ? "一键收藏到「常用收藏」" : unpinActionTitle)
                .padding(.trailing, 2)
            }

            if isHovering {
                Button {
                    onDelete()
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("删除 (⌫)")
                .padding(.trailing, 2)
            }

            if index < 9 {
                Text("⌘\(index + 1)")
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.06))
                    )
            }
        }
        .padding(.horizontal, 11)
        .frame(height: 27)
        .background(
            colorScheme == .dark
                ? Color.white.opacity(0.035)
                : Color.black.opacity(0.025)
        )
    }
}

/// Non-interactive label subclass that never swallows mouse clicks meant for the parent SwiftUI card.
final class PassiveTextField: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func layout() {
        super.layout()
        if bounds.width > 0, abs(preferredMaxLayoutWidth - bounds.width) > 0.5 {
            preferredMaxLayoutWidth = bounds.width
        }
    }
}

/// Lightweight AppKit label for rendering normalized NSAttributedString without SwiftUI AttributedString conversion overhead.
struct AttributedPreviewText: NSViewRepresentable {
    let attributedString: NSAttributedString

    func makeNSView(context: Context) -> NSTextField {
        let label = PassiveTextField(wrappingLabelWithString: "")
        label.isEditable = false
        label.isSelectable = false
        label.drawsBackground = false
        label.isBezeled = false
        label.usesSingleLineMode = false
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 8
        label.cell?.wraps = true
        label.cell?.isScrollable = false
        label.cell?.truncatesLastVisibleLine = true
        label.preferredMaxLayoutWidth = 234
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        return label
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        nsView.attributedStringValue = attributedString
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextField, context: Context) -> CGSize? {
        let width = proposal.width ?? 234
        if width > 0, abs(nsView.preferredMaxLayoutWidth - width) > 0.5 {
            nsView.preferredMaxLayoutWidth = width
        }
        let height = proposal.height ?? 143
        return CGSize(width: width, height: height)
    }
}
