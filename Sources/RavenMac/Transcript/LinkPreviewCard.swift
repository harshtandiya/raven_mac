import AppKit
import RavenKit
import SwiftUI

/// Layout math shared by `LinkPreviewCard`, its custom `Layout`, and `TranscriptTable` estimates.
/// Every dimension is derived purely from the stored metadata and the proposed width, so measured
/// height equals drawn height before, during, and after the image loads (or fails).
nonisolated enum LinkPreviewMetrics {
    enum Placement { case bannerTop, bannerBottom, thumb }

    static let maxWidth: CGFloat = 512
    static let narrowThreshold: CGFloat = 340
    static let cornerRadius: CGFloat = 10
    static let padding: CGFloat = 12
    static let gap: CGFloat = 12
    static let bannerMaxHeight: CGFloat = 256
    static let narrowImageMaxHeight: CGFloat = 160
    static let thumbHeight: CGFloat = 72
    static let thumbMaxWidth: CGFloat = 120
    static let minRatio: CGFloat = 0.5
    static let maxRatio: CGFloat = 4.0

    static func placement(for preview: LinkPreview, cardWidth: CGFloat) -> Placement {
        if cardWidth < narrowThreshold { return .bannerTop }
        if preview.provider == "Frappe" { return .bannerTop }
        if let ratio = aspectRatio(for: preview), ratio >= 1.4, (preview.imageWidth ?? 0) >= 400 {
            return .bannerBottom
        }
        return .thumb
    }

    static func aspectRatio(for preview: LinkPreview) -> CGFloat? {
        guard let w = preview.imageWidth, let h = preview.imageHeight,
              w.isFinite, h.isFinite, w >= 1, h >= 1
        else { return nil }
        return min(max(CGFloat(w / h), minRatio), maxRatio)
    }

    /// Exact reserved size of the image box for a given card width.
    static func imageSize(for preview: LinkPreview, cardWidth: CGFloat) -> CGSize {
        let place = placement(for: preview, cardWidth: cardWidth)
        switch place {
        case .bannerTop:
            let ratio = aspectRatio(for: preview) ?? (1200.0 / 630.0)
            let cap = cardWidth < narrowThreshold ? narrowImageMaxHeight : bannerMaxHeight
            let natural = (cardWidth / ratio).rounded()
            return CGSize(width: cardWidth, height: min(cap, max(48, natural)))
        case .bannerBottom:
            let innerWidth = max(48, cardWidth - padding * 2)
            let ratio = aspectRatio(for: preview) ?? (16.0 / 9.0)
            let natural = (innerWidth / ratio).rounded()
            return CGSize(width: innerWidth, height: min(bannerMaxHeight, max(48, natural)))
        case .thumb:
            guard let ratio = aspectRatio(for: preview) else {
                return CGSize(width: thumbHeight, height: thumbHeight)
            }
            let width = min(thumbMaxWidth, max(36, (thumbHeight * ratio).rounded()))
            return CGSize(width: width, height: thumbHeight)
        }
    }

    static func estimatedHeight(for preview: LinkPreview, width: CGFloat, siteURL: URL?) -> CGFloat {
        let cardWidth = min(max(width, 120), maxWidth)
        let hasImage = LinkPreview.safeImageURL(preview.image, siteURL: siteURL) != nil
        let place = placement(for: preview, cardWidth: cardWidth)
        let textHeight: CGFloat = 16 + 38 + (LinkPreview.cleanText(preview.description).isEmpty ? 0 : 34) + 6
        guard hasImage else { return textHeight + padding * 2 }
        let image = imageSize(for: preview, cardWidth: cardWidth)
        switch place {
        case .bannerTop: return image.height + textHeight + padding * 2
        case .bannerBottom: return textHeight + gap + image.height + padding * 2
        case .thumb: return max(image.height, textHeight) + padding * 2
        }
    }
}

/// Under-message (and thread-head) link preview card. Opens the message's own raw link via
/// `MessageHTML.safeLink`, never the preview's `url`.
struct LinkPreviewCard: View {
    let messageLink: String
    let preview: LinkPreview
    let siteURL: URL?
    let loadImage: ((String) async throws -> Data)?

