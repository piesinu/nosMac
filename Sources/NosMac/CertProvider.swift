import Foundation
import Security

/// The Gameforge client certificate whose text goes into the login-code request's
/// User-Agent checksum. It's obfuscated inside the official client, so it comes from
/// GflessClient's published copy (captured from the running client). Fetched copies are
/// validated and cached; the bundled copy is the offline fallback.
enum CertProvider {
    private static let source = URL(string: "https://raw.githubusercontent.com/hatz2/GflessClient/master/Launcher/resources/all_certs.pem")!
    private static var cacheFile: URL { Paths.root.appendingPathComponent("gameforge_cert.pem") }
    private static let maxAge: TimeInterval = 7 * 86_400

    /// The certificate text exactly as hashed: BEGIN…END plus the following newline.
    static func current(forceRefresh: Bool = false) async -> String {
        if !forceRefresh, let cached = read(cacheFile), age(cacheFile) < maxAge { return cached }
        if let fetched = try? await fetch() {
            try? Paths.ensure(Paths.root)
            try? fetched.write(to: cacheFile, atomically: true, encoding: .utf8)
            return fetched
        }
        return read(cacheFile) ?? bundled ?? ""
    }

    /// Days until the certificate in use expires (nil if unknown).
    static func daysLeft() async -> Int? {
        guard let expiry = notValidAfter(await current()) else { return nil }
        return Calendar.current.dateComponents([.day], from: Date(), to: expiry).day
    }

    private static func fetch() async throws -> String {
        let (data, response) = try await URLSession.shared.data(from: source)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let cert = firstCertificate(in: String(decoding: data, as: UTF8.self)), isValid(cert)
        else { throw URLError(.cannotParseResponse) }
        return cert
    }

    /// Same slice GflessClient takes: from BEGIN to END, plus one character.
    static func firstCertificate(in text: String) -> String? {
        guard let begin = text.range(of: "-----BEGIN CERTIFICATE-----"),
              let end = text.range(of: "-----END CERTIFICATE-----", range: begin.upperBound..<text.endIndex)
        else { return nil }
        let stop = text.index(end.upperBound, offsetBy: 1, limitedBy: text.endIndex) ?? end.upperBound
        return String(text[begin.lowerBound..<stop])
    }

    /// A real, currently valid "Event Ingest Client" certificate issued by Gameforge.
    static func isValid(_ pem: String) -> Bool {
        guard !pem.contains("PRIVATE KEY"), let cert = certificate(pem),
              (SecCertificateCopySubjectSummary(cert) as String?) == "Event Ingest Client",
              let issuer = SecCertificateCopyNormalizedIssuerSequence(cert) as Data?,
              String(decoding: issuer, as: UTF8.self).uppercased().contains("GAMEFORGE 4D GMBH"),
              let from = SecCertificateCopyNotValidBeforeDate(cert) as Date?,
              let until = SecCertificateCopyNotValidAfterDate(cert) as Date?
        else { return false }
        return from <= Date() && Date() < until
    }

    private static func certificate(_ pem: String) -> SecCertificate? {
        let body = pem.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("-----") }.joined()
        guard let der = Data(base64Encoded: body) else { return nil }
        return SecCertificateCreateWithData(nil, der as CFData)
    }

    private static func notValidAfter(_ pem: String) -> Date? {
        certificate(pem).flatMap { SecCertificateCopyNotValidAfterDate($0) as Date? }
    }

    private static var bundled: String? {
        Bundle.main.url(forResource: "gameforge_cert", withExtension: "pem").flatMap(read)
    }

    private static func read(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

    private static func age(_ url: URL) -> TimeInterval {
        let date = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date) ?? .distantPast
        return Date().timeIntervalSince(date)
    }
}
