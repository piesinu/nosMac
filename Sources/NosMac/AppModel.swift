import Foundation
import Observation

/// All launcher state. Views only read this and call its methods.
@MainActor
@Observable
final class AppModel {
    enum Stage: Equatable {
        case setup          // engine / prefix / client components / game not ready
        case signIn
        case accounts
    }

    var stage: Stage = .setup
    var settings = LauncherSettings.load() { didSet { settings.save() } }
    var password = ""
    var otpCode = ""
    var needsOTP = false
    var captchaId: String?
    var accounts: [GameAccount] = []
    var status = ""
    var error: String?
    var busy = false
    var progress: Double?
    /// Shown under the status bar when the Gameforge certificate is about to expire.
    var certWarning: String?
    /// NosTale news in the Mac's language (empty until loaded, or if offline).
    var news: [NewsItem] = []
    /// True while Phoenix is installed in the prefix.
    var phoenixInstalled = Phoenix.isInstalled
    /// True while Phoenix.exe is running inside Wine.
    var phoenixRunning = false

    @ObservationIgnored private let auth: GameforgeAuth

    init() {
        let s = LauncherSettings.load()
        auth = GameforgeAuth(installationId: s.installationId, locale: s.locale,
                             token: Keychain.get("token"), blackbox: BlackboxProvider())
        if settings.rememberPassword { password = Keychain.get("password:\(settings.email)") ?? "" }
        refreshStage()
        Task { await checkCertificate() }
        Task { news = (try? await NewsFeed.load()) ?? [] }
        Task { await autoUpdateLoop() }
    }

    /// The setup steps are checked on disk, which SwiftUI can't observe. Bumping this after
    /// each step makes the checklist redraw.
    var setupRevision = 0
    /// Index of the setup step running right now, for its spinner.
    var activeSetupStep: Int?

    var setupSteps: [(String, Bool)] {
        _ = setupRevision
        return [("Wine engine (Mach9 \(WineEngine.installedVersion ?? "latest"))", WineEngine.isInstalled),
         ("Windows prefix", WineEngine.prefixReady),
         ("Gameforge client components", GameRunner.clientComponentsInstalled),
         ("NosTale game files", GameRunner.gameInstalled)]
    }

    func refreshStage() {
        if setupSteps.contains(where: { !$0.1 }) { stage = .setup }
        else if auth.token == nil { stage = .signIn }
        else { stage = .accounts; Task { await loadAccounts() } }
    }

    // MARK: Setup

    func runSetup() {
        perform {
            defer { self.finishSetupStep(nil) }
            try await self.prepareEnvironment()
            self.activeSetupStep = 3
            try await self.updateGame()
            self.refreshStage()
        }
    }

    private func finishSetupStep(_ next: Int?) {
        setupRevision += 1
        activeSetupStep = next
    }

    /// Everything except the game itself: engine, prefix, Gameforge client components.
    private func prepareEnvironment() async throws {
        activeSetupStep = 0
        if !WineEngine.isInstalled {
            let release = try await WineEngine.latestRelease()
            status = "Downloading the Wine engine \(release.tag)…"
            try await WineEngine.install(release) { p in Task { @MainActor in self.progress = p } }
        }
        finishSetupStep(1)
        if !WineEngine.prefixReady {
            status = "Creating the Windows prefix…"; progress = nil
            try await WineEngine.preparePrefix()
        }
        finishSetupStep(2)
        if !GameRunner.clientComponentsInstalled {
            status = "Installing Gameforge client components…"; progress = nil
            try await GameRunner.installClientComponents()
        }
        finishSetupStep(nil)
    }

    func importGame(from folder: URL) {
        perform {
            defer { self.finishSetupStep(nil) }
            try await self.prepareEnvironment()
            self.activeSetupStep = 3
            self.status = "Copying NosTale from \(folder.lastPathComponent)…"
            CefShim.remove()
            let patcher = GamePatcher()
            try await Task.detached { try patcher.importExisting(from: folder) { _ in } }.value
            try await self.updateGame()
            self.refreshStage()
        }
    }

    func updateGame() async throws {
        // The updater must see the real libcef.dll, not the shop proxy (re-applied on Play).
        if !anyRunning { CefShim.remove() }
        status = "Checking NosTale files…"
        let patcher = GamePatcher()
        let build = try await patcher.update { p in
            Task { @MainActor in
                self.progress = p.totalBytes > 0 ? Double(p.doneBytes) / Double(p.totalBytes) : nil
                switch p.phase {
                case .fetchingManifest: self.status = "Fetching the file list…"
                case .checking: self.status = "Checking \(p.currentFile)…"
                case .downloading: self.status = "Downloading \(p.currentFile)…"
                case .done: self.status = "Up to date."
                }
            }
        }
        status = "NosTale build \(build) is up to date."
        progress = nil
    }

