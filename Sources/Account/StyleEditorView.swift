import SwiftUI
import UIKit

/// V5 (2.80; mockup `redesign/` "Custom style"): the customer picks the seven colours of their
/// plans. Pushed from the Defaults tab (✗ @EnvironmentObject here: a pushed screen, see
/// `ProjectView.store` — what it needs comes in by hand).
///
/// The server has NO colour fields. Save draws the sample below with a colour legend into a PNG and
/// hands it to Defaults (`onSave`), which stores it as the account's own style (the F9b sample,
/// colour style "custom") — the drafting team sees the colours there. The colours also stay on this
/// phone (`OrderPrefs.customStyle`) and go into each order's note as a plain line.
struct StyleEditorView: View {
    /// Uploads the picture as the own style and keeps name + colours. nil = saved, else the refusal.
    let onSave: (_ png: Data, _ name: String, _ colors: [String]) async -> String?
    /// "Upload a sample file instead": Defaults closes this screen and opens its file menu.
    let onUploadFile: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var colors: [Color]
    @State private var saving = false
    @State private var problem: String?

    init(style: (name: String, colors: [String], url: String)?,
         onSave: @escaping (_ png: Data, _ name: String, _ colors: [String]) async -> String?,
         onUploadFile: @escaping () -> Void) {
        self.onSave = onSave
        self.onUploadFile = onUploadFile
        _name = State(initialValue: style?.name ?? "")
        _colors = State(initialValue: (style?.colors ?? OrderPrefs.defaultStyleColors).map(StylePlan.color))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                nameField
                StylePlanSample(colors: colors)
                    .aspectRatio(4.0 / 3.0, contentMode: .fit)
                    .padding(16)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    // A picture of the colours below: each one is a named control there.
                    .accessibilityHidden(true)
                colorsBlock
                if let problem {
                    WrappedText(problem, style: .footnote, color: .systemRed)
                }
                buttons
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
        }
        .background(Theme.bg.ignoresSafeArea())
        // Pushed in a tab: room for `CedarTabBar` (`reservedHeight`).
        .safeAreaPadding(.bottom, CedarTabBar.reservedHeight)
        .navigationTitle(String(localized: "Custom style"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private var nameField: some View {
        TextField(String(localized: "My style"), text: $name)
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Theme.ghostBorder, lineWidth: 1)
                .allowsHitTesting(false))
            .onChange(of: name) { _, text in
                let cut = TextLimit.cut(text, OrderPrefs.maxStyleName)
                if cut != text { name = cut }
            }
    }

    private var colorsBlock: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(String(localized: "Colors"))
                .font(.headline)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .top), count: 4), spacing: 18) {
                ForEach(colors.indices, id: \.self) { index in
                    swatch(index)
                }
            }
            Text(String(localized: "Tap a color to change it."))
                .font(.footnote)
                .foregroundStyle(Color.secondary)
        }
    }

    /// The system colour well itself (its own tap target and picker sheet), drawn larger: ✗ a
    /// hidden picker under a painted circle, which only a real phone could prove tappable.
    private func swatch(_ index: Int) -> some View {
        VStack(spacing: 8) {
            ColorPicker(Self.partLabel(index), selection: $colors[index], supportsOpacity: false)
                .labelsHidden()
                .scaleEffect(1.5)
                .frame(width: 44, height: 44)
            Text(Self.partLabel(index))
                .font(.caption)
                .multilineTextAlignment(.center)
                // A wrapped label in a VStack can be squeezed to one cut line (trap #47d).
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity)
    }

    /// The parts in the app's language, in `OrderPrefs.styleParts` order (those stay English: the
    /// drafting team reads them). "Flooring", ✗ "Floor": that key is a storey ("Etage").
    private static func partLabel(_ index: Int) -> String {
        switch index {
        case 0: return String(localized: "Wall")
        case 1: return String(localized: "Flooring")
        case 2: return String(localized: "Outdoor")
        case 3: return String(localized: "Bedroom")
        case 4: return String(localized: "Wet space")
        case 5: return String(localized: "Pool")
        default: return String(localized: "Background")
        }
    }

    private var buttons: some View {
        VStack(spacing: 6) {
            Button {
                save()
            } label: {
                HStack {
                    if saving {
                        ProgressView().tint(Theme.onAccent)
                    } else {
                        Text(String(localized: "Save style"))
                            .font(.headline)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
            }
            .buttonStyle(FogPrimary(busy: saving))
            Button {
                onUploadFile()
            } label: {
                Text(String(localized: "Upload a sample file instead"))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.accentText)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.plain)
        }
        .disabled(saving)
    }

    private func save() {
        saving = true
        problem = nil
        let hexes = colors.map(StylePlan.hex)
        let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let styleName = typed.isEmpty ? String(localized: "My style") : typed
        let png = StylePlan.png(name: styleName, hexes: hexes)
        Task { @MainActor in
            defer { saving = false }
            if let refusal = await onSave(png, styleName, hexes) {
                problem = refusal
            } else {
                dismiss()
            }
        }
    }
}

