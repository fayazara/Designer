import AppKit
import Testing
@testable import DesignerRendering

/// Angular and diamond gradients, the gradient handle maths and stop operations, and image
/// adjustments on image fills.
@Suite(.serialized)
struct PaintParityTests {
    let red = RGBA(1, 0, 0, 1), blue = RGBA(0, 0, 1, 1), white = RGBA.white, black = RGBA.black
    let size = CGSize(width: 100, height: 100)

    func gradient(_ kind: PaintKind, _ stops: [GradientStop]) -> Paint {
        var p = Paint(stops.first?.color ?? .black)
        p.kind = kind
        p.stops = stops
        return p
    }

    func close(_ a: RGBA, _ b: RGBA, _ tol: Double = 0.02) -> Bool {
        abs(a.r - b.r) < tol && abs(a.g - b.g) < tol && abs(a.b - b.b) < tol && abs(a.a - b.a) < tol
    }

    // MARK: Angular and diamond sampling

    @Test func conicColourFollowsTheAngleClockwiseFromTop() {
        // red → blue → red around the circle: blue at the bottom, halfway between at right and left.
        let p = gradient(.angular, [.init(position: 0, color: red), .init(position: 0.5, color: blue), .init(position: 1, color: red)])
        let c = CGPoint(x: 50, y: 50)
        #expect(close(GradientMath.color(of: p, atLocal: CGPoint(x: c.x + 0.5, y: 10), size: size), red, 0.03), "just right of 12 o'clock")
        #expect(close(GradientMath.color(of: p, atLocal: CGPoint(x: 90, y: c.y), size: size), RGBA(0.5, 0, 0.5, 1)), "3 o'clock is a quarter turn")
        #expect(close(GradientMath.color(of: p, atLocal: CGPoint(x: c.x, y: 90), size: size), blue), "6 o'clock is half a turn")
        #expect(close(GradientMath.color(of: p, atLocal: CGPoint(x: 10, y: c.y), size: size), RGBA(0.5, 0, 0.5, 1)), "9 o'clock")
        // The parameter itself, so the direction is unambiguous.
        #expect(abs(GradientMath.parameter(of: p, atLocal: CGPoint(x: 90, y: 50), size: size) - 0.25) < 1e-6)
        #expect(abs(GradientMath.parameter(of: p, atLocal: CGPoint(x: 10, y: 50), size: size) - 0.75) < 1e-6)
        #expect(abs(GradientMath.parameter(of: p, atLocal: CGPoint(x: 50, y: 90), size: size) - 0.5) < 1e-6)
    }

    /// Figma's angular ramp is a ring: stops that miss 0 and 1 blend across the seam.
    @Test func angularGradientBlendsAcrossItsSeam() {
        let p = gradient(.angular, [.init(position: 0.1, color: red), .init(position: 0.7, color: blue)])
        let ring = p.ringStops
        #expect(ring.count == 4 && ring.first?.position == 0 && ring.last?.position == 1)
        #expect(close(ring[0].color, RGBA(0.75, 0, 0.25, 1)) && ring[0].color == ring[3].color)
        let lut = GradientRaster.lookupTable(ring)
        #expect(lut.first == lut.last)
        // Stops at both ends keep their hard edge, and other kinds stay flat past theirs.
        #expect(gradient(.angular, [.init(position: 0, color: red), .init(position: 1, color: blue)]).ringStops.count == 2)
        #expect(gradient(.diamond, [.init(position: 0.1, color: red), .init(position: 0.7, color: blue)]).ringStops.count == 2)
    }

    @Test func conicStartFollowsTheEndHandle() {
        var p = gradient(.angular, [.init(position: 0, color: red), .init(position: 1, color: blue)])
        // Start the sweep towards the right: a quarter turn later is the bottom.
        p.handles = GradientHandles(start: GradientPoint(0.5, 0.5), end: GradientPoint(1, 0.5), width: GradientPoint(0.5, 1))
        #expect(abs(GradientMath.parameter(of: p, atLocal: CGPoint(x: 50, y: 90), size: size) - 0.25) < 1e-6)
        #expect(abs(GradientMath.parameter(of: p, atLocal: CGPoint(x: 10, y: 50), size: size) - 0.5) < 1e-6)
    }

