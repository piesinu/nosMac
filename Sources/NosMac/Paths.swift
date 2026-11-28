import Foundation

/// Every location the launcher reads or writes. One place, so nothing else
/// hard-codes Application Support paths.
enum Paths {
    static let root: URL = {
        if let override = ProcessInfo.processInfo.environment["NOSMAC_SUPPORT"] {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let root = support.appendingPathComponent("nosMac", isDirectory: true)
        migrate(from: support.appendingPathComponent("NosLauncher", isDirectory: true), to: root)
        return root
    }()

    /// The app used to be called NosLauncher. Move its data (engine, prefix, game) into place
    /// once — a rename, not a copy — and rename the marker files it kept.
    private static func migrate(from old: URL, to new: URL) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: old.path), !fm.fileExists(atPath: new.path),
              (try? fm.moveItem(at: old, to: new)) != nil else { return }
        let renames = [
            ("wine/.noslauncher-version", "wine/.nosmac-version"),
            ("prefix/drive_c/NosTale/.noslauncher_build", "prefix/drive_c/NosTale/.nosmac_build"),
            ("prefix/drive_c/NosTale/.noslauncher_hashes.json", "prefix/drive_c/NosTale/.nosmac_hashes.json"),
        ]
        for (a, b) in renames {
            try? fm.moveItem(at: new.appendingPathComponent(a), to: new.appendingPathComponent(b))
        }
    }

    static var cache: URL { root.appendingPathComponent("cache", isDirectory: true) }
    /// Mach9 Wine tree (contains bin/wine).
    static var wine: URL { root.appendingPathComponent("wine", isDirectory: true) }
    static var wineBinary: URL { wine.appendingPathComponent("bin/wine") }
    static var wineserverBinary: URL { wine.appendingPathComponent("bin/wineserver") }
    static var prefix: URL { root.appendingPathComponent("prefix", isDirectory: true) }
    static var driveC: URL { prefix.appendingPathComponent("drive_c", isDirectory: true) }
    /// C:\NosTale
    static var game: URL { driveC.appendingPathComponent("NosTale", isDirectory: true) }
    /// C:\NosMac (our Windows-side helpers, e.g. gfpipe.exe and the auth file)
    static var helperDir: URL { driveC.appendingPathComponent("NosMac", isDirectory: true) }
    static var compatdbFile: URL { root.appendingPathComponent("compatdb.txt") }
    static var settingsFile: URL { root.appendingPathComponent("settings.json") }
    static var logs: URL { root.appendingPathComponent("logs", isDirectory: true) }

    /// Logs can contain Gameforge error replies, so only your user may read them.
    static func ensureLogs() throws {
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: logs.path)
    }

    static func ensure(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
}
