import CoreGraphics
import Foundation

// Paints, strokes, effects and type: Figma's styling in Designer's terms.

nonisolated extension FigmaBuilder {
    // MARK: Colours and paints

    func color(_ v: KiwiValue?, opacity: Double = 1) -> RGBA? {
        guard let v, let r = v["r"]?.double, let g = v["g"]?.double, let b = v["b"]?.double else { return nil }
        return RGBA(r, g, b, (v["a"]?.double ?? 1) * opacity)
    }

    func stops(_ p: KiwiValue, opacity: Double) -> [GradientStop] {
        (p["stops"]?.array ?? []).compactMap { s in
            guard let c = color(s["color"], opacity: opacity) else { return nil }
            return GradientStop(position: s["position"]?.double ?? 0, color: c)
        }
    }

    /// One Figma paint as a fill; nil for kinds Designer can't show (video, emoji, patterns).
    func paint(_ p: KiwiValue, size: CGSize) -> Paint? {
        let opacity = p["opacity"]?.double ?? 1
        let visible = p["visible"]?.bool ?? true
        let type = p["type"]?.string ?? "SOLID"
        var out: Paint
        switch type {
        case "SOLID":
            guard let c = color(p["color"], opacity: opacity) else { return nil }
            out = Paint(c)
        case "GRADIENT_LINEAR", "GRADIENT_RADIAL", "GRADIENT_ANGULAR", "GRADIENT_DIAMOND":
            let s = stops(p, opacity: opacity)
            guard !s.isEmpty else { return nil }
            out = Paint(s[0].color)
            out.kind = type == "GRADIENT_LINEAR" ? .linear : type == "GRADIENT_RADIAL" ? .radial : type == "GRADIENT_ANGULAR" ? .angular : .diamond
            out.stops = s.count == 1 ? [s[0], GradientStop(position: 1, color: s[0].color)] : s
            out.handles = handles(p["transform"], kind: out.kind, size: size)
        case "IMAGE":
            guard let hash = p["image"]?["hash"]?.data, let asset = asset(forHash: hash) else {
                note("Some pictures were missing from the file")
                return nil
            }
            var mode: ImageFillMode
            var crop: CGRect?
            switch p["imageScaleMode"]?.string {
            case "FIT": mode = .fit
            case "TILE": mode = .tile
            case "STRETCH":
                // A crop. The transform maps the layer's unit square into the picture's, so its
                // inverse places the picture over the layer.
                mode = .crop
                crop = CGRect(x: 0, y: 0, width: 1, height: 1)
                if let m = CGAffineTransform(fig: p["transform"]), abs(m.a * m.d - m.b * m.c) > 1e-9 {
                    if abs(m.b) > 1e-6 || abs(m.c) > 1e-6 { note("Rotated picture crops were straightened") }
                    crop = CGRect(x: 0, y: 0, width: 1, height: 1).applying(m.inverted()).standardized
                }
            default: mode = .fill
            }
            out = .image(asset, mode: mode)
            out.imageCrop = crop
            if mode == .tile { out.imageScale = p["scale"]?.double ?? 1 }
            if opacity < 1 { out.imageOpacity = opacity }
            if let r = p["rotation"]?.double, r != 0 {
                let quarter = Int((r.truncatingRemainder(dividingBy: 360) / 90).rounded()) % 4
                if quarter != 0 { out.imageRotation = (quarter + 4) % 4 * 90 }
            }
            if let f = p["paintFilter"] {
                // Figma stores −1…1; Designer's adjustments run −100…100.
                func v(_ k: String) -> Double { (f[k]?.double ?? 0) * 100 }
                let a = ImageAdjustments(exposure: v("exposure"), contrast: v("contrast"), saturation: v("saturation"),
                                         temperature: v("temperature"), tint: v("tint"), highlights: v("highlights"), shadows: v("shadows")).clamped
                if !a.isIdentity { out.imageAdjust = a }
            }
        default:
            note("\(type.lowercased().replacingOccurrences(of: "_", with: " ")) paints aren't supported")
            return nil
        }
        out.isEnabled = visible
        let blend = blendMode(p["blendMode"]?.string)
        if blend != .normal { out.blendMode = blend }
        return out
    }

    /// Figma's paint transform maps the layer's unit square to gradient space, where a linear
    /// gradient runs from (0, ½) to (1, ½) and radial ones are centred at (½, ½).
    func handles(_ t: KiwiValue?, kind: PaintKind, size: CGSize) -> GradientHandles? {
        guard let m = CGAffineTransform(fig: t) else { return nil }
        let det = m.a * m.d - m.b * m.c
        guard abs(det) > 1e-12 else { return nil }
        let inv = m.inverted()
        func g(_ x: CGFloat, _ y: CGFloat) -> GradientPoint {
            let p = CGPoint(x: x, y: y).applying(inv)
            return GradientPoint(Double(p.x), Double(p.y))
        }
        if kind == .linear { return GradientMath.linearHandles(start: g(0, 0.5), end: g(1, 0.5), side: g(0, 1), size: size) }
        return GradientHandles(start: g(0.5, 0.5), end: g(1, 0.5), width: g(0.5, 1))
    }

    func fills(_ list: KiwiValue?, size: CGSize) -> [Paint] { (list?.array ?? []).compactMap { paint($0, size: size) } }

    /// The single colour that stands in for a gradient or picture stroke.
    func strokeColor(_ p: KiwiValue) -> RGBA? {
        let opacity = p["opacity"]?.double ?? 1
        switch p["type"]?.string ?? "SOLID" {
        case "SOLID": return color(p["color"], opacity: opacity)
        case let t where t.hasPrefix("GRADIENT"):
            let s = stops(p, opacity: opacity)
            guard !s.isEmpty else { return nil }
            // The average colour stands in wherever a gradient stroke can't be drawn.
            let n = Double(s.count)
            return RGBA(s.map(\.color.r).reduce(0, +) / n, s.map(\.color.g).reduce(0, +) / n,
                        s.map(\.color.b).reduce(0, +) / n, s.map(\.color.a).reduce(0, +) / n)
        default:
            note("Picture strokes aren't supported")
            return nil
        }
    }

    func applyStrokes(_ f: FigNode, to n: inout Node) {
        let weight = f["strokeWeight"]?.double ?? 1
        let paints = f["strokePaints"]?.array ?? []
        guard !paints.isEmpty, weight > 0 || f["borderStrokeWeightsIndependent"]?.bool == true else { return }
        let align: StrokeAlign = switch f["strokeAlign"]?.string {
        case "INSIDE": .inside
        case "OUTSIDE": .outside
        default: .center
        }
        let cap: StrokeCap? = switch f["strokeCap"]?.string {
        case "ROUND": .round
        case "SQUARE": .square
        case nil: nil
        // Arrowheads and other end points sit on a plain line end.
        default: .butt
        }
        let join: StrokeJoin? = switch f["strokeJoin"]?.string {
        case "ROUND": .round
        case "BEVEL": .bevel
        case "MITER": .miter
        default: nil
        }
        let dash = (f["dashPattern"]?.array.first?.double) ?? 0
        for p in paints {
            guard let c = strokeColor(p) else { continue }
            var s = Stroke(color: c, width: weight, align: align, dash: dash, isEnabled: p["visible"]?.bool ?? true)
            if p["type"]?.string?.hasPrefix("GRADIENT") == true, var g = paint(p, size: n.rect.size) {
                g.isEnabled = true
                s.paint = g
            }
            s.cap = n.isPathBased ? (cap ?? .butt) : cap
            s.join = join
            n.strokes.append(s)
        }
        if f["borderStrokeWeightsIndependent"]?.bool == true, n.kind == .rectangle || n.kind == .frame || n.kind == .image {
            let sides = StrokeSides(top: f["borderTopWeight"]?.double ?? weight, right: f["borderRightWeight"]?.double ?? weight,
                                    bottom: f["borderBottomWeight"]?.double ?? weight, left: f["borderLeftWeight"]?.double ?? weight)
            if !(sides.top == sides.right && sides.right == sides.bottom && sides.bottom == sides.left) {
                n.strokeSides = sides
                for i in n.strokes.indices { n.strokes[i].width = sides.maxValue }
            } else {
                for i in n.strokes.indices { n.strokes[i].width = sides.top }
            }
        }
    }

    /// The marker a Figma line end stands for; nil for a plain cap.
    private func marker(_ cap: String?) -> Marker? {
        switch cap {
        case nil, "NONE", "ROUND", "SQUARE": return nil
        case "ARROW_LINES": return .lineArrow
        case "ARROW_EQUILATERAL": return .triangle
        case "CIRCLE_FILLED": return .circle
        default:
            note("Some line end points became triangles")
            return .triangle
        }
    }

    /// Arrowheads. Figma gives each point its own end cap, falling back to the layer's.
    /// `contours` are the network's, still at its own points `v`.
    func applyEndCaps(_ f: FigNode, network net: FigGeometry.Network, vertices v: [CGPoint], contours: [Contour], to n: inout Node) {
        let open = contours.filter { !$0.closed && $0.points.count > 1 }
        guard !open.isEmpty else { return }
        var caps: [Int: String] = [:]
        for style in f["vectorData"]?["styleOverrideTable"]?.array ?? [] {
            if let id = style["styleID"]?.int, let cap = style["strokeCap"]?.string { caps[id] = cap }
        }
        let layer = f["strokeCap"]?.string
        func cap(at p: CGPoint) -> String? {
            guard let i = v.firstIndex(of: p) else { return layer }
            return caps[net.styles[i]] ?? layer
        }
        let ends = open.map { (start: cap(at: $0.points[0].p), end: cap(at: $0.points[$0.points.count - 1].p)) }
        // Designer keeps one marker at the start of the path and one at its end.
        if contours.first?.closed == false { n.startMarker = marker(ends[0].start) ?? .none }
        if contours.last?.closed == false { n.endMarker = marker(ends[ends.count - 1].end) ?? .none }
        if ends.count > 1, ends.dropFirst().contains(where: { marker($0.start) != nil }) || ends.dropLast().contains(where: { marker($0.end) != nil }) {
            note("Some arrowheads inside branching lines were left out")
        }
        // The line's own cap comes from its ends without a marker.
        let plain = ends.flatMap { [$0.start, $0.end] }.compactMap { $0 }.filter { marker($0) == nil }
        let shape: StrokeCap = plain.contains("ROUND") ? .round : plain.contains("SQUARE") ? .square : .butt
        for i in n.strokes.indices { n.strokes[i].cap = shape }
    }

    // MARK: Effects

    func applyEffects(_ f: FigNode, to n: inout Node) {
        for e in f["effects"]?.array ?? [] {
            let visible = e["visible"]?.bool ?? true
            switch e["type"]?.string {
            case "DROP_SHADOW", "INNER_SHADOW":
                var s = Shadow()
                s.color = color(e["color"]) ?? .shadowDefault
                s.x = e["offset"]?["x"]?.double ?? 0
                s.y = e["offset"]?["y"]?.double ?? 0
                s.blur = e["radius"]?.double ?? 0
                s.isInner = e["type"]?.string == "INNER_SHADOW"
                s.isEnabled = visible
                if !s.isInner, e["showShadowBehindNode"]?.bool == true { s.showsBehind = true }
                if let spread = e["spread"]?.double, abs(spread) > 0.01 { s.spread = spread }
                let blend = blendMode(e["blendMode"]?.string)
                if blend != .normal { s.blendMode = blend }
                n.shadows.append(s)
            case "FOREGROUND_BLUR":
                // The three box passes in our uniform blur spread farther than Figma's
                // foreground blur. Calibrated against exported, overlapping colour fields.
                let effect = blur(e, visible: visible)
                n.layerBlur = effect.isProgressive ? effect : effect.scaled(by: 0.82)
            case "BACKGROUND_BLUR":
                n.backgroundBlur = blur(e, visible: visible)
            case "GLASS":
                // Figma's glass refracts and lights its edges; the frosted backdrop is the part
                // Designer can draw.
                if n.backgroundBlur == nil {
                    n.backgroundBlur = Blur(radius: max(e["radius"]?.double ?? 0, 4), isEnabled: visible)
                }
                note("Glass effects became background blurs")
            case "NOISE":
                var fx = NoiseEffect()
                switch e["noiseType"]?.string {
                case "DUOTONE": fx.kind = .duo
                case "MULTITONE": fx.kind = .multicolor
                default: fx.kind = .mono
                }
                fx.size = e["noiseSize"]?["x"]?.double ?? fx.size
                fx.density = min(max(e["density"]?.double ?? fx.density, 0), 1)
                fx.opacity = e["opacity"]?.double ?? fx.opacity
                fx.color = color(e["color"]) ?? fx.color
                fx.secondColor = color(e["secondaryColor"]) ?? fx.secondColor
                fx.seed = e["seed"]?.int ?? fx.seed
                fx.isEnabled = visible
                n.surfaceEffects.edit { $0.noise = fx }
            case "GRAIN":
                var fx = TextureEffect()
                fx.size = e["noiseSize"]?["x"]?.double ?? fx.size
                fx.radius = e["radius"]?.double ?? fx.radius
                fx.clipToShape = e["clipToShape"]?.bool ?? fx.clipToShape
                fx.seed = e["seed"]?.int ?? fx.seed
                fx.isEnabled = visible
                n.surfaceEffects.edit { $0.texture = fx }
            case let t?:
                note("\(t.lowercased().replacingOccurrences(of: "_", with: " ").capitalized) effects aren't supported")
            default: break
            }
        }
    }

    /// A uniform blur, or a progressive one from `startRadius` at `startOffset` to `radius` at
    /// `endOffset` (both in the layer's unit square).
    private func blur(_ e: KiwiValue, visible: Bool) -> Blur {
        let radius = e["radius"]?.double ?? 0
        guard e["blurOpType"]?.string == "PROGRESSIVE" else { return Blur(radius: radius, isEnabled: visible) }
        func point(_ v: KiwiValue?, _ d: CGPoint) -> CGPoint {
            CGPoint(x: v?["x"]?.double ?? d.x, y: v?["y"]?.double ?? d.y)
        }
        let ramp = BlurRamp(endRadius: radius, start: point(e["startOffset"], CGPoint(x: 0.5, y: 0)), end: point(e["endOffset"], CGPoint(x: 0.5, y: 1)))
        return Blur(radius: e["startRadius"]?.double ?? 0, isEnabled: visible, ramp: ramp)
    }

    // MARK: Type

    /// Weight and italic from a style name such as "Semi Bold Italic".
    static func fontStyle(_ style: String) -> (weight: Int, italic: Bool) {
        let s = style.lowercased().replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "-", with: "")
        let italic = s.contains("italic") || s.contains("oblique")
        let weight: Int
        if s.contains("thin") || s.contains("hairline") { weight = 100 }
        else if s.contains("extralight") || s.contains("ultralight") { weight = 200 }
        else if s.contains("light") { weight = 300 }
        else if s.contains("medium") { weight = 500 }
        else if s.contains("semibold") || s.contains("demibold") { weight = 600 }
        else if s.contains("extrabold") || s.contains("ultrabold") { weight = 800 }
        else if s.contains("bold") { weight = 700 }
        else if s.contains("black") || s.contains("heavy") { weight = 900 }
        else { weight = 400 }
        return (weight, italic)
    }

    func letterSpacing(_ v: KiwiValue?, fontSize: Double) -> Double? {
        guard let v, let value = v["value"]?.double else { return nil }
        return v["units"]?.string == "PERCENT" ? value / 100 * fontSize : value
    }

    /// Text layers: the string, its default style, per-character runs and the box sizing.
    func applyText(_ f: FigNode, to n: inout Node) {
        let data = f["textData"]
        n.text = data?["characters"]?.string ?? ""
        var style = TextStyle()
        let fontName = f["fontName"]
        style.fontFamily = fontName?["family"]?.string ?? TextStyle.systemFamily
        let fs = Self.fontStyle(fontName?["style"]?.string ?? "Regular")
        style.weight = fs.weight
        style.italic = fs.italic
        usedFont(style.fontFamily)
        style.fontSize = f["fontSize"]?.double ?? 12
        style.align = switch f["textAlignHorizontal"]?.string {
        case "CENTER": .center
        case "RIGHT": .right
        default: .left
        }
        if f["textAlignHorizontal"]?.string == "JUSTIFIED" { note("Justified text is aligned left") }
        switch f["textAlignVertical"]?.string {
        case "CENTER": style.verticalAlign = .middle
        case "BOTTOM": style.verticalAlign = .bottom
        default: break
        }
        if let lh = f["lineHeight"], let value = lh["value"]?.double {
            switch lh["units"]?.string {
            case "PIXELS": style.lineHeight = style.fontSize > 0 ? value / style.fontSize : 0
            case "RAW": style.lineHeight = value
            default:
                // A percentage of the font's own line height; 100% is Figma's "Auto".
                if abs(value - 100) > 0.01 { naturalLineHeights[n.id] = value / 100 }
            }
        }
        style.letterSpacing = letterSpacing(f["letterSpacing"], fontSize: style.fontSize) ?? 0
        switch f["textDecoration"]?.string {
        case "UNDERLINE": style.underline = true
        case "STRIKETHROUGH": style.strikethrough = true
        default: break
        }
        switch f["textCase"]?.string {
        case "UPPER": style.textCase = .upper
        case "LOWER": style.textCase = .lower
        case "TITLE": style.textCase = .title
        case "SMALL_CAPS", "SMALL_CAPS_FORCED": note("Small caps show as original case")
        default: break
        }
        if let v = f["paragraphSpacing"]?.double, v != 0 { style.paragraphSpacing = v }
        if let v = f["paragraphIndent"]?.double, v != 0 { style.paragraphIndent = v }
        style.sizing = switch f["textAutoResize"]?.string {
        case "WIDTH_AND_HEIGHT": .autoWidth
        case "HEIGHT": .fixedWidth
        default: .fixedSize
        }
        if f["textTruncation"]?.string == "ENDING" {
            style.truncate = true
            if let m = f["maxLines"]?.int, m > 0 { style.maxLines = m }
        }
        if let lines = data?["lines"]?.array, let first = lines.first {
            switch first["lineType"]?.string {
            case "UNORDERED_LIST": style.list = .bullet
            case "ORDERED_LIST": style.list = .number
            default: break
            }
        }
        n.textStyle = style
        n.fills = fills(f["fillPaints"], size: n.rect.size)
        n.textRuns = runs(data, base: style, baseFill: n.fills.first, length: (n.text ?? "").utf16.count)
        guard !TextLayoutFonts.families.contains(style.fontFamily), n.textRuns == nil,
              !style.underline, style.strikethrough != true, !f.overridden.contains("textData"),
              let text = n.text, !text.isEmpty, let glyphs = f["derivedTextData"]?["glyphs"]?.array,
              !glyphs.isEmpty else { return }
        var saved = ImportedGlyphs(text: text, style: style, size: n.rect.size)
        var indices: [Int: Int] = [:]
        for g in glyphs {
            guard let key = g["commandsBlob"]?.int, let x = g["position"]?["x"]?.double,
                  let y = g["position"]?["y"]?.double, let size = g["fontSize"]?.double,
                  (g["rotation"]?.double ?? 0) == 0, size > 0 else { return }
            let index = indices[key] ?? saved.commands.count
            if indices[key] == nil {
                guard let data = blob(g["commandsBlob"]) else { return }
                indices[key] = index
                saved.commands.append(data)
            }
            let emoji = String(String.UnicodeScalarView((g["emojiCodePoints"]?.array ?? []).compactMap { $0.int.flatMap { UInt32(exactly: $0) }.flatMap(Unicode.Scalar.init) }))
            saved.glyphs.append(.init(index: index, origin: CGPoint(x: x, y: y), size: size, emoji: emoji.isEmpty ? nil : emoji))
        }
        n.importedGlyphs = saved
    }

    /// Figma keeps a style id per character and a table of what each id overrides.
    private func runs(_ data: KiwiValue?, base: TextStyle, baseFill: Paint?, length: Int) -> [TextRun]? {
        guard let data, let ids = data["characterStyleIDs"]?.array.compactMap(\.int), !ids.isEmpty else { return nil }
        var table: [Int: TextRunStyle] = [:]
        for o in data["styleOverrideTable"]?.array ?? [] {
            guard let id = o["styleID"]?.int else { continue }
            var s = TextRunStyle()
            if let fn = o["fontName"] {
                if let fam = fn["family"]?.string, fam != base.fontFamily { s.fontFamily = fam; usedFont(fam) }
                let fs = Self.fontStyle(fn["style"]?.string ?? "Regular")
                if fs.weight != base.weight { s.weight = fs.weight }
                if fs.italic != base.italic { s.italic = fs.italic }
            }
            if let size = o["fontSize"]?.double, size != base.fontSize { s.fontSize = size }
            if let paint = o["fillPaints"]?.array.first, let c = color(paint["color"], opacity: paint["opacity"]?.double ?? 1) {
                if c != baseFill?.color { s.color = c }
            }
            if let ls = letterSpacing(o["letterSpacing"], fontSize: s.fontSize ?? base.fontSize), ls != base.letterSpacing { s.letterSpacing = ls }
            switch o["textDecoration"]?.string {
            case "UNDERLINE": s.underline = true
            case "STRIKETHROUGH": s.strikethrough = true
            case "NONE": if base.underline { s.underline = false }; if base.strikethrough == true { s.strikethrough = false }
            default: break
            }
            table[id] = s
        }
        guard !table.isEmpty else { return nil }
        var out: [TextRun] = []
        for id in ids.prefix(length) {
            let style = table[id] ?? TextRunStyle()
            if let last = out.last, last.style == style { out[out.count - 1].length += 1 } else { out.append(TextRun(length: 1, style: style)) }
        }
        // Characters past the end of the id list use the layer's own style.
        let covered = min(ids.count, length)
        if covered < length {
            if let last = out.last, last.style.isEmpty { out[out.count - 1].length += length - covered }
            else { out.append(TextRun(length: length - covered)) }
        }
        return out.contains { !$0.style.isEmpty } ? out : nil
    }
}
