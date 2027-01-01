import AppKit
import RavenKit
import SwiftUI
import UniformTypeIdentifiers

/// Small cards for files waiting in the composer before Send.
struct StagedFilesStrip: View {
    let files: [StagedFile]
    let onRetry: (UUID) -> Void
    let onRemove: (UUID) -> Void

    /// Some files are outside the short area, and some of them are below what shows.
    @ViewState private var isCut = false
    @ViewState private var hasMoreBelow = false

    var body: some View {
        // Caps height for many files (e.g. 10 in a narrow column) so the composer does not swallow the transcript.
        ScrollView(.vertical) {
            FlowLayout(spacing: 6) {
                ForEach(files) { file in
                    StagedFileCard(
                        file: file,
                        onPreview: { Self.preview(file.id, of: files, in: NSApp.keyWindow) },
                        onRetry: { onRetry(file.id) },
                        onRemove: { onRemove(file.id) }
                    )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize, axes: .vertical)
        // Cuts mid-way through the 3rd row (~2.4 rows) so it is obvious more files scroll below.
        .frame(maxHeight: 126)
        .fixedSize(horizontal: false, vertical: true)
        .onScrollGeometryChange(for: Bool.self) { $0.contentSize.height > $0.containerSize.height + 1 } action: { isCut = $1 }
        .onScrollGeometryChange(for: Bool.self) { $0.contentSize.height > $0.visibleRect.maxY + 1 } action: { hasMoreBelow = $1 }
        // Fades into what follows only while there is more below, so the last row at the end is whole.
        .mask {
            VStack(spacing: 0) {
                Color.black
                LinearGradient(colors: [.black, hasMoreBelow ? .clear : .black], startPoint: .top, endPoint: .bottom)
                    .frame(height: 16)
            }
        }
        // A cut row must not sit on the message text.
        .padding(.bottom, isCut ? 6 : 0)
    }

    /// Quick Look on the chosen file, and the arrow keys go through the others in the composer.
    static func preview(_ id: UUID, of files: [StagedFile], in window: NSWindow?) {
        let shown = files.filter { AttachmentRules.canQuickLook($0.name) }
        guard let index = shown.firstIndex(where: { $0.id == id }) else { return }
        _ = QuickLook.shared.newRequest()
        QuickLook.shared.show(shown.map { QuickLook.Item(title: $0.name, url: $0.url) }, at: index, in: window)
    }
}

struct StagedFileCard: View {
    let file: StagedFile
    var onPreview: () -> Void = {}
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
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        CappedWidth(limit: 248) {
            HStack(spacing: 8) {
                // Not a button for a file that has no preview, and not a dimmed one.
                if AttachmentRules.canQuickLook(file.name) {
                    Button(action: onPreview) { summary.contentShape(.rect) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Quick Look \(file.name)")
                } else {
                    summary
                }
                controls
            }
            .padding(8)
        }
        .background(file.isFailed ? Theme.badge.opacity(0.08) : Theme.fill.opacity(0.45), in: shape)
        .overlay { shape.strokeBorder(file.isFailed ? Theme.badge.opacity(0.4) : Theme.border).allowsHitTesting(false) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityText)
    }

    private var summary: some View {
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
                    .fixedSize(horizontal: false, vertical: true)
                    .help(file.errorText ?? Session.formatFileSize(file.size))
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private var preview: some View {
        if let thumb = file.thumbnail {
            Image(decorative: thumb, scale: 1)
                .resizable()
                // A picture fills the square; a page shows whole.
                .aspectRatio(contentMode: file.isImage ? .fill : .fit)
                // White paper on a pale card has no edge of its own.
                .overlay { if !file.isImage { Rectangle().strokeBorder(Theme.border) } }
                .frame(width: 28, height: 28)
                .clipShape(.rect(cornerRadius: file.isImage ? 4 : 2, style: .continuous))
                .accessibilityHidden(true)
        } else {
            Image(nsImage: FileIcon.image(for: file.name))
                .resizable()
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)
        }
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
                        .frame(width: 24, height: 24)
                        .contentShape(.rect)
                }
                .buttonStyle(PressStyle())
                // 24 points to hit, in the room of 20.
                .padding(-2)
                .help("Try again")
                .accessibilityLabel("Try uploading \(file.name) again")
            }
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(.rect)
            }
            .buttonStyle(PressStyle())
            .padding(-2)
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
