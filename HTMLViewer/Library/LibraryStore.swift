import SwiftUI
import UniformTypeIdentifiers

struct LibraryItem: Identifiable, Hashable {
    var url: URL
    var isFolder: Bool
    var size: Int
    var date: Date
    /// The index page, for folders that are websites.
    var index: URL?

    var id: String { url.path }
    var name: String { url.lastPathComponent }

    var icon: String {
        if isFolder { return index == nil ? "folder.fill" : "globe" }
        switch url.pathExtension.lowercased() {
        case "html", "htm", "xhtml": return "doc.richtext"
        case "css", "scss", "less", "js", "mjs", "ts", "json", "xml": return "curlybraces"
        case "png", "jpg", "jpeg", "gif", "webp", "svg", "heic", "avif", "ico": return "photo"
        case "mp4", "mov", "webm", "m4v": return "film"
        case "mp3", "m4a", "wav", "ogg": return "waveform"
        case "zip": return "doc.zipper"
        default: return "doc"
        }
    }
}

enum LibrarySort: String, CaseIterable, Identifiable {
    case name = "Name", date = "Date", size = "Size"
    var id: String { rawValue }
}

/// The library is the app's Documents folder, so it also shows up in the Files app.
@MainActor
final class LibraryStore: ObservableObject {
    static let shared = LibraryStore()

    let root = SiteRegistry.shared.root
    /// Changes whenever files do, so open folder lists know to reload.
    @Published private(set) var revision = 0
    @Published private(set) var importing = false

    func changed() { revision += 1 }

    /// Puts the sample site into the library the first time the app runs.
    func installWelcomeSite() {
        let key = "welcomeInstalled"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        guard let source = Bundle.main.url(forResource: "Welcome", withExtension: nil, subdirectory: "WebAssets") else { return }
        try? FileManager.default.copyItem(at: source, to: root.appendingPathComponent("Welcome", isDirectory: true))
        changed()
    }

    // MARK: Listing

