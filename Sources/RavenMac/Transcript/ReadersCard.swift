import RavenKit
import SwiftUI

/// Who has read a message, in a popover over its row.
struct ReadersCard: View {
    private enum Phase { case loading, failed(String), loaded([String]) }
    private static let rowHeight: CGFloat = 32

    let model: TranscriptModel
    let readers: () async throws -> [String]

    @ViewState private var phase = Phase.loading
    @ViewState private var tries = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Read By").font(.system(size: 13, weight: .semibold)).accessibilityAddTraits(.isHeader)
                .padding(.horizontal, 14)
            Group {
                switch phase {
                case .loading:
                    ProgressView().controlSize(.small).frame(height: Self.rowHeight).accessibilityLabel("Loading")
                case .failed(let reason):
                    VStack(spacing: 8) {
                        Text(reason).foregroundStyle(.secondary).multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Try Again") {
                            phase = .loading
                            tries += 1
                        }
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 14)
                case .loaded(let ids) where ids.isEmpty:
                    Text("No one yet").foregroundStyle(.secondary).frame(height: Self.rowHeight)
                case .loaded(let ids):
                    ScrollView {
                        LazyVStack(spacing: 0) { ForEach(ids, id: \.self, content: row) }
                    }
                    // Half a row at the edge says that there are more.
                    .frame(height: Self.rowHeight * min(CGFloat(ids.count), 7.5))
                }
            }
            .frame(maxWidth: .infinity)
        }
        .font(.system(size: 13))
        .padding(.vertical, 10)
        .frame(width: ReactionCard.maxWidth)
        .task(id: tries) {
            do {
                // A repeated id would be two rows with one identity.
                var seen: Set<String> = []
                phase = .loaded(try await readers().filter { seen.insert($0).inserted })
            } catch {
                if !Task.isCancelled { phase = .failed(error.userText) }
            }
        }
    }

    private func row(_ id: String) -> some View {
        let name = model.reactorName(id)
        return HStack(spacing: 8) {
            AvatarView(user: model.users[id], name: model.name(of: id) ?? name, size: 24, load: model.load)
            Text(name).lineLimit(1).help(name)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(height: Self.rowHeight)
        .accessibilityElement(children: .combine)
    }
}
