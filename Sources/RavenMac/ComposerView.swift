import AppKit
import RavenKit
import SwiftUI

struct ComposerView: View {
    let session: Session
    let channelID: String
    /// The input with the keyboard. By channel, since this view outlives a switch.
    @ViewState private var focusedID: String?
    @ViewState private var insertAtCount = 0
    @ViewState private var mentionPopup = MentionPopupPresenter()
    @AppStorage(LocalSettings.returnKey, store: LocalSettings.store) private var returnAddsLine = false
    @AppStorage(LocalSettings.formatBarKey, store: LocalSettings.store) private var showsFormatBar = false
    /// What the caret is in.
    @ViewState private var formats: Set<FormatCommand> = []
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appearsActive) private var appearsActive
    /// Too narrow for a voice note's row with the word on Send. `ViewThatFits` on the button alone gives it half the row.
    @ViewState private var isNarrowForTake = false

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
                .background(Theme.fill, in: RoundedRectangle(cornerRadius: Theme.composerRadius, style: .continuous))
            }
            ScheduledLine(session: session, channelID: channelID)
            VoiceProblemLine(session: session, channelID: channelID)
            Group {
                if session.mustJoin(channelID) {
                    joinBar
                } else {
                    input
                }
            }
            .padding(10)
            .overlay { RoundedRectangle(cornerRadius: Theme.composerRadius, style: .continuous).strokeBorder(focusedID == channelID ? Theme.focusBorder : Theme.border) }
        }
        .padding(Theme.composerInset)
        .modifier(VoiceComposer(session: session, channelID: channelID))
        // In the empty strip under the last message, so nothing moves when somebody starts to type.
        .overlay(alignment: .topLeading) {
            TypingLine(session: session, channelID: channelID)
                .alignmentGuide(.top) { $0[.bottom] - 4 }
        }
        .onChange(of: session.mentionedUserIDs(in: channelID)) { _, _ in
            session.ensureMembersLoadedForMentions(in: channelID)
        }
        .onAppear {
            configurePopup()
            session.ensureMembersLoadedForMentions(in: channelID)
        }
        .onDisappear { mentionPopup.close() }
        .onChange(of: channelID) { _, newID in
            mentionPopup.close()
            session.gifs.pickerID = nil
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
        let edit = session.edits[channelID]
        return VStack(alignment: .leading, spacing: 8) {
            if let edit {
                editBanner(edit)
                Divider()
            } else if let message = session.drafts[channelID]?.replyTo {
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
            if let staged = session.drafts[channelID]?.gif, let klipy = session.gifs.klipy {
                StagedGifPreview(gif: staged.gif, klipy: klipy) { session.removeStagedGif(in: channelID) }
            }
            if session.showsVoiceRow(in: channelID) {
                voiceRow
            } else {
                textAndTools(edit)
            }
        }
    }

    /// A take stands in the place of the text and its tools, exactly as high as a one-line draft with them.
    private var voiceRow: some View {
        ZStack {
            VStack(spacing: 8) {
                if showsFormatBar { FormatBar(session: session, channelID: channelID, active: []) }
                Color.clear.frame(height: 22)
                Color.clear.frame(height: 24)
                    .onGeometryChange(for: Bool.self) { $0.size.width < 360 } action: { isNarrowForTake = $0 }
            }
            .hidden()
            .accessibilityHidden(true)
            HStack(spacing: 8) {
                VoiceRow(session: session, channelID: channelID) { focused in
                    if focused {
                        session.lastComposerID = channelID
                        focusedID = channelID
                    } else if focusedID == channelID {
                        focusedID = nil
                    }
                }
                HStack(spacing: 4) {
                    sendButton(isEnabled: session.canSendVoice(in: channelID), isArrowOnly: isNarrowForTake) { session.sendTake(in: channelID) }
                    sendOptions
                }
            }
            .id(channelID)
        }
    }

    private func textAndTools(_ edit: Session.EditTarget?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if showsFormatBar {
                FormatBar(session: session, channelID: channelID, active: formats)
            }
            ChatTextView(
                text: text,
                mentions: mentions,
                placeholder: edit != nil ? "Edit message" : placeholder,
                focus: session.composerFocus.id == channelID ? session.composerFocus.count : nil,
                insertAt: insertAtCount,
                editResetToken: session.editTokens[channelID] ?? 0,
                channelID: channelID,
                currentUserID: session.me.id,
                mentionIndex: session.mentionIndex,
                workspaceName: session.workspaceDisplayName(for:),
                popup: mentionPopup,
                onFormats: showsFormatBar ? { if formats != $0 { formats = $0 } } : nil,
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
            HStack(spacing: 4) {
                Button("Attach files", systemImage: "paperclip", action: pickFiles)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .frame(width: 24, height: 24)
                    .disabled(!session.takesFiles(in: channelID))
                    .help(edit == nil ? "Attach files" : "Files can't be added while you edit a message")
                    .accessibilityLabel("Attach files")
                Button("Formatting", systemImage: "textformat") { showsFormatBar.toggle() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .frame(width: 24, height: 24)
                    .help(showsFormatBar ? "Hide formatting" : "Show formatting")
                    .accessibilityLabel(showsFormatBar ? "Hide formatting" : "Show formatting")
                    .popover(isPresented: Binding(
                        get: { session.formatting.linkChannelID == channelID },
                        set: { if !$0, session.formatting.linkChannelID == channelID { session.formatting.linkChannelID = nil } }
                    )) {
                        LinkForm(session: session)
                    }
                Button("Mention someone", systemImage: "at", action: startMention)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .frame(width: 24, height: 24)
                    .help("Mention someone (@)")
                Button("Emoji & Symbols", systemImage: colorScheme.outlineFace, action: pickEmoji)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .frame(width: 24, height: 24)
                    .help("Emoji & Symbols")
                if session.offersGifs(in: channelID), let klipy = session.gifs.klipy {
                    gifButton(klipy)
                }
                Button("Create Poll", systemImage: "chart.bar") { session.pollFormChannelID = channelID }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .frame(width: 24, height: 24)
                    .help("Create Poll")
                    .popover(isPresented: Binding(
                        get: { session.pollFormChannelID == channelID },
                        set: { if !$0, session.pollFormChannelID == channelID { session.pollFormChannelID = nil } }
                    )) {
                        CreatePollView(session: session, channelID: channelID) { session.pollFormChannelID = nil }
                    }
                Button("Record a voice note", systemImage: "mic") {
                    mentionPopup.close()
                    session.startVoice(in: channelID)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .frame(width: 24, height: 24)
                .disabled(!VoiceControl.canRecord(session, channelID) || edit != nil)
                .help("Record a voice note")
                Spacer(minLength: 0)
                if edit != nil {
                    Button {
                        mentionPopup.close()
                        session.saveEdit(in: channelID)
                    } label: {
                        Label("Save", systemImage: "checkmark")
                            .buttonInk(isEnabled: session.canSaveEdit(in: channelID))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(session.canSaveEdit(in: channelID) ? Theme.button : Theme.fill)
                    .disabled(!session.canSaveEdit(in: channelID))
                    .help(returnAddsLine ? "Save (⌘Return)" : "Save (Return)")
                } else {
                    sendButton(isEnabled: session.canSend(in: channelID)) {
                        mentionPopup.close()
                        session.send(in: channelID)
                    }
                    sendOptions
                }
            }
            // The first icon, not the empty part of its button, lines up with the text.
            .padding(.leading, -5)
        }
    }

    private func sendButton(isEnabled: Bool, isArrowOnly: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            // Only the arrow where the pane is too narrow for the word.
            ViewThatFits(in: .horizontal) {
                if !isArrowOnly { Label("Send", systemImage: "arrow.up") }
                Label("Send", systemImage: "arrow.up").labelStyle(.iconOnly)
            }
            .buttonInk(isEnabled: isEnabled)
        }
        .buttonStyle(.borderedProminent)
        // Disabled, AppKit only dims the tint: dimmed black is a heavy block that looks pressed.
        .tint(isEnabled ? Theme.button : Theme.fill)
        .disabled(!isEnabled)
        .help(returnAddsLine && !session.hasVoiceTake(in: channelID) ? "Send (⌘Return)" : "Send (Return)")
    }

    /// The second part of Send: a chevron beside it.
    private var sendOptions: some View {
        let isTake = session.showsVoiceRow(in: channelID)
        let isEnabled = isTake ? session.canSendVoice(in: channelID) : session.canSend(in: channelID)
        return Menu {
            Button("Send Without Notification") {
                if isTake { session.sendTake(in: channelID, silently: true) } else { session.send(in: channelID, silently: true) }
            }
            Divider()
            Menu("Send Later") { SendLaterItems(session: session, channelID: channelID) }
                .disabled(isTake || !session.canSchedule(in: channelID))
        } label: {
            // Send's fill, drawn here: `.tint` does not reach a menu, which stayed a faint gray.
            // A plain button fades a disabled label itself, so a window behind must not dim it twice.
            Image(nsImage: sendChevron).buttonInk(isEnabled: isEnabled || !appearsActive)
                .frame(width: 34, height: 24)
                .background(sendFill(isEnabled), in: .rect(cornerRadius: 6))
                .contentShape(.rect)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        // Close to Send: one control in two parts.
        .padding(.leading, -2)
        .disabled(!isEnabled)
        .help("Send options")
        .accessibilityLabel("Send options")
    }

    /// As AppKit fills Send: in a window behind it is pale whatever the tint says.
    private func sendFill(_ isEnabled: Bool) -> Color {
        appearsActive ? (isEnabled ? Theme.button : Theme.fill) : .primary.opacity(0.09)
    }

    /// Opens the system file picker (multiple files allowed).
    func pickFiles() {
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

    private func gifButton(_ klipy: KlipyClient) -> some View {
        Button {
            mentionPopup.close()
            session.gifs.pickerID = channelID
        } label: {
            Text("GIF").font(.system(size: 11, weight: .bold)).frame(width: 24, height: 24).contentShape(.rect)
        }
        .buttonStyle(.borderless)
        .help("GIF")
        .accessibilityLabel("GIF")
        // Hidden while a message is edited: the picker does not come back by itself after.
        .onDisappear { if session.gifs.pickerID == channelID { session.gifs.pickerID = nil } }
        .popover(isPresented: Binding(get: { session.gifs.pickerID == channelID }, set: { if !$0 { session.gifs.pickerID = nil } })) {
            GifPicker(search: GifSearch(klipy: klipy, state: session.gifs)) { gif, query in
                session.gifs.pickerID = nil
                session.stageGif(gif, query: query, in: channelID)
            } onClose: {
                session.gifs.pickerID = nil
                session.focusComposer(channelID)
            }
        }
    }

    private var text: Binding<String> {
        Binding { session.drafts[channelID]?.text ?? "" } set: {
            session.drafts[channelID, default: .init()].text = $0
            session.noteTyping($0, in: channelID)
        }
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
            if session.edits[channelID] != nil {
                session.saveEdit(in: channelID)
            } else {
                session.send(in: channelID)
            }
        case #selector(InputTextView.sendSilently(_:)):
            // While editing there is nothing to send: it saves, as ⌘Return does.
            if session.edits[channelID] != nil {
                session.saveEdit(in: channelID)
            } else {
                session.send(in: channelID, silently: true)
            }
        case #selector(NSResponder.moveUp(_:)):
            return session.editLastMessage(in: channelID)
        case #selector(NSResponder.deleteBackward(_:)):
            // In an empty composer, and not by the held key that has just emptied it.
            guard session.drafts[channelID]?.text.isEmpty == true, session.drafts[channelID]?.gif != nil,
                  NSApp.currentEvent.map({ $0.type == .keyDown && $0.isARepeat }) != true
            else { return false }
            session.removeStagedGif(in: channelID)
        // The input method gets Esc first while text is being composed.
        case #selector(NSResponder.cancelOperation):
            if session.edits[channelID] != nil {
                session.cancelEdit(in: channelID)
            } else if session.drafts[channelID]?.replyTo != nil {
                session.drafts[channelID]?.replyTo = nil
            } else if session.thread?.id == channelID, session.selectedID != nil {
                session.closeThread()
            }
        default:
            return false
        }
        return true
    }

    private func editBanner(_ edit: Session.EditTarget) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Capsule().fill(Theme.button).frame(width: 3, height: 16)
                Label("Editing message", systemImage: "pencil")
                    .font(.callout.weight(.medium))
                Spacer(minLength: 0)
                Button("Cancel edit", systemImage: "xmark.circle.fill") { session.cancelEdit(in: channelID) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Cancel edit (Esc)")
            }
            if edit.changedRemotely {
                Label("This message was changed elsewhere.", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            if let error = edit.error {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(2)
                    .help(error)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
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

/// A menu's button is AppKit's, as high as its image and no higher. In a box as high as Send's label both come out level.
private let sendChevron: NSImage = {
    let image = NSImage(size: NSSize(width: 10, height: 16), flipped: false) { box in
        guard let symbol = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
        else { return false }
        let size = symbol.size
        symbol.draw(in: NSRect(x: (box.width - size.width) / 2, y: (box.height - size.height) / 2, width: size.width, height: size.height))
        return true
    }
    image.isTemplate = true
    return image
}()

extension ColorScheme {
    /// SF Symbols turns a face inside out in dark mode: "face.smiling" is a solid disc there, and the outline is the
    /// one called "inverse".
    var outlineFace: String { self == .dark ? "face.smiling.inverse" : "face.smiling" }
}