    @Test func diamondIsConstantOnDiamondsAroundTheCentre() {
        let p = gradient(.diamond, [.init(position: 0, color: white), .init(position: 1, color: black)])
        let g = { (x: Double, y: Double) in GradientMath.color(of: p, atLocal: CGPoint(x: x, y: y), size: size) }
        #expect(close(g(50, 50), white))
        #expect(close(g(75, 50), RGBA(0.5, 0.5, 0.5, 1)), "half way along the horizontal axis")
        #expect(close(g(50, 25), RGBA(0.5, 0.5, 0.5, 1)), "half way along the vertical axis")
        #expect(close(g(62.5, 62.5), RGBA(0.5, 0.5, 0.5, 1)), "on the same diamond, off the axes")
        #expect(close(g(100, 50), black) && close(g(50, 100), black))
        #expect(close(g(75, 75), black), "the diamond's edge midpoint")
        #expect(close(g(100, 100), black), "corners are past the last stop")
    }

    @Test func rasterMatchesTheMaths() throws {
        let p = gradient(.diamond, [.init(position: 0, color: white), .init(position: 1, color: black)])
        let px = GradientRaster.pixels(p, size: size, width: 100, height: 100)
        func grey(_ x: Int, _ y: Int) -> Int { Int(px[y * 100 + x] & 0xFF) }
        #expect(abs(grey(50, 50) - 255) <= 6 && abs(grey(75, 50) - 128) <= 6 && grey(99, 99) == 0)
        // Premultiplied transparency: a stop that fades to clear.
        let fade = gradient(.angular, [.init(position: 0, color: red), .init(position: 1, color: red.withAlpha(0))])
        let f = GradientRaster.pixels(fade, size: size, width: 100, height: 100)
        let a = Int(f[50 * 100 + 90] >> 24), r = Int(f[50 * 100 + 90] & 0xFF)
        #expect(abs(a - 191) <= 6 && abs(r - a) <= 2, "red premultiplied by its alpha")
    }

    @Test func rasterIsCachedPerPaintAndSizeBucket() throws {
        GradientRaster.removeAll()
        GradientRaster.resetCounters()
        let p = gradient(.angular, [.init(position: 0, color: red), .init(position: 1, color: blue)])
        let a = try #require(GradientRaster.image(p, size: size, bucket: 128))
        let b = try #require(GradientRaster.image(p, size: size, bucket: 128))
        #expect(a === b && GradientRaster.hits == 1 && GradientRaster.misses == 1)
        _ = GradientRaster.image(p, size: size, bucket: 256)
        var q = p
        q.stops[1].color = RGBA(0, 1, 0, 1)
        _ = GradientRaster.image(q, size: size, bucket: 128)
        #expect(GradientRaster.misses == 3, "a new size bucket or stop colour is a new image")
        #expect(GradientRaster.bucket(pixels: 100) == 128 && GradientRaster.bucket(pixels: 5000) == 1024 && GradientRaster.bucket(pixels: 3) == 64)
    }

    // MARK: Rendering

    func scene(_ paint: Paint) -> DesignDocument {
        var doc = DesignDocument()
        var frame = Node(kind: .frame, name: "Frame", rect: CGRect(x: 0, y: 0, width: 100, height: 100))
        frame.fills = []
        doc.insert(frame, parent: nil, pageIndex: 0)
        var n = Node(kind: .rectangle, name: "Shape", rect: CGRect(x: 0, y: 0, width: 100, height: 100))
        n.fills = [paint]
        doc.insert(n, parent: frame.id, pageIndex: 0)
        return doc
    }

    let renders = MaskAndImageFillTests()

