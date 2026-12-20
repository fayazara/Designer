import Foundation

/// A decoded Kiwi value. Figma's file format is a Kiwi message whose schema ships in the file,
/// so values are decoded dynamically rather than into generated types.
nonisolated enum KiwiValue: Sendable {
    case bool(Bool)
    case int(Int64)
    case float(Double)
    case string(String)
    case bytes(Data)
    case array([KiwiValue])
    case object([String: KiwiValue])
    /// An enum value by name.
    case enumCase(String)

    subscript(key: String) -> KiwiValue? {
        if case .object(let o) = self { return o[key] }
        return nil
    }

    var object: [String: KiwiValue]? { if case .object(let o) = self { return o }; return nil }
    var array: [KiwiValue] { if case .array(let a) = self { return a }; return [] }
    var string: String? {
        switch self {
        case .string(let s), .enumCase(let s): return s
        default: return nil
        }
    }
    var double: Double? {
        switch self {
        case .float(let d): return d
        case .int(let i): return Double(i)
        default: return nil
        }
    }
    var int: Int? {
        switch self {
        case .int(let i): return Int(i)
        case .float(let d): return Int(exactly: d.rounded(.towardZero))
        default: return nil
        }
    }
    var bool: Bool? { if case .bool(let b) = self { return b }; return nil }
    var data: Data? { if case .bytes(let d) = self { return d }; return nil }
}

/// A Kiwi schema read from its binary encoding, with a decoder for messages written with it.
nonisolated struct KiwiSchema {
    enum Kind: UInt8 { case enumeration = 0, structure = 1, message = 2 }

    struct Field {
        var name: String
        /// Negative for built-in types, otherwise an index into `definitions`.
        var type: Int
        var isArray: Bool
        var value: Int
    }

    struct Definition {
        var name: String
        var kind: Kind
        var fields: [Field]
        /// Message fields by tag, enum names by value.
        var byValue: [Int: Int] = [:]
    }

    struct DecodeError: LocalizedError, CustomStringConvertible {
        var errorDescription: String? { "Could not decode the Figma document. " + description }
        var description: String
    }

    var definitions: [Definition] = []

    init(_ data: Data) throws {
        var r = KiwiReader([UInt8](data))
        let count = try r.varUInt()
        for _ in 0..<count {
            let name = try r.string()
            guard let kind = Kind(rawValue: try r.byte()) else { throw DecodeError(description: "Bad Kiwi definition kind") }
            let fieldCount = try r.varUInt()
            var fields: [Field] = []
            for _ in 0..<fieldCount {
                let fname = try r.string()
                let type = try r.varInt()
                let isArray = try r.byte() != 0
                let value = try r.varUInt()
                fields.append(Field(name: fname, type: Int(type), isArray: isArray, value: Int(value)))
            }
            var d = Definition(name: name, kind: kind, fields: fields)
            for (i, f) in fields.enumerated() { d.byValue[f.value] = i }
            definitions.append(d)
        }
        for d in definitions {
            for f in d.fields where f.type >= definitions.count { throw DecodeError(description: "Bad Kiwi field type in \(d.name)") }
        }
    }

    func decode(_ data: Data, root: String) throws -> KiwiValue {
        guard let index = definitions.firstIndex(where: { $0.name == root }) else { throw DecodeError(description: "No \(root) in schema") }
        var r = KiwiReader([UInt8](data))
        return try decode(&r, index, depth: 0)
    }

    private func decode(_ r: inout KiwiReader, _ index: Int, depth: Int) throws -> KiwiValue {
        guard depth < 256 else { throw DecodeError(description: "Kiwi nesting too deep") }
        let d = definitions[index]
        switch d.kind {
        case .enumeration:
            let v = Int(try r.varUInt())
            if let i = d.byValue[v] { return .enumCase(d.fields[i].name) }
            return .int(Int64(v))
        case .structure:
            var o: [String: KiwiValue] = [:]
            o.reserveCapacity(d.fields.count)
            for f in d.fields { o[f.name] = try field(&r, f, depth: depth) }
            return .object(o)
        case .message:
            var o: [String: KiwiValue] = [:]
            while true {
                let tag = Int(try r.varUInt())
                if tag == 0 { break }
                guard let i = d.byValue[tag] else { throw DecodeError(description: "Unknown field \(tag) in \(d.name)") }
                let f = d.fields[i]
                o[f.name] = try field(&r, f, depth: depth)
            }
            return .object(o)
        }
    }

    private func field(_ r: inout KiwiReader, _ f: Field, depth: Int) throws -> KiwiValue {
        if f.isArray {
            let n = Int(try r.varUInt())
            if f.type == -2 { return .bytes(Data(try r.bytes(n))) }
            guard n <= r.remaining else { throw DecodeError(description: "Kiwi array longer than the data") }
            var a: [KiwiValue] = []
            a.reserveCapacity(n)
            for _ in 0..<n { a.append(try single(&r, f.type, depth: depth)) }
            return .array(a)
        }
        return try single(&r, f.type, depth: depth)
    }

    private func single(_ r: inout KiwiReader, _ type: Int, depth: Int) throws -> KiwiValue {
        switch type {
        case -1: return .bool(try r.byte() != 0)
        case -2: return .int(Int64(try r.byte()))
        case -3: return .int(Int64(try r.varInt()))
        case -4: return .int(Int64(try r.varUInt()))
        case -5: return .float(Double(try r.float()))
        case -6: return .string(try r.string())
        case -7: return .int(try r.varInt64())
        case -8: return .int(Int64(bitPattern: try r.varUInt64()))
        default:
            guard type >= 0 else { throw DecodeError(description: "Unknown Kiwi type \(type)") }
            return try decode(&r, type, depth: depth + 1)
        }
    }
}

