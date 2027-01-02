import AppKit
import RavenKit
import SwiftUI

/// What the voice, location and contact cards need from where they are shown: the transcript or a thread's head.
struct CardSource {
    /// For hover. Nil in a thread's head.
    var model: TranscriptModel?
    var load: ((String) async throws -> Data)?
    var files: AttachmentStore?
    var openInBrowser: () -> Void

    init(_ message: Message, _ model: TranscriptModel) {
        self.model = model
        load = model.actions?.loadData
        files = model.actions?.files
        openInBrowser = { model.actions?.openInBrowser(message) }
    }

    init(_ message: Message, _ session: Session) {
        load = session.client.data(at:)
        files = session.attachments
        openInBrowser = { session.openInBrowser(message) }
    }
}

extension Message {
    /// The file, only when it is a path on the site itself: the cards ask no other host for anything.
    var sitePath: String? {
        guard let filePath, filePath.hasPrefix("/"), !filePath.hasPrefix("//") else { return nil }
        return filePath
    }

    /// Drawn as a card of its own, which has its own buttons.
    var hasPayloadCard: Bool { kind == .voice ? hasVoiceCard : location != nil || contact != nil }

    /// Also my own on its way out, whose file is still only here.
    var hasVoiceCard: Bool {
        voice != nil && (sitePath != nil || filePath?.hasPrefix(Session.localThumbnailPrefix) == true)
    }
}

/// A command of a card: in the message's right-click menu, and where the card has a menu of its own.
struct CardCommand: Identifiable {
    var title: String
    var symbol: String
    var run: () -> Void
    var id: String { title }

    /// `hovered` are the parts under the pointer: a contact's row offers to copy its value.
    static func list(for message: Message, hovered: Set<String> = []) -> [CardCommand] {
        if let location = message.location { return location.commands }
        if let contact = message.contact { return contact.rowCommands(message.id, hovered) + contact.commands }
        return []
    }

    static func copy(_ text: String, to pasteboard: NSPasteboard = .general) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}

extension View {
    func cardCommands(_ commands: [CardCommand]) -> some View {
        contextMenu { ForEach(commands) { Button($0.title, systemImage: $0.symbol, action: $0.run) } }
            .accessibilityActions { ForEach(commands) { Button($0.title, action: $0.run) } }
    }
}
