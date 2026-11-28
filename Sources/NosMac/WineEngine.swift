import CryptoKit
import Foundation
import Security

/// Mach9's Wine (github.com/athei/mach9): arm64 Wine with FEX (fast x87) and
/// mtld3d (Direct3D 9 on Metal). Always the latest release, verified three ways:
/// GitHub's SHA-256 for the file, Apple code signature by Mach9's team, and macOS version.
enum WineEngine {
    struct Release: Sendable {
        let tag: String
        let url: URL
        let sha256: String
    }

    private static let releasesAPI = URL(string: "https://api.github.com/repos/athei/mach9/releases/latest")!
    /// Apple Developer team that signs Mach9's wine.app loader.
    private static let teamID = "WLKUUJD25W"
    private static var marker: URL { Paths.wine.appendingPathComponent(".nosmac-version") }
    private static var previous: URL { Paths.root.appendingPathComponent("wine.previous", isDirectory: true) }
    private static var loaderApp: String { "lib/wine/aarch64-unix/wine.app" }

    static var installedVersion: String? {
        guard FileManager.default.isExecutableFile(atPath: Paths.wineBinary.path) else { return nil }
        return try? String(contentsOf: marker, encoding: .utf8)
    }

    static var isInstalled: Bool { installedVersion != nil }
    static var canRollBack: Bool { FileManager.default.fileExists(atPath: previous.appendingPathComponent("bin/wine").path) }

    static var prefixReady: Bool {
        FileManager.default.fileExists(atPath: Paths.driveC.appendingPathComponent("windows/syswow64").path)
    }

