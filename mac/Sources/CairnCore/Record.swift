public enum Json: Codable, Hashable, Sendable {
    case null, bool(Bool), number(Double), string(String), array([Json]), object([String: Json])

    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let v = try? value.decode(Bool.self) { self = .bool(v) }
        else if let v = try? value.decode(Double.self) { self = .number(v) }
        else if let v = try? value.decode(String.self) { self = .string(v) }
        else if let v = try? value.decode([Json].self) { self = .array(v) }
        else { self = .object(try value.decode([String: Json].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .null: try value.encodeNil()
        case .bool(let v): try value.encode(v)
        // Whole numbers stay integers so JavaScript and Swift write the same text.
        case .number(let v): if let whole = Int64(exactly: v) { try value.encode(whole) } else { try value.encode(v) }
        case .string(let v): try value.encode(v)
        case .array(let v): try value.encode(v)
        case .object(let v): try value.encode(v)
        }
    }
}

public enum Kind: String, Codable, Sendable, CaseIterable { case collection, paper, highlight }

/// Every field carries the stamp of its last write, so edits to different fields never collide.
public struct Rec: Codable, Hashable, Sendable {
    public var kind: Kind
    public var id: String
    public var fields: [String: Json]
    public var clocks: [String: String]

    public init(kind: Kind, id: String, fields: [String: Json] = [:], clocks: [String: String] = [:]) {
        (self.kind, self.id, self.fields, self.clocks) = (kind, id, fields, clocks)
    }

    /// Last writer wins, per field. Devices converge whatever order they sync in.
    public func merging(_ incoming: Rec) -> Rec {
        var merged = self
        for (field, stamp) in incoming.clocks where clocks[field].map({ $0.utf8.lexicographicallyPrecedes(stamp.utf8) }) ?? true {
            merged.fields[field] = incoming.fields[field] ?? .null
            merged.clocks[field] = stamp
        }
        return merged
    }
}
