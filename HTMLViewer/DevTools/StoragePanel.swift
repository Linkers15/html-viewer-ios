import SwiftUI
import WebKit

struct StorageItem: Codable, Identifiable, Equatable {
    var key: String
    var value: String
    var id: String { key }
}

struct StoragePanel: View {
    enum Kind: String, CaseIterable, Identifiable {
        case local = "Local", session = "Session", cookies = "Cookies", indexedDB = "IndexedDB"
        var id: String { rawValue }
    }

    @ObservedObject var tab: Tab
    @State private var kind = Kind.local

    var body: some View {
        VStack(spacing: 0) {
            Picker("Storage", selection: $kind) { ForEach(Kind.allCases) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented)
                .padding(8)
            Divider()
            if kind == .indexedDB { IndexedDBList(tab: tab) } else { KeyValueList(tab: tab, kind: kind).id(kind) }
        }
    }
}

private struct KeyValueList: View {
    @ObservedObject var tab: Tab
    var kind: StoragePanel.Kind
    @State private var items: [StorageItem] = []
    @State private var error: String?
    @State private var editing: StorageItem?
    @State private var query = ""

    private var shown: [StorageItem] {
        query.isEmpty ? items : items.filter {
            $0.key.localizedCaseInsensitiveContains(query) || $0.value.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("Filter", text: $query).textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Button { editing = StorageItem(key: "", value: "") } label: { Image(systemName: "plus").frame(width: 32, height: 32) }
                    .accessibilityLabel("Add item")
                Button(action: export) { Image(systemName: "square.and.arrow.up").frame(width: 32, height: 32) }
                    .accessibilityLabel("Export as JSON")
                Button { change(clear) } label: { Image(systemName: "trash").frame(width: 32, height: 32) }
                    .accessibilityLabel("Clear all")
            }
            .font(.footnote)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            Divider()
            List {
                if let error { ErrorText(message: error) }
                if items.isEmpty, error == nil { Text("Nothing stored.").font(.footnote).foregroundStyle(.secondary) }
                ForEach(shown) { item in
                    Button { editing = item } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.key).font(.footnote.weight(.medium)).lineLimit(1)
                            Text(item.value.prefix(300)).font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                    .tint(.primary)
                    .swipeActions { Button("Delete", role: .destructive) { change { try await remove(item.key) } } }
                }
            }
            .listStyle(.plain)
            .refreshable { await load() }
        }
        .task(id: tab.isLoading) { await load() }
        .sheet(item: $editing) { item in
            StorageEditor(item: item, keyIsEditable: true) { updated in
                change {
                    try await set(updated)
                    if !item.key.isEmpty, item.key != updated.key { try await remove(item.key) }
                }
            }
        }
    }

    private func load() async {
        do {
            switch kind {
            case .cookies:
                items = tab.isLocal ? try await tab.call("cookies()")
                    : await webCookies().map { StorageItem(key: $0.name, value: $0.value) }
            default: items = try await tab.call("storage(kind)", ["kind": kind.rawValue.lowercased()])
            }
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func change(_ work: @escaping () async throws -> Void) {
        Task {
            do {
                try await work()
                await load()
            } catch { self.error = error.localizedDescription }
        }
    }

    private func export() {
        let values = Dictionary(items.map { ($0.key, $0.value) }) { first, _ in first }
        guard let data = try? JSONSerialization.data(withJSONObject: values, options: [.prettyPrinted, .sortedKeys]) else { return }
        Dialogs.share(text: String(decoding: data, as: UTF8.self), fileName: "\(kind.rawValue.lowercased())-storage.json")
    }

    // MARK: Backends

    private var cookieStore: WKHTTPCookieStore? { tab.webView?.configuration.websiteDataStore.httpCookieStore }

    private func webCookies() async -> [HTTPCookie] {
        guard let host = tab.url?.host, let all = await cookieStore?.allCookies() else { return [] }
        return all.filter { cookie in
            cookie.domain.hasPrefix(".") ? host == cookie.domain.dropFirst() || host.hasSuffix(cookie.domain) : host == cookie.domain
        }
        .sorted { $0.name < $1.name }
    }

    private func set(_ item: StorageItem) async throws {
        guard kind == .cookies else {
            return try await tab.perform("storageSet(kind, key, value)",
                                         ["kind": kind.rawValue.lowercased(), "key": item.key, "value": item.value])
        }
        if tab.isLocal { return try await tab.perform("cookieSet(key, value)", ["key": item.key, "value": item.value]) }
        var properties = await webCookies().first { $0.name == item.key }?.properties
            ?? [.domain: tab.url?.host ?? "", .path: "/", .name: item.key]
        properties[.value] = item.value
        guard let cookie = HTTPCookie(properties: properties) else {
            throw Tab.ScriptError(errorDescription: "This is not a valid cookie.")
        }
        await cookieStore?.setCookie(cookie)
    }

    private func remove(_ key: String) async throws {
        guard kind == .cookies else {
            return try await tab.perform("storageRemove(kind, key)", ["kind": kind.rawValue.lowercased(), "key": key])
        }
        if tab.isLocal { return try await tab.perform("cookieRemove(key)", ["key": key]) }
        for cookie in await webCookies() where cookie.name == key { await cookieStore?.deleteCookie(cookie) }
    }

    private func clear() async throws {
        guard await Dialogs.confirm(title: "Clear \(kind.rawValue) storage?", message: "Only this site is affected.",
                                    action: "Clear", destructive: true) else { return }
        guard kind == .cookies else {
            return try await tab.perform("storageClear(kind)", ["kind": kind.rawValue.lowercased()])
        }
        if tab.isLocal { return try await tab.perform("cookieClear()") }
        for cookie in await webCookies() { await cookieStore?.deleteCookie(cookie) }
    }
}

private struct StorageEditor: View {
    @State var item: StorageItem
    var keyIsEditable: Bool
    var onSave: (StorageItem) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Key") { TextField("Key", text: $item.key).disabled(!keyIsEditable) }
                Section("Value") {
                    TextEditor(text: $item.value).frame(minHeight: 200)
                    Button("Format as JSON", action: format)
                }
            }
            .font(.system(.footnote, design: .monospaced))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .navigationTitle("Edit Item")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(item)
                        dismiss()
                    }
                    .disabled(item.key.isEmpty)
                }
            }
        }
    }

    private func format() {
        guard let object = try? JSONSerialization.jsonObject(with: Data(item.value.utf8), options: .fragmentsAllowed),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .fragmentsAllowed, .withoutEscapingSlashes])
        else { return }
        item.value = String(decoding: data, as: UTF8.self)
    }
}

