import AppKit
import Foundation
import Testing
@testable import DesignerRendering

/// Figma-style constraints: each mode, nesting, groups, ⌘ bypass, auto layout and undo.
@MainActor
struct ConstraintTests {
    /// A 200×100 frame at (100, 100) holding a 40×20 rectangle at local (10, 20).
    struct Fixture {
        var doc = DesignDocument()
        let frame: UUID
        let child: UUID

        init(horizontal: ConstraintKind = .start, vertical: ConstraintKind = .start, kind: NodeKind = .rectangle) {
            let f = Node(kind: .frame, name: "Frame", rect: CGRect(x: 100, y: 100, width: 200, height: 100))
            var c = Node(kind: kind, name: "Child", rect: CGRect(x: 110, y: 120, width: 40, height: 20))
            c.constraints = NodeConstraints(horizontal: horizontal, vertical: vertical)
            frame = f.id; child = c.id
            doc.insert(f, parent: nil, pageIndex: 0)
            doc.insert(c, parent: frame, pageIndex: 0)
        }

        var childRect: CGRect { doc.nodes[child]!.rect }
        var frameRect: CGRect { doc.nodes[frame]!.rect }
    }

    /// Resizes the frame to 300×200 keeping its top-left, as the inspector does.
    func grow(_ f: inout Fixture, applyConstraints: Bool = true) {
        let e = Editor(document: f.doc)
        e.selection = [f.frame]
        e.setSize(width: 300, height: 200, applyConstraints: applyConstraints)
        f.doc = e.document
    }

    // MARK: Every mode

    @Test(arguments: [
        (ConstraintKind.start, 110.0, 40.0), (.end, 210, 40), (.both, 110, 140), (.center, 160, 40), (.scale, 115, 60),
    ])
    func horizontalModes(kind: ConstraintKind, x: Double, w: Double) {
        var f = Fixture(horizontal: kind)
        grow(&f)
        #expect(f.frameRect.size == CGSize(width: 300, height: 200))
        #expect(abs(f.childRect.minX - x) < 1e-6 && abs(f.childRect.width - w) < 1e-6, "\(kind): \(f.childRect)")
        #expect(f.childRect.minY == 120 && f.childRect.height == 20, "vertical default keeps top and height")
    }

    @Test(arguments: [
        (ConstraintKind.start, 120.0, 20.0), (.end, 220, 20), (.both, 120, 120), (.center, 170, 20), (.scale, 140, 40),
    ])
    func verticalModes(kind: ConstraintKind, y: Double, h: Double) {
        var f = Fixture(vertical: kind)
        grow(&f)
        #expect(abs(f.childRect.minY - y) < 1e-6 && abs(f.childRect.height - h) < 1e-6, "\(kind): \(f.childRect)")
        #expect(f.childRect.minX == 110 && f.childRect.width == 40)
    }

    @Test func defaultConstraintsAreLeftTop() {
        var f = Fixture()
        f.doc.nodes[f.child]?.constraints = nil
        grow(&f)
        #expect(f.childRect == CGRect(x: 110, y: 120, width: 40, height: 20))
    }

    @Test func draggingTheLeftEdgeMovesTheFrameOrigin() {
        // The left edge moves 20 right and the right edge stays: 100…300 becomes 120…300.
        func resized(_ kind: ConstraintKind) -> CGRect {
            var f = Fixture(horizontal: kind)
            let old = f.doc.nodes[f.frame]!
            f.doc.nodes[f.frame]?.x = 120
            f.doc.nodes[f.frame]?.width = 180
            ConstraintEngine.reflow(frame: f.frame, from: old, in: &f.doc)
            return f.childRect
        }
        #expect(resized(.start).minX == 130, "left-pinned children travel with the left edge")
        #expect(resized(.end).minX == 110, "right-pinned children stay where they are on the page")
        #expect(resized(.both) == CGRect(x: 130, y: 120, width: 20, height: 20))
    }

    // MARK: Bypass, K, nesting, groups

