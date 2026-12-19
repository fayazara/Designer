import AppKit
import Testing
@testable import DesignerRendering

/// Pasting SVG markup must produce editable layers, never a flat picture.
struct SVGImportTests {
    /// The exact markup from the bug report (a Figma export of a pen path).
    static let report = """
    <svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="418.634" height="329.041" viewBox="2267.75 1266.039 418.634 329.041" fill="none">
      <g id="Vector_1" transform="translate(2272 1270.289)">
        <path d="M0 125.711L122 3.711C122 3.711 417.112 -30.646 323 109.711C228.888 250.068 228 249.711 228 249.711C228 249.711 474.43 123.499 394 251.711C313.57 379.924 126 289.711 126 289.711L138 96.711L0 125.711Z" stroke-width="8.5" stroke="#000000" stroke-linecap="round" stroke-linejoin="round"/>
      </g>
    </svg>
    """

    static func node(_ r: SVGImporter.Result, _ name: String) -> Node? { r.nodes.first { $0.name == name } }

    /// Anchor positions in import (page) coordinates.
    static func anchors(_ n: Node) -> [CGPoint] { n.path!.points.map { $0.p.applying(n.transform) } }

    static func close(_ a: CGPoint, _ b: CGPoint, _ eps: CGFloat = 1e-3) -> Bool { a.distance(to: b) < eps }

    @Test func reportedSVGBecomesOneEditableVector() throws {
        let r = try #require(SVGImporter.parse(Self.report))
        #expect(r.size == CGSize(width: 418.634, height: 329.041))
        #expect(r.nodes.count == 1 && r.roots.count == 1)
        let n = r.nodes[0]
        #expect(n.kind == .path && n.name == "Vector 1", "a single-child group is flattened, keeping its name")
        let v = try #require(n.path)
        #expect(v.isClosedContour && v.points.count == 7, "the explicit L back to the start merges into the closing segment")
        #expect(n.fills.isEmpty, "fill=\"none\" on the root is inherited")
        #expect(n.strokes.count == 1 && n.strokes[0].width == 8.5 && n.strokes[0].color == .black && n.strokes[0].align == .center)
        // viewBox offset and group translate cancel to (4.25, 4.25).
        let expected: [CGPoint] = [CGPoint(x: 0, y: 125.711), CGPoint(x: 122, y: 3.711), CGPoint(x: 323, y: 109.711),
                                   CGPoint(x: 228, y: 249.711), CGPoint(x: 394, y: 251.711), CGPoint(x: 126, y: 289.711),
                                   CGPoint(x: 138, y: 96.711)].map { $0 + CGPoint(x: 4.25, y: 4.25) }
        let got = Self.anchors(n)
        #expect(zip(got, expected).allSatisfy { Self.close($0, $1) }, "\(got)")
        // The C command whose first control sits on its anchor leaves that handle out.
        #expect(v.points[1].outC == nil && v.points[2].inC != nil)
    }