    @Test(arguments: [ExportFormat.png, .pdf, .svg])
    func angularGradientRendersInEveryFormat(_ format: ExportFormat) async throws {
        let p = gradient(.angular, [.init(position: 0, color: red), .init(position: 0.5, color: blue), .init(position: 1, color: red)])
        let shot = try await renders.shoot(scene(p), format)
        // Bottom is blue, just left and right of the top are red-ish, left is purple.
        #expect(shot.isBlue(50, 92), "\(format) bottom")
        let left = shot.rgb(8, 50)
        #expect(left.r > 90 && left.r < 170 && left.b > 90 && left.b < 170 && left.g < 40, "\(format) left is mixed: \(left)")
        #expect(shot.rgb(48, 8).r > 200 && shot.rgb(48, 8).b < 60 || shot.rgb(52, 8).r > 200, "\(format) top")
    }

    @Test(arguments: [ExportFormat.png, .pdf, .svg])
    func diamondGradientRendersInEveryFormat(_ format: ExportFormat) async throws {
        let p = gradient(.diamond, [.init(position: 0, color: white), .init(position: 1, color: blue)])
        let shot = try await renders.shoot(scene(p), format)
        #expect(shot.isWhite(50, 50), "\(format) centre")
        #expect(shot.isBlue(97, 50) && shot.isBlue(50, 97) && shot.isBlue(95, 95), "\(format) edges and corners")
        let mid = shot.rgb(75, 50)
        #expect(mid.r > 100 && mid.r < 160 && mid.b > 220, "\(format) half way: \(mid)")
    }

    @Test func movedHandlesChangeTheRenderedGradient() async throws {
        var p = gradient(.linear, [.init(position: 0, color: red), .init(position: 1, color: blue)])
        p.handles = GradientHandles(start: GradientPoint(0, 0.5), end: GradientPoint(0.5, 0.5), width: GradientPoint(0, 1))
        let shot = try await renders.shoot(scene(p), .png)
        #expect(shot.isRed(2, 50) && shot.isBlue(60, 50) && shot.isBlue(95, 50), "the ramp finishes at the end handle, halfway across")
        var r = gradient(.radial, [.init(position: 0, color: white), .init(position: 1, color: blue)])
        r.handles = GradientHandles(start: GradientPoint(0.25, 0.5), end: GradientPoint(0.5, 0.5), width: GradientPoint(0.25, 1))
        let radial = try await renders.shoot(scene(r), .png)
        #expect(radial.isWhite(25, 50) && radial.isBlue(80, 50), "radial centred left of the shape")
    }

    @Test func svgExportsAngularGradientAsRasterPattern() throws {
        let p = gradient(.angular, [.init(position: 0, color: red), .init(position: 1, color: blue)])
        let doc = scene(p)
        let svg = SVGExporter.svg(ids: doc.pages[0].rootIDs, document: doc)
        #expect(svg.contains("<pattern id=\"fillgrad") && svg.contains("<image") && svg.contains("data:image/png;base64,"))
        #expect(svg.contains("fill=\"url(#fillgrad"))
        _ = try XMLDocument(xmlString: svg)
        // Linear and radial stay native.
        let lin = gradient(.linear, [.init(position: 0, color: red), .init(position: 1, color: blue)])
        let linDoc = scene(lin)
        let linSVG = SVGExporter.svg(ids: linDoc.pages[0].rootIDs, document: linDoc)
        #expect(linSVG.contains("<linearGradient") && !linSVG.contains("data:image"))
    }

    // MARK: Stops

    @Test func stopOperationsKeepOrderAndMinimum() {
        var p = gradient(.linear, [.init(position: 0, color: red), .init(position: 1, color: blue)])
        let i = p.addStop(at: 0.5)
        #expect(i == 1 && p.stops.count == 3)
        #expect(close(p.stops[1].color, RGBA(0.5, 0, 0.5, 1)), "a new stop shows the colour already there")
        #expect(p.moveStop(at: 1, to: 2) == 2 && p.stops.last?.position == 1, "clamped, and re-sorted past the end stop")
        #expect(p.moveStop(at: 2, to: -3) == 1 && p.stops.map(\.position) == [0, 0, 1], "clamped; ties keep the dragged stop after the one already there")
        p.setStopColor(at: 1, white)
        #expect(p.sortedStops[1].color == white)
        #expect(p.removeStop(at: 0) && p.stops.count == 2)
        #expect(!p.removeStop(at: 0) && p.stops.count == 2, "two stops stay")
        p.reverseStops()
        #expect(p.stops.first?.position == 0 && p.stops.count == 2)
        // A paint with no stops of its own edits the defaults.
        var bare = Paint(red)
        bare.kind = .linear
        #expect(bare.addStop(at: 0.5) == 1 && bare.stops.count == 3)
    }

