import RavenKit
import SwiftUI

/// Forward Message: a sheet on the window.
struct ForwardSheet: View {
    let session: Session
    let form: ForwardForm
    @FocusState private var isSearchFocused: Bool

    var body: some View {
        @Bindable var form = form
        VStack(alignment: .leading, spacing: 12) {
            Text("Forward Message").font(.headline).accessibilityAddTraits(.isHeader)
            quote
            TextField("Search channels and people", text: $form.query)
                .textFieldStyle(.roundedBorder)
                .focused($isSearchFocused)
                .disabled(form.isSending)
            if !form.chosen.isEmpty {
                PickTokens(items: form.chosen, name: session.title(of:), remove: form.toggle).disabled(form.isSending)
            }
            destinations
            FormFoot(
                failure: form.failure, isCreating: form.isSending, canCreate: form.canForward,
                cancel: { session.forwardForm = nil }, title: "Forward", working: "Forwarding", canCancel: !form.isSending
            ) {
                Task { await form.forward(in: session) }
            }
        }
        .padding(20)
        .frame(width: 440)
        .interactiveDismissDisabled(form.isSending)
        .onAppear { isSearchFocused = true }
    }

    private var quote: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 1.5).fill(Theme.border).frame(width: 3)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: session.name(of: form.message.authorID)).fontWeight(.medium).lineLimit(1)
                Text(verbatim: previewText(form.message)).foregroundStyle(.secondary).lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private var destinations: some View {
        let list = session.forwardDestinations(form.query)
        let chosen = Set(form.chosen.map(\.id))
        return PickList(items: list, isChosen: { chosen.contains($0.id) }, toggle: form.toggle) { destination in
            ChannelIcon(session: session, channel: destination, size: 20)
            Text(verbatim: session.title(of: destination)).lineLimit(1)
            if let workspace = destination.workspace, !destination.isDirectMessage {
                Text(verbatim: workspace).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .frame(height: 260)
        .overlay {
            if list.isEmpty { ContentUnavailableView.search(text: form.query) }
        }
        .disabled(form.isSending)
    }
}

/// What is chosen stays in view while the search changes. A click takes it out again.
struct PickTokens<Item: Identifiable>: View {
    let items: [Item]
    let name: (Item) -> String
    let remove: (Item) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(items) { item in
                    let name = name(item)
                    Button {
                        remove(item)
                    } label: {
                        HStack(spacing: 4) {
                            Text(verbatim: name).lineLimit(1).truncationMode(.tail)
                            Image(systemName: "xmark").imageScale(.small).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: 180)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Remove \(name)")
                    .accessibilityLabel("Remove \(name)")
                }
            }
        }
        .scrollIndicators(.never)
    }
}

/// A list of rows with check marks, for choosing several.
struct PickList<Item: Identifiable, Row: View>: View {
    let items: [Item]
    let isChosen: (Item) -> Bool
    let toggle: (Item) -> Void
    @ViewBuilder let row: (Item) -> Row

    var body: some View {
        List(items) { item in
            Toggle(isOn: Binding { isChosen(item) } set: { _ in toggle(item) }) {
                HStack(spacing: 8) {
                    row(item)
                    Spacer(minLength: 0)
                }
                .padding(.leading, 4)
                .contentShape(.rect)
            }
            .toggleStyle(.checkbox)
            .listRowSeparator(.hidden)
        }
        .listStyle(.bordered)
    }
}
