import AppKit
import RavenKit
import SwiftUI

struct ComposerView: View {
    let session: Session
    let channelID: String
    /// The input with the keyboard. By channel, since this view outlives a switch.
    @ViewState private var focusedID: String?
    /// Non-nil while the Create Poll popover is open, pinned to the conversation that opened it.
    @ViewState private var pollChannelID: String?
    @ViewState private var insertAtCount = 0
    @ViewState private var mentionPopup = MentionPopupPresenter()
    @AppStorage(LocalSettings.returnKey, store: LocalSettings.store) private var returnAddsLine = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !session.mustJoin(channelID), let warning = session.nonMemberWarning(in: channelID) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(warning)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Theme.fill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            Group {
                if session.mustJoin(channelID) {
                    joinBar
                } else {
                    input
                }
            }
            .padding(10)
            .overlay { RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(focusedID == channelID ? Theme.focusBorder : Theme.border) }
        }
        .padding(.horizontal, 10)
        .padding(.top, 6)
        .padding(.bottom, 10)
        .onChange(of: session.mentionedUserIDs(in: channelID)) { _, _ in
            session.ensureMembersLoadedForMentions(in: channelID)
        }
        .onAppear {
            configurePopup()
            session.ensureMembersLoadedForMentions(in: channelID)
        }
        .onDisappear { mentionPopup.close() }
        .onChange(of: channelID) { _, newID in
            pollChannelID = nil
            mentionPopup.close()
            session.ensureMembersLoadedForMentions(in: newID)
        }
        .onChange(of: session.onlineIDs) { _, newIDs in
            mentionPopup.onlineIDs = newIDs
        }
    }

    private func configurePopup() {
        mentionPopup.onlineIDs = session.onlineIDs
        mentionPopup.loadData = session.client.data(at:)
    }

    private var input: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let message = session.drafts[channelID]?.replyTo {
                replyBanner(message)
                Divider()
            }
            if let files = session.drafts[channelID]?.files, !files.isEmpty {
                StagedFilesStrip(
                    files: files,
                    onRetry: { session.retryUpload($0, in: channelID) },
                    onRemove: { session.removeStagedFile($0, in: channelID) }
                )
            }
            ChatTextView(
                text: text,
                mentions: mentions,
                placeholder: placeholder,
                focus: session.composerFocus.id == channelID ? session.composerFocus.count : nil,
                insertAt: insertAtCount,
                channelID: channelID,
                currentUserID: session.me.id,
                mentionIndex: session.mentionIndex,
                workspaceName: session.workspaceDisplayName(for:),
                popup: mentionPopup,
                // Later: AppKit can say so in the middle of a view update.
                onFocus: {
                    session.lastComposerID = channelID
                    Task { focusedID = channelID }
                },
                onBlur: { Task { if focusedID == channelID { focusedID = nil } } },
                onPasteFiles: { session.stageFiles($0, in: channelID) },
                onPasteImage: { pasted in
                    switch pasted {
                    case .png(let data):
                        session.stageImageData(data, name: Session.screenshotFileName(), in: channelID)
                    case .image(let image):
                        session.stageImage(image, in: channelID)
                    }
                },
                isActive: { session.activeComposerID == channelID }, onCommand: handle
            )
            .id(channelID)
            .frame(minHeight: 22, alignment: .top)
            HStack(spacing: 10) {
                Button("Attach files", systemImage: "paperclip", action: pickFiles)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .frame(width: 24, height: 24)
                    .help("Attach files")
                    .accessibilityLabel("Attach files")
                Button("Mention someone", systemImage: "at", action: startMention)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .frame(width: 24, height: 24)
                    .help("Mention someone (@)")
                Button("Emoji & Symbols", systemImage: "face.smiling", action: pickEmoji)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .frame(width: 24, height: 24)
                    .help("Emoji & Symbols")
                Button("Create Poll", systemImage: "chart.bar.xaxis") { pollChannelID = channelID }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .frame(width: 24, height: 24)
                    .help("Create Poll")
                    .popover(isPresented: Binding(get: { pollChannelID != nil }, set: { if !$0 { pollChannelID = nil } })) {
                        if let target = pollChannelID {
                            CreatePollView(session: session, channelID: target) { pollChannelID = nil }
                        }
                    }
                Spacer(minLength: 0)
                Button {
                    mentionPopup.close()
                    session.send(in: channelID)
                } label: {
                    Label("Send", systemImage: "arrow.up")
                        .buttonInk(isEnabled: session.canSend(in: channelID))
                }
                .buttonStyle(.borderedProminent)
                // Disabled, AppKit only dims the tint: dimmed black is a heavy block that looks pressed.
                .tint(session.canSend(in: channelID) ? Theme.button : Theme.fill)
                .disabled(!session.canSend(in: channelID))
                .help(returnAddsLine ? "Send (⌘Return)" : "Send (Return)")
            }
        }
    }

    /// Opens the system file picker (multiple files allowed).
    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.resolvesAliases = true
        Task {
            let window = NSApp.keyWindow
            let answer = if let window { await panel.beginSheetModal(for: window) } else { await panel.begin() }
            guard answer == .OK, !panel.urls.isEmpty else { return }
            session.stageFiles(panel.urls, in: channelID)
            session.focusComposer(channelID)
        }
    }

    private func startMention() {
        configurePopup()
        insertAtCount += 1
    }

    /// The system's palette types into the view that has the focus.
    private func pickEmoji() {
        session.focusComposer(channelID)
        Task { NSApp.orderFrontCharacterPalette(nil) }
    }

    private var text: Binding<String> {
        Binding { session.drafts[channelID]?.text ?? "" } set: { session.drafts[channelID, default: .init()].text = $0 }
    }

    private var mentions: Binding<[Mention]> {
        Binding {
            session.drafts[channelID]?.mentions ?? []
        } set: { newValue in
            guard (session.drafts[channelID]?.mentions ?? []) != newValue else { return }
            session.drafts[channelID, default: .init()].mentions = newValue
        }
    }

    private var placeholder: String {
        if session.thread?.id == channelID { return "Reply in thread" }
        guard let channel = session.channels[channelID] else { return "Message" }
        return "Message \(channel.isDirectMessage ? "" : "#")\(session.title(of: channel))"
    }

    private func handle(_ command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.insertNewline):
            session.send(in: channelID)
        // The input method gets Esc first while text is being composed.
        case #selector(NSResponder.cancelOperation):
            if session.drafts[channelID]?.replyTo != nil {
                session.drafts[channelID]?.replyTo = nil
            } else if session.thread?.id == channelID, session.selectedID != nil {
                session.closeThread()
            }
        default:
            return false
        }
        return true
    }

    private func replyBanner(_ message: Message) -> some View {
        HStack(spacing: 8) {
            Capsule().fill(Theme.button).frame(width: 3)
            VStack(alignment: .leading, spacing: 1) {
                Text("Replying to \(session.name(of: message.authorID))").font(.callout.weight(.medium))
                Text(previewText(message))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Button("Cancel reply", systemImage: "xmark.circle.fill") { session.drafts[channelID]?.replyTo = nil }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Cancel reply (Esc)")
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var joinBar: some View {
        HStack {
            Text(session.channels[channelID].map { "You are not a member of #\($0.name)." } ?? "You are not in this thread.")
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Spacer()
            Button { session.join(channelID) } label: {
                Text("Join").buttonInk()
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.button)
        }
    }
}
