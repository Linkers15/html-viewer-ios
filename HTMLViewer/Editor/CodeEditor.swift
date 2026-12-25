import SwiftUI
import UIKit

@MainActor
final class CodeEditorController: ObservableObject {
    @Published var isDirty = false
    fileprivate weak var view: CodeTextView?
    private var initialText = ""

    var text: String {
        get { view?.text ?? initialText }
        set { initialText = newValue }
    }

    func find() { view?.findInteraction?.presentFindNavigator(showingReplace: view?.isEditable == true) }
    func goTo(line: Int) { view?.goTo(line: line) }
}

struct CodeEditor: UIViewRepresentable {
    @ObservedObject var controller: CodeEditorController
    var language: CodeLanguage
    var fontSize: Double
    var tabWidth: Int
    var isEditable: Bool

    func makeUIView(context: Context) -> CodeTextView {
        let view = CodeTextView(language: language)
        view.setFontSize(fontSize)
        view.text = controller.text
        view.onEdit = { [weak controller] in if controller?.isDirty == false { controller?.isDirty = true } }
        controller.view = view
        view.textReplaced()
        return view
    }

    func updateUIView(_ view: CodeTextView, context: Context) {
        view.setFontSize(fontSize)
        view.tabWidth = tabWidth
        view.isEditable = isEditable
    }
}

/// Plain UITextView with line numbers and highlighting of the visible part only, so big files stay responsive.
final class CodeTextView: UITextView, UITextViewDelegate {
    var tabWidth = 2
    var onEdit: () -> Void = {}

    private let language: CodeLanguage
    private let gutter = GutterView()
    private var fontSize = 0.0
    private var tokens: [SyntaxHighlighter.Token] = []
    private var highlighted = NSRange(location: 0, length: 0)
    private var highlightPending = false
    private var highlightTask: Task<Void, Never>?
    fileprivate var lineStarts: [Int] = [0]

    private static let highlightLimit = 1_500_000

    init(language: CodeLanguage) {
        self.language = language
        // TextKit 1: the gutter needs direct access to line fragments.
        let storage = NSTextStorage()
        let manager = NSLayoutManager()
        manager.allowsNonContiguousLayout = true
        let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        super.init(frame: .zero, textContainer: container)

        delegate = self
        backgroundColor = .systemBackground
        textColor = .label
        alwaysBounceVertical = true
        autocorrectionType = .no
        autocapitalizationType = .none
        spellCheckingType = .no
        smartQuotesType = .no
        smartDashesType = .no
        smartInsertDeleteType = .no
        keyboardDismissMode = .interactive
        isFindInteractionEnabled = true
        accessibilityIdentifier = "code"
        gutter.textView = self
        addSubview(gutter)
        inputAccessoryView = makeAccessory()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func setFontSize(_ size: Double) {
        guard size != fontSize else { return }
        fontSize = size
        font = .monospacedSystemFont(ofSize: size, weight: .regular)
        layoutGutter()
    }

    // MARK: Text changes

    func textReplaced() {
        indexLines()
        scheduleHighlight(delay: 0)
    }

    func textViewDidChange(_ textView: UITextView) {
        onEdit()
        indexLines()
        scheduleHighlight(delay: 0.15)
    }

    private func indexLines() {
        var starts = [0]
        let string = text ?? ""
        var offset = 0
        for unit in string.utf16 {
            offset += 1
            if unit == 10 { starts.append(offset) }
        }
        lineStarts = starts
        layoutGutter()
    }

    fileprivate func line(at offset: Int) -> Int {
        var low = 0
        var high = lineStarts.count
        while high - low > 1 {
            let middle = (low + high) / 2
            if lineStarts[middle] <= offset { low = middle } else { high = middle }
        }
        return low
    }

    func goTo(line: Int) {
        let start = min(lineStarts[max(0, min(line - 1, lineStarts.count - 1))], textStorage.length)
        selectedRange = NSRange(location: start, length: 0)
        becomeFirstResponder()
        scrollRangeToVisible(NSRange(location: start, length: 0))
    }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText replacement: String) -> Bool {
        guard replacement == "\n", NSMaxRange(range) <= textStorage.length else { return true }
        // Carry the indentation over to the new line.
        let lineStart = lineStarts[line(at: range.location)]
        let before = (text as NSString).substring(with: NSRange(location: lineStart, length: range.location - lineStart))
        var indent = String(before.prefix { $0 == " " || $0 == "\t" })
        if let last = before.last(where: { $0 != " " }), "{[(".contains(last) { indent += String(repeating: " ", count: tabWidth) }
        guard !indent.isEmpty else { return true }
        insertText("\n" + indent)
        return false
    }