    @Test func editorStopEditsUndoInOneStep() throws {
        let doc = scene(gradient(.angular, [.init(position: 0, color: red), .init(position: 1, color: blue)]))
        let editor = Editor(document: doc)
        let undo = UndoManager()
        undo.groupsByEvent = false
        editor.undoManager = undo
        let id = try #require(doc.nodes.values.first { $0.kind == .rectangle }?.id)
        editor.selection = [id]
        editor.beginGradientEdit(fillIndex: 0)
        #expect(editor.gradientTarget?.state.fillIndex == 0)
        editor.beginGesture()
        editor.updateGradientInGesture(id, fill: 0) { _ = $0.addStop(at: 0.3) }
        editor.updateGradientInGesture(id, fill: 0) { _ = $0.moveStop(at: 1, to: 0.6) }
        undo.beginUndoGrouping()
        editor.endGesture("Edit Gradient", structure: false)
        undo.endUndoGrouping()
        #expect(editor.document.nodes[id]?.fills[0].stops.count == 3)
        undo.undo()
        #expect(editor.document.nodes[id]?.fills[0].stops.count == 2, "the drag was one undo step")
        undo.redo()
        editor.selectGradientStop(1)
        undo.beginUndoGrouping()
        #expect(editor.removeSelectedGradientStop())
        undo.endUndoGrouping()
        #expect(editor.document.nodes[id]?.fills[0].stops.count == 2)
        #expect(!editor.removeSelectedGradientStop(), "the last two stops stay")
        // Selecting something else ends the edit.
        editor.selection = []
        #expect(editor.gradientEdit == nil)
    }

    // MARK: Handle maths

    @Test func defaultLinearHandlesMatchTheAngleAxis() {
        for angle in [0.0, 90, 45, -30, 180] {
            let rect = CGRect(x: 0, y: 0, width: 80, height: 40)
            var p = Paint(red)
            p.kind = .linear
            p.angle = angle
            let (a, b) = Renderer.gradientPoints(angle: angle, rect: rect)
            let h = p.resolvedHandles(size: rect.size)
            let (s, e, _) = GradientMath.localPoints(h, size: rect.size)
            #expect(abs(s.x - a.x) < 1e-9 && abs(s.y - a.y) < 1e-9 && abs(e.x - b.x) < 1e-9 && abs(e.y - b.y) < 1e-9, "angle \(angle)")
            let (la, lb) = Renderer.linearPoints(p, rect: rect)
            #expect(la.distance(to: a) < 1e-9 && lb.distance(to: b) < 1e-9, "no handles: the legacy axis")
        }
    }

    @Test func matrixMapsUnitSpaceOntoTheHandles() throws {
        var p = Paint(red)
        p.kind = .radial
        let m = try #require(GradientMath.matrix(p.resolvedHandles(size: CGSize(width: 80, height: 40)), size: CGSize(width: 80, height: 40)))
        #expect(CGPoint.zero.applying(m).distance(to: CGPoint(x: 40, y: 20)) < 1e-9)
        #expect(CGPoint(x: 1, y: 0).applying(m).distance(to: CGPoint(x: 80, y: 20)) < 1e-9)
        #expect(CGPoint(x: 0, y: 1).applying(m).distance(to: CGPoint(x: 40, y: 40)) < 1e-9)
        p.handles = GradientHandles(start: GradientPoint(0.5, 0.5), end: GradientPoint(1, 0.5), width: GradientPoint(1, 0.5))
        #expect(GradientMath.matrix(p.handles!, size: size) == nil, "collinear axes have no matrix")
    }

