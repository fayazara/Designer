import CoreGraphics
import Foundation
import Testing
@testable import DesignerRendering

struct SnapTests {
    private func engine(_ rects: [CGRect], siblings: Bool = true) -> SnapEngine {
        var doc = DesignDocument()
        for r in rects { doc.insert(Node(kind: .rectangle, name: "R", rect: r), parent: nil, pageIndex: 0) }
        let editor = Editor(document: doc)
        editor.viewportSize = CGSize(width: 1000, height: 800)
        var e = SnapEngine(editor: editor, excluding: [])
        if siblings { e.setSiblings(rects) }
        return e
    }

    @Test func alignmentGuidesMarkEveryAlignedPoint() {
        let e = engine([CGRect(x: 0, y: 0, width: 100, height: 100)], siblings: false)
        // Left edge 3 away from the rect's left edge, well below it.
        let r = e.snap(CGRect(x: 3, y: 200, width: 40, height: 20), threshold: 6, ys: [])
        #expect(r.dx == -3)
        let g = try! #require(r.guides.first { $0.vertical && $0.position == 0 })
        #expect(g.start == 0 && g.end == 220)
        #expect(Set(g.marks) == [0, 100, 200, 220])
    }

    @Test func centresBetweenTwoNeighbours() {
        let e = engine([CGRect(x: 0, y: 0, width: 50, height: 50), CGRect(x: 200, y: 0, width: 50, height: 50)])
        // A 50-wide box centred between them sits at x 100 (gaps of 50); start 3 off.
        let r = e.snap(CGRect(x: 103, y: 10, width: 50, height: 20), threshold: 6, ys: [])
        #expect(r.dx == -3)
        let gaps = r.guides.compactMap(\.gap)
        #expect(gaps.count == 2 && gaps.allSatisfy { abs($0 - 50) < 0.01 })
    }

    @Test func repeatsAnExistingGap() {
        // Two rects 20 apart; a third placed after them snaps to the same 20 gap.
        let e = engine([CGRect(x: 0, y: 0, width: 40, height: 40), CGRect(x: 60, y: 0, width: 40, height: 40)])
        let r = e.snap(CGRect(x: 123, y: 5, width: 30, height: 30), threshold: 6, ys: [])
        #expect(r.dx == -3)
        let gaps = r.guides.compactMap(\.gap)
        #expect(gaps.count == 2 && gaps.allSatisfy { abs($0 - 20) < 0.01 })
    }

    @Test func spacingIgnoresLayersOutOfTheRow() {
        let e = engine([CGRect(x: 0, y: 0, width: 40, height: 40), CGRect(x: 60, y: 0, width: 40, height: 40)])
        let r = e.snap(CGRect(x: 123, y: 300, width: 30, height: 30), threshold: 6, ys: [])
        #expect(r.dx == 0)
    }

    @Test func alignmentBeatsEqualSpacingOnTies() {
        let e = engine([CGRect(x: 0, y: 0, width: 40, height: 40), CGRect(x: 60, y: 0, width: 40, height: 40)])
        let r = e.snap(CGRect(x: 102, y: 0, width: 40, height: 40), threshold: 6)
        #expect(r.dx == -2) // left edge onto the right edge at 100 (closer than the 20 gap at 120)
        #expect(r.guides.allSatisfy { $0.gap == nil })
    }
}
