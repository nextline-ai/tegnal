import Foundation

/// The Markdown an answer is drawn with (§7.7): headings, paragraphs, block quotes, lists, fenced code blocks (status
/// windows are code blocks) and rules. Inline styles (bold, italics, code, links) are left to `AttributedString`.
/// Streaming-safe: a code block still being written is a code block up to the end; nothing waits for more text.
enum ChatMarkdown {
    enum Block: Equatable, Sendable {
        case heading(level: Int, text: String)
        /// Lines kept as written: single line breaks matter in chat and role-play text.
        case paragraph(String)
        case quote(String)
        case list(ordered: Bool, start: Int, items: [String])
        /// `closed` is false while the closing fence has not arrived.
        case code(language: String, text: String, closed: Bool)
        case rule
    }

    static func blocks(_ text: String) -> [Block] {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var blocks: [Block] = []
        var paragraph: [String] = []
        var i = 0
        func flush() {
            let joined = paragraph.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !joined.trimmingCharacters(in: .whitespaces).isEmpty { blocks.append(.paragraph(joined)) }
            paragraph = []
        }
        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let fence = fence(trimmed) {
                flush()
                let language = String(trimmed.dropFirst(fence.count)).trimmingCharacters(in: .whitespaces)
                var body: [String] = []
                var closed = false
                i += 1
                while i < lines.count {
                    let inner = lines[i].trimmingCharacters(in: .whitespaces)
                    if inner.hasPrefix(fence) && inner.drop(while: { $0 == fence.first }).trimmingCharacters(in: .whitespaces).isEmpty {
                        closed = true; i += 1; break
                    }
                    body.append(lines[i]); i += 1
                }
                blocks.append(.code(language: language, text: body.joined(separator: "\n"), closed: closed))
                continue
            }
            if trimmed.isEmpty { flush(); i += 1; continue }
            if let heading = heading(trimmed) { flush(); blocks.append(heading); i += 1; continue }
            if isRule(trimmed) { flush(); blocks.append(.rule); i += 1; continue }
            if trimmed.hasPrefix(">") {
                flush()
                var quoted: [String] = []
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                    var rest = Substring(lines[i].trimmingCharacters(in: .whitespaces).dropFirst())
                    if rest.hasPrefix(" ") { rest = rest.dropFirst() }
                    quoted.append(String(rest)); i += 1
                }
                blocks.append(.quote(quoted.joined(separator: "\n")))
                continue
            }
            if let first = listItem(trimmed) {
                flush()
                var items = [first.text]
                i += 1
                while i < lines.count {
                    let next = lines[i]
                    let nextTrimmed = next.trimmingCharacters(in: .whitespaces)
                    if let item = listItem(nextTrimmed), item.ordered == first.ordered { items.append(item.text); i += 1; continue }
                    // An indented line carries on the item before it.
                    if !nextTrimmed.isEmpty, next.hasPrefix("  ") || next.hasPrefix("\t"), listItem(nextTrimmed) == nil {
                        items[items.count - 1] += "\n" + nextTrimmed; i += 1; continue
                    }
                    break
                }
                blocks.append(.list(ordered: first.ordered, start: first.number, items: items))
                continue
            }
            paragraph.append(line)
            i += 1
        }
        flush()
        return blocks
    }

    /// The fence of a code block still open at the end of the text, if any.
    static func openFence(_ text: String) -> String? {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var open: String?
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let current = open {
                if trimmed.hasPrefix(current) && trimmed.drop(while: { $0 == current.first }).trimmingCharacters(in: .whitespaces).isEmpty { open = nil }
            } else if let marker = fence(trimmed) { open = marker }
        }
        return open
    }

    /// An answer cut off by its length limit (§8.6) may stop inside a code block: the block is closed so it draws whole.
    static func closingOpenFence(_ text: String) -> String {
        guard let open = openFence(text) else { return text }
        return text + (text.hasSuffix("\n") ? "" : "\n") + open
    }

    /// The answer that continues a cut one (§8.6) carries on inside the code block the cut one left open: it is drawn
    /// with that block opened again in front, so its closing fence closes it instead of opening a new one.
    static func continuing(_ text: String, after cut: String?) -> String {
        guard let cut, let open = openFence(cut) else { return text }
        return open + "\n" + text
    }

    private static func fence(_ line: String) -> String? {
        for marker in ["```", "~~~"] where line.hasPrefix(marker) {
            let run = String(line.prefix(while: { $0 == marker.first }))
            return run
        }
        return nil
    }

    private static func heading(_ line: String) -> Block? {
        let hashes = line.prefix(while: { $0 == "#" }).count
        guard (1...6).contains(hashes) else { return nil }
        let rest = line.dropFirst(hashes)
        guard rest.isEmpty || rest.first == " " else { return nil }
        let text = rest.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: #"\s+#+$"#, with: "", options: .regularExpression)
        return .heading(level: hashes, text: text)
    }

    private static func isRule(_ line: String) -> Bool {
        let compact = line.filter { !$0.isWhitespace }
        guard compact.count >= 3, let first = compact.first, "-*_".contains(first) else { return false }
        return compact.allSatisfy { $0 == first }
    }

    private static func listItem(_ line: String) -> (ordered: Bool, number: Int, text: String)? {
        if let first = line.first, "-*+".contains(first), line.dropFirst().first == " " {
            return (false, 1, String(line.dropFirst(2)))
        }
        let digits = line.prefix(while: \.isNumber)
        guard !digits.isEmpty, digits.count <= 9 else { return nil }
        let rest = line.dropFirst(digits.count)
        guard let mark = rest.first, mark == "." || mark == ")", rest.dropFirst().first == " " else { return nil }
        return (true, Int(digits) ?? 1, String(rest.dropFirst(2)))
    }
}

