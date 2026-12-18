import CoreGraphics
import Foundation

/// Turns SVG markup into editable layers, the way Figma and Sketch paste SVG:
/// `<path>`, `<polyline>` and `<polygon>` become vector paths; `<rect>`, `<circle>` and
/// `<ellipse>` become native shapes when they are axis-aligned (vector paths otherwise);
/// `<g>` becomes a group. Fills, strokes, opacity, dashes and linear/radial gradients carry
/// over. Transforms (including the viewBox) are baked into the geometry, which is exact for
/// Bézier curves. `fill-rule="evenodd"` holes are kept by re-orienting nested contours, so
/// they render the same with the nonzero rule Designer uses.
///
/// Not imported: text, raster images, clip paths, masks, filters and patterns.
enum SVGImporter {
    struct Result {
        /// Every imported node in paint order (parents before children), page coordinates
        /// relative to the SVG viewport's top-left corner.
        var nodes: [Node]
        /// Nodes with no parent in the import.
        var roots: [UUID]
        /// The viewport size.
        var size: CGSize
        var name: String?
    }

    static func looksLikeSVG(_ string: String) -> Bool {
        string.range(of: "<svg", options: .caseInsensitive) != nil
    }

    static func parse(_ string: String) -> Result? {
        guard let data = string.data(using: .utf8) else { return nil }
        return parse(data)
    }

    static func parse(_ data: Data) -> Result? {
        guard let root = XMLTree.parse(data), let svg = root.first(named: "svg") else { return nil }
        var builder = Builder(root: svg)
        builder.run()
        guard !builder.nodes.isEmpty else { return nil }
        return Result(nodes: builder.nodes, roots: builder.roots, size: builder.size, name: svg.attributes["id"])
    }
}

// MARK: - A tiny DOM

final class XMLTree: NSObject, XMLParserDelegate {
    final class Element {
        let name: String
        let attributes: [String: String]
        var children: [Element] = []
        var text = ""
        init(name: String, attributes: [String: String]) { self.name = name; self.attributes = attributes }

        func first(named n: String) -> Element? {
            if name == n { return self }
            for c in children { if let e = c.first(named: n) { return e } }
            return nil
        }

        func walk(_ body: (Element) -> Void) {
            body(self)
            for c in children { c.walk(body) }
        }
    }

    private var stack: [Element] = []
    private var root: Element?

    static func parse(_ data: Data) -> Element? {
        let tree = XMLTree()
        let parser = XMLParser(data: data)
        parser.delegate = tree
        parser.shouldProcessNamespaces = false
        guard parser.parse() || tree.root != nil else { return nil }
        return tree.root
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        // Drop namespace prefixes ("svg:path" → "path", "xlink:href" stays readable via fallback).
        let name = elementName.split(separator: ":").last.map(String.init) ?? elementName
        let e = Element(name: name, attributes: attributeDict)
        if let parent = stack.last { parent.children.append(e) } else if root == nil { root = e }
        stack.append(e)
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        _ = stack.popLast()
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        stack.last?.text += string
    }
}

// MARK: - Building layers

private struct Builder {
    let root: XMLTree.Element
    var nodes: [Node] = []
    var roots: [UUID] = []
    var size = CGSize(width: 100, height: 100)
    private var byID: [String: XMLTree.Element] = [:]
    private var cssRules: [String: [String: String]] = [:]

    init(root: XMLTree.Element) {
        self.root = root
        root.walk { e in if let id = e.attributes["id"] { byID[id] = e } }
        root.walk { e in if e.name == "style" { parseCSS(e.text) } }
    }

    /// Inherited presentation state.
    struct Style {
        var fill: String = "black"
        var fillOpacity: Double = 1
        var fillRule = "nonzero"
        var stroke: String = "none"
        var strokeOpacity: Double = 1
        var strokeWidth: Double = 1
        var dash: Double = 0
        var cap: StrokeCap = .butt
        var join: StrokeJoin = .miter
        var color: String = "black"
    }

    mutating func run() {
        // The viewport: width/height, mapped from the viewBox (preserveAspectRatio xMidYMid meet).
        let a = root.attributes
        let vb = (a["viewBox"] ?? a["viewbox"]).map(numbers) ?? []
        let w = length(a["width"]), h = length(a["height"])
        var ctm = CGAffineTransform.identity
        if vb.count == 4, vb[2] > 0, vb[3] > 0 {
            let vw = vb[2], vh = vb[3]
            let width = w ?? vw, height = h ?? (w.map { $0 * vh / vw } ?? vh)
            size = CGSize(width: width, height: height)
            let s = min(width / vw, height / vh)
            let tx = (width - vw * s) / 2 - vb[0] * s, ty = (height - vh * s) / 2 - vb[1] * s
            ctm = CGAffineTransform(a: s, b: 0, c: 0, d: s, tx: tx, ty: ty)
        } else {
            size = CGSize(width: w ?? 100, height: h ?? 100)
        }
        var style = Style()
        apply(root, to: &style)
        for c in root.children { roots += visit(c, ctm: ctm, style: style, opacity: 1, parent: nil) }
    }