private struct IndexedDBList: View {
    struct Database: Decodable, Identifiable { var name: String; var version: Int; var stores: [String]; var id: String { name } }

    @ObservedObject var tab: Tab
    @State private var databases: [Database] = []
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if let error { ErrorText(message: error) }
                if databases.isEmpty, error == nil { Text("No databases.").foregroundStyle(.secondary) }
                ForEach(databases) { database in
                    Section("\(database.name) (version \(database.version))") {
                        ForEach(database.stores, id: \.self) { store in
                            NavigationLink(store) { RecordList(tab: tab, database: database.name, store: store) }
                        }
                        Button("Delete Database", role: .destructive) { delete(database) }
                    }
                }
            }
            .font(.footnote)
            .listStyle(.plain)
            .refreshable { await load() }
            .toolbar(.hidden, for: .navigationBar)
        }
        .task(id: tab.isLoading) { await load() }
    }

    private func load() async {
        do {
            databases = try await tab.call("databases()")
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func delete(_ database: Database) {
        Task {
            guard await Dialogs.confirm(title: "Delete “\(database.name)”?", message: nil, action: "Delete", destructive: true) else { return }
            do {
                try await tab.perform("databaseDelete(name)", ["name": database.name])
                await load()
            } catch { self.error = error.localizedDescription }
        }
    }
}

private struct RecordList: View {
    var tab: Tab
    var database: String
    var store: String
    @State private var records: [StorageItem] = []
    @State private var error: String?
    @State private var editing: StorageItem?

    private var target: [String: Any] { ["name": database, "store": store] }

    var body: some View {
        List {
            if let error { ErrorText(message: error) }
            if records.isEmpty, error == nil { Text("No records.").foregroundStyle(.secondary) }
            ForEach(Array(records.enumerated()), id: \.offset) { index, record in
                Button { editing = record } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(record.key).fontWeight(.medium)
                        Text(record.value.prefix(400)).foregroundStyle(.secondary).lineLimit(4)
                    }
                    .font(.system(.caption, design: .monospaced))
                }
                .tint(.primary)
                .swipeActions {
                    Button("Delete", role: .destructive) {
                        change("recordDelete(name, store, index)", ["index": index])
                    }
                }
            }
            if records.count == 500 { Text("Showing the first 500 records.").foregroundStyle(.secondary) }
        }
        .font(.footnote)
        .listStyle(.plain)
        .navigationTitle(store)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Clear") { change("storeClear(name, store)") } }
        .refreshable { await load() }
        .task { await load() }
        .sheet(item: $editing) { record in
            StorageEditor(item: record, keyIsEditable: false) {
                change("recordPut(name, store, key, value)", ["key": $0.key, "value": $0.value])
            }
        }
    }

    private func load() async {
        do {
            records = try await tab.call("records(name, store)", target)
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func change(_ expression: String, _ extra: [String: Any] = [:]) {
        Task {
            do {
                try await tab.perform(expression, target.merging(extra) { $1 })
                await load()
            } catch { self.error = error.localizedDescription }
        }
    }
}
