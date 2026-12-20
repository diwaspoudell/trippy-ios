import Foundation

/// Any JSON value. Trip records keep their `data` as raw JSON so fields the web app
/// writes (and fields a newer version adds) survive a round trip through the phone.
enum JSONValue: Codable, Hashable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else if let o = try? c.decode([String: JSONValue].self) { self = .object(o) }
        else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "Not JSON") }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let n):
            if n.rounded() == n, abs(n) < 9.0e15 { try c.encode(Int64(n)) } else { try c.encode(n) }
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    var string: String? { if case .string(let s) = self { return s }; return nil }
    var double: Double? {
        switch self {
        case .number(let n): return n
        case .string(let s): return Double(s)
        case .bool(let b): return b ? 1 : 0
        default: return nil
        }
    }
    var bool: Bool? {
        switch self {
        case .bool(let b): return b
        case .number(let n): return n != 0
        default: return nil
        }
    }
    var array: [JSONValue]? { if case .array(let a) = self { return a }; return nil }
    var object: [String: JSONValue]? { if case .object(let o) = self { return o }; return nil }
    var isNull: Bool { if case .null = self { return true }; return false }

    subscript(key: String) -> JSONValue? { object?[key] }

    /// Strings in a JSON array, or a single string as a one-item list (older records).
    var stringList: [String] {
        if let a = array { return a.compactMap(\.string) }
        if let s = string, !s.isEmpty { return [s] }
        return []
    }

    /// [lat, lon] from a two-number array.
    var latLon: LatLon? {
        guard let a = array, a.count == 2, let la = a[0].double, let lo = a[1].double,
              la.isFinite, lo.isFinite, abs(la) <= 90, abs(lo) <= 180 else { return nil }
        return LatLon(lat: la, lon: lo)
    }

    static func from(_ s: String?) -> JSONValue { s.map { .string($0) } ?? .null }
    static func list(_ ids: [String]) -> JSONValue { .array(ids.map { .string($0) }) }
}

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByBooleanLiteral, ExpressibleByFloatLiteral, ExpressibleByIntegerLiteral, ExpressibleByNilLiteral {
    init(stringLiteral value: String) { self = .string(value) }
    init(booleanLiteral value: Bool) { self = .bool(value) }
    init(floatLiteral value: Double) { self = .number(value) }
    init(integerLiteral value: Int) { self = .number(Double(value)) }
    init(nilLiteral: ()) { self = .null }
}

extension JSONValue: ExpressibleByDictionaryLiteral, ExpressibleByArrayLiteral {
    init(dictionaryLiteral elements: (String, JSONValue)...) {
        var o: [String: JSONValue] = [:]
        for (k, v) in elements { o[k] = v }
        self = .object(o)
    }
    init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
}

typealias JSONObject = [String: JSONValue]

struct LatLon: Hashable, Codable, Sendable {
    var lat: Double
    var lon: Double
    var json: JSONValue { .array([.number((lat * 1e6).rounded() / 1e6), .number((lon * 1e6).rounded() / 1e6)]) }

    /// Metres between two points (haversine).
    func metres(to b: LatLon) -> Double {
        let r = Double.pi / 180
        let dLat = (b.lat - lat) * r, dLon = (b.lon - lon) * r
        let h = sin(dLat / 2) * sin(dLat / 2) + cos(lat * r) * cos(b.lat * r) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * 6_371_000 * asin(min(1, sqrt(h)))
    }
}

extension Dictionary where Key == String, Value == JSONValue {
    func str(_ k: String) -> String { self[k]?.string ?? "" }
    func num(_ k: String) -> Double? { self[k]?.double }
    func flag(_ k: String) -> Bool { self[k]?.bool ?? false }
    func list(_ k: String) -> [String] { self[k]?.stringList ?? [] }
    func ll(_ k: String = "ll") -> LatLon? { self[k]?.latLon }
}