    @Test func movingHandlesCarriesTheRightPoints() {
        var p = Paint(red)
        p.kind = .radial
        let s = CGSize(width: 100, height: 100)
        // The centre drags everything.
        p.moveHandle(.start, toLocal: CGPoint(x: 60, y: 40), size: s)
        let h1 = p.resolvedHandles(size: s)
        #expect(abs(h1.start.x - 0.6) < 1e-9 && abs(h1.end.x - 1.1) < 1e-9 && abs(h1.width.y - 0.9) < 1e-9)
        // The end handle turns and scales the width handle with it.
        p.handles = nil
        p.moveHandle(.end, toLocal: CGPoint(x: 50, y: 100), size: s)   // end now straight down, same length
        let h2 = p.resolvedHandles(size: s)
        #expect(abs(h2.end.x - 0.5) < 1e-9 && abs(h2.end.y - 1) < 1e-9)
        #expect(abs(h2.width.x - 0) < 1e-9 && abs(h2.width.y - 0.5) < 1e-9, "the width handle turned a quarter turn with it")
        // The width handle moves alone.
        p.handles = nil
        p.moveHandle(.width, toLocal: CGPoint(x: 50, y: 75), size: s)
        let h3 = p.resolvedHandles(size: s)
        #expect(abs(h3.width.y - 0.75) < 1e-9 && abs(h3.end.x - 1) < 1e-9)
        // Linear: start and end move independently and keep the angle field right.
        var l = Paint(red)
        l.kind = .linear
        l.moveHandle(.start, toLocal: CGPoint(x: 10, y: 10), size: s)
        l.moveHandle(.end, toLocal: CGPoint(x: 10, y: 90), size: s)
        #expect(abs(l.angle - 90) < 1e-9)
        #expect(l.handles?.start == GradientPoint(0.1, 0.1))
    }

    @Test func stopPositionsRoundTripOnTheLineAndRing() {
        for kind in [PaintKind.linear, .radial, .diamond, .angular] {
            var p = Paint(red)
            p.kind = kind
            p.stops = [.init(position: 0, color: red), .init(position: 1, color: blue)]
            p.moveHandle(.end, toLocal: CGPoint(x: 90, y: 30), size: size)
            for t in [0.1, 0.35, 0.6, 0.9] {
                let pt = GradientMath.stopPoint(p, at: t, size: size)
                #expect(abs(GradientMath.stopPosition(p, nearLocal: pt, size: size) - t) < 1e-6, "\(kind) \(t)")
                #expect(GradientMath.distanceToStopPath(p, local: pt, size: size) < (kind == .angular ? 3 : 1e-6))
            }
            #expect(GradientMath.distanceToStopPath(p, local: CGPoint(x: 50, y: 99), size: size) > 5 || kind == .angular)
        }
    }

    // MARK: Image adjustments

    func swatch(_ c: RGBA, side: Int = 4) throws -> CGImage {
        let ctx = try #require(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(c.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return try #require(ctx.makeImage())
    }

    func pixel(_ image: CGImage, _ x: Int = 0, _ y: Int = 0) throws -> (r: Double, g: Double, b: Double) {
        let ctx = try #require(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let d = ctx.data!.assumingMemoryBound(to: UInt8.self)
        let i = (y * ctx.bytesPerRow) + x * 4
        return (Double(d[i]) / 255, Double(d[i + 1]) / 255, Double(d[i + 2]) / 255)
    }

    func adjusted(_ c: RGBA, _ edit: (inout ImageAdjustments) -> Void) throws -> (r: Double, g: Double, b: Double) {
        var a = ImageAdjustments.zero
        edit(&a)
        let out = try #require(ImageAdjuster.apply(try swatch(c), a, rotation: 0, maxPixel: 64))
        return try pixel(out)
    }