nonisolated struct KiwiReader {
    let b: [UInt8]
    var i = 0

    init(_ b: [UInt8]) { self.b = b }

    var remaining: Int { b.count - i }

    private var eof: KiwiSchema.DecodeError { KiwiSchema.DecodeError(description: "Unexpected end of Kiwi data") }

    mutating func byte() throws -> UInt8 {
        guard i < b.count else { throw eof }
        defer { i += 1 }
        return b[i]
    }

    mutating func bytes(_ n: Int) throws -> ArraySlice<UInt8> {
        guard n >= 0, i + n <= b.count else { throw eof }
        defer { i += n }
        return b[i..<i + n]
    }

    mutating func varUInt() throws -> UInt32 {
        var v: UInt32 = 0, shift: UInt32 = 0
        while true {
            let c = try byte()
            if shift == 28 && c > 15 { throw KiwiSchema.DecodeError(description: "Invalid 32-bit integer") }
            v |= UInt32(c & 127) << shift
            shift += 7
            if c & 128 == 0 || shift >= 35 { return v }
        }
    }

    mutating func varInt() throws -> Int32 {
        let v = try varUInt()
        return Int32(bitPattern: (v >> 1) ^ (0 &- (v & 1)))
    }

    mutating func varUInt64() throws -> UInt64 {
        var v: UInt64 = 0, shift: UInt64 = 0
        while true {
            let c = try byte()
            if shift == 56 { v |= UInt64(c) << 56; return v }
            v |= UInt64(c & 127) << shift
            shift += 7
            if c & 128 == 0 { return v }
        }
    }

    mutating func varInt64() throws -> Int64 {
        let v = try varUInt64()
        return Int64(bitPattern: (v >> 1) ^ (0 &- (v & 1)))
    }

    /// Kiwi floats: a zero byte for 0, otherwise four bytes with the exponent rotated to the front.
    mutating func float() throws -> Float {
        guard i < b.count else { throw eof }
        if b[i] == 0 { i += 1; return 0 }
        guard i + 4 <= b.count else { throw eof }
        var bits = UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24
        i += 4
        bits = (bits << 23) | (bits >> 9)
        return Float(bitPattern: bits)
    }

    mutating func string() throws -> String {
        guard let end = b[i...].firstIndex(of: 0) else { throw eof }
        defer { i = end + 1 }
        return String(decoding: b[i..<end], as: UTF8.self)
    }
}