    @Test func commandBypassResizesTheFrameAlone() {
        var f = Fixture(horizontal: .both, vertical: .scale)
        grow(&f, applyConstraints: false)
        #expect(f.frameRect.size == CGSize(width: 300, height: 200))
        #expect(f.childRect == CGRect(x: 110, y: 120, width: 40, height: 20))
    }

    @Test func uniformScaleIgnoresConstraints() {
        var f = Fixture(horizontal: .end, vertical: .center)
        Editor.scaleUniform([f.frame], by: 2, about: CGPoint(x: 100, y: 100), in: &f.doc)
        #expect(f.frameRect.size == CGSize(width: 400, height: 200))
        #expect(f.childRect == CGRect(x: 120, y: 140, width: 80, height: 40), "every layer scales; nothing is constrained")
    }

    @Test func nestedFramesResizeAndApplyTheirOwnChildren() {
        var doc = DesignDocument()
        let outer = Node(kind: .frame, name: "Outer", rect: CGRect(x: 0, y: 0, width: 200, height: 200))
        var inner = Node(kind: .frame, name: "Inner", rect: CGRect(x: 20, y: 20, width: 100, height: 100))
        inner.constraints = NodeConstraints(horizontal: .both, vertical: .start)
        var leaf = Node(kind: .rectangle, name: "Leaf", rect: CGRect(x: 80, y: 40, width: 20, height: 20))
        leaf.constraints = NodeConstraints(horizontal: .end, vertical: .start)
        doc.insert(outer, parent: nil, pageIndex: 0)
        doc.insert(inner, parent: outer.id, pageIndex: 0)
        doc.insert(leaf, parent: inner.id, pageIndex: 0)

        let e = Editor(document: doc)
        e.selection = [outer.id]
        e.setSize(width: 300, height: nil)
        #expect(e.document.nodes[inner.id]!.rect == CGRect(x: 20, y: 20, width: 200, height: 100), "left & right stretches the inner frame")
        #expect(e.document.nodes[leaf.id]!.rect == CGRect(x: 180, y: 40, width: 20, height: 20), "and its right-pinned child rides the new edge")
    }

    @Test func groupsPassThroughToTheFrame() {
        var doc = DesignDocument()
        let frame = Node(kind: .frame, name: "F", rect: CGRect(x: 0, y: 0, width: 200, height: 100))
        let group = Node(kind: .group, name: "G", rect: CGRect(x: 10, y: 10, width: 130, height: 20))
        var a = Node(kind: .rectangle, name: "A", rect: CGRect(x: 10, y: 10, width: 20, height: 20))
        a.constraints = NodeConstraints(horizontal: .start)
        var b = Node(kind: .rectangle, name: "B", rect: CGRect(x: 120, y: 10, width: 20, height: 20))
        b.constraints = NodeConstraints(horizontal: .end)
        doc.insert(frame, parent: nil, pageIndex: 0)
        doc.insert(group, parent: frame.id, pageIndex: 0)
        doc.insert(a, parent: group.id, pageIndex: 0)
        doc.insert(b, parent: group.id, pageIndex: 0)
        doc.fitGroup(group.id)

        let e = Editor(document: doc)
        e.selection = [frame.id]
        e.setSize(width: 300, height: nil)
        #expect(e.document.nodes[a.id]!.rect.minX == 10)
        #expect(e.document.nodes[b.id]!.rect.minX == 220)
        #expect(e.document.nodes[group.id]!.rect == CGRect(x: 10, y: 10, width: 230, height: 20), "the group refits around its children")
    }

    @Test func rotatedChildrenAreMovedByTheirBoundingBox() {
        var f = Fixture(horizontal: .end, vertical: .start)
        f.doc.nodes[f.child]?.rotation = 45
        let before = f.doc.nodes[f.child]!.aabb
        grow(&f)
        let after = f.doc.nodes[f.child]!
        #expect(after.width == 40 && after.height == 20, "a rotated layer keeps its size")
        #expect(abs(after.aabb.maxX - (before.maxX + 100)) < 1e-6 && abs(after.aabb.minY - before.minY) < 1e-6)
    }

