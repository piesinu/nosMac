import Foundation

/// Phoenix Bot: a third-party tool for NosTale.
///
/// Using it breaches Gameforge's terms and risks a ban. nosMac just provides the install
/// and launch; nothing in the game is modified.
enum Phoenix {
    private static let installerURL = URL(string: "https://phoenix-bot.xyz/download/installer")!
    private static let setupName = "phoenix_bot_setup.exe"
    /// Folders the setup might place the exe in. The first match wins.
    private static var searchDirs: [URL] {
        [Paths.driveC.appendingPathComponent("PhoenixBot", isDirectory: true),
         Paths.driveC.appendingPathComponent("Program Files/PhoenixBot", isDirectory: true),
         Paths.driveC.appendingPathComponent("Program Files (x86)/PhoenixBot", isDirectory: true)]
    }

    /// Any Phoenix launcher exe the setup wrote (name varies: "Phoenix.exe", "Phoenix Bot.exe"…).
    static var exe: URL? {
        let fm = FileManager.default
        for dir in searchDirs where fm.fileExists(atPath: dir.path) {
            if let names = try? fm.contentsOfDirectory(atPath: dir.path) {
                let hit = names.first { name in
                    name.lowercased().hasSuffix(".exe")
                        && name.lowercased().contains("phoenix")
                        && !name.lowercased().contains("unins")
                }
                if let hit { return dir.appendingPathComponent(hit) }
            }
        }
        return nil
    }

    static var isInstalled: Bool { exe != nil }

    /// Downloads Phoenix's setup, runs it silently in the Wine prefix, then deletes the setup.
    static func install(progress: @escaping @Sendable (Double) -> Void) async throws {
        try Paths.ensure(Paths.helperDir)
        let setup = Paths.helperDir.appendingPathComponent(setupName)
        try? FileManager.default.removeItem(at: setup)
        let (temp, response) = try await URLSession.shared.download(from: installerURL, delegate: DownloadReporter(progress))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw PhoenixError.download }
        try FileManager.default.moveItem(at: temp, to: setup)
        defer { try? FileManager.default.removeItem(at: setup) }

        // Inno Setup flags: silent, no reboot, no auto-launch at the end, custom path.
        try await WineEngine.run(Paths.wineBinary.path, [
            "C:\\NosMac\\\(setupName)", "/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART",
            "/NORUN", "/NORUNPOSTINSTALL", "/DIR=C:\\PhoenixBot",
        ], env: WineEngine.environment())
        // The setup may leave helper processes behind; shut the whole prefix down cleanly.
        await WineEngine.killAll()
        guard isInstalled else { throw PhoenixError.installFailed }
    }

    /// Starts Phoenix. Phoenix handles a second click itself (it focuses its window
    /// instead of opening twice), so there's no "already running" guard here.
    @discardableResult
    static func start() throws -> Process {
        guard let target = exe else { throw PhoenixError.notInstalled }
        let windowsPath = "C:" + target.path
            .replacingOccurrences(of: Paths.driveC.path, with: "")
            .replacingOccurrences(of: "/", with: "\\")
        return try WineEngine.spawn([windowsPath],
                                    cwd: target.deletingLastPathComponent(),
                                    log: Paths.logs.appendingPathComponent("phoenix.log"))
    }
}

enum PhoenixError: LocalizedError {
    case download, installFailed, notInstalled
    var errorDescription: String? {
        switch self {
        case .download: return "Couldn't download Phoenix."
        case .installFailed: return "Phoenix setup didn't finish."
        case .notInstalled: return "Install Phoenix first."
        }
    }
}

private final class DownloadReporter: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let report: @Sendable (Double) -> Void
    init(_ report: @escaping @Sendable (Double) -> Void) { self.report = report }
    func urlSession(_: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64,
                    totalBytesWritten w: Int64, totalBytesExpectedToWrite t: Int64) {
        if t > 0 { report(Double(w) / Double(t)) }
    }
    func urlSession(_: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo _: URL) {}
}
