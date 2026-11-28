import AppKit
import SwiftUI
import WebKit

/// Gameforge login captchas. `gf-pow-captcha` runs Gameforge's script in a web
/// view; `gf-image-drop-captcha` is answered by picking one of the icons.
enum CaptchaKind {
    case pow(script: URL)
    case imageDrop
}

enum CaptchaAPI {
    static func kind(challengeId: String) async throws -> CaptchaKind {
        var r = URLRequest(url: URL(string: "https://challenge.gameforge.com/challenge/\(challengeId)")!)
        r.setValue(GameforgeAuth.browserUserAgent, forHTTPHeaderField: "User-Agent")
        let (data, _) = try await URLSession.shared.data(for: r)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if json["type"] as? String == "gf-pow-captcha", let s = json["script"] as? String, let url = URL(string: s),
           url.host == "pow-captcha.gameforge.com" {
            return .pow(script: url)
        }
        return .imageDrop
    }

    static func imageBase(_ id: String, _ locale: String) -> URL {
        URL(string: "https://image-drop-challenge.gameforge.com/challenge/\(id)/\(locale)")!
    }

    private static func request(_ url: URL) -> URLRequest {
        var r = URLRequest(url: url)
        r.setValue(GameforgeAuth.browserUserAgent, forHTTPHeaderField: "User-Agent")
        r.setValue("spark://www.gameforge.com", forHTTPHeaderField: "Origin")
        return r
    }

    struct Images { let text: NSImage?; let icons: NSImage?; let target: NSImage? }

    static func images(_ id: String, _ locale: String) async throws -> Images {
        let base = imageBase(id, locale)
        let (meta, _) = try await URLSession.shared.data(for: request(base))
        let stamp = ((try? JSONSerialization.jsonObject(with: meta)) as? [String: Any])?["lastUpdated"].map { "\($0)" } ?? ""
        func img(_ part: String) async -> NSImage? {
            guard let url = URL(string: "\(base.absoluteString)/\(part)?\(stamp)"),
                  let (d, _) = try? await URLSession.shared.data(for: request(url)) else { return nil }
            return NSImage(data: d)
        }
        return Images(text: await img("text"), icons: await img("drag-icons"), target: await img("drop-target"))
    }

    static func answer(_ id: String, _ locale: String, index: Int) async throws -> Bool {
        var r = request(imageBase(id, locale))
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: ["answer": index])
        let (data, _) = try await URLSession.shared.data(for: r)
        return ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["status"] as? String == "solved"
    }
}

struct CaptchaView: View {
    let challengeId: String
    let locale: String
    let onDone: (Bool) -> Void

    @State private var kind: CaptchaKind?
    @State private var images: CaptchaAPI.Images?
    @State private var busy = false
    @State private var message = ""

    var body: some View {
        VStack(spacing: 14) {
            Text("Gameforge security check").font(.headline)
            switch kind {
            case nil:
                ProgressView()
            case let .pow(script):
                PowCaptchaWebView(script: script, challengeId: challengeId, locale: locale) { solved in
                    if solved { onDone(true) } else { message = "The check didn't pass. Cancel and sign in again to retry." }
                }
                .frame(width: 420, height: 320)
                .clipShape(.rect(cornerRadius: 10))
            case .imageDrop:
                if let images {
                    if let t = images.text { Image(nsImage: t).resizable().scaledToFit().frame(maxHeight: 40) }
                    if let icons = images.icons { Image(nsImage: icons).resizable().scaledToFit().frame(maxHeight: 80) }
                    Text("Which icon (from the left) belongs in the target?").font(.callout)
                    HStack {
                        ForEach(0..<4, id: \.self) { i in
                            Button("\(i + 1)") { pick(i) }.disabled(busy)
                        }
                    }
                    if let target = images.target { Image(nsImage: target).resizable().scaledToFit().frame(maxHeight: 120) }
                } else {
                    ProgressView()
                }
            }
            if !message.isEmpty { Text(message).foregroundStyle(.red).font(.callout) }
            Button("Cancel") { onDone(false) }
        }
        .padding(24)
        .frame(minWidth: 460)
        .task {
            do {
                let k = try await CaptchaAPI.kind(challengeId: challengeId)
                kind = k
                if case .imageDrop = k { images = try await CaptchaAPI.images(challengeId, locale) }
            } catch { message = error.localizedDescription }
        }
    }

    private func pick(_ index: Int) {
        busy = true
        Task {
            let ok = (try? await CaptchaAPI.answer(challengeId, locale, index: index)) ?? false
            busy = false
            if ok { onDone(true) } else {
                message = "Not quite — try again."
                images = try? await CaptchaAPI.images(challengeId, locale)
            }
        }
    }
}

/// Hosts Gameforge's proof-of-work captcha script and reports the result.
struct PowCaptchaWebView: NSViewRepresentable {
    let script: URL
    let challengeId: String
    let locale: String
    let onResult: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onResult: onResult) }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(context.coordinator, name: "captcha")
        let view = WKWebView(frame: .zero, configuration: config)
        view.customUserAgent = GameforgeAuth.browserUserAgent
        // The app runs in dark mode, but Gameforge's widget draws light-on-light there and
        // becomes invisible, so this view stays light.
        view.appearance = NSAppearance(named: .aqua)
        let params = String(decoding: (try? JSONSerialization.data(withJSONObject: ["challengeId": challengeId, "locale": locale])) ?? Data(), as: UTF8.self)
        // Same embedding as GflessClient: the widget's promise settles for "solved" and
        // "failed" alike, and the last message it posted tells which one it was.
        let html = """
        <!DOCTYPE html><html><head><meta name="color-scheme" content="light"></head>
        <body style="margin:0;background:#fff;color:#333;font:13px -apple-system">
        <div id="c"></div>
        <script>
        let last = "";
        const report = r => window.webkit.messageHandlers.captcha.postMessage(r);
        window.addEventListener('message', e => {
          if (e.data && e.data.type) { last = e.data.type; if (last === 'pow-captcha-solved') report('solved'); }
        });
        </script>
        <script src="\(script.absoluteString)" onload="
          const run = window['gf-pow-captcha'];
          if (!run) { report('failed'); } else {
            Promise.resolve(run(document.getElementById('c'), \(params)))
              .then(() => report(last === 'pow-captcha-solved' ? 'solved' : 'failed'))
              .catch(() => report('failed'));
          }" onerror="report('failed')"></script>
        </body></html>
        """
        view.loadHTMLString(html, baseURL: URL(string: "https://pow-captcha.gameforge.com/")!)
        return view
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKScriptMessageHandler {
        let onResult: (Bool) -> Void
        init(onResult: @escaping (Bool) -> Void) { self.onResult = onResult }
        private var reported = false

        func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
            guard !reported, let result = message.body as? String else { return }
            reported = true
            onResult(result == "solved")
        }
    }
}
