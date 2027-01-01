import Foundation
import RavenKit

extension Session {
    /// Cached search index rebuilt only when `users` or `channels` change.
    var mentionIndex: MentionIndex {
        if let cachedMentionIndex { return cachedMentionIndex }
        let index = MentionIndex(users: Array(users.values), currentUserID: me.id, channels: Array(channels.values))
        cachedMentionIndex = index
        return index
    }

    func workspaceDisplayName(for id: String?) -> String? {
        guard let id, !id.isEmpty else { return nil }
        return workspaces.first { $0.id == id }?.name
            ?? joinableWorkspaces.first { $0.id == id }?.name
            ?? id
    }

    /// Channel whose member list a draft's `@mentions` are checked against.
    /// Matches Raven web (`ChatInput.tsx`):
    /// - DMs and threads inside DMs return `nil` (no warning banner).
    /// - A thread in a channel compares against the parent channel's members.
    func mentionMemberChannelID(for conversationID: String) -> (channelID: String, isThread: Bool)? {
        if let channel = channels[conversationID] {
            return channel.isDirectMessage ? nil : (conversationID, false)
        }
        guard let parentID = parentID(ofThread: conversationID),
              let parent = channels[parentID],
              !parent.isDirectMessage
        else { return nil }
        return (parentID, true)
    }

    /// Mentioned user IDs in `draft` (deduplicated, order preserved, excluding me).
    func mentionedUserIDs(in channelID: String) -> [String] {
        guard let mentions = drafts[channelID]?.mentions, !mentions.isEmpty else { return [] }
        var seen: Set<String> = []
        var ids: [String] = []
        for mention in mentions where mention.kind == .user && mention.id != me.id {
            if seen.insert(mention.id).inserted {
                ids.append(mention.id)
            }
        }
        return ids
    }

    /// Fetches member IDs lazily once a mention appears in the draft.
    func ensureMembersLoadedForMentions(in conversationID: String) {
        guard !mentionedUserIDs(in: conversationID).isEmpty,
              let target = mentionMemberChannelID(for: conversationID)
        else { return }
        loadMembers(target.channelID)
    }

    /// Quiet warning line above the composer when mentioned people are not in the channel.
    /// Returns `nil` for DMs, when there are no mentions, while membership is unknown/loading,
    /// or when every mentioned person is a member.
    func nonMemberWarning(in conversationID: String) -> String? {
        let mentioned = mentionedUserIDs(in: conversationID)
        guard !mentioned.isEmpty,
              let target = mentionMemberChannelID(for: conversationID),
              let members = memberIDs[target.channelID],
              !members.isEmpty
        else { return nil }

        let memberSet = Set(members)
        let outsiders = mentioned.filter { !memberSet.contains($0) }
        guard !outsiders.isEmpty else { return nil }

        let names = outsiders.map { users[$0]?.fullName.isEmpty == false ? users[$0]!.fullName : $0 }
        let formatted = formatNameList(names)
        if target.isThread {
            return switch outsiders.count {
            case 1: "\(formatted) isn't in this channel and won't be added to this thread."
            case 2, 3: "\(formatted) aren't in this channel and won't be added to this thread."
            default: "The following people aren't in this channel and won't be added to this thread: \(names.joined(separator: ", "))"
            }
        } else {
            return switch outsiders.count {
            case 1: "\(formatted) isn't in this channel."
            case 2, 3: "\(formatted) aren't in this channel."
            default: "The following people aren't in this channel: \(names.joined(separator: ", "))"
            }
        }
    }

    private func formatNameList(_ names: [String]) -> String {
        switch names.count {
        case 0: ""
        case 1: names[0]
        case 2: "\(names[0]) and \(names[1])"
        default: names.dropLast().joined(separator: ", ") + " and " + names.last!
        }
    }
}
