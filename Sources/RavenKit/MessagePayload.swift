import Foundation

/// A voice note's `json`. The audio is the message's file.
public struct VoiceNote: Sendable, Hashable {
    /// Seconds, above 0.
    public var duration: Double
    /// Up to 64 bar heights, 0 to 100.
    public var waveform: [Double]

    public init(duration: Double, waveform: [Double] = []) {
        self.duration = duration
        self.waveform = waveform
    }
}

/// A shared location's `json`. Finite and in range.
public struct SharedLocation: Sendable, Hashable {
    public var latitude: Double
    public var longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }

    public var appleMapsURL: URL? { URL(string: "https://maps.apple.com/?ll=\(pair)&q=Location") }
    public var googleMapsURL: URL? { URL(string: "https://www.google.com/maps/search/?api=1&query=\(pair)") }
    /// "12.97561, 77.60659"
    public var coordinates: String { String(format: "%.5f, %.5f", latitude, longitude) }

    // Not "\(latitude)", which writes a small number as 1e-05.
    private var pair: String { String(format: "%.6f,%.6f", latitude, longitude) }
}

/// A shared contact's `json`: a name and at least one number or address, all on one line each.
public struct SharedContact: Sendable, Hashable {
    public struct Field: Sendable, Hashable {
        public var value: String
        public var label: String?

        public init(value: String, label: String? = nil) {
            self.value = value
            self.label = label
        }
    }

    public var name: String
    public var phones: [Field]
    public var emails: [Field]

    public init(name: String, phones: [Field] = [], emails: [Field] = []) {
        self.name = name
        self.phones = phones
        self.emails = emails
    }

    /// Only what dials: digits and + * # , ; so a number cannot carry anything else into the link.
    public static func telURL(_ number: String) -> URL? {
        let dialed = number.filter { "0123456789+*#,;".contains($0) }
        guard dialed.contains(where: \.isNumber) else { return nil }
        // A bare # would start a fragment.
        return URL(string: "tel:" + dialed.replacingOccurrences(of: "#", with: "%23"))
    }

    /// Everything that could add a header or a second address is percent-encoded.
    public static func mailURL(_ address: String) -> URL? {
        let plain = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~@+")
        guard !address.isEmpty, let encoded = address.addingPercentEncoding(withAllowedCharacters: plain) else { return nil }
        return URL(string: "mailto:" + encoded)
    }
}

/// The waveform the web app makes: the loudness (RMS) of equal stretches, each blended with its neighbours, and
/// scaled so that the loudest is 100. Fed a piece at a time, so a long recording is never in memory as a whole.
public struct WaveformMeter {
    public static let barCount = 48

    private let frames: Int
    private var energy: [Double]
    private var counts: [Int]
    private var index = 0
    private var bar = 0

    /// `frames` is how many samples are to come.
    public init(frames: Int, bars: Int = barCount) {
        self.frames = max(0, frames)
        energy = Array(repeating: 0, count: bars)
        counts = Array(repeating: 0, count: bars)
    }

    private func start(_ bar: Int) -> Int { bar * frames / energy.count }
    /// With fewer samples than bars, neighbours share one.
    private func end(_ bar: Int) -> Int { max(start(bar) + 1, (bar + 1) * frames / energy.count) }

    public mutating func add(_ samples: UnsafeBufferPointer<Float>) {
        for sample in samples {
            while bar < energy.count, end(bar) <= index { bar += 1 }
            var next = bar
            while next < energy.count, start(next) <= index {
                energy[next] += Double(sample) * Double(sample)
                counts[next] += 1
                next += 1
            }
            index += 1
        }
    }

    public var bars: [Int] {
        let levels = zip(energy, counts).map { $1 == 0 ? 0 : ($0 / Double($1)).squareRoot() }
        let blended = levels.indices.map { i in
            ((i > 0 ? levels[i - 1] : levels[i]) + 2 * levels[i] + (i + 1 < levels.count ? levels[i + 1] : levels[i])) / 4
        }
        let loudest = blended.max() ?? 0
        return blended.map { loudest == 0 ? 0 : Int(($0 / loudest * 100).rounded()) }
    }
}

/// What `json` says for the three kinds that keep their content there. Nil when it is not usable.
public enum MessagePayload: Sendable, Hashable {
    case voice(VoiceNote)
    case location(SharedLocation)
    case contact(SharedContact)

    // The server caps these too. These only keep a hostile payload from making the app slow.
    static let maxBars = 64, maxFields = 100, maxText = 200

    /// `json` is an object, or text with one in it.
    public init?(kind: Message.Kind, json: Any?) {
        guard kind == .voice || kind == .location || kind == .contact, let fields = WireObject(json)?.fields else { return nil }
        switch kind {
        case .voice:
            // A day is far more than any recording, and keeps the time printable.
            guard let duration = Self.number(fields["duration"]), duration > 0, duration <= 86_400 else { return nil }
            let bars = (fields["waveform"] as? [Any] ?? []).lazy.compactMap(Self.number).prefix(Self.maxBars)
            self = .voice(VoiceNote(duration: duration, waveform: bars.map { min(100, max(0, $0)) }))
        case .location:
            guard let latitude = Self.number(fields["latitude"]), let longitude = Self.number(fields["longitude"]),
                  abs(latitude) <= 90, abs(longitude) <= 180
            else { return nil }
            self = .location(SharedLocation(latitude: latitude, longitude: longitude))
        default:
            let phones = Self.entries(fields["phones"]), emails = Self.entries(fields["emails"])
            guard let name = Self.line(fields["name"]), !phones.isEmpty || !emails.isEmpty else { return nil }
            self = .contact(SharedContact(name: name, phones: phones, emails: emails))
        }
    }

    /// A real, finite number: no text, no true or false.
    private static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite
        else { return nil }
        return number.doubleValue
    }

    /// One short line: no control characters, and none that turn the direction of the text around.
    /// Joiners stay, which Hindi and emoji need.
    private static func line(_ value: Any?) -> String? {
        guard let text = value as? String else { return nil }
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars.prefix(maxText) {
            switch scalar.value {
            case 0x202A...0x202E, 0x2066...0x2069: continue
            case 0x2028, 0x2029: scalars.append(" ")
            default: scalars.append(scalar.properties.generalCategory == .control ? " " : scalar)
            }
        }
        let line = String(scalars).trimmingCharacters(in: .whitespaces)
        return line.isEmpty ? nil : line
    }

    private static func entries(_ value: Any?) -> [SharedContact.Field] {
        let list = (value as? [Any] ?? []).lazy.compactMap { item -> SharedContact.Field? in
            guard let row = item as? [String: Any], let value = line(row["value"]) else { return nil }
            return SharedContact.Field(value: value, label: line(row["label"]))
        }
        return Array(list.prefix(maxFields))
    }
}

extension Message {
    public var voice: VoiceNote? { if case .voice(let note) = payload { note } else { nil } }
    public var location: SharedLocation? { if case .location(let place) = payload { place } else { nil } }
    public var contact: SharedContact? { if case .contact(let card) = payload { card } else { nil } }
}
