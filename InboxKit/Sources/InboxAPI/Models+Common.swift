import Foundation

/// A conversation's key (`inbox_api::Key`): `{"account":"alpha","id":"alpha:g:t:…"}`.
public struct ConversationKey: Sendable, Hashable, Codable {
    public var account: AccountID
    public var id: ConversationID

    public init(account: AccountID, id: ConversationID) {
        self.account = account
        self.id = id
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        account = try c.req("account")
        id = try c.req("id")
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: AnyKey.self)
        try c.put(account, "account")
        try c.put(id, "id")
    }
}

/// `{"total":3,"unread":3}`.
public struct Count: Sendable, Hashable, Decodable {
    public var total: Int
    public var unread: Int

    public init(total: Int = 0, unread: Int = 0) {
        self.total = total
        self.unread = unread
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        total = try c.get("total", 0)
        unread = try c.get("unread", 0)
    }
}

/// A name and address (`mail::Person`).
public struct Person: Sendable, Hashable, Decodable {
    public var name: String
    public var address: String?

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        name = try c.get("name", "")
        address = try c.opt("address")
    }
}

/// A UTF-8 byte range `[start, end)` into a string the service sent, for highlighting.
public struct ByteRange: Sendable, Hashable, Decodable {
    public var start: Int
    public var end: Int

    public init(from decoder: any Decoder) throws {
        let p = try Pair<Int, Int>(from: decoder)
        start = p.first
        end = p.second
    }

    /// The same range in a Swift string, when it falls on character boundaries.
    public func range(in string: String) -> Range<String.Index>? {
        let utf8 = string.utf8
        guard start >= 0, end >= start, end <= utf8.count else { return nil }
        let lo = utf8.index(utf8.startIndex, offsetBy: start)
        let hi = utf8.index(utf8.startIndex, offsetBy: end)
        guard let l = lo.samePosition(in: string), let h = hi.samePosition(in: string) else { return nil }
        return l..<h
    }
}

/// A string-valued enum the service may extend: a known case or the raw text.
public protocol OpenStringEnum: Sendable, Hashable, Codable {
    init(wire: String)
    var wire: String { get }
}

public extension OpenStringEnum {
    init(from decoder: any Decoder) throws {
        self.init(wire: try decoder.singleValueContainer().decode(String.self))
    }
    func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(wire)
    }
}
