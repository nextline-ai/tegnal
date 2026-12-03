import Foundation

/// Text tools the video readers share: matching pieces of a page, its tags' attributes, entities, and
/// embedded JSON. Only inert text is taken out; no remote markup or script is run.
enum VideoMarkup {
    static func expression(_ pattern: String) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators])
    }

    /// Every match with its groups; a group that took no part is "".
    static func matches(_ pattern: String, _ string: String) -> [[String]] {
        guard let regex = expression(pattern) else { return [] }
        return regex.matches(in: string, range: NSRange(string.startIndex..., in: string)).map { match in
            (0..<match.numberOfRanges).map { Range(match.range(at: $0), in: string).map { String(string[$0]) } ?? "" }
        }
    }

    /// The first group of the first match.
    static func first(_ pattern: String, _ string: String) -> String? {
        guard let regex = expression(pattern),
              let match = regex.firstMatch(in: string, range: NSRange(string.startIndex..., in: string)),
              match.numberOfRanges > 1, let range = Range(match.range(at: 1), in: string) else { return nil }
        return String(string[range])
    }

    static func ranges(_ pattern: String, _ string: String) -> [Range<String.Index>] {
        guard let regex = expression(pattern) else { return [] }
        return regex.matches(in: string, range: NSRange(string.startIndex..., in: string)).compactMap { Range($0.range, in: string) }
    }

    /// Cuts the text at every opening tag that matches: each piece is the tag and what follows up to the next one.
    static func pieces(_ string: String, opening pattern: String) -> [(tag: String, body: String)] {
        let starts = ranges(pattern, string)
        return starts.enumerated().map { index, range in
            let end = index + 1 < starts.count ? starts[index + 1].lowerBound : string.endIndex
            return (String(string[range]), String(string[range.upperBound..<end]))
        }
    }

    /// What follows the first opening tag that matches, up to the nearest of the end marks.
    static func block(_ html: String, opening pattern: String, until marks: [String], limit: Int = 4000) -> String? {
        guard let opening = ranges(pattern, html).first else { return nil }
        let rest = html[opening.upperBound...]
        let end = marks.compactMap { rest.range(of: $0)?.lowerBound }.min()
            ?? rest.index(rest.startIndex, offsetBy: limit, limitedBy: rest.endIndex) ?? rest.endIndex
        return String(rest[..<end])
    }

    static func attributes(_ tag: String) -> [String: String] {
        var result: [String: String] = [:]
        for m in matches("([a-z0-9_:-]+)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)')", tag) {
            let name = m[1].lowercased()
            // A tag that repeats an attribute means its first one, as browsers read it.
            if result[name] == nil { result[name] = decode(m[2].isEmpty ? m[3] : m[2]) }
        }
        return result
    }

    private static let entities: [String: String] = [
        "amp": "&", "quot": "\"", "apos": "'", "lt": "<", "gt": ">", "nbsp": " ", "rsquo": "’", "lsquo": "‘",
        "rdquo": "”", "ldquo": "“", "hellip": "…", "ndash": "–", "mdash": "—", "copy": "©", "reg": "®", "trade": "™",
        "comma": ",", "period": ".", "colon": ":", "excl": "!", "quest": "?", "num": "#", "lpar": "(", "rpar": ")"
    ]

    /// Turns "&amp;", "&#39;" and "&#x27;" back into their characters, each once.
    static func decode(_ value: String) -> String {
        guard value.contains("&"), let regex = expression("&(#x[0-9a-f]+|#[0-9]+|[a-z]+);") else { return value }
        var result = ""
        var position = value.startIndex
        for match in regex.matches(in: value, range: NSRange(value.startIndex..., in: value)) {
            guard let whole = Range(match.range, in: value), let inner = Range(match.range(at: 1), in: value) else { continue }
            let name = value[inner].lowercased()
            let replacement: String?
            if name.hasPrefix("#x") { replacement = UInt32(name.dropFirst(2), radix: 16).flatMap(UnicodeScalar.init).map { String($0) } }
            else if name.hasPrefix("#") { replacement = UInt32(name.dropFirst()).flatMap(UnicodeScalar.init).map { String($0) } }
            else { replacement = entities[name] }
            result += value[position..<whole.lowerBound]
            result += replacement ?? String(value[whole])
            position = whole.upperBound
        }
        return result + value[position...]
    }

    /// The words of a piece of markup: tags out, entities decoded, runs of blanks made one.
    static func plainText(_ text: String) -> String {
        decode(text.replacingOccurrences(of: "<[^>]*>", with: " ", options: .regularExpression))
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The text from an opening bracket (`{` or `[`) to the one that closes it, minding brackets inside quoted text.
    static func balanced(_ text: String, from start: String.Index) -> String? {
        let bytes = text.utf8
        guard start < bytes.endIndex else { return nil }
        let open = bytes[start]
        let close: UInt8 = open == UInt8(ascii: "[") ? UInt8(ascii: "]") : UInt8(ascii: "}")
        var depth = 0
        var quote: UInt8?
        var escaping = false
        var index = start
        while index < bytes.endIndex {
            let byte = bytes[index]
            if let open = quote {
                if escaping { escaping = false }
                else if byte == UInt8(ascii: "\\") { escaping = true }
                else if byte == open { quote = nil }
            } else if byte == UInt8(ascii: "\"") {
                quote = byte
            } else if byte == open {
                depth += 1
            } else if byte == close {
                depth -= 1
                if depth == 0 { return String(text[start...index]) }
            }
            index = bytes.index(after: index)
        }
        return nil
    }

    /// The JSON value written right after the first match of `pattern` (which ends just before its bracket).
    static func json(after pattern: String, in html: String) -> Any? {
        for found in ranges(pattern, html) {
            var index = found.upperBound
            while index < html.endIndex, html[index].isWhitespace { index = html.index(after: index) }
            guard index < html.endIndex, html[index] == "{" || html[index] == "[",
                  let text = balanced(html, from: index), let value = try? JSONSerialization.jsonObject(with: Data(text.utf8)) else { continue }
            return value
        }
        return nil
    }

    /// The website writes the same yes/no as "true", true or 1 in different places.
    static func flag(_ value: Any?) -> Bool {
        if let text = value as? String { return ["true", "1", "yes"].contains(text.lowercased()) }
        if let number = value as? NSNumber { return number.boolValue }
        return false
    }

    static func int(_ value: Any?) -> Int? {
        if let text = value as? String { return Int(text.trimmingCharacters(in: .whitespaces)) ?? Double(text).map { Int($0) } }
        if let number = value as? NSNumber { return number.intValue }
        return nil
    }

    static func string(_ value: Any?) -> String? {
        if let text = value as? String { return text.isEmpty ? nil : text }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    /// An address from a page, made whole against the website's own.
    static func link(_ text: String?, base: URL) -> URL? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty, !text.hasPrefix("data:") else { return nil }
        if text.hasPrefix("//") { return URL(string: "https:" + text) }
        if text.hasPrefix("/") { return URL(string: text, relativeTo: base)?.absoluteURL }
        guard let url = URL(string: text), url.scheme?.hasPrefix("http") == true else { return nil }
        return url
    }

    /// A preview clip, kept only when it is a kind the system player plays (some are webm).
    static func clip(_ text: String?, base: URL) -> URL? {
        guard let url = link(text, base: base), ["mp4", "m4v"].contains(url.pathExtension.lowercased()) else { return nil }
        return url
    }

    /// Percent-escapes one piece of an address. In a query spaces become "+", so a real "+" is escaped.
    static func escaped(_ text: String, path: Bool) -> String {
        var allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        if !path { allowed.insert(" ") }
        let escaped = text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
        return path ? escaped : escaped.replacingOccurrences(of: " ", with: "+")
    }

    /// An address on the website: a path already escaped, and query pairs escaped here.
    static func address(_ base: URL, _ path: String, _ query: [(String, String)] = []) -> URL {
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false) ?? URLComponents()
        components.percentEncodedPath = path
        components.percentEncodedQuery = query.isEmpty ? nil : query.map { "\(escaped($0.0, path: false))=\(escaped($0.1, path: false))" }.joined(separator: "&")
        return components.url ?? base
    }

    /// "PT00H20M38S" → 1238.
    static func isoDuration(_ text: String) -> Int? {
        guard let m = matches("^P(?:([0-9]+)D)?T?(?:([0-9]+)H)?(?:([0-9]+)M)?(?:([0-9]+)S)?$", text.trimmingCharacters(in: .whitespaces)).first else { return nil }
        let (d, h, mi, s) = (Int(m[1]) ?? 0, Int(m[2]) ?? 0, Int(m[3]) ?? 0, Int(m[4]) ?? 0)
        let total = ((d * 24 + h) * 60 + mi) * 60 + s
        return total > 0 ? total : nil
    }

    static func date(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withFullDate]
        return formatter.date(from: String(text.prefix(10)))
    }

    /// 1_675_424 → "1.7M", the way the websites write counts on their cards.
    static func short(_ value: Int) -> String {
        func trimmed(_ number: Double) -> String { number >= 100 ? String(Int(number.rounded())) : String(format: "%.1f", number).replacingOccurrences(of: ".0", with: "") }
        switch value {
        case 1_000_000_000...: return trimmed(Double(value) / 1_000_000_000) + "B"
        case 1_000_000...: return trimmed(Double(value) / 1_000_000) + "M"
        case 1_000...: return trimmed(Double(value) / 1_000) + "K"
        default: return String(value)
        }
    }

    /// "a minute ago"-style text for a moment, as the list cards of the first engine show it.
    static func ago(_ date: Date, now: Date = Date()) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: now)
    }
}

