import Foundation
import Testing
@testable import DesignerRendering

/// Uniform scaling (K): geometry and every size-like property scale together.
struct ScaleTests {
    @Test func scalesGeometryAndStyleAboutTheAnchor() {
        var doc = DesignDocument()
        var frame = Node(kind: .frame, name: "Frame", rect: CGRect(x: 100, y: 100, width: 200, height: 100))
        frame.cornerRadius = 8
        frame.strokes = [Stroke(width: 2, dash: 4)]
        frame.shadows = [Shadow(x: 1, y: 4, blur: 12)]
        doc.insert(frame, parent: nil, pageIndex: 0)
        let child = Node(kind: .rectangle, name: "Child", rect: CGRect(x: 150, y: 120, width: 20, height: 10))
        doc.insert(child, parent: frame.id, pageIndex: 0)

        Editor.scaleUniform([frame.id], by: 2, about: CGPoint(x: 100, y: 100), in: &doc)

        let f = doc.nodes[frame.id]!, c = doc.nodes[child.id]!
        #expect(f.rect == CGRect(x: 100, y: 100, width: 400, height: 200))
        #expect(f.cornerRadius == 16)
        #expect(f.strokes[0].width == 4 && f.strokes[0].dash == 8)
        #expect(f.shadows[0].x == 2 && f.shadows[0].y == 8 && f.shadows[0].blur == 24)
        // Children move with the parent relative to the anchor.
        #expect(c.rect == CGRect(x: 200, y: 140, width: 40, height: 20))
    }

    @Test func scalesPathPointsAndHalvesBack() {
        var doc = DesignDocument()
        var n = Node(kind: .path, name: "Path", rect: CGRect(x: 0, y: 0, width: 100, height: 50))
        n.path = VectorPath(points: [PathPoint(CGPoint(x: 0, y: 0), outC: CGPoint(x: 30, y: 10)), PathPoint(CGPoint(x: 100, y: 50))])
        doc.insert(n, parent: nil, pageIndex: 0)

        Editor.scaleUniform([n.id], by: 0.5, about: CGPoint(x: 50, y: 25), in: &doc)
        let m = doc.nodes[n.id]!
        #expect(m.rect == CGRect(x: 25, y: 12.5, width: 50, height: 25))
        #expect(m.path!.points[0].outC == CGPoint(x: 15, y: 5))
        #expect(m.path!.points[1].p == CGPoint(x: 50, y: 25))
    }

    /// Scaling an instance scales what it takes from its main, without overriding any of it.
    @Test func scaledInstancesStayScaledAndLinked() throws {
        var doc = DesignDocument()
        var main = Node(kind: .frame, name: "Key", rect: CGRect(x: 0, y: 0, width: 200, height: 100))
        main.isComponent = true
        doc.insert(main, parent: nil, pageIndex: 0)
        var base = Node(kind: .rectangle, name: "Base", rect: CGRect(x: 20, y: 10, width: 160, height: 80))
        base.cornerRadius = 22
        base.strokes = [Stroke(width: 4)]
        base.shadows = [Shadow(x: 0, y: 6, blur: 2, spread: 10)]
        doc.insert(base, parent: main.id, pageIndex: 0)
        let made = try #require(Components.makeInstance(of: main.id, in: doc))
        for n in made.nodes { doc.nodes[n.id] = n }
        doc.pages[0].rootIDs.append(made.root)

        let editor = Editor(document: doc)
        editor.selection = [made.root]
        editor.scaleAnchor = .zero
        editor.scaleSelection(by: 0.5)
        func layer() throws -> Node { try #require(editor.document.nodes[editor.document.nodes[made.root]?.childIDs.first ?? UUID()]) }
        var kid = try layer()
        #expect(editor.document.nodes[made.root]?.rect == CGRect(x: 0, y: 0, width: 100, height: 50))
        #expect(kid.rect == CGRect(x: 10, y: 5, width: 80, height: 40))
        #expect(kid.cornerRadius == 11 && kid.strokes[0].width == 2)
        #expect(kid.shadows[0].y == 3 && kid.shadows[0].spread == 5)
        #expect(!kid.hasOverrides && editor.document.nodes[made.root]?.hasOverrides == false)

        editor.selection = [base.id]
        editor.updateSelection(key: "radius", name: "Corner Radius") { $0.cornerRadius = 30 }
        #expect(try layer().cornerRadius == 15)

        editor.selection = [made.root]
        editor.scaleSelection(by: 2)
        kid = try layer()
        #expect(kid.cornerRadius == 30 && kid.rect == CGRect(x: 20, y: 10, width: 160, height: 80))
        #expect(editor.document.nodes[made.root]?.componentScale == nil)
    }
}
