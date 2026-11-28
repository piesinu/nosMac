import Foundation

/// A post from the NosTale news feed shown on gameforge.com/play/nostale.
struct NewsItem: Identifiable, Decodable, Hashable {
    let id: String
    let title: String
    let content: String
    let imageSmall: String?
    let imageBig: String?
    let publishDate: Date
    let endDate: Date?
    let tags: [String]?
    let link: String?
    let showInProductpage: Int?
    let showAsEvent: Int?

    var smallImageURL: URL? { imageSmall.flatMap(URL.init(string:)) }
    var bigImageURL: URL? { (imageBig ?? imageSmall).flatMap(URL.init(string:)) }
    var linkURL: URL? { link.flatMap { $0.isEmpty ? nil : URL(string: $0) } }
    var isEvent: Bool { showAsEvent == 1 }

    /// The body uses Markdown (bold) with Windows line breaks.
    var body: AttributedString {
        let text = content.replacingOccurrences(of: "\r\n", with: "\n")
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

enum NewsFeed {
    /// Gameforge's feed in the Mac's preferred language. Languages Gameforge doesn't
    /// translate come back in English, and unknown codes fall back to en_GB.
    static func load() async throws -> [NewsItem] {
        do {
            return try await fetch(locale: systemLocale)
        } catch {
            return try await fetch(locale: "en_GB")
        }
    }

    /// e.g. "pl-PL" → "pl_PL"; a bare "pl" borrows the Mac's region, or repeats the language.
    static var systemLocale: String {
        let preferred = Locale(identifier: Locale.preferredLanguages.first ?? "en-GB")
        let language = preferred.language.languageCode?.identifier ?? "en"
        let region = preferred.region?.identifier ?? Locale.current.region?.identifier ?? language.uppercased()
        return "\(language)_\(region)"
    }

    private static func fetch(locale: String) async throws -> [NewsItem] {
        let url = URL(string: "https://gameforge.com/api/v1/product/nostale/news/\(locale)")!
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode([NewsItem].self, from: data)
            .filter { $0.showInProductpage != 0 }
            .sorted { $0.publishDate > $1.publishDate }
    }
}
