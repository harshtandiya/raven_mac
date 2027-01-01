import ImageIO
import RavenKit
import SwiftUI

/// A person's picture, or their initial until it is there.
struct AvatarView: View {
    let user: User?
    let name: String
    let size: CGFloat
    var isOnline = false
    /// The color behind the avatar, around the presence dot.
    var ring = Theme.card
    /// Only my own, at the bottom of the rail, which has the corners of the workspace tiles above it.
    var isSquare = false
    let load: (String) async throws -> Data

    @ViewState private var image: CGImage?

    var body: some View {
        ZStack {
            // The cache first: a row that is built again while scrolling must not flash its initial.
            if let image = path.flatMap(AvatarCache.cached) ?? image {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
            } else {
                let colors = Theme.avatar(for: name)
                Rectangle().fill(colors.fill)
                Text(name.prefix(1).uppercased())
                    .font(.system(size: (size * 0.41).rounded(), weight: .medium))
                    .foregroundStyle(colors.ink)
            }
        }
        .frame(width: size, height: size)
        .clipShape(isSquare ? AnyShape(.rect(cornerRadius: size * 5 / 24, style: .continuous)) : AnyShape(.circle))
        .overlay {
            // The edge of a workspace's tile: a gray initial has almost none of its own on the rail.
            if isSquare { RoundedRectangle(cornerRadius: size * 5 / 24, style: .continuous).strokeBorder(Theme.border) }
        }
        .overlay(alignment: .bottomTrailing) {
            if isOnline {
                Circle().fill(Theme.online).padding(2).background(ring, in: .circle)
                    // A square's corner is further out than a circle's edge.
                    .frame(width: 10, height: 10).offset(x: isSquare ? 3 : 2, y: isSquare ? 3 : 2)
            }
        }
        .accessibilityHidden(true)
        .task(id: path) {
            guard path.flatMap(AvatarCache.cached) == nil else { return }
            image = nil
            guard let path, !path.isEmpty else { return }
            image = await AvatarCache.image(at: path, load: load)
        }
    }

    private var path: String? { user?.imagePath }
}

/// A workspace's logo on a small square, or the first letter of its name.
struct WorkspaceTile: View {
    let workspace: Workspace
    var size: CGFloat = 20
    let load: (String) async throws -> Data

    @ViewState private var image: CGImage?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        ZStack {
            if let image = path.flatMap(AvatarCache.cached) ?? image {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
            } else {
                Rectangle().fill(Theme.fill)
                // A whole character, in any script.
                Text(workspace.name.prefix(1).uppercased())
                    .font(.system(size: (size * 0.52).rounded(), weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Theme.border) }
        .accessibilityHidden(true)
        .task(id: path) {
            guard path.flatMap(AvatarCache.cached) == nil else { return }
            image = nil
            guard let path else { return }
            image = await AvatarCache.image(at: path, load: load)
        }
    }

    private var path: String? { workspace.logoPath.flatMap { $0.isEmpty ? nil : $0 } }
}

/// Faces that overlap, for the replies of a thread or the members of a channel.
struct AvatarStack: View {
    let users: [(user: User?, name: String)]
    let size: CGFloat
    var limit = 3
    var ring = Theme.card
    let load: (String) async throws -> Data

    var body: some View {
        HStack(spacing: -(size / 3).rounded()) {
            ForEach(Array(users.prefix(limit).enumerated()), id: \.offset) { _, person in
                AvatarView(user: person.user, name: person.name, size: size, load: load)
                    .background(ring, in: Circle().inset(by: -2))
            }
        }
    }
}

enum AvatarCache {
    private final class Entry {
        let image: CGImage
        init(_ image: CGImage) { self.image = image }
    }

    private static let cache: NSCache<NSString, Entry> = {
        let cache = NSCache<NSString, Entry>()
        cache.countLimit = 500
        return cache
    }()
    private static var running: [String: Task<CGImage?, Never>] = [:]
    private static var generation = 0

    static func clear() {
        generation += 1
        cache.removeAllObjects()
        running.values.forEach { $0.cancel() }
        running = [:]
    }

    static func cached(_ path: String) -> CGImage? {
        cache.object(forKey: path as NSString)?.image
    }

    /// Rows that ask for the same picture share one download, and a row going away does not cancel it.
    static func image(at path: String, load: @escaping (String) async throws -> Data) async -> CGImage? {
        if let image = cached(path) { return image }
        if let task = running[path] { return await task.value }
        let started = generation
        let task = Task { () -> CGImage? in
            defer { if generation == started { running[path] = nil } }
            guard let data = try? await load(path), !Task.isCancelled, generation == started,
                  let image = await thumbnail(data), !Task.isCancelled, generation == started
            else { return nil }
            cache.setObject(Entry(image), forKey: path as NSString)
            return image
        }
        running[path] = task
        return await task.value
    }

    @concurrent private nonisolated static func thumbnail(_ data: Data) async -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 96,
        ] as CFDictionary)
    }
}
