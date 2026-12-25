import Compression
import Foundation

/// Minimal ZIP reader, enough to import website archives without a third-party dependency.
enum ZipArchive {
    enum Failure: LocalizedError {
        case notAZip, unsupported(String), corrupt, tooLarge

        var errorDescription: String? {
            switch self {
            case .notAZip: return "This file is not a ZIP archive."
            case .unsupported(let what): return "This ZIP uses \(what), which is not supported."
            case .corrupt: return "The ZIP archive is damaged."
            case .tooLarge: return "The ZIP archive is too large to extract."
            }
        }
    }

    struct Entry {
        var path: String
        var method: Int
        var flags: Int
        var compressedSize: Int
        var size: Int
        var offset: Int
        var isDirectory: Bool { path.hasSuffix("/") }
    }

    static let maximumTotalSize = 4_000_000_000

    static func entries(in data: Data) throws -> [Entry] {
        guard data.count >= 22 else { throw Failure.notAZip }
        // The end-of-directory record sits at the end, behind a comment of up to 64 KB.
        var end = data.count - 22
        let limit = max(0, end - 65_535)
        while data.u32(end) != 0x0605_4b50 {
            guard end > limit else { throw Failure.notAZip }
            end -= 1
        }
        let count = data.u16(end + 10)
        var cursor = data.u32(end + 16)
        guard count != 0xFFFF, cursor != 0xFFFF_FFFF else { throw Failure.unsupported("the ZIP64 format") }

        var result: [Entry] = []
        for _ in 0..<count {
            guard cursor + 46 <= data.count, data.u32(cursor) == 0x0201_4b50 else { throw Failure.corrupt }
            let nameLength = data.u16(cursor + 28)
            guard cursor + 46 + nameLength <= data.count else { throw Failure.corrupt }
            let name = data.subdata(in: data.startIndex + cursor + 46 ..< data.startIndex + cursor + 46 + nameLength)
            let path = String(data: name, encoding: .utf8) ?? String(data: name, encoding: .isoLatin1) ?? ""
            result.append(Entry(path: path.replacingOccurrences(of: "\\", with: "/"),
                                method: data.u16(cursor + 10), flags: data.u16(cursor + 8),
                                compressedSize: data.u32(cursor + 20), size: data.u32(cursor + 24),
                                offset: data.u32(cursor + 42)))
            cursor += 46 + nameLength + data.u16(cursor + 30) + data.u16(cursor + 32)
        }
        return result
    }

    /// Extracts into `folder`. When everything sits inside one top-level folder, that folder is unwrapped.
    static func extract(_ archive: URL, to folder: URL) throws {
        let data = try Data(contentsOf: archive, options: .mappedIfSafe)
        let entries = try entries(in: data).filter { entry in
            let parts = entry.path.split(separator: "/")
            return parts.first != "__MACOSX" && parts.last != ".DS_Store" && !parts.isEmpty
        }
        guard entries.reduce(0, { $0 + $1.size }) <= maximumTotalSize else { throw Failure.tooLarge }

        let topLevel = Set(entries.map { $0.path.split(separator: "/")[0] })
        let unwrap = topLevel.count == 1 && entries.allSatisfy { $0.isDirectory || $0.path.contains("/") }
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)

        for entry in entries {
            var parts = entry.path.split(separator: "/").map(String.init)
            // Never write outside of the destination.
            guard !entry.path.hasPrefix("/"), !parts.contains("..") else { throw Failure.corrupt }
            if unwrap { parts.removeFirst() }
            guard !parts.isEmpty else { continue }
            let target = parts.reduce(folder) { $0.appendingPathComponent($1) }
            if entry.isDirectory {
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
            } else {
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try write(entry, of: data, to: target)
            }
        }
    }

    private static func write(_ entry: Entry, of data: Data, to target: URL) throws {
        guard entry.flags & 1 == 0 else { throw Failure.unsupported("a password") }
        guard entry.offset + 30 <= data.count, data.u32(entry.offset) == 0x0403_4b50 else { throw Failure.corrupt }
        let start = entry.offset + 30 + data.u16(entry.offset + 26) + data.u16(entry.offset + 28)
        let end = start + entry.compressedSize
        guard end <= data.count else { throw Failure.corrupt }

        guard FileManager.default.createFile(atPath: target.path, contents: nil) else { throw Failure.corrupt }
        let handle = try FileHandle(forWritingTo: target)
        defer { try? handle.close() }

        switch entry.method {
        case 0:
            try handle.write(contentsOf: data[data.startIndex + start ..< data.startIndex + end])
        case 8:
            guard entry.size > 0 else { return }
            var written = 0
            let filter = try OutputFilter(.decompress, using: .zlib) { chunk in
                guard let chunk else { return }
                written += chunk.count
                // A lying header must not be able to fill the disk.
                guard written <= entry.size else { throw Failure.corrupt }
                try handle.write(contentsOf: chunk)
            }
            var cursor = start
            while cursor < end {
                let next = min(cursor + 262_144, end)
                try filter.write(data[data.startIndex + cursor ..< data.startIndex + next])
                cursor = next
            }
            try filter.finalize()
            guard written == entry.size else { throw Failure.corrupt }
        default:
            throw Failure.unsupported("an unusual compression method")
        }
    }
}

private extension Data {
    func u16(_ offset: Int) -> Int {
        Int(self[startIndex + offset]) | Int(self[startIndex + offset + 1]) << 8
    }

    func u32(_ offset: Int) -> Int {
        u16(offset) | u16(offset + 2) << 16
    }
}