    private var title: String { LinkPreview.cleanText(preview.title, maxLength: 500) }
    private var description: String { LinkPreview.cleanText(preview.description, maxLength: 500) }
    private var site: String {
        let cleaned = LinkPreview.cleanText(preview.siteName, maxLength: 120)
        if !cleaned.isEmpty { return cleaned }
        return LinkPreview.safeOpenURL(messageLink: messageLink)?.host(percentEncoded: false) ?? ""
    }
    private var imageURL: String? { LinkPreview.safeImageURL(preview.image, siteURL: siteURL) }
    private var openURL: URL? { LinkPreview.safeOpenURL(messageLink: messageLink, previewURL: preview.url) }

    var accessibilityLabelText: String {
        site.isEmpty ? "Link: \(title)" : "Link: \(title), \(site)"
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: LinkPreviewMetrics.cornerRadius, style: .continuous)
        let card = LinkPreviewCardLayout(preview: preview, hasImage: imageURL != nil) {
            if let imageURL {
                PreviewImageBox(urlString: imageURL, isFrappe: preview.provider == "Frappe", load: loadImage)
            }
            textBlock
        }
        .background(Theme.card)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Theme.border).allowsHitTesting(false) }
        .contentShape(shape)
        .frame(maxWidth: LinkPreviewMetrics.maxWidth, alignment: .leading)

        Button(action: open) {
            card
        }
        .buttonStyle(PressStyle())
        .contextMenu {
            Button("Open Link", systemImage: "safari", action: open).disabled(openURL == nil)
            Button("Copy Link", systemImage: "link", action: copyLink).disabled(openURL == nil)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabelText)
        .accessibilityAddTraits(.isLink)
        .accessibilityAction(named: "Copy Link", copyLink)
        .help(openURL?.absoluteString ?? "")
    }

    private var textBlock: some View {
        VStack(alignment: .leading, spacing: 3) {
            if !site.isEmpty {
                HStack(spacing: 5) {
                    Image(systemName: "link")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(site)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Text(title)
                .font(.system(size: preview.provider == "Frappe" ? 16 : 14, weight: .semibold, design: preview.provider == "Frappe" ? .serif : .default))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .environment(\.layoutDirection, Self.isRightToLeft(title) ? .rightToLeft : .leftToRight)
            if !description.isEmpty {
                Text(description)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .environment(\.layoutDirection, Self.isRightToLeft(description) ? .rightToLeft : .leftToRight)
            }
        }
    }

    private func open() {
        guard let url = openURL else { return }
        NSWorkspace.shared.open(url)
    }

    private func copyLink() {
        guard let url = openURL else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
    }

    static func isRightToLeft(_ text: String) -> Bool {
        for scalar in text.unicodeScalars where scalar.properties.isAlphabetic {
            return switch scalar.value {
            case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF, 0x10800...0x10FFF, 0x1E800...0x1EFFF: true
            default: false
            }
        }
        return false
    }
}

/// Positions image + text deterministically using `proposal.width`, with zero `GeometryReader`,
/// so `NSHostingController.sizeThatFits` always matches the rendered frame.
private nonisolated struct LinkPreviewCardLayout: Layout {
    let preview: LinkPreview
    let hasImage: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let cardWidth = min(max(proposal.width ?? LinkPreviewMetrics.maxWidth, 120), LinkPreviewMetrics.maxWidth)
        let pad = LinkPreviewMetrics.padding
        let gap = LinkPreviewMetrics.gap
        let place = LinkPreviewMetrics.placement(for: preview, cardWidth: cardWidth)

        guard hasImage, subviews.count >= 2 else {
            let textSize = subviews[0].sizeThatFits(ProposedViewSize(width: max(40, cardWidth - pad * 2), height: nil))
            return CGSize(width: cardWidth, height: (textSize.height + pad * 2).rounded(.up))
        }

        let image = LinkPreviewMetrics.imageSize(for: preview, cardWidth: cardWidth)
        switch place {
        case .bannerTop:
            let textSize = subviews[1].sizeThatFits(ProposedViewSize(width: max(40, cardWidth - pad * 2), height: nil))
            return CGSize(width: cardWidth, height: (image.height + textSize.height + pad * 2).rounded(.up))
        case .bannerBottom:
            let textSize = subviews[1].sizeThatFits(ProposedViewSize(width: max(40, cardWidth - pad * 2), height: nil))
            return CGSize(width: cardWidth, height: (textSize.height + gap + image.height + pad * 2).rounded(.up))
        case .thumb:
            let textWidth = max(40, cardWidth - pad * 2 - gap - image.width)
            let textSize = subviews[1].sizeThatFits(ProposedViewSize(width: textWidth, height: nil))
            return CGSize(width: cardWidth, height: (max(textSize.height, image.height) + pad * 2).rounded(.up))
        }
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let cardWidth = bounds.width
        let pad = LinkPreviewMetrics.padding
        let gap = LinkPreviewMetrics.gap
        let place = LinkPreviewMetrics.placement(for: preview, cardWidth: cardWidth)

        guard hasImage, subviews.count >= 2 else {
            let textWidth = max(40, cardWidth - pad * 2)
            let textSize = subviews[0].sizeThatFits(ProposedViewSize(width: textWidth, height: nil))
            subviews[0].place(
                at: CGPoint(x: bounds.minX + pad, y: bounds.minY + pad),
                proposal: ProposedViewSize(width: textWidth, height: textSize.height))
            return
        }

        let image = LinkPreviewMetrics.imageSize(for: preview, cardWidth: cardWidth)
        let imageSubview = subviews[0]
        let textSubview = subviews[1]

        switch place {
        case .bannerTop:
            imageSubview.place(
                at: CGPoint(x: bounds.minX, y: bounds.minY),
                proposal: ProposedViewSize(width: image.width, height: image.height))
            let textWidth = max(40, cardWidth - pad * 2)
            let textSize = textSubview.sizeThatFits(ProposedViewSize(width: textWidth, height: nil))
            textSubview.place(
                at: CGPoint(x: bounds.minX + pad, y: bounds.minY + image.height + pad),
                proposal: ProposedViewSize(width: textWidth, height: textSize.height))
        case .bannerBottom:
            let textWidth = max(40, cardWidth - pad * 2)
            let textSize = textSubview.sizeThatFits(ProposedViewSize(width: textWidth, height: nil))
            textSubview.place(
                at: CGPoint(x: bounds.minX + pad, y: bounds.minY + pad),
                proposal: ProposedViewSize(width: textWidth, height: textSize.height))
            imageSubview.place(
                at: CGPoint(x: bounds.minX + pad, y: bounds.minY + pad + textSize.height + gap),
                proposal: ProposedViewSize(width: image.width, height: image.height))
        case .thumb:
            let textWidth = max(40, cardWidth - pad * 2 - gap - image.width)
            let textSize = textSubview.sizeThatFits(ProposedViewSize(width: textWidth, height: nil))
            let innerHeight = bounds.height - pad * 2
            let textY = bounds.minY + pad + max(0, (innerHeight - textSize.height) / 2)
            let imageY = bounds.minY + pad + max(0, (innerHeight - image.height) / 2)
            textSubview.place(
                at: CGPoint(x: bounds.minX + pad, y: textY),
                proposal: ProposedViewSize(width: textWidth, height: textSize.height))
            imageSubview.place(
                at: CGPoint(x: bounds.maxX - pad - image.width, y: imageY),
                proposal: ProposedViewSize(width: image.width, height: image.height))
        }
    }
}

/// Fills the exact box assigned by `LinkPreviewCardLayout`. Never changes size when the image loads or fails.
private struct PreviewImageBox: View {
    let urlString: String
    let isFrappe: Bool
    let load: ((String) async throws -> Data)?

    @ViewState private var loaded: CGImage?
    @ViewState private var hasFailed = false

    private static let maxPixels = 1024

    var body: some View {
        let image = loaded ?? ImageStore.cached(urlString, maxPixels: Self.maxPixels)
        // Overlay on a shape so the image can never push the box past the size assigned by `LinkPreviewCardLayout`.
        Rectangle()
            .fill(Theme.fill)
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                        .modifier(Entrance(isNew: loaded != nil, duration: 0.2))
                } else if hasFailed {
                    Image(systemName: "photo")
                        .font(.system(size: 18))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
            }
            .clipped()
            .clipShape(.rect(cornerRadius: isFrappe ? 0 : 6, style: .continuous))
            .task(id: urlString) {
                guard image == nil, let load else { return }
                hasFailed = false
                loaded = await ImageStore.image(urlString, maxPixels: Self.maxPixels, load: load)
                hasFailed = loaded == nil && !Task.isCancelled
            }
    }
}
