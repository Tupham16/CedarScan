import SwiftUI

/// V5 "Defaults" (2.80): what every new order uses, kept on THIS PHONE (UserDefaults; the views read
/// the keys with `@AppStorage`). "" = never chosen.
///
/// What the server knows: units, language and floor naming, but only as fields of a placed order
/// (`seed` copies its last ones here once). It has NO field for paper size, orientation, the note
/// for every order or custom style colours: `composedNote` writes those into the order note as
/// plain English lines for the drafting team. ✗ a new request field without the server (owner).
enum OrderPrefs {
    // No dot in a key: `@AppStorage` watches it by key path (as `AppleSignIn`), and `adopt` / `seed`
    // change these outside the wrappers.
    static let unitKey = "orderPrefs_unitSystem"
    static let languageKey = "orderPrefs_language"
    static let paperKey = "orderPrefs_paperSize"
    static let orientationKey = "orderPrefs_orientation"
    static let floorNamingKey = "orderPrefs_floorNaming"
    static let noteKey = "orderPrefs_note"
    /// Add-on ids the server's presets cannot hold (`BrandStyles.presetAddonIds`), comma-joined.
    static let alwaysAddKey = "orderPrefs_alwaysAdd"
    private static let styleNameKey = "orderPrefs_styleName"
    private static let styleColorsKey = "orderPrefs_styleColors"
    private static let styleOwnerKey = "orderPrefs_styleOwner"
    private static let styleURLKey = "orderPrefs_styleURL"
    private static let ownerKey = "orderPrefs_owner"

    static let units = ["metric", "imperial", "both"]
    /// Sent as written (English, read by the drafting team).
    static let paperSizes = ["A4", "Letter", "4:3"]
    static let orientations = ["Landscape", "Portrait"]

    /// The server keeps `notes` to 2,000 and `floorNaming` to 120 UTF-16 units. The note sent =
    /// the lines below (≤ ~300) + the Defaults note (≤ 600) + this order's note (≤ 1,100).
    static let maxNotes = 2000
    static let maxDefaultNote = 600
    static let maxOrderNote = 1100
    static let maxFloorNaming = 120
    static let maxStyleName = 40

    private static var store: UserDefaults { .standard }

    static var unitSystem: String { store.string(forKey: unitKey) ?? "" }
    static var floorNaming: String { store.string(forKey: floorNamingKey) ?? "" }
    /// The saved drawing language, else the region's (N16).
    static var language: String {
        let saved = store.string(forKey: languageKey) ?? ""
        return languageOptions.contains(saved) ? saved : regionLanguage()
    }

    static func setUnitSystem(_ value: String) {
        store.set(value, forKey: unitKey)
    }

    static func ids(_ joined: String) -> Set<String> {
        Set(joined.split(separator: ",").map(String.init))
    }

    static func joined(_ ids: Set<String>) -> String {
        ids.sorted().joined(separator: ",")
    }

    static var alwaysAdd: Set<String> { ids(store.string(forKey: alwaysAddKey) ?? "") }

    /// Defaults belong to the account that set them: when ANOTHER account signs in on this phone
    /// they are removed (its own last order then seeds units, language and floor naming), ✗ one
    /// customer's units, note or paid add-ons on another's orders. Set while signed out, or before
    /// 2.80 knew an owner: they go to the first account that signs in. Called where a signed-in
    /// account's catalog is read (`OrderSheet.loadCatalog`, `DefaultsView`), before `seed`.
    /// ✗ on sign-out: a 401 signs out too, and the same customer comes back.
    static func adopt(owner: String) {
        let saved = store.string(forKey: ownerKey)
        guard saved != owner else { return }
        if saved != nil {
            [unitKey, languageKey, paperKey, orientationKey, floorNamingKey, noteKey, alwaysAddKey]
                .forEach { store.removeObject(forKey: $0) }
            clearCustomStyle()
        }
        store.set(owner, forKey: ownerKey)
    }

    /// A customer who ordered before 2.80 (or on another phone): the last order's units, language
    /// and floor naming (the catalog's `defaults`) become this phone's, where nothing is chosen yet.
    static func seed(from defaults: OrderDefaults?) {
        guard let defaults else { return }
        if unitSystem.isEmpty, let unit = defaults.unitSystem, units.contains(unit) {
            store.set(unit, forKey: unitKey)
        }
        if store.string(forKey: languageKey) == nil, let language = defaults.language, languageOptions.contains(language) {
            store.set(language, forKey: languageKey)
        }
        if store.string(forKey: floorNamingKey) == nil, let naming = defaults.floorNaming, !naming.isEmpty {
            store.set(TextLimit.cut(naming, maxFloorNaming), forKey: floorNamingKey)
        }
    }

    // MARK: The order note

