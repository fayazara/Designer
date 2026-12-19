import Foundation

/// A JSON value for the agent (MCP) server. JSON-RPC messages, tool arguments and tool results
/// pass through it, and document values (nodes, styles) are converted to and from it.
nonisolated enum JSONValue: Codable, Sendable, Hashable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: JSONValue].self))
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let value):
            // Whole numbers go out without a fraction, so ids and counts read as integers.
            if value.rounded() == value, abs(value) < 1e15 {
                try container.encode(Int64(value))
            } else {
                try container.encode(value)
            }
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    subscript(key: String) -> JSONValue? {
        guard case .object(let object) = self else { return nil }
        return object[key]
    }

    var stringValue: String? {
        guard case .string(let value) = self else { return nil }
        return value
    }

    var doubleValue: Double? {
        guard case .number(let value) = self else { return nil }
        return value
    }

    var intValue: Int? { doubleValue.map { Int($0) } }

    var boolValue: Bool? {
        guard case .bool(let value) = self else { return nil }
        return value
    }

    var arrayValue: [JSONValue]? {
        guard case .array(let value) = self else { return nil }
        return value
    }

    var objectValue: [String: JSONValue]? {
        guard case .object(let value) = self else { return nil }
        return value
    }

    var isNull: Bool { self == .null }

    // MARK: Coding

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    static let decoder = JSONDecoder()

    /// One line, no embedded newlines: the framing MCP's stdio transport uses.
    func encodedLine() throws -> Data {
        var data = try Self.encoder.encode(self)
        data.append(0x0A)
        return data
    }

    /// Compact: tool output is read by a model, and pretty-printing roughly doubles its token cost.
    var compactString: String {
        guard let data = try? Self.encoder.encode(self) else { return "null" }
        return String(decoding: data, as: UTF8.self)
    }

    /// Any Encodable value (a node, a style) as JSON.
    static func from<T: Encodable>(_ value: T) throws -> JSONValue {
        try decoder.decode(JSONValue.self, from: JSONEncoder().encode(value))
    }

    /// Decodes a document type from JSON.
    func decode<T: Decodable>(_ type: T.Type) throws -> T {
        try Self.decoder.decode(type, from: Self.encoder.encode(self))
    }
}

nonisolated extension JSONValue: ExpressibleByStringLiteral, ExpressibleByBooleanLiteral,
    ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral,
    ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral, ExpressibleByNilLiteral {
    init(stringLiteral value: String) { self = .string(value) }
    init(booleanLiteral value: Bool) { self = .bool(value) }
    init(integerLiteral value: Int) { self = .number(Double(value)) }
    init(floatLiteral value: Double) { self = .number(value) }
    init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
    init(nilLiteral: ()) { self = .null }
    init(dictionaryLiteral elements: (String, JSONValue)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { _, last in last }))
    }
}

nonisolated extension JSONValue {
    static func optional(_ value: String?) -> JSONValue { value.map { .string($0) } ?? .null }

    /// A number rounded for reading: geometry to 2 places is plenty for a model, and it keeps
    /// floating-point noise (0.30000000000000004) out of the output.
    static func rounded(_ value: Double, places: Double = 1000) -> JSONValue {
        .number((value * places).rounded() / places)
    }

    /// `[String: JSONValue]` without its null entries.
    static func compact(_ pairs: [String: JSONValue]) -> JSONValue {
        .object(pairs.filter { !$0.value.isNull })
    }
}

/// A tool failure the model can read and act on. Returned as a tool result with `isError`.
nonisolated struct AgentError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Typed access to a tool's arguments, with errors the model can act on.
nonisolated struct AgentArguments: Sendable {
    let raw: JSONValue

    init(_ raw: JSONValue) { self.raw = raw }

    func has(_ key: String) -> Bool { raw[key].map { !$0.isNull } ?? false }
    subscript(key: String) -> JSONValue? { raw[key].flatMap { $0.isNull ? nil : $0 } }

    func string(_ key: String) throws -> String {
        guard let value = raw[key]?.stringValue, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AgentError("Missing required string argument \"\(key)\".")
        }
        return value
    }

    func optionalString(_ key: String) -> String? {
        guard let value = raw[key]?.stringValue, !value.isEmpty else { return nil }
        return value
    }

    func double(_ key: String) -> Double? { raw[key]?.doubleValue }
    func int(_ key: String, default value: Int) -> Int { raw[key]?.intValue ?? value }
    func bool(_ key: String, default value: Bool) -> Bool { raw[key]?.boolValue ?? value }

    func array(_ key: String) throws -> [JSONValue] {
        guard let value = raw[key]?.arrayValue, !value.isEmpty else {
            throw AgentError("Missing required array argument \"\(key)\".")
        }
        return value
    }

    func object(_ key: String) -> [String: JSONValue]? { raw[key]?.objectValue }

    /// A list of strings; a single string is accepted as a list of one.
    func strings(_ key: String) -> [String]? {
        if let s = raw[key]?.stringValue { return [s] }
        return raw[key]?.arrayValue?.compactMap(\.stringValue)
    }
}
