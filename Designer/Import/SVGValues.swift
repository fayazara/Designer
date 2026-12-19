import CoreGraphics
import Foundation

/// Parsing of the small value languages SVG uses: numbers, lengths, colours, transforms and
/// CSS declaration lists.
nonisolated enum SVGValues {
    // MARK: Numbers and lengths

    static func numbers(_ s: String) -> [CGFloat] {
        var scanner = NumberScanner(Array(s.utf8))
        var out: [CGFloat] = []
        while let n = scanner.number() { out.append(n) }
        return out
    }

    /// A length in user units. `reference` is what a percentage is a percentage of; `fontSize`
    /// resolves `em` and `ex`. Physical units use CSS's 96 px per inch.
    static func length(_ s: String?, reference: CGFloat = 0, fontSize: CGFloat = 16) -> CGFloat? {
        guard let s else { return nil }
        var scanner = NumberScanner(Array(s.utf8))
        guard let n = scanner.number() else { return nil }
        let unit = String(decoding: Array(s.utf8)[scanner.position...], as: UTF8.self)
            .trimmingCharacters(in: .whitespaces).lowercased()
        switch unit {
        case "", "px": return n
        case "pt": return n * 4 / 3
        case "pc": return n * 16
        case "mm": return n * 96 / 25.4
        case "cm": return n * 96 / 2.54
        case "q": return n * 96 / 101.6
        case "in": return n * 96
        case "em": return n * fontSize
        case "rem": return n * 16
        case "ex": return n * fontSize / 2
        case "%": return n * reference / 100
        default: return nil
        }
    }

    /// A number or a percentage as a fraction ("0.5", "50%").
    static func fraction(_ s: String?) -> Double? {
        guard let s = s?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        if s.hasSuffix("%") { return Double(s.dropLast()).map { $0 / 100 } }
        return Double(s)
    }

    /// A list of lengths ("4 2", "4,2", "1em 2em").
    static func lengthList(_ s: String, reference: CGFloat = 0, fontSize: CGFloat = 16) -> [CGFloat] {
        s.split(whereSeparator: { $0 == "," || $0.isWhitespace }).compactMap { length(String($0), reference: reference, fontSize: fontSize) }
    }

    // MARK: Transforms

    /// Parses a transform list. The list applies right to left: `translate(…) scale(…)` scales first.
    static func transform(_ s: String) -> CGAffineTransform {
        var result = CGAffineTransform.identity
        var rest = Substring(s)
        while let open = rest.firstIndex(of: "("), let close = rest[open...].firstIndex(of: ")") {
            let name = rest[..<open].trimmingCharacters(in: CharacterSet(charactersIn: " ,\n\t\r")).lowercased()
            let v = numbers(String(rest[rest.index(after: open)..<close]))
            var t = CGAffineTransform.identity
            switch name {
            case "matrix" where v.count >= 6: t = CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5])
            case "translate": t = CGAffineTransform(translationX: v.first ?? 0, y: v.count > 1 ? v[1] : 0)
            case "scale": t = CGAffineTransform(scaleX: v.first ?? 1, y: v.count > 1 ? v[1] : (v.first ?? 1))
            case "rotate":
                let r = (v.first ?? 0) * .pi / 180
                if v.count >= 3 {
                    t = CGAffineTransform(translationX: -v[1], y: -v[2]).concatenating(CGAffineTransform(rotationAngle: r))
                        .concatenating(CGAffineTransform(translationX: v[1], y: v[2]))
                } else {
                    t = CGAffineTransform(rotationAngle: r)
                }
            case "skewx": t = CGAffineTransform(a: 1, b: 0, c: tan((v.first ?? 0) * .pi / 180), d: 1, tx: 0, ty: 0)
            case "skewy": t = CGAffineTransform(a: 1, b: tan((v.first ?? 0) * .pi / 180), c: 0, d: 1, tx: 0, ty: 0)
            default: break
            }
            result = t.concatenating(result)
            rest = rest[rest.index(after: close)...]
        }
        return result
    }

    // MARK: CSS declarations

    /// "a: b; c: d !important" → name/value pairs. Splits on `;` outside parentheses and quotes,
    /// so `url(data:image/png;base64,…)` survives.
    static func declarationList(_ s: String) -> [(name: String, value: String, important: Bool)] {
        var out: [(String, String, Bool)] = []
        var parts: [String] = []
        var cur = ""
        var depth = 0
        var quote: Character?
        for ch in s {
            if let q = quote { if ch == q { quote = nil }; cur.append(ch); continue }
            if ch == "\"" || ch == "'" { quote = ch; cur.append(ch); continue }
            if ch == "(" { depth += 1 } else if ch == ")" { depth = max(0, depth - 1) }
            if ch == ";", depth == 0 { parts.append(cur); cur = "" } else { cur.append(ch) }
        }
        parts.append(cur)
        for decl in parts {
            guard let colon = decl.firstIndex(of: ":") else { continue }
            let name = decl[..<colon].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            var value = decl[decl.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
            var important = false
            if let r = value.range(of: "!important", options: .caseInsensitive) {
                important = true
                value.removeSubrange(r)
                value = value.trimmingCharacters(in: .whitespaces)
            }
            guard !name.isEmpty else { continue }
            out.append((name, value, important))
        }
        return out
    }

    static func declarations(_ s: String) -> [String: String] {
        var out: [String: String] = [:]
        for d in declarationList(s) { out[d.name] = d.value }
        return out
    }

    // MARK: Colours

    /// A CSS colour: `#rgb[a]`, `#rrggbb[aa]`, `rgb[a]()`, `hsl[a]()`, a name or `transparent`.
    static func color(_ s: String) -> RGBA? {
        let v = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if v.hasPrefix("#") {
            var hex = String(v.dropFirst())
            if hex.count == 4 { hex = hex.map { "\($0)\($0)" }.joined() }   // #rgba
            return RGBA(hex: hex)
        }
        if v.hasPrefix("rgb") || v.hasPrefix("hsl") {
            let inner = v.drop { $0 != "(" }.dropFirst().prefix { $0 != ")" }
            let parts = inner.split { $0 == "," || $0 == " " || $0 == "/" }.map(String.init)
            guard parts.count >= 3 else { return nil }
            func percent(_ p: String) -> Double? { p.hasSuffix("%") ? Double(p.dropLast()).map { $0 / 100 } : nil }
            let alpha = parts.count > 3 ? (percent(parts[3]) ?? Double(parts[3]) ?? 1) : 1
            if v.hasPrefix("hsl") {
                let hue = Double(parts[0].replacingOccurrences(of: "deg", with: "")) ?? 0
                let (r, g, b) = hsl(h: hue, s: percent(parts[1]) ?? (Double(parts[1]) ?? 0), l: percent(parts[2]) ?? (Double(parts[2]) ?? 0))
                return RGBA(r, g, b, min(max(alpha, 0), 1))
            }
            func channel(_ p: String) -> Double? { percent(p) ?? Double(p).map { $0 / 255 } }
            guard let r = channel(parts[0]), let g = channel(parts[1]), let b = channel(parts[2]) else { return nil }
            return RGBA(min(max(r, 0), 1), min(max(g, 0), 1), min(max(b, 0), 1), min(max(alpha, 0), 1))
        }
        if v == "transparent" { return RGBA(0, 0, 0, 0) }
        return namedColors[v].flatMap { RGBA(hex: $0) }
    }

    private static func hsl(h: Double, s: Double, l: Double) -> (Double, Double, Double) {
        let hue = (h.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) / 360
        let q = l < 0.5 ? l * (1 + s) : l + s - l * s
        let p = 2 * l - q
        func channel(_ t0: Double) -> Double {
            var t = t0
            if t < 0 { t += 1 }
            if t > 1 { t -= 1 }
            if t < 1.0 / 6 { return p + (q - p) * 6 * t }
            if t < 0.5 { return q }
            if t < 2.0 / 3 { return p + (q - p) * (2.0 / 3 - t) * 6 }
            return p
        }
        return s == 0 ? (l, l, l) : (channel(hue + 1.0 / 3), channel(hue), channel(hue - 1.0 / 3))
    }

    private static let namedColors: [String: String] = {
        let table = """
        aliceblue F0F8FF antiquewhite FAEBD7 aqua 00FFFF aquamarine 7FFFD4 azure F0FFFF beige F5F5DC bisque FFE4C4 black 000000 \
        blanchedalmond FFEBCD blue 0000FF blueviolet 8A2BE2 brown A52A2A burlywood DEB887 cadetblue 5F9EA0 chartreuse 7FFF00 \
        chocolate D2691E coral FF7F50 cornflowerblue 6495ED cornsilk FFF8DC crimson DC143C cyan 00FFFF darkblue 00008B \
        darkcyan 008B8B darkgoldenrod B8860B darkgray A9A9A9 darkgreen 006400 darkgrey A9A9A9 darkkhaki BDB76B darkmagenta 8B008B \
        darkolivegreen 556B2F darkorange FF8C00 darkorchid 9932CC darkred 8B0000 darksalmon E9967A darkseagreen 8FBC8F \
        darkslateblue 483D8B darkslategray 2F4F4F darkslategrey 2F4F4F darkturquoise 00CED1 darkviolet 9400D3 deeppink FF1493 \
        deepskyblue 00BFFF dimgray 696969 dimgrey 696969 dodgerblue 1E90FF firebrick B22222 floralwhite FFFAF0 forestgreen 228B22 \
        fuchsia FF00FF gainsboro DCDCDC ghostwhite F8F8FF gold FFD700 goldenrod DAA520 gray 808080 green 008000 greenyellow ADFF2F \
        grey 808080 honeydew F0FFF0 hotpink FF69B4 indianred CD5C5C indigo 4B0082 ivory FFFFF0 khaki F0E68C lavender E6E6FA \
        lavenderblush FFF0F5 lawngreen 7CFC00 lemonchiffon FFFACD lightblue ADD8E6 lightcoral F08080 lightcyan E0FFFF \
        lightgoldenrodyellow FAFAD2 lightgray D3D3D3 lightgreen 90EE90 lightgrey D3D3D3 lightpink FFB6C1 lightsalmon FFA07A \
        lightseagreen 20B2AA lightskyblue 87CEFA lightslategray 778899 lightslategrey 778899 lightsteelblue B0C4DE lightyellow FFFFE0 \
        lime 00FF00 limegreen 32CD32 linen FAF0E6 magenta FF00FF maroon 800000 mediumaquamarine 66CDAA mediumblue 0000CD \
        mediumorchid BA55D3 mediumpurple 9370DB mediumseagreen 3CB371 mediumslateblue 7B68EE mediumspringgreen 00FA9A \
        mediumturquoise 48D1CC mediumvioletred C71585 midnightblue 191970 mintcream F5FFFA mistyrose FFE4E1 moccasin FFE4B5 \
        navajowhite FFDEAD navy 000080 oldlace FDF5E6 olive 808000 olivedrab 6B8E23 orange FFA500 orangered FF4500 orchid DA70D6 \
        palegoldenrod EEE8AA palegreen 98FB98 paleturquoise AFEEEE palevioletred DB7093 papayawhip FFEFD5 peachpuff FFDAB9 peru CD853F \
        pink FFC0CB plum DDA0DD powderblue B0E0E6 purple 800080 rebeccapurple 663399 red FF0000 rosybrown BC8F8F royalblue 4169E1 \
        saddlebrown 8B4513 salmon FA8072 sandybrown F4A460 seagreen 2E8B57 seashell FFF5EE sienna A0522D silver C0C0C0 skyblue 87CEEB \
        slateblue 6A5ACD slategray 708090 slategrey 708090 snow FFFAFA springgreen 00FF7F steelblue 4682B4 tan D2B48C teal 008080 \
        thistle D8BFD8 tomato FF6347 turquoise 40E0D0 violet EE82EE wheat F5DEB3 white FFFFFF whitesmoke F5F5F5 yellow FFFF00 \
        yellowgreen 9ACD32
        """
        let words = table.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        var out: [String: String] = [:]
        var i = 0
        while i + 1 < words.count { out[words[i]] = words[i + 1]; i += 2 }
        return out
    }()

    // MARK: viewBox

    /// The transform that fits a `viewBox` into a viewport of `size`, per `preserveAspectRatio`.
    static func viewBoxTransform(viewBox vb: [CGFloat], size: CGSize, preserveAspectRatio par: String?) -> CGAffineTransform {
        guard vb.count == 4, vb[2] > 0, vb[3] > 0, size.width > 0, size.height > 0 else { return .identity }
        let words = (par ?? "xMidYMid meet").split(whereSeparator: { $0.isWhitespace }).map(String.init).filter { $0 != "defer" }
        let align = words.first ?? "xMidYMid"
        let slice = words.count > 1 && words[1] == "slice"
        if align == "none" {
            let sx = size.width / vb[2], sy = size.height / vb[3]
            return CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: -vb[0] * sx, ty: -vb[1] * sy)
        }
        let sx = size.width / vb[2], sy = size.height / vb[3]
        let s = slice ? max(sx, sy) : min(sx, sy)
        let fx: CGFloat = align.contains("xMin") ? 0 : align.contains("xMax") ? 1 : 0.5
        let fy: CGFloat = align.contains("YMin") ? 0 : align.contains("YMax") ? 1 : 0.5
        let tx = (size.width - vb[2] * s) * fx - vb[0] * s
        let ty = (size.height - vb[3] * s) * fy - vb[1] * s
        return CGAffineTransform(a: s, b: 0, c: 0, d: s, tx: tx, ty: ty)
    }
}

