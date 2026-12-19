import AppKit
import Testing
@testable import DesignerRendering

/// Export → import: what Designer writes, it must read back.
@MainActor
struct SVGRoundTripTests {
    static func roundTrip(_ build: (inout DesignDocument) -> [UUID]) throws -> (doc: DesignDocument, result: SVGImporter.Result) {
        var doc = DesignDocument()
        let ids = build(&doc)
        let svg = SVGExporter.svg(ids: ids, document: doc)
        var r = try #require(SVGImporter.parse(svg), "exported SVG must parse:\n\(svg)")
        SVGImporter.finalizeText(&r)
        return (doc, r)
    }
    static func near(_ a: Double, _ b: Double, _ eps: Double = 0.6) -> Bool { abs(a - b) < eps }
    static func hex(_ c: RGBA) -> String { SVGImportFidelityTests.hex(c) }

    @Test func shapesKeepGeometryAndFill() throws {
        var rect = Node(kind: .rectangle, name: "Box", rect: CGRect(x: 40, y: 30, width: 80, height: 50))
        rect.fills = [Paint(RGBA(hex: "FF3300")!)]
        rect.cornerRadius = 8
        var dot = Node(kind: .ellipse, name: "Dot", rect: CGRect(x: 200, y: 60, width: 30, height: 30))
        dot.fills = [Paint(RGBA(hex: "0033FF")!)]
        dot.opacity = 0.5
        let (_, r) = try Self.roundTrip { doc in
            doc.insert(rect, parent: nil, pageIndex: 0); doc.insert(dot, parent: nil, pageIndex: 0)
            return [rect.id, dot.id]
        }
        let all = r.nodes.filter { $0.kind != .group }
        let box = try #require(all.first { $0.name == "Box" })
        let src = rect.rect
        // Imported coordinates are relative to the export's top-left corner.
        let sizeOK = Self.near(box.rect.width, src.width) && Self.near(box.rect.height, src.height)
        #expect(sizeOK)
        #expect(Self.hex(box.fills[0].color) == "FF3300")
        let d = try #require(all.first { $0.name == "Dot" })
        #expect(Self.near(d.rect.width, 30))
        #expect(Self.hex(d.fills[0].color) == "0033FF")
        #expect(Self.near(d.opacity, 0.5, 0.02))
        // The two layers keep their offset.
        #expect(Self.near(d.rect.minX - box.rect.minX, dot.rect.minX - rect.rect.minX))
        #expect(Self.near(d.rect.minY - box.rect.minY, dot.rect.minY - rect.rect.minY))
    }

    @Test func gradientsKeepStopsAndHandles() throws {
        var a = Node(kind: .rectangle, name: "Lin", rect: CGRect(x: 0, y: 0, width: 100, height: 60))
        var lin = Paint(RGBA(hex: "FF0000")!)
        lin.kind = .linear
        lin.stops = [GradientStop(position: 0, color: RGBA(hex: "FF0000")!), GradientStop(position: 0.4, color: RGBA(hex: "00FF00")!), GradientStop(position: 1, color: RGBA(hex: "0000FF")!)]
        lin.handles = GradientHandles(start: GradientPoint(0.1, 0.2), end: GradientPoint(0.9, 0.8), width: GradientPoint(0.5, 0.5))
        a.fills = [lin]
        var b = Node(kind: .rectangle, name: "Rad", rect: CGRect(x: 150, y: 0, width: 100, height: 100))
        var rad = Paint(RGBA(hex: "FFFFFF")!)
        rad.kind = .radial
        rad.stops = [GradientStop(position: 0, color: RGBA(hex: "FFFFFF")!), GradientStop(position: 1, color: RGBA(hex: "000000")!)]
        rad.handles = GradientHandles(start: GradientPoint(0.5, 0.5), end: GradientPoint(1, 0.5), width: GradientPoint(0.5, 1))
        b.fills = [rad]
        let (_, r) = try Self.roundTrip { doc in
            doc.insert(a, parent: nil, pageIndex: 0); doc.insert(b, parent: nil, pageIndex: 0)
            return [a.id, b.id]
        }
        let l = try #require(r.nodes.first { $0.name == "Lin" }?.fills.first)
        #expect(l.kind == .linear && l.stops.count == 3)
        #expect(Self.near(l.stops[1].position, 0.4, 0.01) && Self.hex(l.stops[1].color) == "00FF00")
        let h = try #require(l.handles)
        #expect(Self.near(h.start.x, 0.1, 0.01) && Self.near(h.start.y, 0.2, 0.01) && Self.near(h.end.x, 0.9, 0.01) && Self.near(h.end.y, 0.8, 0.01))
        let rg = try #require(r.nodes.first { $0.name == "Rad" }?.fills.first)
        #expect(rg.kind == .radial)
        let rh = try #require(rg.handles)
        #expect(Self.near(rh.start.x, 0.5, 0.01) && Self.near(rh.end.x, 1, 0.01) && Self.near(rh.width.y, 1, 0.01))
    }

    @Test func centerStrokesKeepStyle() throws {
        var n = Node(kind: .rectangle, name: "S", rect: CGRect(x: 10, y: 10, width: 60, height: 40))
        n.fills = []
        n.strokes = [Stroke(color: RGBA(hex: "123456")!, width: 4, align: .center, dash: 3, cap: .round, join: .bevel)]
        let (_, r) = try Self.roundTrip { doc in doc.insert(n, parent: nil, pageIndex: 0); return [n.id] }
        let s = try #require(r.nodes.first { $0.name == "S" }?.strokes.first)
        #expect(Self.hex(s.color) == "123456" && Self.near(s.width, 4, 0.01) && Self.near(s.dash, 3, 0.01))
        #expect(s.cap == .round && s.join == .bevel)
    }