    @Test func adjustmentsMoveColoursTheRightWay() throws {
        let mid = RGBA(0.5, 0.5, 0.5, 1)
        let base = try pixel(try swatch(mid))
        let same = try adjusted(mid) { _ in }
        #expect(abs(same.r - base.r) < 0.01, "no adjustment is the identity")

        #expect(try adjusted(mid) { $0.exposure = 50 }.r > base.r + 0.1)
        #expect(try adjusted(mid) { $0.exposure = -50 }.r < base.r - 0.1)

        // Contrast pushes values away from a dark grey.
        let light = RGBA(0.7, 0.7, 0.7, 1), dark = RGBA(0.3, 0.3, 0.3, 1)
        #expect(try adjusted(light) { $0.contrast = 60 }.r > 0.74)
        #expect(try adjusted(dark) { $0.contrast = 60 }.r < 0.28)

        // Saturation: −100 is grey, + deepens.
        let tinted = RGBA(0.8, 0.4, 0.4, 1)
        let grey = try adjusted(tinted) { $0.saturation = -100 }
        #expect(abs(grey.r - grey.g) < 0.02 && abs(grey.g - grey.b) < 0.02)
        let vivid = try adjusted(tinted) { $0.saturation = 60 }
        #expect(vivid.r - vivid.g > 0.4 - 0.001)

        // Temperature: + is warmer; tint: + is more magenta (less green).
        let warm = try adjusted(mid) { $0.temperature = 60 }
        #expect(warm.r > warm.b + 0.05, "warm: \(warm)")
        let cool = try adjusted(mid) { $0.temperature = -60 }
        #expect(cool.b > cool.r + 0.05, "cool: \(cool)")
        let magenta = try adjusted(mid) { $0.tint = 60 }
        #expect(magenta.g < magenta.r - 0.02 && magenta.g < magenta.b - 0.02, "magenta: \(magenta)")
        let green = try adjusted(mid) { $0.tint = -60 }
        #expect(green.g > green.r + 0.02, "green: \(green)")

        // Highlights act on bright tones, shadows on dark ones.
        #expect(try adjusted(RGBA(0.78, 0.78, 0.78, 1)) { $0.highlights = 80 }.r > 0.78 + 0.05)
        #expect(try adjusted(RGBA(0.78, 0.78, 0.78, 1)) { $0.highlights = -80 }.r < 0.78 - 0.05)
        #expect(try adjusted(RGBA(0.22, 0.22, 0.22, 1)) { $0.shadows = 80 }.r > 0.22 + 0.05)
        let darkByHighlights = abs(try adjusted(RGBA(0.22, 0.22, 0.22, 1)) { $0.highlights = 80 }.r - 0.22)
        let darkByShadows = abs(try adjusted(RGBA(0.22, 0.22, 0.22, 1)) { $0.shadows = 80 }.r - 0.22)
        #expect(darkByHighlights < darkByShadows, "shadows move dark tones more than highlights do")
    }

    @Test func adjustmentsClampAndReset() {
        var a = ImageAdjustments(exposure: 500, contrast: -500, saturation: .nan)
        #expect(a.clamped.exposure == 100 && a.clamped.contrast == -100 && a.clamped.saturation == 0)
        #expect(!a.isIdentity)
        a = .zero
        #expect(a.isIdentity)
        var p = Paint.image(UUID())
        #expect(p.isPlainImage)
        p.imageAdjust = ImageAdjustments(exposure: 10)
        #expect(!p.isPlainImage && p.needsProcessedImage)
        p.imageAdjust = nil
        p.imageOpacity = 0.5
        #expect(!p.isPlainImage && !p.needsProcessedImage)
        p.imageRotation = 450
        #expect(p.rotationDegrees == 90)
        p.imageRotation = -90
        #expect(p.rotationDegrees == 270)
    }

    /// Greys measured in Figma for the same picture and settings.
    @Test(arguments: [
        (raw: 157.0, figma: 43.0, exposure: -77.12, contrast: -6.864, highlights: 100.0),
        (156, 229, 39.83, 11.95, 0),
        (156, 51, -65.25, 0, 61.86),
        (102, 22, -75.42, 0, 83.9),
        // One cloud from shade to light: it brightens without going flat.
        (102, 204, 51.69, 6.864, 44.92), (126, 224, 51.69, 6.864, 44.92), (150, 238, 51.69, 6.864, 44.92), (186, 248, 51.69, 6.864, 44.92),
        (150, 185, 14.41, 7.881, 0),
        (150, 128, -12.71, 9.915, 0),
    ])
    func adjustmentsMatchFigma(_ m: (raw: Double, figma: Double, exposure: Double, contrast: Double, highlights: Double)) throws {
        let grey = m.raw / 255
        let out = try adjusted(RGBA(grey, grey, grey, 1)) { $0.exposure = m.exposure; $0.contrast = m.contrast; $0.highlights = m.highlights }
        #expect(abs(out.r * 255 - m.figma) <= 8, "\(m): \(out.r * 255)")
    }