    // MARK: Tree walk

    /// Imports `e` and returns the IDs of the top-level nodes it produced.
    private mutating func visit(_ e: XMLTree.Element, ctm: CGAffineTransform, style inherited: Style,
                                opacity inheritedOpacity: Double, parent: UUID?, depth: Int = 0, name: String? = nil) -> [UUID] {
        guard depth < 64 else { return [] }
        let props = properties(e)
        if props["display"] == "none" || props["visibility"] == "hidden" { return [] }
        var style = inherited
        apply(e, to: &style)
        var m = ctm
        if let t = e.attributes["transform"] { m = parseTransform(t).concatenating(ctm) }
        let opacity = inheritedOpacity * (Double(props["opacity"] ?? "") ?? 1)

        switch e.name {
        case "g", "a", "switch":
            let drawable = e.children.filter { Self.isDrawable($0) }
            // A group with a single child adds nothing: flatten it, carrying its opacity down.
            if drawable.count < 2 {
                // Its name passes to an unnamed child ("Vector_1" exports wrap one path).
                let passName = e.attributes["id"].map { $0.replacingOccurrences(of: "_", with: " ") } ?? name
                return e.children.flatMap { visit($0, ctm: m, style: style, opacity: opacity, parent: parent, depth: depth + 1, name: passName) }
            }
            var g = Node(kind: .group, name: layerName(e, fallback: "Group"), rect: .zero)
            g.opacity = opacity
            g.parentID = parent
            let index = nodes.count
            nodes.append(g)
            var kids: [UUID] = []
            for c in e.children { kids += visit(c, ctm: m, style: style, opacity: 1, parent: g.id, depth: depth + 1) }
            guard !kids.isEmpty else { nodes.remove(at: index); return [] }
            nodes[index].childIDs = kids
            fitGroup(at: index)
            return [g.id]
        case "svg":
            // A nested viewport: honour its x/y offset.
            let x = length(e.attributes["x"]) ?? 0, y = length(e.attributes["y"]) ?? 0
            let inner = CGAffineTransform(translationX: x, y: y).concatenating(m)
            return e.children.flatMap { visit($0, ctm: inner, style: style, opacity: opacity, parent: parent, depth: depth + 1) }
        case "use":
            guard let ref = (e.attributes["href"] ?? e.attributes["xlink:href"]), ref.hasPrefix("#"),
                  let target = byID[String(ref.dropFirst())] else { return [] }
            let x = length(e.attributes["x"]) ?? 0, y = length(e.attributes["y"]) ?? 0
            let inner = CGAffineTransform(translationX: x, y: y).concatenating(m)
            if target.name == "symbol" {
                return target.children.flatMap { visit($0, ctm: inner, style: style, opacity: opacity, parent: parent, depth: depth + 1) }
            }
            return visit(target, ctm: inner, style: style, opacity: opacity, parent: parent, depth: depth + 1)
        case "path", "rect", "circle", "ellipse", "line", "polyline", "polygon":
            guard var n = shape(e, ctm: m, fillRule: style.fillRule) else { return [] }
            if e.attributes["id"] == nil, let name { n.name = name }
            n.parentID = parent
            n.opacity = opacity
            paint(&n, style: style, ctm: m, element: e)
            guard !n.fills.isEmpty || !n.strokes.isEmpty else { return [] }
            nodes.append(n)
            return [n.id]
        default:
            // defs, symbol, clipPath, mask, text, image, metadata… are not drawn directly.
            return []
        }
    }

    private static func isDrawable(_ e: XMLTree.Element) -> Bool {
        ["g", "a", "switch", "svg", "use", "path", "rect", "circle", "ellipse", "line", "polyline", "polygon"].contains(e.name)
    }

    private mutating func fitGroup(at index: Int) {
        let ids = Set(nodes[index].childIDs)
        let boxes = nodes.filter { ids.contains($0.id) }.map(\.aabb)
        guard let u = CGRect.union(boxes) else { return }
        nodes[index].x = u.minX; nodes[index].y = u.minY
        nodes[index].width = u.width; nodes[index].height = u.height
    }

    private func layerName(_ e: XMLTree.Element, fallback: String) -> String {
        guard let id = e.attributes["id"], !id.isEmpty else { return fallback }
        return id.replacingOccurrences(of: "_", with: " ")
    }

    // MARK: Shapes