    @Test func textStretchedLeftAndRightBecomesFixedWidth() {
        var f = Fixture(horizontal: .both, kind: .text)
        f.doc.nodes[f.child]?.text = "Hello world"
        f.doc.nodes[f.child]?.textStyle = TextStyle()
        grow(&f)
        let t = f.doc.nodes[f.child]!
        #expect(t.textStyle?.sizing == .fixedWidth)
        #expect(abs(t.width - 140) < 1e-6)
    }

    @Test func textThatOnlyMovesKeepsItsAutoWidth() {
        var f = Fixture(horizontal: .end, kind: .text)
        f.doc.nodes[f.child]?.text = "Hello"
        f.doc.nodes[f.child]?.textStyle = TextStyle()
        let right = f.doc.nodes[f.child]!.rect.maxX
        grow(&f)
        #expect(f.doc.nodes[f.child]!.textStyle?.sizing == .autoWidth)
        #expect(f.doc.nodes[f.child]!.rect.maxX == right + 100)
    }

    // MARK: Auto layout

    @Test func inFlowChildrenIgnoreConstraintsButAbsoluteOnesFollowThem() {
        var doc = DesignDocument()
        var frame = Node(kind: .frame, name: "AL", rect: CGRect(x: 0, y: 0, width: 200, height: 100))
        var layout = AutoLayout()
        layout.paddingLeft = 10; layout.paddingTop = 10
        frame.autoLayout = layout
        var flow = Node(kind: .rectangle, name: "Flow", rect: CGRect(x: 0, y: 0, width: 40, height: 20))
        flow.constraints = NodeConstraints(horizontal: .end, vertical: .end)
        var free = Node(kind: .rectangle, name: "Free", rect: CGRect(x: 150, y: 70, width: 20, height: 20))
        free.layoutSizing = LayoutSizing(absolute: true)
        free.constraints = NodeConstraints(horizontal: .end, vertical: .end)
        doc.insert(frame, parent: nil, pageIndex: 0)
        doc.insert(flow, parent: frame.id, pageIndex: 0)
        doc.insert(free, parent: frame.id, pageIndex: 0)
        AutoLayoutEngine.solve(&doc, ids: nil)

        let e = Editor(document: doc)
        e.selection = [frame.id]
        e.setSize(width: 300, height: 200)
        #expect(e.document.nodes[flow.id]!.rect == CGRect(x: 10, y: 10, width: 40, height: 20), "auto layout still places it")
        #expect(e.document.nodes[free.id]!.rect == CGRect(x: 250, y: 170, width: 20, height: 20), "absolute child pinned bottom-right")
        #expect(!ConstraintEngine.hasConstraints(flow.id, in: e.document))
        #expect(ConstraintEngine.hasConstraints(free.id, in: e.document))
    }

    @Test func hugAxisChangesMoveAbsoluteChildren() {
        var doc = DesignDocument()
        var frame = Node(kind: .frame, name: "AL", rect: CGRect(x: 0, y: 0, width: 100, height: 40))
        frame.autoLayout = AutoLayout()
        frame.layoutSizing = LayoutSizing(horizontal: .hug, vertical: .fixed)
        let flow = Node(kind: .rectangle, name: "Flow", rect: CGRect(x: 0, y: 0, width: 60, height: 20))
        var free = Node(kind: .rectangle, name: "Free", rect: CGRect(x: 70, y: 10, width: 20, height: 20))
        free.layoutSizing = LayoutSizing(absolute: true)
        free.constraints = NodeConstraints(horizontal: .end)
        doc.insert(frame, parent: nil, pageIndex: 0)
        doc.insert(flow, parent: frame.id, pageIndex: 0)
        doc.insert(free, parent: frame.id, pageIndex: 0)
        AutoLayoutEngine.solve(&doc, ids: nil)
        // Hug shrank the frame from 100 to 60 wide; the right-pinned child went with the edge.
        #expect(doc.nodes[frame.id]!.width == 60)
        #expect(doc.nodes[free.id]!.rect.maxX == 50)
    }

