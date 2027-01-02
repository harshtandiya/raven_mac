import AppKit
import Contacts
import RavenKit
import SwiftUI

/// A shared contact. Each row is one line, so the height is known before the photo is there.
struct ContactCard: View {
    /// More rows than `shown + 1` end in "Show All".
    static let shown = 5

    let message: Message
    let contact: SharedContact
    let source: CardSource

    @ViewState private var showsAll = false

    struct Row: Identifiable {
        var id: Int
        var field: SharedContact.Field
        var isPhone: Bool
        var url: URL? { isPhone ? SharedContact.telURL(field.value) : SharedContact.mailURL(field.value) }
    }

    var body: some View {
        let rows = contact.rows
        let visible = rows.count > Self.shown + 1 ? Array(rows.prefix(Self.shown)) : rows
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                AvatarView(
                    user: User(id: "", fullName: contact.name, imagePath: message.sitePath), name: contact.name, size: 28,
                    load: source.load ?? { _ in throw CancellationError() })
                Text(contact.name).font(.system(size: 14, weight: .medium)).lineLimit(1).help(contact.name)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Menu {
                    ForEach(contact.commands) { Button($0.title, systemImage: $0.symbol, action: $0.run) }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 18, height: 20)
                }
                .menuStyle(.button).buttonStyle(.accessoryBar).menuIndicator(.hidden).fixedSize()
                .help("More")
                .accessibilityLabel("More for \(contact.name)")
            }
            .frame(height: 28)
            .padding(.bottom, 6)
            ForEach(visible) { row in
                ContactRow(row: row, part: TranscriptModel.part(message.id, "contact \(row.id)"), model: source.model)
            }
            if visible.count < rows.count {
                Button("Show All (\(rows.count))") { showsAll = true }
                    .buttonStyle(.link).font(.system(size: 13))
                    .padding(.leading, 36).frame(height: ContactRow.height)
                    .popover(isPresented: $showsAll) {
                        // Lazy: a contact can bring a few hundred.
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(rows) { row in
                                    ContactRow(row: row, part: "", model: nil)
                                        .cardCommands([.init(title: "Copy", symbol: "doc.on.doc") { CardCommand.copy(row.field.value) }])
                                }
                            }
                            .padding(12)
                        }
                        .frame(width: 360, height: min(360, CGFloat(rows.count) * ContactRow.height + 24))
                    }
            }
        }
        .padding(10)
        .frame(maxWidth: 380, alignment: .leading)
        .overlay { shape.strokeBorder(Theme.border).allowsHitTesting(false) }
        // A thread's head only: in the transcript the table takes the right click and asks `CardCommand`.
        .contextMenu { ForEach(CardCommand.list(for: message)) { Button($0.title, systemImage: $0.symbol, action: $0.run) } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Contact \(contact.name)")
        .hasOwnClick()
    }

    /// The vCard is written by the system and needs no access to Contacts.
    static func vCard(_ contact: SharedContact) throws -> Data {
        let card = CNMutableContact()
        card.givenName = contact.name
        card.phoneNumbers = contact.phones.map {
            CNLabeledValue(label: label($0.label), value: CNPhoneNumber(stringValue: $0.value))
        }
        card.emailAddresses = contact.emails.map { CNLabeledValue(label: label($0.label), value: $0.value as NSString) }
        return try CNContactVCardSerialization.data(with: [card])
    }

    /// The common words as Contacts knows them. Any other label stays as the sender wrote it.
    private static func label(_ label: String?) -> String? {
        switch label?.lowercased() {
        case "mobile": CNLabelPhoneNumberMobile
        case "home": CNLabelHome
        case "work": CNLabelWork
        case "main": CNLabelPhoneNumberMain
        case "other": CNLabelOther
        default: label
        }
    }

    static func save(_ contact: SharedContact) {
        let window = NSApp.keyWindow
        Task {
            let name = AttachmentRules.safeName(contact.name + ".vcf")
            guard let url = await AttachmentScreen.chooseDestination(name, window) else { return }
            do { try vCard(contact).write(to: url) } catch { NSApp.presentError(error) }
        }
    }
}

private struct ContactRow: View {
    static let height: CGFloat = 24

    let row: ContactCard.Row
    let part: String
    let model: TranscriptModel?

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: row.isPhone ? "phone" : "envelope").foregroundStyle(.secondary).frame(width: 28)
                .accessibilityHidden(true)
            Button { LocationCard.open(row.url) } label: {
                Text(row.field.value).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(row.url == nil ? Color.primary : Theme.ownInk)
                    .contentShape(.rect)
            }
            .buttonStyle(PressStyle())
            .disabled(row.url == nil)
            .help(row.field.value)
            .accessibilityLabel("\(row.isPhone ? "Call" : "Write to") \(row.field.value)")
            if let label = row.field.label {
                // Cut by hand and never squeezed: a long address must not leave an empty capsule.
                Text(label.count > 18 ? "\(label.prefix(17))…" : label)
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Theme.fill, in: .capsule)
                    .help(label)
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 13))
        .frame(height: Self.height)
        .background { if !part.isEmpty { PartHover(part: part, model: model) { Theme.hover.opacity($0 ? 0.7 : 0) } } }
    }
}

extension SharedContact {
    var rows: [ContactCard.Row] {
        (phones.map { ($0, true) } + emails.map { ($0, false) }).enumerated()
            .map { ContactCard.Row(id: $0.offset, field: $0.element.0, isPhone: $0.element.1) }
    }

    var commands: [CardCommand] {
        [
            CardCommand(title: "Copy Name", symbol: "doc.on.doc") { CardCommand.copy(name) },
            CardCommand(title: "Save as Contact Card…", symbol: "square.and.arrow.down") { ContactCard.save(self) },
        ]
    }

    func rowCommands(_ messageID: String, _ hovered: Set<String>) -> [CardCommand] {
        rows.filter { hovered.contains(TranscriptModel.part(messageID, "contact \($0.id)")) }.prefix(1).map { row in
            CardCommand(title: row.isPhone ? "Copy Number" : "Copy Address", symbol: "doc.on.doc") {
                CardCommand.copy(row.field.value)
            }
        }
    }
}
