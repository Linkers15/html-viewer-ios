import Foundation

/// Maps `site://<id>/path` URLs to files in the library.
///
/// Every top-level folder (or loose top-level file) gets its own random id, and so its own web
/// origin: localStorage, IndexedDB and permissions never leak from one imported site to another.
final class SiteRegistry: @unchecked Sendable {
    static let scheme = "site"
    static let shared: SiteRegistry = {
        let fm = FileManager.default
        let documents = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return SiteRegistry(root: documents, store: JSONFile.directory.appendingPathComponent("sites.json"))
    }()

    struct Site: Codable, Equatable {
        /// Path relative to the library root.
        var path: String
        var isFolder: Bool
    }

    let root: URL
    private let storeURL: URL
    private let lock = NSLock()
    private var sites: [String: Site]

    init(root: URL, store: URL) {
        self.root = root
        storeURL = store
        sites = (try? JSONDecoder().decode([String: Site].self, from: Data(contentsOf: store))) ?? [:]
    }

    // MARK: Paths

    /// iOS reports the same file as both /var/... and /private/var/...
    static func canonicalPath(_ url: URL) -> String {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        return path.hasPrefix("/private/") ? String(path.dropFirst("/private".count)) : path
    }

    /// Path relative to the library root, or nil when the file is outside of it.
    func relativePath(of file: URL) -> String? {
        let rootPath = Self.canonicalPath(root)
        let path = Self.canonicalPath(file)
        if path == rootPath { return "" }
        guard path.hasPrefix(rootPath + "/") else { return nil }
        return String(path.dropFirst(rootPath.count + 1))
    }

    // MARK: File -> URL

    func url(forFile file: URL) -> URL? {
        guard let relative = relativePath(of: file), !relative.isEmpty else { return nil }
        var isDirectory: ObjCBool = false
        FileManager.default.fileExists(atPath: file.path, isDirectory: &isDirectory)

        lock.lock()
        defer { lock.unlock() }

        // The deepest registered folder wins, so a nested folder can be made its own site root.
        let match = sites
            .filter { $0.value.isFolder && (relative == $0.value.path || relative.hasPrefix($0.value.path + "/")) }
            .max { $0.value.path.count < $1.value.path.count }

        let id: String
        let inner: String
        if let match {
            id = match.key
            inner = String(relative.dropFirst(match.value.path.count))
        } else {
            let first = String(relative.split(separator: "/")[0])
            let isFolder = first != relative || isDirectory.boolValue
            id = register(Site(path: first, isFolder: isFolder))
            inner = isFolder ? String(relative.dropFirst(first.count)) : "/" + first
        }
        var path = inner.isEmpty ? "/" : inner
        if isDirectory.boolValue, !path.hasSuffix("/") { path += "/" }
        guard let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return nil }
        return URL(string: "\(Self.scheme)://\(id)\(encoded)")
    }

    /// Makes a folder its own origin so that absolute paths like `/style.css` resolve against it.
    func makeSiteRoot(_ folder: URL) {
        guard let relative = relativePath(of: folder), !relative.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        _ = register(Site(path: relative, isFolder: true))
    }

    /// Must be called with the lock held.
    private func register(_ site: Site) -> String {
        if let existing = sites.first(where: { $0.value == site }) { return existing.key }
        let id = String(format: "%016llx", UInt64.random(in: .min ... .max))
        sites[id] = site
        save()
        return id
    }

    // MARK: URL -> file

    /// The file a site URL points to. Returns nil for unknown sites and for anything outside the site.
    func file(for url: URL) -> URL? {
        guard url.scheme == Self.scheme, let host = url.host else { return nil }
        lock.lock()
        let site = sites[host]
        lock.unlock()
        guard let site else { return nil }

        let decoded = url.path(percentEncoded: false)
        let components = decoded.split(separator: "/").map(String.init).filter { $0 != "." }
        guard !components.contains(".."), !decoded.contains("\0") else { return nil }

        if site.isFolder {
            let base = root.appendingPathComponent(site.path, isDirectory: true)
            let target = components.reduce(base) { $0.appendingPathComponent($1) }
            let basePath = Self.canonicalPath(base)
            let targetPath = Self.canonicalPath(target)
            guard targetPath == basePath || targetPath.hasPrefix(basePath + "/") else { return nil }
            return target
        }
        // A loose file can use other loose files next to it, but never look inside folders.
        guard components.count <= 1 else { return nil }
        let target = root.appendingPathComponent(components.first ?? site.path)
        guard Self.canonicalPath(target) == Self.canonicalPath(root) + "/" + (components.first ?? site.path) else { return nil }
        var isDirectory: ObjCBool = false
        FileManager.default.fileExists(atPath: target.path, isDirectory: &isDirectory)
        return isDirectory.boolValue ? nil : target
    }

    func siteName(forHost host: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return sites[host].map { ($0.path as NSString).lastPathComponent }
    }

    /// Human readable address for the top bar.
    func displayPath(for url: URL) -> String {
        guard url.scheme == Self.scheme, let file = file(for: url), let path = relativePath(of: file) else {
            return url.absoluteString
        }
        return path
    }

    // MARK: Keeping up with file operations

    func moved(from old: String, to new: String) {
        lock.lock()
        defer { lock.unlock() }
        for (id, site) in sites {
            if site.path == old {
                sites[id]?.path = new
            } else if site.path.hasPrefix(old + "/") {
                sites[id]?.path = new + site.path.dropFirst(old.count)
            }
        }
        save()
    }

    func removed(_ path: String) {
        lock.lock()
        defer { lock.unlock() }
        sites = sites.filter { $0.value.path != path && !$0.value.path.hasPrefix(path + "/") }
        save()
    }

    private func save() {
        try? JSONEncoder().encode(sites).write(to: storeURL, options: .atomic)
    }
}
