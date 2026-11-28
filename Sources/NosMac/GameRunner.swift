import CryptoKit
import Foundation

/// Installs the Gameforge client pieces the game expects and starts NosTale
/// with gfpipe.exe standing in for the Gameforge Client's JSON-RPC pipe.
enum GameRunner {
    static let clientDir = Paths.driveC.appendingPathComponent("Program Files (x86)/GameforgeClient", isDirectory: true)
    static var clientApiDll: URL { clientDir.appendingPathComponent("gameforge_client_api.dll") }
    private static let applicationId = "d3b2a0c1-f0d0-4888-ae0b-1c5e1febdafb"

    static var gameInstalled: Bool {
        FileManager.default.fileExists(atPath: Paths.game.appendingPathComponent("NostaleClientX.exe").path)
    }

    static var clientComponentsInstalled: Bool { FileManager.default.fileExists(atPath: clientApiDll.path) }

    /// gameforge_client_api.dll (and the registry entries the game uses to find it) come
    /// with Gameforge's own client installer. Fetch the official setup, verify its SHA-512
    /// from Gameforge's version file, install silently, then stop anything it started.
    static func installClientComponents() async throws {
        let base = URL(string: "http://dl.tnt.gameforge.com/tnt/final-ms3/")!
        var (info, _) = try await URLSession.shared.data(from: base.appendingPathComponent("clientversioninfo.json"))
        if info.starts(with: [0xEF, 0xBB, 0xBF]) { info = info.dropFirst(3) }
        guard let json = try JSONSerialization.jsonObject(with: Data(info)) as? [String: Any],
              let full = json["full"] as? [String: Any], let name = full["url"] as? String,
              let hash = (full["hash"] as? String)?.lowercased() else { throw RunError.clientInfo }

        let (temp, _) = try await URLSession.shared.download(from: base.appendingPathComponent(name))
        let setup = Paths.helperDir.appendingPathComponent("GameforgeClientSetup.exe")
        try Paths.ensure(Paths.helperDir)
        try? FileManager.default.removeItem(at: setup)
        try FileManager.default.moveItem(at: temp, to: setup)
        let data = try Data(contentsOf: setup, options: .mappedIfSafe)
        guard SHA512.hash(data: data).map({ String(format: "%02x", $0) }).joined() == hash else {
            try? FileManager.default.removeItem(at: setup)
            throw RunError.checksum
        }
        try await WineEngine.run(Paths.wineBinary.path, [
            "C:\\NosMac\\GameforgeClientSetup.exe", "/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART",
            "/DIR=C:\\Program Files (x86)\\GameforgeClient",
        ], env: WineEngine.environment())
        await WineEngine.killAll()  // the setup may start gfclient/gfservice
        try? FileManager.default.removeItem(at: setup)
        guard clientComponentsInstalled else { throw RunError.clientInstall }
    }

    /// mtld3d / Mach9 per-game settings via WINE_COMPATDB_FILE.
    static func writeCompatDB(_ s: LauncherSettings) throws {
        let mtld3d = [
            // NosTale's own limiter sets the frame rate (see applyFrameRate); a second cap here
            // would only fight it.
            "present.maxFps=0",
            "color.hdr.enable=\(s.hdr)",
            "cursor.software=\(s.softwareCursor)",
            "log.dir=\(winPath(Paths.logs.appendingPathComponent("mtld3d")))",
        ]
        // Values are %-escaped because ';' separates fields in compatdb records.
        let env = "MTLD3D_CONFIG=" + mtld3d.joined(separator: ";")
        var record = "exe=NostaleClientX.exe;env=\(compatEscape(env))"
        if s.metalHUD { record += ";metal_hud=true" }
        // dxgi=wined3d doesn't fix the in-game shop either: no Wine renderer can present
        // from CEF's GPU process into the game window.
        // Don't add `arguments=`: NostaleClientX.exe only accepts exactly `gf <lang>` and
        // shows its own login screen if anything is appended.
        try Paths.ensure(Paths.root)
        let tmp = Paths.compatdbFile.appendingPathExtension("tmp")
        try (record + "\n").write(to: tmp, atomically: false, encoding: .utf8)
        _ = try FileManager.default.replaceItemAt(Paths.compatdbFile, withItemAt: tmp)
    }

