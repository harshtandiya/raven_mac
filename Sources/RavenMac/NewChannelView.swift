import RavenKit
import SwiftUI

/// The + beside a workspace's name.
struct NewChannelButton: View {
    let session: Session
    let workspace: String

    var body: some View {
        // The server says only on a try whether I may, so the button is always there.
        Button("New channel", systemImage: "plus") { session.openForm = .newChannel }
            .help("New channel")
            .popover(isPresented: session.isShowing(.newChannel)) {
                NewChannelView(session: session, workspace: workspace) { session.openForm = nil }
            }
            .onDisappear { session.isShowing(.newChannel).wrappedValue = false }
    }
}

/// What the form holds, and what becomes of it.
@Observable
final class NewChannelForm {
    var name = ""
    var kind = Channel.Kind.public
    var about = ""
    private(set) var isCreating = false
    /// What the server said when it refused.
    var failure: String?
    /// The popover is gone, so a late answer must not take the user anywhere.
    @ObservationIgnored var isClosed = false

    /// The name the channel gets.
    var channelName: String { Channel.serverName(name) }
    var canCreate: Bool { Channel.isAllowedName(channelName) && !isCreating }

    func create(in workspace: String, of session: Session, close: () -> Void) async {
        guard canCreate else { return }
        isCreating = true
        failure = nil
        defer { isCreating = false }
        do {
            let channel = try await session.client.createChannel(name, kind: kind, about: about, in: workspace)
            guard !session.isStopped else { return }
            // The live event may have brought it already, with all the server knows about it.
            if session.channels[channel.id] == nil { session.channels[channel.id] = channel }
            guard !isClosed else { return }
            close()
            session.go(to: channel.id)
        } catch {
            // The server's words for this one ("Not allowed via controller permission check") say nothing to a person.
            let text = if case RavenError.server(403, _) = error { "Only admins can create channels in this workspace." }
                else { error.userText }
            failure = text
            if isClosed { session.show(notice: "Couldn't create #\(channelName). \(text)") }
        }
    }
}

struct NewChannelView: View {
    let session: Session
    let workspace: String
    let close: () -> Void
    @ViewState private var form: NewChannelForm
    @FocusState private var isNameFocused: Bool

    init(session: Session, workspace: String, form: NewChannelForm = NewChannelForm(), close: @escaping () -> Void) {
        self.session = session
        self.workspace = workspace
        self.close = close
        _form = ViewState(initialValue: form)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New Channel").font(.headline).accessibilityAddTraits(.isHeader)
            Form {
                TextField("Name", text: $form.name).focused($isNameFocused)
                if !form.channelName.isEmpty {
                    if !Channel.isAllowedName(form.channelName) {
                        FormNote(text: "Use letters, numbers and hyphens, up to 50 characters.")
                    } else if form.channelName != form.name {
                        FormNote(text: "Will be created as \(form.channelName)")
                    }
                }
                Picker("Type", selection: $form.kind) {
                    Text("Public").tag(Channel.Kind.public)
                    Text("Private").tag(Channel.Kind.private)
                    Text("Open").tag(Channel.Kind.open)
                }
                .pickerStyle(.segmented)
                FormNote(text: meaning)
                TextField("Description", text: $form.about, prompt: Text("Optional"))
            }
            .formStyle(.columns)
            .textFieldStyle(.roundedBorder)
            .disabled(form.isCreating)
            FormFoot(failure: form.failure, isCreating: form.isCreating, canCreate: form.canCreate, cancel: close) {
                Task { await form.create(in: workspace, of: session, close: close) }
            }
        }
        // The column header's borderless icons must not reach in here.
        .buttonStyle(.automatic)
        .labelStyle(.titleAndIcon)
        .padding(16)
        .frame(width: 320)
        .onAppear { isNameFocused = true }
        .onDisappear { form.isClosed = true }
    }

    private var meaning: String {
        switch form.kind {
        case .public: "Anyone in the workspace can join it."
        case .private: "Only people who are added can see it."
        case .open: "Everyone in the workspace is a member."
        }
    }
}

/// A line under a field of a form in a popover.
struct FormNote: View {
    let text: String

    var body: some View {
        // The form's column lets a plain row run past its edge, unless the row is told to fill it and no more.
        Text(text).font(.caption).foregroundStyle(.secondary)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
    }
}

/// The foot of such a form: why the server refused, then Cancel and Create.
struct FormFoot: View {
    let failure: String?
    let isCreating: Bool
    let canCreate: Bool
    let cancel: () -> Void
    var title = "Create"
    /// What VoiceOver calls the spinner.
    var working = "Creating"
    var canCancel = true
    let create: () -> Void

    var body: some View {
        if let failure {
            Label(failure, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            Spacer()
            if isCreating { ProgressView().controlSize(.small).accessibilityLabel(working) }
            Button("Cancel", role: .cancel, action: cancel).keyboardShortcut(.cancelAction).disabled(!canCancel)
            Button(action: create) { Text(title).buttonInk(isEnabled: canCreate) }
                .buttonStyle(.borderedProminent)
                .tint(canCreate ? Theme.button : Theme.fill)
                .keyboardShortcut(.defaultAction)
                .disabled(!canCreate)
        }
    }
}
