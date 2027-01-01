import RavenKit
import SwiftUI

/// Who is typing, and telling the others that I am.
extension Session {
    /// A pause this long ends my typing. The same as in the web app.
    private static let typingPause = Duration.seconds(3)

    /// The user changed the text in a composer. The others hear of the first key and of the end.
    func noteTyping(_ text: String, in id: String) {
        guard !text.isEmpty else { return stopTyping() }
        // An edit is no new message.
        guard edits[id] == nil, visibleIDs.contains(id), unmadeThreads[id] == nil else { return }
        if typingIn != id {
            stopTyping()
            guard !isOffline else { return }
            typingIn = id
            tellConnection { await $0.setTyping(true, in: id) }
        }
        later("typing", after: Self.typingPause) { self.stopTyping() }
    }

    func stopTyping() {
        guard let id = typingIn else { return }
        typingIn = nil
        cancelTimer("typing")
        tellConnection { await $0.setTyping(false, in: id) }
    }

    /// The server's list is complete. It has me in it too, perhaps typing on another device.
    func setTypers(_ userIDs: [String], in id: String) {
        guard visibleIDs.contains(id) else { return }
        let others = userIDs.filter { $0 != me.id }
        if typerIDs[id] ?? [] != others { typerIDs[id] = others.isEmpty ? nil : others }
        guard !others.isEmpty else { return cancelTimer("typers \(id)") }
        later("typers \(id)", after: .seconds(10)) {
            self.tellConnection { await $0.askForTypers(in: id) }
        }
    }

    /// Another conversation or thread came on screen, or one left it.
    func viewChanged() {
        // Nothing is said about a thread the server does not have yet.
        let ids = Set(visibleIDs.filter { unmadeThreads[$0] == nil })
        if let typingIn, !ids.contains(typingIn) { stopTyping() }
        for id in typerIDs.keys where !ids.contains(id) { clearTypers(in: id) }
        tellConnection { await $0.view(ids) }
    }

    /// The connection is gone, and with it what the server knew.
    func forgetTyping() {
        typingIn = nil
        cancelTimer("typing")
        for id in typerIDs.keys { clearTypers(in: id) }
    }

    private func clearTypers(in id: String) {
        typerIDs[id] = nil
        cancelTimer("typers \(id)")
    }

    /// "Maya and Tomás are typing". Nil when nobody is.
    func typingText(in id: String) -> String? {
        let names = (typerIDs[id] ?? []).map { id in
            let name = name(of: id)
            return name.split(separator: " ").first.map(String.init) ?? name
        }
        return switch names.count {
        case 0: nil
        case 1: "\(names[0]) is typing"
        case 2: "\(names[0]) and \(names[1]) are typing"
        case 3: "\(names[0]), \(names[1]) and 1 other are typing"
        default: "\(names[0]), \(names[1]) and \(names.count - 2) others are typing"
        }
    }
}

/// "Maya is typing" over the composer. Nothing while nobody types.
struct TypingLine: View {
    let session: Session
    let channelID: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let text = session.typingText(in: channelID)
        ZStack {
            if let text {
                HStack(spacing: 4) {
                    Text(text).lineLimit(1)
                    Image(systemName: "ellipsis")
                        .symbolEffect(.variableColor.iterative, options: .repeating, isActive: !reduceMotion)
                        .accessibilityHidden(true)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, Theme.composerInset + 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.card)
                .transition(.opacity)
            }
        }
        .animation(.swift(0.2), value: text == nil)
        .allowsHitTesting(false)
    }
}
