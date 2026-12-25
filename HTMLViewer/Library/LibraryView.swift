import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @State private var path: [URL] = []

    var body: some View {
        NavigationStack(path: $path) {
            FolderView(folder: LibraryStore.shared.root, isRoot: true)
                .navigationDestination(for: URL.self) { FolderView(folder: $0, isRoot: false) }
        }
    }
}

private struct FolderView: View {
    var folder: URL
    var isRoot: Bool

    @ObservedObject private var store = LibraryStore.shared
    @ObservedObject private var browser = BrowserModel.shared
    @AppStorage("librarySort") private var sort = LibrarySort.name
    @State private var items: [LibraryItem] = []
    @State private var isLoaded = false
    @State private var query = ""
    @State private var editing: EditorDocument?
    @State private var moving: LibraryItem?

    private struct LoadKey: Equatable { var revision: Int; var sort: LibrarySort; var query: String }

    var body: some View {
        List {
            if isRoot, query.isEmpty, let tab = browser.current {
                Button { browser.resume() } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Continue browsing")
                            Text("\(tab.displayTitle), \(browser.tabs.count) open").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    } icon: { Image(systemName: "square.on.square") }
                }
                .tint(.primary)
            }
            ForEach(items) { item in row(item) }
        }
        .listStyle(.plain)
        .overlay {
            if isLoaded, items.isEmpty {
                if query.isEmpty { empty } else { Text("No files match “\(query)”.").foregroundStyle(.secondary) }
            }
        }
        .overlay { if store.importing { ProgressView("Importing…").padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)) } }
        .navigationTitle(isRoot ? "Library" : folder.lastPathComponent)
        .navigationBarTitleDisplayMode(isRoot ? .large : .inline)
        .searchable(text: $query, prompt: "Search files")
        .toolbar { toolbar }
        .refreshable { store.changed() }
        .task(id: LoadKey(revision: store.revision, sort: sort, query: query)) { await load() }
        .sheet(item: $editing) { EditorView(document: $0) }
        .sheet(item: $moving) { item in FolderPicker(item: item) }
    }

    private func load() async {
        let folder = folder, sort = sort, query = query
        if !query.isEmpty { try? await Task.sleep(nanoseconds: 200_000_000) }
        guard !Task.isCancelled else { return }
        let task = Task.detached(priority: .userInitiated) {
            query.isEmpty ? LibraryStore.items(in: folder, sort: sort) : LibraryStore.search(query, in: folder)
        }
        let result = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        guard !Task.isCancelled else { return }
        items = result
        isLoaded = true
    }

    private var empty: some View {
        VStack(spacing: 14) {
            Text(isRoot ? "Import a file or a website folder to get started." : "This folder is empty.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("Import Files") { pick(folders: false) }.buttonStyle(.borderedProminent)
            Button("Import Website Folder") { pick(folders: true) }
        }
        .padding(32)
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Menu {
                Section {
                    Button("Import Files or ZIP", systemImage: "square.and.arrow.down") { pick(folders: false) }
                    Button("Import Website Folder", systemImage: "folder.badge.plus") { pick(folders: true) }
                    Button("Download from Web Address", systemImage: "link") { Task { await importFromWeb() } }
                }
                Section {
                    Button("New HTML File", systemImage: "doc.badge.plus") { Task { await newFile() } }
                    Button("New File from Clipboard", systemImage: "doc.on.clipboard") {
                        if let text = UIPasteboard.general.string,
                           let url = store.create(name: "Pasted.html", text: text, in: folder) { browser.open(file: url) }
                    }
                    Button("New Folder", systemImage: "folder") {
                        Task {
                            if let name = await Dialogs.prompt(title: "New Folder", message: nil, text: "", action: "Create") {
                                store.createFolder(name: name, in: folder)
                            }
                        }
                    }
                }
            } label: { Label("Add", systemImage: "plus") }
        }
        ToolbarItem(placement: .secondaryAction) {
            Picker("Sort By", selection: $sort) { ForEach(LibrarySort.allCases) { Text($0.rawValue).tag($0) } }
        }
        ToolbarItem(placement: .secondaryAction) {
            Button("New Browser Tab", systemImage: "plus.square.on.square") { browser.newTab() }
        }
    }

    // MARK: Rows

    @ViewBuilder private func row(_ item: LibraryItem) -> some View {
        Group {
            if item.isFolder {
                NavigationLink(value: item.url) {
                    HStack {
                        label(item)
                        if let index = item.index {
                            Button("Open") { browser.open(file: index) }
                                .buttonStyle(.bordered).buttonBorderShape(.capsule).font(.footnote.bold())
                                .accessibilityLabel("Open \(item.name)")
                        }
                    }
                }
            } else {
                Button { open(item) } label: { label(item) }.tint(.primary)
            }
        }
        .contextMenu { menu(item) }
        // Not `role: .destructive`: that takes the row out of the list at once, and when the item is still there because
        // the app asks first, the list no longer matches its data and iOS crashes. The same goes for every swipe button.
        .swipeActions {
            Button("Delete", systemImage: "trash") { confirmDelete(item) }.tint(.red)
            Button("Rename", systemImage: "pencil") { rename(item) }
        }
    }

    private func label(_ item: LibraryItem) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).lineLimit(2)
                Text(detail(item)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } icon: { Image(systemName: item.icon) }
    }

    private func detail(_ item: LibraryItem) -> String {
        if !query.isEmpty { return SiteRegistry.shared.relativePath(of: item.url) ?? "" }
        let date = item.date.formatted(date: .abbreviated, time: .shortened)
        return item.isFolder ? date : "\(Int64(item.size).formatted(.byteCount(style: .file))), \(date)"
    }

    @ViewBuilder private func menu(_ item: LibraryItem) -> some View {
        if let page = item.index ?? (item.isFolder ? nil : item.url) {
            Section {
                Button("Open with Top Bar", systemImage: ViewMode.topBar.icon) { browser.open(file: page, mode: .topBar) }
                Button("Open Fullscreen", systemImage: ViewMode.fullscreen.icon) { browser.open(file: page, mode: .fullscreen) }
                if CodeFile.isText(page) {
                    Button("Edit Source", systemImage: "chevron.left.forwardslash.chevron.right") { editing = .file(page) }
                }
            }
        }
        Section {
            if item.url.pathExtension.lowercased() == "zip" {
                Button("Unpack", systemImage: "archivebox") { Task { await store.importItems([item.url], into: folder) } }
            }
            Button("Rename", systemImage: "pencil") { rename(item) }
            Button("Duplicate", systemImage: "plus.square.on.square") { store.duplicate(item.url) }
            Button("Move", systemImage: "folder") { moving = item }
            Button(item.isFolder ? "Share as ZIP" : "Share", systemImage: "square.and.arrow.up") { Task { await store.share(item) } }
            if item.isFolder, !isRoot {
                Button("Make Site Root", systemImage: "globe") {
                    SiteRegistry.shared.makeSiteRoot(item.url)
                    Toast.shared.show("“\(item.name)” is now its own site")
                }
            }
        }
        Button("Delete", systemImage: "trash", role: .destructive) { confirmDelete(item) }
    }

    // MARK: Actions

    private func pick(folders: Bool) {
        Dialogs.pickFiles(folders: folders) { urls in
            Task {
                await store.importItems(urls, into: folder)
                // Picked files are copies made for us, so they can go. Picked folders are the originals.
                if !folders { for url in urls { try? FileManager.default.removeItem(at: url) } }
            }
        }
    }

    private func open(_ item: LibraryItem) {
        if item.url.pathExtension.lowercased() == "zip" {
            Task { await store.importItems([item.url], into: folder) }
        } else if CodeFile.isText(item.url), !CodeFile.isPage(item.url) {
            editing = .file(item.url)
        } else {
            browser.open(file: item.url)
        }
    }

    private func rename(_ item: LibraryItem) {
        Task {
            if let name = await Dialogs.prompt(title: "Rename", message: nil, text: item.name, action: "Rename"), !name.isEmpty {
                store.rename(item.url, to: name)
            }
        }
    }

    private func confirmDelete(_ item: LibraryItem) {
        Task {
            if await Dialogs.confirm(title: "Delete “\(item.name)”?", message: item.isFolder ? "Everything in this folder is deleted too." : nil,
                                     action: "Delete", destructive: true) { store.delete(item.url) }
        }
    }

    private func newFile() async {
        guard let name = await Dialogs.prompt(title: "New HTML File", message: nil, text: "index.html", action: "Create") else { return }
        let fileName = name.contains(".") ? name : name + ".html"
        let template = """
        <!doctype html>
        <html lang="en">
        <head>
          <meta charset="utf-8">
          <meta name="viewport" content="width=device-width, initial-scale=1">
          <title>\((fileName as NSString).deletingPathExtension)</title>
        </head>
        <body>

        </body>
        </html>

        """
        if let url = store.create(name: fileName, text: CodeFile.isPage(URL(fileURLWithPath: fileName)) ? template : "", in: folder) {
            editing = .file(url)
        }
    }

    private func importFromWeb() async {
        guard let input = await Dialogs.prompt(title: "Download", message: "Address of an HTML file, ZIP or any other file",
                                               text: "https://", action: "Download"),
              let url = URL(string: input), ["http", "https"].contains(url.scheme) else { return }
        do {
            let (file, response) = try await URLSession.shared.download(from: url)
            if let status = (response as? HTTPURLResponse)?.statusCode, status >= 400 {
                throw Tab.ScriptError(errorDescription: "The server answered with status \(status).")
            }
            var name = response.suggestedFilename ?? "download"
            if response.mimeType == "text/html", !CodeFile.isPage(URL(fileURLWithPath: name)) { name += ".html" }
            let holder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: holder, withIntermediateDirectories: true)
            let named = holder.appendingPathComponent(name)
            try FileManager.default.moveItem(at: file, to: named)
            await store.importItems([named], into: folder)
            try? FileManager.default.removeItem(at: holder)
        } catch {
            await Dialogs.alert(title: "Download failed", message: error.localizedDescription)
        }
    }
}

private struct FolderPicker: View {
    var item: LibraryItem
    @State private var folders: [URL] = []
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(folders, id: \.self) { folder in
                Button {
                    LibraryStore.shared.move(item.url, into: folder)
                    dismiss()
                } label: {
                    let path = SiteRegistry.shared.relativePath(of: folder) ?? ""
                    Label(path.isEmpty ? "Library" : path, systemImage: "folder")
                }
                .tint(.primary)
            }
            .navigationTitle("Move “\(item.name)” to")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Cancel") { dismiss() } }
        }
        .task {
            let root = LibraryStore.shared.root, moving = item.url
            folders = await Task.detached {
                var result = [root]
                let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)
                while let url = walker?.nextObject() as? URL {
                    guard (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { continue }
                    // A folder cannot be moved into itself.
                    if SiteRegistry.canonicalPath(url) == SiteRegistry.canonicalPath(moving) || url.lastPathComponent == "Inbox" {
                        walker?.skipDescendants()
                    } else {
                        result.append(url)
                    }
                }
                return result
            }.value
        }
    }
}
