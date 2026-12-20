import Foundation

/// A `.fig` file as Figma saves it (File ▸ Save local copy): a ZIP holding `canvas.fig` (the
/// document), `images/<sha1>` (every picture by hash) and `meta.json`. Older files are the bare
/// `canvas.fig` without the ZIP.
///
/// `canvas.fig` is "fig-kiwi", a little-endian version number, then length-prefixed chunks: the
/// Kiwi schema and the encoded message, each deflate- or zstd-compressed.
nonisolated struct FigFile {
    struct ReadError: Error, LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    /// The root `Message`: `nodeChanges` (every node, flat) and `blobs` (geometry buffers).
    var message: KiwiValue
    /// Picture bytes by lowercase hex SHA-1, as paints refer to them (tests, and bare files).
    var images: [String: Data]
    /// Pictures still inside the ZIP, read when a paint first asks for one: big files carry
    /// hundreds of megabytes of pictures, many of them unused.
    private var zip: ZipArchive?
    private var imageEntries: [String: ZipArchive.Entry] = [:]
    var version: UInt32

    /// The picture with this lowercase hex SHA-1.
    func image(_ hash: String) -> Data? {
        if let bytes = images[hash] { return bytes }
        guard let zip, let e = imageEntries[hash] else { return nil }
        return try? zip.contents(of: e)
    }

    /// An already-decoded message (tests build these by hand).
    init(message: KiwiValue, images: [String: Data] = [:]) {
        self.message = message
        self.images = images
        version = 0
    }

    init(data: Data) throws {
        var canvas = data
        images = [:]
        if data.starts(with: [0x50, 0x4B, 0x03, 0x04]) {
            let zip = try ZipArchive(data)
            guard let entry = zip.entries.first(where: { $0.name == "canvas.fig" }) else {
                throw ReadError(message: "This ZIP has no Figma document in it.")
            }
            canvas = try zip.contents(of: entry)
            for e in zip.entries where e.name.hasPrefix("images/") {
                let hash = String(e.name.dropFirst("images/".count)).lowercased()
                if !hash.isEmpty { imageEntries[hash] = e }
            }
            self.zip = zip
        }
        let bytes = canvas.startIndex == 0 ? canvas : Data(canvas)
        let header = Array("fig-kiwi".utf8)
        guard bytes.count > 12, Array(bytes[0..<8]) == header else {
            if bytes.starts(with: Array("fig-jam.".utf8)) || bytes.starts(with: Array("fig-deck".utf8)) {
                throw ReadError(message: "FigJam and Slides files can't be imported, only Figma design files.")
            }
            throw ReadError(message: "This isn't a Figma file Designer can read.")
        }
        version = UInt32(bytes[8]) | UInt32(bytes[9]) << 8 | UInt32(bytes[10]) << 16 | UInt32(bytes[11]) << 24
        var chunks: [Data] = []
        var p = 12
        while p + 4 <= bytes.count {
            let n = Int(UInt32(bytes[p]) | UInt32(bytes[p + 1]) << 8 | UInt32(bytes[p + 2]) << 16 | UInt32(bytes[p + 3]) << 24)
            p += 4
            guard n >= 0, p + n <= bytes.count else { throw ReadError(message: "This Figma file is damaged.") }
            if chunks.count < 2 { chunks.append(bytes[p..<p + n]) }
            p += n
        }
        guard chunks.count >= 2 else { throw ReadError(message: "This Figma file is damaged.") }
        let schema = try KiwiSchema(try Self.inflate(chunks[0]))
        message = try schema.decode(try Self.inflate(chunks[1]), root: "Message")
    }

    /// A chunk's bytes: zstd (newer files) or raw deflate (older ones).
    static func inflate(_ chunk: Data) throws -> Data {
        if Zstd.isZstd(chunk) { return try Zstd.decompress(chunk) }
        guard let out = try? (chunk as NSData).decompressed(using: .zlib) as Data else {
            throw ReadError(message: "Part of this Figma file couldn't be decompressed.")
        }
        return out
    }
}