    static func latestRelease() async throws -> Release {
        var req = URLRequest(url: releasesAPI)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: req)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String,
              let assets = json["assets"] as? [[String: Any]] else { throw EngineError.releaseInfo }
        let asset = assets.first { a in
            let name = a["name"] as? String ?? ""
            return name.hasPrefix("wine-") && name.hasSuffix("-macos-arm64.tar.xz")
        }
        guard let asset, let link = asset["browser_download_url"] as? String, let url = URL(string: link),
              let digest = asset["digest"] as? String, digest.hasPrefix("sha256:") else { throw EngineError.releaseInfo }
        return Release(tag: tag, url: url, sha256: String(digest.dropFirst(7)).lowercased())
    }

    /// Downloads, verifies and installs `release`, keeping the current engine for rollback.
    static func install(_ release: Release, progress: @escaping @Sendable (Double) -> Void) async throws {
        let fm = FileManager.default
        try Paths.ensure(Paths.cache)
        let archive = Paths.cache.appendingPathComponent(release.url.lastPathComponent)
        if (try? fileSHA256(archive)) != release.sha256 {
            try? fm.removeItem(at: archive)
            let (temp, response) = try await URLSession.shared.download(from: release.url, delegate: DownloadProgress(progress))
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw EngineError.download }
            try fm.moveItem(at: temp, to: archive)
        }
        guard try fileSHA256(archive) == release.sha256 else {
            try? fm.removeItem(at: archive)
            throw EngineError.checksum
        }

        let staging = Paths.root.appendingPathComponent("wine.staging", isDirectory: true)
        try? fm.removeItem(at: staging)
        try Paths.ensure(staging)
        defer { try? fm.removeItem(at: staging) }
        try await run("/usr/bin/tar", ["-xJf", archive.path, "-C", staging.path])
        let tree = staging.appendingPathComponent("wine")
        try verify(tree)

        if fm.fileExists(atPath: Paths.wine.path) {
            try? fm.removeItem(at: previous)
            try fm.moveItem(at: Paths.wine, to: previous)
        }
        try fm.moveItem(at: tree, to: Paths.wine)
        try release.tag.write(to: marker, atomically: true, encoding: .utf8)
        try? fm.removeItem(at: archive)
        progress(1)
    }

    /// Switches back to the engine that was installed before the last update.
    static func rollBack() throws {
        let fm = FileManager.default
        guard canRollBack else { return }
        let broken = Paths.root.appendingPathComponent("wine.broken", isDirectory: true)
        try? fm.removeItem(at: broken)
        if fm.fileExists(atPath: Paths.wine.path) { try fm.moveItem(at: Paths.wine, to: broken) }
        try fm.moveItem(at: previous, to: Paths.wine)
        try? fm.removeItem(at: broken)
    }

    /// The loader must carry a valid signature from Mach9's Apple team, and run on this macOS.
    private static func verify(_ tree: URL) throws {
        let app = tree.appendingPathComponent(loaderApp)
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let rule = "anchor apple generic and certificate leaf[subject.OU] = \"\(teamID)\""
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate),
                                         requirement) == errSecSuccess
        else { throw EngineError.signature }

        let plist = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        if let minimum = plist?["LSMinimumSystemVersion"] as? String {
            let parts = minimum.split(separator: ".").compactMap { Int($0) }
            let needed = OperatingSystemVersion(majorVersion: parts.first ?? 0,
                                                minorVersion: parts.count > 1 ? parts[1] : 0, patchVersion: 0)
            guard ProcessInfo.processInfo.isOperatingSystemAtLeast(needed) else { throw EngineError.macOS(minimum) }
        }
    }

    /// Environment for every Wine process. Mach9 enables msync by default.
    static func environment(extra: [String: String] = [:]) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        // Mach9's docs: clear inherited Wine variables that would conflict.
        for key in env.keys where key.hasPrefix("WINE") || key.hasPrefix("DYLD_") || key.hasPrefix("MTLD3D") {
            env.removeValue(forKey: key)
        }
        env["WINEPREFIX"] = Paths.prefix.path
        env["WINEDEBUG"] = "-all"
        env["WINE_COMPATDB_FILE"] = Paths.compatdbFile.path
        env["WINE_COMPATDB_APP_PID"] = String(ProcessInfo.processInfo.processIdentifier)
        for (k, v) in extra { env[k] = v }
        return env
    }

    /// Creates/updates the 64-bit prefix (32-bit games run through WoW64).
    static func preparePrefix() async throws {
        try Paths.ensure(Paths.prefix)
        try await run(Paths.wineBinary.path, ["wineboot", "-u"], env: environment())
        try await run(Paths.wineserverBinary.path, ["-w"], env: environment())
    }

    /// Starts a Wine process and returns it without waiting.
    @discardableResult
    static func spawn(_ args: [String], env: [String: String] = [:], cwd: URL? = nil, log: URL? = nil) throws -> Process {
        let p = Process()
        p.executableURL = Paths.wineBinary
        p.arguments = args
        p.environment = environment(extra: env)
        if let cwd { p.currentDirectoryURL = cwd }
        if let log {
            try Paths.ensureLogs()
            FileManager.default.createFile(atPath: log.path, contents: nil)
            let h = try FileHandle(forWritingTo: log)
            p.standardOutput = h
            p.standardError = h
        } else {
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
        }
        try p.run()
        return p
    }

    /// Starts a Wine console program and delivers each stdout line on the main actor.
    @discardableResult
    static func spawnLines(_ args: [String], log: URL, onLine: @escaping @MainActor (String) -> Void) throws -> Process {
        let p = Process()
        p.executableURL = Paths.wineBinary
        p.arguments = args
        p.environment = environment()
        let out = Pipe()
        p.standardOutput = out
        try Paths.ensureLogs()
        FileManager.default.createFile(atPath: log.path, contents: nil)
        p.standardError = try FileHandle(forWritingTo: log)
        let buffer = LineBuffer()
        out.fileHandleForReading.readabilityHandler = { h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil; return }
            for line in buffer.append(data) { Task { @MainActor in onLine(line) } }
        }
        try p.run()
        return p
    }

    /// Ends every process in our prefix (game, gfpipe, wineserver).
    static func killAll() async {
        try? await run(Paths.wineserverBinary.path, ["-k"], env: environment())
    }

    // MARK: helpers

    static func run(_ tool: String, _ args: [String], env: [String: String]? = nil) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: tool)
            p.arguments = args
            if let env { p.environment = env }
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            p.terminationHandler = { proc in
                proc.terminationStatus == 0 ? c.resume() : c.resume(throwing: EngineError.tool(tool, proc.terminationStatus))
            }
            do { try p.run() } catch { c.resume(throwing: error) }
        }
    }

    static func fileSHA256(_ url: URL) throws -> String {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var hasher = SHA256()
        while let chunk = try h.read(upToCount: 4 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

enum EngineError: LocalizedError {
    case releaseInfo, download, checksum, signature
    case macOS(String)
    case tool(String, Int32)
    var errorDescription: String? {
        switch self {
        case .releaseInfo: return "Couldn't find the latest Wine engine release."
        case .download: return "Couldn't download the Wine engine."
        case .checksum: return "The Wine engine download doesn't match GitHub's checksum."
        case .signature: return "The Wine engine isn't signed by Mach9's developer."
        case let .macOS(v): return "This Wine engine needs macOS \(v) or later."
        case let .tool(t, code): return "\((t as NSString).lastPathComponent) failed (exit \(code))."
        }
    }
}

/// Splits a byte stream into lines (CRLF or LF).
final class LineBuffer: @unchecked Sendable {
    private var pending = Data()
    private let lock = NSLock()
    func append(_ data: Data) -> [String] {
        lock.withLock {
            pending.append(data)
            var lines: [String] = []
            while let nl = pending.firstIndex(of: 0x0A) {
                var line = pending[pending.startIndex..<nl]
                if line.last == 0x0D { line = line.dropLast() }
                lines.append(String(decoding: line, as: UTF8.self))
                pending.removeSubrange(pending.startIndex...nl)
            }
            return lines
        }
    }
}

private final class DownloadProgress: NSObject, URLSessionTaskDelegate, URLSessionDownloadDelegate, @unchecked Sendable {
    let report: @Sendable (Double) -> Void
    init(_ report: @escaping @Sendable (Double) -> Void) { self.report = report }
    func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64,
                    totalBytesWritten w: Int64, totalBytesExpectedToWrite t: Int64) {
        if t > 0 { report(Double(w) / Double(t) * 0.9) }
    }
    func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
}
