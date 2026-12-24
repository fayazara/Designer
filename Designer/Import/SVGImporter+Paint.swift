import CoreGraphics
import Foundation

nonisolated extension SVGBuilder {
    /// The `id` in `url(#id)` (quotes allowed), or nil.
    static func reference(_ value: String?) -> String? {
        guard let v = value?.trimmingCharacters(in: .whitespaces), v.hasPrefix("url(") else { return nil }
        let inner = v.dropFirst(4).prefix { $0 != ")" }.trimmingCharacters(in: CharacterSet(charactersIn: "#'\" "))
        return inner.isEmpty ? nil : inner
    }

    // MARK: Fill and stroke

    func applyPaints(_ n: inout Node, style s: SVGStyle, ctm m: CGAffineTransform, bbox: CGRect, isLine: Bool, viewport: CGSize,
                     isText: Bool = false) {
        let scale = sqrt(abs(m.a * m.d - m.b * m.c))
        if !isLine, let p = makePaint(s.fill, opacity: s.fillOpacity, style: s, node: n, bbox: bbox, ctm: m, viewport: viewport, isText: isText) {
            n.fills = [p]
        }
        if s.strokeWidth > 0, let p = makePaint(s.stroke, opacity: s.strokeOpacity, style: s, node: n, bbox: bbox, ctm: m, viewport: viewport, isText: isText) {
            if p.kind != .solid { note("Gradient strokes use their first colour") }
            var stroke = Stroke(color: p.color, width: Double(s.strokeWidth * scale), align: .center)
            if s.dashes.count >= 2, s.dashes.count % 2 == 0, s.dashes[0] != s.dashes[1] { note("Dash gaps follow the dash length") }
            stroke.dash = Double((s.dashes.first ?? 0) * scale)
            stroke.cap = s.cap
            stroke.join = s.join
            n.strokes = [stroke]
        }
    }

    /// A paint from an SVG paint value; nil for none.
    func makePaint(_ value: String, opacity: Double, style s: SVGStyle, node: Node?, bbox: CGRect, ctm m: CGAffineTransform,
                   viewport: CGSize, isText: Bool = false) -> Paint? {
        let v = value.trimmingCharacters(in: .whitespaces)
        if v.isEmpty || v == "none" { return nil }
        if v.hasPrefix("url(") {
            let rest = v.drop { $0 != ")" }.dropFirst().trimmingCharacters(in: .whitespaces)
            if let id = Self.reference(v), let e = byID[id] {
                switch e.name {
                case "linearGradient", "radialGradient":
                    return gradientPaint(e, opacity: opacity, style: s, node: node, bbox: bbox, ctm: m, viewport: viewport, isText: isText)
                case "pattern":
                    if let image = patternImagePaint(e) { return image }
                    note("Pattern fills import as a flat colour")
                    let c = patternColor(e)
                    return Paint(c.withAlpha(c.a * opacity))
                default: break
                }
            }
            // A missing paint server paints nothing unless a fallback colour follows.
            return rest.isEmpty ? nil : makePaint(rest, opacity: opacity, style: s, node: node, bbox: bbox, ctm: m, viewport: viewport, isText: isText)
        }
        var c = v
        if v.lowercased() == "currentcolor" { c = s.color.lowercased() == "currentcolor" ? "black" : s.color }
        guard let rgba = SVGValues.color(c) else { return Paint(.black.withAlpha(opacity)) }
        let alpha = rgba.a * opacity
        return alpha <= 0 ? nil : Paint(rgba.withAlpha(alpha))
    }

    private func patternColor(_ e: Element) -> RGBA {
        var found: RGBA?
        e.walk { c in
            if found == nil, Self.shapeNames.contains(c.name), let f = properties(c)["fill"], f != "none", let col = SVGValues.color(f) { found = col }
        }
        return found ?? RGBA(0.5, 0.5, 0.5)
    }

    /// Figma writes picture fills as a pattern holding one `<image>` (directly or through `<use>`).
    private func patternImagePaint(_ pattern: Element) -> Paint? {
        var image: Element?
        pattern.walk { c in
            guard image == nil else { return }
            if c.name == "image" { image = c }
            else if c.name == "use", let ref = c.attributes["href"] ?? c.attributes["xlink:href"], ref.hasPrefix("#"),
                    let t = byID[String(ref.dropFirst())], t.name == "image" { image = t }
        }
        guard let image, let loaded = loadImage(image) else { return nil }
        return Paint.image(loaded.asset, mode: .fill)
    }

    // MARK: Gradients

    private func gradientPaint(_ e: Element, opacity: Double, style s: SVGStyle, node: Node?, bbox: CGRect, ctm m: CGAffineTransform,
                               viewport: CGSize, isText: Bool) -> Paint? {
        // Attributes and stops may live on a gradient this one references (href).
        var chain: [Element] = [e]
        var cur = e
        while chain.count < 10, let ref = cur.attributes["href"] ?? cur.attributes["xlink:href"], ref.hasPrefix("#"),
              let next = byID[String(ref.dropFirst())], next.name == "linearGradient" || next.name == "radialGradient",
              !chain.contains(where: { $0 === next }) {
            chain.append(next)
            cur = next
        }
        func attr(_ k: String) -> String? { chain.lazy.compactMap { $0.attributes[k] }.first }
        guard let stopSource = chain.first(where: { $0.children.contains { $0.name == "stop" } }) else { return nil }

        var stops: [GradientStop] = []
        for stop in stopSource.children where stop.name == "stop" {
            let p = properties(stop)
            let offset = min(max(SVGValues.fraction(p["offset"]) ?? 0, stops.last?.position ?? 0), 1)
            var colorText = p["stop-color"]?.trimmingCharacters(in: .whitespaces) ?? "black"
            if colorText.lowercased() == "currentcolor" { colorText = s.color }
            let base = SVGValues.color(colorText) ?? .black
            let stopOpacity = min(max(SVGValues.fraction(p["stop-opacity"]) ?? 1, 0), 1)
            stops.append(GradientStop(position: offset, color: base.withAlpha(base.a * stopOpacity * opacity)))
        }
        guard let first = stops.first else { return nil }
        if stops.count == 1 { return Paint(first.color) }
        var paint = Paint(first.color)
        paint.stops = stops

        let spread = attr("spreadMethod") ?? "pad"
        if spread != "pad" { note("Gradient spread \(spread) is not supported; the last colour continues instead") }

        let isLinear = chain[0].name == "linearGradient"
        let obb = (attr("gradientUnits") ?? "objectBoundingBox") != "userSpaceOnUse"
        let g = attr("gradientTransform").map(SVGValues.transform) ?? .identity
        let box = bbox
        if obb, !isText, box.width <= 1e-9 || box.height <= 1e-9 { return Paint(first.color) }
        let units = obb ? CGAffineTransform(a: box.width, b: 0, c: 0, d: box.height, tx: box.minX, ty: box.minY) : .identity
        // Gradient space → page space.
        let toPage = g.concatenating(units).concatenating(m)

        func value(_ k: String, _ fallback: Double, reference: CGFloat) -> CGFloat {
            if let text = attr(k) {
                if obb { return CGFloat(SVGValues.fraction(text) ?? fallback) }
                return SVGValues.length(text, reference: reference, fontSize: s.fontSize) ?? CGFloat(fallback) * reference
            }
            return obb ? CGFloat(fallback) : CGFloat(fallback) * reference
        }
        let w = viewport.width, h = viewport.height
        let diagonal = sqrt((w * w + h * h) / 2)

        // Where a point of gradient space lands as a fraction of the layer's rect.
        var size = CGSize(width: 1, height: 1)
        let toLayer: (CGPoint) -> GradientPoint
        if isText {
            // Text is measured after layout: only box-relative gradients can be placed now, and
            // they already are fractions of the layer's rect.
            guard obb else { return Paint(first.color) }
            toLayer = { p in let q = p.applying(g); return GradientPoint(Double(q.x), Double(q.y)) }
        } else {
            guard let node, node.width > 1e-6, node.height > 1e-6 else { return Paint(first.color) }
            size = CGSize(width: node.width, height: node.height)
            let inverse = node.transform.inverted()
            toLayer = { p in
                let q = p.applying(toPage).applying(inverse)
                return GradientPoint(Double(q.x / size.width), Double(q.y / size.height))
            }
        }

        if isLinear {
            let p1 = CGPoint(x: value("x1", 0, reference: w), y: value("y1", 0, reference: h))
            let p2 = CGPoint(x: value("x2", 1, reference: w), y: value("y2", 0, reference: h))
            if p1 == p2 { return Paint(stops.last?.color ?? first.color) }
            let start = toLayer(p1), end = toLayer(p2)
            paint.kind = .linear
            let wx = end.x - start.x, wy = end.y - start.y
            // Stretching to the layer's box, or a skewing transform, tilts the bands. Text has no
            // size yet, so its gradient stays along the line.
            let side = isText ? GradientPoint(start.x - wy, start.y + wx) : toLayer(CGPoint(x: p1.x - (p2.y - p1.y), y: p1.y + (p2.x - p1.x)))
            paint.handles = GradientMath.linearHandles(start: start, end: end, side: side, size: size)
            paint.angle = degrees(atan2(CGFloat(wy) * (isText ? 1 : size.height), CGFloat(wx) * (isText ? 1 : size.width)))
        } else {
            let c = CGPoint(x: value("cx", 0.5, reference: w), y: value("cy", 0.5, reference: h))
            let r = value("r", 0.5, reference: diagonal)
            if r <= 0 { return Paint(stops.last?.color ?? first.color) }
            if attr("fx") != nil || attr("fy") != nil {
                let f = CGPoint(x: value("fx", 0.5, reference: w), y: value("fy", 0.5, reference: h))
                if f.distance(to: c) > 1e-6 * max(1, r) { note("Radial gradient focal points are ignored") }
            }
            paint.kind = .radial
            paint.handles = GradientHandles(start: toLayer(c), end: toLayer(CGPoint(x: c.x + r, y: c.y)), width: toLayer(CGPoint(x: c.x, y: c.y + r)))
        }
        return paint
    }
}