    private func shape(_ e: XMLTree.Element, ctm m: CGAffineTransform, fillRule: String) -> Node? {
        let a = e.attributes
        func num(_ k: String) -> CGFloat { length(a[k]) ?? 0 }
        // Axis-aligned, unflipped transforms keep native rectangles and ellipses.
        let axisAligned = abs(m.b) < 1e-9 && abs(m.c) < 1e-9 && m.a > 0 && m.d > 0

        switch e.name {
        case "rect":
            let r = CGRect(x: num("x"), y: num("y"), width: num("width"), height: num("height"))
            guard r.width > 0, r.height > 0 else { return nil }
            var rx = length(a["rx"]) ?? length(a["ry"]) ?? 0
            var ry = length(a["ry"]) ?? rx
            rx = min(rx, r.width / 2); ry = min(ry, r.height / 2)
            if axisAligned && abs(rx * m.a - ry * m.d) < 0.5 {
                var n = Node(kind: .rectangle, name: layerName(e, fallback: "Rectangle"), rect: r.applying(m))
                n.cornerRadius = Double(rx * m.a)
                return n
            }
            return pathNode(e, [roundedRect(r, rx: rx, ry: ry)], ctm: m, evenOdd: fillRule == "evenodd", fallback: "Rectangle")
        case "circle", "ellipse":
            let cx = num("cx"), cy = num("cy")
            let rx = e.name == "circle" ? num("r") : num("rx"), ry = e.name == "circle" ? num("r") : num("ry")
            guard rx > 0, ry > 0 else { return nil }
            let r = CGRect(x: cx - rx, y: cy - ry, width: rx * 2, height: ry * 2)
            if axisAligned {
                return Node(kind: .ellipse, name: layerName(e, fallback: "Ellipse"), rect: r.applying(m))
            }
            return pathNode(e, [ellipse(r)], ctm: m, evenOdd: fillRule == "evenodd", fallback: "Ellipse")
        case "line":
            let c = Contour(points: [PathPoint(CGPoint(x: num("x1"), y: num("y1"))), PathPoint(CGPoint(x: num("x2"), y: num("y2")))], closed: false)
            return pathNode(e, [c], ctm: m, evenOdd: fillRule == "evenodd", fallback: "Line")
        case "polyline", "polygon":
            let v = numbers(a["points"] ?? "")
            var pts: [PathPoint] = []
            var i = 0
            while i + 1 < v.count { pts.append(PathPoint(CGPoint(x: v[i], y: v[i + 1]))); i += 2 }
            guard pts.count >= 2 else { return nil }
            return pathNode(e, [Contour(points: pts, closed: e.name == "polygon")], ctm: m, evenOdd: fillRule == "evenodd", fallback: e.name == "polygon" ? "Polygon" : "Vector")
        case "path":
            var parser = PathDataParser()
            let contours = parser.parse(a["d"] ?? "")
            return pathNode(e, contours, ctm: m, evenOdd: fillRule == "evenodd", fallback: "Vector")
        default:
            return nil
        }
    }

    private func pathNode(_ e: XMLTree.Element, _ contours: [Contour], ctm m: CGAffineTransform, evenOdd: Bool, fallback: String) -> Node? {
        var cs = contours.filter { $0.points.count >= 2 }.map { $0.applying(m) }
        guard !cs.isEmpty else { return nil }
        if evenOdd { cs = Contour.orientForNonzero(cs) }
        var points: [PathPoint] = []
        var starts: [Int] = []
        for c in cs {
            if !points.isEmpty { starts.append(points.count) }
            points += c.points
        }
        let flags = cs.map(\.closed)
        var n = Node(kind: .path, name: layerName(e, fallback: fallback), rect: .zero)
        n.path = VectorPath(points: points, closed: flags.count == 1 ? flags[0] : false,
                            contourStarts: starts.isEmpty ? nil : starts, closedContours: flags.count > 1 ? flags : nil)
        n.x = 0; n.y = 0; n.width = 0; n.height = 0
        Editor.normalizePath(&n)
        return n
    }

    private func roundedRect(_ r: CGRect, rx: CGFloat, ry: CGFloat) -> Contour {
        guard rx > 0, ry > 0 else {
            return Contour(points: [
                PathPoint(CGPoint(x: r.minX, y: r.minY)), PathPoint(CGPoint(x: r.maxX, y: r.minY)),
                PathPoint(CGPoint(x: r.maxX, y: r.maxY)), PathPoint(CGPoint(x: r.minX, y: r.maxY))], closed: true)
        }
        let k: CGFloat = 0.552_284_749_8
        let kx = rx * k, ky = ry * k
        let (x0, x1, y0, y1) = (r.minX, r.maxX, r.minY, r.maxY)
        return Contour(points: [
            PathPoint(CGPoint(x: x0 + rx, y: y0), inC: CGPoint(x: x0 + rx - kx, y: y0)),
            PathPoint(CGPoint(x: x1 - rx, y: y0), outC: CGPoint(x: x1 - rx + kx, y: y0)),
            PathPoint(CGPoint(x: x1, y: y0 + ry), inC: CGPoint(x: x1, y: y0 + ry - ky)),
            PathPoint(CGPoint(x: x1, y: y1 - ry), outC: CGPoint(x: x1, y: y1 - ry + ky)),
            PathPoint(CGPoint(x: x1 - rx, y: y1), inC: CGPoint(x: x1 - rx + kx, y: y1)),
            PathPoint(CGPoint(x: x0 + rx, y: y1), outC: CGPoint(x: x0 + rx - kx, y: y1)),
            PathPoint(CGPoint(x: x0, y: y1 - ry), inC: CGPoint(x: x0, y: y1 - ry + ky)),
            PathPoint(CGPoint(x: x0, y: y0 + ry), outC: CGPoint(x: x0, y: y0 + ry - ky)),
        ], closed: true)
    }

