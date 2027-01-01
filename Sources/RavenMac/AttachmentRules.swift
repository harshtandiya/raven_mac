import AppKit
import UniformTypeIdentifiers

/// What may happen with a file, by its name. The name comes from another person.
enum AttachmentRules {
    /// No path parts, no leading dot, no control or direction characters, and short enough for the disk. What is
    /// left of the extension is the real one: nothing can be shown behind it.
    static func safeName(_ name: String) -> String {
        var scalars = String.UnicodeScalarView()
        var wasSpace = false
        for scalar in name.unicodeScalars {
            if "/:\\".unicodeScalars.contains(scalar) { continue }
            let properties = scalar.properties
            if properties.isWhitespace && properties.generalCategory != .control {
                // A long run of spaces would push the real extension out of sight.
                if !wasSpace { scalars.append(" ") }
                wasSpace = true
                continue
            }
            switch properties.generalCategory {
            case .control: continue
            // Joiners spell emoji and Indian scripts, and tag characters spell flags. The rest of "format" hides
            // or turns text around.
            case .format where !(0x200C...0x200D).contains(scalar.value) && !(0xE0020...0xE007F).contains(scalar.value): continue
            default: break
            }
            wasSpace = false
            scalars.append(scalar)
        }
        var cleaned = Substring(String(scalars)).drop { $0 == "." || $0 == " " }
        while let last = cleaned.last, last == "." || last == " " { cleaned = cleaned.dropLast() }
        return cleaned.isEmpty ? "file" : clamped(String(cleaned))
    }

    /// A file name holds 255 bytes of UTF-8. This leaves room to spare and keeps the extension.
    private static func clamped(_ name: String, bytes: Int = 200) -> String {
        guard name.utf8.count > bytes else { return name }
        let ext = (name as NSString).pathExtension
        let tail = !ext.isEmpty && ext.utf8.count <= 20 ? "." + ext : ""
        var stem = ""
        var used = tail.utf8.count
        for character in name.dropLast(tail.count) {
            used += character.utf8.count
            if used > bytes { break }
            stem.append(character)
        }
        return stem.isEmpty ? "file" + tail : stem + tail
    }

    static func type(of name: String) -> UTType? {
        let ext = (name as NSString).pathExtension.lowercased()
        return ext.isEmpty ? nil : UTType(filenameExtension: ext)
    }

    /// Runs something, installs something, or points somewhere else. These can only be saved.
    private static let blockedExtensions: Set<String> = [
        "app", "command", "tool", "sh", "bash", "zsh", "csh", "fish", "terminal", "term", "scpt", "scptd", "applescript",
        "workflow", "action", "shortcut", "jar", "jnlp", "py", "pyw", "rb", "pl", "php", "js", "jse", "vbs", "ps1", "exe", "msi",
        "bat", "cmd", "com", "scr", "apk", "pkg", "mpkg", "xip", "dmg", "iso", "img", "cdr", "sparseimage", "sparsebundle",
        "mobileconfig", "provisionprofile", "mobileprovision", "prefpane", "saver", "plugin", "bundle", "kext",
        "framework", "webloc", "inetloc", "fileloc", "ftploc", "mailloc", "vncloc", "afploc", "url", "desktop",
    ]

    /// Apps, scripts, installers, disk images and anything the system does not know: only Save As….
    static func isSaveOnly(_ name: String) -> Bool {
        guard !blockedExtensions.contains((name as NSString).pathExtension.lowercased()),
              let type = type(of: name), !type.isDynamic
        else { return true }
        let blocked: [UTType] = [.executable, .script, .application, .package, .diskImage, .aliasFile, .symbolicLink]
        return blocked.contains { type.conforms(to: $0) }
    }

    /// Quick Look loads nothing from the web for any other type, HTML and SVG included (tried with a local server).
    static func canQuickLook(_ name: String) -> Bool { !isSaveOnly(name) }

    /// A web page opened from disk runs its scripts in the browser.
    static func canOpen(_ name: String) -> Bool {
        guard !isSaveOnly(name), let type = type(of: name) else { return false }
        let pages: [UTType] = [.html, .svg, .webArchive, UTType("public.xhtml"), UTType("org.ietf.mhtml")].compactMap { $0 }
        return !pages.contains { type.conforms(to: $0) }
    }
}

/// The icon Finder shows for a file of this extension. Looked up once for each.
enum FileIcon {
    private static var cache: [String: NSImage] = [:]
    /// How often the system was asked.
    private(set) static var lookups = 0

    static func image(for name: String) -> NSImage {
        let ext = (name as NSString).pathExtension.lowercased()
        if let icon = cache[ext] { return icon }
        lookups += 1
        let icon = NSWorkspace.shared.icon(for: AttachmentRules.type(of: name) ?? .data)
        cache[ext] = icon
        return icon
    }
}