/// Scans SVG number lists: "1-2", ".5.5", "1e-3", commas and whitespace all separate.
nonisolated struct NumberScanner {
    private let bytes: [UInt8]
    private var i = 0

    init(_ bytes: [UInt8]) { self.bytes = bytes }

    private static let commands: [Bool] = {
        var t = [Bool](repeating: false, count: 256)
        for c in "MmZzLlHhVvCcSsQqTtAa".utf8 { t[Int(c)] = true }
        return t
    }()

    static func isCommand(_ c: UInt8) -> Bool { commands[Int(c)] }

    var position: Int { i }
    func peek() -> UInt8? { i < bytes.count ? bytes[i] : nil }
    mutating func advance() { i += 1 }

    mutating func skipSeparators() {
        while i < bytes.count, bytes[i] == 32 || bytes[i] == 44 || bytes[i] == 9 || bytes[i] == 10 || bytes[i] == 13 { i += 1 }
    }

    /// Arc flags may be packed with no separator ("a1 1 0 01 5 5").
    mutating func flag() -> Bool? {
        skipSeparators()
        guard let c = peek(), c == 48 || c == 49 else { return nil }
        i += 1
        return c == 49
    }

    private static let powers: [Double] = (0...22).map { pow(10, Double($0)) }

    mutating func number() -> CGFloat? {
        skipSeparators()
        let begin = i
        var negative = false
        if i < bytes.count, bytes[i] == 43 || bytes[i] == 45 { negative = bytes[i] == 45; i += 1 }   // + -
        var mantissa: UInt64 = 0
        var digits = 0, significant = 0, fractionDigits = 0
        var dot = false
        var exact = true
        while i < bytes.count {
            let c = bytes[i]
            if c >= 48 && c <= 57 {
                digits += 1
                if significant < 19 {
                    mantissa = mantissa &* 10 &+ UInt64(c - 48)
                    if mantissa != 0 { significant += 1 }
                    if dot { fractionDigits += 1 }
                } else {
                    exact = false
                    if !dot { fractionDigits -= 1 }
                }
                i += 1
            } else if c == 46 && !dot { dot = true; i += 1 }
            else { break }
        }
        guard digits > 0 else { i = begin; return nil }
        var exponent = 0
        if i < bytes.count, bytes[i] == 101 || bytes[i] == 69 {   // e E
            var j = i + 1
            var expNegative = false
            if j < bytes.count, bytes[j] == 43 || bytes[j] == 45 { expNegative = bytes[j] == 45; j += 1 }
            if j < bytes.count, bytes[j] >= 48 && bytes[j] <= 57 {
                var e = 0
                while j < bytes.count, bytes[j] >= 48 && bytes[j] <= 57 { e = min(e * 10 + Int(bytes[j] - 48), 10_000); j += 1 }
                exponent = expNegative ? -e : e
                i = j
            }
        }
        let scale = exponent - fractionDigits
        // Up to 15 significant digits and a power of ten that is exact in a double: one rounding.
        if exact, significant <= 15, scale >= -22, scale <= 22 {
            let m = Double(mantissa)
            let v = scale >= 0 ? m * Self.powers[scale] : m / Self.powers[-scale]
            return CGFloat(negative ? -v : v)
        }
        return Double(String(decoding: bytes[begin..<i], as: UTF8.self)).map { CGFloat($0) }
    }
}
