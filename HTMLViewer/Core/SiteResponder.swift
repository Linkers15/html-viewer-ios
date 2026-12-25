import Foundation
import UniformTypeIdentifiers

/// Turns a `site://` request into an HTTP-style response. Free of WebKit so it can be unit tested.
struct SiteResponder {
    struct Response {
        var status: Int
        var headers: [String: String]
        var body: Data
    }

    let registry: SiteRegistry

    /// Resolves folders to their index page.
    func documentFile(for url: URL) -> URL? {
        guard let file = registry.file(for: url) else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: file.path, isDirectory: &isDirectory) else { return nil }
        return isDirectory.boolValue ? Self.indexFile(in: file) : file
    }

    static func indexFile(in folder: URL) -> URL? {
        for name in ["index.html", "index.htm", "Index.html", "default.html"] {
            let candidate = folder.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        }
        return nil
    }

    func respond(to request: URLRequest) -> Response {
        guard let url = request.url, let file = registry.file(for: url) else {
            return Self.page(status: 404, title: "Not found", detail: "This file is no longer in your library.")
        }
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: file.path, isDirectory: &isDirectory)

        if exists, isDirectory.boolValue {
            // Relative links only work when the folder URL ends with a slash.
            if !url.path(percentEncoded: true).hasSuffix("/") {
                let html = "<script>location.replace(location.pathname + '/' + location.search + location.hash)</script>"
                return Response(status: 200, headers: ["Content-Type": "text/html; charset=utf-8"], body: Data(html.utf8))
            }
            if let index = Self.indexFile(in: file) { return serve(index, request: request) }
            return listing(of: file)
        }
        if exists { return serve(file, request: request) }

        // Single-page apps: unknown routes without an extension load the site's index page.
        let isPage = request.mainDocumentURL == url
        if isPage, file.pathExtension.isEmpty,
           let rootURL = URL(string: "/", relativeTo: url)?.absoluteURL,
           let index = documentFile(for: rootURL) {
            return serve(index, request: request)
        }
        return Self.page(status: 404, title: "Not found", detail: url.path(percentEncoded: false))
    }

    private func serve(_ file: URL, request: URLRequest) -> Response {
        // Mapping keeps videos out of memory. Small files are simply read: a mapped file that shrinks crashes the reader.
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard let data = try? Data(contentsOf: file, options: size > 4_000_000 ? .mappedIfSafe : []) else {
            return Self.page(status: 500, title: "Could not read file", detail: file.lastPathComponent)
        }
        var headers = [
            "Content-Type": Self.contentType(for: file, data: data),
            "Cache-Control": "no-cache",
            "Accept-Ranges": "bytes",
        ]
        if let header = request.value(forHTTPHeaderField: "Range") {
            guard let range = Self.byteRange(header, length: data.count) else {
                headers["Content-Range"] = "bytes */\(data.count)"
                return Response(status: 416, headers: headers, body: Data())
            }
            headers["Content-Range"] = "bytes \(range.lowerBound)-\(range.upperBound - 1)/\(data.count)"
            headers["Content-Length"] = "\(range.count)"
            return Response(status: 206, headers: headers, body: data[data.startIndex + range.lowerBound ..< data.startIndex + range.upperBound])
        }
        headers["Content-Length"] = "\(data.count)"
        return Response(status: 200, headers: headers, body: data)
    }

    /// Parses a single `bytes=a-b` range. Returns nil when it cannot be satisfied.
    static func byteRange(_ header: String, length: Int) -> Range<Int>? {
        guard length > 0, header.hasPrefix("bytes=") else { return nil }
        let spec = header.dropFirst(6).split(separator: ",").first ?? ""
        let parts = spec.split(separator: "-", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2 else { return nil }
        if parts[0].isEmpty {
            guard let suffix = Int(parts[1]), suffix > 0 else { return nil }
            return max(0, length - suffix)..<length
        }
        guard let start = Int(parts[0]), start >= 0, start < length else { return nil }
        if parts[1].isEmpty { return start..<length }
        guard let end = Int(parts[1]), end >= start else { return nil }
        return start..<(min(end, length - 1) + 1)
    }

    // MARK: Content types

    private static let types: [String: String] = [
        "html": "text/html", "htm": "text/html", "xhtml": "application/xhtml+xml",
        "js": "text/javascript", "mjs": "text/javascript", "css": "text/css",
        "json": "application/json", "map": "application/json", "webmanifest": "application/manifest+json",
        "svg": "image/svg+xml", "wasm": "application/wasm", "xml": "application/xml",
        "txt": "text/plain", "md": "text/plain", "log": "text/plain", "csv": "text/plain",
        "ts": "text/plain", "tsx": "text/plain", "jsx": "text/plain", "yml": "text/plain", "yaml": "text/plain",
        "woff": "font/woff", "woff2": "font/woff2", "ttf": "font/ttf", "otf": "font/otf",
        "webp": "image/webp", "avif": "image/avif", "ico": "image/x-icon",
        "webm": "video/webm", "mp4": "video/mp4", "mp3": "audio/mpeg", "ogg": "audio/ogg",
        "glb": "model/gltf-binary", "gltf": "model/gltf+json",
    ]

    static func mimeType(for file: URL) -> String {
        let ext = file.pathExtension.lowercased()
        return types[ext] ?? UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
    }

    static func contentType(for file: URL, data: Data) -> String {
        let mime = mimeType(for: file)
        let isText = mime.hasPrefix("text/") || mime.contains("json") || mime.contains("xml")
        // Only claim UTF-8 when it is true, so legacy pages keep their own <meta charset>.
        guard isText, data.count < 8_000_000, String(data: data, encoding: .utf8) != nil else { return mime }
        return mime + "; charset=utf-8"
    }

    // MARK: Generated pages

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func shell(_ title: String, _ body: String) -> Data {
        Data("""
        <!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>\(escape(title))</title>
        <style>:root{color-scheme:light dark}body{font:17px -apple-system,sans-serif;margin:32px 20px}
        a{display:block;padding:12px 0;border-bottom:1px solid #8883;text-decoration:none;word-break:break-word}</style>
        <h2>\(escape(title))</h2>\(body)
        """.utf8)
    }

    private static func page(status: Int, title: String, detail: String) -> Response {
        Response(status: status, headers: ["Content-Type": "text/html; charset=utf-8"],
                 body: shell(title, "<p>\(escape(detail))</p>"))
    }

    private func listing(of folder: URL) -> Response {
        let names = ((try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? [])
            .map { url -> String in
                let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
                return url.lastPathComponent + (isDirectory ? "/" : "")
            }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let links = names.map { name -> String in
            let href = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name
            return "<a href=\"./\(href)\">\(Self.escape(name))</a>"
        }
        return Response(status: 200, headers: ["Content-Type": "text/html; charset=utf-8"],
                        body: Self.shell(folder.lastPathComponent, links.joined()))
    }
}