    /// The note an order sends: the Defaults the server has no field for (English lines), the note
    /// for every order, then this order's own. `colorTemplate` = the colour style on the order,
    /// `ownStyleURL` = the catalog's picture of the own style ("custom").
    @MainActor
    static func composedNote(orderNote: String, colorTemplate: String?, ownStyleURL: String?) -> String {
        var lines: [String] = []
        if let paper = store.string(forKey: paperKey), paperSizes.contains(paper) {
            lines.append("Paper size: \(paper)")
        }
        if let orientation = store.string(forKey: orientationKey), orientations.contains(orientation) {
            lines.append("Orientation: \(orientation)")
        }
        // Only while the server's sample is the picture these colours were saved with (replaced or
        // removed on another phone = the colours describe nothing).
        if colorTemplate == BrandStyles.ownStyleId, let style = customStyle, style.url == ownStyleURL {
            let colors = zip(styleParts, style.colors).map { "\($0) #\($1)" }.joined(separator: ", ")
            lines.append("Custom style \"\(style.name)\": \(colors)")
        }
        let saved = TextLimit.cut((store.string(forKey: noteKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines), maxDefaultNote)
        if !saved.isEmpty { lines.append(saved) }
        let own = orderNote.trimmingCharacters(in: .whitespacesAndNewlines)
        if !own.isEmpty { lines.append(own) }
        return TextLimit.cut(lines.joined(separator: "\n"), maxNotes)
    }

    // MARK: Custom style (the style editor)

    /// The seven colours of a custom style, in this order everywhere (English: the note's words).
    static let styleParts = ["Wall", "Floor", "Outdoor", "Bedroom", "Wet space", "Pool", "Background"]
    static let defaultStyleColors = ["3F4753", "E8D9A8", "C9D9B0", "D2A98C", "BFD8E6", "7FB8D9", "FFFFFF"]

    /// The colours saved with the account's own style ("custom"), for the account that made them:
    /// another account on this phone has another sample on the server.
    /// Main actor: `AccountStore.savedCustomerId` is.
    @MainActor
    /// `url` = the sample picture the server made from them (a new one per upload).
    static var customStyle: (name: String, colors: [String], url: String)? {
        guard let owner = store.string(forKey: styleOwnerKey), owner == AccountStore.savedCustomerId,
              let url = store.string(forKey: styleURLKey),
              let colors = store.stringArray(forKey: styleColorsKey), colors.count == styleParts.count else { return nil }
        return (store.string(forKey: styleNameKey) ?? "", colors, url)
    }

    static func saveCustomStyle(name: String, colors: [String], url: String, owner: String) {
        store.set(name, forKey: styleNameKey)
        store.set(colors, forKey: styleColorsKey)
        store.set(url, forKey: styleURLKey)
        store.set(owner, forKey: styleOwnerKey)
    }

    /// The own style is now a file the customer uploaded, or gone: the colours describe nothing.
    static func clearCustomStyle() {
        [styleNameKey, styleColorsKey, styleURLKey, styleOwnerKey].forEach { store.removeObject(forKey: $0) }
    }

    // MARK: Drawing language (moved from `OrderSheet`, unchanged)

    /// Ngôn ngữ bản vẽ — list cố định (chủ app chốt 2026-07-21). Giá trị gửi lên server = chính chuỗi
    /// này (đội vẽ đọc để biết viết bản vẽ bằng ngôn ngữ/biến thể nào).
    static let languageOptions = [
        "English", "English (UK)", "English (AU)", "English (US/CA)",
        "French", "German", "Czech", "Slovak", "Spanish",
    ]

    /// N16 (2.79): the drawing language until one is saved: the phone's region first, then the app
    /// language. A Québec customer with a French phone got English drawings by default.
    static func regionLanguage() -> String {
        let app = AppLanguage.code
        switch Locale.current.region?.identifier {
        case "US": return "English (US/CA)"
        case "CA": return app == "fr" ? "French" : "English (US/CA)"
        case "AU", "NZ": return "English (AU)"
        case "GB", "IE": return "English (UK)"
        default:
            switch app {
            case "fr": return "French"
            case "de": return "German"
            case "cs": return "Czech"
            case "sk": return "Slovak"
            case "es": return "Spanish"
            default: return "English"
            }
        }
    }

    /// N16 (2.79): an option as the customer reads it — the language's name in the app language,
    /// from the system's own list (nothing to translate), capitalised as a menu item; the English
    /// variants keep their short tag ("Anglais (UK)"): the full region names ran past the closed
    /// picker row, where "…(Vereinigtes…" no longer told UK from US/CA. The TAG stays the English
    /// value: the server stores it, the drafting team reads it. English app: the value itself, as
    /// before. No name from the system: the value.
    static func languageLabel(_ value: String) -> String {
        let app = AppLanguage.code
        guard app != "en" else { return value }
        let locale = Locale(identifier: app)
        let english = locale.localizedString(forLanguageCode: "en")
        let name: String?
        switch value {
        case "English": name = english
        case "English (UK)": name = english.map { "\($0) (UK)" }
        case "English (AU)": name = english.map { "\($0) (AU)" }
        case "English (US/CA)": name = english.map { "\($0) (US/CA)" }
        case "French": name = locale.localizedString(forLanguageCode: "fr")
        case "German": name = locale.localizedString(forLanguageCode: "de")
        case "Czech": name = locale.localizedString(forLanguageCode: "cs")
        case "Slovak": name = locale.localizedString(forLanguageCode: "sk")
        case "Spanish": name = locale.localizedString(forLanguageCode: "es")
        default: name = nil
        }
        guard let name, let first = name.first else { return value }
        return String(first).uppercased(with: locale) + name.dropFirst()
    }
}
