import WebKit

/// WebKit's Swift conveniences for these calls live in libswiftWebKit.dylib, which some iOS versions do not ship;
/// using them stops the app from launching there. The Objective-C originals are always available.
@MainActor
extension WKWebView {
    func runAsync(_ body: String, _ arguments: [String: Any] = [:], in world: WKContentWorld) async throws -> Any? {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Any?, Error>) in
            __callAsyncJavaScript(body, arguments: arguments, inFrame: nil, in: world) { value, error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: value) }
            }
        }
    }

    func pdfData() async throws -> Data {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            __createPDF(with: nil) { data, error in
                if let data { continuation.resume(returning: data) } else {
                    continuation.resume(throwing: error ?? CocoaError(.fileWriteUnknown))
                }
            }
        }
    }
}