    @Test func brighteningKeepsHighlightsApart() {
        for e in [0.1, 0.5, 1] {
            let steps = stride(from: 0.0, through: 1, by: 0.05).map { ImageAdjuster.light($0, exposure: e, contrast: 0) }
            #expect(zip(steps, steps.dropFirst()).allSatisfy { $0 < $1 } && steps[0] == 0 && abs(steps.last! - 1) < 1e-6)
        }
        #expect(abs(ImageAdjuster.light(0.4, exposure: 0, contrast: 0) - 0.4) < 1e-9)
    }

    @Test func rotationTurnsThePictureClockwise() throws {
        // 2 × 1: red left, blue right. A clockwise quarter turn puts red on top, blue below.
        let ctx = try #require(CGContext(data: nil, width: 2, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(red.cgColor); ctx.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        ctx.setFillColor(blue.cgColor); ctx.fill(CGRect(x: 1, y: 0, width: 1, height: 1))
        let src = try #require(ctx.makeImage())
        let out = try #require(ImageAdjuster.apply(src, .zero, rotation: 90, maxPixel: 64))
        #expect(out.width == 1 && out.height == 2)
        #expect(try pixel(out, 0, 0).r > 0.9, "top is red")
        #expect(try pixel(out, 0, 1).b > 0.9, "bottom is blue")
        let half = try #require(ImageAdjuster.apply(src, .zero, rotation: 180, maxPixel: 64))
        #expect(try pixel(half, 0, 0).b > 0.9 && pixel(half, 1, 0).r > 0.9)
    }

    func imageDoc(_ edit: (inout Paint) -> Void) throws -> (DesignDocument, UUID) {
        let png = try #require(NSBitmapImageRep(cgImage: swatch(RGBA(0.5, 0.5, 0.5, 1), side: 16)).representation(using: .png, properties: [:]))
        var doc = scene(Paint(red))
        let ref = doc.addAsset(png)
        var paint = Paint.image(ref)
        edit(&paint)
        let id = try #require(doc.nodes.values.first { $0.kind == .rectangle }?.id)
        doc.nodes[id]?.fills = [paint]
        return (doc, ref)
    }

    @Test(arguments: [ExportFormat.png, .pdf, .svg])
    func imageFillAdjustmentsReachEveryExport(_ format: ExportFormat) async throws {
        let (plain, _) = try imageDoc { _ in }
        let (bright, _) = try imageDoc { $0.imageAdjust = ImageAdjustments(exposure: 70) }
        let a = try await renders.shoot(plain, format).rgb(50, 50)
        let b = try await renders.shoot(bright, format).rgb(50, 50)
        #expect(abs(a.r - 128) < 12, "\(format) untouched grey: \(a)")
        #expect(b.r > a.r + 30, "\(format) brighter with +exposure: \(a) → \(b)")
    }

    @Test(arguments: [ExportFormat.png, .pdf, .svg])
    func imageFillOpacityFadesThePicture(_ format: ExportFormat) async throws {
        let (doc, _) = try imageDoc { $0.imageOpacity = 0.5 }
        let px = try await renders.shoot(doc, format).rgb(50, 50)
        // 50 % of mid grey over white.
        #expect(abs(px.r - 191) < 14, "\(format): \(px)")
    }

