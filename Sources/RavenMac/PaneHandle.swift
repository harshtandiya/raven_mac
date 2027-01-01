import AppKit
import SwiftUI

/// The gap beside a pane, which drags to make the pane wider or narrower. An AppKit view: it is a splitter to
/// VoiceOver, never drags the window from under the title bar, and the self-test can drag it.
struct PaneHandle: NSViewRepresentable {
    let name: String
    /// Of the pane, as it is now.
    let width: CGFloat
    let range: ClosedRange<CGFloat>
    /// The pane is right of the handle, so a drag to the left widens it.
    var isOnRight = false
    let resize: (CGFloat) -> Void

    func makeNSView(context: Context) -> PaneHandleView { PaneHandleView(self) }
    func updateNSView(_ view: PaneHandleView, context: Context) { view.pane = self }
}

final class PaneHandleView: NSView {
    var pane: PaneHandle
    /// Where the drag began, and the width then.
    private var grab: (x: CGFloat, width: CGFloat)?

    init(_ pane: PaneHandle) {
        self.pane = pane
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("no nib") }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .columnResize) }

    override func mouseDown(with event: NSEvent) { grab = (event.locationInWindow.x, pane.width) }
    override func mouseUp(with event: NSEvent) { grab = nil }

    override func mouseDragged(with event: NSEvent) {
        guard let grab else { return }
        let moved = event.locationInWindow.x - grab.x
        resize(to: grab.width + (pane.isOnRight ? -moved : moved))
    }

    private func resize(to wanted: CGFloat) {
        pane.resize(min(max(wanted, pane.range.lowerBound), pane.range.upperBound))
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .splitter }
    override func accessibilityLabel() -> String? { pane.name }
    override func accessibilityValue() -> Any? { Int(pane.width) }

    override func accessibilityPerformIncrement() -> Bool {
        resize(to: pane.width + 20)
        return true
    }

    override func accessibilityPerformDecrement() -> Bool {
        resize(to: pane.width - 20)
        return true
    }
}
