import AppKit
import Testing
@testable import DesignerRendering

/// Deterministic, so a failure can be reproduced from its seed.
private struct Random: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    mutating func chance(_ p: Double) -> Bool { Double.random(in: 0..<1, using: &self) < p }
    mutating func value(_ r: ClosedRange<Double>) -> Double { Double.random(in: r, using: &self).rounded() }
}

@Suite struct SceneDiffTests {
    static let side = 260

    private static func color(_ r: inout Random) -> RGBA {
        RGBA(.random(in: 0...1, using: &r), .random(in: 0...1, using: &r), .random(in: 0...1, using: &r), r.chance(0.3) ? 0.5 : 1)
    }

    private static func dress(_ n: inout Node, _ r: inout Random) {
        n.fills = [Paint(color(&r))]
        if r.chance(0.2) { n.strokes = [Stroke(color: color(&r), width: r.value(1...6))] }
        if r.chance(0.15) { n.shadows = [Shadow(x: r.value(-6...6), y: r.value(0...10), blur: r.value(0...12))] }
        if r.chance(0.06) { n.layerBlur = Blur(radius: r.value(2...8)) }
        if r.chance(0.05) { n.backgroundBlur = Blur(radius: r.value(2...8)); n.fills = [Paint(RGBA(1, 1, 1, 0.3))] }
        if r.chance(0.15) { n.opacity = 0.6 }
        if r.chance(0.12) { n.rotation = r.value(-40...40) }
        if r.chance(0.1) { n.isMask = true }
    }

    private static func document(_ r: inout Random) -> DesignDocument {
        var doc = DesignDocument()
        func fill(_ parent: UUID?, _ area: CGRect, depth: Int) {
            for _ in 0..<(depth == 0 ? 6 : Int(r.value(2...5))) {
                let w = r.value(12...90), h = r.value(12...90)
                let rect = CGRect(x: r.value(area.minX...max(area.minX, area.maxX - 10)), y: r.value(area.minY...max(area.minY, area.maxY - 10)), width: w, height: h)
                let container = depth < 2 && r.chance(0.4)
                var n = Node(kind: container ? (r.chance(0.5) ? .frame : .group) : [.rectangle, .ellipse, .star].randomElement(using: &r)!, name: "n", rect: rect)
                if n.kind != .group { dress(&n, &r) }
                if n.kind == .frame {
                    n.clipsContent = r.chance(0.6)
                    // See-through frames paint their content's shadow, away from the edited layer.
                    if r.chance(0.3) { n.fills = []; n.shadows = [Shadow(x: 14, y: 14, blur: 6)] }
                }
                doc.insert(n, parent: parent, pageIndex: 0)
                if container {
                    fill(n.id, rect, depth: depth + 1)
                    if n.kind == .group {
                        if r.chance(0.35) {
                            doc.nodes[n.id]?.booleanOp = .subtract
                            doc.nodes[n.id]?.fills = [Paint(color(&r))]
                            // Painted from the combined outline, so they reach past the edited layer.
                            doc.nodes[n.id]?.shadows = [Shadow(x: 18, y: 18, blur: 0)]
                            doc.nodes[n.id]?.strokes = [Stroke(color: color(&r), width: 4)]
                        } else if r.chance(0.2) { doc.nodes[n.id]?.opacity = 0.5 }
                        doc.fitGroup(n.id)
                    }
                }
            }
        }
        fill(nil, CGRect(x: 10, y: 10, width: 220, height: 220), depth: 0)
        return doc
    }

    /// `cull` limits drawing to an area through the scene index, as the canvas does.
    private static func pixels(_ doc: DesignDocument, index: SceneIndex? = nil, cull: CGRect? = nil) -> [UInt32] {
        var out = [UInt32](repeating: 0, count: side * side)
        out.withUnsafeMutableBytes { bytes in
            let ctx = CGContext(data: bytes.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)!
            ctx.setFillColor(.white)
            ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
            ctx.translateBy(x: 0, y: CGFloat(side))
            ctx.scaleBy(x: 1, y: -1)
            var renderer = Renderer(document: doc, shadowScale: 1)
            renderer.index = index
            renderer.cull = cull
            renderer.drawPage(0, in: ctx)
        }
        return out
    }

