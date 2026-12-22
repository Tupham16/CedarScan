import ImageIO
import PDFKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

// F9 "My brand" (2.79, owner 20/10; mockups `PLAN-GIAO-DIEN-mockups\f9\`). Server: order-webapp
// `src/lib/brand.ts`. The customer saves a logo once and a default colour style; every order then
// gets the logo (the order form has a per-order switch) and the form pre-selects the style when
// "Color floor plan" is on.
// Plans carry no logo unless the customer asks (owner, F4): saving one here is that request.
//
// F9b "Order defaults" (2.79.4, owner 03/11; mockups `PLAN-GIAO-DIEN-mockups\f9b\`): the screen also
// sets what every order form starts with (presets): the colour style or Black & white (= no colour),
// 3D, site plan + its style, CAD; ✗ express. Saved presets win; never saved = the last order's
// choices, as before (server `withPresets`). A colour default now ticks Color (reverses F9). The
// customer can upload their own style: the colour style "custom" of their catalog, usable at once.
// Colour is free since 03/11: every price shown here is the catalog's, ✗ written in the app.
//
// V6 (22/12; mockup `v6-styles\`): "Floor plan style" and "Site plan style", each with up to 10 of the
// customer's own styles; the default site plan style is saved also when site plan is not always added.

/// The colour add-on and the style a form pre-selects for it. Shared by `DefaultsView`, `OrderSheet`
/// and `AddToOrderSheet`. No agency styles (owner 21/10): a customer who asks gets a custom one.
enum BrandStyles {
    static let colorAddonId = "color"
    static let sitePlanAddonId = "siteplan"
    /// F9b: Order defaults' Black & white tile = no colour (the plain 2D plan). App-only, never sent.
    static let bwId = "bw"
    /// F9b: the customer's first own style (server `OWN_STYLE_ID`); V6: the others are "own-…".
    static let ownStyleId = "custom"
    /// F9b: what presets may hold (server `PRESET_ADDONS`; ✗ express: it depends on the home).
    static let presetAddonIds: Set<String> = [colorAddonId, sitePlanAddonId, "dwg"]

    /// The saved default style of this add-on (colour, V6 site plan) when `list` offers it.
    static func preferred(_ brand: BrandSettings?, for addonId: String, in list: [CatalogTemplate]) -> String? {
        let saved: String?
        switch addonId {
        case colorAddonId: saved = brand?.styleId
        case sitePlanAddonId: saved = brand?.sitePlanStyleId
        default: saved = nil
        }
        guard let saved, list.contains(where: { $0.id == saved }) else { return nil }
        return saved
    }
}

/// What a new order form starts with: packages, add-ons and their styles.
struct OrderPresets: Equatable {
    var packageIds: Set<String>
    var addonIds: Set<String>
    /// addonId → templateId, for the chosen add-ons with styles.
    var templates: [String: String]
}

extension OrderPresets {
    /// The catalog's `defaults` (F9b: the saved presets, else the last order's choices) checked
    /// against what it sells now. `OrderSheet.loadCatalog` and Order defaults both read this one, so
    /// the screen shows what the form opens with.
    init(_ catalog: CatalogResponse) {
        // Điền mặc định gói: `packageIds` (app mới) > `packageId` (default cũ) > gói default > gói đầu.
        let d = catalog.defaults
        let validPkgIds = Set(catalog.packages.map(\.id))
        var pkgs = Set((d?.packageIds ?? []).filter { validPkgIds.contains($0) })
        if pkgs.isEmpty, let saved = d?.packageId, validPkgIds.contains(saved) {
            pkgs = [saved]
        }
        if pkgs.isEmpty, let def = catalog.packages.first(where: { $0.isDefault })?.id ?? catalog.packages.first?.id {
            pkgs = [def]
        }
        let validAddonIds = Set(catalog.addons.map(\.id))
        let addons = Set((d?.addonIds ?? []).filter { validAddonIds.contains($0) })
        // Mẫu mặc định cho addon đã chọn sẵn + có picker: lấy mẫu lần trước nếu còn hợp lệ, không
        // thì mẫu đầu. Addon chưa chọn thì để trống — tự chọn mẫu đầu khi khách bật (xem toggle).
        // F9: the saved default style comes first (colour; V6: site plan too).
        var tpls: [String: String] = [:]
        for addon in catalog.addons {
            guard let templates = addon.templates, !templates.isEmpty, addons.contains(addon.id) else { continue }
            let saved = d?.templates?[addon.id]
            let brandStyle = BrandStyles.preferred(catalog.brand, for: addon.id, in: templates)
            tpls[addon.id] = brandStyle ?? ((saved != nil && templates.contains { $0.id == saved }) ? saved! : templates.first!.id)
        }
        self.init(packageIds: pkgs, addonIds: addons, templates: tpls)
    }

    /// PUT account/brand `presets`: only what presets may hold, in catalog order (the server gives
    /// apps before multi-package `packageIds[0]` as their one package).
    func json(in catalog: CatalogResponse) -> [String: Any] {
        let addons = catalog.addons.map(\.id).filter { addonIds.contains($0) && BrandStyles.presetAddonIds.contains($0) }
        return [
            "packageIds": catalog.packages.map(\.id).filter { packageIds.contains($0) },
            "addonIds": addons,
            "templates": templates.filter { addons.contains($0.key) },
        ]
    }
}