    // MARK: Editor

    let undo = UndoManager()

    @Test func settingConstraintsUndoes() {
        let f = Fixture()
        let e = Editor(document: f.doc)
        undo.groupsByEvent = false
        e.undoManager = undo
        e.selection = [f.child]
        #expect(e.selectionHasConstraints)
        undo.beginUndoGrouping()
        e.setConstraint(.horizontal, .both)
        undo.endUndoGrouping()
        #expect(e.document.nodes[f.child]!.constraints == NodeConstraints(horizontal: .both, vertical: .start))
        undo.undo()
        #expect(e.document.nodes[f.child]!.resolvedConstraints.isDefault)
    }

    @Test func undoingAFrameResizeRestoresTheChildren() {
        let f = Fixture(horizontal: .both, vertical: .center)
        let e = Editor(document: f.doc)
        undo.groupsByEvent = false
        e.undoManager = undo
        e.selection = [f.frame]
        undo.beginUndoGrouping()
        e.setSize(width: 300, height: 200)
        undo.endUndoGrouping()
        #expect(e.document.nodes[f.child]!.rect != CGRect(x: 110, y: 120, width: 40, height: 20))
        undo.undo()
        #expect(e.document.nodes[f.frame]!.rect == CGRect(x: 100, y: 100, width: 200, height: 100))
        #expect(e.document.nodes[f.child]!.rect == CGRect(x: 110, y: 120, width: 40, height: 20))
    }

    @Test func gestureResizeRestartsFromTheOriginalsEveryUpdate() {
        let f = Fixture(horizontal: .both)
        let e = Editor(document: f.doc)
        e.selection = [f.frame]
        let originals = [f.frame: f.doc.nodes[f.frame]!, f.child: f.doc.nodes[f.child]!]
        func drag(to width: Double, apply: Bool) {
            e.updateInGesture(affecting: [f.frame]) { doc in
                var n = originals[f.frame]!
                n.childIDs = doc.nodes[f.frame]!.childIDs
                Editor.resize(&n, width: width, height: 100, anchorTopLeft: true)
                doc.nodes[f.frame] = n
                ConstraintEngine.reflow(frame: f.frame, from: originals[f.frame]!, in: &doc, originals: originals, apply: apply)
            }
        }
        e.beginGesture()
        for width in [260.0, 300, 240] { drag(to: width, apply: true) }
        #expect(e.document.nodes[f.child]!.width == 80, "a 240 wide frame stretches the child by 40, not compounded over earlier updates")
        drag(to: 300, apply: false)
        #expect(e.document.nodes[f.child]!.rect == CGRect(x: 110, y: 120, width: 40, height: 20), "⌘ mid-drag puts the child back")
        e.endGesture("Resize")
    }

    @Test func constraintsRoundTripAndOldFilesStillOpen() throws {
        var n = Node(kind: .rectangle, name: "R", rect: .zero)
        n.constraints = NodeConstraints(horizontal: .scale, vertical: .end)
        let back = try JSONDecoder().decode(Node.self, from: JSONEncoder().encode(n))
        #expect(back.constraints == n.constraints)

        var plain = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(Node(kind: .rectangle, name: "R", rect: .zero))) as? [String: Any])
        plain["constraints"] = nil
        let old = try JSONDecoder().decode(Node.self, from: JSONSerialization.data(withJSONObject: plain))
        #expect(old.constraints == nil && old.resolvedConstraints.isDefault)
    }

    @Test func settingBackToDefaultStoresNothing() {
        let f = Fixture(horizontal: .end)
        let e = Editor(document: f.doc)
        e.selection = [f.child]
        e.setConstraint(.horizontal, .start)
        #expect(e.document.nodes[f.child]!.constraints == nil)
    }
}
