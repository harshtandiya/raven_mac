import RavenKit
import SwiftUI

/// The + above my avatar. Only there for who may make a workspace.
struct NewWorkspaceButton: View {
    let session: Session
    @ViewState private var isHovered = false

    var body: some View {
        Button { session.openForm = .newWorkspace } label: {
            Label("New workspace", systemImage: "plus")
                .labelStyle(.iconOnly)
                .font(.system(size: 17))
                .foregroundStyle(.secondary)
                .frame(width: 32, height: 32)
                .background(.quaternary.opacity(isHovered ? 1 : 0), in: .rect(cornerRadius: 8, style: .continuous))
                .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .onHover { isHovered = $0 }
        // A list longer than its room ends right above.
        .padding(.top, 6)
        .help("New workspace")
        .popover(isPresented: session.isShowing(.newWorkspace), arrowEdge: .trailing) {
            NewWorkspaceView(session: session) { session.openForm = nil }
        }
    }
}

/// What the form holds, and what becomes of it.
@Observable
final class NewWorkspaceForm {
    var name = ""
    /// Public or private.
    var kind = Channel.Kind.public
    var about = ""
    private(set) var isCreating = false
    /// What the server said when it refused.
    var failure: String?
    /// The popover is gone, so a late answer must not take the user anywhere.
    @ObservationIgnored var isClosed = false

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    var canCreate: Bool { !trimmedName.isEmpty && !isCreating }

    func create(in session: Session, close: () -> Void) async {
        guard canCreate else { return }
        isCreating = true
        failure = nil
        defer { isCreating = false }
        do {
            let workspace = try await session.client.createWorkspace(trimmedName, kind: kind, about: about)
            guard !session.isStopped else { return }
            await session.add(workspace)
            guard !session.isStopped, !isClosed else { return }
            close()
            session.show(.workspace(workspace.id))
        } catch {
            let text = if case RavenError.server(403, _) = error { "Only Raven admins can create workspaces." }
                else { error.userText }
            failure = text
            if isClosed { session.show(notice: "Couldn't create \(trimmedName). \(text)") }
        }
    }
}

struct NewWorkspaceView: View {
    let session: Session
    let close: () -> Void
    @ViewState private var form: NewWorkspaceForm
    @FocusState private var isNameFocused: Bool

    init(session: Session, form: NewWorkspaceForm = NewWorkspaceForm(), close: @escaping () -> Void) {
        self.session = session
        self.close = close
        _form = ViewState(initialValue: form)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New Workspace").font(.headline).accessibilityAddTraits(.isHeader)
            Form {
                TextField("Name", text: $form.name).focused($isNameFocused)
                Picker("Type", selection: $form.kind) {
                    Text("Public").tag(Channel.Kind.public)
                    Text("Private").tag(Channel.Kind.private)
                }
                .pickerStyle(.segmented)
                FormNote(text: form.kind == .public ? "Anyone can find and join it." : "Only people who are invited can see it.")
                TextField("Description", text: $form.about, prompt: Text("Optional"))
            }
            .formStyle(.columns)
            .textFieldStyle(.roundedBorder)
            .disabled(form.isCreating)
            FormFoot(failure: form.failure, isCreating: form.isCreating, canCreate: form.canCreate, cancel: close) {
                Task { await form.create(in: session, close: close) }
            }
        }
        .padding(16)
        .frame(width: 320)
        .onAppear { isNameFocused = true }
        .onDisappear { form.isClosed = true }
    }
}
