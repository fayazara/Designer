import Foundation

/// A Zstandard decoder (RFC 8878), enough to read the payload of a Figma file. Apple's
/// Compression framework has no zstd, and a few hundred lines of Swift beat shipping a C library.
///
/// Supports every block and literals type, FSE / RLE / predefined / repeat sequence tables,
/// repeat offsets, multiple frames and skippable frames. Dictionaries are not supported (Figma
/// doesn't use them) and checksums are skipped rather than verified.
nonisolated enum Zstd {
    struct DecodeError: LocalizedError, CustomStringConvertible {
        var errorDescription: String? { "Could not read compressed Figma data. " + description }
        var description: String
        init(_ d: String) { description = d }
    }

    static let magic: [UInt8] = [0x28, 0xB5, 0x2F, 0xFD]

    static func isZstd(_ data: Data) -> Bool { data.count >= 4 && Array(data.prefix(4)) == magic }

    static func decompress(_ data: Data) throws -> Data {
        let src = [UInt8](data)
        var out: [UInt8] = []
        var pos = 0
        while pos + 4 <= src.count {
            let m = UInt32(src[pos]) | UInt32(src[pos + 1]) << 8 | UInt32(src[pos + 2]) << 16 | UInt32(src[pos + 3]) << 24
            if m & 0xFFFF_FFF0 == 0x184D_2A50 {
                // Skippable frame.
                guard pos + 8 <= src.count else { throw DecodeError("Truncated skippable frame") }
                let size = Int(UInt32(src[pos + 4]) | UInt32(src[pos + 5]) << 8 | UInt32(src[pos + 6]) << 16 | UInt32(src[pos + 7]) << 24)
                guard size <= src.count - pos - 8 else { throw DecodeError("Incomplete skippable frame") }
                pos += 8 + size
                continue
            }
            guard m == 0xFD2F_B528 else { throw DecodeError("Not a zstd frame") }
            var frame = FrameDecoder(src: src, pos: pos + 4)
            try frame.decode(into: &out)
            pos = frame.pos
        }
        guard pos > 0, pos == src.count else { throw DecodeError("Incomplete frame") }
        return Data(out)
    }
}

// MARK: - Bit readers

/// A zstd backward bit stream: written forwards, read from the last bit towards the first. The
/// highest set bit of the last byte marks where the stream starts.
nonisolated private struct BackwardBits {
    let bytes: UnsafeBufferPointer<UInt8>
    let base: Int
    let count: Int
    /// Bits not yet read lie at positions 0 ..< position (bit i is bit i%8 of byte i/8). It may go
    /// negative: bits before the stream's start read as zero, and that is how overflow shows.
    var position: Int

    init(_ bytes: UnsafeBufferPointer<UInt8>, start: Int, count: Int) throws {
        guard count > 0, start >= 0, start + count <= bytes.count else { throw Zstd.DecodeError("Incomplete bit stream") }
        self.bytes = bytes; base = start; self.count = count
        let last = bytes[start + count - 1]
        guard last != 0 else { throw Zstd.DecodeError("Bit stream without end marker") }
        position = (count - 1) * 8 + (7 - last.leadingZeroBitCount)
    }

    /// `n` bits (≤ 56) starting at bit `p`, the bit at `p` the least significant.
    @inline(__always) private func extract(_ p: Int, _ n: Int) -> UInt64 {
        if n == 0 { return 0 }
        if p < 0 {
            let m = n + p
            return m > 0 ? extract(0, m) << UInt64(-p) : 0
        }
        let byte = p >> 3, shift = p & 7
        var v: UInt64 = 0
        if byte + 8 <= count {
            v = UInt64(littleEndian: UnsafeRawBufferPointer(bytes).loadUnaligned(fromByteOffset: base + byte, as: UInt64.self))
        } else {
            var i = count - 1
            while i >= byte { v = v << 8 | UInt64(bytes[base + i]); i -= 1 }
        }
        return (v >> UInt64(shift)) & ((1 << UInt64(n)) - 1)
    }

    @inline(__always) mutating func read(_ n: Int) -> Int {
        guard n > 0 else { return 0 }
        position -= n
        return Int(extract(position, n))
    }

    @inline(__always) func peek(_ n: Int) -> Int { Int(extract(position - n, n)) }
    @inline(__always) mutating func skip(_ n: Int) { position -= n }
    var overflowed: Bool { position < 0 }
    var isFinished: Bool { position == 0 }
}