    private static func edit(_ editor: Editor, _ r: inout Random) -> String {
        let ids = editor.document.descendants(ofPage: 0)
        guard let id = ids.randomElement(using: &r), let n = editor.document.nodes[id] else { return "none" }
        let color = color(&r), dx = r.value(-40...40), dy = r.value(-40...40), pick = Int(r.value(0...12))
        switch pick {
        case 0, 1: editor.beginGesture(); editor.updateInGesture { $0.translate(id, dx: dx, dy: dy); $0.refreshAncestorGroups(of: id) }; editor.endGesture("Move"); return "move"
        case 2: editor.perform("Fill") { $0.nodes[id]?.fills = [Paint(color)] }; return "fill"
        case 3: editor.perform("Hide") { $0.nodes[id]?.isVisible.toggle() }; return "visible"
        case 4: editor.perform("Delete") { $0.delete(id) }; return "delete"
        case 5: editor.perform("Order") { doc in
            if let p = n.parentID { doc.nodes[p]!.childIDs.shuffle(using: &r) } else { doc.pages[0].rootIDs.shuffle(using: &r) }
        }; return "shuffle"
        case 6: editor.perform("Front") { $0.move(id, toParent: n.parentID, pageIndex: 0, at: nil) }; return "front"
        case 7: editor.perform("Mask") { $0.nodes[id]?.isMask = n.isMask == true ? nil : true }; return "mask"
        case 8: editor.perform("Out") { $0.move(id, toParent: nil, pageIndex: 0, at: 0) }; return "reparent"
        case 9: editor.perform("Resize") { $0.nodes[id]?.width += 15; $0.refreshAncestorGroups(of: id) }; return "resize"
        case 10: editor.perform("Blur") { $0.nodes[id]?.layerBlur = n.layerBlur == nil ? Blur(radius: 6) : nil }; return "blur"
        case 11: editor.perform("Clip") { $0.nodes[id]?.clipsContent.toggle(); $0.nodes[id]?.opacity = 0.8 }; return "clip"
        default: editor.perform("Copy") { doc in
            guard let c = doc.cloneSubtree(id) else { return }
            for m in c.nodes { doc.nodes[m.id] = m }
            doc.insert(doc.nodes[c.root]!, parent: nil, pageIndex: 0)
            doc.translate(c.root, dx: dx, dy: dy)
        }; return "copy"
        }
    }

    /// Every pixel an edit changes lies inside the damage it reports, and the index updated in
    /// place finds the same layers as one built from scratch.
    @Test(arguments: 0..<24) func damageCoversEveryChangedPixel(seed: Int) {
        var r = Random(state: UInt64(seed) &* 7919 &+ 17)
        let editor = Editor(document: Self.document(&r))
        let undo = UndoManager()
        undo.groupsByEvent = false
        editor.undoManager = undo
        var damage: [CGRect]? = []
        editor.onDamage = { regions in damage = regions.flatMap { new in damage.map { $0 + new } } }
        _ = editor.sceneIndex
        var before = Self.pixels(editor.document)
        for step in 0..<14 {
            damage = []
            let what: String
            if undo.canUndo, r.chance(0.12) { undo.undo(); what = "undo" } else {
                undo.beginUndoGrouping()
                what = Self.edit(editor, &r)
                undo.endUndoGrouping()
            }
            let after = Self.pixels(editor.document)
            if let damage {
                let reach = editor.sceneIndex.blurReach + 1
                let areas = damage.map { $0.insetBy(dx: -reach, dy: -reach) }
                let missed = (0..<after.count).first { i in
                    guard after[i] != before[i] else { return false }
                    let p = CGPoint(x: Double(i % Self.side) + 0.5, y: Double(i / Self.side) + 0.5)
                    return !areas.contains { $0.contains(p) }
                }
                #expect(missed == nil, "seed \(seed) step \(step) \(what): pixel \(missed.map { "\($0 % Self.side),\($0 / Self.side)" } ?? "") changed outside the damage")
            }
            #expect(editor.sceneIndex.blurReach == SceneIndex(editor.document, page: 0).blurReach)
            #expect(editor.sceneIndex.hasMasks == SceneIndex(editor.document, page: 0).hasMasks)
            #expect(editor.sceneIndex.frames == SceneIndex(editor.document, page: 0).frames)
            before = after
        }
    }

