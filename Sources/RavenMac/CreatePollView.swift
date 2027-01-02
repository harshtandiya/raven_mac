import RavenKit
import SwiftUI

/// What the Create Poll form holds, and what becomes of it.
@Observable
final class CreatePollForm {
    struct OptionEntry: Identifiable, Equatable {
        let id = UUID()
        var text = ""
    }

    var question = ""
    var options: [OptionEntry] = [OptionEntry(), OptionEntry()]
    var isMultiChoice = false
    var isAnonymous = false
    private(set) var isCreating = false
    var failure: String?
    @ObservationIgnored var isClosed = false

    var issue: Poll.FormIssue? {
        Poll.formIssue(question: question, options: options.map(\.text))
    }

    var canCreate: Bool { issue == nil && !isCreating }

    func addOption() {
        options.append(OptionEntry())
    }

    func removeOption(id: UUID) {
        guard options.count > 2 else { return }
        options.removeAll { $0.id == id }
    }

    func create(in channelID: String, of session: Session, close: () -> Void) async {
        guard canCreate else { return }
        isCreating = true
        failure = nil
        defer { isCreating = false }
        let isNewThread = session.unmadeThreads[channelID] != nil
        defer { if isNewThread, !session.isStopped, session.unmadeThreads[channelID] == nil { session.load(channelID) } }
        do {
            try await session.makeThread(channelID)
            _ = try await session.client.createPoll(
                channelID: channelID,
                question: question,
                options: options.map(\.text),
                isMultiChoice: isMultiChoice,
                isAnonymous: isAnonymous
            )
            guard !session.isStopped else { return }
            session.keptUnread.remove(channelID)
            guard !isClosed else { return }
            close()
        } catch {
            let text = error.userText
            failure = text
            if isClosed { session.show(notice: "Couldn't create poll. \(text)") }
        }
    }
}

struct CreatePollView: View {
    let session: Session
    let channelID: String
    let close: () -> Void
    @ViewState private var form: CreatePollForm
    @FocusState private var isQuestionFocused: Bool
    @ViewState private var rowsHeight: CGFloat = 62

    init(session: Session, channelID: String, form: CreatePollForm = CreatePollForm(), close: @escaping () -> Void) {
        self.session = session
        self.channelID = channelID
        self.close = close
        _form = ViewState(initialValue: form)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Create Poll").font(.headline).accessibilityAddTraits(.isHeader)

            VStack(alignment: .leading, spacing: 4) {
                Text("Question").font(.subheadline.weight(.medium))
                TextField("Question", text: $form.question, prompt: Text("Ask a question"), axis: .vertical)
                    .lineLimit(1...4)
                    .textFieldStyle(.roundedBorder)
                    .focused($isQuestionFocused)
                    .labelsHidden()
                    .disabled(form.isCreating)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Options").font(.subheadline.weight(.medium))
                // As tall as its rows, up to six of them. A flexible height would leave gaps around them.
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 6) {
                            ForEach(Array($form.options.enumerated()), id: \.element.id) { index, $entry in
                                HStack(spacing: 6) {
                                    TextField("Option \(index + 1)", text: $entry.text, prompt: Text("Option \(index + 1)"))
                                        .textFieldStyle(.roundedBorder)
                                        .labelsHidden()
                                    if form.options.count > 2 {
                                        Button("Remove option \(index + 1)", systemImage: "minus.circle") {
                                            form.removeOption(id: entry.id)
                                        }
                                        .labelStyle(.iconOnly)
                                        .buttonStyle(.borderless)
                                        .foregroundStyle(.secondary)
                                        .help("Remove option")
                                    }
                                }
                            }
                        }
                        // Room for the focus ring, which the scroll view would cut.
                        .padding(.horizontal, 3)
                        .padding(.vertical, 2)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { rowsHeight = $0 }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(height: min(rowsHeight, 210))
                    .padding(.horizontal, -3)
                    // A new option must not arrive below the fold.
                    .onChange(of: form.options.count) { old, new in
                        if new > old, let last = form.options.last?.id { proxy.scrollTo(last, anchor: .bottom) }
                    }
                }
                .disabled(form.isCreating)

                HStack {
                    Button("Add Option", systemImage: "plus") { form.addOption() }
                        .controlSize(.small)
                        .disabled(form.isCreating)
                    Spacer()
                    if let hint = validationHint {
                        Text(hint).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Allow multiple choices")
                    Spacer()
                    Toggle("Allow multiple choices", isOn: $form.isMultiChoice).labelsHidden()
                }
                HStack {
                    Text("Anonymous")
                    Spacer()
                    Toggle("Anonymous", isOn: $form.isAnonymous).labelsHidden()
                }
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .disabled(form.isCreating)

            if let failure = form.failure {
                Label(failure, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            buttons
        }
        .buttonStyle(.automatic)
        .labelStyle(.titleAndIcon)
        .padding(16)
        .frame(width: 340)
        .onAppear { isQuestionFocused = true }
        .onDisappear { form.isClosed = true }
    }

    private var validationHint: String? {
        let hasAnyText = !form.question.isEmpty || form.options.contains { !$0.text.isEmpty }
        guard hasAnyText else { return nil }
        return switch form.issue {
        case .duplicateOptions: "Options must be different."
        case .tooFewOptions: "Add at least two options."
        case .emptyQuestion: form.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !form.question.isEmpty ? "Enter a question." : nil
        case nil: nil
        }
    }

    private var buttons: some View {
        HStack {
            Spacer()
            if form.isCreating { ProgressView().controlSize(.small).accessibilityLabel("Creating") }
            Button("Cancel", role: .cancel, action: close).keyboardShortcut(.cancelAction)
            Button {
                Task { await form.create(in: channelID, of: session, close: close) }
            } label: {
                Text("Create").buttonInk(isEnabled: form.canCreate)
            }
            .buttonStyle(.borderedProminent)
            .tint(form.canCreate ? Theme.button : Theme.fill)
            .keyboardShortcut(.defaultAction)
            .disabled(!form.canCreate)
        }
    }
}