/// An HLS address list: the master playlist's variants, by picture height.
enum VideoHLS {
    struct Variant: Hashable, Sendable {
        var url: URL
        var height: Int
        var width: Int
        var bandwidth: Int
    }

    /// Whether a playlist is a master (it lists variants) rather than a list of segments.
    static func isMaster(_ text: String) -> Bool { text.contains("#EXT-X-STREAM-INF") }

    /// The variants a master playlist lists, tallest first. A variant without a size is named by its
    /// `NAME` ("480p") or its address ("480p.h264.mp4.m3u8").
    static func variants(_ text: String, base: URL) -> [Variant] {
        var result: [Variant] = []
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        var index = 0
        while index < lines.count {
            let line = lines[index]
            index += 1
            guard line.hasPrefix("#EXT-X-STREAM-INF:") else { continue }
            let info = String(line.dropFirst("#EXT-X-STREAM-INF:".count))
            while index < lines.count, lines[index].isEmpty || lines[index].hasPrefix("#") { index += 1 }
            guard index < lines.count, let url = URL(string: lines[index], relativeTo: base)?.absoluteURL else { continue }
            index += 1
            var height = 0, width = 0
            if let size = VideoMarkup.first("RESOLUTION=([0-9]+x[0-9]+)", info) {
                let parts = size.split(separator: "x").compactMap { Int($0) }
                if parts.count == 2 { (width, height) = (parts[0], parts[1]) }
            }
            if height == 0 {
                let named = VideoMarkup.first("NAME=\"?([0-9]{3,4})p", info) ?? VideoMarkup.first("(?:^|[/_.-])([0-9]{3,4})p[._-]", url.path)
                height = named.flatMap { Int($0) } ?? 0
            }
            let bandwidth = VideoMarkup.first("(?:^|,)BANDWIDTH=([0-9]+)", info).flatMap { Int($0) } ?? 0
            if !result.contains(where: { $0.url == url }) { result.append(Variant(url: url, height: height, width: width, bandwidth: bandwidth)) }
        }
        return result.sorted { ($0.height, $0.bandwidth) > ($1.height, $1.bandwidth) }
    }
}