    nonisolated static func items(in folder: URL, sort: LibrarySort) -> [LibraryItem] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)) ?? []
        let isRoot = SiteRegistry.shared.relativePath(of: folder) == ""
        return urls
            // iOS keeps files handed over by other apps here until they are imported.
            .filter { !(isRoot && $0.lastPathComponent == "Inbox") }
            .map { item(for: $0, keys: keys) }
            .sorted { a, b in
                if a.isFolder != b.isFolder { return a.isFolder }
                switch sort {
                case .date where a.date != b.date: return a.date > b.date
                case .size where a.size != b.size: return a.size > b.size
                default: return a.name.localizedStandardCompare(b.name) == .orderedAscending
                }
            }
    }

    nonisolated private static func item(for url: URL, keys: Set<URLResourceKey>) -> LibraryItem {
        let values = try? url.resourceValues(forKeys: keys)
        let isFolder = values?.isDirectory == true
        return LibraryItem(url: url, isFolder: isFolder, size: values?.fileSize ?? 0,
                           date: values?.contentModificationDate ?? .distantPast,
                           index: isFolder ? SiteResponder.indexFile(in: url) : nil)
    }

    nonisolated static func search(_ query: String, in folder: URL) -> [LibraryItem] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys),
                                                          options: .skipsHiddenFiles) else { return [] }
        var found: [LibraryItem] = []
        for case let url as URL in walker {
            if Task.isCancelled || found.count >= 300 { break }
            if url.lastPathComponent.localizedCaseInsensitiveContains(query) { found.append(item(for: url, keys: keys)) }
        }
        return found
    }

    nonisolated static func uniqueURL(for name: String, in folder: URL) -> URL {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var candidate = folder.appendingPathComponent(name)
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent(ext.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(ext)")
            number += 1
        }
        return candidate
    }

    // MARK: Importing

    /// Copies files and folders into the library. ZIP archives are unpacked into a folder.
    @discardableResult
    func importItems(_ urls: [URL], into folder: URL) async -> [URL] {
        importing = true
        defer {
            importing = false
            changed()
        }
        var imported: [URL] = []
        for url in urls {
            do {
                imported.append(try await Task.detached(priority: .userInitiated) { try Self.copy(url, into: folder) }.value)
            } catch {
                await Dialogs.alert(title: "Could not import \(url.lastPathComponent)", message: error.localizedDescription)
            }
        }
        return imported
    }

    nonisolated private static func copy(_ source: URL, into folder: URL) throws -> URL {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }

        // Coordination makes iCloud download the file first if needed.
        var coordinationError: NSError?
        var result: Result<URL, Error> = .failure(CocoaError(.fileReadUnknown))
        NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &coordinationError) { readable in
            result = Result {
                if readable.pathExtension.lowercased() == "zip" {
                    let name = source.deletingPathExtension().lastPathComponent
                    let target = uniqueURL(for: name, in: folder)
                    do {
                        try ZipArchive.extract(readable, to: target)
                    } catch {
                        try? FileManager.default.removeItem(at: target)
                        throw error
                    }
                    return target
                }
                let target = uniqueURL(for: source.lastPathComponent, in: folder)
                try FileManager.default.copyItem(at: readable, to: target)
                return target
            }
        }
        if let coordinationError { throw coordinationError }
        return try result.get()
    }

    /// Handles a file opened from the Files app or a share sheet.
    func openExternal(_ url: URL) async {
        let relative = SiteRegistry.shared.relativePath(of: url)
        var file = url
        if relative == nil || relative?.hasPrefix("Inbox/") == true {
            guard let imported = await importItems([url], into: root).first else { return }
            if relative != nil { try? FileManager.default.removeItem(at: url) }
            file = imported
        }
        BrowserModel.shared.sheet = nil
        BrowserModel.shared.open(file: file)
    }

    // MARK: Changing files

    func attempt(_ work: () throws -> Void) {
        do { try work() } catch {
            let message = error.localizedDescription
            Task { await Dialogs.alert(title: "That did not work", message: message) }
        }
        changed()
    }

    func create(name: String, text: String, in folder: URL) -> URL? {
        let url = Self.uniqueURL(for: Self.clean(name), in: folder)
        do {
            try Data(text.utf8).write(to: url)
            changed()
            return url
        } catch {
            attempt { throw error }
            return nil
        }
    }

    func createFolder(name: String, in folder: URL) {
        attempt {
            try FileManager.default.createDirectory(at: Self.uniqueURL(for: Self.clean(name), in: folder),
                                                    withIntermediateDirectories: false)
        }
    }

    func rename(_ url: URL, to name: String) { move(url, to: url.deletingLastPathComponent().appendingPathComponent(Self.clean(name))) }

    func move(_ url: URL, into folder: URL) { move(url, to: folder.appendingPathComponent(url.lastPathComponent)) }

    private func move(_ url: URL, to target: URL) {
        guard target.path != url.path else { return }
        let old = SiteRegistry.shared.relativePath(of: url)
        attempt {
            try FileManager.default.moveItem(at: url, to: target)
            if let old, let new = SiteRegistry.shared.relativePath(of: target) { SiteRegistry.shared.moved(from: old, to: new) }
        }
    }

    func duplicate(_ url: URL) {
        attempt {
            try FileManager.default.copyItem(at: url, to: Self.uniqueURL(for: url.lastPathComponent, in: url.deletingLastPathComponent()))
        }
    }

    func delete(_ url: URL) {
        let path = SiteRegistry.shared.relativePath(of: url)
        attempt {
            try FileManager.default.removeItem(at: url)
            if let path { SiteRegistry.shared.removed(path) }
        }
    }

    /// Folders are shared as ZIP archives.
    func share(_ item: LibraryItem) async {
        guard item.isFolder else { return Dialogs.share([item.url]) }
        let source = item.url
        let archive = await Task.detached { () -> URL? in
            var result: URL?
            var error: NSError?
            NSFileCoordinator().coordinate(readingItemAt: source, options: .forUploading, error: &error) { zipped in
                let target = FileManager.default.temporaryDirectory.appendingPathComponent(source.lastPathComponent + ".zip")
                try? FileManager.default.removeItem(at: target)
                if (try? FileManager.default.copyItem(at: zipped, to: target)) != nil { result = target }
            }
            return result
        }.value
        if let archive { Dialogs.share([archive]) }
    }

    private static func clean(_ name: String) -> String {
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: "-")
        return cleaned.isEmpty || cleaned.hasPrefix(".") ? "Untitled" + cleaned : cleaned
    }
}
