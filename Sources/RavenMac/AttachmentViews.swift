import AppKit
import RavenKit
import SwiftUI

/// Lies over a sent file or picture: a click, a drag to Finder or Mail, and the menu. SwiftUI has no file promise.
struct AttachmentSource: NSViewRepresentable {
    let target: AttachmentTarget
    let click: (NSWindow?) -> Void

    func makeNSView(context: Context) -> AttachmentSourceView { AttachmentSourceView() }

    func updateNSView(_ view: AttachmentSourceView, context: Context) {
        view.target = target
        view.click = click
    }
}

final class AttachmentSourceView: NSView, NSDraggingSource {
    var target: AttachmentTarget?
    var click: (NSWindow?) -> Void = { _ in }
    /// Where the button went down, until it is a drag.
    private var down: NSPoint?

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { return super.mouseDown(with: event) }
        down = event.locationInWindow
    }

    override func mouseDragged(with event: NSEvent) {
        guard let down, let target, hypot(event.locationInWindow.x - down.x, event.locationInWindow.y - down.y) > 4
        else { return }
        self.down = nil
        let item = NSDraggingItem(pasteboardWriter: FilePromise.provider(for: target.file, in: target.store))
        let point = convert(down, from: nil)
        item.setDraggingFrame(
            NSRect(x: point.x - 16, y: point.y - 16, width: 32, height: 32), contents: FileIcon.image(for: target.file.name))
        AttachmentScreen.startDrag(self, item, event, self)
    }

    override func mouseUp(with event: NSEvent) {
        if down != nil, bounds.contains(convert(event.locationInWindow, from: nil)) { click(window) }
        down = nil
    }

    override func menu(for event: NSEvent) -> NSMenu? { target?.menu(for: self) }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }
}

/// The card of a sent file. One height in every state, so a row never jumps.
struct FileCard: View {
    let message: Message
    var isSent = true
    let model: TranscriptModel

    var body: some View {
        let name = message.safeFileName
        let type = (name as NSString).pathExtension
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let target = isSent ? AttachmentTarget(message, in: model) : nil
        let state = target.flatMap { $0.store.states[$0.file.key] }
        let subtitle = Self.subtitle(type: type, fileSize: message.fileSize)
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                Image(nsImage: FileIcon.image(for: name))
                    .resizable().frame(width: 32, height: 32)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle).help(name)
                    AttachmentStatus(state: state, otherwise: subtitle)
                }
                Spacer(minLength: 0)
            }
            .contentShape(.rect)
            .overlay { if let target { AttachmentSource(target: target) { target.activate(in: $0) } } }
            if let target {
                Group {
                    if case .downloading(_, true) = state {
                        Button { target.store.cancel(target.file) } label: {
                            Label("Cancel Download", systemImage: "xmark.circle.fill").padding(5).contentShape(.rect)
                        }
                        .help("Cancel download")
                    } else {
                        Button { target.saveAs(in: NSApp.keyWindow) } label: {
                            Label("Save As…", systemImage: "arrow.down.to.line").padding(5).contentShape(.rect)
                        }
                        .help("Save As…")
                        .accessibilityLabel("Save \(name)")
                    }
                }
                .labelStyle(.iconOnly).buttonStyle(PressStyle()).foregroundStyle(.secondary)
                // One size for both symbols, and the room for the click takes none from the name.
                .frame(width: 24, height: 24)
                .background {
                    PartHover(part: TranscriptModel.part(message.id, "save"), model: model) {
                        Circle().fill(.quaternary).opacity($0 ? 1 : 0)
                    }
                }
                .padding(-5)
            }
        }
        .padding(8).padding(.trailing, 4)
        .frame(maxWidth: 300)
        .overlay {
            PartHover(part: TranscriptModel.part(message.id, "file"), model: model) { isOn in
                // A card of a message on its way out has no click.
                shape.strokeBorder(isOn && target != nil ? Theme.focusBorder.opacity(0.5) : Theme.border)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(
            "\(name), \(subtitle)" + (state == nil ? "" : ". \(AttachmentStatus.text(state, otherwise: ""))"))
        .attachmentActions(target)
    }

    static func subtitle(type: String, fileSize: Int?) -> String {
        let label = type.isEmpty || type.count > 8 ? nil : type.uppercased()
        let size = fileSize.flatMap { $0 > 0 ? Session.formatFileSize(Int64($0)) : nil }
        switch (label, size) {
        case (let label?, let size?): return "\(label) · \(size)"
        case (let label?, nil): return "\(label) file"
        case (nil, let size?): return size
        case (nil, nil): return "File"
        }
    }
}

