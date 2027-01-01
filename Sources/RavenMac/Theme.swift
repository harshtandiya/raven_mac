import AppKit
import SwiftUI

/// The surfaces and the few colors of the app, light and dark. Text uses the system styles.
enum Theme {
    static let canvas = color(0xF8F8F8, 0x1F1F1F)
    static let card = color(0xFFFFFF, 0x171717)
    static let selected = color(0xFFFFFF, 0x383838, contrast: (0xDCDCDB, 0x555555))
    static let hover = color(0xEEEEED, 0x383838, contrast: (0xDADADA, 0x555555))
    /// Column 1's selection, on the sidebar's own gray.
    static let areaSelected = color(0xDCDCDB, 0x404040, contrast: (0xC4C4C4, 0x5C5C5C))
    static let fill = color(0xF3F3F3, 0x292A29)
    static let border = color(0xE2E2E2, 0x383838, contrast: (0x8A8A8A, 0x808080))
    static let button = color(0x171717, 0xD9D9DA)
    static let buttonInk = color(0xFFFFFF, 0x171717)
    static let badge = color(0xE03434, 0xB03030)
    static let online = color(0x43AC79, 0x1F9A5C)
    static let mentionInk = color(0xB87408, 0xE39A3A)
    static let mentionFill = color(0xFDF6E3, 0x331C06)
    static let ownInk = color(0x0B6BCB, 0x7CBCF5)
    static let ownFill = color(0xE6F2FE, 0x0D2A45)
    static let unreadDot = color(0x1A86F0, 0x1A86F0)
    static let codeFill = color(0xF8F8F8, 0x292A29)
    /// The mark on a message that was just jumped to.
    static let reveal = color(0xFFF4D3, 0x292A29)

    static let cardRadius: CGFloat = 12
    static let gap: CGFloat = 5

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

extension View {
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