// MARK: - FSE

nonisolated private struct FSETable {
    var symbol: [UInt8]
    var nbBits: [UInt8]
    var baseline: [UInt16]
    var accuracyLog: Int

    /// Builds the decoding table from normalised counts (-1 is a "less than one" probability).
    init(counts: [Int], accuracyLog: Int) throws {
        let size = 1 << accuracyLog
        self.accuracyLog = accuracyLog
        symbol = [UInt8](repeating: 0, count: size)
        nbBits = [UInt8](repeating: 0, count: size)
        baseline = [UInt16](repeating: 0, count: size)
        var next = [Int](repeating: 0, count: counts.count)
        var high = size - 1
        for (s, c) in counts.enumerated() {
            if c == -1 {
                symbol[high] = UInt8(s); high -= 1
                next[s] = 1
            } else {
                next[s] = c
            }
        }
        let step = (size >> 1) + (size >> 3) + 3, mask = size - 1
        var p = 0
        for (s, c) in counts.enumerated() where c > 0 {
            for _ in 0..<c {
                symbol[p] = UInt8(s)
                repeat { p = (p + step) & mask } while p > high
            }
        }
        guard p == 0 else { throw Zstd.DecodeError("Bad FSE distribution") }
        for u in 0..<size {
            let s = Int(symbol[u])
            let n = next[s]; next[s] += 1
            let bits = accuracyLog - (Int.bitWidth - 1 - n.leadingZeroBitCount)
            nbBits[u] = UInt8(bits)
            baseline[u] = UInt16((n << bits) - size)
        }
    }

    /// One repeated symbol (RLE mode).
    init(rle s: UInt8) {
        symbol = [s]; nbBits = [0]; baseline = [0]; accuracyLog = 0
    }

    /// Reads a table description from `src[pos...]`, returning the table and the bytes it used.
    static func read(_ src: UnsafeBufferPointer<UInt8>, at pos: Int, end: Int, maxSymbol: Int, maxLog: Int) throws -> (FSETable, Int) {
        var bitPos = 0
        func peek(_ n: Int) -> Int {
            var v = 0
            for i in 0..<n {
                let b = bitPos + i, byte = pos + (b >> 3)
                if byte < end, src[byte] >> UInt8(b & 7) & 1 == 1 { v |= 1 << i }
            }
            return v
        }
        let log = peek(4) + 5
        bitPos += 4
        guard log <= maxLog else { throw Zstd.DecodeError("FSE accuracy too high") }
        var remaining = (1 << log) + 1
        var threshold = 1 << log
        var nbBits = log + 1
        var counts: [Int] = []
        var previous0 = false
        while remaining > 1 && counts.count <= maxSymbol {
            if previous0 {
                var n0 = counts.count
                while peek(16) == 0xFFFF { n0 += 24; bitPos += 16 }
                while peek(2) == 3 { n0 += 3; bitPos += 2 }
                n0 += peek(2); bitPos += 2
                guard n0 <= maxSymbol else { throw Zstd.DecodeError("Bad FSE symbol count") }
                while counts.count < n0 { counts.append(0) }
                guard counts.count <= maxSymbol else { break }
            }
            let maxV = (2 * threshold - 1) - remaining
            var count: Int
            let low = peek(nbBits - 1)
            if low < maxV {
                count = low; bitPos += nbBits - 1
            } else {
                count = peek(nbBits)
                if count >= threshold { count -= maxV }
                bitPos += nbBits
            }
            count -= 1
            remaining -= abs(count)
            counts.append(count)
            previous0 = count == 0
            guard remaining >= 1, bitPos <= (end - pos) * 8 else { throw Zstd.DecodeError("Invalid FSE counts") }
            while remaining < threshold { nbBits -= 1; threshold >>= 1 }
        }
        guard remaining == 1 else { throw Zstd.DecodeError("Bad FSE counts") }
        return (try FSETable(counts: counts, accuracyLog: log), (bitPos + 7) >> 3)
    }
}

nonisolated private struct FSEState {
    var state: Int
    init(_ table: FSETable, _ bits: inout BackwardBits) { state = bits.read(table.accuracyLog) }
    @inline(__always) func symbol(_ t: FSETable) -> Int { Int(t.symbol[state]) }
    @inline(__always) mutating func update(_ t: FSETable, _ bits: inout BackwardBits) {
        state = Int(t.baseline[state]) + bits.read(Int(t.nbBits[state]))
    }
}

