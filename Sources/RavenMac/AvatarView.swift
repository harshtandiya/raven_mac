import ImageIO
import RavenKit
import SwiftUI

/// A person's picture, or the initials until it is there.
struct AvatarView: View {
    let user: User?
    let name: String
    let size: CGFloat
    let load: (String) async throws -> Data

    @ViewState private var image: CGImage?

    var body: some View {
        ZStack {
            // The cache first: a row that is built again while scrolling must not flash its initials.
            if let image = path.flatMap(AvatarCache.cached) ?? image {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
            } else {
                Rectangle().fill(color.gradient)
                Text(initials)
                    .font(.system(size: size * 0.42, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: size * 0.28, style: .continuous))
        .accessibilityHidden(true)
        .task(id: path) {
            guard path.flatMap(AvatarCache.cached) == nil else { return }
            image = nil
            guard let path, !path.isEmpty else { return }
            image = await AvatarCache.image(at: path, load: load)
        }
    }

    private var path: String? { user?.imagePath }

    private var initials: String {
        let letters = name.split(separator: " ").compactMap(\.first)
        // Letters of other scripts can be wide, so one has to do.
        return String(letters.prefix(letters.first?.isASCII == true ? 2 : 1)).uppercased()
    }

    /// The same colour for the same name in every run, which `hashValue` does not promise.
    private var color: Color {
        let palette: [Color] = [.blue, .purple, .pink, .orange, .teal, .indigo, .green, .brown]
        return palette[name.unicodeScalars.reduce(0) { ($0 + Int($1.value)) % 997 } % palette.count]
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
