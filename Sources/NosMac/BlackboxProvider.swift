import Foundation
import WebKit

/// Produces Gameforge's "blackbox" fingerprint by running Gameforge's own
/// https://gameforge.com/tra/game1.js in a hidden web view, the same approach as
/// GflessClient's BlackboxGenerator. Results are prefixed with "tra:".
@MainActor
final class BlackboxProvider: NSObject, WKNavigationDelegate {
    private var webView: WKWebView?
    private var loaded: CheckedContinuation<Void, Error>?
    private var isLoaded = false

    private func ensureLoaded() async throws {
        if isLoaded, webView != nil { return }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: config)
        view.customUserAgent = GameforgeAuth.browserUserAgent
        view.navigationDelegate = self
        webView = view
        let html = """
        <!DOCTYPE html><html><head><script src="https://gameforge.com/tra/game1.js"></script></head><body></body></html>
        """
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            loaded = c
            view.loadHTMLString(html, baseURL: URL(string: "https://gameforge.com/")!)
        }
        isLoaded = true
    }

    /// `request` is nil for login/iovation, or {features, installation, session} for thin/codes.
    func make(request: [String: Any]? = nil) async throws -> String {
        try await ensureLoaded()
        guard let webView else { throw AuthError.badResponse("blackbox view") }
        var script = "return await new Promise((resolve, reject) => {"
            + " if (typeof game1 !== 'function') { reject('game1.js not loaded'); return; }"
            + " const t = setTimeout(() => reject('timeout'), 15000);"
        if let request {
            let json = String(decoding: try JSONSerialization.data(withJSONObject: request), as: UTF8.self)
            script += " game1(bb => { clearTimeout(t); resolve(bb); }, \(json)); });"
        } else {
            script += " game1(bb => { clearTimeout(t); resolve(bb); }); });"
        }
        let result = try await webView.callAsyncJavaScript(script, contentWorld: .page)
        guard let bb = result as? String, !bb.isEmpty else { throw AuthError.badResponse("empty blackbox") }
        return "tra:" + bb
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded?.resume()
        loaded = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        fail(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        fail(error)
    }

    private func fail(_ error: Error) {
        loaded?.resume(throwing: error)
        loaded = nil
        self.webView = nil
    }
}