// MARK: - Huffman

nonisolated private struct HuffmanTable {
    var symbol: [UInt8]
    var nbBits: [UInt8]
    var maxBits: Int

    /// Reads a Huffman tree description; returns the table and the bytes used.
    static func read(_ src: UnsafeBufferPointer<UInt8>, at pos: Int, end: Int) throws -> (HuffmanTable, Int) {
        guard pos < end else { throw Zstd.DecodeError("Missing Huffman header") }
        let header = Int(src[pos])
        var weights: [Int] = []
        var used: Int
        if header >= 128 {
            let n = header - 127
            used = 1 + (n + 1) / 2
            guard pos + used <= end else { throw Zstd.DecodeError("Truncated Huffman weights") }
            for i in 0..<n {
                let b = Int(src[pos + 1 + i / 2])
                weights.append(i % 2 == 0 ? b >> 4 : b & 15)
            }
        } else {
            used = 1 + header
            guard pos + used <= end else { throw Zstd.DecodeError("Truncated Huffman weights") }
            let (table, tableBytes) = try FSETable.read(src, at: pos + 1, end: pos + 1 + header, maxSymbol: 255, maxLog: 6)
            var bits = try BackwardBits(src, start: pos + 1 + tableBytes, count: header - tableBytes)
            var s1 = FSEState(table, &bits), s2 = FSEState(table, &bits)
            while weights.count < 255 {
                weights.append(s1.symbol(table)); s1.update(table, &bits)
                if bits.overflowed { weights.append(s2.symbol(table)); break }
                weights.append(s2.symbol(table)); s2.update(table, &bits)
                if bits.overflowed { weights.append(s1.symbol(table)); break }
            }
        }
        // The last weight is implied: the total must reach the next power of two.
        guard weights.count < 256, weights.allSatisfy({ $0 <= 11 }) else { throw Zstd.DecodeError("Bad Huffman weights") }
        var total = 0
        for w in weights where w > 0 { total += 1 << (w - 1) }
        guard total > 0 else { throw Zstd.DecodeError("Empty Huffman tree") }
        let maxBits = Int.bitWidth - total.leadingZeroBitCount
        let rest = (1 << maxBits) - total
        guard rest > 0, rest & (rest - 1) == 0, maxBits <= 11 else { throw Zstd.DecodeError("Bad Huffman weights") }
        weights.append(Int.bitWidth - rest.leadingZeroBitCount)
        // Fill the lookup table: longest codes (lowest weights) first, in symbol order.
        var rankStart = [Int](repeating: 0, count: maxBits + 2)
        var counts = [Int](repeating: 0, count: maxBits + 2)
        for w in weights where w > 0 { counts[w] += 1 }
        var next = 0
        for w in 1...maxBits + 1 where w < counts.count {
            rankStart[w] = next
            next += counts[w] << (w - 1)
        }
        let size = 1 << maxBits
        var symbol = [UInt8](repeating: 0, count: size)
        var nbBits = [UInt8](repeating: 0, count: size)
        for (s, w) in weights.enumerated() where w > 0 {
            let len = 1 << (w - 1)
            let start = rankStart[w]
            for i in start..<min(start + len, size) {
                symbol[i] = UInt8(s)
                nbBits[i] = UInt8(maxBits + 1 - w)
            }
            rankStart[w] += len
        }
        return (HuffmanTable(symbol: symbol, nbBits: nbBits, maxBits: maxBits), used)
    }

    func decodeStream(_ src: UnsafeBufferPointer<UInt8>, start: Int, count: Int, regenerated: Int, into out: inout [UInt8]) throws {
        var bits = try BackwardBits(src, start: start, count: count)
        for _ in 0..<regenerated {
            let v = bits.peek(maxBits)
            out.append(symbol[v])
            bits.skip(Int(nbBits[v]))
        }
        guard bits.position == 0 else { throw Zstd.DecodeError("Huffman stream size mismatch") }
    }
}

// MARK: - Frames

nonisolated private let llBase: [Int] = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 18, 20, 22, 24, 28, 32, 40,
                                         48, 64, 128, 256, 512, 1024, 2048, 4096, 8192, 16384, 32768, 65536]
