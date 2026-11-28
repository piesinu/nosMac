import AppKit
import SwiftUI

@main
struct NosMacApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup("nosMac") {
            RootView().environment(model)
                .frame(minWidth: 980, minHeight: 640)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1120, height: 720)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { model.showSettings = true }.keyboardShortcut(",")
            }
        }
    }
}

// MARK: Shared style

enum Theme {
    /// The logo's orange, used for the main actions.
    static let accent = LinearGradient(colors: [Color(red: 1.0, green: 0.62, blue: 0.16), Color(red: 0.96, green: 0.38, blue: 0.08)],
                                       startPoint: .top, endPoint: .bottom)
    static let corner: CGFloat = 20

    /// Critically damped: settles without overshoot and can be interrupted at any point.
    static func spring(_ reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.35, dampingFraction: 1)
    }
}

/// Reacts the instant it's pressed, not on release.
struct PressStyle: ButtonStyle {
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        Pressable(configuration: configuration, prominent: prominent)
    }

    private struct Pressable: View {
        let configuration: Configuration
        let prominent: Bool
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
            .font(.body.weight(.semibold))
            .padding(.horizontal, prominent ? 18 : 12)
            .padding(.vertical, prominent ? 9 : 7)
            .foregroundStyle(prominent ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .background {
                if prominent {
                    Capsule().fill(Theme.accent)
                } else {
                    Capsule().fill(.white.opacity(configuration.isPressed ? 0.18 : 0.1))
                }
            }
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .brightness(configuration.isPressed ? -0.06 : 0)
            .opacity(isEnabled ? 1 : 0.45)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
        }
    }
}

struct Logo: View {
    var size: CGFloat = 40
    var body: some View {
        if let image = Bundle.main.image(forResource: "logo") {
            Image(nsImage: image).resizable().interpolation(.high).scaledToFit().frame(height: size)
        } else {
            Text("nosMac").font(.system(size: size * 0.6, weight: .heavy, design: .rounded))
        }
    }
}

/// The latest news image, heavily blurred and darkened, behind everything.
struct Backdrop: View {
    let url: URL?
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.10, green: 0.22, blue: 0.48), Color(red: 0.03, green: 0.07, blue: 0.18)],
                           startPoint: .top, endPoint: .bottom)
            Color.clear.overlay {
                AsyncImage(url: url) { image in
                    image.resizable().scaledToFill().blur(radius: 60).opacity(0.55)
                } placeholder: { Color.clear }
            }
            .clipped()
            LinearGradient(colors: [.black.opacity(0.15), .black.opacity(0.55)], startPoint: .top, endPoint: .bottom)
        }
        .ignoresSafeArea()
    }
}

// MARK: Root

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .bottom) {
            Backdrop(url: model.news.first?.bigImageURL)

            Group {
                switch model.stage {
                case .setup: SetupView()
                case .signIn: SignInView()
                case .accounts: HomeView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98)))

            StatusPill()
                .padding(.bottom, 18)

            if model.showSettings {
                SettingsPanel()
                    .transition(reduceMotion ? .opacity
                                : .scale(scale: 0.92, anchor: .topLeading).combined(with: .opacity))
                    .zIndex(2)
            }
        }
        .environment(\.colorScheme, .dark)
        .animation(Theme.spring(reduceMotion), value: model.stage)
        .animation(Theme.spring(reduceMotion), value: model.showSettings)
        .sheet(isPresented: Binding(get: { model.captchaId != nil }, set: { if !$0 { model.captchaFinished(false) } })) {
            if let id = model.captchaId {
                CaptchaView(challengeId: id, locale: model.settings.locale) { model.captchaFinished($0) }
            }
        }
    }
}

