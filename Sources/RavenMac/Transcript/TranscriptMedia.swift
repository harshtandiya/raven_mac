import AppKit
import ImageIO
import RavenKit
import SwiftUI

/// Everything the transcript keeps between rows and channels. Call `clear()` on log out.
enum TranscriptCache {
    static func clear() {
        MessageContent.cache.removeAllObjects()
        ServerDate.clear()
        ImageStore.clear()
    }
}

/// Decoded, downsampled images. Decoding never runs on the main thread.
enum ImageStore {
    final class Entry {
        let image: CGImage
        init(_ image: CGImage) { self.image = image }
    }

    struct Decoded: Sendable {
        var image: CGImage
        /// In points, as if the file were at 1x. This is what the web app shows.
        var size: CGSize
    }

    private static let cache: NSCache<NSString, Entry> = {
        let cache = NSCache<NSString, Entry>()
        cache.totalCostLimit = 128 << 20
        return cache
    }()
    /// Outlives the pictures, so a row that comes back has its height at once.
    private static var sizes: [String: CGSize] = [:]
    private static var running: [String: Task<CGImage?, Never>] = [:]

    static func clear() {
        cache.removeAllObjects()
        sizes = [:]
        running.values.forEach { $0.cancel() }
        running = [:]
    }

    static func size(of path: String) -> CGSize? { sizes[path] }

    static func cached(_ path: String, maxPixels: Int) -> CGImage? {
        cache.object(forKey: "\(maxPixels) \(path)" as NSString)?.image
    }

    /// Rows that ask for the same image share one download.
    static func image(_ path: String, maxPixels: Int, load: @escaping (String) async throws -> Data) async -> CGImage? {
        if let image = cached(path, maxPixels: maxPixels) { return image }
        let key = "\(maxPixels) \(path)"
        if let task = running[key] { return await task.value }
        let task = Task { () -> CGImage? in
            guard let data = try? await load(path), let decoded = await decode(data, maxPixels: maxPixels),
                  !Task.isCancelled else { return nil }
            sizes[path] = decoded.size
            let image = decoded.image
            cache.setObject(Entry(image), forKey: key as NSString, cost: image.bytesPerRow * image.height)
            return image
        }
        running[key] = task
        defer { running[key] = nil }
        return await task.value
    }

    static func seed(_ image: CGImage, size: CGSize, forPath path: String, maxPixels: Int) {
        sizes[path] = size
        cache.setObject(Entry(image), forKey: "\(maxPixels) \(path)" as NSString, cost: image.bytesPerRow * image.height)
    }

    static func thumbnail(at url: URL, maxPixels: Int) async -> Decoded? {
        await decodeURL(url, maxPixels: maxPixels)
    }

    @concurrent private nonisolated static func decodeURL(_ url: URL, maxPixels: Int) async -> Decoded? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return decode(source: source, maxPixels: maxPixels)
    }

    @concurrent private nonisolated static func decode(_ data: Data, maxPixels: Int) async -> Decoded? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return decode(source: source, maxPixels: maxPixels)
    }

    private nonisolated static func decode(source: CGImageSource, maxPixels: Int) -> Decoded? {
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixels,
              ] as CFDictionary)
        else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        var width = properties?[kCGImagePropertyPixelWidth] as? CGFloat ?? CGFloat(image.width)
        var height = properties?[kCGImagePropertyPixelHeight] as? CGFloat ?? CGFloat(image.height)
        // Orientations 5 to 8 are turned a quarter.
        if let orientation = properties?[kCGImagePropertyOrientation] as? Int, orientation >= 5 { swap(&width, &height) }
        return Decoded(image: image, size: CGSize(width: width, height: height))
    }
}

/// Comes in once, when it is new. With Reduce Motion it only fades.
struct Entrance: ViewModifier {
    let isNew: Bool
    var scale: CGFloat = 1
    let duration: Double

    @ViewState private var isIn = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func start(isNew: Bool, scale: CGFloat, reduceMotion: Bool) -> (opacity: Double, scale: CGFloat) {
        isNew ? (0, reduceMotion ? 1 : scale) : (1, 1)
    }

    func body(content: Content) -> some View {
        let start = Self.start(isNew: isNew, scale: scale, reduceMotion: reduceMotion)
        content
            .scaleEffect(isIn ? 1 : start.scale)
            .opacity(isIn ? 1 : start.opacity)
            .onAppear { withAnimation(isNew ? .swift(duration) : nil) { isIn = true } }
    }
}

/// An image in a box whose size is known before it loads, when the message says so.
struct RemoteImage: View {
    let path: String
    /// What the larger view and Save use, when `path` is only a thumbnail.
    var fullPath: String?
    let label: String
    let declaredSize: CGSize?
    let model: TranscriptModel

    static let limit = CGSize(width: 360, height: 280)
    private static let unknown = CGSize(width: 240, height: 160)

    @ViewState private var loaded: CGImage?
    @ViewState private var hasFailed = false
    @ViewState private var attempt = 0

