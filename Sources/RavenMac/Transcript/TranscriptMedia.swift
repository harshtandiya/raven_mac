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
        AnimationStore.clear()
        AppleMap.clear()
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
    let label: String
    let declaredSize: CGSize?
    let model: TranscriptModel
    /// Opens, drags and saves the file itself; `path` may be only its thumbnail. nil while it is being sent.
    var target: AttachmentTarget?
    var fileSize: Int?
    /// An uploaded GIF itself, which plays over its still thumbnail.
    var gifPath: String?

    static let limit = CGSize(width: 360, height: 280)
    private static let unknown = CGSize(width: 240, height: 160)

    @ViewState private var loaded: CGImage?
    @ViewState private var hasFailed = false
    @ViewState private var attempt = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let box = Self.box(for: declaredSize ?? ImageStore.size(of: path))
        let isLocal = path.hasPrefix(Session.localThumbnailPrefix)
        let image = loaded ?? ImageStore.cached(path, maxPixels: Self.pixels)
        // An SVG has no picture here: Quick Look draws it.
        let click = { (window: NSWindow?) in
            if isLocal { return }
            if image == nil, !label.lowercased().hasSuffix(".svg") { attempt += 1 } else { target?.activate(in: window) }
        }
        Button {
            click(NSApp.keyWindow)
        } label: {
            ZStack {
                Rectangle().fill(.quaternary.opacity(0.5))
                if let image {
                    // `loaded` is set only when the picture was not in the cache.
                    Image(decorative: image, scale: 1).resizable().interpolation(.high).scaledToFit()
                        .modifier(Entrance(isNew: loaded != nil, duration: 0.2))
                    // With Reduce Motion the thumbnail stays, and Quick Look plays it.
                    if let gifPath, !reduceMotion {
                        AnimatedImage(path: gifPath, label: label, maxPixels: Self.pixels, load: model.load)
                            .allowsHitTesting(false)
                    }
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
        .accessibilityLabel(
            hasFailed ? "Load image \(label) again"
                : "Open image \(label), \(FileCard.subtitle(type: (label as NSString).pathExtension, fileSize: fileSize))")
        .attachmentActions(target)
        .overlay { if let target { AttachmentSource(target: target, click: click) } }
        .overlay { if let target { AttachmentPictureStatus(target: target) } }
        // The overlays are as large as the box above, not as the row.
        .frame(maxWidth: box.width, maxHeight: box.height)
        .task(id: attempt) {
            guard image == nil, !isLocal, let load = model.actions?.loadData else { return }
            hasFailed = false
            loaded = await ImageStore.image(path, maxPixels: Self.pixels, load: load)
            hasFailed = loaded == nil && !Task.isCancelled
        }
    }

    static let pixels = Int(limit.width) * 2

    /// Fits the limit and never scales up.
    static func box(for size: CGSize?) -> CGSize {
        guard let size, size.width.isFinite, size.height.isFinite, size.width >= 1, size.height >= 1 else { return unknown }
        let scale = min(1, limit.width / size.width, limit.height / size.height)
        // A one pixel line still has to be something to click.
        return CGSize(width: max(24, (size.width * scale).rounded()), height: max(24, (size.height * scale).rounded()))
    }
}

extension Message {
    /// File names are untrusted.
    var safeFileName: String {
        if let filePath, filePath.hasPrefix(Session.localThumbnailPrefix), !plainText.isEmpty {
            return AttachmentRules.safeName(plainText)
        }
        let last = filePath?.split(separator: "?").first?.split(separator: "/").last.map(String.init) ?? "file"
        return AttachmentRules.safeName(last.removingPercentEncoding ?? last)
    }

    /// An uploaded GIF small enough to play in the row. Only with a known size, so the picture is not cut.
    var playableGIFPath: String? {
        guard let filePath, filePath.hasPrefix("/"), !filePath.hasPrefix(Session.localThumbnailPrefix),
              MessageContent.isGIFFile(filePath), imageSize != nil, (fileSize ?? 0) <= 20 << 20
        else { return nil }
        return filePath
    }

    var imageSize: CGSize? {
        guard let imageWidth, let imageHeight, imageWidth >= 1, imageHeight >= 1 else { return nil }
        return CGSize(width: imageWidth, height: imageHeight)
    }
}