    @Test func adjustedPicturesAreCachedBySettingsAndSize() throws {
        let (doc, ref) = try imageDoc { _ in }
        ImageAdjustCache.removeAll()
        ImageAdjustCache.resetCounters()
        let adj = ImageAdjustments(contrast: 30)
        let first = try #require(ImageAdjustCache.picture(ref, adjust: adj, rotation: 0, pixels: 100, in: doc))
        let second = try #require(ImageAdjustCache.picture(ref, adjust: adj, rotation: 0, pixels: 90, in: doc))
        #expect(first.image === second.image, "the same size bucket shares one picture")
        #expect(ImageAdjustCache.hits == 1 && ImageAdjustCache.misses == 1)
        _ = ImageAdjustCache.picture(ref, adjust: ImageAdjustments(contrast: 31), rotation: 0, pixels: 100, in: doc)
        _ = ImageAdjustCache.picture(ref, adjust: adj, rotation: 90, pixels: 100, in: doc)
        #expect(ImageAdjustCache.misses == 3, "other settings are other entries")
        #expect(ImageAdjustCache.bucket(pixels: 100, native: 4000) == 256 && ImageAdjustCache.bucket(pixels: 1000, native: 4000) == 1024)
        #expect(ImageAdjustCache.bucket(pixels: 1000, native: 300) == 300, "never upscaled")
    }

    @Test func renderingTwiceFilterTheImageOnce() throws {
        let (doc, _) = try imageDoc { $0.imageAdjust = ImageAdjustments(saturation: 20) }
        ImageAdjustCache.removeAll()
        ImageAdjustCache.resetCounters()
        let ids = doc.pages[0].rootIDs
        _ = Exporter.image(ids: ids, document: doc, scale: 1, background: .white)
        _ = Exporter.image(ids: ids, document: doc, scale: 1, background: .white)
        _ = Exporter.image(ids: ids, document: doc, scale: 1, background: .white)
        #expect(ImageAdjustCache.misses == 1 && ImageAdjustCache.hits == 2)
    }

    @Test func svgEmbedsTheAdjustedPictureAndOpacity() throws {
        let (plain, _) = try imageDoc { _ in }
        let (adj, _) = try imageDoc { $0.imageAdjust = ImageAdjustments(exposure: 70); $0.imageOpacity = 0.4 }
        let a = SVGExporter.svg(ids: plain.pages[0].rootIDs, document: plain)
        let b = SVGExporter.svg(ids: adj.pages[0].rootIDs, document: adj)
        func payload(_ s: String) -> String? { s.range(of: "base64,").map { String(s[$0.upperBound...].prefix { $0 != "\"" }) } }
        #expect(payload(a) != nil && payload(b) != nil && payload(a) != payload(b), "the adjusted bitmap is embedded, not the original")
        #expect(b.contains("opacity=\"0.4\"") && !a.contains("opacity=\"0.4\""))
        _ = try XMLDocument(xmlString: b)
    }

    // MARK: Old documents

    @Test func olderDocumentsDecodeWithoutTheNewFields() throws {
        // A paint saved before gradient handles, adjustments, opacity and rotation existed.
        let legacy = """
        {"id":"\(UUID().uuidString)","kind":"radial","color":{"r":1,"g":0,"b":0,"a":1},
         "stops":[{"position":0,"color":{"r":1,"g":0,"b":0,"a":1}},{"position":1,"color":{"r":0,"g":0,"b":1,"a":1}}],
         "angle":90,"isEnabled":true}
        """
        let p = try JSONDecoder().decode(Paint.self, from: Data(legacy.utf8))
        #expect(p.kind == .radial && p.handles == nil && p.imageAdjust == nil && p.imageOpacity == nil && p.imageRotation == nil)
        #expect(p.isPlainImage && p.adjustments.isIdentity)
        // New values survive a round trip.
        var q = p
        q.kind = .angular
        q.handles = GradientHandles(start: GradientPoint(0.2, 0.3), end: GradientPoint(0.9, 0.3), width: GradientPoint(0.2, 0.9))
        q.imageAdjust = ImageAdjustments(exposure: 12, shadows: -30)
        q.imageOpacity = 0.25
        q.imageRotation = 270
        let back = try JSONDecoder().decode(Paint.self, from: JSONEncoder().encode(q))
        #expect(back == q)
        // An untouched paint writes none of the new keys.
        let keys = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(p)) as? [String: Any]).keys
        #expect(!keys.contains("handles") && !keys.contains("imageAdjust") && !keys.contains("imageOpacity") && !keys.contains("imageRotation"))
    }
}
