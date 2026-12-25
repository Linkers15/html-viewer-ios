import Foundation
import MetricKit

/// Keeps crash details on the device so they can be shared from Settings. Nothing is sent anywhere.
final class CrashReporter: NSObject, MXMetricManagerSubscriber {
    static let shared = CrashReporter()

    static let folder: URL = {
        let url = JSONFile.directory.appendingPathComponent("Crashes", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    func start() {
        // Exceptions carry a readable reason, which iOS's own report often lacks.
        NSSetUncaughtExceptionHandler { exception in
            CrashReporter.save("""
            \(exception.name.rawValue): \(exception.reason ?? "no reason given")

            \(exception.callStackSymbols.joined(separator: "\n"))
            """, kind: "exception")
        }
        // Everything else arrives from iOS the next time the app starts.
        MXMetricManager.shared.add(self)
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for crash in payloads.flatMap({ $0.crashDiagnostics ?? [] }) {
            Self.save(String(decoding: crash.jsonRepresentation(), as: UTF8.self), kind: "crash")
        }
    }

    static func save(_ details: String, kind: String) {
        let info = ProcessInfo.processInfo
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] ?? "?"
        let text = "HTML Viewer \(version) (\(build)), iOS \(info.operatingSystemVersionString)\n\(Date())\n\n\(details)\n"
        let name = "\(kind)-\(Int(Date().timeIntervalSince1970))-\(UInt16.random(in: .min ... .max)).txt"
        try? Data(text.utf8).write(to: folder.appendingPathComponent(name), options: .atomic)
    }

    static func reports() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }
}
