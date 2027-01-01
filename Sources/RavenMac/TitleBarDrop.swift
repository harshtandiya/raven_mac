import SwiftUI

/// The toolbar strip is always there, and the app starts under it. In full screen the system keeps the strip in a
/// window of its own, which comes down with the menu bar and would lie over the top of the app. This moves the app down
/// by as much as the strip has come down, so that it covers nothing.
struct RoomForTitleBar: ViewModifier {
    @ViewState private var drop: CGFloat = 0

    func body(content: Content) -> some View {
        // Moved, not made smaller: the transcript is not laid out again.
        content.offset(y: drop).background(TitleBarWatch { drop = $0 })
    }
}

private struct TitleBarWatch: NSViewRepresentable {
    let changed: (CGFloat) -> Void

    func makeNSView(context: Context) -> TitleBarWatchView { TitleBarWatchView(changed: changed) }
    func updateNSView(_ view: TitleBarWatchView, context: Context) {}
}

final class TitleBarWatchView: NSView {
    private let changed: (CGFloat) -> Void
    private var drop: CGFloat = 0
    private var frames: NSKeyValueObservation?

    init(changed: @escaping (CGFloat) -> Void) {
        self.changed = changed
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("no nib") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        guard let window else { return }
        for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(follow), name: name, object: window)
        }
        follow()
    }

    /// The window buttons are in the title bar, wherever that is now.
    private var titleBar: NSWindow? {
        guard let window, window.styleMask.contains(.fullScreen), let bar = window.standardWindowButton(.closeButton)?.window,
              bar !== window
        else { return nil }
        return bar
    }

    @objc private func follow() {
        frames = titleBar?.observe(\.frame) { [weak self] _, _ in MainActor.assumeIsolated { self?.measure() } }
        measure()
    }

    private func measure() {
        var next: CGFloat = 0
        if let window, let bar = titleBar, bar.isVisible {
            // Where the strip always is, the app keeps room for it. Only what it comes down by counts.
            let strip = window.frame.height - window.contentLayoutRect.maxY
            next = max(0, window.frame.maxY - bar.frame.minY - strip)
        }
        guard next != drop else { return }
        drop = next
        changed(next)
    }
}
