#if DEBUG
import AppKit
import SwiftUI

/// The run behind `scripts/ui.sh`: draws the named scenes into `.local/ui`, says what changed, and exits.
enum Scenes {
    private static let folder = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appending(path: ".local/ui")

    static func runAndExit() -> Never {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Watchdog.start()
        Task { exit(await run(Array(CommandLine.arguments.dropFirst()))) }
        RunLoop.main.run()
        exit(1)
    }

    private static func run(_ arguments: [String]) async -> Int32 {
        var names: [String] = [], looks: [String] = [], size: CGSize?, isBefore = false
        var rest = arguments[...]
        while let argument = rest.popFirst() {
            switch argument {
            case "--list":
                for scene in UIScene.all { print(scene.name.padding(toLength: 22, withPad: " ", startingAt: 0), scene.note) }
                return 0
            case "--light", "--dark": looks.append(String(argument.dropFirst(2)))
            case "--before": isBefore = true
            case "--size":
                let parts = (rest.popFirst() ?? "").split(separator: "x").compactMap { Double($0) }
                guard parts.count == 2 else { return fail("--size takes WxH") }
                size = CGSize(width: parts[0], height: parts[1])
            case "--theme":
                guard let path = rest.popFirst(), ThemeOverride.apply(path) else { return fail("could not use the theme file") }
            case "all": names += UIScene.all.map(\.name)
            default:
                guard UIScene.named(argument) != nil else { return fail("no scene named \(argument), see --list") }
                names.append(argument)
            }
        }
        guard !names.isEmpty else { return fail("name a scene, or all") }
        if looks.isEmpty { looks = ["light", "dark"] }

        let started = Date()
        SelfTest.isQuiet = true
        let target = isBefore ? folder.appending(path: "before") : folder
        try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        var same: [String] = [], changed: [String] = []
        for name in names {
            let scene = UIScene.named(name)!
            for look in looks {
                let file = "\(name)-\(look).png"
                Watchdog.note("the scene \(file)")
                guard let stage = await scene.make(size ?? scene.size, look == "dark" ? .darkAqua : .aqua) else {
                    return fail("\(name) could not be drawn")
                }
                // A blinking caret would make every second run look like a change.
                for caret in SelfTest.views(NSTextInsertionIndicator.self, in: stage.host) { caret.displayMode = .hidden }
                try? await Task.sleep(for: .milliseconds(50))
                let picture = await UIScene.picture(stage)
                stage.end()
                guard let picture, let png = picture.representation(using: .png, properties: [:]),
                      (try? png.write(to: target.appending(path: file))) != nil
                else { return fail("\(name) could not be saved") }
                print(target.appending(path: file).path)
                guard !isBefore, let old = NSImageRep(contentsOf: folder.appending(path: "before/\(file)")) as? NSBitmapImageRep else { continue }
                if isSame(old, picture) {
                    same.append(file)
                } else {
                    changed.append(compare(old, picture, as: file))
                }
            }
        }
        if !changed.isEmpty { print("changed, before on the left:\n  " + changed.joined(separator: "\n  ")) }
        if !same.isEmpty { print("not changed:", same.joined(separator: " ")) }
        print(String(format: "draw %.1f s", -started.timeIntervalSinceNow))
        return 0
    }

    private static func fail(_ text: String) -> Int32 {
        print("ui: \(text)")
        return 1
    }

    /// Both are made the same way, so the pixels only differ where the picture does. A few stray ones are glass.
    private static func isSame(_ old: NSBitmapImageRep, _ new: NSBitmapImageRep) -> Bool {
        guard old.pixelsWide == new.pixelsWide, old.pixelsHigh == new.pixelsHigh else { return false }
        let row = old.pixelsWide * 4
        let a = bytes(old), b = bytes(new)
        var differing = 0
        for start in stride(from: 0, to: a.count, by: row) {
            // Most rows are the same to the byte, which is quick to see even in a debug build.
            let isEqual = a.withUnsafeBytes { first in b.withUnsafeBytes { memcmp(first.baseAddress! + start, $0.baseAddress! + start, row) == 0 } }
            if isEqual { continue }
            for pixel in stride(from: start, to: start + row, by: 4)
            where (0..<3).reduce(0, { $0 + abs(Int(a[pixel + $1]) - Int(b[pixel + $1])) }) > 15 {
                differing += 1
                if differing > 40 { return false }
            }
        }
        return true
    }

    private static func bytes(_ image: NSBitmapImageRep) -> [UInt8] {
        var data = [UInt8](repeating: 0, count: image.pixelsWide * image.pixelsHigh * 4)
        data.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: image.pixelsWide, height: image.pixelsHigh, bitsPerComponent: 8,
                bytesPerRow: image.pixelsWide * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let picture = image.cgImage
            else { return }
            context.draw(picture, in: CGRect(x: 0, y: 0, width: image.pixelsWide, height: image.pixelsHigh))
        }
        return data
    }

    /// Both pictures side by side.
    private static func compare(_ old: NSBitmapImageRep, _ new: NSBitmapImageRep, as file: String) -> String {
        let gap = 24
        let width = old.pixelsWide + gap + new.pixelsWide, height = max(old.pixelsHigh, new.pixelsHigh)
        let url = folder.appending(path: "compare/\(file)")
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
            let left = old.cgImage, let right = new.cgImage
        else { return url.path }
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(left, in: CGRect(x: 0, y: height - old.pixelsHigh, width: old.pixelsWide, height: old.pixelsHigh))
        context.draw(right, in: CGRect(x: old.pixelsWide + gap, y: height - new.pixelsHigh, width: new.pixelsWide, height: new.pixelsHigh))
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let image = context.makeImage() {
            try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url)
        }
        return url.path
    }
}
#endif