/// Floating status: progress while busy, then the latest message or error.
struct StatusPill: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var visible: Bool {
        model.busy || model.progress != nil || model.error != nil || model.certWarning != nil || !model.status.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let w = model.certWarning {
                Label(w, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            if let e = model.error {
                Label("Error: \(e)", systemImage: "xmark.octagon.fill").foregroundStyle(.red)
            } else if !model.status.isEmpty {
                Text(model.status).foregroundStyle(.secondary)
            }
            if let p = model.progress {
                ProgressView(value: p).tint(.orange)
            } else if model.busy {
                ProgressView().progressViewStyle(.linear).tint(.orange)
            }
        }
        .font(.callout)
        .lineLimit(2)
        .frame(width: 460, alignment: .leading)
        .padding(.horizontal, 18).padding(.vertical, 12)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
        .opacity(visible ? 1 : 0)
        .offset(y: visible || reduceMotion ? 0 : 24)
        .animation(Theme.spring(reduceMotion), value: visible)
        .allowsHitTesting(visible)
    }
}

// MARK: Setup

struct SetupView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Logo(size: 56)
            VStack(alignment: .leading, spacing: 6) {
                Text("Set up NosTale").font(.system(size: 28, weight: .bold)).tracking(-0.4)
                Text("nosMac downloads a Wine build made for Apple silicon, the Gameforge client components and the game.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(model.setupSteps.enumerated()), id: \.offset) { index, step in
                    HStack(spacing: 8) {
                        if !step.1 && model.activeSetupStep == index {
                            ProgressView().controlSize(.small).frame(width: 18)
                        } else {
                            Image(systemName: step.1 ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(step.1 ? .green : .secondary)
                                .contentTransition(.symbolEffect(.replace))
                                .frame(width: 18)
                        }
                        Text(step.0).foregroundStyle(step.1 ? .primary : .secondary)
                    }
                }
            }
            HStack(spacing: 10) {
                Button("Install") { model.runSetup() }
                    .buttonStyle(PressStyle(prominent: true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.busy)
                Button("Import existing NosTale…") { pickFolder() }
                    .buttonStyle(PressStyle())
                    .disabled(model.busy)
                    .help("Copies an install you already have (e.g. from CrossOver) so only changed files are downloaded.")
            }
        }
        .padding(32)
        .frame(width: 520)
        .glassEffect(.regular, in: .rect(cornerRadius: Theme.corner))
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = "Choose the folder that contains NostaleClientX.exe"
        if panel.runModal() == .OK, let url = panel.url { model.importGame(from: url) }
    }
}

// MARK: Sign in

struct SignInView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 22) {
            Logo(size: 64)
            Text("Sign in to Gameforge").font(.system(size: 24, weight: .bold)).tracking(-0.3)

            VStack(spacing: 10) {
                Field(icon: "envelope") {
                    TextField("Email", text: $model.settings.email).textContentType(.username)
                }
                Field(icon: "lock") {
                    SecureField("Password", text: $model.password).textContentType(.password)
                }
                if model.needsOTP {
                    Field(icon: "number") {
                        TextField("Authenticator code", text: $model.otpCode).textContentType(.oneTimeCode)
                    }
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(Theme.spring(reduceMotion), value: model.needsOTP)

            Toggle("Remember password", isOn: $model.settings.rememberPassword)
                .toggleStyle(.checkbox)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                model.signIn()
            } label: {
                Text(model.needsOTP ? "Verify" : "Sign in").frame(maxWidth: .infinity)
            }
            .buttonStyle(PressStyle(prominent: true))
            .keyboardShortcut(.defaultAction)
            .disabled(model.busy || model.settings.email.isEmpty || model.password.isEmpty)

        }
        .padding(32)
        .frame(width: 380)
        .glassEffect(.regular, in: .rect(cornerRadius: Theme.corner))
    }
}

/// Text field with a leading icon on a quiet rounded background.
struct Field<Content: View>: View {
    let icon: String
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(.secondary).frame(width: 18)
            content.textFieldStyle(.plain)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(.white.opacity(0.08), in: .rect(cornerRadius: 10))
    }
}

// MARK: Home (accounts + news)

struct HomeView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var newsSpace
    @State private var opened: NewsItem?

    var body: some View {
        ZStack {
            HStack(spacing: 0) {
                AccountsPanel()
                    .frame(width: 300)
                    .padding(16)
                NewsColumn(opened: $opened, namespace: newsSpace)
                    .frame(maxWidth: .infinity)
            }
            if let item = opened {
                NewsDetail(item: item, namespace: newsSpace) { opened = nil }
                    .zIndex(1)
            }
        }
        .animation(Theme.spring(reduceMotion), value: opened)
    }
}

