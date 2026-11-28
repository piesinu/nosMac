import Foundation

/// Every location the launcher reads or writes. One place, so nothing else
/// hard-codes Application Support paths.
enum Paths {
    static let root: URL = {
        if let override = ProcessInfo.processInfo.environment["NOSMAC_SUPPORT"] {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("nosMac", isDirectory: true)
    }()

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
