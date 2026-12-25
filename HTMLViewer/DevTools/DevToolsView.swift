import SwiftUI

struct DevToolsView: View {
    enum Panel: String, CaseIterable, Identifiable {
        case console = "Console", elements = "Elements", network = "Network"
        case storage = "Storage", sources = "Sources", info = "Info"
        var id: String { rawValue }
    }

    @ObservedObject var tab: Tab
    @AppStorage("devToolsPanel") private var panel = Panel.console
    @State private var detent = PresentationDetent.medium
    @Environment(\.dismiss) private var dismiss

    private static let small = PresentationDetent.height(130)

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(Panel.allCases) { item in
                            Button(item.rawValue) { panel = item }
                                .font(.subheadline.weight(item == panel ? .semibold : .regular))
                                .foregroundStyle(item == panel ? Color.accentColor : .secondary)
                                .padding(.horizontal, 10)
                                .frame(height: 40)
                                .overlay(alignment: .bottom) {
                                    if item == panel { Rectangle().fill(Color.accentColor).frame(height: 2) }
                                }
                                .accessibilityAddTraits(item == panel ? .isSelected : [])
                        }
                    }
                    .padding(.leading, 8)
                }
                Button { dismiss() } label: { Image(systemName: "xmark").frame(width: 44, height: 40) }
                    .accessibilityLabel("Close DevTools")
            }
            .padding(.top, 14)
            Divider()
            Group {
                switch panel {
                case .console: ConsolePanel(tab: tab, log: tab.console)
                case .elements:
                    ElementsPanel(tab: tab) { picking in detent = picking ? Self.small : .medium }
                case .network: NetworkPanel(log: tab.network)
                case .storage: StoragePanel(tab: tab)
                case .sources: SourcesPanel(tab: tab)
                case .info: InfoPanel(tab: tab)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .presentationDetents([Self.small, .medium, .large], selection: $detent)
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        .presentationContentInteraction(.scrolls)
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled()
    }
}

extension View {
    /// Runs when the panel opens and after every load. Asking a page that is still being replaced only gives errors.
    func onPageLoad(_ tab: Tab, _ work: @escaping () async -> Void) -> some View {
        task(id: tab.isLoading) {
            if tab.isLoading { try? await Task.sleep(nanoseconds: 1_500_000_000) }
            if !Task.isCancelled { await work() }
        }
    }
}

struct ErrorText: View {
    var message: String
    var body: some View {
        Text(message).font(.footnote).foregroundStyle(.red).textSelection(.enabled).padding(12)
    }
}

struct InfoPanel: View {
    struct Group: Decodable { var title: String; var rows: [Row] }
    struct Row: Decodable { var name: String; var value: String }

    @ObservedObject var tab: Tab
    @State private var groups: [Group] = []
    @State private var error: String?

    var body: some View {
        List {
            if let error { ErrorText(message: error) }
            ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                if !group.rows.isEmpty {
                    Section(group.title) {
                        ForEach(Array(group.rows.enumerated()), id: \.offset) { _, row in
                            LabeledContent(row.name) { Text(row.value).textSelection(.enabled) }.font(.footnote)
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .refreshable { await load() }
        .onPageLoad(tab) { await load() }
    }

    private func load() async {
        do {
            groups = try await tab.call("info()")
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}

struct SourcesPanel: View {
    struct Source: Decodable, Identifiable { var url: String; var type: String; var id: String { url } }

    @ObservedObject var tab: Tab
    @State private var sources: [Source] = []
    @State private var error: String?
    @State private var document: EditorDocument?

    var body: some View {
        List {
            if let error { ErrorText(message: error) }
            Button { document = .page(tab) } label: {
                Label("Live page HTML", systemImage: "chevron.left.forwardslash.chevron.right")
            }
            ForEach(sources) { source in
                Button { open(source) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(URL(string: source.url).map { $0.lastPathComponent.isEmpty ? $0.host ?? source.url : $0.lastPathComponent } ?? source.url)
                        Text("\(source.type)  \(URL(string: source.url).map(SiteRegistry.shared.displayPath) ?? source.url)")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .tint(.primary)
            }
        }
        .listStyle(.plain)
        .refreshable { await load() }
        .onPageLoad(tab) { await load() }
        .sheet(item: $document) { EditorView(document: $0) }
    }

    private func load() async {
        do {
            sources = try await tab.call("sources()")
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func open(_ source: Source) {
        guard let url = URL(string: source.url) else { return }
        if url.scheme == SiteRegistry.scheme {
            guard let file = SiteResponder(registry: .shared).documentFile(for: url) else { return }
            if CodeFile.isText(file) { document = .file(file) } else { Dialogs.share([file]) }
        } else {
            document = .remote(url)
        }
    }
}
