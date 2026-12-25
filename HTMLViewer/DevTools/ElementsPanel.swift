import SwiftUI

struct DOMNode: Decodable, Identifiable, Equatable {
    struct Attribute: Decodable, Equatable { var name: String; var value: String }

    var id: Int
    var type: Int
    var name: String
    var text: String
    var attributes: [Attribute]
    var childCount: Int

    var isElement: Bool { type == 1 }
}

@MainActor
final class ElementsModel: ObservableObject {
    struct Row: Identifiable { var node: DOMNode; var depth: Int; var id: Int { node.id } }

    @Published private(set) var rows: [Row] = []
    @Published var selected: DOMNode?
    @Published var error: String?
    @Published private(set) var isPicking = false

    private let tab: Tab
    private var root: DOMNode?
    private var children: [Int: [DOMNode]] = [:]
    private var expanded: Set<Int> = []

    init(tab: Tab) { self.tab = tab }

    func isExpanded(_ node: DOMNode) -> Bool { expanded.contains(node.id) }

    /// Reads the tree again, keeping whatever was open.
    func reload() async {
        await attempt {
            let root: DOMNode = try await self.tab.call("root()")
            self.root = root
            if self.expanded.isEmpty {
                self.expanded = [root.id]
                let top = try await self.load(root.id)
                if let body = top.first(where: { $0.name == "body" }) { self.expanded.insert(body.id) }
            }
            for id in self.expanded where try await self.load(id, optional: true).isEmpty { self.expanded.remove(id) }
        }
        rebuild()
    }

    @discardableResult
    private func load(_ id: Int, optional: Bool = false) async throws -> [DOMNode] {
        do {
            let nodes: [DOMNode] = try await tab.call("children(id)", ["id": id])
            children[id] = nodes
            return nodes
        } catch {
            children[id] = nil
            if optional { return [] }
            throw error
        }
    }

    func toggle(_ node: DOMNode) async {
        if expanded.remove(node.id) == nil {
            await attempt { try await self.load(node.id) }
            expanded.insert(node.id)
        }
        rebuild()
    }

    func select(_ node: DOMNode) async {
        selected = node
        try? await tab.perform("highlight(id)", ["id": node.id])
    }

    func pick() async {
        if isPicking {
            isPicking = false
            try? await tab.perform("cancelPick()")
            return
        }
        isPicking = true
        await attempt {
            let path: [Int] = try await self.tab.call("pick()")
            for id in path.dropLast() {
                self.expanded.insert(id)
                try await self.load(id)
            }
            self.rebuild()
            self.selected = self.rows.first { $0.id == path.last }?.node
        }
        isPicking = false
    }

    /// Runs an edit and refreshes the tree.
    func change(_ expression: String, _ arguments: [String: Any]) async {
        await attempt { try await self.tab.perform(expression, arguments) }
        await reload()
        if let id = selected?.id { selected = rows.first { $0.id == id }?.node }
    }

    func attempt(_ work: @escaping () async throws -> Void) async {
        do {
            error = nil
            try await work()
        } catch { self.error = error.localizedDescription }
    }

    private func rebuild() {
        var result: [Row] = []
        func add(_ node: DOMNode, _ depth: Int) {
            result.append(Row(node: node, depth: depth))
            guard expanded.contains(node.id) else { return }
            for child in children[node.id] ?? [] { add(child, depth + 1) }
        }
        if let root { add(root, 0) }
        rows = result
    }
}

struct ElementsPanel: View {
    @ObservedObject var tab: Tab
    var onPicking: (Bool) -> Void
    @StateObject private var model: ElementsModel
    @State private var showsDetails = false