struct AccountsPanel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                Logo(size: 34)
                Spacer()
                Button { model.showSettings = true } label: { Image(systemName: "gearshape") }
                    .buttonStyle(PressStyle())
                    .help("Settings (⌘,)")
            }
            .padding(.top, 18)

            Text("Accounts").font(.title3.weight(.semibold))

            if model.accounts.isEmpty {
                Text(model.busy ? "Loading accounts…" : "No NosTale accounts on this Gameforge login.")
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(model.accounts) { AccountRow(account: $0) }
                    }
                }
                .scrollIndicators(.never)
            }

            Spacer(minLength: 0)

            VStack(alignment: .leading, spacing: 8) {
                Button {
                    model.checkForUpdates()
                } label: {
                    Label("Check for updates", systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(model.busy || model.anyRunning)
                if model.phoenixInstalled {
                    Button {
                        model.openPhoenix()
                    } label: {
                        Label(model.phoenixRunning ? "Phoenix is running" : "Open Phoenix",
                              systemImage: "flame")
                    }
                    .disabled(model.busy || model.phoenixRunning)
                } else {
                    Button {
                        model.installPhoenix()
                    } label: {
                        Label("Install Phoenix", systemImage: "flame")
                    }
                    .disabled(model.busy)
                    .help("Downloads and installs Phoenix Bot into nosMac's Wine prefix. Using it breaches Gameforge's terms and risks a ban.")
                }
                if model.anyRunning {
                    Button(role: .destructive) {
                        model.forceQuitAll()
                    } label: {
                        Label("Force quit all", systemImage: "xmark.circle")
                    }
                    .help("Stops every game and helper nosMac started.")
                } else {
                    Button {
                        model.signOut()
                    } label: {
                        Label("Sign out", systemImage: "rectangle.portrait.and.arrow.right")
                    }
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .padding(.bottom, 4)
        }
        .padding(.horizontal, 18).padding(.bottom, 14)
        .frame(maxHeight: .infinity, alignment: .top)
        .glassEffect(.regular, in: .rect(cornerRadius: Theme.corner))
    }
}

struct AccountRow: View {
    @Environment(AppModel.self) private var model
    let account: GameAccount

    var body: some View {
        let running = model.isRunning(account)
        HStack(spacing: 12) {
            Text(String(account.displayName.prefix(1)).uppercased())
                .font(.headline)
                .frame(width: 34, height: 34)
                .background(Circle().fill(running ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.white.opacity(0.12))))
            VStack(alignment: .leading, spacing: 2) {
                Text(account.displayName).font(.body.weight(.semibold)).lineLimit(1)
                Text(running ? "In game" : "Ready")
                    .font(.caption).foregroundStyle(running ? .green : .secondary)
                    .contentTransition(.opacity)
            }
            Spacer(minLength: 4)
            if running {
                Button("Quit") { model.quit(account) }.buttonStyle(PressStyle())
            } else {
                Button("Play") { model.play(account) }
                    .buttonStyle(PressStyle(prominent: true))
                    .disabled(model.busy)
            }
        }
        .padding(10)
        .background(.white.opacity(0.05), in: .rect(cornerRadius: 14))
    }
}

struct NewsColumn: View {
    @Environment(AppModel.self) private var model
    @Binding var opened: NewsItem?
    let namespace: Namespace.ID

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if let featured = model.news.first {
                    FeaturedCard(item: featured, namespace: namespace, hidden: opened == featured) { opened = featured }
                }
                if model.news.count > 1 {
                    Text("News").font(.system(size: 22, weight: .bold)).tracking(-0.3)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 16)], spacing: 16) {
                        ForEach(model.news.dropFirst()) { item in
                            NewsCard(item: item, namespace: namespace, hidden: opened == item) { opened = item }
                        }
                    }
                } else if model.news.isEmpty {
                    Text("News will show up here when you're online.").foregroundStyle(.secondary)
                        .padding(.top, 40)
                }
            }
            .padding(.top, 34).padding(.trailing, 20).padding(.bottom, 90)
        }
        .scrollIndicators(.never)
    }
}

