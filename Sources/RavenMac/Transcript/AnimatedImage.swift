import AppKit
import ImageIO
import SwiftUI

/// A GIF or animated WebP that fills the space it is given. It plays only while it can be seen.
///
/// The frames are decoded once, small, and handed to Core Animation, which times them in the render server:
/// no work in the app while it plays. `NSImageView` does not play WebP, and `CGAnimateImageDataWithBlock`
/// decodes on the main run loop at full size.
struct AnimatedImage: View {
    let path: String
    let label: String
    let maxPixels: Int
    let load: (String) async throws -> Data

    init(path: String, label: String, maxPixels: Int, load: @escaping (String) async throws -> Data) {
        self.path = path
        self.label = label
        self.maxPixels = maxPixels
        self.load = load
    }

    // A reused row must not keep the last picture's failure or click.
    var body: some View { AnimatedPicture(image: self).id(path) }

    #if DEBUG
    static var reducesMotionForChecks: Bool?
    #endif
}

private struct AnimatedPicture: View {
    let image: AnimatedImage

    @ViewState private var hasFailed = false
    @ViewState private var wasClicked = false
    @ViewState private var attempt = 0
    @Environment(\.accessibilityReduceMotion) private var systemReducesMotion

    private var reducesMotion: Bool {
        #if DEBUG
        if let forced = AnimatedImage.reducesMotionForChecks { return forced }
        #endif
        return systemReducesMotion
    }

    var body: some View {
        let label = image.label.isEmpty ? "GIF" : image.label
        let isClickable = hasFailed || reducesMotion
        Rectangle().fill(.quaternary.opacity(0.5))
            .overlay {
                AnimationLayer(
                    image: image, isStill: reducesMotion && !wasClicked, attempt: attempt, failed: { hasFailed = true })
            }
            .overlay {
                if hasFailed { Text("GIF unavailable").font(.caption).foregroundStyle(.secondary).padding(4) }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityAddTraits(.isImage)
            .accessibilityHidden(isClickable)
            // Only when a click has something to do: otherwise it belongs to whatever is around the picture.
            .overlay {
                if isClickable {
                    Button(action: click) { Color.clear.contentShape(.rect) }
                        .buttonStyle(.plain)
                        .accessibilityLabel(
                            hasFailed ? "\(label), GIF unavailable, load again" : "\(wasClicked ? "Stop" : "Play") \(label)")
                }
            }
    }

    private func click() {
        guard hasFailed else { return wasClicked.toggle() }
        hasFailed = false
        attempt += 1
    }
}

private struct AnimationLayer: NSViewRepresentable {
    let image: AnimatedImage
    let isStill: Bool
    let attempt: Int
    let failed: () -> Void

    func makeNSView(context: Context) -> AnimatedImageView { AnimatedImageView() }

    func updateNSView(_ view: AnimatedImageView, context: Context) {
        view.show(image, isStill: isStill, attempt: attempt, failed: failed)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: AnimatedImageView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    static func dismantleNSView(_ view: AnimatedImageView, coordinator: ()) { view.stop() }
}

/// Holds the frames only while some of it is on screen in a window that can be seen.
final class AnimatedImageView: NSView {
    private static let animation = "frames"

    private var image: AnimatedImage?
    private var isStill = false
    private var attempt = 0
    private var failed: () -> Void = {}
    private var hasFailed = false
    private var clip: AnimationStore.Clip?
    private var task: Task<Void, Never>?

    #if DEBUG
    static var windowIsSeenForChecks: ((NSWindow) -> Bool)?
    var isPlayingForChecks: Bool { layer?.animation(forKey: Self.animation) != nil }
    var hasFramesForChecks: Bool { clip != nil }
    #endif

    init() {
        super.init(frame: .zero)
        // A layer of our own, so AppKit never draws over its contents.
        let layer = CALayer()
        layer.contentsGravity = .resizeAspectFill
        layer.masksToBounds = true
        layer.actions = ["contents": NSNull()]
        self.layer = layer
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ image: AnimatedImage, isStill: Bool, attempt: Int, failed: @escaping () -> Void) {
        self.image = image
        self.isStill = isStill
        self.failed = failed
        if attempt != self.attempt { hasFailed = false }
        self.attempt = attempt
        update()
    }

