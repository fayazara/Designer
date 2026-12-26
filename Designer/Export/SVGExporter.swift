import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Writes nodes as standalone SVG. Geometry comes from the same `ShapeGeometry` the renderer
/// uses, so exports match the canvas (including smooth corners, stars and Bézier paths).
nonisolated enum SVGExporter {
    static func svg(ids: [UUID], document doc: DesignDocument) -> String {
        guard let b = Exporter.bounds(ids, in: doc) else { return "<svg xmlns=\"http://www.w3.org/2000/svg\"/>" }
        var w = Writer(doc: doc)
        w.roots = doc.sortedByZ(ids)
        w.siblings(w.roots, indent: 1, uniform: false)
        var out = "<svg xmlns=\"http://www.w3.org/2000/svg\" xmlns:xlink=\"http://www.w3.org/1999/xlink\" "
        out += "width=\"\(f(b.width))\" height=\"\(f(b.height))\" viewBox=\"\(f(b.minX)) \(f(b.minY)) \(f(b.width)) \(f(b.height))\" fill=\"none\">\n"
        if !w.defs.isEmpty { out += "  <defs>\n" + w.defs + "  </defs>\n" }
        out += w.body
        out += "</svg>\n"
        return out
    }

    static func f(_ v: CGFloat) -> String { formatNumber(Double(v), decimals: 3) }
    static func f(_ v: Double) -> String { formatNumber(v, decimals: 3) }

    static func d(_ path: CGPath) -> String {
        var s = ""
        path.applyWithBlock { el in
            let p = el.pointee.points
            switch el.pointee.type {
            case .moveToPoint: s += "M\(f(p[0].x)) \(f(p[0].y))"
            case .addLineToPoint: s += "L\(f(p[0].x)) \(f(p[0].y))"
            case .addQuadCurveToPoint: s += "Q\(f(p[0].x)) \(f(p[0].y)) \(f(p[1].x)) \(f(p[1].y))"
            case .addCurveToPoint: s += "C\(f(p[0].x)) \(f(p[0].y)) \(f(p[1].x)) \(f(p[1].y)) \(f(p[2].x)) \(f(p[2].y))"
            case .closeSubpath: s += "Z"
            @unknown default: break
            }
        }
        return s
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    private struct Writer {
        let doc: DesignDocument
        var defs = ""
        var body = ""
        var counter = 0
        var usedIDs: Set<String> = []
        /// The export's top-level layers, which a frosted layer's backdrop is rendered from.
        var roots: [UUID] = []
        /// The next layer's blend mode was moved onto its blur wrapper.
        var blendMovedOut = false
        /// Picture definitions already written, by asset.
        var imageDefs: [UUID: String] = [:]
        /// Adjusted or turned variants of a picture, by asset and settings.
        var variantDefs: [ImageAdjustCache.Key: String] = [:]

        mutating func uid(_ prefix: String) -> String {
            var candidate: String
            repeat {
                counter += 1
                candidate = "\(prefix)\(counter)"
            } while !usedIDs.insert(candidate).inserted
            return candidate
        }

        func pad(_ n: Int) -> String { String(repeating: "  ", count: n) }

        func transformAttr(_ n: Node) -> String { SVGExporter.transformAttribute(n) }

        /// Writes sibling layers bottom → top. Each visible mask wraps the layers above it in a
        /// clip group and paints nothing itself. `uniform`: one parent's complete child list;
        /// otherwise the layers may come from several parents and masks only reach their own.
        mutating func siblings(_ ids: [UUID], indent: Int, uniform: Bool) {
            guard Masks.containsMask(ids, in: doc) else {
                for id in ids { node(id, indent: indent) }
                return
            }
            var clips: [(parent: UUID?, id: String)] = []
            var open = 0
            for id in ids {
                guard let n = doc.nodes[id] else { continue }
                if n.isActiveMask {
                    let clip = uid("mask")
                    defs += SVGExporter.maskClipPath(id: clip, mask: id, in: doc)
                    clips.append((n.parentID, clip))
                    if uniform {
                        body += "\(pad(indent + open))<g clip-path=\"url(#\(clip))\">\n"
                        open += 1
                    }
                } else if uniform {
                    node(id, indent: indent + open)
                } else {
                    let own = clips.filter { $0.parent == n.parentID }
                    for (k, c) in own.enumerated() { body += "\(pad(indent + k))<g clip-path=\"url(#\(c.id))\">\n" }
                    node(id, indent: indent + own.count)
                    for k in own.indices.reversed() { body += "\(pad(indent + k))</g>\n" }
                }
            }
            while open > 0 {
                open -= 1
                body += "\(pad(indent + open))</g>\n"
            }
        }

        /// A `<pattern>` for an image fill, or nil when its picture is missing. Adjusted or turned
        /// fills embed the processed picture (at most 2048 px on the long side), since SVG can't
        /// express the adjustments.
        mutating func imagePaint(_ p: Paint, n: Node) -> String? {
            guard let ref = p.imageRef, let data = doc.assets[ref], let base = ImageCache.picture(ref, in: doc) else { return nil }
            var picture = base
            let image: String
            if p.needsProcessedImage,
               let processed = ImageAdjustCache.picture(ref, adjust: p.adjustments, rotation: p.rotationDegrees, pixels: 2048, in: doc),
               let png = GradientRaster.png(processed.image) {
                picture = processed
                let key = ImageAdjustCache.Key(asset: ref, adjust: p.adjustments, rotation: p.rotationDegrees, bucket: max(processed.image.width, processed.image.height))
                if let known = variantDefs[key] {
                    image = known
                } else {
                    image = uid("pic")
                    variantDefs[key] = image
                    defs += SVGExporter.imageDefinition(id: image, data: png, size: processed.size)
                }
            } else if let known = imageDefs[ref] {
                image = known
            } else {
                image = uid("pic")
                imageDefs[ref] = image
                defs += SVGExporter.imageDefinition(id: image, data: data, size: base.size)
            }
            let id = uid("fillimg")
            let layout = ImageFillLayout.layout(mode: p.fillMode, imageSize: picture.size, in: n.localRect, scale: p.tileScale, crop: p.imageCrop)
            defs += SVGExporter.imagePattern(id: id, image: image, size: picture.size, layout: layout, bounds: n.localRect, opacity: p.imageAlpha)
            return id
        }

        /// A `<pattern>` holding a generated PNG of an angular or diamond gradient. SVG has no
        /// conic or diamond gradient, so these export as a 512 px raster over the layer's rect.
        mutating func rasterGradientPaint(_ p: Paint, n: Node) -> String? {
            let rect = n.localRect
            guard let image = GradientRaster.image(p, size: rect.size, bucket: 512), let png = GradientRaster.png(image) else { return nil }
            let id = uid("fillgrad")
            defs += "    <pattern id=\"\(id)\" patternUnits=\"userSpaceOnUse\" x=\"\(f(rect.minX))\" y=\"\(f(rect.minY))\" width=\"\(f(rect.width))\" height=\"\(f(rect.height))\"><image width=\"\(f(rect.width))\" height=\"\(f(rect.height))\" preserveAspectRatio=\"none\" href=\"data:image/png;base64,\(png.base64EncodedString())\"/></pattern>\n"
            return id
        }

        mutating func commonAttrs(_ n: Node) -> String {
            // Layer names can repeat or collide with a gradient, filter or clip ID.
            let name = n.name.split(whereSeparator: { $0.isWhitespace }).joined(separator: "_")
            let id = !name.isEmpty && usedIDs.insert(name).inserted ? name : uid(name + "_")
            var s = " id=\"\(escape(id))\""
            if n.opacity < 1 { s += " opacity=\"\(f(n.opacity))\"" }
            if n.blendMode != .normal && !blendMovedOut { s += " style=\"mix-blend-mode:\(n.blendMode.css)\"" }
            blendMovedOut = false
            return s
        }

        mutating func paintAttr(_ p: Paint, n: Node) -> String {
            switch p.kind {
            case .solid:
                var s = "\"\(p.color.svgColor)\""
                if p.color.a < 1 { s += " fill-opacity=\"\(f(p.color.a))\"" }
                return s
            case .image:
                // A missing picture paints nothing rather than a broken reference.
                return imagePaint(p, n: n).map { "\"url(#\($0))\"" } ?? "\"none\""
            case .angular, .diamond:
                // SVG has no conic or diamond gradient; a missing bitmap paints nothing.
                return rasterGradientPaint(p, n: n).map { "\"url(#\($0))\"" } ?? "\"none\""
            case .linear, .radial:
                let id = uid("g")
                let stops = p.gradientStops.sorted { $0.position < $1.position }.map {
                    "<stop offset=\"\(f($0.position))\" stop-color=\"\($0.color.svgColor)\"\($0.color.a < 1 ? " stop-opacity=\"\(f($0.color.a))\"" : "")/>"
                }.joined()
                if p.kind == .linear {
                    let (a, b) = Renderer.linearPoints(p, rect: n.localRect)
                    defs += "    <linearGradient id=\"\(id)\" gradientUnits=\"userSpaceOnUse\" x1=\"\(f(a.x))\" y1=\"\(f(a.y))\" x2=\"\(f(b.x))\" y2=\"\(f(b.y))\">\(stops)</linearGradient>\n"
                } else if let m = GradientMath.matrix(p.resolvedHandles(size: n.localRect.size), size: n.localRect.size) {
                    let t = m
                    defs += "    <radialGradient id=\"\(id)\" gradientUnits=\"userSpaceOnUse\" cx=\"0\" cy=\"0\" r=\"1\" gradientTransform=\"matrix(\(f(t.a)) \(f(t.b)) \(f(t.c)) \(f(t.d)) \(f(t.tx + n.localRect.minX)) \(f(t.ty + n.localRect.minY)))\">\(stops)</radialGradient>\n"
                } else {
                    return "\"none\""
                }
                return "\"url(#\(id))\""
            }
        }

        /// Works in the layer's own space, or in the page's when the content casts the shadow: children
        /// are written in page coordinates.
        mutating func shadowFilter(_ n: Node) -> String? {
            let onPage = n.kind.isContainer && !n.isBoolean && n.shadowsFollowContent
            let shadows = n.shadows.filter(\.isEnabled)
            guard !shadows.isEmpty else { return nil }
            let id = uid("fx")
            // Filters operate in node-local space. Percentage bounds clip large offsets
            // on small shapes and collapse entirely on horizontal or vertical lines.
            let reach = shadows.reduce(n.visualOutset) { current, shadow in
                max(current, max(abs(shadow.x), abs(shadow.y)) + 1.5 * shadow.blur + abs(shadow.spread ?? 0))
            }
            let bounds = (onPage ? doc.paintBounds(n.id) : n.localRect).insetBy(dx: -reach - n.paintOutset + n.visualOutset - 2, dy: -reach - n.paintOutset + n.visualOutset - 2)
            var s = "    <filter id=\"\(id)\" filterUnits=\"userSpaceOnUse\" x=\"\(f(bounds.minX))\" y=\"\(f(bounds.minY))\" width=\"\(f(bounds.width))\" height=\"\(f(bounds.height))\" color-interpolation-filters=\"sRGB\">\n"
            var drops: [String] = [], inners: [String] = []
            // A translucent fill still casts a full shadow, cut out beneath it unless set to show.
            let translucent = !n.shadowsFollowContent && !n.hasOpaqueFill && n.kind != .text && n.kind != .image && n.hasPaintedFill
            let alpha = translucent ? "solid" : "SourceAlpha"
            if translucent { s += "      <feColorMatrix in=\"SourceAlpha\" type=\"matrix\" values=\"0 0 0 0 0  0 0 0 0 0  0 0 0 0 0  0 0 0 127 0\" result=\"solid\"/>\n" }
            for (i, sh) in shadows.enumerated() {
                let r = "s\(i)"
                var source = alpha
                let spread = n.shadowsFollowContent ? 0 : (sh.spread ?? 0) * (sh.isInner ? -1 : 1)
                let offset = onPage ? n.pageOffset(for: sh) : CGSize(width: sh.x, height: sh.y)
                if abs(spread) > 0.001 {
                    s += "      <feMorphology in=\"\(alpha)\" operator=\"\(spread > 0 ? "dilate" : "erode")\" radius=\"\(f(abs(spread)))\" result=\"\(r)m\"/>\n"
                    source = "\(r)m"
                }
                s += "      <feGaussianBlur in=\"\(source)\" stdDeviation=\"\(f(sh.blur / 2))\" result=\"\(r)a\"/>\n"
                s += "      <feOffset in=\"\(r)a\" dx=\"\(f(offset.width))\" dy=\"\(f(offset.height))\" result=\"\(r)b\"/>\n"
                if sh.isInner {
                    // Subtract after blurring so pixels outside the silhouette contribute.
                    s += "      <feComposite in=\"SourceAlpha\" in2=\"\(r)b\" operator=\"out\" result=\"\(r)c\"/>\n"
                    inners.append(r)
                } else {
                    if translucent && sh.showsBehind != true {
                        s += "      <feComposite in=\"\(r)b\" in2=\"solid\" operator=\"out\" result=\"\(r)c\"/>\n"
                    }
                    drops.append(r)
                }
                let mask = sh.isInner || (translucent && sh.showsBehind != true) ? "\(r)c" : "\(r)b"
                s += "      <feFlood flood-color=\"\(sh.color.svgColor)\" flood-opacity=\"\(f(sh.color.a))\"/>\n"
                s += "      <feComposite operator=\"in\" in2=\"\(mask)\" result=\"\(r)\"/>\n"
            }
            s += "      <feMerge>" + drops.map { "<feMergeNode in=\"\($0)\"/>" }.joined() + "<feMergeNode in=\"SourceGraphic\"/>" + inners.map { "<feMergeNode in=\"\($0)\"/>" }.joined() + "</feMerge>\n"
            s += "    </filter>\n"
            defs += s
            return id
        }

        /// A layer blur filters the layer's whole group, children included. A blend mode has to sit
        /// outside the filter, which isolates what it wraps, so it moves to the wrapper.
        mutating func node(_ id: UUID, indent: Int) {
            guard let n = doc.nodes[id], n.isVisible else { return }
            backdrop(n, indent: indent)
            if let blur = n.activeLayerBlur, blur.isProgressive { progressiveBlurImage(n, blur, indent: indent); return }
            guard let blur = n.activeLayerBlur else { textured(n, indent: indent); return }
            let filter = uid("lb")
            let bounds = doc.paintBounds(id).insetBy(dx: -2, dy: -2)
            defs += "    <filter id=\"\(filter)\" filterUnits=\"userSpaceOnUse\" x=\"\(f(bounds.minX))\" y=\"\(f(bounds.minY))\" width=\"\(f(bounds.width))\" height=\"\(f(bounds.height))\" color-interpolation-filters=\"sRGB\"><feGaussianBlur stdDeviation=\"\(f(blur.sigma))\"/></filter>\n"
            let blend = n.blendMode != .normal ? " style=\"mix-blend-mode:\(n.blendMode.css)\"" : ""
            body += "\(pad(indent))<g filter=\"url(#\(filter))\"\(blend)>\n"
            blendMovedOut = n.blendMode != .normal
            textured(n, indent: indent + 1)
            body += "\(pad(indent))</g>\n"
        }

        /// Texture is a displacement filter over the layer's group: `feTurbulence` is the grain and
        /// `feDisplacementMap` moves the pixels, clipped to the shape when the effect asks.
        /// Turbulence is statistically like the canvas's cached grain, not pixel-identical.
        mutating func textured(_ n: Node, indent: Int) {
            guard let t = n.activeTexture else { content(n.id, indent: indent); return }
            let filter = uid("tx")
            let r = CGFloat(t.radius) + 2
            let bounds = doc.paintBounds(n.id).insetBy(dx: -r, dy: -r)
            defs += "    <filter id=\"\(filter)\" filterUnits=\"userSpaceOnUse\" x=\"\(f(bounds.minX))\" y=\"\(f(bounds.minY))\" width=\"\(f(bounds.width))\" height=\"\(f(bounds.height))\" color-interpolation-filters=\"sRGB\">"
            defs += "<feTurbulence type=\"fractalNoise\" baseFrequency=\"\(f(1 / max(t.size, 0.05)))\" numOctaves=\"1\" seed=\"\(abs(t.seed) % 100_000)\" result=\"grain\"/>"
            defs += "<feDisplacementMap in=\"SourceGraphic\" in2=\"grain\" scale=\"\(f(t.radius * 2))\" xChannelSelector=\"R\" yChannelSelector=\"G\"/></filter>\n"
            var depth = indent
            if t.clipToShape, n.kind != .group, n.kind != .text {
                let clip = uid("txc")
                let shape = d(n.isBoolean ? BooleanGeometry.localPath(for: n, in: doc) : ShapeGeometry.path(for: n))
                defs += "    <clipPath id=\"\(clip)\"><path d=\"\(shape)\"\(transformAttr(n))/></clipPath>\n"
                body += "\(pad(depth))<g clip-path=\"url(#\(clip))\">\n"
                depth += 1
            }
            body += "\(pad(depth))<g filter=\"url(#\(filter))\">\n"
            content(n.id, indent: depth + 1)
            body += "\(pad(depth))</g>\n"
            if depth > indent { body += "\(pad(indent))</g>\n" }
        }

        /// A progressive blur has no SVG filter, so the layer is rendered, blurred along its ramp,
        /// and embedded as a bitmap at twice the page's resolution.
        mutating func progressiveBlurImage(_ n: Node, _ b: Blur, indent: Int) {
            var renderer = Renderer(document: doc, shadowScale: 2)
            renderer.blur = BlurOptions(base: nil, resolution: 2, vector: false, roots: roots)
            let region = doc.paintBounds(n.id).insetBy(dx: -2, dy: -2)
            guard let bitmap = renderer.effectBitmap(covering: region, in: nil, scale: 2) else { return }
            var flat = n
            flat.blendMode = .normal
            renderer.drawLayerBlurred(flat, b, in: bitmap.ctx)
            guard let image = bitmap.ctx.makeImage(), let png = Self.png(image, cropping: region, in: bitmap) else { return }
            let r = png.rect
            let blend = n.blendMode != .normal ? " style=\"mix-blend-mode:\(n.blendMode.css)\"" : ""
            body += "\(pad(indent))<image x=\"\(f(r.minX))\" y=\"\(f(r.minY))\" width=\"\(f(r.width))\" height=\"\(f(r.height))\" preserveAspectRatio=\"none\"\(blend) href=\"data:image/png;base64,\(png.data.base64EncodedString())\"/>\n"
        }

        /// Noise as a filter: `feTurbulence` thresholded into grains by a colour matrix, kept
        /// inside the shape by compositing with its alpha. Statistically like the canvas's grain,
        /// not pixel-identical.
        mutating func noiseOverlay(_ n: Node, indent: Int) {
            guard let e = n.activeNoise else { return }
            let id = uid("nz")
            let threshold = 0.8 - 0.6 * min(max(e.density, 0), 1)
            let gain = 6.0
            func alpha(_ channel: Int, _ scale: Double) -> String {
                var row = [0.0, 0, 0, 0]
                row[channel] = gain * scale
                return row.map { f($0) }.joined(separator: " ") + " \(f(-gain * scale * threshold))"
            }
            var filter = "    <filter id=\"\(id)\" filterUnits=\"userSpaceOnUse\" x=\"-1\" y=\"-1\" width=\"\(f(n.width + 2))\" height=\"\(f(n.height + 2))\" color-interpolation-filters=\"sRGB\">"
            filter += "<feTurbulence type=\"fractalNoise\" baseFrequency=\"\(f(1 / max(e.size, 0.05)))\" numOctaves=\"1\" seed=\"\(abs(e.seed) % 100_000)\" result=\"grain\"/>"
            let c = e.color, c2 = e.secondColor
            switch e.kind {
            case .mono:
                filter += "<feColorMatrix type=\"matrix\" values=\"0 0 0 0 \(f(c.r))  0 0 0 0 \(f(c.g))  0 0 0 0 \(f(c.b))  \(alpha(0, c.a))\"/>"
            case .duo:
                filter += "<feComponentTransfer result=\"pick\"><feFuncG type=\"discrete\" tableValues=\"0 1\"/></feComponentTransfer>"
                filter += "<feColorMatrix type=\"matrix\" values=\"0 \(f(c2.r - c.r)) 0 0 \(f(c.r))  0 \(f(c2.g - c.g)) 0 0 \(f(c.g))  0 \(f(c2.b - c.b)) 0 0 \(f(c.b))  \(alpha(0, (c.a + c2.a) / 2))\"/>"
            case .multicolor:
                filter += "<feColorMatrix type=\"matrix\" values=\"1 0 0 0 0  0 1 0 0 0  0 0 1 0 0  \(alpha(2, 1))\"/>"
            }
            filter += "<feComposite operator=\"in\" in2=\"SourceAlpha\"/></filter>\n"
            defs += filter
            let shape = d(ShapeGeometry.path(for: n))
            body += "\(pad(indent))<path d=\"\(shape)\"\(transformAttr(n)) fill=\"#000\" opacity=\"\(f(n.opacity * min(max(e.opacity, 0), 1)))\" filter=\"url(#\(id))\"/>\n"
        }

        /// SVG has no backdrop filter outside CSS, which viewers ignore. A frosted layer instead
        /// gets a bitmap of the blurred scene beneath it, clipped to its shape: the backdrop is
        /// fixed at export time and painted on white, since nothing under it can be erased.
        mutating func backdrop(_ n: Node, indent: Int) {
            guard let b = n.activeBackgroundBlur else { return }
            var renderer = Renderer(document: doc, shadowScale: 2)
            renderer.blur = BlurOptions(base: .white, resolution: 2, vector: true, roots: roots)
            let scale: CGFloat = 2
            guard let bitmap = renderer.blurredBackdrop(of: n, b, visible: n.aabb, in: nil, scale: scale),
                  let png = bitmap.ctx.makeImage().flatMap({ Self.png($0, cropping: n.aabb, in: bitmap) }) else { return }
            let shape = d(ShapeGeometry.path(for: n))
            let clip = uid("bc")
            defs += "    <clipPath id=\"\(clip)\"><path d=\"\(shape)\"\(transformAttr(n))/></clipPath>\n"
            let r = png.rect
            let opacity = n.opacity < 1 ? " opacity=\"\(f(n.opacity))\"" : ""
            body += "\(pad(indent))<g clip-path=\"url(#\(clip))\"\(opacity)><image x=\"\(f(r.minX))\" y=\"\(f(r.minY))\" width=\"\(f(r.width))\" height=\"\(f(r.height))\" preserveAspectRatio=\"none\" href=\"data:image/png;base64,\(png.data.base64EncodedString())\"/></g>\n"
        }

        /// The blurred backdrop trimmed to `area`, as PNG, with the page rect it covers.
        static func png(_ image: CGImage, cropping area: CGRect, in bitmap: EffectBitmap) -> (data: Data, rect: CGRect)? {
            let s = bitmap.scale
            let x0 = max(0, Int(floor((area.minX - bitmap.rect.minX) * s))), y0 = max(0, Int(floor((area.minY - bitmap.rect.minY) * s)))
            let x1 = min(image.width, Int(ceil((area.maxX - bitmap.rect.minX) * s))), y1 = min(image.height, Int(ceil((area.maxY - bitmap.rect.minY) * s)))
            guard x1 > x0, y1 > y0, let cropped = image.cropping(to: CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)) else { return nil }
            let out = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(dest, cropped, nil)
            guard CGImageDestinationFinalize(dest) else { return nil }
            let rect = CGRect(x: bitmap.rect.minX + CGFloat(x0) / s, y: bitmap.rect.minY + CGFloat(y0) / s,
                              width: CGFloat(x1 - x0) / s, height: CGFloat(y1 - y0) / s)
            return (out as Data, rect)
        }

        mutating func content(_ id: UUID, indent: Int) {
            guard let n = doc.nodes[id], n.isVisible else { return }
            let p = pad(indent)
            switch n.kind {
            case .group where n.isBoolean:
                // The combined outline is written as one path; the children aren't exported.
                let shape = d(BooleanGeometry.localPath(for: n, in: doc))
                let filter = shadowFilter(n).map { " filter=\"url(#\($0))\"" } ?? ""
                body += "\(p)<g\(commonAttrs(n))\(transformAttr(n))\(filter)>\n"
                shapeElements(localNode(n), d: shape, indent: indent + 1, filter: "", strokes: true)
                body += "\(p)</g>\n"
            case .group:
                let filter = shadowFilter(n).map { " filter=\"url(#\($0))\"" } ?? ""
                body += "\(p)<g\(commonAttrs(n))\(filter)>\n"
                siblings(n.childIDs, indent: indent + 1, uniform: true)
                body += "\(p)</g>\n"
            case .frame:
                let shape = d(ShapeGeometry.path(for: n))
                let filter = shadowFilter(n).map { " filter=\"url(#\($0))\"" } ?? ""
                let whole = n.shadowsFollowContent
                body += "\(p)<g\(commonAttrs(n))\(whole ? filter : "")>\n"
                shapeElements(n, d: shape, indent: indent + 1, filter: whole ? "" : filter, strokes: false)
                noiseOverlay(n, indent: indent + 1)
                if n.clipsContent && !n.childIDs.isEmpty {
                    let clip = uid("clip")
                    defs += "    <clipPath id=\"\(clip)\"><path d=\"\(shape)\"\(transformAttr(n))/></clipPath>\n"
                    body += "\(pad(indent + 1))<g clip-path=\"url(#\(clip))\">\n"
                    siblings(n.paintsFirstOnTop ? n.childIDs.reversed() : n.childIDs, indent: indent + 2, uniform: true)
                    body += "\(pad(indent + 1))</g>\n"
                } else {
                    siblings(n.paintsFirstOnTop ? n.childIDs.reversed() : n.childIDs, indent: indent + 1, uniform: true)
                }
                strokeElements(n, d: shape, indent: indent + 1)
                body += "\(p)</g>\n"
            case .text:
                if let saved = n.importedGlyphs, saved.matches(n) {
                    let filter = shadowFilter(n).map { " filter=\"url(#\($0))\"" } ?? ""
                    body += "\(p)<g\(commonAttrs(n))\(transformAttr(n))\(filter)>\n"
                    shapeElements(localNode(n), d: d(saved.path()), indent: indent + 1, filter: "", strokes: false)
                    for e in n.fills.contains(where: \.isEnabled) ? saved.emoji : [] {
                        body += "\(pad(indent + 1))<text x=\"\(f(e.baseline.x))\" y=\"\(f(e.baseline.y))\" font-family=\"Apple Color Emoji, Segoe UI Emoji, Noto Color Emoji\" font-size=\"\(f(e.fontSize))\">\(e.text)</text>\n"
                    }
                    body += "\(p)</g>\n"
                } else {
                    text(n, indent: indent)
                }
            case .image:
                image(n, indent: indent)
                noiseOverlay(n, indent: indent)
            default:
                let shape = d(ShapeGeometry.path(for: n))
                let filter = shadowFilter(n).map { " filter=\"url(#\($0))\"" } ?? ""
                // Transform the filtered result once, including its shadow vector.
                body += "\(p)<g\(commonAttrs(n))\(transformAttr(n))\(filter)>\n"
                shapeElements(localNode(n), d: shape, indent: indent + 1, filter: "", strokes: true)
                body += "\(p)</g>\n"
                noiseOverlay(n, indent: indent)
            }
        }

        func localNode(_ n: Node) -> Node {
            var local = n
            local.x = 0
            local.y = 0
            local.rotation = 0
            local.flipX = false
            local.flipY = false
            return local
        }

        mutating func shapeElements(_ n: Node, d shape: String, indent: Int, filter: String, strokes: Bool) {
            let p = pad(indent)
            let open = n.isPathBased && !(n.path?.closed ?? false)
            let fills = n.fills.filter(\.isEnabled)
            for (i, fill) in fills.enumerated() where !open || n.kind == .path {
                let blend = fill.blendMode.map { $0 == .normal ? "" : " style=\"mix-blend-mode:\($0.css)\"" } ?? ""
                body += "\(p)<path d=\"\(shape)\"\(transformAttr(n)) fill=\(paintAttr(fill, n: n))\(blend)\(i == 0 ? filter : "")/>\n"
            }
            if strokes { strokeElements(n, d: shape, indent: indent) }
        }

        mutating func strokeElements(_ n: Node, d shape: String, indent: Int) {
            let p = pad(indent)
            if let flat = n.flattenedArrow {
                body += "\(p)<g opacity=\"\(f(flat.opacity))\">\n"
                strokeElements(flat.node, d: shape, indent: indent + 1)
                body += "\(p)</g>\n"
                return
            }
            let open = n.isPathBased && !(n.path?.closed ?? false)
            for s in n.strokes where s.isEnabled && s.width > 0 {
                if let sides = n.activeStrokeSides { sideStrokeElements(n, s, sides, indent: indent); continue }
                var attrs: String
                if let paint = s.paint {
                    attrs = " stroke=\(paintAttr(paint, n: n))"
                } else {
                    attrs = " stroke=\"\(s.color.svgColor)\""
                    if s.color.a < 1 { attrs += " stroke-opacity=\"\(f(s.color.a))\"" }
                }
                if s.dash > 0 { attrs += " stroke-dasharray=\"\(f(s.dash)) \(f(s.dash))\"" }
                let cap = s.resolvedCap(pathBased: n.isPathBased), join = s.resolvedJoin(pathBased: n.isPathBased)
                if cap != .butt { attrs += " stroke-linecap=\"\(cap.rawValue)\"" }
                if join != .miter { attrs += " stroke-linejoin=\"\(join.rawValue)\"" }
                if open || s.align == .center {
                    body += "\(p)<path d=\"\(shape)\"\(transformAttr(n)) stroke-width=\"\(f(s.width))\"\(attrs)/>\n"
                } else if s.align == .inside {
                    let clip = uid("sc")
                    defs += "    <clipPath id=\"\(clip)\"><path d=\"\(shape)\"/></clipPath>\n"
                    body += "\(p)<g\(transformAttr(n))><path d=\"\(shape)\" stroke-width=\"\(f(s.width * 2))\" clip-path=\"url(#\(clip))\"\(attrs)/></g>\n"
                } else {
                    let mask = uid("sm")
                    let r = n.localRect.insetBy(dx: -s.width * 2 - 2, dy: -s.width * 2 - 2)
                    defs += "    <mask id=\"\(mask)\" maskUnits=\"userSpaceOnUse\" x=\"\(f(r.minX))\" y=\"\(f(r.minY))\" width=\"\(f(r.width))\" height=\"\(f(r.height))\"><rect x=\"\(f(r.minX))\" y=\"\(f(r.minY))\" width=\"\(f(r.width))\" height=\"\(f(r.height))\" fill=\"#fff\"/><path d=\"\(shape)\" fill=\"#000\"/></mask>\n"
                    body += "\(p)<g\(transformAttr(n))><path d=\"\(shape)\" stroke-width=\"\(f(s.width * 2))\" mask=\"url(#\(mask))\"\(attrs)/></g>\n"
                }
            }
            // Arrowheads and other markers.
            if n.isPathBased, let v = n.path, !v.closed, let t = ShapeGeometry.endTangents(v), let s = n.strokes.first(where: \.isEnabled) {
                for (m, end) in [(n.startMarker, t.start), (n.endMarker, t.end)] {
                    guard let mk = ShapeGeometry.marker(m, tip: end.0, from: end.1, strokeWidth: CGFloat(s.width)) else { continue }
                    let md = d(mk.path)
                    if mk.filled {
                        body += "\(p)<path d=\"\(md)\"\(transformAttr(n)) fill=\"\(s.color.svgColor)\"/>\n"
                    } else {
                        body += "\(p)<path d=\"\(md)\"\(transformAttr(n)) stroke=\"\(s.color.svgColor)\" stroke-width=\"\(f(s.width))\" stroke-linecap=\"round\" stroke-linejoin=\"round\"/>\n"
                    }
                }
            }
        }

        /// A stroke with per-side widths: a filled outline (even-odd) when solid; when dashed, one
        /// dashed line per side clipped to that outline.
        mutating func sideStrokeElements(_ n: Node, _ s: Stroke, _ sides: StrokeSides, indent: Int) {
            guard !sides.isZero else { return }
            let p = pad(indent)
            let region = d(SideStrokes.region(of: n, sides: sides, align: s.align))
            let opacity = s.color.a < 1 ? " opacity=\"\(f(s.color.a))\"" : ""
            guard s.dash > 0 else {
                body += "\(p)<path d=\"\(region)\"\(transformAttr(n)) fill=\"\(s.color.svgColor)\"\(opacity.replacingOccurrences(of: "opacity", with: "fill-opacity")) fill-rule=\"evenodd\"/>\n"
                return
            }
            let clip = uid("sc")
            defs += "    <clipPath id=\"\(clip)\"><path d=\"\(region)\" clip-rule=\"evenodd\"/></clipPath>\n"
            body += "\(p)<g\(transformAttr(n))><g clip-path=\"url(#\(clip))\">\n"
            for band in SideStrokes.bands(of: n, sides: sides, align: s.align) {
                body += "\(p)  <path d=\"\(d(band.line))\" stroke=\"\(s.color.svgColor)\"\(opacity.replacingOccurrences(of: "opacity", with: "stroke-opacity")) stroke-width=\"\(f(band.width))\" stroke-dasharray=\"\(f(s.dash)) \(f(s.dash))\"/>\n"
            }
            body += "\(p)</g></g>\n"
        }

        mutating func text(_ n: Node, indent: Int) {
            let style = n.textStyle ?? TextStyle()
            let p = pad(indent)
            let color = n.fills.first(where: \.isEnabled)?.color ?? .black
            let family = style.fontFamily == TextStyle.systemFamily ? "-apple-system, BlinkMacSystemFont, 'SF Pro Text', system-ui, sans-serif" : "'\(escape(style.fontFamily))', sans-serif"
            let anchor = style.align == .left ? "start" : style.align == .center ? "middle" : "end"
            let ax: CGFloat = style.align == .left ? 0 : style.align == .center ? CGFloat(n.width) / 2 : CGFloat(n.width)
            var attrs = " font-family=\"\(family)\" font-size=\"\(f(style.fontSize))\" font-weight=\"\(style.weight)\" fill=\"\(color.svgColor)\""
            if color.a < 1 { attrs += " fill-opacity=\"\(f(color.a))\"" }
            if style.italic { attrs += " font-style=\"italic\"" }
            if style.letterSpacing != 0 { attrs += " letter-spacing=\"\(f(style.letterSpacing))\"" }
            // With runs, decorations are written per run (see `runLines`).
            if !n.hasTextRuns {
                let lines = [style.underline ? "underline" : nil, style.strikethrough == true ? "line-through" : nil].compactMap { $0 }
                if !lines.isEmpty { attrs += " text-decoration=\"\(lines.joined(separator: " "))\"" }
            }
            if style.align != .left { attrs += " text-anchor=\"\(anchor)\"" }
            if let ot = style.openType, !ot.cssSettings.isEmpty { attrs += " style=\"font-feature-settings:\(ot.cssSettings)\"" }
            let filter = shadowFilter(n).map { " filter=\"url(#\($0))\"" } ?? ""
            body += "\(p)<text\(commonAttrs(n))\(transformAttr(n))\(attrs)\(filter) xml:space=\"preserve\">"
            if n.hasTextRuns || n.needsLineLayout {
                body += SVGExporter.runLines(n, anchorX: ax)
            } else {
                for line in TextLayout.lines(n) {
                    body += "<tspan x=\"\(f(ax))\" y=\"\(f(line.baseline))\">\(escape(line.text))</tspan>"
                }
            }
            body += "</text>\n"
        }

        mutating func image(_ n: Node, indent: Int) {
            let p = pad(indent)
            guard let ref = n.imageRef, let data = doc.assets[ref] else { return }
            let shape = d(ShapeGeometry.path(for: n))
            let clip = uid("ic")
            defs += "    <clipPath id=\"\(clip)\"><path d=\"\(shape)\"/></clipPath>\n"
            let filter = shadowFilter(n).map { " filter=\"url(#\($0))\"" } ?? ""
            body += "\(p)<g\(commonAttrs(n))\(transformAttr(n))\(filter)>"
            body += "<image width=\"\(f(n.width))\" height=\"\(f(n.height))\" preserveAspectRatio=\"xMidYMid slice\" clip-path=\"url(#\(clip))\" href=\"\(SVGExporter.dataURI(data))\"/>"
            body += "\n"
            shapeElements(localNode(n), d: shape, indent: indent + 1, filter: "", strokes: true)
            body += "\(p)</g>\n"
        }
    }
}

nonisolated extension TextLayout {
    /// Laid-out lines with baselines in node-local coordinates — used by SVG export.
    static func lines(_ n: Node) -> [(text: String, baseline: CGFloat)] {
        TextLayout.layout(n).baselines()
    }
}

nonisolated extension TextLayout.LineLayout {
    func baselines() -> [(text: String, baseline: CGFloat)] {
        let layout = manager
        var result: [(String, CGFloat)] = []
        let string = storage.string as NSString
        var index = 0
        while index < layout.numberOfGlyphs {
            var range = NSRange()
            let rect = layout.lineFragmentRect(forGlyphAt: index, effectiveRange: &range)
            let charRange = layout.characterRange(forGlyphRange: range, actualGlyphRange: nil)
            let line = string.substring(with: charRange).trimmingCharacters(in: .newlines)
            let glyphLoc = layout.location(forGlyphAt: range.location)
            result.append((line, rect.minY + glyphLoc.y))
            index = NSMaxRange(range)
        }
        return result
    }
}
