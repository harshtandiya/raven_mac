import RavenKit
import SwiftUI

/// What the menu bar asks of the session, and what the buttons that do the same ask too.
extension Session {
    /// A form in a popover on a button, which the menu bar can also open.
    enum PopoverForm { case newMessage, newChannel, newWorkspace, joinWorkspace, pinned }

    func isShowing(_ form: PopoverForm) -> Binding<Bool> {
        Binding { self.openForm == form } set: {
            if $0 { self.openForm = form } else if self.openForm == form { self.openForm = nil }
        }
    }

    var isShowingWorkspace: Bool { if case .workspace = area { true } else { false } }

    /// The picker of people hangs on the + of Direct Messages. Not `show`, which would open a conversation there and
    /// so mark it as read.
    func newMessage() {
        if area != .directMessages {
            area = .directMessages
            openedRow = nil
        }
        // Later: the + may only now be coming on screen.
        Task { openForm = .newMessage }
    }

    // MARK: Composer

    /// The composer used last, unless a Join button stands in its place.
    var menuComposerID: String? { activeComposerID.flatMap { mustJoin($0) ? nil : $0 } }

    /// The conversation that shows a Join button, the thread's before the channel's.
    var joinBarID: String? { visibleIDs.last(where: mustJoin) }

    func sendFromMenu(in id: String) {
        if edits[id] != nil { saveEdit(in: id) } else { send(in: id) }
    }

    /// The composer's button goes through its view's state; from here it goes to the input itself.
    func mentionSomeone(in id: String) {
        guard let view = NSApp.windows.lazy.compactMap({ $0.contentView?.input(for: id) }).first,
              let input = view.delegate as? ChatTextView.Coordinator else { return }
        view.window?.makeFirstResponder(view)
        input.insertAtTrigger(in: view)
    }

    // MARK: What applies

    var canJumpToLatest: Bool { activeComposerID.map { windows[$0]?.isLoaded == true } == true }

    func canMarkAsRead(_ id: String) -> Bool { unread[id] != nil || mentions[id] != nil }

    /// Favourites are a part of a workspace's channel list.
    func canBeFavourite(_ channel: Channel) -> Bool {
        !channel.isDirectMessage && (channel.isMember || channel.kind == .open)
    }

    static func muteTitle(_ channel: Channel?) -> String {
        "\(channel?.isMuted == true ? "Unmute" : "Mute") \(channel?.isDirectMessage == true ? "Conversation" : "Channel")"
    }

    func canLeave(_ channel: Channel) -> Bool { channel.isMember && !channel.isDirectMessage && channel.kind != .open }

    static func leaveWarning(_ channel: Channel) -> String {
        channel.kind == .private
            ? "This channel is private. To come back, a member has to add you again."
            : "You can join it again at any time."
    }

    var canLeaveThread: Bool { thread.map { !mustJoin($0.id) && unmadeThreads[$0.id] == nil } == true }
}
