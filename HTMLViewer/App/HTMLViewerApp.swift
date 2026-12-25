import SwiftUI

@main
struct HTMLViewerApp: App {
    init() {
        CrashReporter.shared.start()
        // Must exist before launch finishes, or a tap on a notification that starts the app is lost.
        _ = NotificationService.shared
        LibraryStore.shared.installWelcomeSite()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .onOpenURL { url in if url.isFileURL { Task { await LibraryStore.shared.openExternal(url) } } }
                .task { WebViewFactory.prewarm(after: 0.1) }
        }
    }
}

struct RootView: View {
    @ObservedObject private var browser = BrowserModel.shared
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var toast = Toast.shared

    var body: some View {
        ZStack {
            TabView {
                LibraryView().tabItem { Label("Library", systemImage: "folder") }
                NavigationStack { HistoryView(browser: browser) }.tabItem { Label("Bookmarks", systemImage: "bookmark") }
                SettingsView().tabItem { Label("Settings", systemImage: "gearshape") }
            }
            .accessibilityHidden(browser.isPresented)
            // Kept in the hierarchy so that pages go on running while the library is in front.
            BrowserView(browser: browser)
                .opacity(browser.isPresented ? 1 : 0)
                .allowsHitTesting(browser.isPresented)
                .accessibilityHidden(!browser.isPresented)
        }
        .overlay(alignment: .bottom) {
            if let text = toast.text {
                Text(text).font(.footnote).padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.bottom, 70)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: browser.isPresented)
        .animation(.easeOut(duration: 0.2), value: toast.text)
        .preferredColorScheme(settings.theme.colorScheme)
    }
}