    init(tab: Tab, onPicking: @escaping (Bool) -> Void) {
        self.tab = tab
        self.onPicking = onPicking
        _model = StateObject(wrappedValue: ElementsModel(tab: tab))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { Task { await model.pick() } } label: {
                    Label(model.isPicking ? "Tap an element" : "Inspect", systemImage: "scope")
                }
                .buttonStyle(.bordered)
                .tint(model.isPicking ? .orange : .accentColor)
                Spacer()
                Button("Edit") { showsDetails = true }.disabled(model.selected == nil)
                Button { Task { await model.reload() } } label: { Image(systemName: "arrow.clockwise").frame(width: 32, height: 32) }
                    .accessibilityLabel("Refresh elements")
            }
            .font(.footnote)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            Divider()
            if let error = model.error { ErrorText(message: error) }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) { ForEach(model.rows, content: row) }
                        .padding(.vertical, 4)
                }
                .onChange(of: model.selected?.id) { id in if let id { withAnimation { proxy.scrollTo(id) } } }
            }
        }
        .task(id: tab.isLoading) { await model.reload() }
        .onChange(of: model.isPicking) { onPicking($0) }
        .onDisappear { Task { try? await tab.perform("cancelPick()") } }
        .sheet(isPresented: $showsDetails) {
            if let node = model.selected { ElementDetail(tab: tab, model: model, node: node) }
        }
    }

    private func row(_ row: ElementsModel.Row) -> some View {
        let isSelected = row.id == model.selected?.id
        return HStack(alignment: .top, spacing: 0) {
            Button { Task { await model.toggle(row.node) } } label: {
                Image(systemName: model.isExpanded(row.node) ? "chevron.down" : "chevron.right")
                    .font(.caption2).frame(width: 28, height: 26)
            }
            .opacity(row.node.childCount > 0 ? 1 : 0)
            .accessibilityHidden(row.node.childCount == 0)
            .accessibilityLabel(model.isExpanded(row.node) ? "Collapse" : "Expand")
            Button {
                if isSelected { showsDetails = true } else { Task { await model.select(row.node) } }
            } label: {
                Self.label(for: row.node)
                    .font(.system(.caption, design: .monospaced))
                    .multilineTextAlignment(.leading)
                    .lineLimit(4)
                    .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
            }
            .tint(.primary)
        }
        .padding(.leading, CGFloat(min(row.depth, 14)) * 12)
        .background(isSelected ? Color.accentColor.opacity(0.18) : .clear)
    }

    private static func label(for node: DOMNode) -> Text {
        switch node.type {
        case 3: return Text(node.text)
        case 8: return Text("<!-- \(node.text) -->").foregroundColor(.secondary)
        case 1:
            let attributes = node.attributes.reduce(Text("")) { text, attribute in
                text + Text(" \(attribute.name)").foregroundColor(.orange)
                    + Text(attribute.value.isEmpty ? "" : "=\"\(attribute.value.prefix(120))\"").foregroundColor(.green)
            }
            return Text("<\(node.name)").foregroundColor(.accentColor) + attributes + Text(">").foregroundColor(.accentColor)
        default: return Text(node.name).foregroundColor(.secondary)
        }
    }
}

private struct ElementDetail: View {
    struct Style: Decodable { var name: String; var value: String }
    struct Rule: Decodable { var selector: String; var css: String }
    struct Details: Decodable { var box: String; var computed: [Style]; var rules: [Rule] }

    var tab: Tab
    @ObservedObject var model: ElementsModel
    var node: DOMNode
    @State private var html = ""
    @State private var details: Details?
    @State private var newName = ""
    @State private var newValue = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section(node.isElement ? "HTML" : "Text") {
                    TextEditor(text: $html)
                        .font(.system(.caption, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .frame(minHeight: 160)
                    Button("Apply") {
                        Task {
                            await model.change("setHTML(id, html)", ["id": node.id, "html": html])
                            dismiss()
                        }
                    }
                }
                if node.isElement {
                    Section("Attributes") {
                        ForEach(node.attributes, id: \.name) { attribute in
                            Button { edit(attribute) } label: { LabeledContent(attribute.name, value: attribute.value) }
                                .tint(.primary)
                                .swipeActions {
                                    Button("Delete", role: .destructive) { setAttribute(attribute.name, nil) }
                                }
                        }
                        HStack {
                            TextField("Name", text: $newName)
                            TextField("Value", text: $newValue)
                            Button("Add") {
                                setAttribute(newName, newValue)
                                newName = ""
                                newValue = ""
                            }
                            .disabled(newName.isEmpty)
                        }
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    }
                }
                if let details {
                    Section("Box") { Text(details.box) }
                    Section("Matched CSS Rules") {
                        ForEach(Array(details.rules.enumerated()), id: \.offset) { _, rule in
                            Text("\(rule.selector) {\n  \(rule.css.replacingOccurrences(of: "; ", with: ";\n  "))\n}")
                                .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        }
                    }
                    Section("Computed Style") {
                        ForEach(details.computed, id: \.name) { LabeledContent($0.name, value: $0.value) }
                    }
                }
                Section {
                    Button("Scroll into View") {
                        Task { try? await tab.perform("scrollTo(id)", ["id": node.id]) }
                        dismiss()
                    }
                    .disabled(!node.isElement)
                    Button("Copy HTML") { UIPasteboard.general.string = html }
                    Button("Delete Element", role: .destructive) {
                        Task {
                            await model.change("remove(id)", ["id": node.id])
                            dismiss()
                        }
                    }
                }
            }
            .font(.footnote)
            .navigationTitle(node.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
        .task {
            html = (try? await tab.call("html(id)", ["id": node.id])) ?? ""
            if node.isElement { details = try? await tab.call("details(id)", ["id": node.id]) }
        }
    }

    private func edit(_ attribute: DOMNode.Attribute) {
        Task {
            if let value = await Dialogs.prompt(title: attribute.name, message: nil, text: attribute.value) {
                setAttribute(attribute.name, value)
            }
        }
    }

    private func setAttribute(_ name: String, _ value: String?) {
        Task {
            await model.change("setAttribute(id, name, value)", ["id": node.id, "name": name, "value": value ?? NSNull()])
            dismiss()
        }
    }
}
