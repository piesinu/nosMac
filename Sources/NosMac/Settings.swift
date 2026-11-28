import Foundation
import Security

struct LauncherSettings: Codable, Equatable {
    /// Stable per install, like the official client's InstallationId.
    var installationId = UUID().uuidString.lowercased()
    var email = ""
    var rememberPassword = true
    var selectedAccountId: String?
    /// NosTale language index: 0 EN, 1 DE, 2 FR, 3 IT, 4 PL, 5 ES, 7 CZ, 8 TR.
    var language = 0
    /// 0 = uncapped (mtld3d `present.maxFps`).
    var fpsCap = 60
    var metalHUD = false
    /// mtld3d's HDR path washes out D3D9 art on EDR (XDR) MacBook screens.
    var hdr = false
    /// Draw the cursor through mtld3d; the hardware path shows it black.
    var softwareCursor = true
    /// "Fix NosMall": put the libcef proxy in place so the in-game shop can draw.
    var inGameShop = true
    var locale = LauncherSettings.gameforgeLocale()

    /// Gameforge requires `^[a-z]{2}-[A-Z]{2}$` (e.g. "pl-PL"). macOS identifiers can be
    /// "pl", "en_PL@calendar=…", "zh-Hans_CN", so build it from parts and validate.
    static func gameforgeLocale(_ raw: String? = nil, current: Locale = .current) -> String {
        if let raw, raw.range(of: "^[a-z]{2}-[A-Z]{2}$", options: .regularExpression) != nil { return raw }
        let lang = (current.language.languageCode?.identifier ?? "en").lowercased()
        let region = (current.region?.identifier ?? "").uppercased()
        let candidate = "\(lang)-\(region.isEmpty ? lang.uppercased() : region)"
        return candidate.range(of: "^[a-z]{2}-[A-Z]{2}$", options: .regularExpression) != nil ? candidate : "en-GB"
    }

    init() {}

    /// Missing keys (from older versions) fall back to defaults instead of failing the whole file.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = LauncherSettings()
        installationId = try c.decodeIfPresent(String.self, forKey: .installationId) ?? d.installationId
        email = try c.decodeIfPresent(String.self, forKey: .email) ?? d.email
        rememberPassword = try c.decodeIfPresent(Bool.self, forKey: .rememberPassword) ?? d.rememberPassword
        selectedAccountId = try c.decodeIfPresent(String.self, forKey: .selectedAccountId)
        language = try c.decodeIfPresent(Int.self, forKey: .language) ?? d.language
        fpsCap = try c.decodeIfPresent(Int.self, forKey: .fpsCap) ?? d.fpsCap
        metalHUD = try c.decodeIfPresent(Bool.self, forKey: .metalHUD) ?? d.metalHUD
        hdr = try c.decodeIfPresent(Bool.self, forKey: .hdr) ?? d.hdr
        softwareCursor = try c.decodeIfPresent(Bool.self, forKey: .softwareCursor) ?? d.softwareCursor
        inGameShop = try c.decodeIfPresent(Bool.self, forKey: .inGameShop) ?? d.inGameShop
        locale = try c.decodeIfPresent(String.self, forKey: .locale) ?? d.locale
    }

    static let languages: [(Int, String)] = [
        (0, "English"), (1, "Deutsch"), (2, "Français"), (3, "Italiano"),
        (4, "Polski"), (5, "Español"), (7, "Čeština"), (8, "Türkçe"),
    ]

    static func load() -> LauncherSettings {
        guard let data = try? Data(contentsOf: Paths.settingsFile),
              var s = try? JSONDecoder().decode(LauncherSettings.self, from: data) else { return LauncherSettings() }
        s.locale = gameforgeLocale(s.locale)
        return s
    }

    func save() {
        try? Paths.ensure(Paths.root)
        if let data = try? JSONEncoder().encode(self) { try? data.write(to: Paths.settingsFile, options: .atomic) }
    }
}

/// Password and session token live in the login Keychain, never on disk.
enum Keychain {
    private static let service = "nosMac"

    /// Entries saved under the app's old name (NosLauncher) are moved over on first read.
    private static let oldService = "NosLauncher"

    static func get(_ account: String) -> String? {
        if let value = read(account, service: service) { return value }
        guard let value = read(account, service: oldService) else { return nil }
        set(value, for: account)
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: oldService,
                       kSecAttrAccount as String: account] as CFDictionary)
        return value
    }

    private static func read(_ account: String, service: String) -> String? {
        var item: CFTypeRef?
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: account, kSecReturnData as String: true,
        ]
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func set(_ value: String?, for account: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)
        guard let value, !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }
}
