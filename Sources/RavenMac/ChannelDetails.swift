import RavenKit
import SwiftUI

/// Channel Details: a sheet on the window.
struct ChannelDetailsSheet: View {
    let session: Session
    let form: ChannelDetailsForm

    var body: some View {
        // Gone for a moment while the sheet closes.
        if let channel = session.channels[form.channelID] { content(channel) }
    }

    private func content(_ channel: Channel) -> some View {
        @Bindable var form = form
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                ChannelIcon(session: session, channel: channel, size: 20)
                Text(verbatim: channel.name).font(.title3.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    .help(channel.name)
                    .accessibilityAddTraits(.isHeader)
            }
            .padding([.top, .horizontal], 20)
            Picker("Show", selection: $form.tab) {
                ForEach(ChannelDetailsTab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .glassSwitch()
            .labelsHidden()
            .controlSize(.large)
            .fixedSize()
            .padding(.vertical, 10)
            Group {
                switch form.tab {
                case .about: ChannelAbout(session: session, form: form, channel: channel)
                case .members: ChannelMembersTab(session: session, form: form, channel: channel)
                case .files: ChannelFiles(session: session, form: form)
                case .links: ChannelLinks(session: session, form: form)
                case .threads: ChannelThreads(session: session, form: form)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // The form has room of its own. A list's border would touch the line.
            .padding(.bottom, form.tab == .about ? 0 : 12)
            if let failure = form.failure {
                Label(failure, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
            }
            Divider()
            HStack {
                Spacer()
                if form.isClosing { ProgressView().controlSize(.small).accessibilityLabel("Working") }
                // Esc too.
                Button("Done") { session.channelDetails = nil }.keyboardShortcut(.cancelAction)
            }
            .padding(12)
        }
        .frame(minWidth: 480, idealWidth: 560, maxWidth: .infinity, minHeight: 420, idealHeight: 560, maxHeight: .infinity)
        .presentationSizing(.fitted)
        .onChange(of: form.tab) { form.failure = nil }
        .task { await form.refresh(in: session) }
        .confirmationDialog(
            title(channel), isPresented: Binding { form.confirm != nil } set: { if !$0 { form.confirm = nil } },
            presenting: form.confirm
        ) { confirm in
            Button(button(confirm), role: isDestructive(confirm) ? .destructive : nil) {
                Task { await form.perform(confirm, in: session) }
            }
        } message: { confirm in
            Text(warning(confirm, channel))
        }
    }

    private func title(_ channel: Channel) -> String {
        switch form.confirm {
        case .type(let kind): "Make “\(channel.name)” \(kind.rawValue.lowercased())?"
        case .archive: "Archive “\(channel.name)”?"
        case .delete: "Delete “\(channel.name)”?"
        case .leave: "Leave “\(channel.name)”?"
        case .remove(let userID): "Remove \(session.name(of: userID)) from “\(channel.name)”?"
        case nil: ""
        }
    }

    private func button(_ confirm: ChannelConfirm) -> String {
        switch confirm {
        case .type(let kind): "Make \(kind.rawValue)"
        case .archive: "Archive Channel"
        case .delete: "Delete Channel"
        case .leave: "Leave Channel"
        case .remove: "Remove"
        }
    }

    private func isDestructive(_ confirm: ChannelConfirm) -> Bool {
        switch confirm {
        case .type, .archive: false
        case .delete, .leave, .remove: true
        }
    }

    private func warning(_ confirm: ChannelConfirm, _ channel: Channel) -> String {
        switch confirm {
        case .type(.private): "Only members can find and read it."
        case .type(.public): "Anyone in the workspace can find, read and join it."
        case .type(.open): "Everyone in the workspace is a member."
        case .archive: "It leaves the channel list of everyone."
        case .delete: "This removes all messages in it for everyone and cannot be undone."
        case .leave: Session.leaveWarning(channel)
        case .remove: channel.kind == .private ? "They can't read it until someone adds them again." : "They can join again."
        }
    }
}

private struct ChannelAbout: View {
    let session: Session
    let form: ChannelDetailsForm
    let channel: Channel

    var body: some View {
        let mayManage = form.canManage(channel)
        Form {
            Section {
                if mayManage {
                    CommitField(title: "Name", prompt: "", value: channel.name, error: nil) { typed in
                        Task { await form.rename(typed, in: session) }
                    }
                    CommitField(
                        title: "Description", prompt: "None", value: channel.about ?? "", error: nil,
                        save: { typed in Task { await form.describe(typed, in: session) } },
                        // A long text on the server, not 140 characters as a name is.
                        limit: { $0 })
                    // One line, as in Settings: a long one is read under the pointer.
                    .help(channel.about ?? "")
                    // The change is asked about first, so the picker keeps what the channel is.
                    Picker("Type", selection: Binding { channel.kind } set: { form.confirm = .type($0) }) {
                        ForEach([Channel.Kind.public, .private, .open], id: \.self) { Text($0.rawValue).tag($0) }
                    }
                } else {
                    text("Name", channel.name)
                    text("Description", channel.about?.isEmpty == false ? channel.about! : "None")
                    text("Type", channel.kind.rawValue)
                }
                if let creator = channel.createdBy { text("Created by", session.name(of: creator)) }
            }
            if session.canLeave(channel) || mayManage {
                Section {
                    if session.canLeave(channel) { Button("Leave Channel…") { form.confirm = .leave } }
                    if mayManage {
                        Button("Archive Channel…") { form.confirm = .archive }
                        Button("Delete Channel…", role: .destructive) { form.confirm = .delete }
                    }
                }
                .disabled(form.isClosing)
            }
        }
        .formStyle(.grouped)
    }

    private func text(_ title: String, _ value: String) -> some View {
        LabeledContent(title) { Text(verbatim: value).textSelection(.enabled) }
    }
}