    var body: some View {
        let box = Self.box(for: declaredSize ?? ImageStore.size(of: path))
        let isLocal = path.hasPrefix(Session.localThumbnailPrefix)
        let image = loaded ?? ImageStore.cached(path, maxPixels: Self.pixels)
        Button {
            if isLocal { return }
            if image == nil { attempt += 1 } else { model.preview = .init(path: fullPath ?? path, name: label) }
        } label: {
            ZStack {
                Rectangle().fill(.quaternary.opacity(0.5))
                if let image {
                    // `loaded` is set only when the picture was not in the cache.
                    Image(decorative: image, scale: 1).resizable().interpolation(.high).scaledToFit()
                        .modifier(Entrance(isNew: loaded != nil, duration: 0.2))
                } else if hasFailed {
                    Label("Image not loaded. Click to try again.", systemImage: "arrow.clockwise")
                        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(8)
                }
            }
            .aspectRatio(box.width / box.height, contentMode: .fit)
            .frame(maxWidth: box.width, maxHeight: box.height)
            .clipShape(.rect(cornerRadius: 12, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.border) }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(hasFailed ? "Load image \(label) again" : "Open image \(label)")
        .task(id: attempt) {
            guard image == nil, !isLocal, let load = model.actions?.loadData else { return }
            hasFailed = false
            loaded = await ImageStore.image(path, maxPixels: Self.pixels, load: load)
            hasFailed = loaded == nil && !Task.isCancelled
        }
    }

    private static let pixels = Int(limit.width) * 2

    /// Fits the limit and never scales up.
    static func box(for size: CGSize?) -> CGSize {
        guard let size, size.width.isFinite, size.height.isFinite, size.width >= 1, size.height >= 1 else { return unknown }
        let scale = min(1, limit.width / size.width, limit.height / size.height)
        // A one pixel line still has to be something to click.
        return CGSize(width: max(24, (size.width * scale).rounded()), height: max(24, (size.height * scale).rounded()))
    }
}

/// The larger view of an image.
struct ImagePreview: View {
    let item: TranscriptModel.Preview
    let loadData: (String) async throws -> Data

    @Environment(\.dismiss) private var dismiss
    @ViewState private var image: CGImage?
    @ViewState private var hasFailed = false
    @ViewState private var wasCached = false

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if let image {
                    Image(decorative: image, scale: 2).resizable().scaledToFit()
                        .modifier(Entrance(isNew: !wasCached, duration: 0.2))
                        .accessibilityElement().accessibilityLabel(item.name)
                } else if hasFailed {
                    ContentUnavailableView("Can't Load Image", systemImage: "photo.badge.exclamationmark")
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack {
                Text(item.name).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                Spacer()
                SaveButton(path: item.path, name: item.name, loadData: loadData).labelStyle(.titleOnly)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(12)
        }
        .frame(minWidth: 480, idealWidth: 860, minHeight: 360, idealHeight: 640)
        .task {
            wasCached = ImageStore.cached(item.path, maxPixels: 2400) != nil
            image = await ImageStore.image(item.path, maxPixels: 2400, load: loadData)
            hasFailed = image == nil
        }
    }
}

/// Downloads a file to a place the user picks. The sandbox allows nothing else.
struct SaveButton: View {
    let path: String
    let name: String
    let loadData: (String) async throws -> Data
    /// Room around a bare icon that is still part of the button.
    var hitPadding: CGFloat = 0

    @ViewState private var isSaving = false
    @ViewState private var problem: String?

    var body: some View {
        HStack(spacing: 6) {
            if let problem {
                Text(problem).font(.caption).foregroundStyle(.red).lineLimit(1).help(problem)
            }
            if isSaving { ProgressView().controlSize(.small) }
            Button(action: save) {
                Label("Save…", systemImage: "arrow.down.to.line").padding(hitPadding).contentShape(.rect)
            }
                .disabled(isSaving).help("Save…").accessibilityLabel("Save \(name)")
        }
    }

    private func save() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.isExtensionHidden = false
        problem = nil
        Task {
            let window = NSApp.keyWindow
            let answer = if let window { await panel.beginSheetModal(for: window) } else { await panel.begin() }
            guard answer == .OK, let url = panel.url else { return }
            isSaving = true
            defer { isSaving = false }
            do {
                try await Self.write(try await loadData(path), to: url)
            } catch {
                problem = "Not saved. \(error.localizedDescription)"
            }
        }
    }

    @concurrent private nonisolated static func write(_ data: Data, to url: URL) async throws {
        try data.write(to: url, options: .atomic)
    }
}

extension Message {
    /// File names are untrusted: no path separators, no leading dot, no control or direction characters.
    var safeFileName: String {
        if let filePath, filePath.hasPrefix(Session.localThumbnailPrefix), !plainText.isEmpty {
            return Self.safeFileName(plainText)
        }
        let last = filePath?.split(separator: "?").first?.split(separator: "/").last.map(String.init) ?? "file"
        return Self.safeFileName(last.removingPercentEncoding ?? last)
    }

    static func safeFileName(_ name: String) -> String {
        let cleaned = String(name.unicodeScalars.filter {
            !"/:\\".unicodeScalars.contains($0) && $0.properties.generalCategory != .control
                && !(0x202A...0x202E).contains($0.value) && !(0x2066...0x2069).contains($0.value)
        }.map(Character.init)).drop { $0 == "." || $0 == " " }
        return cleaned.isEmpty ? "file" : String(cleaned.suffix(200))
    }

    var imageSize: CGSize? {
        guard let imageWidth, let imageHeight, imageWidth >= 1, imageHeight >= 1 else { return nil }
        return CGSize(width: imageWidth, height: imageHeight)
    }
}