    /// Long lists are looked up through a grid, which edits have to keep in step.
    @Test func indexFollowsEditsInLongLists() {
        var doc = DesignDocument()
        var ids: [UUID] = []
        for i in 0..<400 {
            let n = Node(kind: .rectangle, name: "\(i)", rect: CGRect(x: (i % 20) * 30, y: (i / 20) * 30, width: 20, height: 20))
            doc.insert(n, parent: nil, pageIndex: 0)
            ids.append(n.id)
        }
        let editor = Editor(document: doc)
        _ = editor.sceneIndex
        var r = Random(state: 5)
        for step in 0..<60 {
            let id = editor.currentPage.rootIDs.randomElement(using: &r)!
            switch step % 4 {
            case 0: editor.perform("Delete") { $0.delete(id) }
            case 1: editor.perform("Move") { $0.translate(id, dx: 111, dy: 45) }
            case 2: editor.perform("Order") { $0.move(id, toParent: nil, pageIndex: 0, at: 3) }
            default: editor.perform("Add") { $0.insert(Node(kind: .ellipse, name: "new", rect: CGRect(x: 50, y: 50, width: 9, height: 9)), parent: nil, pageIndex: 0, at: 7) }
            }
            let roots = editor.currentPage.rootIDs, fresh = SceneIndex(editor.document, page: 0)
            let area = CGRect(x: r.value(0...500), y: r.value(0...500), width: 60, height: 60)
            #expect(editor.sceneIndex.candidates(roots, parent: nil, in: area) == fresh.candidates(roots, parent: nil, in: area))
        }
    }

    @Test func renamingDamagesNothing() throws {
        var doc = DesignDocument()
        let n = Node(kind: .rectangle, name: "A", rect: CGRect(x: 0, y: 0, width: 10, height: 10))
        doc.insert(n, parent: nil, pageIndex: 0)
        let editor = Editor(document: doc)
        var damage: [CGRect]?
        editor.onDamage = { damage = $0 }
        editor.perform("Rename") { $0.nodes[n.id]?.name = "B" }
        #expect(damage == [])
        editor.perform("Lock") { $0.nodes[n.id]?.isLocked = true }
        #expect(damage == [])
        editor.perform("Move") { $0.nodes[n.id]?.x = 100 }
        #expect(damage?.isEmpty == false)
    }

    @Test func undoRedrawsOnlyWhatComesBack() {
        var doc = DesignDocument()
        let a = Node(kind: .rectangle, name: "A", rect: CGRect(x: 0, y: 0, width: 10, height: 10))
        let b = Node(kind: .rectangle, name: "B", rect: CGRect(x: 5000, y: 0, width: 10, height: 10))
        doc.insert(a, parent: nil, pageIndex: 0)
        doc.insert(b, parent: nil, pageIndex: 0)
        let editor = Editor(document: doc)
        let undo = UndoManager()
        editor.undoManager = undo
        editor.perform("Move") { $0.nodes[a.id]?.x = 100 }
        var damage: [CGRect]?
        editor.onDamage = { damage = $0 }
        undo.undo()
        #expect(editor.document.nodes[a.id]?.x == 0)
        #expect(damage.map { $0.allSatisfy { $0.maxX < 1000 } } == true && damage?.isEmpty == false)
    }

