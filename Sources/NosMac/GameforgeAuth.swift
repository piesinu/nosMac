import CryptoKit
import Foundation

/// Gameforge "spark" login for the user's own account, following the flow of
/// hatz2/GflessClient (MIT): credentials -> bearer token -> game accounts ->
/// iovation -> one-time code that the game redeems through gfpipe.
struct GameAccount: Identifiable, Hashable, Codable, Sendable {
    let id: String
    let displayName: String
}

enum AuthError: LocalizedError {
    case otpRequired
    case captchaRequired(challengeId: String)
    case invalidCredentials
    case sessionExpired
    case http(Int, String)
    case badResponse(String)

    var errorDescription: String? {
        switch self {
        case .otpRequired: return "Enter the code from your authenticator app."
        case .captchaRequired: return "Gameforge wants you to solve a captcha."
        case .invalidCredentials: return "Wrong email or password."
        case .sessionExpired: return "Your Gameforge session expired. Sign in again."
        case let .http(code, _): return "HTTP \(code) - Please try again"
        case let .badResponse(what): return "Unexpected reply from Gameforge (\(what))."
        }
    }
}

@MainActor
final class GameforgeAuth {
    nonisolated static let browserUserAgent =
        "Mozilla/5.0 (Windows NT 10.0; WOW64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/72.0.3626.121 Safari/537.36"
    nonisolated static let nostaleGameId = "dd4e22d6-00d1-44b9-8126-d8b40e0cd7c9"
    nonisolated static let versionInfoURL = URL(string: "http://dl.tnt.gameforge.com/tnt/final-ms3/clientversioninfo.json")!
    private static let spark = "https://spark.gameforge.com/api"

    let installationId: String
    var locale: String
    private(set) var token: String?
    private let blackbox: BlackboxProvider
    private let session: URLSession
    private var chromeVersion: String?

    init(installationId: String, locale: String, token: String?, blackbox: BlackboxProvider,
         session: URLSession = Net.session) {
        self.installationId = installationId
        self.locale = locale
        self.token = token
        self.blackbox = blackbox
        self.session = session
    }

    // MARK: Flow

    /// Returns the bearer token. Throws `.otpRequired` / `.captchaRequired` for the UI to resolve, then call again.
    func signIn(email: String, password: String, otpCode: String? = nil) async throws -> String {
        var body: [String: Any] = [
            "blackbox": try await blackbox.make(),
            "email": email,
            "locale": locale,
            "password": password,
        ]
        if let otpCode, !otpCode.isEmpty { body["otpCode"] = otpCode }

        var req = request("\(Self.spark)/v2/authProviders/credentials/sessions", method: "POST")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(installationId, forHTTPHeaderField: "gf-installation-id")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await session.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0

        if status == 201, let t = json(data)?["token"] as? String {
            token = t
            return t
        }
        let errors = (json(data)?["errorTypes"] as? [String]) ?? []
        if errors.contains("OTP_REQUIRED") { throw AuthError.otpRequired }
        if status == 409, errors.contains("CHALLENGE_REQUIRED") || response.header("gf-challenge-id") != nil {
            let header = response.header("gf-challenge-id") ?? ""
            let id = header.split(separator: ";").first.map(String.init) ?? ""
            guard !id.isEmpty else { throw AuthError.badResponse("captcha without id") }
            throw AuthError.captchaRequired(challengeId: id)
        }
        if status == 403 || errors.contains("CREDENTIALS_INVALID") { throw AuthError.invalidCredentials }
        throw AuthError.http(status, String(decoding: data, as: UTF8.self))
    }

