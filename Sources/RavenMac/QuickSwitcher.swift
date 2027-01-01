import RavenKit
import SwiftUI

/// Finds a channel or person by name. The text field keeps the focus, and the arrows move the list's selection.
struct QuickSwitcher: View {
    let session: Session
    @ViewState var query = ""
    @ViewState private var selection: String?
    @FocusState private var isFieldFocused: Bool

    private var results: [Channel] {
        let candidates = session.channels.values.filter { !query.isEmpty || $0.id != session.selectedID }
        return Array(ChatLogic.rank(query, Array(candidates), unread: session.unread, name: session.title(of:)).prefix(50))
    }

    /// Read where it is used: `onSubmit` keeps the closure of an earlier pass, so a captured value goes stale.
    private var selected: String? { selection ?? results.first?.id }

    var body: some View {
        let results = results
        VStack(spacing: 0) {
            TextField("Go to channel or person", text: $query)
                .textFieldStyle(.roundedBorder)
                .controlSize(.large)
                .focused($isFieldFocused)
                .onSubmit {
                    if let selected { open(selected) }
                    else if !trimmedQuery.isEmpty { searchMessages() }
                }
                .onKeyPress(.upArrow) { move(-1) }
                .onKeyPress(.downArrow) { move(1) }
                .padding(12)
            ScrollViewReader { proxy in
                List(results, selection: Binding { selected } set: { selection = $0 }) { channel in
                    // As in column 2. A separator would start under an avatar in one row and under an icon in the next.
                    row(channel).listRowSeparator(.hidden)
                }
                .onChange(of: selection) { if let selection { proxy.scrollTo(selection) } }
            }
            .overlay {
                if results.isEmpty {
                    if trimmedQuery.isEmpty {
                        ContentUnavailableView("No Matches", systemImage: "magnifyingglass")
                    } else {
                        List {
                            Button(action: searchMessages) {
                                HStack(spacing: 8) {
                                    Image(systemName: "magnifyingglass")
                                        .foregroundStyle(.secondary)
                                        .frame(width: 22)
                                    Text(verbatim: "Search messages for \"\(trimmedQuery)\"")
                                        .lineLimit(1)
                                    Spacer()
                                }
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .listRowSeparator(.hidden)
                        }
                    }
                }
            }
        }
        .frame(width: 460)
        .frame(minHeight: 100, idealHeight: 400, maxHeight: 400)
        .defaultFocus($isFieldFocused, true)
        .onAppear { isFieldFocused = true }
        .onExitCommand { session.isSwitcherShown = false }
        .onChange(of: query) { selection = nil }
    }

    private func row(_ channel: Channel) -> some View {
        HStack(spacing: 8) {
            ChannelIcon(session: session, channel: channel, size: 22)
            Text(session.title(of: channel)).lineLimit(1)
            if let workspace = channel.workspace, !channel.isDirectMessage {
                Text(workspace).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
        }
        .contentShape(.rect)
        .onTapGesture { open(channel.id) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .badge(channel.isMuted ? nil : session.unread[channel.id].map { Text("\($0) unread") })
    }

    private func move(_ step: Int) -> KeyPress.Result {
        // While an input method composes, the arrows belong to it.
        if (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true { return .ignored }
        let results = results
        if let index = results.firstIndex(where: { $0.id == selected }) {
            selection = results[min(max(index + step, 0), results.count - 1)].id
        }
        return .handled
    }

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func open(_ id: String) {
        session.isSwitcherShown = false
        session.open(id)
    }

    private func searchMessages() {
        let text = trimmedQuery
        session.isSwitcherShown = false
        session.openSearch(query: text)
    }
}