    @Test func shadowsComeBack() throws {
        var n = Node(kind: .rectangle, name: "Sh", rect: CGRect(x: 20, y: 20, width: 60, height: 60))
        n.fills = [Paint(.white)]
        n.shadows = [Shadow(color: RGBA(0, 0, 0, 0.4), x: 3, y: 5, blur: 10, isInner: false)]
        let (_, r) = try Self.roundTrip { doc in doc.insert(n, parent: nil, pageIndex: 0); return [n.id] }
        let node = try #require(r.nodes.first { $0.name == "Sh" })
        let s = try #require(node.shadows.first)
        #expect(Self.near(s.x, 3, 0.1) && Self.near(s.y, 5, 0.1) && Self.near(s.blur, 10, 0.5) && Self.near(s.color.a, 0.4, 0.02) && !s.isInner)
    }

    @Test func innerShadowAndBlurComeBack() throws {
        var n = Node(kind: .rectangle, name: "In", rect: CGRect(x: 20, y: 20, width: 60, height: 60))
        n.fills = [Paint(.white)]
        n.shadows = [Shadow(color: RGBA(0, 0, 0, 0.5), x: 0, y: 4, blur: 8, isInner: true)]
        var m = Node(kind: .rectangle, name: "Bl", rect: CGRect(x: 120, y: 20, width: 60, height: 60))
        m.fills = [Paint(.white)]
        m.layerBlur = Blur(radius: 6)
        let (_, r) = try Self.roundTrip { doc in
            doc.insert(n, parent: nil, pageIndex: 0); doc.insert(m, parent: nil, pageIndex: 0); return [n.id, m.id]
        }
        let i = try #require(r.nodes.first { $0.name == "In" }?.shadows.first)
        #expect(i.isInner && Self.near(i.y, 4, 0.2) && Self.near(i.blur, 8, 0.5))
        #expect(Self.near(r.nodes.first { $0.name == "Bl" }?.layerBlur?.radius ?? 0, 6, 0.3), "\(r.nodes.map { "\($0.name):\($0.kind):\($0.layerBlur?.radius ?? -1)" })")
    }

    @Test func textKeepsContentSizeAndRuns() throws {
        var t = Node(kind: .text, name: "T", rect: CGRect(x: 30, y: 40, width: 200, height: 30))
        t.text = "Hello World"
        var st = TextStyle(); st.fontSize = 24; st.weight = 400
        t.textStyle = st
        t.fills = [Paint(RGBA(hex: "224466")!)]
        var bold = TextRunStyle(); bold.weight = 700
        t.textRuns = TextRuns.stored([TextRun(length: 6), TextRun(length: 5, style: bold)], length: 11)
        let (_, r) = try Self.roundTrip { doc in doc.insert(t, parent: nil, pageIndex: 0); return [t.id] }
        let n = try #require(r.nodes.first { $0.kind == .text })
        #expect(n.text == "Hello World")
        #expect(Self.near(n.textStyle?.fontSize ?? 0, 24, 0.01))
        #expect(Self.hex(n.fills[0].color) == "224466")
        let runs = n.textRuns ?? []
        #expect(runs.contains { $0.style.weight == 700 && $0.length == 5 })
    }

    @Test func masksComeBackAsMasks() throws {
        var frame = Node(kind: .frame, name: "F", rect: CGRect(x: 0, y: 0, width: 200, height: 200))
        frame.fills = []
        var mask = Node(kind: .ellipse, name: "M", rect: CGRect(x: 20, y: 20, width: 100, height: 100))
        mask.isMask = true
        var content = Node(kind: .rectangle, name: "C", rect: CGRect(x: 0, y: 0, width: 200, height: 200))
        content.fills = [Paint(RGBA(hex: "FF0000")!)]
        let (_, r) = try Self.roundTrip { doc in
            doc.insert(frame, parent: nil, pageIndex: 0)
            doc.insert(mask, parent: frame.id, pageIndex: 0)
            doc.insert(content, parent: frame.id, pageIndex: 0)
            return [frame.id]
        }
        #expect(r.nodes.contains { $0.isMask == true }, "clip paths import as mask layers")
        #expect(r.nodes.contains { $0.name == "C" })
    }

    @Test func groupsKeepNestingAndNames() throws {
        var g = Node(kind: .group, name: "Card", rect: .zero)
        var a = Node(kind: .rectangle, name: "A", rect: CGRect(x: 10, y: 10, width: 30, height: 30)); a.fills = [Paint(.black)]
        var b = Node(kind: .rectangle, name: "B", rect: CGRect(x: 60, y: 10, width: 30, height: 30)); b.fills = [Paint(.black)]
        g.id = UUID()
        let (_, r) = try Self.roundTrip { doc in
            doc.insert(g, parent: nil, pageIndex: 0)
            doc.insert(a, parent: g.id, pageIndex: 0); doc.insert(b, parent: g.id, pageIndex: 0)
            doc.fitGroup(g.id)
            return [g.id]
        }
        let group = try #require(r.nodes.first { $0.kind == .group && $0.name == "Card" })
        #expect(group.childIDs.count == 2)
    }
}
