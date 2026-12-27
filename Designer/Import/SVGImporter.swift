import CoreGraphics
import Foundation

/// Turns SVG markup into editable layers, the way Figma and Sketch paste SVG.
///
/// - Shapes: `<path>`, `<polyline>`, `<polygon>`, `<line>` become vector paths; `<rect>`,
///   `<circle>` and `<ellipse>` stay native shapes (rotated and flipped ones too) unless a skew
///   or an elliptical corner forces them into paths. `rx`/`ry` become the corner radius.
/// - Structure: `<g>`, `<a>`, `<switch>`, nested `<svg>`, `<use>` and `<symbol>` (instanced,
///   with `viewBox`/`preserveAspectRatio`). Every transform — `matrix`, `translate`, `scale`,
///   `rotate`, `skewX`, `skewY` — is baked into the geometry, which is exact for Béziers; the
///   root `viewBox` and lengths in `px`, `pt`, `pc`, `mm`, `cm`, `in`, `em`, `ex` and `%` follow.
/// - Style: presentation attributes, inline `style` and `<style>` CSS (type, class, id,
///   compound, descendant and child selectors with specificity), inheritance, `currentColor`,
///   fill/stroke with opacities, `fill-rule="evenodd"` (kept by re-orienting nested contours),
///   stroke width, caps, joins and dashes, `mix-blend-mode`.
/// - Paint: solid, linear and radial gradients (`gradientUnits`, `gradientTransform`, `href`
///   inheritance) mapped to Designer's gradient handles.
/// - Clipping: `clip-path` becomes a mask layer inside a group. `<mask>` is approximated by the
///   outline of its non-black content (luminance fades are lost).
/// - Pictures: `<image>` with data URIs and relative file paths.
/// - Text: `<text>`/`<tspan>` become text layers with runs, lines, anchors and font styling.
/// - Filters: `feDropShadow`, Gaussian-blur drop and inner shadows (including the chains Figma
///   and Designer write) and layer blur become shadows and layer blur.
///
/// Anything else is skipped and counted (`Result.skipped`).
nonisolated enum SVGImporter {
    struct Options {
        /// Where relative `<image href>` paths resolve from; nil loads no files.
        var baseURL: URL?
        /// Stops a hostile file from expanding without bound (`<use>` chains and the like).
        var maxElements = 400_000
        /// How deep `<image>` markup may nest SVG inside SVG.
        var nesting = 0

        /// The size to import at, in place of the file's own. One alone keeps the proportions.
        var width: CGFloat?
        var height: CGFloat?

        init(baseURL: URL? = nil, width: CGFloat? = nil, height: CGFloat? = nil) {
            self.baseURL = baseURL; self.width = width; self.height = height
        }
    }

    /// Where a text layer's anchor sits on the page; `finalizeText` positions the layer once its
    /// size is known.
    struct TextPlacement {
        /// The `<text>` anchor (x, y of the first baseline) in page coordinates.
        var anchor: CGPoint
        var rotation: Double
        /// 0 for `text-anchor: start`, 0.5 for `middle`, 1 for `end`.
        var alignFactor: CGFloat
    }

    struct Result {
        /// Every imported node in paint order (parents before children), page coordinates
        /// relative to the SVG viewport's top-left corner.
        var nodes: [Node]
        /// Nodes with no parent in the import.
        var roots: [UUID]
        /// The viewport size.
        var size: CGSize
        var name: String?
        /// Where the viewport's top-left corner sat in the file's own coordinates (the `viewBox`
        /// origin), so "paste in place" can return the artwork to where it came from.
        var origin: CGPoint = .zero
        /// Picture bytes the nodes refer to.
        var assets: [UUID: Data] = [:]
        /// Text layers waiting for their size (see `SVGImporter.finalizeText`).
        var textPlacements: [UUID: TextPlacement] = [:]
        /// Elements that could not be imported, by element name.
        var skipped: [String: Int] = [:]
        /// Things that imported approximately ("Masks use the outline of their content").
        var notes: [String] = []

        var skippedCount: Int { skipped.values.reduce(0, +) }

        /// One line for the user, or nil when everything came through.
        var summary: String? {
            guard skippedCount > 0 else { return nil }
            let detail = skipped.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
                .prefix(3).map { $0.value > 1 ? "\($0.key) ×\($0.value)" : $0.key }.joined(separator: ", ")
            return "\(skippedCount) element\(skippedCount == 1 ? "" : "s") not imported (\(detail))"
        }
    }

    static func looksLikeSVG(_ string: String) -> Bool {
        string.range(of: "<svg", options: .caseInsensitive) != nil
    }

    static func parse(_ string: String, options: Options = Options()) -> Result? {
        guard let data = string.data(using: .utf8) else { return nil }
        return parse(data, options: options)
    }

    static func parse(_ data: Data, options: Options = Options()) -> Result? {
        guard let root = XMLTree.parse(data), let svg = root.first(named: "svg") else { return nil }
        let builder = SVGBuilder(root: svg, options: options)
        builder.run()
        guard !builder.nodes.isEmpty else { return nil }
        return builder.result(name: svg.attributes["id"])
    }
}