/// The sample plan on screen: the same drawing the saved picture carries (`StylePlan.draw`).
struct StylePlanSample: View {
    let colors: [Color]

    var body: some View {
        let hexes = colors.map(StylePlan.hex)
        return Canvas { context, size in
            context.withCGContext { cg in
                StylePlan.draw(cg, in: CGRect(origin: .zero, size: size), hexes: hexes)
            }
        }
    }
}

/// A small floor plan in a custom style's seven colours (`OrderPrefs.styleParts` order: wall,
/// floor, outdoor, bedroom, wet space, pool, background), and the PNG the server keeps.
enum StylePlan {
    static func color(_ hex: String) -> Color {
        Color(uiColor: uiColor(hex))
    }

    static func uiColor(_ hex: String) -> UIColor {
        let value = UInt32(hex, radix: 16) ?? 0
        // One channel a line (type-check time).
        let red = CGFloat((value >> 16) & 0xFF) / 255
        let green = CGFloat((value >> 8) & 0xFF) / 255
        let blue = CGFloat(value & 0xFF) / 255
        return UIColor(red: red, green: green, blue: blue, alpha: 1)
    }

    /// "3F4753" (sRGB; a wide-gamut pick is clamped).
    static func hex(_ color: Color) -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        func byte(_ part: CGFloat) -> Int { Int((min(max(part, 0), 1) * 255).rounded()) }
        return String(format: "%02X%02X%02X", byte(r), byte(g), byte(b))
    }

    static func draw(_ cg: CGContext, in rect: CGRect, hexes: [String]) {
        guard hexes.count == OrderPrefs.styleParts.count else { return }
        let w = rect.width, h = rect.height
        func box(_ x: CGFloat, _ y: CGFloat, _ bw: CGFloat, _ bh: CGFloat) -> CGRect {
            CGRect(x: rect.minX + x * w, y: rect.minY + y * h, width: bw * w, height: bh * h)
        }
        func fill(_ part: Int, _ area: CGRect) {
            cg.setFillColor(uiColor(hexes[part]).cgColor)
            cg.fill(area)
        }
        fill(6, rect)
        // Outdoor (deck) with the pool, right of the house.
        fill(2, box(0.62, 0.08, 0.32, 0.84))
        fill(5, box(0.70, 0.50, 0.16, 0.32))
        let living = box(0.06, 0.08, 0.56, 0.48)
        let bedroom = box(0.06, 0.56, 0.34, 0.36)
        let wet = box(0.40, 0.56, 0.22, 0.36)
        fill(1, living)
        fill(3, bedroom)
        fill(4, wet)
        cg.setStrokeColor(uiColor(hexes[0]).cgColor)
        cg.setLineWidth(max(2, w * 0.012))
        for room in [living, bedroom, wet] {
            cg.stroke(room)
        }
    }

    /// The picture saved as the own style: name, plan, then each colour with its English name and
    /// hex — what the drafting team works from. Flat colours: a few hundred KB at most (limit 5 MB).
    static func png(name: String, hexes: [String]) -> Data {
        let plan = CGRect(x: 40, y: 100, width: 800, height: 600)
        let row: CGFloat = 44
        let size = CGSize(width: 880, height: plan.maxY + 30 + row * CGFloat(hexes.count) + 30)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        let text: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 22), .foregroundColor: UIColor.black]
        let title: [NSAttributedString.Key: Any] = [.font: UIFont.boldSystemFont(ofSize: 34), .foregroundColor: UIColor.black]
        return UIGraphicsImageRenderer(size: size, format: format).pngData { context in
            let cg = context.cgContext
            UIColor.white.setFill()
            cg.fill(CGRect(origin: .zero, size: size))
            (name as NSString).draw(at: CGPoint(x: 40, y: 36), withAttributes: title)
            draw(cg, in: plan, hexes: hexes)
            cg.setStrokeColor(UIColor(white: 0.8, alpha: 1).cgColor)
            cg.setLineWidth(1)
            cg.stroke(plan)
            for (index, hex) in hexes.enumerated() where index < OrderPrefs.styleParts.count {
                let y = plan.maxY + 30 + row * CGFloat(index)
                let chip = CGRect(x: 40, y: y, width: 30, height: 30)
                cg.setFillColor(uiColor(hex).cgColor)
                cg.fill(chip)
                cg.stroke(chip)
                ("\(OrderPrefs.styleParts[index])  #\(hex)" as NSString).draw(at: CGPoint(x: 84, y: y + 2), withAttributes: text)
            }
        }
    }
}
