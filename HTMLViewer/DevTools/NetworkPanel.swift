import SwiftUI

struct NetworkPanel: View {
    @ObservedObject var log: NetworkLog
    @State private var query = ""
    @State private var onlyFailed = false
    @State private var selected: NetworkEntry?

    private var entries: [NetworkEntry] {
        log.entries.filter {
            (!onlyFailed || $0.failed)
                && (query.isEmpty || $0.url.localizedCaseInsensitiveContains(query) || $0.type.localizedCaseInsensitiveContains(query))
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("Filter by URL or type", text: $query).textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Toggle("Failed", isOn: $onlyFailed).toggleStyle(.button)
                Button { log.clear() } label: { Image(systemName: "trash").frame(width: 32, height: 32) }
                    .accessibilityLabel("Clear network log")
            }
            .font(.footnote)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            Divider()
            List {
                if entries.isEmpty {
                    Text("Reload the page to record its requests.").font(.footnote).foregroundStyle(.secondary)
                }
                ForEach(entries) { entry in
                    Button { selected = entry } label: { NetworkRow(entry: entry) }.tint(.primary)
                }
            }
            .listStyle(.plain)
            Divider()
            Text("\(entries.count) requests, \(Int64(entries.reduce(0) { $0 + $1.size }).formatted(.byteCount(style: .file)))")
                .font(.caption2).foregroundStyle(.secondary).padding(6)
        }
        .sheet(item: $selected) { NetworkDetail(entry: $0) }
    }
}

private struct NetworkRow: View {
    var entry: NetworkEntry

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name).font(.footnote).lineLimit(1)
                Text("\(entry.method)  \(entry.type)").font(.caption2).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(entry.error.isEmpty ? (entry.status == 0 ? "–" : "\(entry.status)") : "Failed")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(entry.failed ? .red : .primary)
                Text("\(Int64(entry.size).formatted(.byteCount(style: .file)))  \(Int(entry.duration)) ms")
                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
    }
}

private struct NetworkDetail: View {
    var entry: NetworkEntry
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Request") {
                    LabeledContent("Method", value: entry.method)
                    LabeledContent("Status", value: entry.status == 0 ? "Not reported" : "\(entry.status)")
                    LabeledContent("Time", value: "\(Int(entry.duration)) ms")
                    Text(entry.url).textSelection(.enabled)
                    if !entry.error.isEmpty { Text(entry.error).foregroundStyle(.red) }
                    Button("Copy as cURL") { UIPasteboard.general.string = entry.curl }
                }
                headers("Request Headers", entry.requestHeaders)
                body("Request Body", entry.requestBody)
                headers("Response Headers", entry.responseHeaders)
                body("Response Body", entry.responseBody)
            }
            .font(.footnote)
            .navigationTitle(entry.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
    }

    @ViewBuilder private func headers(_ title: String, _ values: [String: String]) -> some View {
        if !values.isEmpty {
            Section(title) {
                ForEach(values.sorted { $0.key < $1.key }, id: \.key) { name, value in
                    VStack(alignment: .leading) {
                        Text(name).foregroundStyle(.secondary)
                        Text(value).textSelection(.enabled)
                    }
                }
            }
        }
    }

    @ViewBuilder private func body(_ title: String, _ text: String) -> some View {
        if !text.isEmpty {
            Section(title) {
                // Laying out huge text blocks in a list is slow, so long bodies are cut and copied in full.
                Text(text.prefix(20_000)).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                Button("Copy") { UIPasteboard.general.string = text }
            }
        }
    }
}
