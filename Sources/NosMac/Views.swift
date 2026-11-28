import AppKit
import SwiftUI

@main
struct NosMacApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup("nosMac") {
            RootView().environment(model)
                .frame(minWidth: 520, minHeight: 460)
        }
        .windowResizability(.contentSize)
        Settings { SettingsView().environment(model).frame(width: 420) }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch model.stage {
                case .setup: SetupView()
                case .signIn: SignInView()
                case .accounts: PlayView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            StatusBar()
        }
        .sheet(isPresented: Binding(get: { model.captchaId != nil }, set: { if !$0 { model.captchaFinished(false) } })) {
            if let id = model.captchaId {
                CaptchaView(challengeId: id, locale: model.settings.locale) { model.captchaFinished($0) }
            }
        }
    }
}

struct StatusBar: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let p = model.progress { ProgressView(value: p) }
            else if model.busy { ProgressView().progressViewStyle(.linear) }
            if let w = model.certWarning { Text(w).foregroundStyle(.orange) }
            if let e = model.error { Text("Error: \(e)").foregroundStyle(.red) }
            else if !model.status.isEmpty { Text(model.status).foregroundStyle(.secondary) }
        }
        .font(.callout)
        .lineLimit(2)
        .padding(.horizontal, 20).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.bar)
    }
}

struct SetupView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Set up NosTale").font(.title2.bold())
            Text("Downloads a Wine build for Apple silicon (Mach9, with Direct3D 9 on Metal), the Gameforge client components, and the game (about 8 GB).")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(model.setupSteps, id: \.0) { step in
                    Label(step.0, systemImage: step.1 ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(step.1 ? .green : .primary)
                }
            }
            HStack {
                Button("Install") { model.runSetup() }
                    .keyboardShortcut(.defaultAction).disabled(model.busy)
                Button("Import existing NosTale folder…") { pickFolder() }
                    .disabled(model.busy || !WineEngine.prefixReady)
                    .help("Copies an existing install (e.g. from a CrossOver bottle) so only changed files are downloaded. Available after the prefix is created.")
            }
            Spacer()
        }
        .padding(28)
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = "Choose the folder that contains NostaleClientX.exe"
        if panel.runModal() == .OK, let url = panel.url { model.importGame(from: url) }
    }
}

struct SignInView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 14) {
            Text("Sign in to Gameforge").font(.title2.bold())
            Form {
                TextField("Email", text: $model.settings.email).textContentType(.username)
                SecureField("Password", text: $model.password).textContentType(.password)
                if model.needsOTP {
                    TextField("Authenticator code", text: $model.otpCode).textContentType(.oneTimeCode)
                }
                Toggle("Remember password (Keychain)", isOn: $model.settings.rememberPassword)
            }
            .formStyle(.grouped)
            .frame(maxWidth: 400)
            Button(model.needsOTP ? "Verify" : "Sign in") { model.signIn() }
                .keyboardShortcut(.defaultAction)
                .disabled(model.busy || model.settings.email.isEmpty || model.password.isEmpty)
            Text("This launcher signs in directly instead of through the official Gameforge Client. Gameforge's terms forbid third-party clients; use at your own risk.")
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 400)
        }
        .padding(28)
    }
}

struct PlayView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 16) {
            Text("NosTale").font(.largeTitle.bold())
            if model.accounts.isEmpty {
                Text(model.busy ? "Loading accounts…" : "No NosTale accounts on this Gameforge login.")
                    .foregroundStyle(.secondary)
            } else {
                List(model.accounts) { account in
                    HStack {
                        Circle().fill(model.isRunning(account) ? .green : .secondary.opacity(0.3))
                            .frame(width: 8, height: 8)
                        Text(account.displayName)
                        Spacer()
                        if model.isRunning(account) {
                            Text("In game").foregroundStyle(.secondary).font(.callout)
                            Button("Quit") { model.quit(account) }
                        } else {
                            Button("Play") { model.play(account) }.disabled(model.busy)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(maxWidth: 440, minHeight: 120)
            }
            HStack(spacing: 16) {
                Button("Check for updates") { model.checkForUpdates() }.disabled(model.busy || model.anyRunning)
                SettingsLink { Text("Settings…") }
                if model.anyRunning {
                    Button("Force quit all") { model.forceQuitAll() }
                        .help("Stops every game and helper in the launcher's Wine prefix.")
                } else {
                    Button("Sign out") { model.signOut() }
                }
            }
            .buttonStyle(.link)
        }
        .padding(28)
    }
}

struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Picker("Game language", selection: $model.settings.language) {
                ForEach(LauncherSettings.languages, id: \.0) { Text($0.1).tag($0.0) }
            }
            Picker("Frame cap", selection: $model.settings.fpsCap) {
                Text("30 fps").tag(30); Text("60 fps").tag(60); Text("120 fps").tag(120); Text("Uncapped").tag(0)
            }
            Toggle("Show Metal performance HUD", isOn: $model.settings.metalHUD)
            Toggle("HDR colours", isOn: $model.settings.hdr)
                .help("Washes out NosTale's colours on most screens.")
            Toggle("Software cursor", isOn: $model.settings.softwareCursor)
                .help("Fixes a black cursor.")
            Toggle("Fix NosMall", isOn: $model.settings.inGameShop)
                .help("Makes the in-game shop show up instead of a white page.")
            LabeledContent("Wine engine") {
                HStack {
                    Text(WineEngine.installedVersion ?? "not installed").foregroundStyle(.secondary)
                    if WineEngine.canRollBack {
                        Button("Use previous") { model.rollBackEngine() }
                            .disabled(model.busy || model.anyRunning)
                    }
                }
            }
            LabeledContent("Data folder") {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([Paths.root]) }
            }
            Text("Changes apply the next time you press Play.").font(.footnote).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .padding()
    }
}
