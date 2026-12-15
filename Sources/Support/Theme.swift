import SwiftUI
import UIKit

/// "Ink" color tokens (V5 redesign, 2.80), light / dark: black and white, Cedar blue only as the
/// accent. Values = `PAL` in the mockup generator. Names kept from "Apple Fog" (2.37) so the call
/// sites stay.
enum Theme {
    static let bg = hex(0xFFFFFF, 0x000000)
    /// Rows and fields sit on the screen background, ruled by `hairline` (Ink has no cards).
    static let card = bg
    /// Tiles, segmented controls, the selected tab, round icon buttons.
    static let surface = hex(0xF4F4F5, 0x1C1C1E)
    /// A sheet over a screen (mockup "Add-ons"): white; raised off the black screen in the dark.
    static let sheet = hex(0xFFFFFF, 0x1C1C1E)
    /// 1pt rule between rows.
    static let hairline = hex(0xE7E7E9, 0x2A2A2D)
    /// Outline button and text field border.
    static let ghostBorder = hex(0xCFCFD4, 0x48484D)

    /// Solid buttons, Scan disc, ticked radio. Label on it = `onAccent` (dark mode: a light
    /// button with dark text), never a fixed white.
    static let accentFill = hex(0x0A0A0A, 0xF5F5F7)
    static let onAccent = hex(0xFFFFFF, 0x0A0A0A)
    /// Links, "New" / "Processing" marks, tinted icons. Values live in AccentColor.colorset.
    static let accentText = Color.accentColor
    /// Icon tiles.
    static let accentTint = surface
    /// Fill of a disabled solid button.
    static let off = hex(0xD9D9DE, 0x39393D)

    /// Secondary text and icons: unselected tab items, chevrons, trash.
    static let inactive = hex(0x6B6B70, 0xA1A1A6)

    static let thumbBg = surface
    static let thumbLine = inactive

    /// Status palette. `fg` = the status text and its dot; `bg` = a tinted row or tile in that
    /// state (the free-order banner, the awaiting-payment tile).
    struct Badge {
        let bg: Color
        let fg: Color
        /// A dot before the text ("Ordered" has none: it is not a state to act on).
        var dot = true

        /// New, Processing.
        static let soft = Badge(bg: hex(0xE8F0FA, 0x14294A), fg: hex(0x0056B3, 0x6AA9FF))
        /// Ready (delivered), Paid.
        static let ok = Badge(bg: hex(0xDCFCE7, 0x12301F), fg: hex(0x15803D, 0x6EDC9A))
        /// Ordered, Order #.
        static let neutral = Badge(bg: hex(0xF4F4F5, 0x1C1C1E), fg: hex(0x6B6B70, 0xA1A1A6), dot: false)
        /// On hold, Awaiting payment.
        static let warn = Badge(bg: hex(0xFEF3C7, 0x3A2A0C), fg: hex(0xB45309, 0xF5C76B))
        /// Refunded.
        static let danger = Badge(bg: hex(0xFEE2E2, 0x3B1517), fg: hex(0xB91C1C, 0xF19999))
    }
}

/// Status mark, e.g. `FogBadge("1 new", .soft)`: a dot and the text in the status colour (Ink: no
/// capsule). `compact` = the small one next to a scan name.
struct FogBadge: View {
    let text: String
    let kind: Theme.Badge
    let compact: Bool

    init(_ text: String, _ kind: Theme.Badge, compact: Bool = false) {
        self.text = text
        self.kind = kind
        self.compact = compact
    }

    var body: some View {
        HStack(spacing: 5) {
            if kind.dot {
                Circle()
                    .fill(kind.fg)
                    .frame(width: 6, height: 6)
            }
            Text(text)
                .font(compact ? .caption.weight(.medium) : .footnote.weight(.medium))
                .lineLimit(1)
                .foregroundStyle(kind.fg)
        }
        .fixedSize()
    }
}

/// Solid pill (`accentFill`, `onAccent` label). The label sets its own font, frame and padding.
/// `busy`: disabled while it works (spinner label) = the solid colour at 62%, not grey.
struct FogPrimary: ButtonStyle {
    var busy = false

    func makeBody(configuration: Configuration) -> some View {
        FogButtonBody(configuration: configuration, solid: true, busy: busy)
    }
}

/// Outline pill (`ghostBorder`, primary label). Ink has one secondary look: the same as `FogGhost`.
/// `text`: the mockup's text button — accent label, no outline (Property: "Send extra scan").
struct FogTint: ButtonStyle {
    var text = false

    func makeBody(configuration: Configuration) -> some View {
        FogButtonBody(configuration: configuration, solid: false, text: text)
    }
}

/// Outline pill (`ghostBorder`, primary label).
struct FogGhost: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        FogButtonBody(configuration: configuration, solid: false)
    }
}

