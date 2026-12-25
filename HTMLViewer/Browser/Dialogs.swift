import UIKit
import UniformTypeIdentifiers

/// UIKit alerts and share sheets, presented above whatever is on screen.
@MainActor
enum Dialogs {
    static var topViewController: UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.first { $0.activationState == .foregroundActive }?.keyWindow ?? scenes.first?.keyWindow
        var top = window?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }

    /// Resolves exactly once. If the alert goes away without an answer, or could not be shown at all, letting go of
    /// it answers with the fallback. WebKit crashes the app when a page's alert() is never answered.
    private final class Answer<T> {
        private var continuation: CheckedContinuation<T, Never>?
        private let fallback: T

        init(_ continuation: CheckedContinuation<T, Never>, fallback: T) {
            self.continuation = continuation
            self.fallback = fallback
        }

        func give(_ value: T) {
            continuation?.resume(returning: value)
            continuation = nil
        }

        deinit { continuation?.resume(returning: fallback) }
    }

    /// Waits until something can be presented: not on top of another alert, nor during a transition.
    private static func presenter() async -> UIViewController? {
        for _ in 0..<600 {
            if let top = topViewController, !(top is UIAlertController), !top.isBeingPresented, !top.isBeingDismissed,
               top.viewIfLoaded?.window != nil { return top }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return nil
    }

    /// `configure` adds actions that call its argument.
    private static func present<T>(title: String?, message: String?, fallback: T,
                                   configure: (UIAlertController, @escaping (T) -> Void) -> Void) async -> T {
        guard let top = await presenter() else { return fallback }
        return await withCheckedContinuation { continuation in
            let answer = Answer(continuation, fallback: fallback)
            let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
            configure(alert) { answer.give($0) }
            top.present(alert, animated: true)
        }
    }

    // MARK: Files

    private final class PickerDelegate: NSObject, UIDocumentPickerDelegate {
        let onPick: ([URL]) -> Void
        init(onPick: @escaping ([URL]) -> Void) { self.onPick = onPick }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { NSLog("PICKDIAG picked %@", urls.description); onPick(urls) }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { NSLog("PICKDIAG cancelled"); onPick([]) }
    }

    /// The picker only holds its delegate weakly.
    private static var pickerDelegate: PickerDelegate?

    /// Files are handed over as copies. Asking for the originals leaves the picker's Open button dead in apps that were
    /// re-signed for sideloading, because iOS then refuses to grant them access. Folders cannot be copied this way.
    static func pickFiles(folders: Bool, onPick: @escaping ([URL]) -> Void) {
        Task {
            guard let top = await presenter() else { return }
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: folders ? [.folder] : [.item], asCopy: !folders && !UserDefaults.standard.bool(forKey: "diagOriginal"))
            picker.allowsMultipleSelection = true
            let delegate = PickerDelegate { urls in
                pickerDelegate = nil
                if !urls.isEmpty { onPick(urls) }
            }
            pickerDelegate = delegate
            picker.delegate = delegate
            top.present(picker, animated: true)
        }
    }

    static func alert(title: String?, message: String?) async {
        await present(title: title, message: message, fallback: ()) { alert, done in
            alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in done(()) })
        }
    }

    static func confirm(title: String?, message: String?, action: String = "OK", cancel: String = "Cancel",
                        destructive: Bool = false) async -> Bool {
        await present(title: title, message: message, fallback: false) { alert, done in
            alert.addAction(UIAlertAction(title: cancel, style: .cancel) { _ in done(false) })
            alert.addAction(UIAlertAction(title: action, style: destructive ? .destructive : .default) { _ in done(true) })
        }
    }

    static func prompt(title: String?, message: String?, text: String, action: String = "OK") async -> String? {
        await present(title: title, message: message, fallback: nil) { alert, done in
            alert.addTextField {
                $0.text = text
                $0.autocapitalizationType = .none
                $0.autocorrectionType = .no
                $0.clearButtonMode = .whileEditing
            }
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in done(nil) })
            alert.addAction(UIAlertAction(title: action, style: .default) { [weak alert] _ in
                done(alert?.textFields?.first?.text ?? "")
            })
        }
    }

    static func share(_ items: [Any]) {
        guard let top = topViewController else { return }
        let sheet = UIActivityViewController(activityItems: items, applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = top.view
        sheet.popoverPresentationController?.sourceRect = CGRect(x: top.view.bounds.maxX - 40, y: 60, width: 1, height: 1)
        top.present(sheet, animated: true)
    }

    /// Writes text to a temporary file first, so that it is shared as a document.
    static func share(text: String, fileName: String) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        guard (try? Data(text.utf8).write(to: url)) != nil else { return }
        share([url])
    }
}

/// Short confirmation shown at the bottom of the screen.
@MainActor
final class Toast: ObservableObject {
    static let shared = Toast()
    @Published private(set) var text: String?
    private var generation = 0

    func show(_ text: String, seconds: Double = 2.5) {
        generation += 1
        let current = generation
        self.text = text
        UIAccessibility.post(notification: .announcement, argument: text)
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            if self.generation == current { self.text = nil }
        }
    }
}