    /// Copies a helper exe from the app bundle into C:\NosMac.
    static func installHelper(_ name: String) throws {
        guard let bundled = Bundle.main.url(forResource: name, withExtension: "exe") else { throw RunError.helperMissing }
        try Paths.ensure(Paths.helperDir)
        let dest = Paths.helperDir.appendingPathComponent("\(name).exe")
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.copyItem(at: bundled, to: dest)
    }

    static var authDir: URL { Paths.helperDir.appendingPathComponent("auth", isDirectory: true) }

    /// Starts one NosTale client. gfpipe must already be running; it binds the game's
    /// process to this entry when the game first talks to the pipe, then deletes the file.
    /// NosTale's frame-rate steps, as stored in byte 0x11 of Config.dat (NtConfig's FPS slider).
    static let frameRates = [30, 60, 75, 90, 120, 144, 200]

    /// Writes the chosen frame rate into NosTale's Config.dat. Only safe while no client runs:
    /// a running game saves its own copy of the file. Skipped until the game has created it.
    static func applyFrameRate(_ fps: Int) {
        let file = Paths.game.appendingPathComponent("Config.dat")
        guard var data = try? Data(contentsOf: file), data.count > 0x11 else { return }
        let step = (frameRates.firstIndex(where: { $0 >= fps }) ?? frameRates.count - 1) + 1
        guard data[0x11] != UInt8(step) else { return }
        data[0x11] = UInt8(step)
        try? data.write(to: file, options: .atomic)
    }

    static func startGame(code: String, accountName: String, settings: LauncherSettings) async throws -> Process {
        guard gameInstalled else { throw RunError.gameMissing }
        try writeCompatDB(settings)
        try Paths.ensure(authDir)
        let id = UUID().uuidString
        let tmp = authDir.appendingPathComponent("\(id).tmp")
        let entry = authDir.appendingPathComponent("\(id).auth")
        FileManager.default.createFile(atPath: tmp.path, contents: Data("\(code)\n\(accountName)\n".utf8),
                                       attributes: [.posixPermissions: 0o600])
        try FileManager.default.moveItem(at: tmp, to: entry)

        let game = try WineEngine.spawn(
            ["C:\\NosTale\\NostaleClientX.exe", "gf", String(settings.language)],
            env: ["_TNT_CLIENT_APPLICATION_ID": applicationId,
                  "_TNT_SESSION_ID": UUID().uuidString.lowercased()],
            cwd: Paths.game,
            log: Paths.logs.appendingPathComponent("game-\(safeName(accountName)).log"))

        // Wait until this game claimed its entry, so the next launch can't take it.
        for _ in 0..<600 where FileManager.default.fileExists(atPath: entry.path) {
            if !game.isRunning { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        if FileManager.default.fileExists(atPath: entry.path) {
            try? FileManager.default.removeItem(at: entry)  // never let a later game pick up this code
            if !game.isRunning { throw RunError.gameExited }
            throw RunError.pipeTimeout
        }
        return game
    }

    static func safeName(_ s: String) -> String {
        String(s.map { $0.isLetter || $0.isNumber ? $0 : "_" }.prefix(40))
    }

    static func winPath(_ url: URL) -> String {
        // Wine maps the unix root to Z:.
        "Z:" + url.path.replacingOccurrences(of: "/", with: "\\")
    }

    static func compatEscape(_ s: String) -> String {
        var out = ""
        for ch in s.unicodeScalars {
            switch ch {
            case "%": out += "%25"
            case ";": out += "%3B"
            case "\n": out += "%0A"
            case "\r": out += "%0D"
            default: out.unicodeScalars.append(ch)
            }
        }
        return out
    }
}

enum RunError: LocalizedError {
    case gameMissing, helperMissing, pipeFailed, pipeTimeout, gameExited, clientInfo, checksum, clientInstall
    var errorDescription: String? {
        switch self {
        case .gameMissing: return "NosTale isn't installed yet."
        case .helperMissing: return "gfpipe.exe is missing from the app bundle."
        case .pipeFailed: return "The login helper (gfpipe) didn't start."
        case .pipeTimeout: return "The game didn't pick up its login within a minute. Try again."
        case .gameExited: return "NosTale closed before it signed in."
        case .clientInfo: return "Couldn't read Gameforge's client version info."
        case .checksum: return "The Gameforge client download was corrupted."
        case .clientInstall: return "Installing the Gameforge client components failed."
        }
    }
}
