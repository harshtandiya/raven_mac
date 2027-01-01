#if DEBUG
import AppKit

/// The real window in real full screen, with made-up data: `scripts/fullscreen.sh`. Only when the owner said yes, for it
/// takes a display, the focus and the pointer for some seconds.
enum FullScreenRun {
    private static let folder = ProcessInfo.processInfo.environment["RAVEN_FULLSCREEN"]
    static var isOn: Bool { folder != nil }

    static func startForChecks(_ model: AppModel) {
        guard let folder else { return }
        DispatchQueue.global().asyncAfter(deadline: .now() + 30) { _exit(124) }
        NSApp.setActivationPolicy(.regular)
        Task {
            let session = SelfTest.filledSession().0
            let question = SelfTest.fillForReadme(session)
            session.go(to: "launch")
            session.openThread(question)
            model.showForChecks(session)
            await pause(0.8)
            // The displays by their place in the list, the one with the menu bar first.
            for index in (ProcessInfo.processInfo.environment["RAVEN_DISPLAYS"] ?? "1").split(separator: ",").compactMap({ Int($0) })
            where NSScreen.screens.indices.contains(index) { await visit(NSScreen.screens[index], "\(folder)/\(index)", session) }
            exit(0)
        }
    }

    private static func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

    private static func visit(_ screen: NSScreen, _ path: String, _ session: Session) async {
        guard let window = NSApp.windows.first(where: { $0.toolbar != nil }) else { return print("fullscreen: no window") }
        let area = CGRect(
            x: screen.frame.minX, y: NSScreen.screens[0].frame.height - screen.frame.maxY, width: screen.frame.width, height: screen.frame.height)
        let before = CGEvent(source: nil)?.location ?? .zero
        window.setFrame(NSRect(x: screen.frame.midX - 590, y: screen.frame.midY - 370, width: 1180, height: 740), display: true)
        window.toggleFullScreen(nil)
        // The title bar has moved to its own window when the way in is over.
        for _ in 0..<60 where window.standardWindowButton(.closeButton)?.window === window { await pause(0.1) }
        await pause(1)
        shoot(area, path + "-rest")
        move(to: CGPoint(x: area.midX, y: area.minY))
        await pause(0.15)
        shoot(area, path + "-moving")
        await pause(1)
        shoot(area, path + "-down")
        move(to: CGPoint(x: area.midX, y: area.midY))
        await pause(1)
        shoot(area, path + "-after")
        session.isSwitcherShown = true
        await pause(1)
        shoot(area, path + "-switcher")
        session.isSwitcherShown = false
        await pause(0.6)
        window.toggleFullScreen(nil)
        CGWarpMouseCursorPosition(before)
        for _ in 0..<60 where window.standardWindowButton(.closeButton)?.window !== window { await pause(0.1) }
        await pause(1)
    }

    private static func move(to point: CGPoint) {
        CGWarpMouseCursorPosition(point)
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
    }

    /// Covered by this app alone: it is in full screen there.
    private static func shoot(_ area: CGRect, _ path: String) {
        // The owner may have gone to another app: never a picture of that.
        guard NSApp.isActive, NSApp.windows.contains(where: { $0.styleMask.contains(.fullScreen) && $0.isOnActiveSpace }) else {
            return print("fullscreen: not in front, no picture \(path)")
        }
        let process = Process()
        process.executableURL = URL(filePath: "/usr/sbin/screencapture")
        process.arguments = ["-x", "-R\(Int(area.minX)),\(Int(area.minY)),\(Int(area.width)),\(Int(area.height))", path + ".png"]
        try? process.run()
    }
}
#endif
