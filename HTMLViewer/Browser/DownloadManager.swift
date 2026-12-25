import WebKit

/// Saves downloads to the Downloads folder of the library.
@MainActor
final class DownloadManager: NSObject, WKDownloadDelegate {
    static let shared = DownloadManager()
    private var destinations: [ObjectIdentifier: (download: WKDownload, url: URL?)] = [:]

    func track(_ download: WKDownload) {
        destinations[ObjectIdentifier(download)] = (download, nil)
        download.delegate = self
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        let folder = LibraryStore.shared.root.appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = suggestedFilename.replacingOccurrences(of: "/", with: "-")
        let url = LibraryStore.uniqueURL(for: name.isEmpty ? "download" : name, in: folder)
        destinations[ObjectIdentifier(download)] = (download, url)
        Toast.shared.show("Downloading \(url.lastPathComponent)")
        return url
    }

    func downloadDidFinish(_ download: WKDownload) {
        if let url = destinations.removeValue(forKey: ObjectIdentifier(download))?.url {
            Toast.shared.show("Saved \(url.lastPathComponent) to Downloads")
        }
        LibraryStore.shared.changed()
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        destinations.removeValue(forKey: ObjectIdentifier(download))
        Toast.shared.show("Download failed: \(error.localizedDescription)")
    }
}
