import Foundation

/// One shared trip record, exactly as the server stores it: `{id, kind, data, deleted, ts}`.
/// Last writer wins by `ts` (milliseconds).
struct Record: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var kind: String
    var data: JSONObject
    var deleted: Bool
    var ts: Double

    init(id: String, kind: String, data: JSONObject, deleted: Bool = false, ts: Double) {
        self.id = id; self.kind = kind; self.data = data; self.deleted = deleted; self.ts = ts
    }

    enum CodingKeys: String, CodingKey { case id, kind, data, deleted, ts }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decode(String.self, forKey: .kind)
        data = (try? c.decode(JSONObject.self, forKey: .data)) ?? [:]
        deleted = (try? c.decode(Bool.self, forKey: .deleted)) ?? false
        ts = (try? c.decode(Double.self, forKey: .ts)) ?? 0
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(kind, forKey: .kind)
        try c.encode(data, forKey: .data)
        try c.encode(deleted, forKey: .deleted)
        try c.encode(Int64(ts), forKey: .ts)
    }

    var order: Double { data.num("order") ?? 0 }
    /// What a person would call this record: its name, title, or the first sentence of its text.
    var displayName: String {
        let n = data.str("name"); if !n.isEmpty { return n }
        let t = data.str("title"); if !t.isEmpty { return t }
        return TextSplit.title(data.str("text"))
    }
}

enum TextSplit {
    /// "Title. Details" -> ("Title", "Details"), so long task text scans as a list.
    static func split(_ text: String) -> (String, String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let chars = Array(t)
        if chars.count > 8 {
            for i in 7..<min(chars.count, 91) where chars[i] == "." || chars[i] == ":" {
                let next = i + 1
                if next < chars.count, chars[next] == " " || chars[next] == "\n" {
                    let head = String(chars[0..<i])
                    let rest = String(chars[next...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !rest.isEmpty { return (head, rest) }
                }
            }
        }
        return (t.hasSuffix(".") ? String(t.dropLast()) : t, "")
    }
    static func title(_ text: String) -> String { split(text).0 }
}
