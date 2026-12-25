import Foundation

enum CodeLanguage {
    case html, css, javascript, json, plain

    init(fileExtension: String) {
        switch fileExtension.lowercased() {
        case "html", "htm", "xhtml", "xml", "svg", "vue", "svelte", "php": self = .html
        case "css", "scss", "less": self = .css
        case "js", "mjs", "cjs", "jsx", "ts", "tsx": self = .javascript
        case "json", "map", "webmanifest": self = .json
        default: self = .plain
        }
    }
}

/// Single-pass tokenizer over UTF-16, so token ranges can be used as NSRange directly.
struct SyntaxHighlighter {
    enum Kind { case keyword, string, comment, number, tag, attribute, property }

    struct Token: Equatable {
        var kind: Kind
        var range: NSRange
    }

    static func tokens(in text: String, language: CodeLanguage) -> [Token] {
        var scanner = SyntaxHighlighter(text: Array(text.utf16))
        let end = scanner.text.count
        switch language {
        case .html: scanner.html(to: end)
        case .css: scanner.css(to: end)
        case .javascript: scanner.script(to: end, json: false)
        case .json: scanner.script(to: end, json: true)
        case .plain: break
        }
        return scanner.tokens
    }

    private let text: [UInt16]
    private var i = 0
    private var tokens: [Token] = []

    private init(text: [UInt16]) { self.text = text }

    private static let keywords: Set<String> = [
        "async", "await", "break", "case", "catch", "class", "const", "continue", "debugger", "default", "delete",
        "do", "else", "export", "extends", "false", "finally", "for", "from", "function", "get", "if", "import", "in",
        "instanceof", "let", "new", "null", "of", "return", "set", "static", "super", "switch", "this", "throw",
        "true", "try", "typeof", "undefined", "var", "void", "while", "with", "yield", "interface", "type", "enum",
    ]

    // MARK: Helpers

    private func ch(_ s: Unicode.Scalar) -> UInt16 { UInt16(s.value) }

    private func isLetter(_ c: UInt16) -> Bool { (c | 32) >= 97 && (c | 32) <= 122 }
    private func isDigit(_ c: UInt16) -> Bool { c >= 48 && c <= 57 }
    private func isSpace(_ c: UInt16) -> Bool { c == 32 || (c >= 9 && c <= 13) }
    private func isWord(_ c: UInt16) -> Bool { isLetter(c) || isDigit(c) || c == 95 || c == 36 || c > 127 }

    private func matches(_ literal: StaticString, at index: Int) -> Bool {
        let count = literal.utf8CodeUnitCount
        guard index + count <= text.count else { return false }
        for k in 0..<count {
            let c = text[index + k]
            // Literals are lower case, so folding ASCII letters makes this case-insensitive.
            let folded = c >= 65 && c <= 90 ? c + 32 : c
            if folded != UInt16(literal.utf8Start[k]) { return false }
        }
        return true
    }

    private func find(_ literal: StaticString, from start: Int, to end: Int) -> Int? {
        var k = start
        while k < end {
            if matches(literal, at: k) { return k }
            k += 1
        }
        return nil
    }

    private mutating func add(_ kind: Kind, from start: Int) {
        if i > start { tokens.append(Token(kind: kind, range: NSRange(location: start, length: i - start))) }
    }

    /// Quoted text starting at `i`. Everything but template literals ends at the line break.
    private mutating func string(to end: Int, multiline: Bool) {
        let start = i
        let quote = text[i]
        i += 1
        while i < end {
            if text[i] == ch("\\") {
                i = min(i + 2, end)
                continue
            }
            if text[i] == quote {
                i += 1
                break
            }
            if text[i] == 10, !multiline { break }
            i += 1
        }
        add(.string, from: start)
    }

    private mutating func blockComment(to end: Int) {
        let start = i
        i = find("*/", from: i + 2, to: end).map { min($0 + 2, end) } ?? end
        add(.comment, from: start)
    }

    private mutating func number(to end: Int) {
        let start = i
        while i < end, isWord(text[i]) || text[i] == ch(".") || text[i] == ch("%") { i += 1 }
        add(.number, from: start)
    }

    // MARK: Languages

