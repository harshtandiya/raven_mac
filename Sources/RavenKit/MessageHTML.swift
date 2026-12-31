import Foundation

/// Raven message HTML turned into plain values the UI can draw. Pure, never loads anything.
public enum MessageHTML {
    public static func parse(_ html: String) -> [Block] { fatalError("stub") }
    /// Plain composer text to message HTML: escapes it, keeps line breaks, links bare URLs.
    public static func escape(_ text: String) -> String { fatalError("stub") }

    public enum Block: Sendable, Hashable {
        case paragraph([Inline])
        case heading(level: Int, [Inline])
        case code(language: String?, String)
        case quote([Block])
        case list(ordered: Bool, start: Int, items: [[Block]])
        case image(path: String, alt: String?)
        case table(header: [[Inline]], rows: [[[Inline]]])
        case divider
    }

    public struct Inline: Sendable, Hashable {
        public enum Target: Sendable, Hashable {
            /// Only http, https and mailto. Other schemes stay plain text.
            case link(URL)
            case user(id: String)
            case channel(id: String)
        }
        public var text: String
        public var isBold = false
        public var isItalic = false
        public var isStruck = false
        public var isUnderlined = false
        public var isCode = false
        public var target: Target?

        public init(_ text: String) { self.text = text }
    }
}