/// A view, not the style itself, so it can read `isEnabled`: a disabled button is grey.
private struct FogButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let solid: Bool
    var busy = false
    var text = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let shape = Capsule()
        return configuration.label
            .foregroundStyle(foreground)
            .background(shape.fill(fill))
            .overlay {
                if !solid && !text {
                    shape.strokeBorder(Theme.ghostBorder, lineWidth: 1)
                }
            }
            .contentShape(shape)
            .opacity(busy ? 0.62 : configuration.isPressed ? 0.7 : 1)
    }

    /// Grey only when disabled and not busy.
    private var colored: Bool { isEnabled || busy }

    private var foreground: Color {
        guard colored else { return Theme.inactive }
        if text { return Theme.accentText }
        return solid ? Theme.onAccent : .primary
    }

    private var fill: Color {
        guard solid else { return .clear }
        return colored ? Theme.accentFill : Theme.off
    }
}

/// Behind a list row (Ink): the screen background and a 1pt rule under the row, 24pt from the
/// screen edges.
private struct FogCardBackground: View {
    var body: some View {
        Theme.bg.overlay(alignment: .bottom) {
            Rectangle()
                .fill(Theme.hairline)
                .frame(height: 1)
                .padding(.horizontal, 24)
        }
    }
}

extension View {
    /// Fog screen background; only the background ignores the safe area.
    func fogScreen() -> some View {
        self
            .scrollContentBackground(.hidden)
            .background(Theme.bg.ignoresSafeArea())
    }

    /// List row, plain or grouped list (Ink): flat on the screen background, ruled underneath,
    /// 24pt screen margin. (Until 2.79 a card: the name stays.)
    func fogCardRow() -> some View {
        self
            .listRowBackground(FogCardBackground())
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 13, leading: 24, bottom: 14, trailing: 24))
    }

    /// Text field on the screen background (sign-in, verify code): radius 12, `ghostBorder`. Replaces `.roundedBorder` (system colours, off the Fog palette).
    /// `focus` / `value`: a tap anywhere in the box focuses the field, as the rounded border did.
    func fogField<Value: Hashable>(_ focus: FocusState<Value?>.Binding, _ value: Value) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return self
            .focused(focus, equals: value)
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(shape.fill(Theme.card).onTapGesture { focus.wrappedValue = value })
            .overlay(shape.strokeBorder(Theme.ghostBorder, lineWidth: 1).allowsHitTesting(false))
    }

    /// Dark glass behind controls over the camera (scan screen), dark in light mode too:
    /// blur + black 30% + 1pt white 16% border. Measured on simulator renders: ≈ the mockup's
    /// tone over a room, and white text stays ≥ 7:1 over a white wall (thin material alone: 4.4:1).
    func fogGlass<S: InsettableShape>(_ shape: S) -> some View {
        background {
            shape.fill(.thinMaterial)
                .overlay(shape.fill(Color.black.opacity(0.3)))
                .overlay(shape.strokeBorder(Color.white.opacity(0.16), lineWidth: 1))
                .environment(\.colorScheme, .dark)
        }
    }
}

/// Wrapped text a customer must read whole (instructions, notes). iOS 26 can measure a SwiftUI
/// `Text` or `UILabel` in fewer lines than it draws and cut the last line (German, trap #44).
/// Here one TextKit layout measures and draws, at the full proposed width. VoiceOver reads it
/// as a plain `Text`. Font = `style` at the environment's Dynamic Type size.
struct WrappedText: View {
    let text: String
    let style: UIFont.TextStyle
    /// `.center` for a centred screen (the placed screen); line breaks do not depend on it.
    let alignment: NSTextAlignment
    /// `.secondaryLabel` for grey text (FAQ answers, footers, legal bodies).
    let color: UIColor
    /// Legal texts: the customer can select and copy a passage.
    let selectable: Bool
    /// A bold / semibold line (a title, a capsule). nil = the text style's own weight (every caller
    /// before 2.79: unchanged).
    let weight: UIFont.Weight?

    init(_ text: String, style: UIFont.TextStyle = .body, alignment: NSTextAlignment = .natural,
         color: UIColor = .label, selectable: Bool = false, weight: UIFont.Weight? = nil) {
        self.text = text
        self.style = style
        self.alignment = alignment
        self.color = color
        self.selectable = selectable
        self.weight = weight
    }

    var body: some View {
        WrappedTextView(text: text, style: style, alignment: alignment, color: color, selectable: selectable, weight: weight)
            .accessibilityRepresentation { Text(text) }
    }
}

/// UIKit side of `WrappedText` (internal so a test can measure it the same way).
struct WrappedTextView: UIViewRepresentable {
    let text: String
    let style: UIFont.TextStyle
    var alignment: NSTextAlignment = .natural
    var color: UIColor = .label
    var selectable = false
    var weight: UIFont.Weight? = nil

