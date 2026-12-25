import Foundation

enum EditorDocument: Identifiable {
    /// A file in the library.
    case file(URL)
    /// The live HTML of an open page.
    case page(Tab)
    /// A script or stylesheet of a web page. View only.
    case remote(URL)

    var id: String {
        switch self {
        case .file(let url), .remote(let url): return url.absoluteString
        case .page(let tab): return tab.id.uuidString
        }
    }
}

enum CodeFile {
    static let textExtensions: Set<String> = [
        "html", "htm", "xhtml", "css", "scss", "less", "js", "mjs", "cjs", "jsx", "ts", "tsx", "json", "map", "webmanifest",
        "svg", "xml", "txt", "md", "markdown", "csv", "log", "yml", "yaml", "toml", "ini", "vue", "svelte", "php", "py", "rb",
        "sh", "c", "h", "cpp", "swift", "java", "sql", "env", "gitignore", "htaccess",
    ]
    static let pageExtensions: Set<String> = ["html", "htm", "xhtml", "svg"]

    static func isPage(_ url: URL) -> Bool { pageExtensions.contains(url.pathExtension.lowercased()) }

    static func isText(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return textExtensions.contains(ext) || ext.isEmpty
    }

    /// Reads text and reports the encoding, so that saving does not silently convert the file.
    static func read(_ url: URL) throws -> (text: String, encoding: String.Encoding) {
        let data = try Data(contentsOf: url)
        if let text = String(data: data, encoding: .utf8) { return (text, .utf8) }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]), let text = String(data: data, encoding: .utf16) {
            return (text, .utf16)
        }
        // Every byte sequence is valid Latin-1, so nothing is lost on the way back.
        return (String(data: data, encoding: .isoLatin1) ?? "", .isoLatin1)
    }

    static func write(_ text: String, to url: URL, encoding: String.Encoding) throws {
        try (text.data(using: encoding) ?? Data(text.utf8)).write(to: url, options: .atomic)
    }
}