    private mutating func html(to end: Int) {
        while i < end {
            guard text[i] == ch("<") else {
                i += 1
                continue
            }
            let start = i
            if matches("<!--", at: i) {
                i = find("-->", from: i + 4, to: end).map { $0 + 3 } ?? end
                add(.comment, from: start)
                continue
            }
            var k = i + 1
            if k < end, text[k] == ch("/") || text[k] == ch("!") || text[k] == ch("?") { k += 1 }
            guard k < end, isLetter(text[k]) else {
                i += 1
                continue
            }
            let isScript = matches("<script", at: start)
            let isStyle = matches("<style", at: start)
            while k < end, isWord(text[k]) || text[k] == ch("-") || text[k] == ch(":") { k += 1 }
            i = k
            add(.tag, from: start)
            attributes(to: end)

            if isScript || isStyle {
                let close = (isScript ? find("</script", from: i, to: end) : find("</style", from: i, to: end)) ?? end
                if isScript { script(to: close, json: false) } else { css(to: close) }
                i = close
            }
        }
    }

    private mutating func attributes(to end: Int) {
        while i < end {
            let c = text[i]
            if c == ch(">") {
                i += 1
                add(.tag, from: i - 1)
                return
            }
            if c == ch("<") { return }
            if c == ch("\"") || c == ch("'") {
                string(attributeEnd: end)
            } else if isWord(c) || c == ch("@") || c == ch(":") {
                let start = i
                let isValue = i > 0 && text[i - 1] == ch("=")
                while i < end, !isSpace(text[i]), text[i] != ch("="), text[i] != ch(">"), text[i] != ch("\"") { i += 1 }
                add(isValue ? .string : .attribute, from: start)
            } else {
                i += 1
            }
        }
    }

    /// Attribute values have no escapes and may span lines.
    private mutating func string(attributeEnd end: Int) {
        let start = i
        let quote = text[i]
        i += 1
        while i < end, text[i] != quote { i += 1 }
        i = min(i + 1, end)
        add(.string, from: start)
    }

    private mutating func css(to end: Int) {
        var depth = 0
        while i < end {
            let c = text[i]
            let start = i
            if matches("/*", at: i) {
                blockComment(to: end)
            } else if c == ch("\"") || c == ch("'") {
                string(to: end, multiline: false)
            } else if c == ch("{") {
                depth += 1
                i += 1
            } else if c == ch("}") {
                depth = max(0, depth - 1)
                i += 1
            } else if c == ch("@") {
                i += 1
                while i < end, isWord(text[i]) || text[i] == ch("-") { i += 1 }
                add(.keyword, from: start)
            } else if depth > 0, c == ch("#") {
                i += 1
                while i < end, isWord(text[i]) { i += 1 }
                add(.number, from: start)
            } else if isDigit(c) {
                number(to: end)
            } else if isWord(c) || c == ch("-") {
                while i < end, isWord(text[i]) || text[i] == ch("-") { i += 1 }
                var k = i
                while k < end, isSpace(text[k]) { k += 1 }
                if depth > 0, k < end, text[k] == ch(":") {
                    add(.property, from: start)
                } else if depth == 0 {
                    add(.tag, from: start)
                }
            } else {
                i += 1
            }
        }
        i = min(i, end)
    }

    private mutating func script(to end: Int, json: Bool) {
        var previous: UInt16 = 0
        while i < end {
            let c = text[i]
            let start = i
            if isSpace(c) {
                i += 1
                continue
            }
            if matches("//", at: i) {
                while i < end, text[i] != 10 { i += 1 }
                add(.comment, from: start)
                continue
            }
            if matches("/*", at: i) {
                blockComment(to: end)
                continue
            }
            if c == ch("\"") || c == ch("'") || c == ch("`") {
                string(to: end, multiline: c == ch("`"))
                if json {
                    var k = i
                    while k < end, isSpace(text[k]) { k += 1 }
                    if k < end, text[k] == ch(":") { tokens[tokens.count - 1].kind = .property }
                }
            } else if isDigit(c) {
                number(to: end)
            } else if isWord(c) {
                while i < end, isWord(text[i]) { i += 1 }
                if i - start <= 10, previous != ch("."),
                   Self.keywords.contains(String(decoding: text[start..<i], as: UTF16.self)) {
                    add(.keyword, from: start)
                    // `return /x/` starts a regular expression.
                    previous = ch("(")
                    continue
                }
            } else if c == ch("/"), previous == 0 || "(,=:[!&|?{};+-*%<>~^".utf16.contains(previous) {
                regex(to: end)
            } else {
                i += 1
            }
            previous = text[i - 1]
        }
    }

    private mutating func regex(to end: Int) {
        let start = i
        var k = i + 1
        var inClass = false
        while k < end, text[k] != 10 {
            if text[k] == ch("\\") {
                k += 2
                continue
            }
            if text[k] == ch("[") { inClass = true }
            if text[k] == ch("]") { inClass = false }
            if text[k] == ch("/"), !inClass {
                k += 1
                while k < end, isLetter(text[k]) { k += 1 }
                i = k
                add(.string, from: start)
                return
            }
            k += 1
        }
        i += 1
    }
}