    func stop() {
        task?.cancel()
        task = nil
        clip = nil
        layer?.removeAnimation(forKey: Self.animation)
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: Being seen

    /// Scrolling moves a clip view's bounds, layout moves a frame above, and covering, minimising and hiding
    /// change the window's occlusion.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self)
        if let window {
            center.addObserver(self, selector: #selector(update), name: NSWindow.didChangeOcclusionStateNotification, object: window)
            var view: NSView? = self
            while let current = view {
                center.addObserver(self, selector: #selector(update), name: NSView.frameDidChangeNotification, object: current)
                if current is NSClipView {
                    current.postsBoundsChangedNotifications = true
                    center.addObserver(self, selector: #selector(update), name: NSView.boundsDidChangeNotification, object: current)
                }
                view = current.superview
            }
        }
        update()
    }

    override func viewDidHide() { super.viewDidHide(); update() }
    override func viewDidUnhide() { super.viewDidUnhide(); update() }

    private var isSeen: Bool {
        guard let window, !isHiddenOrHasHiddenAncestor, !visibleRect.intersection(bounds).isEmpty else { return false }
        #if DEBUG
        if let seen = Self.windowIsSeenForChecks { return seen(window) }
        #endif
        return window.occlusionState.contains(.visible)
    }

    @objc private func update() {
        guard isSeen else {
            // The layer keeps the first frame, so coming back shows no placeholder.
            layer?.removeAnimation(forKey: Self.animation)
            clip = nil
            return
        }
        if clip != nil { return play() }
        guard let image, !hasFailed, task == nil else { return }
        if let cached = AnimationStore.cached(image.path, maxPixels: image.maxPixels) { return take(cached) }
        task = Task { [weak self] in
            let clip = await AnimationStore.clip(image.path, maxPixels: image.maxPixels, load: image.load)
            guard let self, !Task.isCancelled else { return }
            task = nil
            if let clip {
                take(clip)
            } else {
                hasFailed = true
                failed()
            }
        }
    }

    private func take(_ clip: AnimationStore.Clip) {
        layer?.contents = clip.frames[0]
        guard isSeen else { return }
        self.clip = clip
        play()
    }

    private func play() {
        guard let layer, let clip else { return }
        guard !isStill, clip.frames.count > 1 else { return layer.removeAnimation(forKey: Self.animation) }
        guard layer.animation(forKey: Self.animation) == nil else { return }
        let animation = CAKeyframeAnimation(keyPath: "contents")
        animation.values = clip.frames
        animation.keyTimes = clip.keyTimes
        animation.calculationMode = .discrete
        animation.duration = clip.duration
        animation.repeatCount = .infinity
        layer.add(animation, forKey: Self.animation)
    }
}

/// Decoded animations, shared by the views of one path. Decoding never runs on the main thread.
enum AnimationStore {
    nonisolated final class Clip: Sendable {
        let frames: [CGImage]
        /// For a discrete animation: where each frame starts, as a part of the whole, and then 1.
        let keyTimes: [NSNumber]
        let duration: Double

        init(frames: [CGImage], starts: [Double], duration: Double) {
            self.frames = frames
            keyTimes = starts.enumerated().map { NSNumber(value: $0.offset == 0 ? 0 : $0.element / duration) } + [1]
            self.duration = duration
        }
    }

    /// What one animation may take, decoded. A longer or larger one is drawn smaller.
    nonisolated static let clipBytes = 48 << 20

    private static let cache: NSCache<NSString, Clip> = {
        let cache = NSCache<NSString, Clip>()
        cache.totalCostLimit = 2 * clipBytes
        return cache
    }()
    private static var running: [String: Task<Clip?, Never>] = [:]
    /// Of messages that do not say how large their GIF is.
    private static var sizes: [String: CGSize] = [:]

    static func clear() {
        cache.removeAllObjects()
        sizes = [:]
        running.values.forEach { $0.cancel() }
        running = [:]
    }

    static func size(of path: String) -> CGSize? { sizes[path] }

    /// Reads only the header.
    static func noteSize(of data: Data, for path: String) -> CGSize? {
        sizes[path] = CGImageSourceCreateWithData(data as CFData, nil).flatMap(pixelSize)
        return sizes[path]
    }

    static func cached(_ path: String, maxPixels: Int) -> Clip? { cache.object(forKey: "\(maxPixels) \(path)" as NSString) }

    static func clip(_ path: String, maxPixels: Int, load: @escaping (String) async throws -> Data) async -> Clip? {
        if let clip = cached(path, maxPixels: maxPixels) { return clip }
        let key = "\(maxPixels) \(path)"
        if let task = running[key] { return await task.value }
        let task = Task { () -> Clip? in
            guard let data = try? await load(path), let clip = await decode(data, maxPixels: maxPixels),
                  !Task.isCancelled else { return nil }
            let cost = clip.frames.reduce(0) { $0 + $1.bytesPerRow * $1.height }
            cache.setObject(clip, forKey: key as NSString, cost: cost)
            return clip
        }
        running[key] = task
        defer { running[key] = nil }
        return await task.value
    }

    private nonisolated static func pixelSize(_ source: CGImageSource) -> CGSize? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0
        else { return nil }
        return CGSize(width: width, height: height)
    }

    /// The file is untrusted: its size, its frames and what is kept of them are all bounded.
    @concurrent nonisolated static func decode(_ data: Data, maxPixels: Int) async -> Clip? {
        guard data.count <= 20 << 20,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let size = pixelSize(source), size.width * size.height <= 16_000_000
        else { return nil }
        // ImageIO builds each frame on the ones before it, so the work grows with the source, not with what is kept.
        let count = min(CGImageSourceGetCount(source), 1500, max(1, Int(300_000_000 / (size.width * size.height))))
        // At most 150 are kept. A dropped one leaves its time to the one before, so the speed stays.
        let step = max(1, (count + 149) / 150)
        let longest = max(size.width, size.height)
        var scale = min(1, Double(maxPixels) / longest)
        let bytes = Double((count + step - 1) / step) * size.width * size.height * 4 * scale * scale
        scale *= min(1, (Double(clipBytes) / bytes).squareRoot())
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, Int(longest * scale)),
        ] as CFDictionary
        var frames: [CGImage] = [], starts: [Double] = [], duration = 0.0
        for index in 0..<count {
            if Task.isCancelled { return nil }
            if index % step == 0, let frame = CGImageSourceCreateThumbnailAtIndex(source, index, options) {
                frames.append(frame)
                starts.append(duration)
            }
            duration += delay(source, index)
        }
        return frames.isEmpty ? nil : Clip(frames: frames, starts: starts, duration: duration)
    }

    /// As browsers do: a frame that asks for less than 11 ms is shown for 100.
    private nonisolated static func delay(_ source: CGImageSource, _ index: Int) -> Double {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        let webp = properties?[kCGImagePropertyWebPDictionary] as? [CFString: Any]
        let delay = gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double
            ?? webp?[kCGImagePropertyWebPUnclampedDelayTime] as? Double ?? 0
        return delay < 0.011 ? 0.1 : delay
    }
}
