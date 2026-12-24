import AppKit
import CoreGraphics

/// An sRGB colour with alpha. Stored as plain doubles so documents stay readable JSON.
nonisolated struct RGBA: Codable, Hashable, Sendable {
    var r: Double
    var g: Double
    var b: Double
    var a: Double

    init(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) {
        self.r = r; self.g = g; self.b = b; self.a = a
    }

    init(white: Double, _ a: Double = 1) { self.init(white, white, white, a) }

    init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        guard s.count == 6 || s.count == 8, let v = UInt64(s, radix: 16) else { return nil }
        if s.count == 6 {
            self.init(Double((v >> 16) & 0xFF) / 255, Double((v >> 8) & 0xFF) / 255, Double(v & 0xFF) / 255)
        } else {
            self.init(Double((v >> 24) & 0xFF) / 255, Double((v >> 16) & 0xFF) / 255, Double((v >> 8) & 0xFF) / 255, Double(v & 0xFF) / 255)
        }
    }

    init(nsColor: NSColor) {
        let c = nsColor.usingColorSpace(.sRGB) ?? nsColor.usingColorSpace(.deviceRGB) ?? .black
        self.init(Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent), Double(c.alphaComponent))
    }

    var hex: String {
        func h(_ v: Double) -> String { String(format: "%02X", Int((clamp(v, 0, 1) * 255).rounded())) }
        return h(r) + h(g) + h(b)
    }

    /// "#RRGGBB", or "#RRGGBBAA" when it isn't opaque.
    var css: String { "#" + hex + (a < 0.999 ? String(format: "%02X", Int((clamp(a, 0, 1) * 255).rounded())) : "") }

    var cgColor: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
    var nsColor: NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: a) }

    func withAlpha(_ alpha: Double) -> RGBA { RGBA(r, g, b, alpha) }

    /// `rgb(…)` / `rgba(…)` string for SVG.
    var svgColor: String { "#" + hex.lowercased() }

    static let black = RGBA(0, 0, 0)
    static let white = RGBA(1, 1, 1)
    static let clear = RGBA(0, 0, 0, 0)
    static let shapeDefault = RGBA(hex: "D9D9D9")!
    static let shadowDefault = RGBA(0, 0, 0, 0.25)
}
