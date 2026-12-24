import CoreGraphics
import Foundation

/// Variables and styles as code tokens, and back. CSS custom properties are what web projects keep
/// their theme in, so those are read as well as written; Swift and JSON are for the rest.
nonisolated enum DesignTokens {
    enum Format: String, CaseIterable { case css, swift, json }

    // MARK: Names

    /// "Brand/On surface" → "brand-on-surface"
    static func cssName(_ name: String) -> String {
        var out = ""
        for c in name.lowercased() {
            if c.isLetter || c.isNumber || c == "_" { out.append(c) } else if out.last != "-", !out.isEmpty { out.append("-") }
        }
        while out.last == "-" { out.removeLast() }
        return out.isEmpty ? "token" : out
    }

    /// "Brand/On surface" → "brandOnSurface"
    static func swiftName(_ name: String) -> String {
        let words = name.split { !$0.isLetter && !$0.isNumber }
        var out = words.enumerated().map { i, w in i == 0 ? w.prefix(1).lowercased() + w.dropFirst() : w.prefix(1).uppercased() + w.dropFirst() }.joined()
        if out.isEmpty { out = "token" }
        if out.first!.isNumber { out = "_" + out }
        return ["default", "case", "in", "is", "as", "self", "class", "let", "var", "func", "switch", "return", "extension", "static", "public", "internal", "private", "import", "operator", "protocol", "repeat"].contains(out) ? "`\(out)`" : out
    }

    static func number(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%.3f", v).replacingOccurrences(of: #"0+$"#, with: "", options: .regularExpression) }

    static func isDark(_ mode: String) -> Bool { mode.localizedCaseInsensitiveContains("dark") || mode.localizedCaseInsensitiveContains("night") }

    // MARK: Writing

    static func export(_ doc: DesignDocument, as format: Format) -> String {
        switch format {
        case .css: css(doc)
        case .swift: swift(doc)
        case .json: json(doc)
        }
    }

    private static func css(_ doc: DesignDocument) -> String {
        func text(_ v: VariableValue) -> String {
            switch v {
            case .color(let c): c.css.lowercased()
            case .number(let n): n == 0 ? "0" : number(n) + "px"
            case .alias(let id): doc.variables.variable(id).map { "var(--\(cssName($0.name)))" } ?? "initial"
            }
        }
        func unit(_ v: DesignVariable, _ value: VariableValue) -> String {
            // A share or a factor has no unit.
            if let n = value.number, StyleName.split(v.name).leaf.localizedCaseInsensitiveContains("opacity") { return number(n) }
            return text(value)
        }
        var base: [String] = [], blocks: [(String, [String])] = []
        for c in doc.variables.collections {
            let vars = doc.variables.variables.filter { $0.collectionID == c.id }
            for (i, mode) in c.modes.enumerated() {
                var lines: [String] = []
                for v in vars {
                    guard let value = i == 0 ? v.entry(in: mode.id, of: c) : v.values[mode.id.uuidString] else { continue }
                    if i > 0, value == v.entry(in: c.modes[0].id, of: c) { continue }
                    lines.append("  --\(cssName(v.name)): \(unit(v, value));\(i == 0 ? v.note.map { " /* \($0.replacingOccurrences(of: "*/", with: "")) */" } ?? "" : "")")
                }
                if i == 0 { base += lines } else if !lines.isEmpty {
                    blocks.append((isDark(mode.name) ? "[data-theme=\"dark\"]" : "[data-\(cssName(c.name))=\"\(cssName(mode.name))\"]", lines))
                }
            }
        }
        base += doc.styles.colors.map { "  --\(cssName($0.name)): \($0.color.css.lowercased());" }
        var out = ":root {\n\(base.joined(separator: "\n"))\n}\n"
        for (selector, lines) in blocks { out += "\n\(selector) {\n\(lines.joined(separator: "\n"))\n}\n" }
        for t in doc.styles.texts {
            out += "\n.\(cssName(t.name)) {\n"
            if t.fontFamily != TextStyle.systemFamily { out += "  font-family: \"\(t.fontFamily)\";\n" }
            out += "  font-size: \(number(t.fontSize))px;\n  font-weight: \(t.weight);\n"
            if t.lineHeight > 0 { out += "  line-height: \(number(t.lineHeight));\n" }
            if t.letterSpacing != 0 { out += "  letter-spacing: \(number(t.letterSpacing))px;\n" }
            out += "}\n"
        }
        return out
    }

    private static func swift(_ doc: DesignDocument) -> String {
        func color(_ c: RGBA) -> String {
            "Color(.sRGB, red: \(number(c.r)), green: \(number(c.g)), blue: \(number(c.b)), opacity: \(number(c.a)))"
        }
        var colors: [String] = [], numbers: [String] = [], needsDynamic = false
        for v in doc.variables.variables {
            guard let c = doc.variables.collection(v.collectionID), let first = c.modes.first, let value = doc.variables.value(of: v, in: first.id) else { continue }
            let note = v.note.map { "    /// \($0.replacingOccurrences(of: "\n", with: " "))\n" } ?? ""
            switch value {
            case .color(let light):
                if let dark = c.modes.dropFirst().first(where: { isDark($0.name) }), case .color(let d)? = doc.variables.value(of: v, in: dark.id), d != light {
                    needsDynamic = true
                    colors.append("\(note)    static let \(swiftName(v.name)) = Color.dynamic(light: \(color(light)), dark: \(color(d)))")
                } else { colors.append("\(note)    static let \(swiftName(v.name)) = \(color(light))") }
            case .number(let n):
                let others = c.modes.dropFirst().compactMap { m in (v.values[m.id.uuidString] == nil ? nil : doc.variables.value(of: v, in: m.id)?.number).map { "\(m.name): \(number($0))" } }
                numbers.append("\(note)    static let \(swiftName(v.name)): CGFloat = \(number(n))\(others.isEmpty ? "" : "  // " + others.joined(separator: ", "))")
            case .alias: break
            }
        }
        colors += doc.styles.colors.map { "    static let \(swiftName($0.name)) = \(color($0.color))" }
        var out = "import SwiftUI\n"
        if needsDynamic {
            out += """

            extension Color {
                static func dynamic(light: Color, dark: Color) -> Color {
                    #if os(macOS)
                    Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(dark) : NSColor(light) })
                    #else
                    Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(dark) : UIColor(light) })
                    #endif
                }
            }

            """
        }
        if !colors.isEmpty { out += "\nextension Color {\n\(colors.joined(separator: "\n"))\n}\n" }
        if !numbers.isEmpty { out += "\nenum Metrics {\n\(numbers.joined(separator: "\n"))\n}\n" }
        if !doc.styles.texts.isEmpty {
            out += "\nextension Font {\n" + doc.styles.texts.map { "    static let \(swiftName($0.name)) = \(swiftFont(family: $0.fontFamily, size: number($0.fontSize), weight: $0.weight))" }.joined(separator: "\n") + "\n}\n"
        }
        return out
    }

    static func swiftFont(family: String, size: String, weight: Int) -> String {
        let name = switch weight {
        case ..<150: "ultraLight"
        case ..<250: "thin"
        case ..<350: "light"
        case ..<450: "regular"
        case ..<550: "medium"
        case ..<650: "semibold"
        case ..<750: "bold"
        case ..<850: "heavy"
        default: "black"
        }
        if family == TextStyle.systemFamily { return "Font.system(size: \(size)\(name == "regular" ? "" : ", weight: .\(name)"))" }
        return "Font.custom(\"\(family)\", size: \(size))\(name == "regular" ? "" : ".weight(.\(name))")"
    }

    private static func json(_ doc: DesignDocument) -> String {
        func value(_ v: VariableValue) -> JSONValue { switch v { case .color(let c): .string(c.css); case .number(let n): .number(n); case .alias(let id): .string("$" + (doc.variables.variable(id)?.name ?? "")) } }
        let collections: [JSONValue] = doc.variables.collections.map { c in
            ["name": .string(c.name), "modes": .array(c.modes.map { .string($0.name) }), "variables": .array(doc.variables.variables.filter { $0.collectionID == c.id }.map { v in
                JSONValue.compact(["name": .string(v.name), "type": .string(v.kind.rawValue), "note": .optional(v.note),
                                   "values": .object(Dictionary(c.modes.compactMap { m in v.values[m.id.uuidString].map { (m.name, value($0)) } }, uniquingKeysWith: { a, _ in a }))])
            })]
        }
        return (JSONValue.object(["collections": .array(collections)])).compactString
    }

    // MARK: Reading

    struct Imported {
        struct Token { var name: String; var values: [String: VariableValue] }
        /// Mode names in the order they appear; the first holds what `:root` says.
        var modes: [String] = []
        var tokens: [Token] = []
        var skipped: [String] = []
    }

    /// Custom properties of a stylesheet, with `.dark`, `[data-theme="…"]` and
    /// `@media (prefers-color-scheme: dark)` blocks as modes.
    static func readCSS(_ source: String) -> Imported {
        let css = source.replacingOccurrences(of: #"/\*[\s\S]*?\*/"#, with: "", options: .regularExpression)
        var raw: [(mode: String, name: String, value: String)] = []
        var stack: [String] = [], pending = ""
        func mode() -> String {
            let around = stack.joined(separator: " ").lowercased()
            if around.contains("dark") { return "Dark" }
            if let m = around.firstMatch(of: #/\[data-[a-z-]+=["']?([a-z0-9_-]+)/#) { return m.1.prefix(1).uppercased() + m.1.dropFirst() }
            return "Light"
        }
        func declaration(_ text: String) {
            guard let colon = text.firstIndex(of: ":") else { return }
            let name = text[..<colon].trimmingCharacters(in: .whitespacesAndNewlines)
            guard name.hasPrefix("--") else { return }
            raw.append((mode(), String(name.dropFirst(2)), text[text.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        for c in css {
            switch c {
            case "{": stack.append(pending.trimmingCharacters(in: .whitespacesAndNewlines)); pending = ""
            case "}": declaration(pending); pending = ""; if !stack.isEmpty { stack.removeLast() }
            case ";": declaration(pending); pending = ""
            default: pending.append(c)
            }
        }
        var out = Imported()
        for r in raw where !out.modes.contains(r.mode) { out.modes.append(r.mode) }
        if let i = out.modes.firstIndex(of: "Light"), i > 0 { out.modes.remove(at: i); out.modes.insert("Light", at: 0) }
        var byKey: [String: String] = [:]
        for r in raw { byKey[r.mode + "\n" + r.name] = r.value }
        func resolved(_ value: String, _ mode: String, _ depth: Int = 0) -> VariableValue? {
            if let m = value.firstMatch(of: #/^(?:hsl|rgb)?a?\(?\s*var\(\s*--([A-Za-z0-9_-]+)\s*(?:,[^)]*)?\)\s*\)?$/#), depth < 10 {
                let name = String(m.1)
                return (byKey[mode + "\n" + name] ?? byKey[(out.modes.first ?? "Light") + "\n" + name]).flatMap { resolved($0, mode, depth + 1) }
            }
            return parse(value)
        }
        var index: [String: Int] = [:]
        for r in raw {
            guard let value = resolved(r.value, r.mode) else {
                if !out.skipped.contains(r.name) { out.skipped.append(r.name) }
                continue
            }
            if let i = index[r.name] { out.tokens[i].values[r.mode] = value } else {
                index[r.name] = out.tokens.count
                out.tokens.append(.init(name: r.name, values: [r.mode: value]))
            }
        }
        return out
    }

    /// A CSS colour or length: hex, rgb(), hsl(), oklch(), a bare "222 84% 5%", px, rem or a number.
    static func parse(_ text: String) -> VariableValue? {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if s.hasPrefix("#") { return RGBA(hex: s.count == 5 ? "#" + s.dropFirst().map { "\($0)\($0)" }.joined() : s).map { .color($0) } }
        if s == "white" { return .color(.white) }
        if s == "black" { return .color(.black) }
        if s == "transparent" { return .color(.clear) }
        let parts = s.split { " ,/()".contains($0) }.map(String.init)
        func n(_ t: String, percentOf whole: Double = 1) -> Double? {
            if t.hasSuffix("%") { return Double(t.dropLast()).map { $0 / 100 * whole } }
            return Double(t.replacingOccurrences(of: "deg", with: ""))
        }
        func alpha(_ i: Int) -> Double { parts.count > i ? n(parts[i]) ?? 1 : 1 }
        if s.hasPrefix("rgb"), parts.count >= 4, let r = n(parts[1], percentOf: 255), let g = n(parts[2], percentOf: 255), let b = n(parts[3], percentOf: 255) {
            return .color(RGBA(r / 255, g / 255, b / 255, alpha(4)))
        }
        if s.hasPrefix("oklch"), parts.count >= 4, let l = n(parts[1]), let c = n(parts[2], percentOf: 0.4), let h = n(parts[3] == "none" ? "0" : parts[3]) {
            return .color(oklch(l, c, h, alpha(4)))
        }
        let hsl = s.hasPrefix("hsl") ? Array(parts.dropFirst()) : parts
        if hsl.count >= 3, hsl[1].hasSuffix("%"), hsl[2].hasSuffix("%"), let h = n(hsl[0]), let sat = n(hsl[1]), let l = n(hsl[2]) {
            func f(_ k: Double) -> Double {
                let k = (k + h / 30).truncatingRemainder(dividingBy: 12)
                return l - sat * min(l, 1 - l) * max(-1, min(k - 3, 9 - k, 1))
            }
            return .color(RGBA(f(0), f(8), f(4), hsl.count > 3 ? n(hsl[3]) ?? 1 : 1))
        }
        if parts.count == 1 {
            if s.hasSuffix("px") { return Double(s.dropLast(2)).map { .number($0) } }
            if s.hasSuffix("rem") { return Double(s.dropLast(3)).map { .number($0 * 16) } }
            return Double(s).map { .number($0) }
        }
        return nil
    }

    private static func oklch(_ l: Double, _ c: Double, _ h: Double, _ alpha: Double) -> RGBA {
        let a = c * cos(h * .pi / 180), b = c * sin(h * .pi / 180)
        let l1 = pow(l + 0.3963377774 * a + 0.2158037573 * b, 3)
        let m1 = pow(l - 0.1055613458 * a - 0.0638541728 * b, 3)
        let s1 = pow(l - 0.0894841775 * a - 1.2914855480 * b, 3)
        func gamma(_ v: Double) -> Double {
            let v = min(max(v, 0), 1)
            return v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055
        }
        return RGBA(gamma(4.0767416621 * l1 - 3.3077115913 * m1 + 0.2309699292 * s1),
                    gamma(-1.2684380046 * l1 + 2.6097574011 * m1 - 0.3413193965 * s1),
                    gamma(-0.0041960863 * l1 - 0.7034186147 * m1 + 1.7076147010 * s1), alpha)
    }
}