    private func ellipse(_ r: CGRect) -> Contour {
        let k: CGFloat = 0.552_284_749_8
        let cx = r.midX, cy = r.midY, rx = r.width / 2, ry = r.height / 2
        return Contour(points: [
            PathPoint(CGPoint(x: cx + rx, y: cy), inC: CGPoint(x: cx + rx, y: cy - ry * k), outC: CGPoint(x: cx + rx, y: cy + ry * k)),
            PathPoint(CGPoint(x: cx, y: cy + ry), inC: CGPoint(x: cx + rx * k, y: cy + ry), outC: CGPoint(x: cx - rx * k, y: cy + ry)),
            PathPoint(CGPoint(x: cx - rx, y: cy), inC: CGPoint(x: cx - rx, y: cy + ry * k), outC: CGPoint(x: cx - rx, y: cy - ry * k)),
            PathPoint(CGPoint(x: cx, y: cy - ry), inC: CGPoint(x: cx - rx * k, y: cy - ry), outC: CGPoint(x: cx + rx * k, y: cy - ry)),
        ], closed: true)
    }

    // MARK: Paint

    private func paint(_ n: inout Node, style s: Style, ctm m: CGAffineTransform, element e: XMLTree.Element) {
        let scale = sqrt(abs(m.a * m.d - m.b * m.c))
        let isLine = e.name == "line"
        if !isLine, var p = paint(s.fill, color: s.color, opacity: s.fillOpacity) { p.isEnabled = true; n.fills = [p] }
        if var p = paint(s.stroke, color: s.color, opacity: s.strokeOpacity), s.strokeWidth > 0 {
            p.isEnabled = true
            var stroke = Stroke(color: p.color, width: s.strokeWidth * Double(scale), align: .center)
            stroke.dash = s.dash * Double(scale)
            stroke.cap = s.cap
            stroke.join = s.join
            n.strokes = [stroke]
        }
    }

    /// A paint from an SVG paint value; nil for none.
    private func paint(_ value: String, color: String, opacity: Double) -> Paint? {
        let v = value.trimmingCharacters(in: .whitespaces)
        if v == "none" || v == "transparent" || v.isEmpty { return nil }
        if v.hasPrefix("url(") {
            let id = v.dropFirst(4).prefix { $0 != ")" }.trimmingCharacters(in: CharacterSet(charactersIn: "#'\" "))
            if let g = byID[id], var p = gradient(g) {
                p.stops = p.stops.map { GradientStop(position: $0.position, color: $0.color.withAlpha($0.color.a * opacity)) }
                p.color = p.stops.first?.color ?? p.color
                return p
            }
            // A fallback colour may follow the url: "url(#g) red".
            let rest = v.drop { $0 != ")" }.dropFirst().trimmingCharacters(in: .whitespaces)
            return rest.isEmpty ? Paint(.black.withAlpha(opacity)) : paint(rest, color: color, opacity: opacity)
        }
        let c = v == "currentColor" ? color : v
        guard let rgba = Self.color(c) else { return Paint(.black.withAlpha(opacity)) }
        return Paint(rgba.withAlpha(rgba.a * opacity))
    }

