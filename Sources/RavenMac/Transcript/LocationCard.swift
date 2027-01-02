import MapKit
import RavenKit
import SwiftUI

/// A shared location: Apple's map with a pin, so a card that is shown gives Apple the coordinates. If Apple gives no
/// map, the server's picture, if there is one.
struct LocationCard: View {
    static let size = CGSize(width: 240, height: 160)

    let message: Message
    let location: SharedLocation
    let source: CardSource

    @Environment(\.colorScheme) private var colorScheme
    @ViewState private var map: (key: String, image: NSImage)?
    /// The map that Apple did not give.
    @ViewState private var failed: String?
    @ViewState private var loaded: CGImage?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let path = message.sitePath
        let dark = colorScheme == .dark
        let key = AppleMap.key(location, dark: dark)
        let apple = AppleMap.cached(key) ?? (map?.key == key ? map?.image : nil)
        // The server's picture only when Apple failed, so that one does not flash before the other.
        let image = apple == nil && failed == key ? path.flatMap { ImageStore.cached($0, maxPixels: Self.pixels) } ?? loaded : nil
        Button { Self.open(location.appleMapsURL) } label: {
            ZStack {
                Rectangle().fill(Theme.fill)
                if let apple {
                    Image(nsImage: apple).resizable().interpolation(.high)
                }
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
        .task(id: "\(key) \(path ?? "")") {
            guard AppleMap.cached(key) == nil else { return }
            if let image = await AppleMap.image(of: location, dark: dark) { return map = (key, image) }
            guard !Task.isCancelled else { return }
            failed = key
            guard let path, let load = source.load else { return }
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

/// Apple's maps of shared places, drawn once for light and once for dark. Only successes are kept.
enum AppleMap {
    private final class Job {
        let task: Task<NSImage?, Never>
        var waiters = 0
        init(_ task: Task<NSImage?, Never>) { self.task = task }
    }

    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        // About 600 KB each.
        cache.countLimit = 48
        return cache
    }()
    private static var running: [String: Job] = [:]

    #if DEBUG
    /// In place of Apple. A test run has one that gives nothing.
    static var answerForChecks: ((SharedLocation, _ dark: Bool) async -> NSImage?)?
    #endif

    static func key(_ place: SharedLocation, dark: Bool) -> String { "\(place.coordinates) \(dark)" }

    static func cached(_ key: String) -> NSImage? { cache.object(forKey: key as NSString) }

    static func clear() {
        cache.removeAllObjects()
        running.values.forEach { $0.task.cancel() }
        running = [:]
    }

    /// Rows with the same place share one request. It is cancelled when the last of them is gone.
    static func image(of place: SharedLocation, dark: Bool) async -> NSImage? {
        // The numbers come from other people, and MapKit raises an exception on a bad region. Past 85 degrees there
        // are no map tiles, and a region can reach over the pole. NaN is in no range.
        guard (-85...85).contains(place.latitude), (-180...180).contains(place.longitude) else { return nil }
        let key = key(place, dark: dark)
        if let image = cached(key) { return image }
        let job = running[key] ?? Job(Task {
            let image = await ask(place, dark: dark)
            if let image, !Task.isCancelled { cache.setObject(image, forKey: key as NSString) }
            return image
        })
        running[key] = job
        job.waiters += 1
        let image = await withTaskCancellationHandler { await job.task.value } onCancel: {
            Task { @MainActor in
                job.waiters -= 1
                guard job.waiters == 0 else { return }
                job.task.cancel()
                if running[key] === job { running[key] = nil }
            }
        }
        if running[key] === job { running[key] = nil }
        return image
    }

    private static func ask(_ place: SharedLocation, dark: Bool) async -> NSImage? {
        #if DEBUG
        if let answerForChecks { return await answerForChecks(place, dark) }
        #endif
        let options = MKMapSnapshotter.Options()
        options.region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: place.latitude, longitude: place.longitude),
            latitudinalMeters: 900, longitudinalMeters: 1350)
        options.size = LocationCard.size
        options.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let snapshotter = MKMapSnapshotter(options: options)
        // Not `try await start()`: after `cancel()` MapKit never answers, and that would wait for ever.
        let (answers, answer) = AsyncStream.makeStream(of: NSImage?.self)
        snapshotter.start { snapshot, _ in
            answer.yield(snapshot?.image)
            answer.finish()
        }
        defer { snapshotter.cancel() }
        for await image in answers { return image }
        return nil
    }
}
