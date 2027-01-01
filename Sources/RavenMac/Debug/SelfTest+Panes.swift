#if DEBUG
import AppKit
import RavenKit
import SwiftUI

/// Column 3, the thread and the login form. Pictures of what no scene draws go to `.local/ui/panes`.
extension SelfTest {
    static func checkPanePolish() async {
        checkMotion()
        await checkShowMore()
        await checkComposerOutline()
        await checkLoginPrefill()
        await checkRejectedLogin()
        await checkThreadEntrance()
        await drawPanes()
        await checkButtons()
        await checkGlass()
    }

    /// Puts an event in place of the one the app is handling, which is how it tells a click from a key.
    private static func makeCurrent(_ type: NSEvent.EventType) {
        let event = type == .keyDown
            ? NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)
            : NSEvent.mouseEvent(
                with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 0)
        NSApp.postEvent(event!, atStart: true)
        _ = NSApp.nextEvent(matching: .any, until: nil, inMode: .default, dequeue: true)
    }

    private static func checkMotion() {
        check("motion: a click moves", Motion.isClick(.leftMouseUp) && Motion.isClick(.rightMouseUp))
        check("motion: a key, a passing pointer and no event do not",
              !Motion.isClick(.keyDown) && !Motion.isClick(.mouseMoved) && !Motion.isClick(nil))
        check("motion: the thread card fades and slides", Motion.threadStart(byMouse: true, reduceMotion: false) == (0, 10))
        check("motion: Reduce Motion only fades", Motion.threadStart(byMouse: true, reduceMotion: true) == (0, 0))
        check("motion: opened by a key it is there at once", Motion.threadStart(byMouse: false, reduceMotion: false) == (1, 0))

        let (session, root, threads) = filledSession()
        session.go(to: "general")
        makeCurrent(.keyDown)
        session.openThread(root)
        check("motion: a thread opened by a key does not move", !session.isThreadOpenedByMouse)
        session.closeThread()
        makeCurrent(.leftMouseUp)
        session.openThread(threads[0].root)
        check("motion: a thread opened by a click does", session.isThreadOpenedByMouse)
        session.stop()
    }

    private static func checkShowMore() async {
        check("show more: only when more than rounding is cut",
              ThreadRoot.isCut(clipped: 51, full: 68) && !ThreadRoot.isCut(clipped: 51, full: 51.2)
                  && !ThreadRoot.isCut(clipped: 0, full: 68))
        let session = syntheticSession()
        var heights: [CGFloat] = []
        // Three lines fit. A fourth is cut, and only then does the line under the text appear.
        for (text, name) in [("One\nTwo\nThree", "whole"), ("One\nTwo\nThree\nFour", "cut")] {
            let host = NSHostingView(rootView: ThreadRoot(session: session, message: message(1, by: "u2", text))
                .frame(width: 318).fixedSize(horizontal: false, vertical: true))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 318, height: 200), styleMask: .titled, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .aqua)
            window.contentView = host
            window.layoutIfNeeded()
            if name == "cut" {
                await wait(until: { host.fittingSize.height > (heights.first ?? 0) + 10 })
            } else {
                // Negative check: confirm "Show more" does not appear after geometry settles.
                try? await Task.sleep(for: .milliseconds(300))
            }
            heights.append(host.fittingSize.height)
            savePane(host, "thread-root-\(name)-light")
            window.contentView = nil
        }
        print("      thread root: \(heights[0]) pt with three lines, \(heights[1]) pt with four")
        check("show more: there only when the text is cut", heights[1] > heights[0] + 10)
        session.stop()
    }

    private static func checkComposerOutline() async {
        let session = syntheticSession()
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let look = appearance == .aqua ? "light" : "dark"
            let window = offscreenWindow(
                ComposerView(session: session, channelID: "general"), width: 420, height: 90, appearance: appearance)
            let host = window.contentView!
            await wait(until: { views(InputTextView.self, in: host).first != nil })
            guard let input = views(InputTextView.self, in: host).first else { return check("composer outline: input", false) }
            /// How far the top edge of the outline is from the background.
            func strength() -> CGFloat {
                guard let bitmap = bitmap(of: host) else { return 0 }
                func level(_ y: Int) -> CGFloat {
                    let color = bitmap.colorAt(x: bitmap.pixelsWide / 2, y: y)?.usingColorSpace(.sRGB)
                    return color.map { ($0.redComponent + $0.greenComponent + $0.blueComponent) / 3 } ?? 0
                }
                return (0..<30).map { abs(level($0) - level(0)) }.max() ?? 0
            }
            window.makeFirstResponder(nil)
            await wait(until: { strength() > 0 })
            let idle = strength()
            window.makeFirstResponder(input)
            await wait(until: { strength() > idle * 2 })
            let focused = strength()
            savePane(host, "composer-focused-\(look)")
            window.makeFirstResponder(nil)
            await wait(until: { abs(strength() - idle) < 0.01 })
            print("      composer outline \(look): \(idle) idle, \(focused) focused, \(strength()) after")
            check("composer outline \(look): stronger with the focus, and back", focused > idle * 2 && abs(strength() - idle) < 0.01)
            window.contentView = nil
        }
        checkFace()
        session.stop()
    }

    /// The emoji button shows an outline in both appearances, which takes two names.
    private static func checkFace() {
        for (look, scheme, other) in [("light", ColorScheme.light, ColorScheme.dark), ("dark", .dark, .light)] {
            /// The points the symbol paints.
            func ink(_ name: String) -> Int {
                let renderer = ImageRenderer(content: Image(systemName: name).font(.system(size: 24)).environment(\.colorScheme, scheme))
                guard let image = renderer.cgImage else { return 0 }
                let bitmap = NSBitmapImageRep(cgImage: image)
                return (0..<bitmap.pixelsWide).reduce(0) { sum, x in
                    sum + (0..<bitmap.pixelsHigh).count { (bitmap.colorAt(x: x, y: $0)?.alphaComponent ?? 0) > 0.5 }
                }
            }
            let (face, solid) = (ink(scheme.outlineFace), ink(other.outlineFace))
            print("      emoji button \(look): \(face) points painted, \(solid) by the other name")
            check("emoji button \(look): an outline face", face > 0 && face * 2 < solid)
        }
    }

    private static func checkLoginPrefill() async {
        let previous = Credentials(
            siteURL: URL(string: "http://raven-mac.localhost:8018")!, apiKey: "old-key", apiSecret: "old-secret",
            socketURL: URL(string: "http://raven-mac.localhost:9018"))
        for (login, empty) in [(nil, 0), (previous, 1)] as [(Credentials?, Int)] {
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                let view = LoginView(message: "The site no longer accepts your key. Please log in again.", previous: login) { _ in }
                // On screen as far as AppKit knows, which focus needs, but far from any real one.
                let window = OffscreenWindow(
                    contentRect: NSRect(x: -30000, y: -30000, width: 640, height: 600), styleMask: .titled,
                    backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: appearance)
                let host = NSHostingView(rootView: view.frame(width: 640, height: 600).background(Color(nsColor: .windowBackgroundColor)))
                window.contentView = host
                window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
                window.orderFrontRegardless()
                guard window.screen == nil else {
                    window.orderOut(nil)
                    return check("login: the window stays off screen", false)
                }
                lookKey(window)
                // From the top: site, key, secret, and the socket address where there is one.
                func orderedFields() -> [NSTextField] {
                    views(NSTextField.self, in: host).filter(\.isEditable)
                        .sorted { $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY }
                }
                func focusedField() -> NSTextField? {
                    (window.firstResponder as? NSTextView)?.delegate as? NSTextField ?? window.firstResponder as? NSTextField
                }
                await wait(until: {
                    let current = orderedFields()
                    return current.count > empty && focusedField() === current[empty]
                })
                let fields = orderedFields()
                let focused = focusedField()
                let name = login == nil ? "empty" : "after a rejected key"
                if appearance == .aqua {
                    if login != nil {
                        check("login: the addresses are filled in, not the key",
                              fields.map(\.stringValue) == ["http://raven-mac.localhost:8018", "", "", "http://raven-mac.localhost:9018"])
                    }
                    print("      first responder \(String(describing: window.firstResponder)), fields \(fields.count)")
                    check("login \(name): the focus is in the first empty field", fields.count > empty && focused === fields[empty])
                }
                let file = "login-\(login == nil ? "empty" : "prefilled")-\(appearance == .aqua ? "light" : "dark")"
                // The window server's picture: `cacheDisplay` loses the lines of a field inside a disclosure group.
                if let png = capture(window)?.representation(using: .png, properties: [:]) {
                    try? png.write(to: paneFolder.appending(path: "\(file).png"))
                } else {
                    savePane(host, file)
                }
                window.orderOut(nil)
                window.contentView = nil
            }
        }
    }

    /// Needs the test server, which is what can say no to a key.
    private static func checkRejectedLogin() async {
        guard var bad = testLogin else { return print("      rejected login: no test server given, not run") }
        bad.apiSecret = "not-the-secret"
        let model = AppModel()
        await model.connect(bad)
        check("login: a rejected key leaves the addresses for the form", model.rejectedLogin?.siteURL == bad.siteURL)
        model.logOut()
    }

    private static func checkThreadEntrance() async {
        for type in [NSEvent.EventType.leftMouseUp, .keyDown] {
            let (session, root, _) = filledSession()
            session.go(to: "general")
            guard let (window, _) = realWindow(session, width: 1180, height: 740) else { return check("thread panel: window", false) }
            lookKey(window)
            await wait(until: {
                guard let host = window.contentView else { return false }
                return table(1, in: host) != nil && table(2, in: host) != nil && !inputs(in: host).isEmpty
            })
            // How long the main thread is busy each time it wakes, which is what a frame waits for.
            var busy: [Double] = []
            var woke = ContinuousClock.now
            let observer = CFRunLoopObserverCreateWithHandler(
                nil, CFRunLoopActivity([.afterWaiting, .beforeWaiting]).rawValue, true, 0
            ) { _, activity in
                if activity == .afterWaiting { woke = .now } else { busy.append((ContinuousClock.now - woke) / .milliseconds(1)) }
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            woke = .now
            makeCurrent(type)
            session.openThread(root)
            try? await Task.sleep(for: .milliseconds(400))
            CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
            let sorted = busy.sorted(by: >)
            print(String(
                format: "      thread panel by %@: %d wakes, longest %.1f ms, next %.1f ms, %d over 16.7 ms",
                type == .keyDown ? "key" : "click", busy.count, sorted.first ?? 0, sorted.dropFirst().first ?? 0,
                busy.filter { $0 > 16.7 }.count))
            window.orderOut(nil)
            window.contentView = nil
            session.stop()
        }
    }

    /// The panel on its way in and in place, and the status line.
    private static func drawPanes() async {
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let look = appearance == .aqua ? "light" : "dark"
            let (session, root, _) = filledSession()
            session.go(to: "general")
            guard let (window, host) = realWindow(session, width: 1180, height: 740, appearance: appearance) else { return }
            lookKey(window)
            await wait(until: { table(1, in: host) != nil && table(2, in: host) != nil && !inputs(in: host).isEmpty })
            func shot(_ name: String) {
                if let png = capture(window)?.representation(using: .png, properties: [:]) {
                    try? png.write(to: paneFolder.appending(path: "\(name)-\(look).png"))
                } else {
                    savePane(host, "\(name)-\(look)")
                }
            }
            makeCurrent(.leftMouseUp)
            session.openThread(root)
            try? await Task.sleep(for: .milliseconds(110))
            shot("thread-entering")
            try? await Task.sleep(for: .milliseconds(500))
            shot("thread-entered")
            session.show(notice: "Couldn't react. Can't reach the site.")
            try? await Task.sleep(for: .milliseconds(40))
            shot("status-entering")
            try? await Task.sleep(for: .milliseconds(500))
            shot("status-shown")
            window.orderOut(nil)
            window.contentView = nil
            session.stop()

        }
    }

    /// Send with and without text, and Join, drawn with the accent as in the front window, and once behind.
    private static func checkButtons() async {
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let look = appearance == .aqua ? "light" : "dark"
            let session = syntheticSession()
            var levels: [String: CGFloat] = [:]
            for (name, channel, text) in [("send-empty", "general", ""), ("send-text", "general", "Hello"), ("join", "news", "")] {
                session.seed([], in: channel)
                session.drafts[channel] = .init(text: text)
                let size = CGSize(width: 420, height: channel == "news" ? 70 : 100)
                let window = AccentWindow(
                    contentRect: NSRect(origin: CGPoint(x: -30000, y: -30000), size: size), styleMask: [.borderless],
                    backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: appearance)
                let host = NSHostingView(rootView: ComposerView(session: session, channelID: channel)
                    .frame(width: size.width, height: size.height).background(Theme.card))
                window.contentView = host
                window.orderFrontRegardless()
                lookKey(window)
                func buttonLevel() -> (NSBitmapImageRep, CGFloat)? {
                    guard let bitmap = capture(window) else { return nil }
                    // Inside the button, above its label.
                    let inside = name == "join" ? CGPoint(x: size.width - 45, y: size.height / 2 - 9) : CGPoint(x: size.width - 92, y: size.height - 38)
                    let scale = CGFloat(bitmap.pixelsWide) / size.width
                    let color = bitmap.colorAt(x: Int(inside.x * scale), y: Int(inside.y * scale))?.usingColorSpace(.sRGB)
                    return color.map { (bitmap, ($0.redComponent + $0.greenComponent + $0.blueComponent) / 3) }
                }
                let wantsQuiet = name == "send-empty"
                var result: (NSBitmapImageRep, CGFloat)?
                if CGPreflightScreenCaptureAccess() {
                    await wait(until: {
                        result = buttonLevel()
                        guard let level = result?.1 else { return false }
                        return wantsQuiet ? (look == "light" ? level > 0.85 : level < 0.25)
                            : (look == "light" ? level < 0.25 : level > 0.7)
                    })
                }
                if let (bitmap, level) = result {
                    save(bitmap, as: "panes-\(name)-\(look)")
                    try? bitmap.representation(using: .png, properties: [:])?
                        .write(to: paneFolder.appending(path: "active-\(name)-\(look).png"))
                    levels[name] = level
                }
                window.orderOut(nil)
                window.contentView = nil
            }
            if let empty = levels["send-empty"], let full = levels["send-text"], let join = levels["join"] {
                print("      buttons \(look): send \(empty) empty, \(full) with text, join \(join)")
                let isQuiet = look == "light" ? empty > 0.85 : empty < 0.25
                let isStrong = look == "light" ? full < 0.25 && join < 0.25 : full > 0.7 && join > 0.7
                check("buttons \(look): Send is quiet with nothing to send", isQuiet)
                // Behind the lock screen no window is drawn as the active one.
                let isLocked = (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true
                if !isStrong, isLocked {
                    print("skip buttons \(look): Send with text and Join are the dark button, the screen is locked")
                } else {
                    check("buttons \(look): Send with text and Join are the dark button, not blue", isStrong)
                }
            } else {
                print("skip buttons \(look), no screen capture")
            }

            // Behind, the button is pale, so its label must not be the light ink.
            session.drafts["general"] = nil
            let window = offscreenWindow(ComposerView(session: session, channelID: "news"), width: 420, height: 70, appearance: appearance)
            window.layoutIfNeeded()
            try? await Task.sleep(for: .milliseconds(50))
            savePane(window.contentView!, "join-inactive-\(look)")
            window.contentView = nil
            session.stop()
        }
    }

    /// The thread header's two circles, and that nothing right of the sidebar lets the desktop through.
    private static func checkGlass() async {
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let look = appearance == .aqua ? "light" : "dark"
            let (session, root, _) = filledSession()
            session.go(to: "general")
            session.openThread(root)
            for (name, width) in [("wide", 1400.0), ("narrow", Double(MainView.minimumWidth))] {
                let size = CGSize(width: width, height: 600)
                let window = AccentWindow(
                    contentRect: NSRect(origin: CGPoint(x: -30000, y: -30000), size: size),
                    styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.titlebarAppearsTransparent = true
                window.titleVisibility = .hidden
                window.appearance = NSAppearance(named: appearance)
                let host = NSHostingView(rootView: MainView(session: session).frame(minWidth: MainView.minimumWidth, minHeight: 420))
                host.sceneBridgingOptions = .all
                window.contentView = host
                window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
                window.orderFrontRegardless()
                lookKey(window)
                await wait(until: { inputs(in: host).count == 2 })
                func holeCount() -> (NSBitmapImageRep, Int)? {
                    guard let bitmap = capture(window) else { return nil }
                    // Right of the rail, which is glass, and inside the window's round corners.
                    let left = Int(AreaList.width + 8) * 2
                    let holes = stride(from: left, to: bitmap.pixelsWide - 24, by: 7).reduce(0) { count, x in
                        count + stride(from: 24, to: bitmap.pixelsHigh - 24, by: 7)
                            .filter { (bitmap.colorAt(x: x, y: $0)?.alphaComponent ?? 0) < 0.99 }.count
                    }
                    return (bitmap, holes)
                }
                var reading: (NSBitmapImageRep, Int)?
                if CGPreflightScreenCaptureAccess() {
                    await wait(until: {
                        reading = holeCount()
                        return reading?.1 == 0
                    })
                }
                if let (bitmap, holes) = reading {
                    try? bitmap.representation(using: .png, properties: [:])?
                        .write(to: paneFolder.appending(path: "glass-\(name)-\(look).png"))
                    check("glass \(name) \(look): nothing see-through right of the sidebar", holes == 0)
                } else {
                    print("skip glass \(name) \(look), no screen capture")
                }
                window.orderOut(nil)
                window.contentView = nil
            }
            guard let thread = session.thread else { return }
            let size = CGSize(width: 318, height: 120)
            let window = AccentWindow(
                contentRect: NSRect(origin: CGPoint(x: -30000, y: -30000), size: size), styleMask: [.borderless],
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: appearance)
            let host = NSHostingView(rootView: ThreadPane(session: session, thread: thread, isPage: false)
                .frame(width: size.width, height: size.height, alignment: .top).background(Theme.card).clipped())
            window.contentView = host
            window.orderFrontRegardless()
            lookKey(window)
            await wait(until: { !views(NSControl.self, in: host).isEmpty })
            try? capture(window)?.representation(using: .png, properties: [:])?
                .write(to: paneFolder.appending(path: "glass-header-\(look).png"))
            print("      header controls: \(views(NSControl.self, in: host).map { "\(type(of: $0)) \($0.frame.size)" })")
            window.orderOut(nil)
            window.contentView = nil
            session.stop()
        }
    }

    private static var paneFolder: URL {
        let folder = snapshotFolder.deletingLastPathComponent().appending(path: "ui/panes")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private static func savePane(_ view: NSView, _ name: String) {
        try? bitmap(of: view)?.representation(using: .png, properties: [:])?
            .write(to: paneFolder.appending(path: "\(name).png"))
    }
}
#endif