    private func gradient(_ e: XMLTree.Element) -> Paint? {
        // Stops may live on a referenced gradient (xlink:href).
        var stopsSource = e
        for _ in 0..<8 where stopsSource.children.allSatisfy({ $0.name != "stop" }) {
            guard let ref = stopsSource.attributes["href"] ?? stopsSource.attributes["xlink:href"],
                  let next = byID[String(ref.drop { $0 == "#" })] else { break }
            stopsSource = next
        }
        var stops: [GradientStop] = []
        for s in stopsSource.children where s.name == "stop" {
            let p = properties(s)
            var offset = p["offset"].map { $0.hasSuffix("%") ? (Double($0.dropLast()) ?? 0) / 100 : Double($0) ?? 0 } ?? 0
            offset = min(max(offset, stops.last?.position ?? 0), 1)
            let base = Self.color(p["stop-color"] ?? "black") ?? .black
            stops.append(GradientStop(position: offset, color: base.withAlpha(base.a * (Double(p["stop-opacity"] ?? "") ?? 1))))
        }
        guard let first = stops.first else { return nil }
        var paint = Paint(first.color)
        paint.stops = stops.count == 1 ? [first, GradientStop(position: 1, color: first.color)] : stops
        if e.name == "radialGradient" {
            paint.kind = .radial
        } else if e.name == "linearGradient" {
            paint.kind = .linear
            let a = e.attributes
            func frac(_ k: String, _ d: Double) -> Double {
                guard let s = a[k] else { return d }
                return s.hasSuffix("%") ? (Double(s.dropLast()) ?? d * 100) / 100 : Double(s) ?? d
            }
            let dx = frac("x2", 1) - frac("x1", 0), dy = frac("y2", 0) - frac("y1", 0)
            paint.angle = (dx == 0 && dy == 0) ? 0 : atan2(dy, dx) * 180 / .pi
        } else {
            return nil
        }
        return paint
    }

    // MARK: Styles

    /// Presentation attributes merged with CSS rules and the inline `style` (highest wins).
    private func properties(_ e: XMLTree.Element) -> [String: String] {
        var out = e.attributes
        var selectors: [String] = [e.name]
        if let cls = e.attributes["class"] { selectors += cls.split(separator: " ").map { "." + $0 } }
        if let id = e.attributes["id"] { selectors.append("#" + id) }
        for sel in selectors { for (k, v) in cssRules[sel] ?? [:] { out[k] = v } }
        if let inline = e.attributes["style"] { for (k, v) in Self.declarations(inline) { out[k] = v } }
        return out
    }

    private func apply(_ e: XMLTree.Element, to s: inout Style) {
        let p = properties(e)
        if let v = p["color"], v != "inherit" { s.color = v }
        if let v = p["fill"], v != "inherit" { s.fill = v }
        if let v = p["stroke"], v != "inherit" { s.stroke = v }
        if let v = p["fill-opacity"].flatMap(Double.init) { s.fillOpacity = v }
        if let v = p["stroke-opacity"].flatMap(Double.init) { s.strokeOpacity = v }
        if let v = length(p["stroke-width"]) { s.strokeWidth = Double(v) }
        if let v = p["fill-rule"] { s.fillRule = v.trimmingCharacters(in: .whitespaces) }
        if let v = p["stroke-linecap"].flatMap({ StrokeCap(rawValue: $0.trimmingCharacters(in: .whitespaces)) }) { s.cap = v }
        if let v = p["stroke-linejoin"].map({ $0.trimmingCharacters(in: .whitespaces) }) {
            // miter-clip and arcs are SVG 2 extras; treat them as their closest relative.
            switch v {
            case "round": s.join = .round
            case "bevel": s.join = .bevel
            case "miter", "miter-clip", "arcs": s.join = .miter
            default: break
            }
        }
        if let v = p["stroke-dasharray"] { s.dash = v == "none" ? 0 : Double(numbers(v).first ?? 0) }
    }

