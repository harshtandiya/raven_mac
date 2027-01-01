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
        .clipShape(.circle)
        .overlay(alignment: .bottomTrailing) {
            if isOnline {
                Circle().fill(Theme.online).padding(2).background(ring, in: .circle)
                    .frame(width: 10, height: 10).offset(x: 2, y: 2)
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
    private static var images: [String: CGImage] = [:]

    static func clear() { images = [:] }

    static func cached(_ path: String) -> CGImage? { images[path] }

    static func image(at path: String, load: (String) async throws -> Data) async -> CGImage? {
        if let image = images[path] { return image }
        guard let data = try? await load(path), let image = await thumbnail(data), !Task.isCancelled else { return nil }
        images[path] = image
        return image
    }

    @concurrent private nonisolated static func thumbnail(_ data: Data) async -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 96,
        ] as CFDictionary)
    }
}
