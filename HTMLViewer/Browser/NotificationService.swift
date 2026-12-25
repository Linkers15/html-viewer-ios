import UIKit
import UserNotifications

/// Backs `window.Notification` with iOS notifications, with a separate permission for every origin.
@MainActor
final class NotificationService: NSObject, ObservableObject {
    static let shared = NotificationService()

    /// "granted" or "denied" by origin. Origins that never asked are absent.
    @Published private(set) var permissions: [String: String]
    private let key = "notificationPermissions"
    private let center = UNUserNotificationCenter.current()

    override init() {
        permissions = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
        super.init()
        center.delegate = self
    }

    func requestPermission(for origin: String) async -> String {
        if let known = permissions[origin] { return known }
        let allowed = await Dialogs.confirm(
            title: "“\(displayName(for: origin))” would like to send you notifications",
            message: "You can change this later in Settings.", action: "Allow", cancel: "Don’t Allow")
        guard allowed else {
            set("denied", for: origin)
            return "denied"
        }
        // A refusal at system level is not remembered per page, so it can be fixed in the Settings app.
        guard (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) == true else { return "denied" }
        set("granted", for: origin)
        return "granted"
    }

    func set(_ permission: String?, for origin: String) {
        permissions[origin] = permission
        UserDefaults.standard.set(permissions, forKey: key)
        BrowserModel.shared.refreshScripts()
    }

    func displayName(for origin: String) -> String {
        guard let url = URL(string: origin), let host = url.host else { return origin }
        return url.scheme == SiteRegistry.scheme ? SiteRegistry.shared.siteName(forHost: host) ?? "Deleted site" : host
    }

    /// Returns an error message, or nil on success.
    func show(id: String, title: String, body: String, silent: Bool, delay: Double, origin: String, page: URL?) async -> String? {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.subtitle = displayName(for: origin)
        content.threadIdentifier = origin
        content.sound = silent ? nil : .default
        content.userInfo = ["id": id, "url": page?.absoluteString ?? ""]
        let trigger = delay >= 1000 ? UNTimeIntervalNotificationTrigger(timeInterval: delay / 1000, repeats: false) : nil
        do {
            try await center.add(UNNotificationRequest(identifier: "\(origin)|\(id)", content: content, trigger: trigger))
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func close(id: String, origin: String) {
        center.removeDeliveredNotifications(withIdentifiers: ["\(origin)|\(id)"])
        center.removePendingNotificationRequests(withIdentifiers: ["\(origin)|\(id)"])
    }
}

extension NotificationService: UNUserNotificationCenterDelegate {
    // Completion handlers instead of async: iOS requires the reply on the main thread and crashes the app otherwise,
    // and the async versions reply from a background thread.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler reply: @escaping (UNNotificationPresentationOptions) -> Void) {
        DispatchQueue.main.async { reply([.banner, .list, .sound]) }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler reply: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        let id = info["id"] as? String ?? ""
        let url = (info["url"] as? String).flatMap(URL.init(string:))
        DispatchQueue.main.async {
            BrowserModel.shared.openFromNotification(url: url, id: id)
            reply()
        }
    }
}