    var showSettings = false

    /// True when Gameforge has a newer NosTale build than the one installed.
    func gameUpdateAvailable() async throws -> Bool {
        let patcher = GamePatcher()
        return try await patcher.fetchManifest().build != patcher.installedBuild()
    }

    /// Checks for a new NosTale build at launch and every hour after, and installs it
    /// when nothing else is going on and no game is running.
    private func autoUpdateLoop() async {
        while true {
            if stage == .accounts, !busy, !anyRunning, (try? await gameUpdateAvailable()) == true {
                perform {
                    self.status = "A NosTale update is available. Downloading…"
                    try await self.updateGame()
                }
            }
            try? await Task.sleep(for: .seconds(3600))
        }
    }

    func checkForUpdates() {
        perform {
            try await self.updateEngine()
            try await self.updateGame()
        }
    }

    /// Installs a newer Mach9 release if there is one. The old engine is kept for rollBackEngine().
    private func updateEngine() async throws {
        guard !anyRunning else { return }
        status = "Checking for a newer Wine engine…"
        let release = try await WineEngine.latestRelease()
        guard release.tag != WineEngine.installedVersion else { return }
        status = "Updating the Wine engine to \(release.tag)…"
        try await WineEngine.install(release) { p in Task { @MainActor in self.progress = p } }
        progress = nil
        try await WineEngine.preparePrefix()
    }

    func rollBackEngine() {
        perform {
            try WineEngine.rollBack()
            self.status = "Switched back to the previous Wine engine (\(WineEngine.installedVersion ?? "unknown"))."
        }
    }

    private func checkCertificate() async {
        guard let days = await CertProvider.daysLeft() else { return }
        if days < 0 {
            certWarning = "Gameforge's client certificate has expired. Playing may fail until a new one is published."
        } else if days <= 30 {
            certWarning = "Gameforge's client certificate expires in \(days) days."
        }
    }

    // MARK: Sign-in

    func signIn() {
        perform {
            self.auth.locale = self.settings.locale
            do {
                let token = try await self.auth.signIn(email: self.settings.email, password: self.password,
                                                       otpCode: self.needsOTP ? self.otpCode : nil)
                Keychain.set(token, for: "token")
                Keychain.set(self.settings.rememberPassword ? self.password : nil, for: "password:\(self.settings.email)")
                self.needsOTP = false
                self.otpCode = ""
                self.stage = .accounts
                await self.loadAccounts()
            } catch AuthError.otpRequired {
                self.needsOTP = true
            } catch let AuthError.captchaRequired(id) {
                self.captchaId = id
            }
        }
    }

    func captchaFinished(_ solved: Bool) {
        captchaId = nil
        if solved { signIn() }
    }

    func signOut() {
        auth.signOut()
        Keychain.set(nil, for: "token")
        accounts = []
        stage = .signIn
    }

    func loadAccounts() async {
        do {
            accounts = try await auth.accounts()
            if settings.selectedAccountId == nil || !accounts.contains(where: { $0.id == settings.selectedAccountId }) {
                settings.selectedAccountId = accounts.first?.id
            }
        } catch AuthError.sessionExpired {
            signOut()
        } catch {
            self.error = error.localizedDescription
        }
    }

    // MARK: Play (several accounts at once)

    /// Running game per Gameforge game-account id.
    private(set) var runningAccounts: Set<String> = []
    var anyRunning: Bool { !runningAccounts.isEmpty }
    @ObservationIgnored private var games: [String: Process] = [:]
    @ObservationIgnored private var pipe: Process?
    @ObservationIgnored private var pipeReady = false

    func isRunning(_ account: GameAccount) -> Bool { runningAccounts.contains(account.id) }

