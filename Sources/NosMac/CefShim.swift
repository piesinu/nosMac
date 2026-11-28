import Foundation

/// Puts helper/cefshim's proxy `libcef.dll` in front of NosTale's real Chromium
/// (renamed `libcef_orig.dll`). The proxy forwards everything and only adds Chromium's
/// `in-process-gpu` switch, which lets the in-game shop draw under Wine.
///
/// It's built against one CEF version. If a game update ships another, `apply()` leaves
/// the game untouched and returns false.
enum CefShim {
    static let builtFor = "109.1.18+"
    private static var dll: URL { Paths.game.appendingPathComponent("libcef.dll") }
    private static var orig: URL { Paths.game.appendingPathComponent("libcef_orig.dll") }
    /// Current marker, plus the one proxies installed before the rename carry.
    private static let markers = [Data("nosmac_cefshim_version".utf8), Data("noslauncher_cefshim_version".utf8)]
    /// The real CEF 109 libcef.dll is ~167 MB; anything this small is never the real one.
    private static let minRealSize = 50 << 20

    private static func size(_ url: URL) -> Int {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
    }

    /// True when libcef.dll is our proxy.
    static var isInstalled: Bool {
        guard size(dll) < 4 << 20, let data = try? Data(contentsOf: dll) else { return false }
        return markers.contains { data.range(of: $0) != nil }
    }

    /// Installs the proxy. Returns false if this game's CEF isn't the one it was built for.
    @discardableResult
    static func apply() throws -> Bool {
        let fm = FileManager.default
        guard let bundled = Bundle.main.url(forResource: "libcef", withExtension: "dll") else { throw RunError.helperMissing }
        if !isInstalled {
            guard fm.fileExists(atPath: dll.path) else { return false }
            // Only ever move the genuine, full-size Chromium DLL aside.
            guard size(dll) >= minRealSize, try fileContains(dll, Data(builtFor.utf8)) else { return false }
            if fm.fileExists(atPath: orig.path) { try fm.removeItem(at: orig) }
            try fm.moveItem(at: dll, to: orig)
        } else if !(try fileContains(orig, Data(builtFor.utf8))) {
            remove()
            return false
        }
        // Refresh the proxy (it may have changed with a launcher update). Copy next to it
        // first, then swap, so libcef.dll is never missing.
        let temp = Paths.game.appendingPathComponent("libcef.dll.new")
        try? fm.removeItem(at: temp)
        try fm.copyItem(at: bundled, to: temp)
        if fm.fileExists(atPath: dll.path) {
            _ = try fm.replaceItemAt(dll, withItemAt: temp)
        } else {
            try fm.moveItem(at: temp, to: dll)
        }
        return true
    }

    /// Restores the real libcef.dll (before game updates, or when the option is off).
    static func remove() {
        let fm = FileManager.default
        guard isInstalled, fm.fileExists(atPath: orig.path), size(orig) >= minRealSize else { return }
        try? fm.removeItem(at: dll)
        try? fm.moveItem(at: orig, to: dll)
    }

    /// Streams the file looking for `needle` (the CEF version string sits deep in the 167 MB DLL).
    private static func fileContains(_ url: URL, _ needle: Data) throws -> Bool {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var carry = Data()
        while let chunk = try h.read(upToCount: 8 << 20), !chunk.isEmpty {
            let window = carry + chunk
            if window.range(of: needle) != nil { return true }
            carry = window.suffix(needle.count)
        }
        return false
    }
}