    @Test func reorderFindsWhatMoved() {
        let ids = (0..<6).map { _ in UUID() }
        #expect(SceneDiff.reordered(ids, ids).isEmpty)
        #expect(SceneDiff.reordered(ids, Array(ids.dropFirst())).isEmpty, "removing one moves none")
        #expect(SceneDiff.reordered(ids, Array(ids.dropFirst()) + [ids[0]]) == [ids[0]])
        #expect(SceneDiff.reordered(ids, [ids[5]] + ids.dropLast()) == [ids[5]])
        #expect(Set(SceneDiff.reordered(ids, [ids[0], ids[4], ids[2], ids[3], ids[1], ids[5]])) == Set(ids[1...4]))
    }

    @Test func layersSortInPaintingOrder() {
        var r = Random(state: 99)
        let doc = Self.document(&r)
        let order = doc.descendants(ofPage: 0)
        #expect(doc.sortedByZ(order.shuffled(using: &r)) == order)
    }
}

@Suite struct NodeTableTests {
    private func table(_ count: Int) -> (NodeTable, [UUID]) {
        var t = NodeTable()
        let ids = (0..<count).map { _ in UUID() }
        for (i, id) in ids.enumerated() { t[id] = Node(kind: .rectangle, name: "\(i)", rect: .zero) }
        return (t, ids)
    }

    @Test func behavesLikeADictionary() {
        var t = NodeTable()
        var d: [UUID: Node] = [:]
        var r = Random(state: 3)
        var ids: [UUID] = []
        for step in 0..<3000 {
            switch Int(r.value(0...4)) {
            case 0, 1:
                let id = UUID(), n = Node(kind: .star, name: "\(step)", rect: .zero)
                t[id] = n; d[id] = n; ids.append(id)
            case 2: if let id = ids.randomElement(using: &r) { t[id] = nil; d[id] = nil }
            case 3: if let id = ids.randomElement(using: &r) { t[id]?.x += 5; d[id]?.x += 5 }
            default: if let id = ids.randomElement(using: &r) { t[id]?.childIDs.append(id); d[id]?.childIDs.append(id) }
            }
            #expect(t.count == d.count)
        }
        #expect(t.keys == Set(d.keys))
        for (id, n) in t { #expect(d[id] == n) }
        for id in ids { #expect(t[id] == d[id] && t.contains(id) == (d[id] != nil)) }
        t[UUID()]?.x = 4
        #expect(t.count == d.count, "changing a missing layer adds nothing")
    }

    @Test func copiesAreIndependent() {
        var (t, ids) = table(2000)
        let snapshot = t
        t[ids[7]]?.name = "changed"
        t[ids[8]] = nil
        let added = UUID()
        t[added] = Node(kind: .text, name: "new", rect: .zero)
        #expect(snapshot[ids[7]]?.name == "7" && snapshot[ids[8]]?.name == "8" && snapshot[added] == nil)
        #expect(snapshot.count == 2000 && t.count == 2000)
        #expect(Set(t.changes(since: snapshot)) == [ids[7], ids[8], added])
        #expect(Set(snapshot.changes(since: t)) == [ids[7], ids[8], added])
        #expect(t.sharesNode(ids[9], with: snapshot) && !t.sharesNode(ids[7], with: snapshot))
        t[ids[7]]?.name = "7"
        t[ids[8]] = snapshot[ids[8]]
        t[added] = nil
        #expect(t == snapshot, "equal contents are no change, even after being rewritten")
    }

    @Test func snapshotsStaySafeAcrossThreads() async {
        var (t, ids) = table(600)
        let start = t
        await withTaskGroup(of: Bool.self) { group in
            for round in 0..<40 {
                let snapshot = t
                group.addTask { snapshot.values.reduce(0) { $0 + $1.width } >= 0 && snapshot.count == 600 }
                for id in ids.shuffled().prefix(50) { t[id]?.width = Double(round) }
            }
            for await ok in group { #expect(ok) }
        }
        #expect(ids.allSatisfy { start[$0]?.width == 0 })
    }
}

private extension DesignDocument {
    func descendants(ofPage i: Int) -> [UUID] { pages[i].rootIDs.flatMap { [$0] + descendants(of: $0) } }
}