/// The Defaults tab (V5, 2.80; mockup `redesign/` "Defaults"). Until 2.79.6 `MyBrandView`, pushed
/// from Account → Order defaults.
///
/// Two kinds of rows:
///  - ON THIS PHONE (`OrderPrefs`, `@AppStorage`): units, language, paper size, orientation, floor
///    naming, the note for every order, and "always add" for add-ons the server's presets cannot
///    hold. They work signed out. `OrderSheet` reads them when a form opens.
///  - ON THE SERVER, as before (F9 / F9b): logo, default style, and the presets (3D, site plan, CAD).
///    Shown once the catalog is read; signed out = one line asking to sign in.
struct DefaultsView: View {
    /// A tab root reads the environment safely (as `AccountView`).
    @EnvironmentObject private var account: AccountStore
    @Environment(\.scenePhase) private var scenePhase

    @AppStorage(OrderPrefs.unitKey) private var unitSystem = ""
    @AppStorage(OrderPrefs.languageKey) private var language = ""
    @AppStorage(OrderPrefs.paperKey) private var paperSize = ""
    @AppStorage(OrderPrefs.orientationKey) private var orientation = ""
    @AppStorage(OrderPrefs.floorNamingKey) private var floorNaming = ""
    @AppStorage(OrderPrefs.noteKey) private var note = ""
    @AppStorage(OrderPrefs.alwaysAddKey) private var alwaysAdd = ""

    /// The parts of the screen: where a refusal shows, which file goes up.
    private enum Part {
        case logo, style, sitePlan, extras
    }

    @State private var catalog: CatalogResponse?
    @State private var brand = BrandSettings.empty
    /// F9b: what every order form starts with, as the form opens. Each change saves the whole set.
    @State private var presets = OrderPresets(packageIds: [], addonIds: [], templates: [:])
    @State private var loadError: String?
    /// A settings save is out: the controls wait for it (two quick changes must not cross).
    @State private var saving = false
    /// The file going up (logo or an own style); the controls wait for it too.
    @State private var uploading: Part?
    /// The last refusal, shown in the section of the control that met it.
    @State private var problem: (part: Part, text: String)?
    /// The file menu and pickers below serve the logo and both kinds of own style: the one asked for.
    @State private var fileTarget = Part.logo
    @State private var showFileMenu = false
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var photoItem: PhotosPickerItem?
    /// V5: the style editor is pushed.
    @State private var showEditor = false
    /// Counts the changes sent to the server: a catalog read that began before one is old news
    /// (`load`).
    @State private var edits = 0
    /// The account the catalog on screen belongs to (`.task` below).
    @State private var loadedFor: String?

    private static let maxFileBytes = 5 * 1024 * 1024

    private var busy: Bool { saving || uploading != nil }

    private var colorAddon: CatalogAddon? {
        catalog?.addons.first { $0.id == BrandStyles.colorAddonId }
    }

    /// V6: false = a server that keeps one colour sample only, and no site plan style.
    private var keepsOwnStyles: Bool { brand.ownStyles != nil }

    private var styles: [CatalogTemplate] { styles(for: BrandStyles.colorAddonId) }
    private var sitePlanStyles: [CatalogTemplate] { styles(for: BrandStyles.sitePlanAddonId) }

    /// An add-on's styles as the server lists them for this customer: their own first — made from
    /// `brand`, so an upload or a removal shows at once.
    private func styles(for addonId: String) -> [CatalogTemplate] {
        let listed = (catalog?.addons.first { $0.id == addonId }?.templates ?? [])
            .filter { $0.own != true && $0.id != BrandStyles.ownStyleId }
        guard !listed.isEmpty else { return [] }
        if let saved = brand.ownStyles {
            let own = saved.filter { $0.addonId == addonId }.map {
                CatalogTemplate(id: $0.id, name: $0.name, imageUrl: $0.url, contentType: $0.contentType, own: true)
            }
            return own + listed
        }
        guard addonId == BrandStyles.colorAddonId, let sample = brand.styleSample else { return listed }
        let own = CatalogTemplate(id: BrandStyles.ownStyleId, name: sample.name,
                                  imageUrl: sample.url, contentType: sample.contentType, own: true)
        return [own] + listed
    }

    /// F9b: no colour = the plain 2D plan, first in the row (its picture is the server's).
    private var bwTile: CatalogTemplate {
        CatalogTemplate(id: BrandStyles.bwId, name: String(localized: "Default"), imageUrl: colorAddon?.bwImageUrl, contentType: nil)
    }

    /// The package every order has unless the customer picks others (2D).
    private var basePackageId: String? {
        guard let packages = catalog?.packages else { return nil }
        return (packages.first(where: \.isDefault) ?? packages.first)?.id
    }

    /// "Add to every order": the other packages (3D) …
    private var extraPackages: [CatalogPackage] {
        (catalog?.packages ?? []).filter { $0.id != basePackageId }
    }

    /// … and every add-on the catalog sells (V5: also Express, GLA report, Virtual Tour: kept on
    /// this phone, `alwaysBinding`). Colour with styles is the Style row, ✗ a switch here.
    private var extraAddons: [CatalogAddon] {
        (catalog?.addons ?? []).filter { $0.id != BrandStyles.colorAddonId || styles.isEmpty }
    }

