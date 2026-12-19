import AppKit
import Testing
@testable import DesignerRendering

/// Fixture-driven checks of the SVG importer: transforms, shapes, CSS, paints, references,
/// clipping, units, text and filters.
@MainActor
struct SVGImportFidelityTests {
    static func wrap(_ body: String, _ attrs: String = "width=\"200\" height=\"200\" viewBox=\"0 0 200 200\"") -> String {
        "<svg xmlns=\"http://www.w3.org/2000/svg\" xmlns:xlink=\"http://www.w3.org/1999/xlink\" \(attrs)>\(body)</svg>"
    }
    static func parse(_ body: String, _ attrs: String = "width=\"200\" height=\"200\" viewBox=\"0 0 200 200\"") throws -> SVGImporter.Result {
        var r = try #require(SVGImporter.parse(wrap(body, attrs)))
        SVGImporter.finalizeText(&r)
        return r
    }
    static func near(_ a: Double, _ b: Double, _ eps: Double = 1e-2) -> Bool { abs(a - b) < eps }
    static func hex(_ c: RGBA) -> String {
        String(format: "%02X%02X%02X", Int((c.r * 255).rounded()), Int((c.g * 255).rounded()), Int((c.b * 255).rounded()))
    }

    // MARK: Transforms

    @Test func nestedTransformsCompose() throws {
        let r = try Self.parse("""
        <g transform="translate(10 20)"><g transform="scale(2)"><rect id="a" x="5" y="5" width="10" height="10"/></g></g>
        """)
        let n = try #require(r.nodes.first)
        let b = n.rect
        #expect(Self.near(b.minX, 20) && Self.near(b.minY, 30) && Self.near(b.width, 20) && Self.near(b.height, 20))
    }