nonisolated private let llBits: [Int] = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 3, 3,
                                         4, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16]
nonisolated private let mlBase: [Int] = Array(3...34) + [35, 37, 39, 41, 43, 47, 51, 59, 67, 83, 99, 131, 259, 515, 1027, 2051,
                                                         4099, 8195, 16387, 32771, 65539]
nonisolated private let mlBits: [Int] = [Int](repeating: 0, count: 32) + [1, 1, 1, 1, 2, 2, 3, 3, 4, 4, 5, 7, 8, 9, 10, 11,
                                                                          12, 13, 14, 15, 16]
nonisolated private let llDefault = [4, 3, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 1, 1, 1, 2, 2, 2, 2, 2, 2, 2, 2, 2, 3, 2, 1, 1, 1, 1, 1,
                                     -1, -1, -1, -1]
nonisolated private let mlDefault = [1, 4, 3, 2, 2, 2, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
                                     1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, -1, -1, -1, -1, -1, -1, -1]
nonisolated private let ofDefault = [1, 1, 1, 1, 1, 1, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, -1, -1, -1, -1, -1]

nonisolated private struct FrameDecoder {
    let src: [UInt8]
    var pos: Int
    var huffman: HuffmanTable?
    var llTable: FSETable?
    var ofTable: FSETable?
    var mlTable: FSETable?
    var rep = [1, 4, 8]
    var frameStart = 0

    init(src: [UInt8], pos: Int) { self.src = src; self.pos = pos }

    mutating func decode(into out: inout [UInt8]) throws {
        frameStart = out.count
        guard pos < src.count else { throw Zstd.DecodeError("Truncated frame header") }
        let fhd = Int(src[pos]); pos += 1
        let fcsFlag = fhd >> 6, single = (fhd >> 5) & 1 == 1, checksum = (fhd >> 2) & 1 == 1, dictFlag = fhd & 3
        if !single { pos += 1 }
        let dictBytes = [0, 1, 2, 4][dictFlag]
        guard pos + dictBytes <= src.count else { throw Zstd.DecodeError("Incomplete frame header") }
        if dictBytes > 0 {
            var id = 0
            for i in 0..<dictBytes { id |= Int(src[pos + i]) << (8 * i) }
            if id != 0 { throw Zstd.DecodeError("Zstd dictionaries are not supported") }
        }
        pos += dictBytes
        let fcsBytes = fcsFlag == 0 ? (single ? 1 : 0) : [0, 2, 4, 8][fcsFlag]
        guard pos + fcsBytes <= src.count else { throw Zstd.DecodeError("Missing frame size") }
        var contentSize = -1
        if fcsBytes > 0 {
            var v = 0
            for i in 0..<fcsBytes { v |= Int(src[pos + i]) << (8 * i) }
            guard v >= 0 else { throw Zstd.DecodeError("Invalid frame size") }
            contentSize = fcsBytes == 2 ? v + 256 : v
        }
        pos += fcsBytes
        if contentSize > 0 { out.reserveCapacity(out.count + min(contentSize, 64 * 1024 * 1024)) }
        while true {
            guard pos + 3 <= src.count else { throw Zstd.DecodeError("Truncated block header") }
            let h = Int(src[pos]) | Int(src[pos + 1]) << 8 | Int(src[pos + 2]) << 16
            pos += 3
            let last = h & 1 == 1, type = (h >> 1) & 3, size = h >> 3
            guard size <= 131072 else { throw Zstd.DecodeError("Invalid block size") }
            switch type {
            case 0:
                guard pos + size <= src.count else { throw Zstd.DecodeError("Truncated raw block") }
                out.append(contentsOf: src[pos..<pos + size]); pos += size
            case 1:
                guard pos < src.count else { throw Zstd.DecodeError("Truncated RLE block") }
                out.append(contentsOf: repeatElement(src[pos], count: size)); pos += 1
            case 2:
                guard pos + size <= src.count else { throw Zstd.DecodeError("Truncated block") }
                try src.withUnsafeBufferPointer { try decodeBlock($0, start: pos, end: pos + size, out: &out) }
                pos += size
            default:
                throw Zstd.DecodeError("Reserved block type")
            }
            if last { break }
        }
        if contentSize >= 0 && out.count - frameStart != contentSize { throw Zstd.DecodeError("Incorrect frame size") }
        if checksum {
            guard pos + 4 <= src.count else { throw Zstd.DecodeError("Missing frame checksum") }
            pos += 4
        }
    }

    private mutating func decodeBlock(_ s: UnsafeBufferPointer<UInt8>, start: Int, end: Int, out: inout [UInt8]) throws {
        var p = start
        let literals = try readLiterals(s, &p, end)
        try readSequences(s, &p, end, literals: literals, out: &out)
    }

    // MARK: Literals

    private mutating func readLiterals(_ s: UnsafeBufferPointer<UInt8>, _ p: inout Int, _ end: Int) throws -> [UInt8] {
        guard p < end else { throw Zstd.DecodeError("Missing literals") }
        let b0 = Int(s[p])
        let type = b0 & 3, sizeFormat = (b0 >> 2) & 3
        if type == 0 || type == 1 {
            let header = [1, 2, 1, 3][sizeFormat]
            guard p + header <= end else { throw Zstd.DecodeError("Incomplete literal header") }
            var size: Int
            switch sizeFormat {
            case 0, 2: size = b0 >> 3; p += 1
            case 1: size = (b0 >> 4) + (Int(s[p + 1]) << 4); p += 2
            default: size = (b0 >> 4) + (Int(s[p + 1]) << 4) + (Int(s[p + 2]) << 12); p += 3
            }
            guard size <= 131072, p < end else { throw Zstd.DecodeError("Invalid literal size") }
            if type == 0 {
                guard p + size <= end else { throw Zstd.DecodeError("Truncated raw literals") }
                let lit = Array(s[p..<p + size]); p += size
                return lit
            }
            let lit = [UInt8](repeating: s[p], count: size); p += 1
            return lit
        }
        // Compressed (2) or treeless (3, reusing the previous tree).
        guard p + [3, 3, 4, 5][sizeFormat] <= end else { throw Zstd.DecodeError("Incomplete compressed literal header") }
        var regen = 0, comp = 0, streams = 4
        func le(_ n: Int) -> Int { var v = 0; for i in 0..<n { v |= Int(s[p + i]) << (8 * i) }; return v }
        switch sizeFormat {
        case 0, 1:
            let v = le(3); regen = (v >> 4) & 0x3FF; comp = (v >> 14) & 0x3FF; p += 3
            if sizeFormat == 0 { streams = 1 }
        case 2:
            let v = le(4); regen = (v >> 4) & 0x3FFF; comp = (v >> 18) & 0x3FFF; p += 4
        default:
            let v = le(5); regen = (v >> 4) & 0x3FFFF; comp = (v >> 22) & 0x3FFFF; p += 5
        }
        guard regen <= 131072, p + comp <= end else { throw Zstd.DecodeError("Truncated literals") }
        var q = p
        let streamEnd = p + comp
        if type == 2 {
            let (table, used) = try HuffmanTable.read(s, at: q, end: streamEnd)
            huffman = table
            q += used
        }
        guard let table = huffman else { throw Zstd.DecodeError("Treeless literals without a tree") }
        var lit: [UInt8] = []
        lit.reserveCapacity(regen)
        if streams == 1 {
            try table.decodeStream(s, start: q, count: streamEnd - q, regenerated: regen, into: &lit)
        } else {
            guard q + 6 <= streamEnd, 3 * ((regen + 3) / 4) <= regen else { throw Zstd.DecodeError("Invalid literal streams") }
            let s1 = Int(s[q]) | Int(s[q + 1]) << 8, s2 = Int(s[q + 2]) | Int(s[q + 3]) << 8, s3 = Int(s[q + 4]) | Int(s[q + 5]) << 8
            q += 6
            let s4 = streamEnd - q - s1 - s2 - s3
            guard s4 > 0 else { throw Zstd.DecodeError("Bad literal stream sizes") }
            let part = (regen + 3) / 4
            var at = q
            for (i, size) in [s1, s2, s3, s4].enumerated() {
                let n = i < 3 ? part : regen - 3 * part
                try table.decodeStream(s, start: at, count: size, regenerated: n, into: &lit)
                at += size
            }
        }
        p = streamEnd
        return lit
    }

    // MARK: Sequences

    private mutating func table(_ mode: Int, _ s: UnsafeBufferPointer<UInt8>, _ p: inout Int, _ end: Int,
                                current: FSETable?, defaults: [Int], defaultLog: Int, maxSymbol: Int, maxLog: Int) throws -> FSETable {
        switch mode {
        case 0: return try FSETable(counts: defaults, accuracyLog: defaultLog)
        case 1:
            guard p < end else { throw Zstd.DecodeError("Truncated RLE table") }
            let t = FSETable(rle: s[p]); p += 1
            return t
        case 2:
            let (t, used) = try FSETable.read(s, at: p, end: end, maxSymbol: maxSymbol, maxLog: maxLog)
            p += used
            return t
        default:
            guard let current else { throw Zstd.DecodeError("Repeat table without a previous one") }
            return current
        }
    }

    private mutating func readSequences(_ s: UnsafeBufferPointer<UInt8>, _ p: inout Int, _ end: Int, literals: [UInt8], out: inout [UInt8]) throws {
        guard p < end else { throw Zstd.DecodeError("Missing sequences header") }
        var count = Int(s[p]); p += 1
        if count >= 128 {
            guard p + (count == 255 ? 2 : 1) <= end else { throw Zstd.DecodeError("Incomplete sequence count") }
            if count < 255 { count = ((count - 128) << 8) + Int(s[p]); p += 1 }
            else { count = Int(s[p]) + (Int(s[p + 1]) << 8) + 0x7F00; p += 2 }
        }
        if count == 0 {
            out.append(contentsOf: literals)
            return
        }
        guard p < end else { throw Zstd.DecodeError("Missing sequence modes") }
        let modes = Int(s[p]); p += 1
        let ll = try table(modes >> 6, s, &p, end, current: llTable, defaults: llDefault, defaultLog: 6, maxSymbol: 35, maxLog: 9)
        let of = try table((modes >> 4) & 3, s, &p, end, current: ofTable, defaults: ofDefault, defaultLog: 5, maxSymbol: 31, maxLog: 8)
        let ml = try table((modes >> 2) & 3, s, &p, end, current: mlTable, defaults: mlDefault, defaultLog: 6, maxSymbol: 52, maxLog: 9)
        llTable = ll; ofTable = of; mlTable = ml

        var bits = try BackwardBits(s, start: p, count: end - p)
        var llState = FSEState(ll, &bits), ofState = FSEState(of, &bits), mlState = FSEState(ml, &bits)
        var litPos = 0
        var remaining = 131072 - literals.count
        for i in 0..<count {
            let ofCode = ofState.symbol(of), mlCode = mlState.symbol(ml), llCode = llState.symbol(ll)
            guard llCode < llBase.count, mlCode < mlBase.count, ofCode <= 31 else { throw Zstd.DecodeError("Bad sequence code") }
            let ofValue = (1 << ofCode) + bits.read(ofCode)
            let matchLength = mlBase[mlCode] + bits.read(mlBits[mlCode])
            let literalLength = llBase[llCode] + bits.read(llBits[llCode])

            var offset: Int
            if ofValue > 3 {
                offset = ofValue - 3
                rep[2] = rep[1]
                rep[1] = rep[0]
                rep[0] = offset
            } else {
                let idx = ofValue - 1 + (literalLength == 0 ? 1 : 0)
                if idx == 0 {
                    offset = rep[0]
                } else {
                    offset = idx == 3 ? rep[0] - 1 : rep[idx]
                    if idx > 1 { rep[2] = rep[1] }
                    rep[1] = rep[0]
                    rep[0] = offset
                }
            }

            remaining -= matchLength
            guard remaining >= 0, !bits.overflowed, litPos + literalLength <= literals.count else { throw Zstd.DecodeError("Literal overrun") }
            out.append(contentsOf: literals[litPos..<litPos + literalLength])
            litPos += literalLength
            guard offset > 0, offset <= out.count - frameStart else { throw Zstd.DecodeError("Bad match offset") }
            // Byte by byte: matches may overlap what they write, and appending a slice of `out`
            // to itself would copy the whole buffer.
            var from = out.count - offset
            for _ in 0..<matchLength { out.append(out[from]); from += 1 }

            if i < count - 1 {
                llState.update(ll, &bits)
                mlState.update(ml, &bits)
                ofState.update(of, &bits)
            }
        }
        out.append(contentsOf: literals[litPos...])
    }
}
