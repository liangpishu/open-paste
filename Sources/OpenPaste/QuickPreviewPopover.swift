import AppKit
import OpenPasteCore
import SwiftUI

/// Full-content preview overlay invoked by Space key or context menu.
struct QuickPreviewOverlay: View {
    let item: ClipItem
    let blobStorage: BlobStorage
    let onClose: () -> Void
    let onPaste: (Bool) -> Void

    @State private var fullText: String = ""
    @State private var loadedImage: NSImage?

    var body: some View {
        ZStack {
            Color.black.opacity(0.35)
                .ignoresSafeArea()
                .onTapGesture { onClose() }

            VStack(spacing: 0) {
                // Header
                HStack(spacing: 10) {
                    Image(systemName: item.kind.symbolName)
                        .foregroundStyle(Color.accentColor)
                    Text(item.kind.displayName)
                        .font(.system(size: 13, weight: .semibold))
                    if let app = item.sourceAppName {
                        Text("来自 \(app)")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    Text("· \(item.exactDateText)")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Spacer()

                    if item.kind != .image && item.kind != .file {
                        Button("纯文本粘贴") { onPaste(true) }
                            .controlSize(.small)
                    }
                    Button("粘贴") { onPaste(false) }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    Button {
                        onClose()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 15))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

                Divider()

                // Body
                Group {
                    switch item.kind {
                    case .image:
                        if let img = loadedImage {
                            ScrollView([.horizontal, .vertical]) {
                                Image(nsImage: img)
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .frame(maxWidth: 680, maxHeight: 220)
                                    .padding(12)
                            }
                        } else {
                            ProgressView()
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    case .file:
                        List(item.fileEntries, id: \.path) { entry in
                            HStack(spacing: 10) {
                                Image(nsImage: NSWorkspace.shared.icon(forFile: entry.path))
                                    .resizable()
                                    .frame(width: 24, height: 24)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.name)
                                        .font(.system(size: 12.5, weight: .medium))
                                    Text(entry.path)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer()
                                if entry.existsOnDisk {
                                    Button("在 Finder 显示") {
                                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: entry.path)])
                                    }
                                    .controlSize(.mini)
                                } else {
                                    Text("已移除")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.orange)
                                }
                            }
                        }
                    default:
                        ScrollView {
                            Text(fullText.isEmpty ? item.previewText : fullText)
                                .font(item.kind == .code ? .system(size: 12, design: .monospaced) : .system(size: 13))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(14)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: 740, maxHeight: 295)
            .background(.regularMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.35), radius: 22, y: 8)
            .padding(.horizontal, 24)
        }
        .task(id: item.id) {
            if item.kind == .image, let path = item.imageBlob ?? item.thumbnailBlob {
                let data = await Task.detached(priority: .userInitiated) {
                    blobStorage.loadData(relativePath: path)
                }.value
                if let data {
                    loadedImage = NSImage(data: data)
                }
            } else if item.kind != .file {
                // Lazily load full large text off the main thread, capped at 200k chars for safe Text rendering
                let text = await Task.detached(priority: .userInitiated) { () -> String in
                    let raw = blobStorage.loadFullPlainText(for: item)
                    if raw.count > 200_000 {
                        let end = raw.index(raw.startIndex, offsetBy: 200_000)
                        return String(raw[..<end]) + "\n\n……（内容过长，预览已截断至前 20 万字符，粘贴仍会保留完整全文）"
                    }
                    return raw
                }.value
                fullText = text
            }
        }
    }
}
