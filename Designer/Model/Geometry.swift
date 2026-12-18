import CoreGraphics
import Foundation

nonisolated extension CGPoint {
    static func + (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x + b.x, y: a.y + b.y) }
    static func - (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x - b.x, y: a.y - b.y) }
    static func * (a: CGPoint, s: CGFloat) -> CGPoint { CGPoint(x: a.x * s, y: a.y * s) }
    static func / (a: CGPoint, s: CGFloat) -> CGPoint { CGPoint(x: a.x / s, y: a.y / s) }

    var length: CGFloat { hypot(x, y) }
    func distance(to p: CGPoint) -> CGFloat { hypot(p.x - x, p.y - y) }

    func rotated(by radians: CGFloat, around c: CGPoint = .zero) -> CGPoint {
        let s = sin(radians), co = cos(radians)
        let dx = x - c.x, dy = y - c.y
        return CGPoint(x: c.x + dx * co - dy * s, y: c.y + dx * s + dy * co)
    }

    var rounded: CGPoint { CGPoint(x: x.rounded(), y: y.rounded()) }

    /// Snaps the vector from `origin` to the nearest 45° direction.
    func constrained45(from origin: CGPoint) -> CGPoint {
        let d = self - origin
        let angle = atan2(d.y, d.x)
        let step = CGFloat.pi / 4
        let snapped = (angle / step).rounded() * step
        let len = d.length
        return CGPoint(x: origin.x + cos(snapped) * len, y: origin.y + sin(snapped) * len)
    }
}

nonisolated extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
    var corners: [CGPoint] {
        [CGPoint(x: minX, y: minY), CGPoint(x: maxX, y: minY), CGPoint(x: maxX, y: maxY), CGPoint(x: minX, y: maxY)]
    }

    init(points: [CGPoint]) {
        guard let first = points.first else { self = .null; return }
        var minX = first.x, minY = first.y, maxX = first.x, maxY = first.y
        for p in points.dropFirst() {
            minX = Swift.min(minX, p.x); minY = Swift.min(minY, p.y)
            maxX = Swift.max(maxX, p.x); maxY = Swift.max(maxY, p.y)
        }
        self.init(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    init(from a: CGPoint, to b: CGPoint) {
        self.init(points: [a, b])
    }

    static func union(_ rects: [CGRect]) -> CGRect? {
        guard var result = rects.first else { return nil }
        for r in rects.dropFirst() { result = result.union(r) }
        return result
    }
}

nonisolated func clamp<T: Comparable>(_ v: T, _ lo: T, _ hi: T) -> T { min(max(v, lo), hi) }

nonisolated func radians(_ degrees: Double) -> CGFloat { CGFloat(degrees * .pi / 180) }
nonisolated func degrees(_ radians: CGFloat) -> Double { Double(radians) * 180 / .pi }

nonisolated func normalizeDegrees(_ d: Double) -> Double {
    var v = d.truncatingRemainder(dividingBy: 360)
    if v > 180 { v -= 360 }
    if v <= -180 { v += 360 }
    return abs(v) < 1e-9 ? 0 : v
}

/// Formats a number the way design tools do: integers without decimals, otherwise up to 2.
nonisolated func formatNumber(_ v: Double, decimals: Int = 2) -> String {
    if !v.isFinite { return "0" }
    let rounded = (v * pow(10, Double(decimals))).rounded() / pow(10, Double(decimals))
    if rounded == rounded.rounded() { return String(Int(rounded)) }
    var s = String(format: "%.\(decimals)f", rounded)
    while s.hasSuffix("0") { s.removeLast() }
    if s.hasSuffix(".") { s.removeLast() }
    return s
}

/// Tiny arithmetic evaluator for inspector fields (`120+24`, `100/3`, `-8*2`).
nonisolated enum MathExpression {
    static func evaluate(_ input: String) -> Double? {
        var chars = Array(input.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: ",", with: "."))
        var index = 0
        func peek() -> Character? { index < chars.count ? chars[index] : nil }
        func number() -> Double? {
            let start = index
            while let c = peek(), c.isNumber || c == "." { index += 1 }
            guard index > start else { return nil }
            return Double(String(chars[start..<index]))
        }
        func factor() -> Double? {
            if peek() == "-" { index += 1; return factor().map { -$0 } }
            if peek() == "+" { index += 1; return factor() }
            if peek() == "(" {
                index += 1
                let v = expr()
                if peek() == ")" { index += 1 }
                return v
            }
            return number()
        }
        func term() -> Double? {
            guard var v = factor() else { return nil }
            while let c = peek(), c == "*" || c == "/" || c == "x" {
                index += 1
                guard let r = factor() else { return nil }
                v = c == "/" ? (r == 0 ? v : v / r) : v * r
            }
            return v
        }
        func expr() -> Double? {
            guard var v = term() else { return nil }
            while let c = peek(), c == "+" || c == "-" {
                index += 1
                guard let r = term() else { return nil }
                v = c == "+" ? v + r : v - r
            }
            return v
        }
        if chars.last == "%" { chars.removeLast() }
        let result = expr()
        return index == chars.count ? result : nil
    }
}
