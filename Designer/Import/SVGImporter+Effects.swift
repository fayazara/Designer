import CoreGraphics
import Foundation

/// What a `filter` boils down to: shadows and blurs, in the filtered element's user space.
nonisolated struct SVGFilterEffects {
    struct Shadow {
        var color: RGBA
        var dx: CGFloat
        var dy: CGFloat
        /// Gaussian standard deviation.
        var std: CGFloat
        var inner: Bool
    }

    var shadows: [Shadow] = []
    /// Standard deviation of a layer blur.
    var blur: CGFloat?
    /// Standard deviation of a blur of what lies behind.
    var backgroundBlur: CGFloat?

    var isEmpty: Bool { shadows.isEmpty && blur == nil && backgroundBlur == nil }
}

nonisolated extension SVGBuilder {
    /// The effects an element asks for besides its own geometry.
    struct Effects {
        var filter: SVGFilterEffects?
        /// The `id` of a `<clipPath>` / `<mask>` that exists in the file.
        var clip: String?
        var mask: String?
        var blend: BlendMode = .normal
    }

    func effects(_ props: [String: String], ctx: Ctx) -> Effects {
        var fx = Effects()
        if let f = props["filter"], f.trimmingCharacters(in: .whitespaces) != "none" { fx.filter = filterEffects(f) }
        if let id = Self.reference(props["clip-path"]), byID[id]?.name == "clipPath" { fx.clip = id }
        else if let v = props["clip-path"], v != "none", !v.hasPrefix("url(") { note("CSS shape clips are not supported") }
        if let id = Self.reference(props["mask"]), byID[id]?.name == "mask" { fx.mask = id }
        if let b = props["mix-blend-mode"]?.trimmingCharacters(in: .whitespaces), b != "normal" {
            if let mode = BlendMode.allCases.first(where: { $0.css == b }) { fx.blend = mode }
            else { note("Blend mode \(b) is not supported") }
        }
        return fx
    }

    // MARK: Filters

    private func filterEffects(_ value: String) -> SVGFilterEffects? {
        var out = SVGFilterEffects()
        if let id = Self.reference(value) {
            guard let f = byID[id], f.name == "filter" else { return nil }
            readPrimitives(of: f, into: &out)
        } else {
            // CSS filter functions: blur(4px) drop-shadow(2px 4px 6px #0004)
            var name = "", inner = "", depth = 0
            func finish() {
                let fn = name.trimmingCharacters(in: .whitespaces).lowercased()
                if fn == "blur" { out.blur = SVGValues.length(inner.trimmingCharacters(in: .whitespaces)) }
                else if fn == "drop-shadow" {
                    // Split on spaces outside parentheses so rgba(0, 0, 0, .5) stays whole.
                    var parts: [String] = [], cur = "", d = 0
                    for ch in inner {
                        if ch == "(" { d += 1 } else if ch == ")" { d -= 1 }
                        if ch == " ", d == 0 { if !cur.isEmpty { parts.append(cur); cur = "" } } else { cur.append(ch) }
                    }
                    if !cur.isEmpty { parts.append(cur) }
                    let lengths = parts.compactMap { SVGValues.length($0) }
                    let color = parts.compactMap { SVGValues.color($0) }.first ?? RGBA(0, 0, 0, 0.5)
                    if lengths.count >= 2 {
                        out.shadows.append(.init(color: color, dx: lengths[0], dy: lengths[1], std: (lengths.count > 2 ? lengths[2] : 0) / 2, inner: false))
                    }
                }
                name = ""; inner = ""
            }
            for ch in value {
                if ch == "(" { depth += 1; if depth == 1 { continue } }
                else if ch == ")" { depth -= 1; if depth == 0 { finish(); continue } }
                if depth == 0 { name.append(ch) } else { inner.append(ch) }
            }
        }
        return out.isEmpty ? nil : out
    }

    /// Reads a filter's primitives as the shadow and blur chains design tools write: Figma's
    /// (alpha matrix → offset → blur → composite → colour matrix → blend), Designer's own
    /// (blur → offset → flood → composite) and `feDropShadow`; a blur of the source itself is a
    /// layer blur.
    private func readPrimitives(of f: Element, into out: inout SVGFilterEffects) {
        struct Chain {
            var dx: CGFloat = 0, dy: CGFloat = 0
            var std: CGFloat?
            var inner = false
            var color: RGBA?
        }
        var chain: Chain?
        func commit() {
            if let c = chain, let color = c.color, c.std != nil || c.dx != 0 || c.dy != 0 {
                out.shadows.append(.init(color: color, dx: c.dx, dy: c.dy, std: c.std ?? 0, inner: c.inner))
            }
            chain = nil
        }
        func deviation(_ p: Element) -> CGFloat {
            let v = SVGValues.numbers(p.attributes["stdDeviation"] ?? "0")
            return v.isEmpty ? 0 : v.reduce(0, +) / CGFloat(v.count)
        }
        func flood(_ pa: [String: String]) -> RGBA {
            let base = SVGValues.color(pa["flood-color"] ?? "black") ?? .black
            let opacity = min(max(SVGValues.fraction(pa["flood-opacity"]) ?? 1, 0), 1)
            return base.withAlpha(base.a * opacity)
        }
        for p in f.children where p.name.hasPrefix("fe") {
            let pa = properties(p)
            let source = p.attributes["in"]
            switch p.name {
            case "feDropShadow":
                commit()
                let dx = SVGValues.length(p.attributes["dx"]) ?? 2, dy = SVGValues.length(p.attributes["dy"]) ?? 2
                let std = p.attributes["stdDeviation"] == nil ? 2 : deviation(p)
                out.shadows.append(.init(color: flood(pa), dx: dx, dy: dy, std: std, inner: false))
            case "feColorMatrix":
                let values = SVGValues.numbers(p.attributes["values"] ?? "")
                if source == "SourceAlpha" {
                    commit()
                    chain = Chain()
                } else if chain != nil, p.attributes["type"] == nil || p.attributes["type"] == "matrix", values.count == 20 {
                    func c(_ v: CGFloat) -> Double { Double(min(max(v, 0), 1)) }
                    chain?.color = RGBA(c(values[4]), c(values[9]), c(values[14]), c(values[18]))
                } else {
                    note("Colour filters are not supported")
                }
            case "feOffset":
                if chain == nil { chain = Chain() }
                chain?.dx = SVGValues.length(p.attributes["dx"]) ?? 0
                chain?.dy = SVGValues.length(p.attributes["dy"]) ?? 0
            case "feGaussianBlur":
                let std = deviation(p)
                if source == "SourceAlpha" {
                    if chain?.color != nil { commit() }
                    if chain == nil { chain = Chain() }
                    chain?.std = std
                } else if chain != nil {
                    chain?.std = std
                } else if source == "BackgroundImage" || source == "BackgroundImageFix" {
                    out.backgroundBlur = std
                } else {
                    out.blur = std
                }
            case "feComposite":
                switch pa["operator"] ?? "over" {
                case "out": if chain != nil { chain?.inner = source == "SourceAlpha" }
                case "arithmetic":
                    if (Double(p.attributes["k2"] ?? "") ?? 0) < 0, (Double(p.attributes["k3"] ?? "") ?? 0) > 0 { chain?.inner = true }
                case "in": if chain?.color != nil { commit() }
                default: break
                }
            case "feFlood":
                if chain != nil { chain?.color = flood(pa) }
            case "feBlend", "feMerge", "feMergeNode":
                commit()
            case "feMorphology":
                note("Shadow spread is not supported")
            default:
                note("Some filter effects are not supported")
            }
        }
        commit()
    }

    /// Writes a filter's shadows and blurs onto a layer.
    func apply(_ filter: SVGFilterEffects, to n: inout Node, ctm m: CGAffineTransform) {
        let k = sqrt(abs(m.a * m.d - m.b * m.c))
        var linear = m
        linear.tx = 0; linear.ty = 0
        var layer = n.transform
        layer.tx = 0; layer.ty = 0
        let back = layer.inverted()
        for s in filter.shadows {
            // The offset is a vector in user space; the layer stores it in its own space.
            let v = CGPoint(x: s.dx, y: s.dy).applying(linear).applying(back)
            n.shadows.append(Shadow(color: s.color, x: Double(v.x), y: Double(v.y), blur: Double(s.std * k * 2), isInner: s.inner))
        }
        if let b = filter.blur, b > 0 { n.layerBlur = Blur(radius: Double(b * k * 2)) }
        if let b = filter.backgroundBlur, b > 0 { n.backgroundBlur = Blur(radius: Double(b * k * 2)) }
    }

    // MARK: Clips and masks

    /// Adds the mask layers for an element's `clip-path` and `mask` to the import (as children of
    /// `parent`) and returns their ids, bottom first. Nil when the clip leaves nothing visible.
    /// `bbox` supplies the element's own bounds for `objectBoundingBox` units.
    func clipNodes(_ fx: Effects, ctm m: CGAffineTransform, parent: UUID, ctx: Ctx, bbox: () -> CGRect?) -> [UUID]? {
        var added: [[Node]] = []
        if let id = fx.clip, let el = byID[id] {
            let shapes = clipGeometry(el, ctm: m, ctx: ctx, isMask: false, bbox: bbox)
            if shapes.isEmpty { return nil }   // clipped to nothing: the element is not drawn
            added.append(shapes)
        }
        if let id = fx.mask, let el = byID[id] {
            let shapes = clipGeometry(el, ctm: m, ctx: ctx, isMask: true, bbox: bbox)
            if !shapes.isEmpty {
                note("Masks use the outline of their content; fades are not kept")
                added.append(shapes)
            }
        }
        var ids: [UUID] = []
        for var group in added {
            group[0].parentID = parent
            ids.append(group[0].id)
            nodes += group
        }
        return ids
    }

    /// The shapes of a `<clipPath>` or `<mask>` as mask layers: the root first (a shape, or a group
    /// of several), then what it holds. Empty when nothing is left.
    private func clipGeometry(_ el: Element, ctm m: CGAffineTransform, ctx: Ctx, isMask: Bool, bbox: () -> CGRect?) -> [Node] {
        var base = m
        let unitsKey = isMask ? "maskContentUnits" : "clipPathUnits"
        if el.attributes[unitsKey] == "objectBoundingBox" {
            guard let b = bbox(), b.width > 0, b.height > 0 else { return [] }
            base = CGAffineTransform(a: b.width, b: 0, c: 0, d: b.height, tx: b.minX, ty: b.minY).concatenating(m)
        }
        if let t = el.attributes["transform"] { base = SVGValues.transform(t).concatenating(base) }
        var style = SVGStyle()
        applyStyle(properties(el), to: &style, ctx: ctx)
        var shapes: [Node] = []

        func collect(_ kids: [Element], _ m0: CGAffineTransform, _ style0: SVGStyle, depth: Int) {
            guard depth < 16 else { return }
            for k in kids {
                let p = properties(k)
                if p["display"]?.trimmingCharacters(in: .whitespaces) == "none" { continue }
                var st = style0
                applyStyle(p, to: &st, ctx: ctx)
                var km = m0
                if let t = k.attributes["transform"] { km = SVGValues.transform(t).concatenating(m0) }
                if Self.shapeNames.contains(k.name) {
                    if isMask, luminance(of: st) < 0.25 { continue }
                    var c = ctx
                    c.style = st
                    let rule = isMask ? st.fillRule : (p["clip-rule"] ?? "nonzero")
                    if let s = makeShape(k, m: km, ctx: c, evenOdd: rule.trimmingCharacters(in: .whitespaces) == "evenodd") { shapes.append(s.node) }
                } else if k.name == "g" || k.name == "a" {
                    collect(k.children, km, st, depth: depth + 1)
                } else if k.name == "use", let ref = k.attributes["href"] ?? k.attributes["xlink:href"], ref.hasPrefix("#"),
                          let target = byID[String(ref.dropFirst())] {
                    let x = SVGValues.length(k.attributes["x"]) ?? 0, y = SVGValues.length(k.attributes["y"]) ?? 0
                    let inner = CGAffineTransform(translationX: x, y: y).concatenating(km)
                    collect(target.name == "symbol" ? target.children : [target], inner, st, depth: depth + 1)
                } else if k.name == "text" {
                    note("Text can't be used to clip")
                }
            }
        }
        collect(el.children, base, style, depth: 0)
        guard !shapes.isEmpty else { return [] }

        let name = isMask ? "Mask" : "Clip"
        if shapes.count == 1 {
            shapes[0].isMask = true
            shapes[0].name = name
            return shapes
        }
        var group = Node(kind: .group, name: name, rect: .zero)
        group.isMask = true
        group.childIDs = shapes.map(\.id)
        for i in shapes.indices { shapes[i].parentID = group.id }
        if let u = CGRect.union(shapes.map(\.aabb)) {
            group.x = u.minX; group.y = u.minY; group.width = u.width; group.height = u.height
        }
        return [group] + shapes
    }

    /// How much light a mask's fill lets through: 0 for black or none, 1 for opaque white.
    private func luminance(of s: SVGStyle) -> Double {
        let fill = s.fill.trimmingCharacters(in: .whitespaces)
        if s.hidden || fill == "none" { return 0 }
        func lum(_ c: RGBA) -> Double { (0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b) * c.a }
        if let id = Self.reference(fill), let g = byID[id] {
            let stops = g.children.filter { $0.name == "stop" }.compactMap { stop -> Double? in
                let p = properties(stop)
                guard let c = SVGValues.color(p["stop-color"] ?? "black") else { return nil }
                return lum(c) * (SVGValues.fraction(p["stop-opacity"]) ?? 1)
            }
            return (stops.isEmpty ? 0 : stops.reduce(0, +) / Double(stops.count)) * s.fillOpacity
        }
        let text = fill.lowercased() == "currentcolor" ? s.color : fill
        return lum(SVGValues.color(text) ?? .black) * s.fillOpacity
    }
}
