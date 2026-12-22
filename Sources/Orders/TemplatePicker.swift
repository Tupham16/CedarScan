import SwiftUI

/// Picker mẫu cho color/siteplan: hàng thumbnail cuộn NGANG (chủ app chốt 2026-07-21). The ONLY style
/// picker: the order form and its Add-ons sheet (`OrderSheet`), "Add to this order"
/// (`AddToOrderSheet`), Defaults. V6 (mockup `v6-styles/`): a tap on a tile picks it, its corner
/// button opens all the styles full screen (`StyleViewer`).
///
/// 🔴 The viewer is a `fullScreenCover`: the screen under it leaves the tree, so its `.task` /
/// `.onDisappear` run again when the viewer closes. A host that loads in `.task` must not start over.
struct TemplatePicker: View {
    let templates: [CatalogTemplate]
    /// The picked template id (nil = none yet).
    @Binding var selection: String?
    /// Defaults only: the viewer's trash on the customer's own styles (already confirmed).
    var onDelete: ((CatalogTemplate) -> Void)?
    /// F9: a style picked before the row appeared (My brand's, the last order's) can sit past the
    /// screen edge — the row opens scrolled to it.
    @State private var scrolledTo: String?
    /// F9b: first pages of PDF own styles, by URL (`BrandLogoThumb.pdfPage`).
    @State private var pdfPages: [String: UIImage] = [:]
    /// The style the full-screen viewer opens on (`item`: trap #7).
    @State private var viewing: CatalogTemplate?

    static let pdfType = "application/pdf"
    /// V6 (mockup): 132pt tiles on white, radius 14, a 2pt ink ring on the picked one.
    private static let tile: CGFloat = 132
    private static var tileShape: RoundedRectangle { RoundedRectangle(cornerRadius: 14, style: .continuous) }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                ForEach(templates) { tpl in
                    tileButton(tpl)
                        // Beside the tile's button, ✗ inside its label: two targets.
                        .overlay(alignment: .topTrailing) { viewButton(tpl) }
                }
            }
            .scrollTargetLayout()
            // Room for the ring (a scroll view clips).
            .padding(4)
        }
        .scrollPosition(id: $scrolledTo, anchor: .center)
        .onAppear { scrolledTo = selection }
        // Picked in the viewer, or a style just uploaded: its tile can be off screen.
        .onChange(of: selection) { _, id in
            withAnimation { scrolledTo = id }
        }
        .task(id: pdfURLs) { await loadPDFs() }
        .fullScreenCover(item: $viewing) { tpl in
            StyleViewer(templates: templates, start: tpl.id, selection: selection,
                        onUse: { selection = $0 }, onDelete: onDelete)
        }
    }

    private func tileButton(_ tpl: CatalogTemplate) -> some View {
        let picked = selection == tpl.id
        return Button {
            selection = tpl.id
        } label: {
            VStack(spacing: 8) {
                templateThumb(tpl)
                    .frame(width: Self.tile, height: Self.tile)
                    .background(Color.white)
                    .clipShape(Self.tileShape)
                    .overlay(Self.tileShape.strokeBorder(Theme.hairline, lineWidth: 1))
                    // The chosen one: an ink ring AROUND the tile, a gap between
                    // (inside a white tile the dark-mode ink, near white, vanished).
                    .overlay(
                        RoundedRectangle(cornerRadius: 17, style: .continuous)
                            .strokeBorder(picked ? Theme.accentFill : Color.clear, lineWidth: 2)
                            .padding(-4)
                    )
                Text(tpl.displayName)
                    .font(.caption)
                    .fontWeight(picked ? .semibold : .regular)
                    .foregroundStyle(picked ? Color.primary : Color.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: Self.tile)
            }
        }
        .buttonStyle(.plain)
        // N17: the template's name (the thumbnail has none) and which one is
        // chosen — the ring alone said it to nobody using VoiceOver.
        .accessibilityLabel(tpl.spokenName)
        .accessibilityAddTraits(picked ? AccessibilityTraits.isSelected : AccessibilityTraits())
    }

    /// The corner button: a 30pt disc, 44pt to tap.
    private func viewButton(_ tpl: CatalogTemplate) -> some View {
        Button {
            viewing = tpl
        } label: {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.white)
                .frame(width: 30, height: 30)
                .background(Color(white: 0.04).opacity(0.72), in: Circle())
                .padding([.top, .trailing], 6)
                .frame(width: 44, height: 44, alignment: .topTrailing)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "View \(tpl.spokenName) full screen"))
    }

    /// F9b: an own style can be a PDF, which `AsyncImage` cannot show.
    private var pdfURLs: [String] {
        templates.compactMap { $0.contentType == Self.pdfType ? $0.imageUrl : nil }
    }

    private func loadPDFs() async {
        for url in pdfURLs where pdfPages[url] == nil {
            let page = await BrandLogoThumb.pdfPage(url, box: CGSize(width: 480, height: 480))
            if Task.isCancelled { return }
            pdfPages[url] = page
        }
    }

    /// Ruột ô ảnh mẫu (the caller frames and clips it): the whole picture, uncut. Có imageUrl →
    /// AsyncImage; chưa có (placeholder) → ô màu + icon.
    @ViewBuilder
    private func templateThumb(_ tpl: CatalogTemplate) -> some View {
        if tpl.contentType == Self.pdfType {
            // A PDF's first page once drawn; a file mark until then, or when it cannot be read.
            if let page = tpl.imageUrl.flatMap({ pdfPages[$0] }) {
                Image(uiImage: page).resizable().scaledToFit().padding(4)
            } else {
                Self.placeholder("doc.richtext")
            }
        } else if let s = tpl.imageUrl, !s.isEmpty, let url = URL(string: s) {
            AsyncImage(url: url) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFit().padding(4)
                } else {
                    Color.gray.opacity(0.12)
                }
            }
        } else {
            Self.placeholder("paintpalette")
        }
    }

    /// On the tile's white in both modes: fixed greys (`secondary` is near white in dark).
    private static func placeholder(_ symbol: String) -> some View {
        Color.gray.opacity(0.12)
            .overlay(Image(systemName: symbol).font(.title2).foregroundStyle(Color.gray))
    }
}

extension CatalogTemplate {
    /// The names the server makes up for an own style are English: shown in the app's language.
    var displayName: String {
        if id == BrandStyles.ownStyleId { return String(localized: "Your style") }
        let made = "My style "
        if own == true, name.hasPrefix(made), let number = Int(name.dropFirst(made.count)) {
            return String(localized: "My style \(number)")
        }
        return name
    }

    /// For VoiceOver: the plain 2D tile in words.
    var spokenName: String {
        id == BrandStyles.bwId ? String(localized: "Black & white") : displayName
    }
}
