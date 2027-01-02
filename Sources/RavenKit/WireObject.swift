import Foundation

/// A JSON object read leniently. Frappe sends bools as 0/1, numbers as strings, and whole objects as JSON text.
struct WireObject {
    let fields: [String: Any]

    /// Accepts a dictionary, or JSON text or data that holds one.
    init?(_ value: Any?) {
        let data: Data? = (value as? String).map { Data($0.utf8) } ?? value as? Data
        let object = data.flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? value
        guard let fields = object as? [String: Any] else { return nil }
        self.fields = fields
    }

    static func list(_ value: Any?) -> [WireObject] {
        (value as? [Any])?.compactMap { WireObject($0) } ?? []
    }

    /// nil for a missing, null or empty value.
    func string(_ key: String) -> String? {
        switch fields[key] {
        case let text as String: text.isEmpty ? nil : text
        case let number as NSNumber: number.stringValue
        default: nil
        }
    }

    func flag(_ key: String) -> Bool? {
        switch fields[key] {
        case let number as NSNumber: number.boolValue
        case let text as String where !text.isEmpty: text != "0" && text.lowercased() != "false"
        default: nil
        }
    }

    func number(_ key: String) -> Double? {
        let number: Double? = switch fields[key] {
        case let number as NSNumber: number.doubleValue
        case let text as String: Double(text)
        default: nil
        }
        return number.flatMap { $0.isFinite ? $0 : nil }
    }

    /// A number as a whole count, kept within bounds that are safe to convert and to show.
    func count(_ key: String) -> Int? {
        number(key).map { Int(min(max($0, 0), 1_000_000)) }
    }

    /// A file's size. Far beyond a count, and still safe to convert.
    func bytes(_ key: String) -> Int? {
        number(key).map { Int(min(max($0, 0), 1e15)) }
    }

    func object(_ key: String) -> WireObject? { WireObject(fields[key]) }

    /// A JSON list of texts, as a list or as text that holds one. Empty for anything else.
    func names(_ key: String) -> Set<String> {
        let list = (fields[key] as? String).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) } ?? fields[key]
        return Set((list as? [Any])?.compactMap { $0 as? String } ?? [])
    }
}

/// Readable text from a failed Frappe call.
enum WireError {
    static func text(in data: Data, status: Int) -> String {
        let fallback = "The server answered with status \(status)."
        guard let reply = WireObject(data) else { return fallback }
        let messages = serverMessages(reply)
        if !messages.isEmpty { return messages.joined(separator: "\n") }
        let text = plain(withoutClassName(reply.string("exception") ?? reply.string("_error_message") ?? ""))
        return text.isEmpty ? fallback : text
    }

    /// A JSON list of JSON objects, both as text. Older servers put plain text in the list.
    private static func serverMessages(_ reply: WireObject) -> [String] {
        guard let text = reply.string("_server_messages"),
              let entries = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [Any]
        else { return [] }
        return entries.compactMap { entry in
            let text = WireObject(entry).map { $0.string("message") ?? "" } ?? entry as? String ?? ""
            let message = plain(text)
            return message.isEmpty ? nil : message
        }
    }

    /// "frappe.exceptions.ValidationError: Too long" becomes "Too long".
    private static func withoutClassName(_ text: String) -> String {
        String(text.trimmingPrefix(/[A-Za-z_][\w.]*(:\s*|$)/))
    }

    static func plain(_ html: String) -> String {
        var text = html.replacing(/<\s*(br|\/p|\/div|\/li|\/tr)\b[^>]*>/.ignoresCase(), with: "\n")
        text = text.replacing(/<\/?[A-Za-z][^>]*>/, with: "")
        // "&amp;" goes last, so "&amp;lt;" becomes "&lt;" and not "<".
        for (entity, character) in [
            ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&#x27;", "'"), ("&nbsp;", " "), ("&amp;", "&"),
        ] {
            text = text.replacingOccurrences(of: entity, with: character)
        }
        return text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }
}