    private mutating func parseCSS(_ css: String) {
        // Simple "selector, selector { decl; decl }" rules; enough for exported icons.
        var rest = Substring(css.replacingOccurrences(of: "/\\*.*?\\*/", with: "", options: .regularExpression))
        while let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") {
            let decls = Self.declarations(String(rest[rest.index(after: open)..<close]))
            for sel in rest[..<open].split(separator: ",") {
                let key = sel.trimmingCharacters(in: .whitespacesAndNewlines)
                cssRules[key, default: [:]].merge(decls) { _, new in new }
            }
            rest = rest[rest.index(after: close)...]
        }
    }

    static func declarations(_ s: String) -> [String: String] {
        var out: [String: String] = [:]
        for decl in s.split(separator: ";") {
            let parts = decl.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            out[parts[0].trimmingCharacters(in: .whitespaces)] = parts[1]
                .replacingOccurrences(of: "!important", with: "").trimmingCharacters(in: .whitespaces)
        }
        return out
    }

    // MARK: Values

    static func color(_ s: String) -> RGBA? {
        let v = s.trimmingCharacters(in: .whitespaces).lowercased()
        if v.hasPrefix("#") {
            var hex = String(v.dropFirst())
            if hex.count == 4 { hex = hex.map { "\($0)\($0)" }.joined() }   // #rgba
            return RGBA(hex: hex)
        }
        if v.hasPrefix("rgb") {
            let inner = v.drop { $0 != "(" }.dropFirst().prefix { $0 != ")" }
            let parts = inner.split { $0 == "," || $0 == " " || $0 == "/" }.map(String.init)
            guard parts.count >= 3 else { return nil }
            func channel(_ p: String) -> Double { p.hasSuffix("%") ? (Double(p.dropLast()) ?? 0) / 100 : (Double(p) ?? 0) / 255 }
            let alpha = parts.count > 3 ? (parts[3].hasSuffix("%") ? (Double(parts[3].dropLast()) ?? 100) / 100 : Double(parts[3]) ?? 1) : 1
            return RGBA(channel(parts[0]), channel(parts[1]), channel(parts[2]), alpha)
        }
        return namedColors[v].flatMap { RGBA(hex: $0) }
    }

    static let namedColors: [String: String] = [
        "black": "000000", "white": "FFFFFF", "red": "FF0000", "green": "008000", "blue": "0000FF",
        "yellow": "FFFF00", "orange": "FFA500", "purple": "800080", "gray": "808080", "grey": "808080",
        "silver": "C0C0C0", "maroon": "800000", "navy": "000080", "teal": "008080", "olive": "808000",
        "lime": "00FF00", "aqua": "00FFFF", "cyan": "00FFFF", "fuchsia": "FF00FF", "magenta": "FF00FF",
        "pink": "FFC0CB", "brown": "A52A2A", "gold": "FFD700", "indigo": "4B0082", "violet": "EE82EE",
        "darkgray": "A9A9A9", "darkgrey": "A9A9A9", "lightgray": "D3D3D3", "lightgrey": "D3D3D3",
        "tomato": "FF6347", "coral": "FF7F50", "salmon": "FA8072", "crimson": "DC143C", "skyblue": "87CEEB",
    ]

    /// A length in user units; "px" and "pt" are accepted, percentages are not.
    func length(_ s: String?) -> CGFloat? {
        guard var v = s?.trimmingCharacters(in: .whitespaces), !v.isEmpty, !v.hasSuffix("%") else { return nil }
        var scale: CGFloat = 1
        if v.hasSuffix("px") { v.removeLast(2) } else if v.hasSuffix("pt") { v.removeLast(2); scale = 4.0 / 3 }
        return Double(v).map { CGFloat($0) * scale }
    }

    func numbers(_ s: String) -> [CGFloat] {
        var scanner = NumberScanner(Array(s.utf8))
        var out: [CGFloat] = []
        while let n = scanner.number() { out.append(n) }
        return out
    }

    func parseTransform(_ s: String) -> CGAffineTransform {
        // A list applies right to left: "translate(…) scale(…)" scales first.
        var result = CGAffineTransform.identity
        var rest = Substring(s)
        while let open = rest.firstIndex(of: "("), let close = rest[open...].firstIndex(of: ")") {
            let name = rest[..<open].trimmingCharacters(in: CharacterSet(charactersIn: " ,\n\t")).lowercased()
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
}

// MARK: - Contours

struct Contour {
    var points: [PathPoint]
    var closed: Bool

    func applying(_ m: CGAffineTransform) -> Contour {
        Contour(points: points.map { PathPoint($0.p.applying(m), inC: $0.inC?.applying(m), outC: $0.outC?.applying(m)) }, closed: closed)
    }

    var reversed: Contour {
        Contour(points: points.reversed().map { PathPoint($0.p, inC: $0.outC, outC: $0.inC) }, closed: closed)
    }

    /// A polygon through the curve, for area and containment tests.
    var polyline: [CGPoint] {
        var out: [CGPoint] = []
        let n = points.count
        for i in 0..<(closed ? n : n - 1) {
            let c = Cubic(from: points[i], to: points[(i + 1) % n])
            for k in 0..<(c.isLine ? 1 : 12) { out.append(c.point(at: CGFloat(k) / (c.isLine ? 1 : 12))) }
        }
        return out
    }

    var signedArea: CGFloat {
        let p = polyline
        guard p.count > 2 else { return 0 }
        var a: CGFloat = 0
        for i in p.indices { let q = p[(i + 1) % p.count]; a += p[i].x * q.y - q.x * p[i].y }
        return a / 2
    }

    /// Re-orients nested closed contours so that filling with the nonzero rule gives the
    /// even-odd result: each contour winds opposite to the one around it.
    static func orientForNonzero(_ contours: [Contour]) -> [Contour] {
        let shapes = contours.map { c -> CGPath in
            let path = CGMutablePath()
            path.addLines(between: c.polyline)
            path.closeSubpath()
            return path
        }
        return contours.enumerated().map { i, c in
            guard c.closed, let probe = c.polyline.first else { return c }
            let depth = shapes.indices.filter { $0 != i && contours[$0].closed && shapes[$0].contains(probe) }.count
            let wantPositive = depth % 2 == 0
            return (c.signedArea > 0) == wantPositive ? c : c.reversed
        }
    }
}

// MARK: - Path data

/// Reads SVG path data (every command, absolute and relative) into contours of cubic
/// Béziers. Quadratics are raised to cubics and elliptical arcs are split into ≤90° cubic
/// pieces, both exactly or to within a tiny fraction of a pixel.
struct PathDataParser {
    private var contours: [Contour] = []
    private var current: [PathPoint] = []
    private var pen = CGPoint.zero
    private var start = CGPoint.zero
    private var lastCubicControl: CGPoint?
    private var lastQuadControl: CGPoint?

    mutating func parse(_ d: String) -> [Contour] {
        var s = NumberScanner(Array(d.utf8))
        var command: UInt8 = 0
        while true {
            s.skipSeparators()
            guard let c = s.peek() else { break }
            if NumberScanner.isCommand(c) { command = c; s.advance() } else if command == 0 { s.advance(); continue }
            let rel = command >= 97   // lowercase
            func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { rel ? CGPoint(x: pen.x + x, y: pen.y + y) : CGPoint(x: x, y: y) }
            switch command | 0x20 {   // lowercase for matching
            case UInt8(ascii: "m"):
                guard let x = s.number(), let y = s.number() else { command = 0; continue }
                finish(closed: false)
                pen = pt(x, y); start = pen
                current = [PathPoint(pen)]
                // Further pairs after a moveto are implicit linetos.
                command = rel ? UInt8(ascii: "l") : UInt8(ascii: "L")
                clearControls()
            case UInt8(ascii: "z"):
                close()
                command = 0
            case UInt8(ascii: "l"):
                guard let x = s.number(), let y = s.number() else { command = 0; continue }
                line(to: pt(x, y))
            case UInt8(ascii: "h"):
                guard let x = s.number() else { command = 0; continue }
                line(to: CGPoint(x: rel ? pen.x + x : x, y: pen.y))
            case UInt8(ascii: "v"):
                guard let y = s.number() else { command = 0; continue }
                line(to: CGPoint(x: pen.x, y: rel ? pen.y + y : y))
            case UInt8(ascii: "c"):
                guard let x1 = s.number(), let y1 = s.number(), let x2 = s.number(), let y2 = s.number(),
                      let x = s.number(), let y = s.number() else { command = 0; continue }
                cubic(pt(x1, y1), pt(x2, y2), pt(x, y))
            case UInt8(ascii: "s"):
                guard let x2 = s.number(), let y2 = s.number(), let x = s.number(), let y = s.number() else { command = 0; continue }
                let c1 = lastCubicControl.map { pen * 2 - $0 } ?? pen
                cubic(c1, pt(x2, y2), pt(x, y))
            case UInt8(ascii: "q"):
                guard let x1 = s.number(), let y1 = s.number(), let x = s.number(), let y = s.number() else { command = 0; continue }
                quad(pt(x1, y1), pt(x, y))
            case UInt8(ascii: "t"):
                guard let x = s.number(), let y = s.number() else { command = 0; continue }
                let q = lastQuadControl.map { pen * 2 - $0 } ?? pen
                quad(q, pt(x, y))
            case UInt8(ascii: "a"):
                guard let rx = s.number(), let ry = s.number(), let rot = s.number(),
                      let large = s.flag(), let sweep = s.flag(), let x = s.number(), let y = s.number() else { command = 0; continue }
                arc(rx: rx, ry: ry, rotation: rot, large: large, sweep: sweep, to: pt(x, y))
            default:
                s.advance()
            }
        }
        finish(closed: false)
        return contours
    }

    private mutating func clearControls() { lastCubicControl = nil; lastQuadControl = nil }

    private mutating func beginIfNeeded() {
        if current.isEmpty { current = [PathPoint(pen)]; start = pen }
    }

    private mutating func line(to p: CGPoint) {
        beginIfNeeded()
        current.append(PathPoint(p))
        pen = p
        clearControls()
    }

    private mutating func cubic(_ c1: CGPoint, _ c2: CGPoint, _ p: CGPoint) {
        beginIfNeeded()
        // A control on its own anchor adds nothing; leave it out so corners stay corners.
        if c1 != pen { current[current.count - 1].outC = c1 }
        current.append(PathPoint(p, inC: c2 == p ? nil : c2))
        pen = p
        lastCubicControl = c2
        lastQuadControl = nil
    }

    private mutating func quad(_ q: CGPoint, _ p: CGPoint) {
        let c1 = pen + (q - pen) * (2.0 / 3), c2 = p + (q - p) * (2.0 / 3)
        cubic(c1, c2, p)
        lastCubicControl = nil
        lastQuadControl = q
    }

    private mutating func close() {
        guard !current.isEmpty else { pen = start; return }
        finish(closed: true)
        pen = start
        clearControls()
    }

    private mutating func finish(closed: Bool) {
        defer { current = [] }
        var pts = current
        guard pts.count >= 2 else { return }
        if closed, pts.count > 2, let first = pts.first, let last = pts.last, first.p.distance(to: last.p) < 1e-6 {
            // An explicit segment back to the start: merge the duplicate anchor.
            pts[0].inC = last.inC
            pts.removeLast()
        }
        contours.append(Contour(points: pts, closed: closed))
    }

    /// Endpoint arc → center parameterisation (SVG spec F.6.5), then ≤90° cubic pieces.
    private mutating func arc(rx rxIn: CGFloat, ry ryIn: CGFloat, rotation: CGFloat, large: Bool, sweep: Bool, to p: CGPoint) {
        let p0 = pen
        var rx = abs(rxIn), ry = abs(ryIn)
        guard rx > 1e-9, ry > 1e-9, p0 != p else { line(to: p); return }
        let phi = rotation * .pi / 180, cosP = cos(phi), sinP = sin(phi)
        let dx = (p0.x - p.x) / 2, dy = (p0.y - p.y) / 2
        let x1 = cosP * dx + sinP * dy, y1 = -sinP * dx + cosP * dy
        let lambda = (x1 * x1) / (rx * rx) + (y1 * y1) / (ry * ry)
        if lambda > 1 { rx *= sqrt(lambda); ry *= sqrt(lambda) }
        let num = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1
        let den = rx * rx * y1 * y1 + ry * ry * x1 * x1
        var coef = sqrt(max(0, num / den))
        if large == sweep { coef = -coef }
        let cxp = coef * rx * y1 / ry, cyp = -coef * ry * x1 / rx
        let cx = cosP * cxp - sinP * cyp + (p0.x + p.x) / 2
        let cy = sinP * cxp + cosP * cyp + (p0.y + p.y) / 2
        func angle(_ ux: CGFloat, _ uy: CGFloat, _ vx: CGFloat, _ vy: CGFloat) -> CGFloat {
            let a = atan2(ux * vy - uy * vx, ux * vx + uy * vy)
            return a
        }
        let theta1 = angle(1, 0, (x1 - cxp) / rx, (y1 - cyp) / ry)
        var delta = angle((x1 - cxp) / rx, (y1 - cyp) / ry, (-x1 - cxp) / rx, (-y1 - cyp) / ry)
        if !sweep && delta > 0 { delta -= 2 * .pi } else if sweep && delta < 0 { delta += 2 * .pi }
        let pieces = max(1, Int(ceil(abs(delta) / (.pi / 2) - 1e-9)))
        let step = delta / CGFloat(pieces)
        let k = 4.0 / 3 * tan(step / 4)
        func point(_ t: CGFloat) -> CGPoint {
            CGPoint(x: cx + rx * cos(t) * cosP - ry * sin(t) * sinP, y: cy + rx * cos(t) * sinP + ry * sin(t) * cosP)
        }
        func derivative(_ t: CGFloat) -> CGPoint {
            CGPoint(x: -rx * sin(t) * cosP - ry * cos(t) * sinP, y: -rx * sin(t) * sinP + ry * cos(t) * cosP)
        }
        var t = theta1
        for i in 0..<pieces {
            let t2 = t + step
            let a = point(t), b = i == pieces - 1 ? p : point(t2)
            cubic(a + derivative(t) * k, b - derivative(t2) * k, b)
            t = t2
        }
        clearControls()
    }
}

/// Scans SVG number lists: "1-2", ".5.5", "1e-3", commas and whitespace all separate.
struct NumberScanner {
    private let bytes: [UInt8]
    private var i = 0

    init(_ bytes: [UInt8]) { self.bytes = bytes }

    static func isCommand(_ c: UInt8) -> Bool {
        let commands: Set<UInt8> = Set("MmZzLlHhVvCcSsQqTtAa".utf8)
        return commands.contains(c)
    }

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

    mutating func number() -> CGFloat? {
        skipSeparators()
        let begin = i
        if i < bytes.count, bytes[i] == 43 || bytes[i] == 45 { i += 1 }   // + -
        var digits = false, dot = false
        while i < bytes.count {
            let c = bytes[i]
            if c >= 48 && c <= 57 { digits = true; i += 1 }
            else if c == 46 && !dot { dot = true; i += 1 }
            else { break }
        }
        guard digits else { i = begin; return nil }
        if i < bytes.count, bytes[i] == 101 || bytes[i] == 69 {   // e E
            var j = i + 1
            if j < bytes.count, bytes[j] == 43 || bytes[j] == 45 { j += 1 }
            if j < bytes.count, bytes[j] >= 48 && bytes[j] <= 57 {
                i = j
                while i < bytes.count, bytes[i] >= 48 && bytes[i] <= 57 { i += 1 }
            }
        }
        return Double(String(decoding: bytes[begin..<i], as: UTF8.self)).map { CGFloat($0) }
    }
}