    @Test func matrixRotateAndSkewAreBakedIntoPaths() throws {
        let r = try Self.parse("""
        <path id="s" transform="skewX(45)" d="M0 0 L10 0 L10 10 L0 10 Z"/>
        """)
        let n = try #require(r.nodes.first)
        let pts = try #require(n.path).points.map { $0.p.applying(n.transform) }
        #expect(pts.contains { Self.near($0.x, 10) && Self.near($0.y, 10) })
        #expect(pts.contains { Self.near($0.x, 20) && Self.near($0.y, 10) })
        let m = try Self.parse(#"<path transform="matrix(0 1 -1 0 50 0)" d="M0 0 L10 0 L10 10 Z"/>"#)
        let mn = try #require(m.nodes.first)
        let mp = try #require(mn.path).points.map { $0.p.applying(mn.transform) }
        #expect(mp.contains { Self.near($0.x, 50) && Self.near($0.y, 10) })
    }

    // MARK: Paths and shapes

    @Test func arcsBecomeCubics() throws {
        let r = try Self.parse(#"<path d="M10 50 A40 40 0 0 1 90 50 A40 40 0 0 1 10 50 Z" fill="red"/>"#)
        let n = try #require(r.nodes.first)
        #expect(n.path != nil)
        #expect(Self.near(n.rect.width, 80, 0.5) && Self.near(n.rect.height, 80, 0.5))
    }

    @Test func basicShapes() throws {
        let r = try Self.parse("""
        <rect id="R" x="10" y="10" width="50" height="30" rx="6"/>
        <circle id="C" cx="100" cy="100" r="20"/>
        <ellipse id="E" cx="50" cy="150" rx="30" ry="10"/>
        <line id="L" x1="0" y1="0" x2="40" y2="30" stroke="black" stroke-width="2"/>
        <polyline id="PL" points="0,0 10,10 20,0" fill="none" stroke="black"/>
        <polygon id="PG" points="0,0 10,0 5,10"/>
        """)
        let byName = { (s: String) in r.nodes.first { $0.name == s } }
        let rect = try #require(byName("R"))
        #expect(rect.kind == .rectangle && Self.near(rect.cornerRadius, 6))
        let c = try #require(byName("C"))
        #expect(c.kind == .ellipse && Self.near(c.rect.width, 40) && Self.near(c.rect.midX, 100))
        let e = try #require(byName("E"))
        #expect(e.kind == .ellipse && Self.near(e.rect.width, 60) && Self.near(e.rect.height, 20))
        #expect(byName("L")?.path?.points.count == 2)
        let pl = try #require(byName("PL")?.path)
        #expect(pl.points.count == 3 && !pl.isClosedContour)
        let pg = try #require(byName("PG")?.path)
        #expect(pg.points.count == 3 && pg.isClosedContour)
    }

    // MARK: CSS and style

    @Test func cssSelectorsAndSpecificity() throws {
        let r = try Self.parse("""
        <style><![CDATA[
          rect { fill: #0000ff }
          .a { fill: #ff0000 }
          #b { fill: #00ff00 }
          g > .c { fill: #ffff00 }
          .a.d { fill: #ff00ff }
          .imp { fill: #111111 !important }
        ]]></style>
        <rect id="r1" width="10" height="10"/>
        <rect id="r2" class="a" width="10" height="10"/>
        <rect id="b" class="a" width="10" height="10"/>
        <g><rect id="r4" class="c" width="10" height="10"/></g>
        <rect id="r5" class="a d" width="10" height="10"/>
        <rect id="r6" class="imp" style="fill:#222222" width="10" height="10"/>
        <rect id="r7" class="a" style="fill:#abcdef" width="10" height="10"/>
        <rect id="r8" class="a" fill="#999999" width="10" height="10"/>
        """)
        func fill(_ name: String) -> String? { r.nodes.first { $0.name == name }?.fills.first.map { Self.hex($0.color) } }
        #expect(fill("r1") == "0000FF")
        #expect(fill("r2") == "FF0000")
        #expect(fill("b") == "00FF00")
        #expect(fill("r4") == "FFFF00")
        #expect(fill("r5") == "FF00FF")
        #expect(fill("r6") == "111111")
        #expect(fill("r7") == "ABCDEF")
        #expect(fill("r8") == "FF0000", "CSS beats presentation attributes")
    }

    @Test func inheritanceAndOpacities() throws {
        let r = try Self.parse("""
        <g fill="#336699" fill-opacity="0.5" stroke="#000000" stroke-width="3" stroke-linecap="square" stroke-linejoin="bevel" stroke-dasharray="4 2" opacity="0.8">
          <rect id="x" width="20" height="20"/>
          <rect id="y" width="20" height="20" fill="none"/>
        </g>
        """)
        let x = try #require(r.nodes.first { $0.name == "x" })
        #expect(Self.hex(x.fills[0].color) == "336699" && Self.near(x.fills[0].color.a, 0.5))
        let s = try #require(x.strokes.first)
        #expect(Self.near(s.width, 3) && s.cap == .square && s.join == .bevel && Self.near(s.dash, 4))
        let y = try #require(r.nodes.first { $0.name == "y" })
        #expect(y.fills.isEmpty)
        let group = r.nodes.first { $0.kind == .group }
        #expect(Self.near(group?.opacity ?? 1, 0.8) || Self.near(x.opacity, 0.8))
    }

    @Test func evenOddKeepsHoles() throws {
        let r = try Self.parse(#"<path fill-rule="evenodd" d="M0 0H100V100H0Z M25 25H75V75H25Z"/>"#)
        let n = try #require(r.nodes.first)
        #expect(n.path?.points.count == 8)
    }

    // MARK: Gradients

    @Test func gradientsObjectBoundingBoxAndHref() throws {
        let r = try Self.parse("""
        <defs>
          <linearGradient id="base"><stop offset="0" stop-color="#ff0000"/><stop offset="1" stop-color="#0000ff" stop-opacity="0.5"/></linearGradient>
          <linearGradient id="g" href="#base" x1="0" y1="0" x2="1" y2="0"/>
          <radialGradient id="rg" cx="0.5" cy="0.5" r="0.5" xlink:href="#base"/>
        </defs>
        <rect id="L" width="100" height="50" fill="url(#g)"/>
        <rect id="R" width="100" height="50" fill="url(#rg)"/>
        """)
        let l = try #require(r.nodes.first { $0.name == "L" }?.fills.first)
        #expect(l.kind == .linear && l.stops.count == 2)
        #expect(Self.hex(l.stops[0].color) == "FF0000" && Self.near(l.stops[1].color.a, 0.5))
        let h = try #require(l.handles)
        #expect(Self.near(h.start.x, 0) && Self.near(h.end.x, 1) && Self.near(h.start.y, h.end.y))
        let rad = try #require(r.nodes.first { $0.name == "R" }?.fills.first)
        #expect(rad.kind == .radial && rad.handles != nil)
    }

    @Test func userSpaceGradientWithTransform() throws {
        let r = try Self.parse("""
        <defs><linearGradient id="g" gradientUnits="userSpaceOnUse" x1="0" y1="0" x2="100" y2="0" gradientTransform="translate(50 0)">
        <stop offset="0" stop-color="#000"/><stop offset="1" stop-color="#fff"/></linearGradient></defs>
        <rect x="50" y="0" width="100" height="40" fill="url(#g)"/>
        """)
        let h = try #require(r.nodes.first?.fills.first?.handles)
        #expect(Self.near(h.start.x, 0) && Self.near(h.end.x, 1))
    }

    // MARK: use / symbol / defs

    @Test func useSymbolAndDefs() throws {
        let r = try Self.parse("""
        <defs><rect id="d" width="10" height="10" fill="#ff0000"/>
          <symbol id="s" viewBox="0 0 10 10"><circle cx="5" cy="5" r="5" fill="#00ff00"/></symbol></defs>
        <use href="#d" x="30" y="40"/>
        <use xlink:href="#s" x="100" y="100" width="40" height="40"/>
        """)
        #expect(!r.nodes.contains { $0.rect.minX < 1 && $0.rect.minY < 1 && $0.kind == .rectangle }, "defs are not drawn")
        let rect = try #require(r.nodes.first { $0.kind == .rectangle })
        #expect(Self.near(rect.rect.minX, 30) && Self.near(rect.rect.minY, 40))
        let circle = try #require(r.nodes.first { $0.kind == .ellipse })
        #expect(Self.near(circle.rect.width, 40) && Self.near(circle.rect.minX, 100))
    }

    // MARK: Clip and mask

    @Test func clipPathBecomesMask() throws {
        let r = try Self.parse("""
        <defs><clipPath id="c"><circle cx="50" cy="50" r="30"/></clipPath></defs>
        <rect width="100" height="100" fill="#ff0000" clip-path="url(#c)"/>
        """)
        #expect(r.nodes.contains { $0.isMask == true })
        let group = try #require(r.nodes.first { $0.kind == .group })
        #expect(group.childIDs.count == 2)
    }

    @Test func luminanceMaskIsApproximatedWithANote() throws {
        let r = try Self.parse("""
        <defs><mask id="m"><rect width="100" height="100" fill="#fff"/></mask></defs>
        <rect width="200" height="200" fill="#00f" mask="url(#m)"/>
        """)
        #expect(r.nodes.contains { $0.isMask == true })
        #expect(r.notes.contains { $0.contains("Masks") })
    }

    // MARK: Units and viewBox

    @Test func unitsAreConverted() throws {
        let r = try Self.parse(#"<rect x="1in" y="0" width="25.4mm" height="72pt"/><rect x="10%" y="0" width="1em" height="1cm"/>"#,
                               #"width="400" height="200" viewBox="0 0 400 200""#)
        let a = r.nodes[0].rect, b = r.nodes[1].rect
        #expect(Self.near(a.minX, 96) && Self.near(a.width, 96) && Self.near(a.height, 96))
        #expect(Self.near(b.minX, 40) && Self.near(b.width, 16) && Self.near(b.height, 96 / 2.54))
    }

    @Test func viewBoxScalesToSize() throws {
        let r = try Self.parse(#"<rect width="50" height="50"/>"#, #"width="200" height="100" viewBox="0 0 100 100" preserveAspectRatio="xMidYMid meet""#)
        let n = try #require(r.nodes.first)
        #expect(Self.near(n.rect.width, 50) && Self.near(n.rect.minX, 50), "meet scale is 1, centred horizontally")
        #expect(r.size == CGSize(width: 200, height: 100))
    }

    // MARK: Images

    @Test func dataURIImage() throws {
        let png = try #require(ImportKit.pngData(NSImage(size: NSSize(width: 4, height: 4), flipped: false) { r in
            NSColor.red.setFill(); r.fill(); return true
        }.tiffRepresentation!))
        let uri = "data:image/png;base64," + png.base64EncodedString()
        let r = try Self.parse(#"<image x="10" y="10" width="40" height="40" href="\#(uri)"/>"#)
        let n = try #require(r.nodes.first)
        #expect(n.kind == .image && n.imageRef != nil)
        #expect(r.assets[n.imageRef!] != nil)
        #expect(Self.near(n.rect.width, 40))
    }

    @Test func relativeImageNeedsBaseURL() throws {
        let png = try #require(ImportKit.pngData(NSImage(size: NSSize(width: 4, height: 4), flipped: false) { r in
            NSColor.blue.setFill(); r.fill(); return true
        }.tiffRepresentation!))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("svgimg-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try png.write(to: dir.appendingPathComponent("p.png"))
        let svg = Self.wrap(#"<image width="10" height="10" href="p.png"/>"#)
        let with = try #require(SVGImporter.parse(svg, options: .init(baseURL: dir.appendingPathComponent("a.svg"))))
        #expect(with.nodes.first?.kind == .image)
        let without = SVGImporter.parse(svg)
        #expect(without == nil || without?.nodes.first?.kind != .image)
    }

    // MARK: Text

    @Test func textLinesRunsAndAnchor() throws {
        let r = try Self.parse(#"""
        <text x="100" y="50" font-size="20" font-family="Helvetica" text-anchor="middle" fill="#112233"><tspan>Hello </tspan><tspan font-weight="700">World</tspan></text>
        """#)
        let n = try #require(r.nodes.first { $0.kind == .text })
        #expect(n.text == "Hello World")
        #expect(Self.near(n.textStyle?.fontSize ?? 0, 20))
        #expect(n.textStyle?.align == .center)
        #expect(Self.near(n.rect.midX, 100, 2))
        #expect((n.textRuns ?? []).reduce(0) { $0 + $1.length } == 11 || n.textRuns == nil)
        #expect(Self.hex(n.fills[0].color) == "112233")
    }

    @Test func multiLineTspans() throws {
        let r = try Self.parse(#"<text x="10" y="30" font-size="16"><tspan x="10" y="30">One</tspan><tspan x="10" y="50">Two</tspan></text>"#)
        let n = try #require(r.nodes.first { $0.kind == .text })
        #expect(n.text == "One\nTwo")
    }

    // MARK: Filters

    @Test func dropShadowAndBlurFilters() throws {
        let r = try Self.parse("""
        <defs>
          <filter id="ds"><feDropShadow dx="2" dy="4" stdDeviation="3" flood-color="#000000" flood-opacity="0.25"/></filter>
          <filter id="bl"><feGaussianBlur stdDeviation="5"/></filter>
        </defs>
        <rect id="A" width="40" height="40" filter="url(#ds)"/>
        <rect id="B" x="60" width="40" height="40" filter="url(#bl)"/>
        """)
        let a = try #require(r.nodes.first { $0.name == "A" })
        let s = try #require(a.shadows.first)
        #expect(Self.near(s.x, 2) && Self.near(s.y, 4) && Self.near(s.blur, 6) && Self.near(s.color.a, 0.25) && !s.isInner)
        let b = try #require(r.nodes.first { $0.name == "B" })
        #expect(Self.near(b.layerBlur?.radius ?? 0, 10))
    }

    // MARK: Unknown elements

    @Test func unknownElementsAreCounted() throws {
        let r = try Self.parse("""
        <foreignObject width="10" height="10"><div/></foreignObject>
        <foreignObject width="10" height="10"/>
        <marker id="m"/>
        <rect width="10" height="10"/>
        """)
        #expect(r.nodes.count == 1)
        #expect(r.skippedCount >= 2)
        #expect(r.summary?.contains("not imported") == true)
        #expect(r.summary?.contains("foreignObject") == true)
    }

    @Test func nonSVGIsRejected() {
        #expect(SVGImporter.parse("hello world") == nil)
        #expect(SVGImporter.looksLikeSVG("<svg></svg>"))
        #expect(!SVGImporter.looksLikeSVG("<html></html>"))
    }
}