/// The newest post, large, with its title over the image.
struct FeaturedCard: View {
    let item: NewsItem
    let namespace: Namespace.ID
    let hidden: Bool
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            ZStack(alignment: .bottomLeading) {
                NewsImage(url: item.bigImageURL, ratio: 895.0 / 300.0)
                    .matchedGeometryEffect(id: "image-\(item.id)", in: namespace)
                LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .center, endPoint: .bottom)
                VStack(alignment: .leading, spacing: 6) {
                    NewsMeta(item: item)
                    Text(item.title).font(.system(size: 26, weight: .bold)).tracking(-0.4)
                        .multilineTextAlignment(.leading).lineLimit(2)
                }
                .padding(20)
            }
            .clipShape(.rect(cornerRadius: Theme.corner))
        }
        .buttonStyle(CardPressStyle())
        .opacity(hidden ? 0 : 1)
    }
}

struct NewsCard: View {
    let item: NewsItem
    let namespace: Namespace.ID
    let hidden: Bool
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 10) {
                NewsImage(url: item.smallImageURL, ratio: 444.0 / 250.0)
                    .matchedGeometryEffect(id: "image-\(item.id)", in: namespace)
                    .clipShape(.rect(cornerRadius: 12))
                NewsMeta(item: item)
                Text(item.title).font(.headline).lineLimit(2).multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(10)
            .background(.white.opacity(0.06), in: .rect(cornerRadius: 16))
        }
        .buttonStyle(CardPressStyle())
        .opacity(hidden ? 0 : 1)
    }
}

/// Cards sink slightly under the pointer the moment they're pressed.
struct CardPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

/// A news picture in a fixed-ratio frame. The frame decides the size; the image only fills it,
/// so a large picture can never push the layout around.
struct NewsImage: View {
    let url: URL?
    let ratio: CGFloat

    var body: some View {
        Color.white.opacity(0.06)
            .aspectRatio(ratio, contentMode: .fit)
            .overlay {
                AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.2))) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() }
                }
            }
            .clipped()
    }
}

struct NewsMeta: View {
    let item: NewsItem
    var body: some View {
        HStack(spacing: 6) {
            if item.isEvent { Chip(text: "Event", highlighted: true) }
            ForEach((item.tags ?? []).filter { !(item.isEvent && $0.caseInsensitiveCompare("Event") == .orderedSame) },
                    id: \.self) { Chip(text: $0) }
            Text(item.publishDate.formatted(.dateTime.day().month(.abbreviated)))
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct Chip: View {
    let text: String
    var highlighted = false
    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7).padding(.vertical, 3)
            .foregroundStyle(highlighted ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .background(Capsule().fill(highlighted ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.white.opacity(0.14))))
    }
}

/// Opens out of the card it came from and closes back into it.
struct NewsDetail: View {
    let item: NewsItem
    let namespace: Namespace.ID
    let close: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.45).ignoresSafeArea()
                .onTapGesture(perform: close)
            VStack(alignment: .leading, spacing: 0) {
                NewsImage(url: item.bigImageURL, ratio: 895.0 / 300.0)
                    .matchedGeometryEffect(id: "image-\(item.id)", in: namespace)
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        NewsMeta(item: item)
                        Text(item.title).font(.system(size: 24, weight: .bold)).tracking(-0.3)
                        if let end = item.endDate {
                            Label("Until \(end.formatted(date: .abbreviated, time: .shortened))", systemImage: "clock")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        Text(item.body).font(.body).lineSpacing(3).textSelection(.enabled)
                        if let link = item.linkURL {
                            Link("Open on Gameforge", destination: link).padding(.top, 4)
                        }
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(maxWidth: 680, maxHeight: 560)
            .glassEffect(.regular, in: .rect(cornerRadius: Theme.corner))
            .clipShape(.rect(cornerRadius: Theme.corner))
            .overlay(alignment: .topTrailing) {
                Button(action: close) { Image(systemName: "xmark") }
                    .buttonStyle(PressStyle())
                    .keyboardShortcut(.cancelAction)
                    .padding(12)
            }
            .padding(40)
        }
    }
}

