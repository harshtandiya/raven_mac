import AppKit
import SwiftUI

/// The surfaces and the few colors of the app, light and dark. Text uses the system styles.
enum Theme {
    // `var`, not `let`: a debug run can try other values without a build (Debug/ThemeOverride.swift).
    static var canvas = color(0xF8F8F8, 0x1F1F1F)
    static var card = color(0xFFFFFF, 0x171717)
    static var selected = color(0xFFFFFF, 0x383838, contrast: (0xDCDCDB, 0x555555))
    static var hover = color(0xEEEEED, 0x383838, contrast: (0xDADADA, 0x555555))
    static var fill = color(0xF3F3F3, 0x292A29)
    static var border = color(0xE2E2E2, 0x383838, contrast: (0x8A8A8A, 0x808080))
    /// The composer's outline while it gets the typing.
    static var focusBorder = color(0x8A8A8A, 0x808080, contrast: (0x171717, 0xD9D9DA))
    static var button = color(0x171717, 0xD9D9DA)
    static var buttonInk = color(0xFFFFFF, 0x171717)
    static var badge = color(0xE03434, 0xB03030)
    static var online = color(0x43AC79, 0x1F9A5C)
    static var mentionInk = color(0xB87408, 0xE39A3A)
    static var mentionFill = color(0xFDF6E3, 0x331C06)
    static var ownInk = color(0x0B6BCB, 0x7CBCF5)
    static var ownFill = color(0xE6F2FE, 0x0D2A45)
    static var unreadDot = color(0x1A86F0, 0x1A86F0)
    /// Behind `<mark>`, under the usual text color.
    static var highlight = color(0xFFEC99, 0x6B5410)
    static var codeFill = color(0xF8F8F8, 0x292A29)
    /// The mark on a message that was just jumped to.
    static var reveal = color(0xFFF4D3, 0x292A29)

    /// The squares behind the symbols in the Settings sidebar, muted, each a little darker in the dark.
    static var tileBlue = color(0x4784B5, 0x3F77A6)
    static var tileGray = color(0x86868B, 0x737378)
    static var tileViolet = color(0x726CA8, 0x68639B)
    static var tileGreen = color(0x35A57B, 0x2F916C)
    static var tileRose = color(0xC8697A, 0xB65E6E)
    static var tileOrange = color(0xCE6B45, 0xB9603E)

    static var cardRadius: CGFloat = 14
    /// Between a card's edge and the composer in it.
    static let composerInset: CGFloat = 6
    /// Both corners share one center: the inner radius is the outer one less the space between.
    static var composerRadius: CGFloat { max(cardRadius - composerInset, 0) }
    static var gap: CGFloat = 5

    /// The web app's colors for a person without a picture, in its order: green, amber, red, blue, violet, cyan, gray.
    private static let avatars: [(fill: Color, ink: Color)] = [
        (color(0xE4FAEB, 0x0E3521), color(0x14804D, 0x7DC6A2)),
        (color(0xFFF4D3, 0x452609), color(0xBB6F0C, 0xEAA144)),
        (color(0xFFE7E7, 0x592322), color(0xB41D1D, 0xFF7575)),
        (color(0xE6F4FF, 0x0A2E5C), color(0x0375D3, 0x76BEF9)),
        (color(0xEEE8FF, 0x2F236C), color(0x4F3DA1, 0xBAA8F5)),
        (color(0xDEF7FF, 0x0B2932), color(0x1D7F9E, 0x62CAE9)),
        (color(0xF3F3F3, 0x292A29), color(0x171717, 0xD9D9DA)),
    ]

    /// The web app's hash, so a person has the same color in both.
    static func avatarIndex(for name: String) -> Int {
        var hash = 0
        for unit in name.utf16 { hash = Int(unit) &+ Int(Int32(truncatingIfNeeded: hash) << 5) &- hash }
        return Int(hash.magnitude % 360) % avatars.count
    }

    static func avatar(for name: String) -> (fill: Color, ink: Color) { avatars[avatarIndex(for: name)] }

    /// AppKit can ask for a color away from the main thread.
    private nonisolated static func color(_ light: Int, _ dark: Int, contrast: (light: Int, dark: Int)? = nil) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(
                from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua])
            let isDark = match == .darkAqua || match == .accessibilityHighContrastDarkAqua
            let isStrong = match == .accessibilityHighContrastAqua || match == .accessibilityHighContrastDarkAqua
            let value = if isStrong, let contrast { isDark ? contrast.dark : contrast.light } else { isDark ? dark : light }
            return NSColor(
                srgbRed: CGFloat(value >> 16 & 0xFF) / 255, green: CGFloat(value >> 8 & 0xFF) / 255,
                blue: CGFloat(value & 0xFF) / 255, alpha: 1)
        })
    }
}

extension Animation {
    /// Fast at first, so it answers at once. For what comes in or responds; keys never animate.
    static func swift(_ duration: Double) -> Animation { .timingCurve(0.23, 1, 0.32, 1, duration: duration) }
}

/// For our own plain buttons. System buttons have a pressed look already.
struct PressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .opacity(configuration.isPressed && reduceMotion ? 0.7 : 1)
            .animation(.swift(0.12), value: configuration.isPressed)
    }
}

/// The label of a dark button. A window behind draws the button pale, where light ink would not show.
private struct ButtonInk: ViewModifier {
    let isEnabled: Bool
    @Environment(\.appearsActive) private var appearsActive

    func body(content: Content) -> some View {
        content.foregroundStyle(style)
    }

    /// Disabled in the front window, AppKit fades the label itself, which brings `.primary` down to about secondary.
    private var style: AnyShapeStyle {
        if !isEnabled { appearsActive ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary) }
        else { appearsActive ? AnyShapeStyle(Theme.buttonInk) : AnyShapeStyle(.primary) }
    }
}

extension View {
    func buttonInk(isEnabled: Bool = true) -> some View { modifier(ButtonInk(isEnabled: isEnabled)) }

    /// A list in a box with round corners. `.bordered` alone is square: its corners are cut off, and this outline
    /// lies over its own.
    func borderedList() -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return listStyle(.bordered)
            .clipShape(shape)
            .overlay { shape.strokeBorder(Theme.border).allowsHitTesting(false) }
    }

    /// A raised surface: rounded, outlined, with a faint shadow.
    func card() -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
        // The shadow hangs on a shape behind: on the content it would have to draw all of it off screen.
        return background(Theme.card)
            .clipShape(shape)
            .overlay { shape.strokeBorder(Theme.border).allowsHitTesting(false) }
            .background { shape.fill(Theme.card).shadow(color: .black.opacity(0.08), radius: 2, y: 1) }
    }
}
