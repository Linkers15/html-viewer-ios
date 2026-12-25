import SwiftUI

struct ConsolePanel: View {
    @ObservedObject var tab: Tab
    @ObservedObject var log: ConsoleLog
    @State private var filter = Filter.all
    @State private var query = ""
    @State private var code = ""
    @State private var past: [String] = []
    @State private var pastIndex: Int?

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", errors = "Errors", warnings = "Warnings", logs = "Logs"
        var id: String { rawValue }

        func includes(_ level: ConsoleEntry.Level) -> Bool {
            switch self {
            case .all: return true
            case .errors: return level == .error
            case .warnings: return level == .warn
            case .logs: return ![.error, .warn].contains(level)
            }
        }
    }

    private var entries: [ConsoleEntry] {
        log.entries.filter {
            filter.includes($0.level) && (query.isEmpty || $0.text.localizedCaseInsensitiveContains(query))
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("Level", selection: $filter) { ForEach(Filter.allCases) { Text($0.rawValue).tag($0) } }.fixedSize()
                TextField("Filter", text: $query).textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Button { Dialogs.share(text: entries.map(\.text).joined(separator: "\n"), fileName: "console.txt") } label: {
                    Image(systemName: "square.and.arrow.up").frame(width: 32, height: 32)
                }
                .accessibilityLabel("Export console")
                Button { log.clear() } label: { Image(systemName: "trash").frame(width: 32, height: 32) }
                    .accessibilityLabel("Clear console")
            }
            .font(.footnote)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(entries) { ConsoleRow(entry: $0) }
                        Color.clear.frame(height: 1).id("end")
                    }
                }
                .onChange(of: log.entries.last?.id) { _ in proxy.scrollTo("end") }
                .onAppear { proxy.scrollTo("end") }
            }
            Divider()
            HStack(alignment: .bottom) {
                Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(Color.accentColor).padding(.bottom, 8)
                TextField("Run JavaScript", text: $code, axis: .vertical)
                    .font(.system(.footnote, design: .monospaced))
                    .lineLimit(1...6)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.asciiCapable)
                    .padding(.vertical, 8)
                    .accessibilityIdentifier("console-input")
                if !past.isEmpty {
                    Button(action: recall) { Image(systemName: "arrow.up").frame(width: 32, height: 32) }
                        .accessibilityLabel("Previous command")
                }
                Button("Run", action: run).font(.footnote.bold()).frame(height: 32).disabled(code.isEmpty)
            }
            .padding(.horizontal, 10)
        }
    }

    private func run() {
        // The keyboard can turn quotes into typographic ones, which JavaScript rejects.
        let source = code.replacingOccurrences(of: "[“”]", with: "\"", options: .regularExpression)
            .replacingOccurrences(of: "[‘’]", with: "'", options: .regularExpression)
        past.append(source)
        pastIndex = nil
        code = ""
        Task { await tab.run(source) }
    }

    private func recall() {
        let index = max(0, (pastIndex ?? past.count) - 1)
        pastIndex = index
        code = past[index]
    }
}

private struct ConsoleRow: View {
    var entry: ConsoleEntry

    private var color: Color {
        switch entry.level {
        case .error: return .red
        case .warn: return .orange
        case .input, .debug: return .secondary
        default: return .primary
        }
    }

    private var icon: String? {
        switch entry.level {
        case .error: return "xmark.octagon.fill"
        case .warn: return "exclamationmark.triangle.fill"
        case .input: return "chevron.right"
        case .result: return "arrow.turn.down.left"
        default: return nil
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Group { if let icon { Image(systemName: icon) } }.font(.caption2).frame(width: 14)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.text).textSelection(.enabled)
                    if !entry.source.isEmpty { Text(entry.source).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.system(.caption, design: .monospaced))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            Divider()
        }
        .contextMenu { Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = entry.text } }
    }
}
