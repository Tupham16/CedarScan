import SwiftUI
import UIKit

/// V6 (mockup `v6-styles/`): the styles full screen — swipe to the next one, pinch or double tap to
/// zoom. Opened by a tile's corner button (`TemplatePicker`).
struct StyleViewer: View {
    let templates: [CatalogTemplate]
    /// The style the order (or Defaults) has now: it reads "Selected".
    let selection: String?
    let onUse: (String) -> Void
    /// nil = no trash (order forms). Only the customer's own styles show it.
    let onDelete: ((CatalogTemplate) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var current: String
    @State private var confirmsDelete = false

    init(templates: [CatalogTemplate], start: String, selection: String?,
         onUse: @escaping (String) -> Void, onDelete: ((CatalogTemplate) -> Void)?) {
        self.templates = templates
        self.selection = selection
        self.onUse = onUse
        self.onDelete = onDelete
        _current = State(initialValue: start)
    }

    private var index: Int { templates.firstIndex { $0.id == current } ?? 0 }
    private var shown: CatalogTemplate? { templates.first { $0.id == current } }
    private var position: String { String(localized: "\(index + 1) of \(templates.count)") }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Spacer(minLength: 8)
            pages
                .frame(maxHeight: 470)
                .background(Color.white)
                .overlay(alignment: .top) { rule }
                .overlay(alignment: .bottom) { rule }
                // The picture takes the height first, the spacers what is left.
                .layoutPriority(1)
            WrappedText(String(localized: "Pinch to zoom · swipe for the next style"),
                        style: .footnote, alignment: .center, color: .secondaryLabel)
                .padding(.horizontal, 24)
                .padding(.top, 14)
            Spacer(minLength: 12)
            action
                .padding(.horizontal, 24)
                .padding(.bottom, 12)
        }
        .background(Theme.bg.ignoresSafeArea())
    }

    private var rule: some View {
        Theme.hairline.frame(height: 1)
    }

    private var topBar: some View {
        HStack(spacing: 8) {
            Button {
                dismiss()
            } label: {
                barIcon("xmark")
            }
            .accessibilityLabel(String(localized: "Close"))
            VStack(spacing: 2) {
                Text(shown?.displayName ?? "")
                    .font(.headline)
                    .lineLimit(1)
                Text(position)
                    .font(.footnote)
                    .foregroundStyle(Color.secondary)
            }
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .combine)
            if let shown, shown.own == true, let onDelete {
                trash(shown, onDelete)
            } else {
                Color.clear.frame(width: 44, height: 44)
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 12)
        .padding(.top, 8)
    }

    private func barIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 19, weight: .medium))
            .foregroundStyle(Color.primary)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }

    private func trash(_ style: CatalogTemplate, _ delete: @escaping (CatalogTemplate) -> Void) -> some View {
        Button {
            confirmsDelete = true
        } label: {
            barIcon("trash")
        }
        .accessibilityLabel(String(localized: "Delete"))
        .confirmationDialog(String(localized: "Delete this style?"), isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button(String(localized: "Delete"), role: .destructive) {
                dismiss()
                delete(style)
            }
            Button(String(localized: "Cancel"), role: .cancel) {}
        }
    }

    private var pages: some View {
        TabView(selection: $current) {
            ForEach(templates) { tpl in
                StylePage(template: tpl, isCurrent: tpl.id == current)
                    .tag(tpl.id)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        // One element for VoiceOver: swipe up / down = the next / previous style.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(shown?.spokenName ?? "")
        .accessibilityValue(position)
        .accessibilityAdjustableAction { direction in
            let next = direction == .increment ? index + 1 : index - 1
            if templates.indices.contains(next) { current = templates[next].id }
        }
    }

    @ViewBuilder
    private var action: some View {
        if current == selection {
            Label(String(localized: "Selected"), systemImage: "checkmark")
                .font(.headline)
                .foregroundStyle(Theme.Badge.ok.fg)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
        } else {
            Button {
                onUse(current)
                dismiss()
            } label: {
                Text(String(localized: "Use this style"))
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
            }
            .buttonStyle(FogPrimary())
        }
    }
}

/// One style, loaded when its page comes up.
private struct StylePage: View {
    let template: CatalogTemplate
    let isCurrent: Bool

    @State private var image: UIImage?
    @State private var failed = false
    @State private var attempt = 0

    private var address: URL? {
        guard let raw = template.imageUrl, !raw.isEmpty else { return nil }
        return URL(string: raw)
    }

    var body: some View {
        ZStack {
            Color.white
            if let image {
                ZoomableImage(image: image, isCurrent: isCurrent)
            } else if address == nil {
                Text(String(localized: "Preview image coming soon"))
                    .font(.footnote)
                    .foregroundStyle(Color.gray)
            } else if failed {
                Button(String(localized: "Retry")) {
                    failed = false
                    attempt += 1
                }
                .foregroundStyle(Color.black)
            } else {
                ProgressView().tint(Color.gray)
            }
        }
        .task(id: attempt) {
            guard image == nil, let address else { return }
            let loaded = await Self.load(address, isPDF: template.contentType == TemplatePicker.pdfType)
            // Swiped past while it loaded: the page asks again when it is back.
            if Task.isCancelled { return }
            image = loaded
            failed = loaded == nil
        }
    }

    private static func load(_ address: URL, isPDF: Bool) async -> UIImage? {
        if isPDF {
            return await BrandLogoThumb.pdfPage(address.absoluteString, box: CGSize(width: 1200, height: 1200))
        }
        guard let data = try? await URLSession.shared.data(from: address).0 else { return nil }
        return await Task.detached(priority: .userInitiated) { () -> UIImage? in
            LogoImageEncoder.downsampled(data).map { UIImage(cgImage: $0) }
        }.value
    }
}

/// Pinch and double-tap zoom. At 1× the inner scroll view has nothing to scroll, so a swipe turns
/// the page; zoomed in, it moves the picture.
private struct ZoomableImage: UIViewRepresentable {
    let image: UIImage
    let isCurrent: Bool

    func makeUIView(context: Context) -> ZoomScrollView { ZoomScrollView() }

    func updateUIView(_ view: ZoomScrollView, context: Context) {
        if view.picture.image !== image { view.picture.image = image }
        // A page left zoomed in comes back whole.
        if !isCurrent, view.zoomScale != 1 { view.zoomScale = 1 }
    }
}

private final class ZoomScrollView: UIScrollView, UIScrollViewDelegate {
    let picture = UIImageView()
    private var laidOut = CGSize.zero

    init() {
        super.init(frame: .zero)
        delegate = self
        maximumZoomScale = 5
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        scrollsToTop = false
        picture.contentMode = .scaleAspectFit
        addSubview(picture)
        let tap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped))
        tap.numberOfTapsRequired = 2
        addGestureRecognizer(tap)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Runs on every scroll and zoom step: only a new size lays the picture out again.
        guard bounds.size != laidOut else { return }
        laidOut = bounds.size
        zoomScale = 1
        picture.frame = CGRect(origin: .zero, size: bounds.size)
        contentSize = bounds.size
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }

    @objc private func doubleTapped(_ tap: UITapGestureRecognizer) {
        guard zoomScale == 1 else {
            setZoomScale(1, animated: true)
            return
        }
        let point = tap.location(in: picture)
        let size = CGSize(width: bounds.width / 2.5, height: bounds.height / 2.5)
        let origin = CGPoint(x: point.x - size.width / 2, y: point.y - size.height / 2)
        zoom(to: CGRect(origin: origin, size: size), animated: true)
    }
}
