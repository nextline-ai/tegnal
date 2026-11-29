import Foundation

/// One server-sent event: its `event:` name (`message` when it has none) and its `data:` lines joined by newlines.
struct ChatSSEEvent: Equatable, Sendable {
    var event: String
    var data: String
}

/// Reads a `text/event-stream` body in pieces of any size (the WHATWG rules the app needs): lines end in LF, CRLF or CR,
/// a blank line ends an event, `:` starts a comment, `data:` lines join with newlines, one space after the colon is
/// dropped, and an event with no data is not dispatched. Bytes are kept until a whole line is in, so a character split
/// across pieces is never broken.
struct ChatSSEParser: Sendable {
    private var buffer = Data()
    private var eventName = ""
    private var dataLines: [String] = []
    private var hasData = false
    /// The last piece ended in CR: a LF at the start of the next one belongs to it.
    private var pendingCR = false

    init() {}

    mutating func feed(_ chunk: Data) -> [ChatSSEEvent] {
        var events: [ChatSSEEvent] = []
        for byte in chunk {
            if pendingCR {
                pendingCR = false
                if byte == 0x0A { continue }
            }
            if byte == 0x0A || byte == 0x0D {
                if byte == 0x0D { pendingCR = true }
                if let event = line(String(decoding: buffer, as: UTF8.self)) { events.append(event) }
                buffer.removeAll(keepingCapacity: true)
            } else {
                buffer.append(byte)
            }
        }
        return events
    }

    mutating func feed(_ text: String) -> [ChatSSEEvent] { feed(Data(text.utf8)) }

    /// The stream ended. An event without its closing blank line is dropped, as the standard says.
    mutating func finish() -> [ChatSSEEvent] {
        buffer.removeAll(); eventName = ""; dataLines = []; hasData = false; pendingCR = false
        return []
    }

    private mutating func line(_ text: String) -> ChatSSEEvent? {
        if text.isEmpty {
            defer { eventName = ""; dataLines = []; hasData = false }
            guard hasData else { return nil }
            return ChatSSEEvent(event: eventName.isEmpty ? "message" : eventName, data: dataLines.joined(separator: "\n"))
        }
        if text.hasPrefix(":") { return nil }
        let field: Substring, value: Substring
        if let colon = text.firstIndex(of: ":") {
            field = text[..<colon]
            var rest = text[text.index(after: colon)...]
            if rest.hasPrefix(" ") { rest = rest.dropFirst() }
            value = rest
        } else {
            field = Substring(text); value = ""
        }
        switch field {
        case "event": eventName = String(value)
        case "data": dataLines.append(String(value)); hasData = true
        default: break // `id`, `retry` and unknown fields mean nothing here
        }
        return nil
    }
}
