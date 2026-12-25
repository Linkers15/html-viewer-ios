import SwiftUI

struct EditorView: View {
    var document: EditorDocument
    @ObservedObject private var settings = AppSettings.shared
    @StateObject private var controller = CodeEditorController()
    @State private var encoding = String.Encoding.utf8
    @State private var isLoaded = false
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    private var title: String {
        switch document {
        case .file(let url), .remote(let url): return url.lastPathComponent
        case .page(let tab): return tab.displayTitle
        }
    }

    private var language: CodeLanguage {
        switch document {
        case .file(let url), .remote(let url): return CodeLanguage(fileExtension: url.pathExtension)
        case .page: return .html
        }
    }

    private var isReadOnly: Bool { if case .remote = document { return true } else { return false } }

    var body: some View {
        NavigationStack {
            Group {
                if let error {
                    ErrorText(message: error)
                } else if isLoaded {
                    CodeEditor(controller: controller, language: language, fontSize: settings.editorFontSize,
                               tabWidth: settings.editorTabWidth, isEditable: !isReadOnly)
                        .ignoresSafeArea(.container, edges: .bottom)
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(controller.isDirty ? "\(title) •" : title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
        }
        .interactiveDismissDisabled(controller.isDirty)
        .task { await load() }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) { Button("Close", action: close) }
        ToolbarItemGroup(placement: .primaryAction) {
            Menu {
                Button("Find and Replace", systemImage: "magnifyingglass") { controller.find() }
                Button("Go to Line", systemImage: "arrow.right.to.line", action: goToLine)
                Button("Copy All", systemImage: "doc.on.doc") { UIPasteboard.general.string = controller.text }
                Button("Share", systemImage: "square.and.arrow.up") {
                    if case .file(let url) = document, !controller.isDirty { Dialogs.share([url]) } else {
                        Dialogs.share(text: controller.text, fileName: title.contains(".") ? title : "page.html")
                    }
                }
                Section("Text Size") {
                    Button("Larger", systemImage: "plus") { settings.editorFontSize = min(28, settings.editorFontSize + 1) }
                    Button("Smaller", systemImage: "minus") { settings.editorFontSize = max(8, settings.editorFontSize - 1) }
                }
            } label: { Label("More", systemImage: "ellipsis.circle") }
            if case .page = document {
                Button("Apply", action: save).disabled(!controller.isDirty)
            } else if !isReadOnly {
                Button("Save", action: save).disabled(!controller.isDirty)
            }
        }
    }

    private func load() async {
        guard !isLoaded else { return }
        do {
            switch document {
            case .file(let url):
                let result = try await Task.detached { try CodeFile.read(url) }.value
                controller.text = result.text
                encoding = result.encoding
            case .page(let tab):
                controller.text = try await tab.call("source()")
            case .remote(let url):
                let (data, _) = try await URLSession.shared.data(from: url)
                controller.text = String(decoding: data, as: UTF8.self)
            }
            isLoaded = true
        } catch { self.error = error.localizedDescription }
    }

    private func save() {
        let text = controller.text
        switch document {
        case .file(let url):
            do {
                try CodeFile.write(text, to: url, encoding: encoding)
                controller.isDirty = false
                BrowserModel.shared.fileChanged(url)
                LibraryStore.shared.changed()
            } catch {
                Task { await Dialogs.alert(title: "Could not save", message: error.localizedDescription) }
            }
        case .page(let tab):
            // Keeps the address, so relative links and storage still work. Reloading undoes it.
            tab.webView?.loadHTMLString(text, baseURL: tab.url)
            controller.isDirty = false
            dismiss()
        case .remote:
            break
        }
    }

    private func close() {
        guard controller.isDirty else { return dismiss() }
        Task {
            if await Dialogs.confirm(title: "Discard changes?", message: "Your edits to \(title) are not saved.",
                                     action: "Discard", cancel: "Keep Editing", destructive: true) { dismiss() }
        }
    }

    private func goToLine() {
        Task {
            if let line = await Dialogs.prompt(title: "Go to Line", message: nil, text: "").flatMap({ Int($0) }) {
                controller.goTo(line: line)
            }
        }
    }
}