/// `<img name="…">` in an answer (§7.5): split out as pictures; the text around stays.
enum ChatImageTags {
    enum Piece: Equatable, Sendable {
        case text(String)
        case image(String)
    }

    private static let pattern = try! NSRegularExpression(pattern: #"<img\s+[^>]*?name\s*=\s*(?:"([^"]*)"|'([^']*)'|“([^”]*)”)[^>]*>"#, options: [.caseInsensitive])

    /// The text and pictures in order. Pictures whose name `known` does not accept are left out, and so are tags not
    /// finished yet: a trailing `<`, `<im`, `<img name="ab` while the answer streams.
    static func pieces(_ text: String, known: (String) -> Bool) -> [Piece] {
        let text = hidingIncomplete(text)
        let ns = text as NSString
        var pieces: [Piece] = []
        var cursor = 0
        func add(_ string: String) {
            guard !string.isEmpty else { return }
            if case .text(let previous)? = pieces.last { pieces[pieces.count - 1] = .text(previous + string) } else { pieces.append(.text(string)) }
        }
        for match in pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            add(ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor)))
            let name = (1...3).lazy.map { match.range(at: $0) }.first { $0.location != NSNotFound }.map { ns.substring(with: $0) } ?? ""
            let trimmed = name.trimmingCharacters(in: .whitespaces)
            if known(trimmed) { pieces.append(.image(trimmed)) }
            cursor = match.range.location + match.range.length
        }
        add(ns.substring(from: cursor))
        return pieces
    }

    /// The text without an image tag that has not been closed by its end.
    static func hidingIncomplete(_ text: String) -> String {
        guard let open = text.range(of: "<", options: .backwards) else { return text }
        let tail = text[open.lowerBound...]
        if tail.contains(">") { return text }
        let lower = tail.lowercased()
        let start = "<img"
        // `<`, `<i`, `<im`, `<img` so far, or `<img …` with no `>` yet.
        if start.hasPrefix(lower) || lower.hasPrefix(start + " ") || lower.hasPrefix(start + "\t") || lower.hasPrefix(start + "\n") {
            return String(text[..<open.lowerBound])
        }
        return text
    }

    /// The text without any image tags, for VoiceOver and copying.
    static func plain(_ text: String) -> String {
        pieces(text, known: { _ in false }).compactMap { if case .text(let t) = $0 { return t } else { return nil } }.joined()
    }
}