    var body: some View {
        NavigationStack {
            form
                .navigationTitle(String(localized: "Defaults"))
                .navigationDestination(isPresented: $showEditor) {
                    StyleEditorView(
                        onSave: { png, name in await saveCustomStyle(png, name: name) },
                        onUploadFile: {
                            showEditor = false
                            // After the pop: a dialog asked for while the screen is leaving can be dropped.
                            Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(600))
                                openFileMenu(.style)
                            }
                        }
                    )
                }
        }
        // Another account = another logo, style and presets: nothing of the old one stays on screen.
        // 🔴 Wiped ONLY for another account: `.task` can run again when the tab comes back (as
        // `OrdersView.loadedCustomerId`) — a wipe each time blinked the server rows away, and a
        // save tapped meanwhile (style editor) found no catalog and did nothing.
        .task(id: account.customer?.id) {
            let id = account.customer?.id
            if let id { OrderPrefs.adopt(owner: id) }
            if loadedFor != id {
                catalog = nil
                loadedFor = id
            }
            loadError = nil
            await load()
        }
        // Prices and styles are read again when the app comes back to the front.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await load() } }
        }
    }

    private var form: some View {
        List {
            floorPlanSection
            if catalog != nil, !extraPackages.isEmpty || !extraAddons.isEmpty {
                extrasSection
            }
            noteSection
            if catalog == nil {
                serverStateSection
            } else {
                if !styles.isEmpty {
                    styleSection
                }
                // A server that cannot keep a site plan style: only the "always add" one can change.
                if !sitePlanStyles.isEmpty, keepsOwnStyles || presets.addonIds.contains(BrandStyles.sitePlanAddonId) {
                    sitePlanSection
                }
            }
        }
        .fogScreen()
        // The note field has no Done key (Return = a new line): a scroll puts the keyboard away.
        .scrollDismissesKeyboard(.immediately)
        // Tab roots get no room from the TabView's inset (`tabRootBarRoom`).
        .tabRootBarRoom()
        .confirmationDialog(fileMenuTitle, isPresented: $showFileMenu,
                            titleVisibility: fileTarget == .logo ? .hidden : .visible) {
            // A picker opened while the action sheet is still leaving can be dropped: one beat later.
            Button(String(localized: "Choose from Photos")) { present { showPhotos = true } }
            Button(String(localized: "Choose from Files")) { present { showFiles = true } }
            if fileTarget == .logo, brand.logo != nil {
                Button(String(localized: "Remove logo"), role: .destructive) { removeLogo() }
            }
            Button(String(localized: "Cancel"), role: .cancel) {}
        } message: {
            if fileTarget != .logo {
                Text(String(localized: "PNG, JPG or PDF, up to 5 MB."))
            }
        }
        .photosPicker(isPresented: $showPhotos, selection: $photoItem, matching: .images)
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            photoItem = nil
            let part = fileTarget
            Task { await uploadPhoto(item, as: part) }
        }
        // An own style is a plan to look at: no SVG (iOS cannot show one; the server refuses it).
        .fileImporter(isPresented: $showFiles,
                      allowedContentTypes: fileTarget == .logo ? [.png, .jpeg, .svg, .pdf] : [.png, .jpeg, .pdf],
                      allowsMultipleSelection: false) { result in
            guard case .success(let urls) = result, let url = urls.first else { return }
            let part = fileTarget
            Task { await uploadFile(url, as: part) }
        }
    }

    private var fileMenuTitle: String {
        switch fileTarget {
        case .style: return String(localized: "Floor plan style")
        case .sitePlan: return String(localized: "Site plan style")
        case .logo, .extras: return String(localized: "Your logo")
        }
    }

    // MARK: Sections

    /// Section title, as the order form's: 13pt semibold grey, sentence case (concrete colour:
    /// `.secondary` in a header renders one level fainter, trap #47a).
    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Color.secondary)
            .textCase(nil)
    }

    /// On this phone, except the logo (server; only once the catalog is read).
    private var floorPlanSection: some View {
        Section {
            Group {
                unitsPicker
                Picker(String(localized: "Language"), selection: languageBinding) {
                    ForEach(OrderPrefs.languageOptions, id: \.self) { lang in
                        // `verbatim`: a system-made name (N16), ✗ a catalog key.
                        Text(verbatim: OrderPrefs.languageLabel(lang)).tag(lang)
                    }
                }
                paperPickers
                LabeledContent(String(localized: "Floor naming style")) {
                    TextField(String(localized: "e.g. Level 1"), text: $floorNaming)
                        .multilineTextAlignment(.trailing)
                        .onChange(of: floorNaming) { _, text in
                            let cut = TextLimit.cut(text, OrderPrefs.maxFloorNaming)
                            if cut != text { floorNaming = cut }
                        }
                }
                if catalog != nil {
                    logoRows
                }
            }
            .listRowBackground(Theme.card)
        } header: {
            VStack(alignment: .leading, spacing: 14) {
                WrappedText(String(localized: "Used for every new order. Saved automatically."),
                            style: .subheadline, color: .secondaryLabel)
                sectionHeader(String(localized: "Floor plan"))
            }
            .textCase(nil)
        } footer: {
            if catalog != nil {
                Text(brand.logo == nil
                     ? String(localized: "PNG, JPG, SVG or PDF, up to 5 MB.")
                     : String(localized: "You can still turn it off on each order."))
            }
        }
    }

    private var unitsPicker: some View {
        Picker(String(localized: "Units"), selection: $unitSystem) {
            // Never chosen: the first order asks (`OrderSheet.unitsSection`).
            if unitSystem.isEmpty {
                Text(verbatim: "—").tag("")
            }
            Text(String(localized: "Metric (m)")).tag("metric")
            Text(String(localized: "Imperial (ft)")).tag("imperial")
            Text(String(localized: "Both (ft & m)")).tag("both")
        }
    }

    /// Not chosen ("—") = the order says nothing about it (`OrderPrefs.composedNote`).
    @ViewBuilder
    private var paperPickers: some View {
        Picker(String(localized: "Paper size"), selection: $paperSize) {
            Text(verbatim: "—").tag("")
            ForEach(OrderPrefs.paperSizes, id: \.self) { size in
                Text(verbatim: size).tag(size)
            }
        }
        Picker(String(localized: "Orientation"), selection: $orientation) {
            Text(verbatim: "—").tag("")
            Text(String(localized: "Landscape")).tag("Landscape")
            Text(String(localized: "Portrait")).tag("Portrait")
        }
    }

    /// The saved language, else the region's — what an order form would send.
    private var languageBinding: Binding<String> {
        Binding(
            get: { OrderPrefs.languageOptions.contains(language) ? language : OrderPrefs.regionLanguage() },
            set: { language = $0 }
        )
    }

    private var noteSection: some View {
        Section {
            TextField(String(localized: "Anything we should know?"), text: $note, axis: .vertical)
                .lineLimit(3...6)
                .onChange(of: note) { _, text in
                    let cut = TextLimit.cut(text, OrderPrefs.maxDefaultNote)
                    if cut != text { note = cut }
                }
                .listRowBackground(Theme.card)
        } header: {
            sectionHeader(String(localized: "Note for every order"))
        }
    }

    /// No catalog on screen: signed out, still reading, or the read failed.
    private var serverStateSection: some View {
        Section {
            Group {
                if account.customer == nil {
                    WrappedText(String(localized: "Sign in to set your logo, add-ons and style."),
                                style: .subheadline, color: .secondaryLabel)
                } else if let loadError {
                    WrappedText(loadError, style: .subheadline, color: .secondaryLabel)
                    Button(String(localized: "Retry")) {
                        self.loadError = nil
                        Task { await load() }
                    }
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                }
            }
            .listRowBackground(Theme.card)
        }
    }

    @ViewBuilder
    private var logoRows: some View {
        Button {
            openFileMenu(.logo)
        } label: {
            HStack(spacing: 14) {
                BrandLogoThumb(logo: brand.logo)
                    .frame(width: 92, height: 56)
                if uploading == .logo {
                    ProgressView()
                    Text(String(localized: "Uploading…"))
                        .foregroundStyle(Color.secondary)
                } else {
                    Text(brand.logo == nil ? String(localized: "Add your logo") : String(localized: "Change logo"))
                        .fontWeight(.medium)
                        .foregroundStyle(Theme.accentText)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(busy)
        if brand.logo != nil {
            Toggle(String(localized: "Add my logo to every plan"), isOn: addLogoBinding)
                .disabled(busy)
        }
        problemRow(.logo)
    }

    private var styleSection: some View {
        Section {
            Group {
                TemplatePicker(templates: [bwTile] + styles, selection: styleBinding,
                               onDelete: { removeStyle($0.id, in: .style) })
                addStyleRow(.style)
                problemRow(.style)
            }
            .disabled(busy)
            .listRowBackground(Theme.card)
        } header: {
            sectionHeader(String(localized: "Floor plan style"))
        } footer: {
            // A price sentence: read whole in every language (trap #44).
            WrappedText(styleFooter, style: .footnote, color: .secondaryLabel)
        }
    }

    /// V6: shown whether or not site plan is always added.
    private var sitePlanSection: some View {
        Section {
            Group {
                TemplatePicker(templates: sitePlanStyles, selection: sitePlanBinding,
                               onDelete: { removeStyle($0.id, in: .sitePlan) })
                if keepsOwnStyles {
                    addStyleRow(.sitePlan)
                }
                problemRow(.sitePlan)
            }
            .disabled(busy)
            .listRowBackground(Theme.card)
        } header: {
            sectionHeader(String(localized: "Site plan style"))
        } footer: {
            WrappedText(String(localized: "Used when an order has a site plan."), style: .footnote, color: .secondaryLabel)
        }
    }

    /// What a colour style costs, from the catalog (free since 03/11).
    private var styleFooter: String {
        let price = colorAddon?.price ?? 0
        return price == 0
            ? String(localized: "Black & white and color styles are included.")
            : String(localized: "Black & white is included. Each color style adds $\(price) to an order.")
    }

    /// V6 (mockup "+ Add your own style"). Floor plan: the style editor (seven colours), a file one
    /// tap further ("Upload a sample file instead" there). Site plan: a file (Photos, Files).
    private func addStyleRow(_ part: Part) -> some View {
        Button {
            problem = nil
            if part == .style {
                showEditor = true
            } else {
                openFileMenu(part)
            }
        } label: {
            HStack(spacing: 10) {
                if uploading == part {
                    ProgressView()
                    Text(String(localized: "Uploading…"))
                        .foregroundStyle(Color.secondary)
                } else {
                    Image(systemName: "plus")
                        .accessibilityHidden(true)
                    Text(addStyleTitle)
                        // A wrapped label can be squeezed to one cut line (trap #47d).
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .fontWeight(.semibold)
            .foregroundStyle(Theme.accentText)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// A server before V6 keeps one sample: a new one replaces it, and the row says so.
    private var addStyleTitle: String {
        !keepsOwnStyles && brand.styleSample != nil
            ? String(localized: "Change your style")
            : String(localized: "Add your own style")
    }

    /// F9b "Add to every order": priced rows as the order form's add-ons.
    private var extrasSection: some View {
        Section {
            Group {
                ForEach(extraPackages) { pkg in
                    Toggle(isOn: packageBinding(pkg.id)) {
                        priceRow(pkg.name, pkg.price)
                    }
                }
                ForEach(extraAddons) { addon in
                    Toggle(isOn: alwaysBinding(addon)) {
                        priceRow(addon.name, addon.price)
                    }
                }
                problemRow(.extras)
            }
            .disabled(busy)
            .listRowBackground(Theme.card)
        } header: {
            sectionHeader(String(localized: "Always add to my orders"))
        } footer: {
            WrappedText(String(localized: "You can still change these on each order."),
                        style: .footnote, color: .secondaryLabel)
        }
    }

    private func priceRow(_ name: String, _ price: Int) -> some View {
        HStack {
            Text(name)
            Spacer()
            Text(price == 0 ? String(localized: "Free") : "+$\(price)")
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func problemRow(_ part: Part) -> some View {
        if let problem, problem.part == part {
            // German errors wrap: a plain Text can lose its last line (trap #44).
            WrappedText(problem.text, style: .footnote, color: .systemRed)
        }
    }

    // MARK: Settings

    private var addLogoBinding: Binding<Bool> {
        Binding(
            get: { brand.addLogo },
            set: { on in save(["addLogo": on], brand: brand.with(addLogo: on), in: .logo) }
        )
    }

    /// The Default style row: the colour style the form opens with, or Black & white (no colour).
    private var styleSelection: String {
        guard presets.addonIds.contains(BrandStyles.colorAddonId),
              let id = presets.templates[BrandStyles.colorAddonId] else { return BrandStyles.bwId }
        return id
    }

    private var styleBinding: Binding<String?> {
        Binding(
            get: { styleSelection },
            set: { id in
                guard let id, id != styleSelection else { return }
                pickStyle(id)
            }
        )
    }

    /// Black & white = presets without colour; a style = colour on with that style, also saved as
    /// `styleId` (F9: the form picks it when the customer turns colour on).
    private func pickStyle(_ id: String) {
        let color = BrandStyles.colorAddonId
        var next = presets
        if id == BrandStyles.bwId {
            next.addonIds.remove(color)
            next.templates.removeValue(forKey: color)
            save([:], presets: next, in: .style)
        } else {
            next.addonIds.insert(color)
            next.templates[color] = id
            save(["styleId": id], brand: brand.with(styleId: .some(id)), presets: next, in: .style)
        }
    }

    private func packageBinding(_ id: String) -> Binding<Bool> {
        Binding(
            get: { presets.packageIds.contains(id) },
            set: { on in
                var next = presets
                if on {
                    next.packageIds.insert(id)
                } else {
                    next.packageIds.remove(id)
                }
                save([:], presets: next, in: .extras)
            }
        )
    }

    /// Site plan and CAD are the server's presets (`addonBinding`). The rest (Express, GLA report,
    /// Virtual Tour) has no place there (`BrandStyles.presetAddonIds`): kept on this phone, and the
    /// order form adds them when it opens (`OrderSheet.loadCatalog`).
    private func alwaysBinding(_ addon: CatalogAddon) -> Binding<Bool> {
        guard !BrandStyles.presetAddonIds.contains(addon.id) else { return addonBinding(addon) }
        return Binding(
            get: { OrderPrefs.ids(alwaysAdd).contains(addon.id) },
            set: { on in
                var ids = OrderPrefs.ids(alwaysAdd)
                if on {
                    ids.insert(addon.id)
                } else {
                    ids.remove(addon.id)
                }
                alwaysAdd = OrderPrefs.joined(ids)
            }
        )
    }

    /// As `OrderSheet.addonBinding`: switching on an add-on with styles picks the saved one, else
    /// its first.
    private func addonBinding(_ addon: CatalogAddon) -> Binding<Bool> {
        Binding(
            get: { presets.addonIds.contains(addon.id) },
            set: { on in
                var next = presets
                if on {
                    next.addonIds.insert(addon.id)
                    let list = styles(for: addon.id)
                    if next.templates[addon.id] == nil,
                       let first = BrandStyles.preferred(brand, for: addon.id, in: list) ?? list.first?.id {
                        next.templates[addon.id] = first
                    }
                } else {
                    next.addonIds.remove(addon.id)
                    next.templates.removeValue(forKey: addon.id)
                }
                save([:], presets: next, in: .extras)
            }
        )
    }

    /// What an order with a site plan starts with: the "always add" one, else the saved default, else
    /// the first (as the order form picks it).
    private var sitePlanSelection: String? {
        let id = BrandStyles.sitePlanAddonId
        return presets.templates[id] ?? BrandStyles.preferred(brand, for: id, in: sitePlanStyles) ?? sitePlanStyles.first?.id
    }

    private var sitePlanBinding: Binding<String?> {
        Binding(
            get: { sitePlanSelection },
            set: { id in
                guard let id, id != sitePlanSelection else { return }
                pickSitePlanStyle(id)
            }
        )
    }

    /// The default (V6) and, while site plan is always added, the presets' style: the same one.
    private func pickSitePlanStyle(_ id: String) {
        var next: OrderPresets?
        if presets.addonIds.contains(BrandStyles.sitePlanAddonId) {
            next = presets
            next?.templates[BrandStyles.sitePlanAddonId] = id
        }
        if keepsOwnStyles {
            save(["sitePlanStyleId": id], brand: brand.with(sitePlanStyleId: .some(id)), presets: next, in: .sitePlan)
        } else {
            save([:], presets: next, in: .sitePlan)
        }
    }

    /// Reads the catalog (styles, prices, saved settings). With one on screen it is a refresh: not
    /// while a save or an upload is out (its answer is newer), and a failure keeps what is shown.
    private func load() async {
        guard let who = account.customer?.id else { return }
        guard catalog == nil || !busy else { return }
        let seen = edits
        do {
            let result = try await APIClient.shared.brandCatalog()
            // Signed out or another account meanwhile (the `.task(id:)` of that account reads its
            // own), or a save began — even one already answered: this read is older than it.
            guard !Task.isCancelled, account.customer?.id == who else { return }
            guard edits == seen else {
                // Nothing on screen yet: read again, ✗ leave the spinner up.
                if catalog == nil { await load() }
                return
            }
            guard catalog == nil || !busy else { return }
            // A server without F9 has no `brand`: the server rows would not work.
            guard let saved = result.brand else {
                if catalog == nil { loadError = String(localized: "Something went wrong. Please try again.") }
                return
            }
            OrderPrefs.seed(from: result.defaults)
            brand = saved
            presets = OrderPresets(result)
            catalog = result
            loadError = nil
        } catch {
            guard !Task.isCancelled, account.customer?.id == who, catalog == nil else { return }
            loadError = error.localizedDescription
        }
    }

    /// Shows the change at once; the server's answer replaces the brand, a refusal puts the old
    /// values back. `presets` = the whole new set, sent as `presets` (F9b).
    private func save(_ fields: [String: Any], brand changed: BrandSettings? = nil, presets asked: OrderPresets? = nil, in part: Part) {
        guard !saving, let catalog else { return }
        var fields = fields
        // An order needs a package (the server refuses none): the base one when 3D goes off alone.
        // ✗ always adding it: a customer who orders 3D alone would get 2D (+$10, a free-2D credit
        // spent) on every order after any tap here (owner to decide, F9b review R2).
        var next = asked
        if let base = basePackageId, next?.packageIds.isEmpty == true { next?.packageIds = [base] }
        if let next { fields["presets"] = next.json(in: catalog) }
        let before = brand
        let presetsBefore = presets
        if let changed { brand = changed }
        if let next { presets = next }
        saving = true
        edits += 1
        problem = nil
        Task { @MainActor in
            defer { saving = false }
            do {
                brand = try await APIClient.shared.saveBrand(fields)
            } catch {
                var back = brand
                if fields["addLogo"] != nil { back = back.with(addLogo: before.addLogo) }
                if fields["styleId"] != nil { back = back.with(styleId: .some(before.styleId)) }
                if fields["sitePlanStyleId"] != nil { back = back.with(sitePlanStyleId: .some(before.sitePlanStyleId)) }
                brand = back
                if asked != nil { presets = presetsBefore }
                problem = (part, message(for: error))
                // A style or an item left the catalog: what is on screen is old, read it again (the
                // controls wait: a change made meanwhile would be overwritten).
                let code = (error as? APIError)?.code
                if code == "unknown_style" || code == "invalid",
                   let fresh = try? await APIClient.shared.brandCatalog() {
                    show(fresh)
                }
            }
        }
    }

    /// What the server holds now: its catalog, brand and the presets as the order form will open.
    /// Not a catalog without `brand`: the server could not read it, nor the presets (its `defaults`
    /// are then the last order's, and the next tap would save them over the real ones).
    private func show(_ fresh: CatalogResponse) {
        guard let saved = fresh.brand else { return }
        catalog = fresh
        brand = saved
        presets = OrderPresets(fresh)
    }

    // MARK: Files (logo, own styles)

    private func openFileMenu(_ part: Part) {
        problem = nil
        fileTarget = part
        showFileMenu = true
    }

    private func present(_ open: @escaping () -> Void) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            open()
        }
    }

    private func uploadPhoto(_ item: PhotosPickerItem, as part: Part) async {
        uploading = part
        problem = nil
        defer { uploading = nil }
        do {
            let maxBytes = Self.maxFileBytes
            guard let raw = try await item.loadTransferable(type: Data.self),
                  let file = await Task.detached(priority: .userInitiated, operation: {
                      LogoImageEncoder.encode(raw, maxBytes: maxBytes)
                  }).value else {
                problem = (part, String(localized: "Could not read that photo."))
                return
            }
            let name = part == .logo ? "logo" : "style"
            try await upload(file.data, fileName: "\(name).\(file.ext)", contentType: file.mimeType, as: part)
        } catch {
            problem = (part, message(for: error, upload: part))
        }
    }

    private func uploadFile(_ url: URL, as part: Part) async {
        uploading = part
        problem = nil
        defer { uploading = nil }
        // Outside the sandbox (fileImporter): ask for access, give it back after.
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > Self.maxFileBytes {
                problem = (part, String(localized: "This file is larger than 5 MB. Please choose a smaller one."))
                return
            }
            let data = try Data(contentsOf: url)
            guard data.count <= Self.maxFileBytes else {
                problem = (part, String(localized: "This file is larger than 5 MB. Please choose a smaller one."))
                return
            }
            try await upload(data, fileName: url.lastPathComponent, contentType: OrderFileItem.mimeType(for: url), as: part)
        } catch {
            problem = (part, message(for: error, upload: part))
        }
    }

    /// A new own style becomes the default style at once (approved mockups f9b-3, v6-styles).
    private func upload(_ data: Data, fileName: String, contentType: String, as part: Part, title: String? = nil) async throws {
        edits += 1
        switch part {
        case .logo, .extras:
            brand = try await APIClient.shared.uploadBrandLogo(data, fileName: fileName, contentType: contentType)
        case .style where !keepsOwnStyles:
            brand = try await APIClient.shared.uploadStyleSample(data, fileName: fileName, contentType: contentType)
            if styleSelection != BrandStyles.ownStyleId { pickStyle(BrandStyles.ownStyleId) }
        case .style, .sitePlan:
            let addonId = part == .style ? BrandStyles.colorAddonId : BrandStyles.sitePlanAddonId
            let answer = try await APIClient.shared.uploadStyle(data, addonId: addonId, title: title,
                                                                fileName: fileName, contentType: contentType)
            brand = answer.brand
            guard let id = answer.styleId else { return }
            if part == .style {
                pickStyle(id)
            } else {
                pickSitePlanStyle(id)
            }
        }
    }

    /// The style editor's Save: its picture becomes an own style — the same upload as a file, so it
    /// is then the default style. nil = done, else what to show in the editor.
    private func saveCustomStyle(_ png: Data, name: String?) async -> String? {
        guard !busy else {
            return String(localized: "Something went wrong. Please try again.")
        }
        uploading = .style
        problem = nil
        defer { uploading = nil }
        do {
            try await upload(png, fileName: "style.png", contentType: "image/png", as: .style, title: name)
            return nil
        } catch {
            return message(for: error, upload: .style)
        }
    }

    private func removeLogo() {
        guard !busy else { return }
        saving = true
        edits += 1
        problem = nil
        Task { @MainActor in
            do {
                brand = try await APIClient.shared.deleteBrandLogo()
            } catch {
                problem = (.logo, message(for: error))
            }
            saving = false
        }
    }

    /// The viewer's trash (confirmed there).
    private func removeStyle(_ id: String, in part: Part) {
        guard !busy else { return }
        let addonId = part == .sitePlan ? BrandStyles.sitePlanAddonId : BrandStyles.colorAddonId
        saving = true
        edits += 1
        problem = nil
        Task { @MainActor in
            defer { saving = false }
            do {
                if keepsOwnStyles {
                    brand = try await APIClient.shared.deleteStyle(id)
                } else {
                    brand = try await APIClient.shared.deleteStyleSample()
                }
                // As the server does, the add-on stays on with the first style (at once: no tile
                // picked while the read below is out) …
                if presets.templates[addonId] == id {
                    presets.templates[addonId] = styles(for: addonId).first?.id
                }
            } catch {
                // 404 = already gone (another phone): the read below shows it.
                if (error as? APIError)?.statusCode != 404 {
                    problem = (part, message(for: error))
                    return
                }
            }
            // … then what it holds now (it also dropped the style from saved defaults not shown here).
            if let fresh = try? await APIClient.shared.brandCatalog() {
                show(fresh)
            }
        }
    }

    /// The server's refusals this screen can meet, in the app's language (`code`, ✗ the English text).
    private func message(for error: Error, upload part: Part = .logo) -> String {
        switch (error as? APIError)?.code {
        case "too_large": return String(localized: "This file is larger than 5 MB. Please choose a smaller one.")
        case "unsupported_type":
            return part == .logo
                ? String(localized: "Please choose a PNG, JPG, SVG or PDF file.")
                : String(localized: "Please choose a PNG, JPG or PDF file.")
        case "too_many_styles": return String(localized: "You already have 10 styles of your own here. Delete one to add another.")
        case "unknown_style": return String(localized: "This style is no longer available. Please choose another.")
        // Server-side storage down, or an account the app would not show this screen to.
        case "storage", "email_unverified": return String(localized: "Something went wrong. Please try again.")
        default: return error.localizedDescription
        }
    }
}

/// The saved logo as a tile: the picture (PNG / JPEG, the first page of a PDF) on white, as it sits
/// on a plan; SVG shows a file mark (iOS has no SVG decoder). No logo = the "add" tile.
struct BrandLogoThumb: View {
    let logo: BrandLogo?
    @State private var pdfImage: UIImage?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        ZStack {
            if let logo {
                shape.fill(Color.white)
                content(logo)
                    .padding(6)
            } else {
                shape.fill(Theme.thumbBg)
                Image(systemName: "photo.badge.plus")
                    .font(.title3)
                    .foregroundStyle(Theme.accentText)
            }
        }
        .overlay {
            if logo == nil {
                shape.strokeBorder(Theme.ghostBorder, style: StrokeStyle(lineWidth: 1.5, dash: [4]))
            } else {
                shape.strokeBorder(Theme.ghostBorder)
            }
        }
        .accessibilityHidden(true)
        .task(id: logo?.url) { await loadPDF() }
    }

    @ViewBuilder
    private func content(_ logo: BrandLogo) -> some View {
        switch logo.contentType {
        case "image/png", "image/jpeg":
            AsyncImage(url: URL(string: logo.url)) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFit()
                } else if phase.error != nil {
                    fileMark(logo)
                } else {
                    ProgressView()
                        .tint(Color(white: 0.45))
                }
            }
        case "application/pdf":
            if let pdfImage {
                Image(uiImage: pdfImage).resizable().scaledToFit()
            } else {
                fileMark(logo)
            }
        default:
            fileMark(logo)
        }
    }

    private func fileMark(_ logo: BrandLogo) -> some View {
        VStack(spacing: 2) {
            Image(systemName: "doc.richtext")
            Text(verbatim: logo.contentType == "image/svg+xml" ? "SVG" : (logo.contentType == "application/pdf" ? "PDF" : ""))
                .font(.caption2.weight(.semibold))
        }
        .foregroundStyle(Color(white: 0.45))
    }

    private func loadPDF() async {
        guard let logo, logo.contentType == "application/pdf" else {
            pdfImage = nil
            return
        }
        // A page drawn before shows at once; else the file mark while it downloads.
        pdfImage = Self.pdfThumbs.object(forKey: Self.pdfKey(logo.url, Self.logoBox))
        guard pdfImage == nil, let page = await Self.pdfPage(logo.url, box: Self.logoBox), !Task.isCancelled else { return }
        pdfImage = page
    }

    private static let logoBox = CGSize(width: 240, height: 150)

    /// First page of a PDF (a logo; F9b an own style in `TemplatePicker`), ≤ 5 MB, drawn to fit
    /// `box`: downloaded once per URL, box and app run — the tiles reappear often (the order form's
    /// rows, every pop back to Order defaults). nil = the download or the PDF failed.
    static func pdfPage(_ url: String, box: CGSize) async -> UIImage? {
        let key = pdfKey(url, box)
        if let cached = pdfThumbs.object(forKey: key) { return cached }
        guard let address = URL(string: url),
              let data = try? await URLSession.shared.data(from: address).0 else { return nil }
        // Off the main thread: a dense plan drawn at 480 pt would stall the screen.
        guard let thumb = await Task.detached(priority: .userInitiated, operation: {
            PDFDocument(data: data)?.page(at: 0)?.thumbnail(of: box, for: .mediaBox)
        }).value else { return nil }
        pdfThumbs.setObject(thumb, forKey: key)
        return thumb
    }

    private static func pdfKey(_ url: String, _ box: CGSize) -> NSString {
        "\(Int(box.width))x\(Int(box.height)) \(url)" as NSString
    }

    private static let pdfThumbs = NSCache<NSString, UIImage>()
}

/// A photo from the library as a logo file: at most 2048 px on the long side, upright (the photo's
/// orientation applied); PNG when it has transparency (a logo cut-out), else JPEG; a transparent
/// one too big as PNG goes onto white first (✗ black corners in a JPEG). ImageIO decodes only what
/// 2048 px needs (a 48 MP photo would be ~200 MB as a full UIImage). Runs off the main thread.
/// F9b: an own-style photo goes the same way.
enum LogoImageEncoder {
    struct File {
        let data: Data
        let mimeType: String
        let ext: String
    }

    /// At most 2048 px on the long side, upright. V6: also the style viewer's pictures.
    static func downsampled(_ raw: Data) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2048,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let source = CGImageSourceCreateWithData(raw as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    static func encode(_ raw: Data, maxBytes: Int) -> File? {
        guard let cgImage = downsampled(raw) else { return nil }
        let image = UIImage(cgImage: cgImage)
        let alpha = hasAlpha(cgImage)
        if alpha, let png = image.pngData(), png.count <= maxBytes {
            return File(data: png, mimeType: "image/png", ext: "png")
        }
        let opaque = alpha ? onWhite(image) : image
        for quality in [0.9, 0.7, 0.5] as [CGFloat] {
            if let jpeg = opaque.jpegData(compressionQuality: quality), jpeg.count <= maxBytes {
                return File(data: jpeg, mimeType: "image/jpeg", ext: "jpg")
            }
        }
        return nil
    }

    private static func hasAlpha(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .first, .last, .premultipliedFirst, .premultipliedLast: return true
        default: return false
        }
    }

    private static func onWhite(_ image: UIImage) -> UIImage {
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: image.size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: image.size))
            image.draw(at: .zero)
        }
    }
}

extension BrandSettings {
    /// A copy with some fields changed (`.some(nil)` clears a style).
    func with(addLogo: Bool? = nil, styleId: String?? = nil, sitePlanStyleId: String?? = nil) -> BrandSettings {
        BrandSettings(logo: logo, addLogo: addLogo ?? self.addLogo, styleId: styleId ?? self.styleId, styleSample: styleSample,
                      ownStyles: ownStyles, sitePlanStyleId: sitePlanStyleId ?? self.sitePlanStyleId)
    }
}
