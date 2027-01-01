#if DEBUG
import AppKit
import SwiftUI

/// `ui.sh --theme file.json`: other values for `Theme` in this run, without a build. A color is "#RRGGBB",
/// or two of them for light and dark. `cardRadius` and `gap` are numbers.
enum ThemeOverride {
    private static let colors: [String: (Color) -> Void] = [
        "canvas": { Theme.canvas = $0 }, "card": { Theme.card = $0 }, "selected": { Theme.selected = $0 },
        "hover": { Theme.hover = $0 }, "areaSelected": { Theme.areaSelected = $0 }, "fill": { Theme.fill = $0 },
        "border": { Theme.border = $0 }, "button": { Theme.button = $0 }, "buttonInk": { Theme.buttonInk = $0 },
        "badge": { Theme.badge = $0 }, "online": { Theme.online = $0 }, "mentionInk": { Theme.mentionInk = $0 },
        "mentionFill": { Theme.mentionFill = $0 }, "ownInk": { Theme.ownInk = $0 }, "ownFill": { Theme.ownFill = $0 },
        "unreadDot": { Theme.unreadDot = $0 }, "codeFill": { Theme.codeFill = $0 }, "reveal": { Theme.reveal = $0 },
    ]
    private static let numbers: [String: (CGFloat) -> Void] = ["cardRadius": { Theme.cardRadius = $0 }, "gap": { Theme.gap = $0 }]

    /// False when the file cannot be read or names something that is not there.
    static func apply(_ path: String) -> Bool {
        guard let data = try? Data(contentsOf: URL(filePath: path)),
              let values = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return false }
        for (name, value) in values {
            if let set = numbers[name], let number = value as? Double {
                set(number)
            } else if let set = colors[name], let color = color(value) {
                set(color)
            } else {
                print("ui: the theme has no \(name) that takes \(value)")
                return false
            }
        }
        return true
    }

    private static func color(_ value: Any) -> Color? {
        let texts = value as? [String] ?? [value as? String].compactMap { $0 }
        let hex = texts.compactMap { $0.hasPrefix("#") && $0.count == 7 ? Int($0.dropFirst(), radix: 16) : nil }
        guard hex.count == texts.count, let light = hex.first, let dark = hex.last else { return nil }
        return Color(nsColor: NSColor(name: nil) { appearance in
            let value = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(
                srgbRed: CGFloat(value >> 16 & 0xFF) / 255, green: CGFloat(value >> 8 & 0xFF) / 255,
                blue: CGFloat(value & 0xFF) / 255, alpha: 1)
        })
    }
}
#endif