// MARK: - Inherited style

/// The presentation state that flows from parent to child.
nonisolated struct SVGStyle {
    var fill = "black"
    var fillOpacity = 1.0
    var fillRule = "nonzero"
    var stroke = "none"
    var strokeOpacity = 1.0
    var strokeWidth: CGFloat = 1
    var dashes: [CGFloat] = []
    var cap: StrokeCap = .butt
    var join: StrokeJoin = .miter
    var miterLimit: CGFloat = 4
    var color = "black"
    var hidden = false
    // Text.
    var fontFamily = ""
    var fontSize: CGFloat = 16
    var fontWeight = 400
    var italic = false
    var letterSpacing: CGFloat = 0
    var anchor = "start"
    var underline = false
    var strikethrough = false
}

// MARK: - Builder

/// Builds one import. A class so the many helpers (spread over several files) share its state
/// without threading it through every call.
nonisolated final class SVGBuilder {
    typealias Element = XMLTree.Element

    /// What flows down the tree.
    struct Ctx {
        var ctm: CGAffineTransform
        var style: SVGStyle
        var parent: UUID?
        var viewport: CGSize
        /// Opacity of flattened ancestors, which the next layer carries.
        var opacity = 1.0
        /// The name of a flattened group, handed to its only child.
        var name: String?
        /// A filter of a flattened group, handed to its only child.
        var filter: SVGFilterEffects?
        var depth = 0
    }

    let root: Element
    let options: SVGImporter.Options
    var nodes: [Node] = []
    var roots: [UUID] = []
    var size = CGSize(width: 100, height: 100)
    var origin = CGPoint.zero
    var assets: [UUID: Data] = [:]
    var assetIDs: [Data: UUID] = [:]
    var placements: [UUID: SVGImporter.TextPlacement] = [:]
    var skipped: [String: Int] = [:]
    var notes: [String] = []
    var byID: [String: Element] = [:]
    var sheet = SVGStylesheet()
    private var propertyCache: [ObjectIdentifier: [String: String]] = [:]
    private var visited = 0
    private var truncated = false
    private var useStack: [ObjectIdentifier] = []

    static let shapeNames: Set<String> = ["path", "rect", "circle", "ellipse", "line", "polyline", "polygon"]
    static let containerNames: Set<String> = ["g", "a", "switch", "svg", "use"]
    /// Elements that carry no picture of their own (or nothing we could use): never counted as lost.
    static let silentNames: Set<String> = [
        "defs", "symbol", "style", "title", "desc", "metadata", "script", "linearGradient", "radialGradient", "stop",
        "clipPath", "mask", "filter", "marker", "pattern", "animate", "animateTransform", "animateMotion", "set",
        "font", "font-face", "glyph", "missing-glyph", "view", "cursor", "color-profile", "tspan", "textPath",
        "a:audio", "feBlend", "feColorMatrix", "feComposite", "feFlood", "feGaussianBlur", "feOffset", "feMerge",
        "feMergeNode", "feMorphology", "feTurbulence", "feDisplacementMap", "feDropShadow", "feImage", "feTile",
        "feComponentTransfer", "feFuncR", "feFuncG", "feFuncB", "feFuncA", "feConvolveMatrix", "feSpecularLighting",
        "feDiffuseLighting", "feDistantLight", "fePointLight", "feSpotLight", "namedview",
    ]

    init(root: Element, options: SVGImporter.Options) {
        self.root = root
        self.options = options
        root.walk { e in
            if let id = e.attributes["id"], byID[id] == nil { byID[id] = e }
            if e.name == "style", let type = e.attributes["type"], !type.isEmpty, type != "text/css" { return }
            if e.name == "style" { sheet.add(css: e.text) }
        }
    }

    // MARK: Entry

    func run() {
        let a = properties(root)
        var vb = (a["viewBox"] ?? a["viewbox"]).map(SVGValues.numbers) ?? []
        var w = SVGValues.length(a["width"], reference: 0), h = SVGValues.length(a["height"], reference: 0)
        var hasW = a["width"].map { !$0.hasSuffix("%") } ?? false, hasH = a["height"].map { !$0.hasSuffix("%") } ?? false
        if options.width != nil || options.height != nil {
            // Sized like an <img>: the whole picture fits the new size. Without a viewBox, what
            // scales is the size the file gave itself.
            if vb.count != 4 { vb = [0, 0, (hasW ? w : nil) ?? 100, (hasH ? h : nil) ?? 100] }
            w = options.width; h = options.height
            hasW = w != nil; hasH = h != nil
        }
        var ctm = CGAffineTransform.identity
        if vb.count == 4, vb[2] > 0, vb[3] > 0 {
            let vw = vb[2], vh = vb[3]
            let width = hasW ? (w ?? vw) : (hasH ? (h ?? vh) * vw / vh : vw)
            let height = hasH ? (h ?? vh) : (hasW ? width * vh / vw : vh)
            size = CGSize(width: width, height: height)
            ctm = SVGValues.viewBoxTransform(viewBox: vb, size: size, preserveAspectRatio: a["preserveAspectRatio"])
            if abs(ctm.a - 1) < 1e-9, abs(ctm.d - 1) < 1e-9 { origin = CGPoint(x: vb[0], y: vb[1]) }
        } else {
            size = CGSize(width: (hasW ? w : nil) ?? 100, height: (hasH ? h : nil) ?? 100)
        }
        var style = SVGStyle()
        let viewport = vb.count == 4 ? CGSize(width: vb[2], height: vb[3]) : size
        var ctx = Ctx(ctm: ctm, style: style, parent: nil, viewport: viewport)
        applyStyle(a, to: &style, ctx: ctx)
        ctx.style = style
        ctx.opacity = SVGValues.fraction(a["opacity"]).map { min(max($0, 0), 1) } ?? 1
        for c in root.children { roots += visit(c, ctx) }
        fitGroups()
        if truncated { note("Very large file: import stopped at \(options.maxElements) elements") }
    }

    func result(name: String?) -> SVGImporter.Result {
        var r = SVGImporter.Result(nodes: nodes, roots: roots, size: size, name: name)
        r.origin = origin
        r.assets = assets
        r.textPlacements = placements
        r.skipped = skipped
        r.notes = notes
        return r
    }

    func note(_ s: String) { if !notes.contains(s) { notes.append(s) } }

    // MARK: Styles

    /// Presentation attributes, then CSS rules (by specificity), then the inline `style`, then
    /// `!important` rules. Cached: a `<use>`d element is asked for again and again.
    func properties(_ e: Element) -> [String: String] {
        let key = ObjectIdentifier(e)
        if let cached = propertyCache[key] { return cached }
        var out = e.attributes
        let css = sheet.declarations(for: e)
        for (k, v) in css.normal { out[k] = v }
        if let inline = e.attributes["style"] { for d in SVGValues.declarationList(inline) { out[d.name] = d.value } }
        for (k, v) in css.important { out[k] = v }
        propertyCache[key] = out
        return out
    }

    func applyStyle(_ p: [String: String], to s: inout SVGStyle, ctx: Ctx) {
        func value(_ key: String) -> String? {
            guard let v = p[key]?.trimmingCharacters(in: .whitespaces), v != "inherit", !v.isEmpty else { return nil }
            return v
        }
        let diagonal = sqrt((ctx.viewport.width * ctx.viewport.width + ctx.viewport.height * ctx.viewport.height) / 2)
        // Font size first: other lengths may be in em.
        if let v = value("font-size") {
            switch v {
            case "xx-small": s.fontSize = 9
            case "x-small": s.fontSize = 10
            case "small": s.fontSize = 13
            case "medium": s.fontSize = 16
            case "large": s.fontSize = 18
            case "x-large": s.fontSize = 24
            case "xx-large": s.fontSize = 32
            case "smaller": s.fontSize /= 1.2
            case "larger": s.fontSize *= 1.2
            default: if let l = SVGValues.length(v, reference: s.fontSize, fontSize: s.fontSize), l > 0 { s.fontSize = l }
            }
        }
        if let v = value("color") { s.color = v }
        if let v = value("fill") { s.fill = v }
        if let v = value("stroke") { s.stroke = v }
        if let v = SVGValues.fraction(value("fill-opacity")) { s.fillOpacity = min(max(v, 0), 1) }
        if let v = SVGValues.fraction(value("stroke-opacity")) { s.strokeOpacity = min(max(v, 0), 1) }
        if let v = SVGValues.length(value("stroke-width"), reference: diagonal, fontSize: s.fontSize) { s.strokeWidth = max(0, v) }
        if let v = value("fill-rule") { s.fillRule = v }
        if let v = value("stroke-linecap"), let cap = StrokeCap(rawValue: v) { s.cap = cap }
        if let v = value("stroke-linejoin") {
            // miter-clip and arcs are SVG 2 extras; treat them as their closest relative.
            switch v {
            case "round": s.join = .round
            case "bevel": s.join = .bevel
            case "miter", "miter-clip", "arcs": s.join = .miter
            default: break
            }
        }
        if let v = SVGValues.fraction(value("stroke-miterlimit")), v >= 1 { s.miterLimit = CGFloat(v) }
        if let v = value("stroke-dasharray") {
            s.dashes = v == "none" ? [] : SVGValues.lengthList(v, reference: diagonal, fontSize: s.fontSize).filter { $0 >= 0 }
            if s.dashes.allSatisfy({ $0 == 0 }) { s.dashes = [] }
        }
        if let v = value("visibility") { s.hidden = v == "hidden" || v == "collapse" }
        if let v = value("font-family") { s.fontFamily = v }
        if let v = value("font-weight") {
            switch v {
            case "normal": s.fontWeight = 400
            case "bold": s.fontWeight = 700
            case "bolder": s.fontWeight = min(900, s.fontWeight + 300)
            case "lighter": s.fontWeight = max(100, s.fontWeight - 300)
            default: if let n = Int(v) { s.fontWeight = min(max(n, 100), 900) }
            }
        }
        if let v = value("font-style") { s.italic = v == "italic" || v == "oblique" }
        if let v = SVGValues.length(value("letter-spacing"), reference: s.fontSize, fontSize: s.fontSize) { s.letterSpacing = v }
        else if value("letter-spacing") == "normal" { s.letterSpacing = 0 }
        if let v = value("text-anchor") { s.anchor = v }
        if let v = value("text-decoration-line") ?? value("text-decoration") {
            s.underline = v.contains("underline")
            s.strikethrough = v.contains("line-through")
        }
    }

    // MARK: Tree walk

    /// Imports `e` and returns the IDs of the top-level nodes it produced.
    func visit(_ e: Element, _ ctx: Ctx) -> [UUID] {
        guard ctx.depth < 96 else { note("Nesting deeper than 96 levels was skipped"); return [] }
        let name = e.name
        if Self.silentNames.contains(name) || name.contains(":") { return [] }
        let isShape = Self.shapeNames.contains(name)
        guard isShape || Self.containerNames.contains(name) || name == "text" || name == "image" else {
            skipped[name, default: 0] += 1
            return []
        }
        visited += 1
        if visited > options.maxElements { truncated = true; return [] }

        let props = properties(e)
        if props["display"]?.trimmingCharacters(in: .whitespaces) == "none" { return [] }
        var style = ctx.style
        applyStyle(props, to: &style, ctx: ctx)
        var m = ctx.ctm
        if let t = e.attributes["transform"] { m = SVGValues.transform(t).concatenating(m) }
        let opacity = ctx.opacity * (SVGValues.fraction(props["opacity"]).map { min(max($0, 0), 1) } ?? 1)
        let fx = effects(props, ctx: ctx)
        var c = ctx
        c.style = style

        if isShape { return visitShape(e, c, props: props, m: m, opacity: opacity, fx: fx) }
        switch name {
        case "text": return visitText(e, c, props: props, m: m, opacity: opacity, fx: fx)
        case "image": return visitImage(e, c, props: props, m: m, opacity: opacity, fx: fx)
        default: return visitContainer(e, c, props: props, m: m, opacity: opacity, fx: fx)
        }
    }

    static func isDrawable(_ e: Element) -> Bool {
        let n = e.name
        return shapeNames.contains(n) || containerNames.contains(n) || n == "text" || n == "image"
    }

    // MARK: Containers

    private func visitContainer(_ e: Element, _ ctx: Ctx, props: [String: String], m: CGAffineTransform,
                                opacity: Double, fx: Effects) -> [UUID] {
        var kids: [Element] = e.children
        var inner = m
        var innerViewport = ctx.viewport
        var pushed: ObjectIdentifier?
        defer { if pushed != nil { useStack.removeLast() } }

        switch e.name {
        case "use":
            let a = e.attributes
            guard let ref = a["href"] ?? a["xlink:href"], ref.hasPrefix("#"), let target = byID[String(ref.dropFirst())] else { return [] }
            let key = ObjectIdentifier(target)
            guard !useStack.contains(key), useStack.count < 24 else { return [] }
            useStack.append(key)
            pushed = key
            let x = SVGValues.length(a["x"], reference: ctx.viewport.width, fontSize: ctx.style.fontSize) ?? 0
            let y = SVGValues.length(a["y"], reference: ctx.viewport.height, fontSize: ctx.style.fontSize) ?? 0
            inner = CGAffineTransform(translationX: x, y: y).concatenating(m)
            if target.name == "symbol" {
                kids = target.children
                let tp = properties(target)
                if let vb = (tp["viewBox"]).map(SVGValues.numbers), vb.count == 4 {
                    let w = SVGValues.length(a["width"], reference: ctx.viewport.width, fontSize: ctx.style.fontSize) ?? ctx.viewport.width
                    let h = SVGValues.length(a["height"], reference: ctx.viewport.height, fontSize: ctx.style.fontSize) ?? ctx.viewport.height
                    inner = SVGValues.viewBoxTransform(viewBox: vb, size: CGSize(width: w, height: h), preserveAspectRatio: tp["preserveAspectRatio"]).concatenating(inner)
                    innerViewport = CGSize(width: vb[2], height: vb[3])
                }
            } else {
                kids = [target]
            }
        case "switch":
            // Only the first alternative that can render is used.
            kids = e.children.first { Self.isDrawable($0) }.map { [$0] } ?? []
        case "svg":
            let a = properties(e)
            let x = SVGValues.length(a["x"], reference: ctx.viewport.width, fontSize: ctx.style.fontSize) ?? 0
            let y = SVGValues.length(a["y"], reference: ctx.viewport.height, fontSize: ctx.style.fontSize) ?? 0
            inner = CGAffineTransform(translationX: x, y: y).concatenating(m)
            if let vb = a["viewBox"].map(SVGValues.numbers), vb.count == 4 {
                let w = SVGValues.length(a["width"], reference: ctx.viewport.width, fontSize: ctx.style.fontSize) ?? vb[2]
                let h = SVGValues.length(a["height"], reference: ctx.viewport.height, fontSize: ctx.style.fontSize) ?? vb[3]
                inner = SVGValues.viewBoxTransform(viewBox: vb, size: CGSize(width: w, height: h), preserveAspectRatio: a["preserveAspectRatio"]).concatenating(inner)
                innerViewport = CGSize(width: vb[2], height: vb[3])
            }
        default: break
        }

        let drawable = kids.filter { Self.isDrawable($0) }
        let hasClip = fx.clip != nil || fx.mask != nil
        // A single leaf can carry a group's filter itself; anything else needs the group.
        let leafChild = drawable.count == 1 && isLeafChain(drawable[0])
        let canFlatten = !hasClip && drawable.count < 2 && (fx.filter == nil || leafChild) && fx.blend == .normal
        let id = e.attributes["data-name"] ?? e.attributes["id"]

        if canFlatten {
            // A group with a single child adds nothing: flatten it, carrying its opacity (and the
            // name of a named group) down.
            var c = ctx
            c.ctm = inner
            c.viewport = innerViewport
            c.opacity = opacity
            c.depth = ctx.depth + 1
            c.name = id.map { cleanName($0) } ?? ctx.name
            if fx.filter != nil { c.filter = fx.filter }
            return kids.flatMap { visit($0, c) }
        }

        var g = Node(kind: .group, name: layerName(e, fallback: "Group"), rect: .zero)
        g.opacity = opacity
        g.blendMode = fx.blend
        g.parentID = ctx.parent
        let index = nodes.count
        nodes.append(g)
        var c = ctx
        c.ctm = inner
        c.viewport = innerViewport
        c.parent = g.id
        c.opacity = 1
        c.name = nil
        c.filter = nil
        c.depth = ctx.depth + 1
        var children: [UUID] = []
        for k in kids { children += visit(k, c) }
        if let filter = fx.filter { apply(filter, to: &nodes[index], ctm: m) }
        guard !children.isEmpty else { nodes.remove(at: index); return [] }
        let masks = clipNodes(fx, ctm: m, parent: g.id, ctx: ctx) {
            // objectBoundingBox units: the content's own bounds, back in the group's space.
            let boxes = children.compactMap { id in self.nodes.first { $0.id == id }?.aabb }
            guard let u = CGRect.union(boxes), let inv = Optional(m.inverted()) else { return nil }
            return CGRect(points: u.corners.map { $0.applying(inv) })
        }
        guard let masks else { removeSubtree(at: index, children: children); return [] }
        nodes[index].childIDs = masks + children
        return [g.id]
    }

    /// A shape, text or image, possibly inside plain single-child groups (no clip, mask or filter of
    /// their own) — what an exporter writes for a layer with its own transform.
    private func isLeafChain(_ e: Element, depth: Int = 0) -> Bool {
        if Self.shapeNames.contains(e.name) || e.name == "text" || e.name == "image" { return true }
        guard e.name == "g", depth < 8 else { return false }
        let a = properties(e)
        for key in ["filter", "clip-path", "mask", "mix-blend-mode"] { if let v = a[key], v != "none", v != "normal" { return false } }
        let inner = e.children.filter { Self.isDrawable($0) }
        return inner.count == 1 && isLeafChain(inner[0], depth: depth + 1)
    }

    /// Drops a group that turned out to draw nothing (a clip with no area), and what it holds.
    private func removeSubtree(at index: Int, children: [UUID]) {
        var dead = Set(children)
        dead.insert(nodes[index].id)
        var changed = true
        while changed {
            changed = false
            for n in nodes where n.parentID.map(dead.contains) == true && dead.insert(n.id).inserted { changed = true }
        }
        nodes.removeAll { dead.contains($0.id) }
    }

    // MARK: Layer names

    func layerName(_ e: Element, fallback: String) -> String {
        guard let raw = e.attributes["data-name"] ?? e.attributes["inkscape:label"] ?? e.attributes["id"], !raw.isEmpty,
              !Self.isGeneratedID(raw) else { return fallback }
        return cleanName(raw)
    }

    /// Ids a tool made up ("path1234", "g12") say nothing about the layer.
    private static func isGeneratedID(_ id: String) -> Bool {
        let letters = id.prefix { $0.isLetter }
        let rest = id.dropFirst(letters.count)
        guard !rest.isEmpty, rest.allSatisfy({ $0.isNumber }) else { return false }
        return ["path", "rect", "circle", "ellipse", "g", "svg", "polygon", "polyline", "line", "text", "tspan", "use", "image",
                "defs", "linearGradient", "radialGradient", "clipPath", "mask", "filter", "stop", "pattern", "symbol"].contains(String(letters))
    }

    /// Illustrator escapes characters in ids as `_x20_`; underscores stand for spaces.
    func cleanName(_ raw: String) -> String {
        var s = raw
        if s.contains("_x") {
            let re = try? NSRegularExpression(pattern: "_x([0-9A-Fa-f]{2,4})_")
            let matches = re?.matches(in: s, range: NSRange(s.startIndex..., in: s)) ?? []
            for m in matches.reversed() {
                guard let whole = Range(m.range, in: s), let hex = Range(m.range(at: 1), in: s),
                      let code = UInt32(s[hex], radix: 16), let scalar = Unicode.Scalar(code) else { continue }
                s.replaceSubrange(whole, with: String(Character(scalar)))
            }
        }
        return s.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
    }

    // MARK: Group bounds

    /// Fits every group around its children (masks narrow what their siblings show), children first.
    func fitGroups() { Self.fitGroups(&nodes) }

    static func fitGroups(_ nodes: inout [Node]) {
        var index: [UUID: Int] = [:]
        index.reserveCapacity(nodes.count)
        for (i, n) in nodes.enumerated() { index[n.id] = i }
        for i in nodes.indices.reversed() where nodes[i].kind == .group {
            var clip: CGRect?
            var boxes: [CGRect] = []
            for cid in nodes[i].childIDs {
                guard let ci = index[cid] else { continue }
                let c = nodes[ci]
                if c.isMask == true {
                    let b = c.aabb
                    clip = clip.map { $0.intersection(b) } ?? b
                    if let clip, !clip.isNull { boxes.append(clip) }
                    continue
                }
                var r = c.aabb
                if let clip { r = r.intersection(clip) }
                if !r.isNull { boxes.append(r) }
            }
            guard let u = CGRect.union(boxes) else { continue }
            nodes[i].x = u.minX; nodes[i].y = u.minY
            nodes[i].width = u.width; nodes[i].height = u.height
        }
    }
}