    // MARK: Highlighting

    private func scheduleHighlight(delay: Double) {
        highlightTask?.cancel()
        guard language != .plain, textStorage.length < Self.highlightLimit else { return }
        let source = text ?? ""
        let language = language
        highlightTask = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            guard !Task.isCancelled else { return }
            let tokens = await Task.detached(priority: .userInitiated) {
                SyntaxHighlighter.tokens(in: source, language: language)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.tokens = tokens
            self.highlighted = NSRange(location: 0, length: 0)
            self.highlightVisible()
        }
    }

    private func visibleRange() -> NSRange {
        let rect = CGRect(x: 0, y: contentOffset.y - textContainerInset.top, width: bounds.width, height: bounds.height)
        let glyphs = layoutManager.glyphRange(forBoundingRectWithoutAdditionalLayout: rect, in: textContainer)
        return layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
    }

    private func highlightVisible() {
        guard !tokens.isEmpty, markedTextRange == nil, textStorage.editedMask.isEmpty else { return }
        let visible = visibleRange()
        if visible.location >= highlighted.location, NSMaxRange(visible) <= NSMaxRange(highlighted), highlighted.length > 0 { return }
        let margin = 3000
        let start = max(0, visible.location - margin)
        let range = NSRange(location: start, length: min(textStorage.length, NSMaxRange(visible) + margin) - start)
        guard range.length > 0 else { return }

        // First token that ends inside the range.
        var low = 0
        var high = tokens.count
        while low < high {
            let middle = (low + high) / 2
            if NSMaxRange(tokens[middle].range) <= range.location { low = middle + 1 } else { high = middle }
        }
        textStorage.beginEditing()
        textStorage.addAttribute(.foregroundColor, value: UIColor.label, range: range)
        while low < tokens.count, tokens[low].range.location < NSMaxRange(range) {
            let part = NSIntersectionRange(tokens[low].range, range)
            textStorage.addAttribute(.foregroundColor, value: Self.color(for: tokens[low].kind), range: part)
            low += 1
        }
        textStorage.endEditing()
        highlighted = range
    }

    private static func color(for kind: SyntaxHighlighter.Kind) -> UIColor {
        switch kind {
        case .keyword: return .systemPink
        case .string: return .systemGreen
        case .comment: return .secondaryLabel
        case .number: return .systemPurple
        case .tag: return .systemBlue
        case .attribute, .property: return .systemOrange
        }
    }

    // MARK: Gutter

    private func layoutGutter() {
        let digits = max(2, String(lineStarts.count).count)
        let width = ceil(CGFloat(digits) * fontSize * 0.62) + 14
        if textContainerInset.left != width { textContainerInset = UIEdgeInsets(top: 8, left: width, bottom: 40, right: 6) }
        gutter.numberFont = .monospacedDigitSystemFont(ofSize: max(8, fontSize - 2), weight: .regular)
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        gutter.frame = CGRect(x: contentOffset.x, y: contentOffset.y, width: textContainerInset.left - 4, height: bounds.height)
        bringSubviewToFront(gutter)
        gutter.setNeedsDisplay()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        // Text edits scroll too, and changing attributes in the middle of an edit raises an exception.
        guard !highlightPending else { return }
        highlightPending = true
        DispatchQueue.main.async { [weak self] in
            self?.highlightPending = false
            self?.highlightVisible()
        }
    }

    // MARK: Keyboard accessory