    func makeUIView(context: Context) -> UITextView {
        let view = Self.makeTextView()
        if selectable {
            view.isSelectable = true
            view.isUserInteractionEnabled = true
        }
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        Self.configure(view, text: text, font: Self.font(style, context.environment, weight: weight), alignment: alignment, color: color)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView view: UITextView, context: Context) -> CGSize? {
        Self.configure(view, text: text, font: Self.font(style, context.environment, weight: weight), alignment: alignment, color: color)
        return Self.fittingSize(view, width: proposal.width, scale: context.environment.displayScale)
    }

    /// TextKit 1: `sizeThatFits` and drawing use the same NSLayoutManager, so the measured
    /// height is the drawn height. Top-aligned, no insets, not interactive.
    static func makeTextView() -> UITextView {
        let view = UITextView(usingTextLayoutManager: false)
        view.isEditable = false
        view.isSelectable = false
        view.isScrollEnabled = false
        // Leave the status-bar tap to the screen's own scroll view.
        view.scrollsToTop = false
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        view.backgroundColor = .clear
        // A scroll view near the screen edge would otherwise add safe-area insets to the text.
        view.contentInsetAdjustmentBehavior = .never
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.textContainer.widthTracksTextView = true
        view.textContainer.heightTracksTextView = false
        return view
    }

    static func font(_ style: UIFont.TextStyle, _ environment: EnvironmentValues, weight: UIFont.Weight? = nil) -> UIFont {
        var traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(environment.dynamicTypeSize))
        if environment.legibilityWeight == .bold {
            traits = traits.modifyingTraits { $0.legibilityWeight = .bold }
        }
        let base = UIFont.preferredFont(forTextStyle: style, compatibleWith: traits)
        guard let weight else { return base }
        // The system font at the text style's Dynamic Type size (as `MeshScanFlowView`'s labels).
        // ✗ a weight trait on the text-style descriptor: UIKit may ignore it, and it drops Bold Text.
        let asked = environment.legibilityWeight == .bold ? heavier(weight) : weight
        return UIFont.systemFont(ofSize: base.pointSize, weight: asked)
    }

    /// One step heavier (Bold Text on): semibold → bold, bold → heavy.
    private static func heavier(_ weight: UIFont.Weight) -> UIFont.Weight {
        let steps: [UIFont.Weight] = [.ultraLight, .thin, .light, .regular, .medium, .semibold, .bold, .heavy, .black]
        guard let i = steps.firstIndex(of: weight), i + 1 < steps.count else { return weight }
        return steps[i + 1]
    }

    static func configure(_ view: UITextView, text: String, font: UIFont, alignment: NSTextAlignment = .natural,
                          color: UIColor = .label) {
        guard view.attributedText?.string != text || view.font != font || view.textAlignment != alignment
                || view.textColor != color else { return }
        var attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
        ]
        // Only when asked: the default (.natural) keeps the exact attributes the German sweep measured.
        if alignment != .natural {
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = alignment
            attributes[.paragraphStyle] = paragraph
        }
        view.attributedText = NSAttributedString(string: text, attributes: attributes)
        if view.textAlignment != alignment { view.textAlignment = alignment }
    }

    /// Wrapped: the full proposed width, measured at that width floored to the pixel grid (the
    /// frame SwiftUI places is pixel-rounded and never narrower than that). One line: natural + 1.
    static func fittingSize(_ view: UITextView, width: CGFloat?, scale: CGFloat = 3) -> CGSize {
        let unbounded: CGFloat = 10_000_000
        let line = view.sizeThatFits(CGSize(width: unbounded, height: unbounded))
        let lineWidth = ceil(line.width) + 1
        guard let width, width < unbounded, lineWidth > width else {
            return CGSize(width: lineWidth, height: ceil(line.height))
        }
        let pixel = max(scale, 1)
        let measured = max(floor(width * pixel) / pixel, 1)
        let wrapped = view.sizeThatFits(CGSize(width: measured, height: unbounded))
        return CGSize(width: width, height: ceil(wrapped.height))
    }
}

private func rgb(_ value: UInt32, alpha: CGFloat = 1) -> UIColor {
    let r = CGFloat((value >> 16) & 0xFF) / 255
    let g = CGFloat((value >> 8) & 0xFF) / 255
    let b = CGFloat(value & 0xFF) / 255
    return UIColor(red: r, green: g, blue: b, alpha: alpha)
}

private func dyn(_ light: UIColor, _ dark: UIColor) -> Color {
    Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark : light })
}

private func hex(_ light: UInt32, _ dark: UInt32) -> Color {
    dyn(rgb(light), rgb(dark))
}
