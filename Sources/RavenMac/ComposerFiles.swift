import AppKit
import RavenKit
import SwiftUI
import UniformTypeIdentifiers

/// Small cards for files waiting in the composer before Send.
struct StagedFilesStrip: View {
    let files: [StagedFile]
    let onRetry: (UUID) -> Void
    let onRemove: (UUID) -> Void

    var body: some View {
        // Caps height for many files (e.g. 10 in a narrow column) so the composer does not swallow the transcript.
        ScrollView(.vertical) {
            FlowLayout(spacing: 6) {
                ForEach(files) { file in
                    StagedFileCard(
                        file: file,
                        onRetry: { onRetry(file.id) },
                        onRemove: { onRemove(file.id) }
                    )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize, axes: .vertical)
        .frame(maxHeight: 144)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct StagedFileCard: View {
    let file: StagedFile
    let onRetry: () -> Void
    let onRemove: () -> Void

    private var statusText: String {
        switch file.status {
        case .uploading(let progress):
            let pct = Int((progress * 100).rounded())
            return pct > 0 ? "\(Session.formatFileSize(file.size)) · \(pct)%" : Session.formatFileSize(file.size)
        case .uploaded:
            return Session.formatFileSize(file.size)
        case .failed(let reason), .tooLarge(let reason):
            return reason
        }
    }

    private var accessibilityText: String {
        switch file.status {
        case .uploading(let progress):
            "\(file.name), \(Session.formatFileSize(file.size)), uploading \(Int((progress * 100).rounded())) percent"
        case .uploaded:
            "\(file.name), \(Session.formatFileSize(file.size)), ready to send"
        case .failed(let reason):
            "\(file.name), upload failed: \(reason)"
        case .tooLarge(let reason):
            "\(file.name), \(reason)"
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        HStack(spacing: 8) {
            preview
            VStack(alignment: .leading, spacing: 2) {
                Text(file.name)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(file.name)
                Text(statusText)
                    .font(.system(size: 11))
                    .foregroundStyle(file.isFailed ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    .lineLimit(file.isFailed ? 2 : 1)
                    .fixedSize(horizontal: false, vertical: file.isFailed)
                    .help(file.errorText ?? Session.formatFileSize(file.size))
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            controls
        }
        .padding(8)
        .frame(maxWidth: 248)
        .background(file.isFailed ? Theme.badge.opacity(0.08) : Theme.fill.opacity(0.45), in: shape)
        .overlay { shape.strokeBorder(file.isFailed ? Theme.badge.opacity(0.4) : Theme.border).allowsHitTesting(false) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityText)
    }

    @ViewBuilder private var preview: some View {
        if let thumb = file.thumbnail {
            Image(decorative: thumb, scale: 1)
                .resizable()
                .scaledToFill()
                .frame(width: 28, height: 28)
                .clipShape(.rect(cornerRadius: 6, style: .continuous))
                .accessibilityHidden(true)
        } else {
            let ext = (file.name as NSString).pathExtension.lowercased()
            fileTypeBadge(ext, isImage: file.isImage)
        }
    }

    private func fileTypeBadge(_ ext: String, isImage: Bool) -> some View {
        let color = switch ext {
        case "pdf": Theme.badge
        case "xls", "xlsx", "csv", "ods", "numbers": Theme.online
        case "doc", "docx", "odt", "rtf", "txt", "md", "pages": Theme.unreadDot
        default: Color.gray
        }
        return Group {
            if isImage {
                Image(systemName: "photo")
            } else if ext.isEmpty || (ext.count > 4 && !["numbers", "pages"].contains(ext)) {
                Image(systemName: "doc.fill")
            } else {
                Text(ext.prefix(3).uppercased()).font(.system(size: 8.5, weight: .bold))
            }
        }
        .foregroundStyle(.white)
        .frame(width: 28, height: 28)
        .background(color, in: .rect(cornerRadius: 6, style: .continuous))
        .accessibilityHidden(true)
    }

    @ViewBuilder private var controls: some View {
        HStack(spacing: 4) {
            if case .uploading(let progress) = file.status {
                UploadProgressRing(progress: progress)
                    .frame(width: 18, height: 18)
                    .accessibilityLabel("Uploading \(Int((progress * 100).rounded())) percent")
            }
            if case .failed = file.status {
                Button(action: onRetry) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .medium))
                        .frame(width: 20, height: 20)
                        .contentShape(.rect)
                }
                .buttonStyle(PressStyle())
                .help("Try again")
                .accessibilityLabel("Try uploading \(file.name) again")
            }
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(.rect)
            }
            .buttonStyle(PressStyle())
            .help("Remove file")
            .accessibilityLabel("Remove \(file.name)")
        }
    }
}

/// Circular progress ring drawn cleanly with Apple SwiftUI shapes.
struct UploadProgressRing: View {
    let progress: Double

    var body: some View {
        let clamped = min(max(progress, 0.04), 1)
        ZStack {
            Circle().stroke(Theme.border, lineWidth: 2)
            Circle()
                .trim(from: 0, to: clamped)
                .stroke(Theme.online, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
    }
}

/// Wraps a conversation or thread pane so files can be dropped onto the transcript or composer.
/// Keeps a single view tree when `isDisabled` flips so the transcript never remounts.
struct FileDropZone<Content: View>: View {
    let isDisabled: Bool
    let onDropFiles: ([URL]) -> Void
    @ViewBuilder let content: Content

    @ViewState private var isTargeted = false

    static func acceptsDrop(hasFileURLs: Bool, isDisabled: Bool) -> Bool {
        !isDisabled && hasFileURLs
    }

    var body: some View {
        content
            .overlay {
                if isTargeted && !isDisabled {
                    FileDropOverlay()
                        .allowsHitTesting(false)
                }
            }
            .onDrop(of: [.fileURL], delegate: FileURLDropDelegate(
                isDisabled: isDisabled,
                isTargeted: $isTargeted,
                onDropFiles: onDropFiles
            ))
    }
}

struct FileDropOverlay: View {
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.cardRadius - 2, style: .continuous)
        ZStack {
            shape.fill(Theme.card.opacity(0.92))
            shape.strokeBorder(Theme.focusBorder, style: StrokeStyle(lineWidth: 2, dash: [6, 5]))
            VStack(spacing: 10) {
                Image(systemName: "arrow.up.doc")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(.primary)
                    .frame(width: 48, height: 48)
                    .background(Theme.fill, in: .circle)
                Text("Drop files to upload")
                    .font(.headline)
                    .foregroundStyle(.primary)
            }
        }
        .padding(6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Drop files to upload")
    }
}

private struct FileURLDropDelegate: DropDelegate {
    let isDisabled: Bool
    @Binding var isTargeted: Bool
    let onDropFiles: ([URL]) -> Void

    func validateDrop(info: DropInfo) -> Bool {
        FileDropZone<EmptyView>.acceptsDrop(hasFileURLs: info.hasItemsConforming(to: [.fileURL]), isDisabled: isDisabled)
    }

    func dropEntered(info: DropInfo) {
        if validateDrop(info: info) { isTargeted = true }
    }

    func dropExited(info: DropInfo) {
        isTargeted = false
    }

    func performDrop(info: DropInfo) -> Bool {
        isTargeted = false
        guard validateDrop(info: info) else { return false }
        let providers = info.itemProviders(for: [.fileURL])
        guard !providers.isEmpty else { return false }
        loadURLs(from: providers)
        return true
    }

    private func loadURLs(from providers: [NSItemProvider]) {
        Task {
            var urls: [URL] = []
            for provider in providers {
                if let url = await loadFileURL(from: provider) { urls.append(url) }
            }
            if !urls.isEmpty { onDropFiles(urls) }
        }
    }

    private func loadFileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url: URL? = if let data = item as? Data {
                    URL(dataRepresentation: data, relativeTo: nil)
                } else if let direct = item as? URL {
                    direct
                } else if let string = item as? String {
                    URL(string: string)
                } else {
                    nil
                }
                continuation.resume(returning: url?.isFileURL == true ? url : nil)
            }
        }
    }
}