    private func makeAccessory() -> UIView {
        let bar = UIInputView(frame: CGRect(x: 0, y: 0, width: 320, height: 44), inputViewStyle: .keyboard)
        let stack = UIStackView()
        stack.spacing = 2
        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false

        func add(_ title: String?, _ icon: String?, _ label: String, _ action: @escaping (CodeTextView) -> Void) {
            let button = UIButton(type: .system, primaryAction: UIAction { [weak self] _ in if let self { action(self) } })
            if let title {
                button.setTitle(title, for: .normal)
                button.titleLabel?.font = .monospacedSystemFont(ofSize: 18, weight: .regular)
            }
            if let icon { button.setImage(UIImage(systemName: icon), for: .normal) }
            button.accessibilityLabel = label
            button.widthAnchor.constraint(equalToConstant: 38).isActive = true
            stack.addArrangedSubview(button)
        }
        add(nil, "arrow.uturn.backward", "Undo") { $0.undoManager?.undo() }
        add(nil, "arrow.uturn.forward", "Redo") { $0.undoManager?.redo() }
        add(nil, "increase.indent", "Indent") { $0.insertText(String(repeating: " ", count: $0.tabWidth)) }
        for symbol in ["<", ">", "/", "=", "\"", "'", "{", "}", "(", ")", "[", "]", ";", ":", "#", ".", "!", "&", "$", "`"] {
            add(symbol, nil, symbol) { $0.insertText(symbol) }
        }
        let done = UIButton(type: .system, primaryAction: UIAction { [weak self] _ in self?.resignFirstResponder() })
        done.setImage(UIImage(systemName: "keyboard.chevron.compact.down"), for: .normal)
        done.accessibilityLabel = "Hide keyboard"

        for view in [scroll, done] {
            view.translatesAutoresizingMaskIntoConstraints = false
            bar.addSubview(view)
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: bar.safeAreaLayoutGuide.leadingAnchor, constant: 4),
            scroll.topAnchor.constraint(equalTo: bar.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
            scroll.trailingAnchor.constraint(equalTo: done.leadingAnchor),
            done.trailingAnchor.constraint(equalTo: bar.safeAreaLayoutGuide.trailingAnchor, constant: -4),
            done.topAnchor.constraint(equalTo: bar.topAnchor),
            done.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
            done.widthAnchor.constraint(equalToConstant: 44),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            stack.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
        ])
        return bar
    }
}

private final class GutterView: UIView {
    weak var textView: CodeTextView?
    var numberFont = UIFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)

    init() {
        super.init(frame: .zero)
        backgroundColor = .systemBackground
        isUserInteractionEnabled = false
        contentMode = .redraw
        isAccessibilityElement = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ rect: CGRect) {
        guard let view = textView else { return }
        let manager = view.layoutManager
        let inset = view.textContainerInset.top
        let visible = CGRect(x: 0, y: view.contentOffset.y - inset, width: view.bounds.width, height: bounds.height)
        let glyphs = manager.glyphRange(forBoundingRectWithoutAdditionalLayout: visible, in: view.textContainer)
        let attributes: [NSAttributedString.Key: Any] = [.font: numberFont, .foregroundColor: UIColor.tertiaryLabel]

        func drawNumber(_ number: Int, y: CGFloat, height: CGFloat) {
            let text = "\(number)" as NSString
            let size = text.size(withAttributes: attributes)
            text.draw(at: CGPoint(x: bounds.width - size.width - 4, y: y + inset - view.contentOffset.y + (height - size.height) / 2),
                      withAttributes: attributes)
        }

        manager.enumerateLineFragments(forGlyphRange: glyphs) { fragment, _, _, range, _ in
            let start = manager.characterIndexForGlyph(at: range.location)
            let line = view.line(at: start)
            // Wrapped continuation lines get no number.
            if view.lineStarts[line] == start { drawNumber(line + 1, y: fragment.minY, height: fragment.height) }
        }
        let extra = manager.extraLineFragmentRect
        if extra.height > 0 { drawNumber(view.lineStarts.count, y: extra.minY, height: extra.height) }
    }
}
