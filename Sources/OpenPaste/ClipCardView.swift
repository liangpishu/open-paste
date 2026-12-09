import AppKit
import OpenPasteCore
import SwiftUI

struct ClipCardView: View {
    let item: ClipItem
    let index: Int
    let isSelected: Bool
    let pinboards: [Pinboard]
    let blobStorage: BlobStorage
    let onSelect: () -> Void
    let onPaste: (Bool) -> Void
    let onCopyOnly: (Bool) -> Void
    let onDelete: () -> Void
    let onPreview: () -> Void
    let onAssignPinboard: (Int64?) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovering = false
    @State private var lastTapDate: Date = .distantPast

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
            color: isSelected
                ? Color.accentColor.opacity(0.32)
                : Color.black.opacity(colorScheme == .dark ? 0.35 : 0.12),
            radius: isSelected ? 10 : 6,
            x: 0,
            y: isSelected ? 4 : 2
        )
        .scaleEffect(isSelected ? 1.015 : (isHovering ? 1.006 : 1.0))
        .animation(.easeOut(duration: 0.14), value: isSelected)
        .animation(.easeOut(duration: 0.12), value: isHovering)
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onHover { hovering in
            isHovering = hovering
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

            Divider()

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
                Text(item.relativeDateText())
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
        ZStack {
            Color(nsColor: .underPageBackgroundColor).opacity(0.35)
            if let thumbPath = item.thumbnailBlob ?? item.imageBlob,
               let nsImage = blobStorage.loadCachedThumbnail(relativePath: thumbPath) {
                Image(nsImage: nsImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .padding(8)
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "photo")
                        .font(.system(size: 28))
                        .foregroundStyle(.secondary)
                    Text("图片预览不可用")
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
        let missingCount = item.fileEntries.filter { !$0.existsOnDisk }.count

        return VStack(spacing: 8) {
            Spacer(minLength: 2)

            if let thumbPath = item.thumbnailBlob,
               let nsImage = blobStorage.loadCachedThumbnail(relativePath: thumbPath) {
                Image(nsImage: nsImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxHeight: 88)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .shadow(color: .black.opacity(0.15), radius: 3, y: 1)
            } else if let first {
                let icon = NSWorkspace.shared.icon(forFile: first.path)
                Image(nsImage: icon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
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

                if missingCount > 0 {
                    Label(
                        missingCount == item.fileEntries.count ? "原文件不存在" : "\(missingCount) 个文件已移动",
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
        VStack(alignment: .leading, spacing: 8) {
            if let host = item.linkHost {
                HStack(spacing: 6) {
                    Image(systemName: "globe")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                    Text(host)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.accentColor.opacity(0.12))
                .clipShape(Capsule())
            }

            Text(item.previewText)
                .font(.system(size: 12))
                .foregroundStyle(Color.accentColor)
                .lineLimit(6)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)

            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var richTextCardBody: some View {
        let rtfData = item.rtfBlob.flatMap { blobStorage.loadData(relativePath: $0) }
        let htmlData = item.htmlBlob.flatMap { blobStorage.loadData(relativePath: $0) }
        let attributed = RichTextNormalizer.previewAttributedString(
            rtfData: rtfData,
            htmlData: htmlData,
            cacheKey: "clip-\(item.id)",
            isDarkMode: colorScheme == .dark
        )

        return Group {
            if let attributed {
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
        label.maximumNumberOfLines = 8
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        return label
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        nsView.attributedStringValue = attributedString
    }
}