/// The second line of a card: what it is, how far the download is, or why it failed.
struct AttachmentStatus: View {
    let state: AttachmentStore.State?
    let otherwise: String

    static func text(_ state: AttachmentStore.State?, otherwise: String) -> String {
        switch state {
        // The number first: a narrow card cuts the end.
        case .downloading(let progress, true): "\(Int((progress * 100).rounded()))% downloaded"
        case .failed(let reason): reason
        default: otherwise
        }
    }

    var body: some View {
        let text = Self.text(state, otherwise: otherwise)
        let isFailed = if case .failed = state { true } else { false }
        Text(text).font(.system(size: 12)).monospacedDigit()
            .foregroundStyle(isFailed ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
            .lineLimit(1).help(isFailed ? text : "")
    }
}

/// Over a picture, which has no second line: the download and why it failed.
struct AttachmentPictureStatus: View {
    let target: AttachmentTarget

    var body: some View {
        switch target.store.states[target.file.key] {
        case .downloading(let progress, true):
            HStack(spacing: 8) {
                ProgressView(value: progress).progressViewStyle(.circular).controlSize(.small)
                Button("Cancel") { target.store.cancel(target.file) }.controlSize(.small)
            }
            .padding(8)
            .background(.regularMaterial, in: .capsule)
        case .failed(let reason):
            VStack {
                Spacer()
                Text(reason).font(.caption).foregroundStyle(.red).lineLimit(2)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(.regularMaterial, in: .rect(cornerRadius: 8))
                    .padding(6)
            }
            .allowsHitTesting(false)
        default:
            EmptyView()
        }
    }
}

extension View {
    /// The same choices for VoiceOver as the menu has.
    @ViewBuilder func attachmentActions(_ target: AttachmentTarget?) -> some View {
        if let target {
            accessibilityActions {
                if target.canQuickLook { Button("Quick Look") { target.quickLook(in: NSApp.keyWindow) } }
                if target.canOpen { Button("Open") { target.open() } }
                Button("Save As…") { target.saveAs(in: NSApp.keyWindow) }
            }
        } else {
            self
        }
    }
}

extension AttachmentTarget {
    /// In a transcript. nil for a message that is still on its way out.
    init?(_ message: Message, in model: TranscriptModel) {
        guard let file = Attachment(message), let store = model.actions?.files else { return nil }
        self.init(file: file, store: store) {
            Self.group(of: message, among: model.items.map(\.message))
        } isShown: {
            model.items.contains { $0.message.id == message.id }
        }
    }
}

/// The file of a thread's first message, in the thread's head.
struct ThreadRootFile: View {
    let session: Session
    let message: Message

    var body: some View {
        let name = message.filePath == nil ? "Attachment" : message.safeFileName
        let target = AttachmentTarget(message, in: session)
        HStack(spacing: 6) {
            Image(nsImage: FileIcon.image(for: name)).resizable().frame(width: 20, height: 20).accessibilityHidden(true)
            Text(name).lineLimit(1).truncationMode(.middle)
            if let state = target.flatMap({ $0.store.states[$0.file.key] }) {
                AttachmentStatus(state: state, otherwise: "").layoutPriority(1)
            }
        }
        .foregroundStyle(.secondary)
        .contentShape(.rect)
        .overlay { if let target { AttachmentSource(target: target) { target.activate(in: $0) } } }
    }
}

extension AttachmentTarget {
    /// In the head of the open thread.
    init?(_ message: Message, in session: Session) {
        guard let file = Attachment(message) else { return nil }
        let thread = session.thread?.id
        self.init(file: file, store: session.attachments) { [file] } isShown: { session.thread?.id == thread }
    }
}
