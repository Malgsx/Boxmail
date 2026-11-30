import Foundation

// Serde's wire conventions, as the service writes them:
// - a struct is an object with snake_case keys;
// - an enum is externally tagged: a unit variant is its name as a string ("Directory"), a variant
//   with data is an object with exactly one key, the variant's name ({"View":{…}}, {"Action":3});
// - Option is null; bytes are standard padded base64; `_ms` are Unix milliseconds.
//
// Decoding here is deliberately tolerant: unknown keys are ignored, a missing or null field that is
// not an identity falls back to a neutral default, and an unknown enum variant becomes `.unknown`
// rather than an error, because the upstream service is young and will grow.

/// A coding key made from any string: lets models read snake_case keys without CodingKeys enums.
struct AnyKey: CodingKey, Hashable {
    var stringValue: String
    var intValue: Int? { nil }
    init(_ string: String) { stringValue = string }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

extension KeyedDecodingContainer where K == AnyKey {
    /// A field that must be there (identities: ids, keys, revisions).
    func req<T: Decodable>(_ key: String, as type: T.Type = T.self) throws -> T {
        try decode(T.self, forKey: AnyKey(key))
    }
    /// An optional field: missing and null are both nil.
    func opt<T: Decodable>(_ key: String, as type: T.Type = T.self) throws -> T? {
        try decodeIfPresent(T.self, forKey: AnyKey(key))
    }
    /// A field with a default when missing or null.
    func get<T: Decodable>(_ key: String, _ fallback: @autoclosure () -> T) throws -> T {
        try decodeIfPresent(T.self, forKey: AnyKey(key)) ?? fallback()
    }
}

extension KeyedEncodingContainer where K == AnyKey {
    /// Writes the value; an Optional nil is written as an explicit `null`, as serde does.
    mutating func put<T: Encodable>(_ value: T, _ key: String) throws {
        try encode(value, forKey: AnyKey(key))
    }
    /// Writes the value only when there is one (serde's `skip_serializing_if = "Option::is_none"`).
    mutating func putIfPresent<T: Encodable>(_ value: T?, _ key: String) throws {
        try encodeIfPresent(value, forKey: AnyKey(key))
    }
}

/// One externally tagged enum value as read: its variant name, and the container holding its data
/// (nil for a unit variant written as a bare string).
struct Variant {
    let name: String
    private let container: KeyedDecodingContainer<AnyKey>?
    private let codingPath: [any CodingKey]

    init(from decoder: any Decoder) throws {
        codingPath = decoder.codingPath
        if let single = try? decoder.singleValueContainer(), let string = try? single.decode(String.self) {
            name = string
            container = nil
            return
        }
        let keyed = try decoder.container(keyedBy: AnyKey.self)
        guard keyed.allKeys.count == 1, let key = keyed.allKeys.first else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath,
                debugDescription: "An enum must be a string or an object with exactly one key; found \(keyed.allKeys.count) keys."))
        }
        name = key.stringValue
        container = keyed
    }

    var isUnit: Bool { container == nil }

    /// The variant's data decoded as one value (a newtype variant: {"Action":3}).
    func value<T: Decodable>(_ type: T.Type = T.self) throws -> T {
        guard let container else {
            throw DecodingError.dataCorrupted(.init(codingPath: codingPath, debugDescription: "\(name) has no data"))
        }
        return try container.decode(T.self, forKey: AnyKey(name))
    }

    /// The variant's data as an object (a struct variant: {"Saved":{"revision":2,"at_ms":…}}).
    func fields() throws -> KeyedDecodingContainer<AnyKey> {
        guard let container else {
            throw DecodingError.dataCorrupted(.init(codingPath: codingPath, debugDescription: "\(name) has no fields"))
        }
        return try container.nestedContainer(keyedBy: AnyKey.self, forKey: AnyKey(name))
    }

    /// Whatever data came with it, kept for an `.unknown` case.
    var raw: JSONValue? {
        guard let container else { return nil }
        return try? container.decode(JSONValue.self, forKey: AnyKey(name))
    }
}

extension Encoder {
    /// A unit variant: its name as a string.
    func encodeUnit(_ name: String) throws {
        var c = singleValueContainer()
        try c.encode(name)
    }
    /// A newtype variant: {"Name": value}.
    func encodeVariant<T: Encodable>(_ name: String, _ value: T) throws {
        var c = container(keyedBy: AnyKey.self)
        try c.encode(value, forKey: AnyKey(name))
    }
    /// A struct variant: {"Name": {fields}}.
    func encodeVariant(_ name: String, fields: (inout KeyedEncodingContainer<AnyKey>) throws -> Void) throws {
        var c = container(keyedBy: AnyKey.self)
        var f = c.nestedContainer(keyedBy: AnyKey.self, forKey: AnyKey(name))
        try fields(&f)
    }
}

/// A Rust tuple travels as a JSON array. Reads `[a, b]`.
struct Pair<A: Decodable & Sendable, B: Decodable & Sendable>: Decodable, Sendable {
    let first: A
    let second: B
    init(from decoder: any Decoder) throws {
        var c = try decoder.unkeyedContainer()
        first = try c.decode(A.self)
        second = try c.decode(B.self)
    }
}

/// Bytes as standard, padded base64 (`inbox_api::bytes`).
enum Base64Bytes {
    static func decode(_ string: String, codingPath: [any CodingKey]) throws -> Data {
        guard let data = Data(base64Encoded: string) else {
            throw DecodingError.dataCorrupted(.init(codingPath: codingPath, debugDescription: "not base64"))
        }
        return data
    }
    static func encode(_ data: Data) -> String { data.base64EncodedString() }
}

public extension Date {
    /// A time as the service writes it (`_ms` fields: Unix milliseconds).
    init(unixMilliseconds ms: Int64) {
        self.init(timeIntervalSince1970: TimeInterval(ms) / 1000)
    }
    /// This time as Unix milliseconds, for `_ms` fields of commands.
    var unixMilliseconds: Int64 { Int64((timeIntervalSince1970 * 1000).rounded()) }
}

/// The JSON coders the client uses. Keys are written sorted so bodies are deterministic.
enum WireCoding {
    static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }
    static func decoder() -> JSONDecoder { JSONDecoder() }
}