/// Just enough ZIP to read a `.fig`: stored and deflated entries from the central directory.
nonisolated struct ZipArchive {
    struct Entry {
        var name: String
        var method: Int
        var compressedSize: Int
        var size: Int
        var localOffset: Int
    }

    /// The archive's bytes, unchanged (often memory-mapped), so a big file isn't copied.
    let data: Data
    var entries: [Entry] = []

    init(_ data: Data) throws {
        // A contiguous zero-based copy-free view; slices of a larger Data keep their indices.
        self.data = data.startIndex == 0 ? data : Data(data)
        let b = self.data
        func u16(_ i: Int) -> Int { Int(b[i]) | Int(b[i + 1]) << 8 }
        func u32(_ i: Int) -> Int { u16(i) | u16(i + 2) << 16 }
        // The end-of-central-directory record sits in the last 64 KB (after an optional comment).
        var eocd = -1
        var i = b.count - 22
        let floor = max(0, b.count - 22 - 65_535)
        while i >= floor {
            if b[i] == 0x50, b[i + 1] == 0x4B, b[i + 2] == 0x05, b[i + 3] == 0x06, i + 22 + u16(i + 20) == b.count { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw FigFile.ReadError(message: "This file is not a readable ZIP archive.") }
        let count = u16(eocd + 10)
        var p = u32(eocd + 16)
        guard p + u32(eocd + 12) <= eocd, u16(eocd + 8) == count else {
            throw FigFile.ReadError(message: "This ZIP directory is incomplete or unsupported.")
        }
        for _ in 0..<count {
            guard p + 46 <= b.count, u32(p) == 0x0201_4B50 else { throw FigFile.ReadError(message: "This ZIP archive is damaged.") }
            let method = u16(p + 10)
            let csize = u32(p + 20), size = u32(p + 24)
            let nameLen = u16(p + 28), extraLen = u16(p + 30), commentLen = u16(p + 32)
            let offset = u32(p + 42)
            guard p + 46 + nameLen + extraLen + commentLen <= eocd else { throw FigFile.ReadError(message: "This ZIP archive is damaged.") }
            let name = String(decoding: b[p + 46..<p + 46 + nameLen], as: UTF8.self)
            entries.append(Entry(name: name, method: method, compressedSize: csize, size: size, localOffset: offset))
            p += 46 + nameLen + extraLen + commentLen
        }
    }

    func contents(of e: Entry) throws -> Data {
        let b = data
        let p = e.localOffset
        guard p + 30 <= b.count, b[p..<p + 4].elementsEqual([0x50, 0x4B, 0x03, 0x04]),
              b[p + 6] & 1 == 0, (Int(b[p + 8]) | Int(b[p + 9]) << 8) == e.method else { throw FigFile.ReadError(message: "This ZIP archive is damaged.") }
        let nameLen = Int(b[p + 26]) | Int(b[p + 27]) << 8, extraLen = Int(b[p + 28]) | Int(b[p + 29]) << 8
        let start = p + 30 + nameLen + extraLen
        guard start + e.compressedSize <= b.count else { throw FigFile.ReadError(message: "This ZIP archive is damaged.") }
        let raw = b.subdata(in: start..<start + e.compressedSize)
        let contents: Data
        switch e.method {
        case 0: contents = raw
        case 8:
            guard let out = try? (raw as NSData).decompressed(using: .zlib) as Data else {
                throw FigFile.ReadError(message: "\(e.name) couldn't be decompressed.")
            }
            contents = out
        default:
            throw FigFile.ReadError(message: "\(e.name) uses an unsupported ZIP compression.")
        }
        guard contents.count == e.size else { throw FigFile.ReadError(message: "The size of \(e.name) is incorrect.") }
        return contents
    }
}