    func play(_ account: GameAccount) {
        guard !isRunning(account) else { return }
        perform {
            // Gameforge's servers turn away old clients, so update first. Only possible
            // while no game has the files open.
            if self.runningAccounts.isEmpty, try await self.gameUpdateAvailable() {
                try await self.updateGame()
            }
            self.status = "Getting a login code for \(account.displayName)…"
            let code = try await self.auth.launchCode(for: account)
            try await self.ensurePipe()
            self.status = "Starting NosTale for \(account.displayName)…"
            // In-game shop: swap in the Chromium proxy while no game has the DLL loaded.
            if self.runningAccounts.isEmpty {
                if self.settings.inGameShop { _ = try? CefShim.apply() } else { CefShim.remove() }
                GameRunner.applyFrameRate(self.settings.fpsCap)
            }
            let game = try await GameRunner.startGame(code: code, accountName: account.displayName, settings: self.settings)
            self.games[account.id] = game
            self.runningAccounts.insert(account.id)
            self.status = "\(account.displayName) is in game."
            game.terminationHandler = { _ in
                Task { @MainActor in self.gameEnded(account) }
            }
        }
    }

    /// Closes one account's game.
    func quit(_ account: GameAccount) {
        games[account.id]?.terminate()
    }

    /// Ends every game and helper in the launcher's prefix.
    /// Downloads and silently installs Phoenix Bot into the launcher's Wine prefix.
    func installPhoenix() {
        perform {
            self.status = "Downloading Phoenix…"
            try await Phoenix.install { p in Task { @MainActor in self.progress = p } }
            self.progress = nil
            self.phoenixInstalled = Phoenix.isInstalled
            self.status = self.phoenixInstalled ? "Phoenix is installed." : "Phoenix install didn't finish."
        }
    }

    /// Launches Phoenix. One Phoenix window serves every running game; clicking again
    /// while it's open is harmless (it focuses the existing window).
    func openPhoenix() {
        perform {
            self.status = "Opening Phoenix…"
            let process = try Phoenix.start()
            self.phoenixRunning = true
            self.status = "Phoenix is running."
            // The exe we started tells us when its window closes.
            process.terminationHandler = { _ in
                Task { @MainActor in self.phoenixRunning = false }
            }
        }
    }

    func forceQuitAll() {
        Task {
            await WineEngine.killAll()
            for id in runningAccounts { games[id] = nil }
            runningAccounts = []
            pipe = nil; pipeReady = false
            phoenixRunning = false
            status = "Stopped all games."
        }
    }

    private func gameEnded(_ account: GameAccount) {
        games[account.id] = nil
        runningAccounts.remove(account.id)
        status = "\(account.displayName) closed."
        if runningAccounts.isEmpty {
            // gfpipe exits when this file appears.
            try? Paths.ensure(GameRunner.authDir)
            FileManager.default.createFile(atPath: GameRunner.authDir.appendingPathComponent("gfpipe.stop").path, contents: nil)
            pipe = nil; pipeReady = false
        }
    }

    /// One gfpipe serves every game; it hands each game the code queued for it.
    private func ensurePipe() async throws {
        if let pipe, pipe.isRunning, pipeReady { return }
        try GameRunner.installHelper("gfpipe")
        try Paths.ensure(GameRunner.authDir)
        let fm = FileManager.default
        for f in (try? fm.contentsOfDirectory(at: GameRunner.authDir, includingPropertiesForKeys: nil)) ?? [] {
            try? fm.removeItem(at: f)  // stale codes and stop markers from earlier runs
        }
        pipeReady = false
        pipe = try WineEngine.spawnLines(["C:\\NosMac\\gfpipe.exe", "C:\\NosMac\\auth"],
                                         log: Paths.logs.appendingPathComponent("gfpipe.log")) { line in
            if line == "READY" { self.pipeReady = true }
        }
        for _ in 0..<150 where !pipeReady {
            guard pipe?.isRunning == true else { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard pipeReady else { throw RunError.pipeFailed }
    }

    // MARK: helpers

    /// The status bar shows a short message; the details (truncated) go to logs/launcher.log,
    /// which only your user can read.
    private static func logError(_ error: Error) {
        let detail = String(String(reflecting: error).prefix(500))
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(detail)\n"
        let fm = FileManager.default
        let url = Paths.logs.appendingPathComponent("launcher.log")
        try? fm.createDirectory(at: Paths.logs, withIntermediateDirectories: true,
                                attributes: [.posixPermissions: 0o700])
        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        guard let h = try? FileHandle(forWritingTo: url) else { return }
        defer { try? h.close() }
        _ = try? h.seekToEnd()
        try? h.write(contentsOf: Data(line.utf8))
    }

    private func perform(_ work: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            do { try await work() } catch {
                self.error = error.localizedDescription
                Self.logError(error)
            }
            self.busy = false
            self.progress = nil
            // Let a finished message fade after a few seconds; errors stay until the next action.
            let shown = self.status
            try? await Task.sleep(for: .seconds(6))
            if !self.busy, self.error == nil, self.status == shown { self.status = "" }
        }
    }
}