    @Test func shapesGroupsAndStyles() throws {
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" width="200" height="100" viewBox="0 0 200 100">
          <defs>
            <linearGradient id="g" x1="0" y1="0" x2="0" y2="1">
              <stop offset="0" stop-color="#ff0000"/><stop offset="100%" stop-color="#0000ff" stop-opacity=".5"/>
            </linearGradient>
            <style>.accent { fill: #00ff00; }</style>
          </defs>
          <g id="Icons" opacity="0.5">
            <rect id="Card" x="10" y="10" width="80" height="40" rx="8" fill="url(#g)"/>
            <circle id="Dot" class="accent" cx="150" cy="30" r="20"/>
          </g>
          <rect id="Tilted" x="10" y="60" width="40" height="20" transform="rotate(45 30 70)" style="fill: rgb(255, 128, 0)"/>
          <line id="Rule" x1="100" y1="90" x2="190" y2="90" stroke="black" stroke-width="2" stroke-dasharray="4 2"/>
          <text x="0" y="0">ignored</text>
        </svg>
        """
        let r = try #require(SVGImporter.parse(svg))
        #expect(r.roots.count == 4, "three layers and the text")
        let group = try #require(Self.node(r, "Icons"))
        #expect(group.kind == .group && group.opacity == 0.5 && group.childIDs.count == 2)
        #expect(group.rect == CGRect(x: 10, y: 10, width: 160, height: 40))

        let card = try #require(Self.node(r, "Card"))
        #expect(card.kind == .rectangle && card.rect == CGRect(x: 10, y: 10, width: 80, height: 40) && card.cornerRadius == 8)
        #expect(card.parentID == group.id)
        let fill = try #require(card.fills.first)
        #expect(fill.kind == .linear && fill.angle == 90 && fill.stops.count == 2)
        #expect(fill.stops[1].color == RGBA(0, 0, 1, 0.5))

        let dot = try #require(Self.node(r, "Dot"))
        #expect(dot.kind == .ellipse && dot.rect == CGRect(x: 130, y: 10, width: 40, height: 40))
        #expect(dot.fills.first?.color == RGBA(0, 1, 0), "CSS class rules apply")

        let tilted = try #require(Self.node(r, "Tilted"))
        #expect(tilted.kind == .rectangle && abs(tilted.rotation - 45) < 1e-6, "a rotated rect stays a native rectangle")
        #expect(abs(tilted.fills[0].color.g - 128.0 / 255) < 1e-9)
        #expect(abs(tilted.width - 40) < 1e-6 && abs(tilted.height - 20) < 1e-6)
        let corners = tilted.pageCorners
        #expect(corners.contains { Self.close($0, CGPoint(x: 30, y: 70) + CGPoint(x: -20, y: -10).rotated(by: .pi / 4)) })

        let rule = try #require(Self.node(r, "Rule"))
        #expect(rule.kind == .path && rule.fills.isEmpty && rule.strokes.first?.dash == 4)
        let text = try #require(r.nodes.first { $0.kind == .text })
        #expect(text.text == "ignored" && r.nodes.count == 6, "text imports as a text layer")
    }

    @Test func pathCommandsAreExact() throws {
        // Relative commands, H/V, S/T reflections, packed numbers and arc flags.
        let svg = """
        <svg viewBox="0 0 100 100"><path id="P" d="m10 10h20v10l-5-5.5.5.5c0 10 10 10 10 0s10-10 10 0q5 10 10 0t10 0M60 60a20 20 0 0120 20z"/></svg>
        """
        let r = try #require(SVGImporter.parse(svg))
        let n = try #require(Self.node(r, "P"))
        let v = try #require(n.path)
        #expect(v.contours.count == 2)
        #expect(v.contourClosedFlags == [false, true])
        let a = Self.anchors(n)
        let expected: [CGPoint] = [CGPoint(x: 10, y: 10), CGPoint(x: 30, y: 10), CGPoint(x: 30, y: 20), CGPoint(x: 25, y: 14.5),
                                   CGPoint(x: 25.5, y: 15), CGPoint(x: 35.5, y: 15), CGPoint(x: 45.5, y: 15),
                                   CGPoint(x: 55.5, y: 15), CGPoint(x: 65.5, y: 15)]
        #expect(zip(a, expected).allSatisfy { Self.close($0, $1) }, "\(a)")
        // S reflects the previous control (35.5, 25) through (35.5, 15).
        let sIndex = 5
        #expect(Self.close(v.points[sIndex].outC!.applying(n.transform), CGPoint(x: 35.5, y: 5)))
        // The arc is a clockwise quarter circle centred at (60, 80): its midpoint sits on the circle.
        let arcStart = v.contours[1].lowerBound
        let mid = v.cubic(arcStart, arcStart + 1).point(at: 0.5).applying(n.transform)
        #expect(abs(mid.distance(to: CGPoint(x: 60, y: 80)) - 20) < 0.01)
        #expect(mid.x > 60 + 14 && mid.y < 80 - 14, "bulges toward the top-right")
    }

    @Test func viewBoxScalesGeometryAndStrokes() throws {
        let svg = ##"<svg width="48" height="48" viewBox="0 0 24 24" fill="none" stroke="currentColor" color="#336699" stroke-width="1.5"><path id="Check" d="M4 12l5 5L20 6"/></svg>"##
        let r = try #require(SVGImporter.parse(svg))
        let n = try #require(Self.node(r, "Check"))
        #expect(Self.anchors(n).map(\.x) == [8, 18, 40])
        #expect(n.strokes.first?.width == 3 && n.strokes.first?.color == RGBA(hex: "336699"))
        #expect(n.fills.isEmpty)
    }

    @Test func evenOddHolesSurviveNonzeroRendering() throws {
        // Two circles drawn the same direction: evenodd punches a hole, nonzero would not.
        let svg = """
        <svg width="100" height="100" viewBox="0 0 100 100"><path id="Ring" fill-rule="evenodd" fill="black" d="M50 10a40 40 0 1 1 0 80a40 40 0 1 1 0-80zM50 30a20 20 0 1 1 0 40a20 20 0 1 1 0-40z"/></svg>
        """
        let r = try #require(SVGImporter.parse(svg))
        let n = try #require(Self.node(r, "Ring"))
        #expect(n.path?.contourClosedFlags == [true, true])
        let path = ShapeGeometry.path(for: n)
        let local = { (p: CGPoint) in p.applying(n.transform.inverted()) }
        #expect(!path.contains(local(CGPoint(x: 50, y: 50))), "the hole stays empty under nonzero filling")
        #expect(path.contains(local(CGPoint(x: 50, y: 20))), "the ring itself is filled")
    }

    @Test func pastingInsertsLayersIntoTheDocument() throws {
        let editor = Editor()
        editor.viewportSize = CGSize(width: 800, height: 600)
        #expect(editor.insertSVG(Self.report))
        let id = try #require(editor.selection.first)
        let n = try #require(editor.document.nodes[id])
        #expect(n.kind == .path && editor.document.assets.isEmpty)
        // Editable in vector edit mode and with corner radius like any drawn path.
        #expect(n.kind.supportsCornerRadius && n.path?.segments.count == 7)
        // Not SVG at all → nothing imported.
        #expect(!editor.insertSVG("<svg></svg>"))
        #expect(SVGImporter.parse("hello") == nil)
    }
}
