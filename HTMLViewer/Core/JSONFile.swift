import Foundation

/// Small JSON documents kept in Application Support.
enum JSONFile {
    static let directory: URL = {
        let fm = FileManager.default
        let url = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    private static let queue = DispatchQueue(label: "json-file", qos: .utility)

    static func load<T: Decodable>(_ name: String, default fallback: T) -> T {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(name)) else { return fallback }
        return (try? JSONDecoder().decode(T.self, from: data)) ?? fallback
    }

    static func save<T: Encodable>(_ value: T, to name: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        queue.async {
            try? data.write(to: directory.appendingPathComponent(name), options: .atomic)
        }
    }
}
