import RavenKit
import SwiftUI

struct PollCard: View {
    let message: Message
    let state: PollState?
    let notice: String?
    let isBusy: Bool
    let canVote: Bool
    let users: [String: User]
    let timeZone: TimeZone
    let load: (String) async throws -> Data
    let onVote: ([String]) -> Void
    let onRetry: () -> Void
    let onDismissNotice: () -> Void

    @ViewState private var selectedIDs: Set<String> = []
    /// Tracks whether this card was previously loaded with a different option set, clearing stale local ticks.
    @ViewState private var selectionPollID: String?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        VStack(alignment: .leading, spacing: 10) {
            switch state {
            case nil, .loading:
                loadingBody
            case .failed(let reason):
                failedBody(reason)
            case .loaded(let poll):
                loadedBody(poll)
            }
            if let notice, !notice.isEmpty {
                noticeRow(notice)
            }
        }
        .padding(14)
        .frame(maxWidth: 384, alignment: .leading)
        .background(Theme.card, in: shape)
        .overlay { shape.strokeBorder(Theme.border).allowsHitTesting(false) }
        .onChange(of: message.id) {
            selectionPollID = state?.poll?.id
            selectedIDs = []
        }
        .onChange(of: state?.poll?.id) {
            let newID = state?.poll?.id
            if selectionPollID != newID {
                selectionPollID = newID
                selectedIDs = []
            }
        }
        // Only clear ticks once the vote is confirmed, so a refused multi-choice vote keeps the user's picks.
        .onChange(of: isBusy) {
            if !isBusy, state?.poll?.hasVoted == true { selectedIDs = [] }
            if !isBusy, state?.poll?.isMultiChoice == false, state?.poll?.hasVoted == false { selectedIDs = [] }
        }
        .onChange(of: notice) {
            if notice != nil, state?.poll?.isMultiChoice == false, state?.poll?.hasVoted == false { selectedIDs = [] }
        }
    }

    // MARK: Loading & Failed

    private var loadingBody: some View {
        let parsed = Poll.parseContent(message.plainText)
        let question = parsed.question.isEmpty ? "Poll" : parsed.question
        return VStack(alignment: .leading, spacing: 10) {
            Text(question)
                .font(.system(size: 14, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(parsed.options.enumerated()), id: \.offset) { _, option in
                    Text(option)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .background(Theme.fill, in: .rect(cornerRadius: 8, style: .continuous))
                }
            }
            Text("Loading…")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(minHeight: 22, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(question), loading poll")
    }

    private func failedBody(_ reason: String) -> some View {
        let parsed = Poll.parseContent(message.plainText)
        let question = parsed.question.isEmpty ? "Poll" : parsed.question
        return VStack(alignment: .leading, spacing: 8) {
            Text(question)
                .font(.system(size: 14, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
            Label(reason, systemImage: "exclamationmark.triangle")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Try Again", action: onRetry)
                .controlSize(.small)
        }
    }

    // MARK: Loaded

    private func loadedBody(_ poll: Poll) -> some View {
        let showResults = poll.hasVoted || poll.isClosed || !canVote
        return VStack(alignment: .leading, spacing: 10) {
            Text(poll.question.isEmpty ? "Poll" : poll.question)
                .font(.system(size: 14, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            if showResults {
                resultsList(poll)
                footer(poll, showVoteButton: false)
            } else if poll.isMultiChoice {
                multiChoiceList(poll)
                footer(poll, showVoteButton: true)
            } else {
                singleChoiceList(poll)
                footer(poll, showVoteButton: false)
            }
        }
    }

    private func singleChoiceList(_ poll: Poll) -> some View {
        let binding = Binding<String?>(
            get: { selectedIDs.first },
            set: { newID in
                guard !isBusy, selectedIDs.isEmpty, let newID else { return }
                selectedIDs = [newID]
                onVote([newID])
            }
        )
        return Picker(poll.question, selection: binding) {
            ForEach(poll.options) { option in
                Text(option.text)
                    .font(.system(size: 13))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                    .tag(Optional(option.id))
            }
        }
        .pickerStyle(.radioGroup)
        .labelsHidden()
        .disabled(isBusy)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func multiChoiceList(_ poll: Poll) -> some View {
        let atLimit = poll.maxChoices.map { selectedIDs.count >= $0 } ?? false
        return VStack(alignment: .leading, spacing: 6) {
            ForEach(poll.options) { option in
                let isSelected = selectedIDs.contains(option.id)
                let binding = Binding<Bool>(
                    get: { isSelected },
                    set: { isOn in
                        guard !isBusy else { return }
                        if isOn {
                            if let limit = poll.maxChoices, selectedIDs.count >= limit { return }
                            selectedIDs.insert(option.id)
                        } else {
                            selectedIDs.remove(option.id)
                        }
                    }
                )
                Toggle(isOn: binding) {
                    Text(option.text)
                        .font(.system(size: 13))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.checkbox)
                .disabled(isBusy || (!isSelected && atLimit))
                .frame(minHeight: 30, alignment: .leading)
            }
        }
    }

    private func resultsList(_ poll: Poll) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(poll.options) { option in
                resultBar(option, in: poll)
            }
        }
    }

    private func resultBar(_ option: PollOption, in poll: Poll) -> some View {
        let isMine = poll.myVoteIDs.contains(option.id)
        let share = poll.share(of: option)
        let percent = poll.percent(of: option)
        let voters = poll.voters(for: option.id)
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let trackColor = isMine ? Theme.ownFill : Theme.fill
        let fillColor = isMine ? Theme.ownInk.opacity(0.22) : Theme.border

        return HStack(spacing: 8) {
            HStack(spacing: 5) {
                Text(option.text)
                    .font(.system(size: 13, weight: isMine ? .medium : .regular))
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
                if isMine {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.ownInk)
                        .accessibilityHidden(true)
                }
            }
            Spacer(minLength: 8)
            Text("\(Self.voteWord(option.votes)) · \(percent)%")
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .fixedSize()
            if !poll.isAnonymous && !voters.isEmpty {
                AvatarStack(
                    users: voters.map { (user: users[$0], name: users[$0]?.fullName ?? $0) },
                    size: 20, limit: 4, ring: trackColor, load: load)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background {
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    trackColor
                    if share > 0 {
                        fillColor.frame(width: max(0, proxy.size.width * share))
                    }
                }
            }
            .clipShape(shape)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.resultAccessibilityLabel(option: option, percent: percent, isMine: isMine))
    }

    private func footer(_ poll: Poll, showVoteButton: Bool) -> some View {
        let meta = Self.metadata(for: poll, timeZone: timeZone)
        return HStack(spacing: 8) {
            Text(meta)
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if showVoteButton {
                let ordered = poll.options.map(\.id).filter { selectedIDs.contains($0) }
                let canSubmit = !ordered.isEmpty && !isBusy
                Button {
                    onVote(ordered)
                } label: {
                    Text("Vote").buttonInk(isEnabled: canSubmit)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .tint(canSubmit ? Theme.button : Theme.fill)
                .disabled(!canSubmit)
            }
        }
        .frame(minHeight: 22, alignment: .leading)
    }

    private func noticeRow(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .accessibilityHidden(true)
            Text(text)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("Dismiss", systemImage: "xmark.circle.fill", action: onDismissNotice)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
        }
        .font(.system(size: 12))
    }

    // MARK: Formatting

    static func voteWord(_ count: Int) -> String {
        "\(count.formatted(.number)) \(count == 1 ? "vote" : "votes")"
    }

    static func resultAccessibilityLabel(option: PollOption, percent: Int, isMine: Bool) -> String {
        "\(option.text), \(voteWord(option.votes)), \(percent) percent\(isMine ? ", your vote" : "")"
    }

    static func metadata(for poll: Poll, timeZone: TimeZone) -> String {
        var parts = [voteWord(poll.totalVotes)]
        if poll.isAnonymous { parts.append("Anonymous") }
        if poll.isMultiChoice {
            if let limit = poll.maxChoices {
                parts.append("Up to \(limit)")
            } else {
                parts.append("Multiple choice")
            }
        }
        if poll.isClosed {
            parts.append("Closed")
        } else if let rawEnd = poll.endDate, let end = ServerDate.parse(rawEnd, in: timeZone) {
            let formatted = end.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened))
            parts.append("Ends \(formatted)")
        }
        return parts.joined(separator: " · ")
    }
}