// MARK: Settings

/// Settings as a glass panel inside the window, in the same style as the rest of the app.
struct SettingsPanel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        ZStack(alignment: .topLeading) {
            Color.black.opacity(0.45).ignoresSafeArea()
                .onTapGesture { model.showSettings = false }

            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("Settings").font(.system(size: 24, weight: .bold)).tracking(-0.3)
                    Spacer()
                    Button { model.showSettings = false } label: { Image(systemName: "xmark") }
                        .buttonStyle(PressStyle())
                        .keyboardShortcut(.cancelAction)
                }
                .padding([.horizontal, .top], 26).padding(.bottom, 16)

                ScrollView {
                VStack(alignment: .leading, spacing: 20) {

                SettingsGroup(title: "Game") {
                    SettingsRow("Language") {
                        Picker("", selection: $model.settings.language) {
                            ForEach(LauncherSettings.languages, id: \.0) { Text($0.1).tag($0.0) }
                        }
                        .labelsHidden().fixedSize()
                    }
                    SettingsRow("Frame rate") {
                        Picker("", selection: $model.settings.fpsCap) {
                            Text("30").tag(30); Text("60").tag(60); Text("120").tag(120)
                            Text("144").tag(144); Text("200").tag(200)
                        }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                        .help("NosTale's own frame-rate setting. Pick your screen's refresh rate for the smoothest result.")
                    }
                }

                SettingsGroup(title: "Fixes") {
                    SettingsToggle("Fix NosMall", detail: "Shows the in-game shop instead of a white page.",
                                   isOn: $model.settings.inGameShop)
                    SettingsToggle("Software cursor", detail: "Fixes a black mouse cursor.",
                                   isOn: $model.settings.softwareCursor)
                    SettingsToggle("HDR colours", detail: "Washes out NosTale's colours on most screens.",
                                   isOn: $model.settings.hdr)
                    SettingsToggle("Performance HUD", detail: "Metal's frame rate overlay.",
                                   isOn: $model.settings.metalHUD)
                }

                SettingsGroup(title: "Engine") {
                    SettingsRow("Wine engine") {
                        HStack(spacing: 8) {
                            Text(WineEngine.installedVersion ?? "Not installed").foregroundStyle(.secondary)
                            if WineEngine.canRollBack {
                                Button("Use previous") { model.rollBackEngine() }
                                    .buttonStyle(PressStyle())
                                    .disabled(model.busy || model.anyRunning)
                            }
                        }
                    }
                    SettingsRow("Data folder") {
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([Paths.root]) }
                            .buttonStyle(PressStyle())
                    }
                }

                Text("Changes apply the next time you press Play.")
                    .font(.footnote).foregroundStyle(.secondary)
                }
                .padding([.horizontal, .bottom], 26)
                }
                .scrollIndicators(.automatic)
            }
            .frame(width: 460)
            .frame(maxHeight: .infinity, alignment: .top)
            .glassEffect(.regular, in: .rect(cornerRadius: Theme.corner))
            .padding(.top, 52).padding(.leading, 28).padding(.bottom, 28)
        }
    }
}

struct SettingsGroup<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased()).font(.caption.weight(.semibold)).tracking(0.6).foregroundStyle(.secondary)
            VStack(spacing: 0) {
                Group(subviews: content) { rows in
                    ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                        if index > 0 { Divider().padding(.leading, 14) }
                        row
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .background(.white.opacity(0.06), in: .rect(cornerRadius: 14))
        }
    }
}

struct SettingsRow<Control: View>: View {
    let title: String
    @ViewBuilder let control: Control

    init(_ title: String, @ViewBuilder control: () -> Control) {
        self.title = title
        self.control = control()
    }

    var body: some View {
        HStack {
            Text(title)
            Spacer(minLength: 12)
            control
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(maxWidth: .infinity)
    }
}

struct SettingsToggle: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool

    init(_ title: String, detail: String, isOn: Binding<Bool>) {
        self.title = title
        self.detail = detail
        self._isOn = isOn
    }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(.orange)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { isOn.toggle() }
    }
}
