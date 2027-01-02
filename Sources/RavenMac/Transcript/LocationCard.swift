import RavenKit
import SwiftUI

/// A shared location: the server's picture of the map, if there is one, with a pin. No map of our own, and no
/// request to anybody but the site.
struct LocationCard: View {
    static let size = CGSize(width: 240, height: 160)

    let message: Message
    let location: SharedLocation
    let source: CardSource

    @ViewState private var loaded: CGImage?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let path = message.sitePath
        let image = path.flatMap { ImageStore.cached($0, maxPixels: Self.pixels) } ?? loaded
        Button { Self.open(location.appleMapsURL) } label: {
            ZStack {
                Rectangle().fill(Theme.fill)
                if let image {
                    Image(decorative: image, scale: 1).resizable().interpolation(.high).scaledToFill()
                        .frame(width: Self.size.width, height: Self.size.height)
                }
                Image(systemName: "mappin").font(.system(size: 30, weight: .semibold)).foregroundStyle(Theme.badge)
                    .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                    // The tip of the pin is the place.
                    .offset(y: -14)
            }
            .frame(width: Self.size.width, height: Self.size.height)
            .overlay(alignment: .bottomTrailing) {
                if image != nil {
                    Text("© OpenStreetMap").font(.system(size: 9)).foregroundStyle(.black.opacity(0.75))
                        .padding(.horizontal, 4).padding(.vertical, 1)
                        .background(.white.opacity(0.8), in: .rect(topLeadingRadius: 4))
                }
            }
            .clipShape(shape)
            .overlay { shape.strokeBorder(Theme.border) }
            .contentShape(shape)
        }
        .buttonStyle(PressStyle())
        .help("Open in Apple Maps")
        .accessibilityLabel("Location \(location.coordinates), open in Apple Maps")
        .cardCommands(location.commands)
        .hasOwnClick()
        .task(id: path) {
            guard image == nil, let path, let load = source.load else { return }
            loaded = await ImageStore.image(path, maxPixels: Self.pixels, load: load)
        }
    }

    private static let pixels = Int(size.width) * 2

    static func open(_ url: URL?) {
        if let url { _ = AttachmentScreen.open(url) }
    }
}

extension SharedLocation {
    var commands: [CardCommand] {
        [
            CardCommand(title: "Open in Apple Maps", symbol: "map") { LocationCard.open(appleMapsURL) },
            CardCommand(title: "Open in Google Maps", symbol: "globe") { LocationCard.open(googleMapsURL) },
            CardCommand(title: "Copy Coordinates", symbol: "doc.on.doc") { CardCommand.copy(coordinates) },
        ]
    }
}
