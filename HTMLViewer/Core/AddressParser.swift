import Foundation

enum SearchEngine: String, CaseIterable, Identifiable {
    case duckDuckGo = "DuckDuckGo", google = "Google", bing = "Bing", brave = "Brave"
    var id: String { rawValue }

    var prefix: String {
        switch self {
        case .duckDuckGo: return "https://duckduckgo.com/?q="
        case .google: return "https://www.google.com/search?q="
        case .bing: return "https://www.bing.com/search?q="
        case .brave: return "https://search.brave.com/search?q="
        }
    }
}

enum AddressParser {
    /// Turns what someone typed in the address bar into a URL: an address when it looks like one, else a search.
    static func url(from input: String, engine: SearchEngine) -> URL? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let lower = text.lowercased()
        if ["http://", "https://", "site://", "about:", "data:"].contains(where: lower.hasPrefix) {
            return URL(string: text)
        }
        if !text.contains(" ") {
            let host = lower.prefix { !"/?#".contains($0) }
            let name = host.split(separator: ":").first.map(String.init) ?? ""
            let isIP = name.split(separator: ".").count == 4 && name.allSatisfy { $0.isNumber || $0 == "." }
            if name == "localhost" || isIP || name.hasSuffix(".local") { return URL(string: "http://" + text) }
            let labels = name.split(separator: ".", omittingEmptySubsequences: false)
            if labels.count > 1, labels.allSatisfy({ !$0.isEmpty }), labels.last!.count > 1,
               labels.last!.allSatisfy(\.isLetter) {
                return URL(string: "https://" + text)
            }
        }
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return text.addingPercentEncoding(withAllowedCharacters: allowed).flatMap { URL(string: engine.prefix + $0) }
    }
}