    func accounts() async throws -> [GameAccount] {
        let (data, status) = try await authed("\(Self.spark)/v1/user/accounts")
        guard status == 200 else { throw status == 401 ? AuthError.sessionExpired : AuthError.http(status, "") }
        guard let all = json(data) else { throw AuthError.badResponse("accounts") }
        return all.values.compactMap { value -> GameAccount? in
            guard let a = value as? [String: Any],
                  let guls = a["guls"] as? [String: Any], guls["game"] as? String == "nostale",
                  let id = a["id"] as? String, let name = a["displayName"] as? String else { return nil }
            return GameAccount(id: id, displayName: name)
        }.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    /// The single-use code NostaleClientX.exe redeems over the pipe.
    func launchCode(for account: GameAccount) async throws -> String {
        let cert = await CertProvider.current()
        do {
            return try await launchCode(for: account, cert: cert)
        } catch let AuthError.http(code, _) where (400..<500).contains(code) && code != 401 {
            // Maybe Gameforge rotated its client certificate: retry once with a fresh copy.
            let fresh = await CertProvider.current(forceRefresh: true)
            guard fresh != cert else { throw AuthError.http(code, "") }
            return try await launchCode(for: account, cert: fresh)
        }
    }

    private func launchCode(for account: GameAccount, cert: String) async throws -> String {
        if chromeVersion == nil { try await loadVersion() }
        let gameSessionId = UUID().uuidString.lowercased()

        // Iovation first; the official client and GflessClient both do this.
        var iov = request("\(Self.spark)/v1/auth/iovation", method: "POST", bearer: true)
        iov.setValue("application/json", forHTTPHeaderField: "Content-Type")
        iov.httpBody = try JSONSerialization.data(withJSONObject: [
            "accountId": account.id, "blackbox": try await blackbox.make(), "type": "play_now",
        ])
        let (iovData, iovResp) = try await session.data(for: iov)
        let iovStatus = (iovResp as? HTTPURLResponse)?.statusCode ?? 0
        if iovStatus == 401 { throw AuthError.sessionExpired }
        guard iovStatus == 200 else { throw AuthError.http(iovStatus, String(decoding: iovData, as: UTF8.self)) }

        // Required: thin/codes fails without a short pause after iovation (GflessClient does the same).
        try await Task.sleep(for: .seconds(1))

        let gsid = "\(gameSessionId)-\(Int.random(in: 1000...9999))"
        let plain = try await blackbox.make(request: [
            "features": [Int.random(in: 1...Int(Int32.max))],
            "installation": installationId,
            "session": gameSessionId,
        ])
        var req = request("\(Self.spark)/v1/auth/thin/codes", method: "POST", bearer: true)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Chrome/\(chromeVersion!) (\(Self.userAgentMagic(cert: cert, chromeVersion: chromeVersion!, installationId: installationId, accountId: account.id)))",
                     forHTTPHeaderField: "User-Agent")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "platformGameAccountId": account.id,
            "gsid": gsid,
            "blackbox": Self.encryptBlackbox(plain, gsid: gsid, accountId: account.id),
            "gameId": Self.nostaleGameId,
        ])
        let (data, response) = try await session.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { throw AuthError.sessionExpired }
        guard status == 201, let code = json(data)?["code"] as? String else {
            throw AuthError.http(status, String(decoding: data, as: UTF8.self))
        }
        return code
    }

    func signOut() { token = nil }

    // MARK: Pure helpers

    static func userAgentMagic(cert: String, chromeVersion: String, installationId: String, accountId: String) -> String {
        let firstDigit = installationId.first(where: \.isNumber).flatMap { $0.wholeNumberValue }
        let even = firstDigit == nil || firstDigit! % 2 == 0
        let sum: String
        if even {
            sum = sha256(sha256(cert) + sha1(chromeVersion) + sha256(installationId) + sha1(accountId))
        } else {
            sum = sha256(sha1(cert) + sha256(chromeVersion) + sha1(installationId) + sha256(accountId))
        }
        return String(accountId.prefix(2)) + (even ? String(sum.prefix(8)) : String(sum.suffix(8)))
    }

    /// XOR with hex(SHA-512(gsid-accountId)) read from both ends, then base64.
    static func encryptBlackbox(_ blackbox: String, gsid: String, accountId: String) -> String {
        let key = Array(sha512("\(gsid)-\(accountId)").utf8)
        let data = Array(blackbox.utf8)
        var out = [UInt8](repeating: 0, count: data.count)
        for i in data.indices {
            let k = i % key.count
            out[i] = data[i] ^ key[k] ^ key[key.count - k - 1]
        }
        return Data(out).base64EncodedString()
    }

    // MARK: Plumbing

    private func loadVersion() async throws {
        let (data, _) = try await session.data(from: Self.versionInfoURL)
        var bytes = data
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes = bytes.dropFirst(3) }
        guard let v = json(Data(bytes))?["version"] as? String else { throw AuthError.badResponse("client version") }
        chromeVersion = "C" + v
    }

    private func request(_ url: String, method: String = "GET", bearer: Bool = false) -> URLRequest {
        var r = URLRequest(url: URL(string: url)!)
        r.httpMethod = method
        r.setValue(Self.browserUserAgent, forHTTPHeaderField: "User-Agent")
        r.setValue(installationId, forHTTPHeaderField: "tnt-installation-id")
        if bearer, let token { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        return r
    }

    private func authed(_ url: String) async throws -> (Data, Int) {
        guard token != nil else { throw AuthError.sessionExpired }
        let (data, response) = try await session.data(for: request(url, bearer: true))
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    private func json(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func hex<D: Sequence>(_ d: D) -> String where D.Element == UInt8 {
        d.map { String(format: "%02x", $0) }.joined()
    }
    static func sha1(_ s: String) -> String { hex(Insecure.SHA1.hash(data: Data(s.utf8))) }
    static func sha256(_ s: String) -> String { hex(SHA256.hash(data: Data(s.utf8))) }
    static func sha512(_ s: String) -> String { hex(SHA512.hash(data: Data(s.utf8))) }
}

private extension URLResponse {
    func header(_ name: String) -> String? { (self as? HTTPURLResponse)?.value(forHTTPHeaderField: name) }
}
