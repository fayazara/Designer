import AppKit
import Foundation
import Testing
@testable import DesignerRendering

@MainActor
struct PrototypeTests {
    // MARK: Helpers

    @discardableResult
    private static func add(_ doc: inout DesignDocument, _ kind: NodeKind, _ name: String, _ rect: CGRect, parent: UUID? = nil,
                            configure: (inout Node) -> Void = { _ in }) -> UUID {
        var n = Node(kind: kind, name: name, rect: rect)
        configure(&n)
        doc.insert(n, parent: parent, pageIndex: 0)
        return n.id
    }

    /// Three 400×800 frames side by side (Home, Detail, Menu) with a button on Home.
    private struct Flow {
        var doc = DesignDocument()
        var home = UUID(), detail = UUID(), menu = UUID()
        var button = UUID(), label = UUID(), detailButton = UUID()

        init() {
            home = PrototypeTests.add(&doc, .frame, "Home", CGRect(x: 0, y: 0, width: 400, height: 800))
            detail = PrototypeTests.add(&doc, .frame, "Detail", CGRect(x: 600, y: 0, width: 400, height: 800))
            menu = PrototypeTests.add(&doc, .frame, "Menu", CGRect(x: 1200, y: 0, width: 200, height: 300))
            button = PrototypeTests.add(&doc, .rectangle, "Button", CGRect(x: 50, y: 100, width: 100, height: 40), parent: home)
            label = PrototypeTests.add(&doc, .text, "Label", CGRect(x: 60, y: 110, width: 40, height: 20), parent: home)
            detailButton = PrototypeTests.add(&doc, .rectangle, "Close", CGRect(x: 650, y: 100, width: 100, height: 40), parent: detail)
        }

        mutating func set(_ id: UUID, _ interactions: [Interaction]) { doc.nodes[id]?.interactions = interactions }

        func session(start: UUID? = nil) -> PrototypeSession { PrototypeSession(document: doc, pageIndex: 0, start: start ?? home)! }
    }

    // MARK: Model

    @Test func interactionRoundTrips() throws {
        var f = Flow()
        var i = Interaction(trigger: .afterDelay, action: .openOverlay, target: f.menu)
        i.delay = 1500
        i.overlay = OverlaySettings(position: .manual, manualX: 12, manualY: 34, closeOnOutsideClick: false, backgroundDim: 0.4)
        i.animation = TransitionAnimation(kind: .slideIn, direction: .up, easing: .spring, duration: 450)
        let hover = Interaction(trigger: .whileHovering, action: .changeTo, target: f.detail)
        f.set(f.button, [i, hover])
        f.doc.nodes[f.home]?.flowStart = "Onboarding"
        f.doc.nodes[f.home]?.overflowScroll = .vertical
        f.doc.pages[0].presentationBackground = RGBA(hex: "222222")

        let data = try JSONEncoder().encode(f.doc)
        let back = try JSONDecoder().decode(DesignDocument.self, from: data)
        #expect(back.nodes[f.button]?.interactions == [i, hover])
        #expect(back.nodes[f.button]?.interactions?.first == i)
        #expect(back.nodes[f.home]?.flowStart == "Onboarding")
        #expect(back.nodes[f.home]?.overflowScroll == .vertical)
        #expect(back.pages[0].presentationBackground == RGBA(hex: "222222"))
    }

    @Test func oldDocumentsDecodeWithoutPrototypeFields() throws {
        let node = Node(kind: .frame, name: "Old", rect: CGRect(x: 0, y: 0, width: 10, height: 10))
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(node)) as! [String: Any]
        for key in ["interactions", "flowStart", "overflowScroll"] { json.removeValue(forKey: key) }
        let decoded = try JSONDecoder().decode(Node.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(decoded.interactions == nil && decoded.flowStart == nil && decoded.overflowScroll == nil)
        #expect(decoded.resolvedOverflow == .none)

        // A plain document stores none of the new keys.
        let plain = try JSONEncoder().encode(Flow().doc)
        let text = String(decoding: plain, as: UTF8.self)
        #expect(!text.contains("interactions") && !text.contains("flowStart") && !text.contains("presentationBackground"))
    }

    @Test func animationReversal() {
        #expect(TransitionAnimation(kind: .moveIn, direction: .left).reversed.kind == .moveOut)
        #expect(TransitionAnimation(kind: .slideOut, direction: .up).reversed.kind == .slideIn)
        let push = TransitionAnimation(kind: .push, direction: .left).reversed
        #expect(push.kind == .push && push.direction == .right)
        #expect(TransitionAnimation.dissolve.reversed == .dissolve)
    }

    @Test func overlayPlacement() {
        let base = CGSize(width: 400, height: 800), o = CGSize(width: 200, height: 300)
        #expect(OverlaySettings(position: .centered).origin(overlay: o, base: base) == CGPoint(x: 100, y: 250))
        #expect(OverlaySettings(position: .top).origin(overlay: o, base: base) == CGPoint(x: 100, y: 0))
        #expect(OverlaySettings(position: .bottom).origin(overlay: o, base: base) == CGPoint(x: 100, y: 500))
        #expect(OverlaySettings(position: .manual, manualX: 10, manualY: 20).origin(overlay: o, base: base) == CGPoint(x: 10, y: 20))
    }

    // MARK: Connection geometry

    @Test func connectionHitTesting() {
        var f = Flow()
        f.set(f.button, [Interaction(target: f.detail)])
        let conns = PrototypeGeometry.connections(in: f.doc, pageIndex: 0)
        #expect(conns.count == 1)
        let c = conns[0]
        #expect(c.start == CGPoint(x: 150, y: 120), "starts on the right edge of the layer")
        #expect(c.end == CGPoint(x: 600, y: 400), "ends on the left edge of the target frame")
        #expect(c.arrival == CGVector(dx: 1, dy: 0))

        let mid = c.point(at: 0.5)
        #expect(PrototypeGeometry.hit(conns, at: mid, tolerance: 4, zoom: 1)?.interaction == c.interaction)
        #expect(PrototypeGeometry.hit(conns, at: CGPoint(x: mid.x, y: mid.y + 40), tolerance: 4, zoom: 1) == nil)
        #expect(c.distance(to: c.start) < 0.001)
        #expect(c.distance(to: CGPoint(x: 375, y: 700)) > 100)
    }

    @Test func targetlessConnectionsAreLabelPills() {
        var f = Flow()
        f.set(f.detailButton, [Interaction(trigger: .onClick, action: .back)])
        let c = PrototypeGeometry.connections(in: f.doc, pageIndex: 0)[0]
        #expect(!c.isNoodle && c.label == "Back")
        let pill = c.pillRect(zoom: 1)!
        #expect(PrototypeGeometry.hit([c], at: CGPoint(x: pill.midX, y: pill.midY), tolerance: 2, zoom: 1) != nil)
        #expect(PrototypeGeometry.hit([c], at: CGPoint(x: pill.maxX + 40, y: pill.midY), tolerance: 2, zoom: 1) == nil)
        // The pill keeps its on-screen size when zoomed out.
        #expect(c.pillRect(zoom: 0.5)!.width == pill.width * 2)
    }

    @Test func connectionsDropDeletedTargetsAndEnterFromTheRightSide() {
        var f = Flow()
        // A target behind the layer is entered from its right edge.
        f.doc.nodes[f.detailButton]?.interactions = [Interaction(target: f.home)]
        let back = PrototypeGeometry.connections(in: f.doc, pageIndex: 0)[0]
        #expect(back.end == CGPoint(x: 400, y: 400) && back.arrival == CGVector(dx: -1, dy: 0))
        // A target above or below is entered from the top or bottom.
        let (p, d) = PrototypeGeometry.entryPoint(into: CGRect(x: 0, y: 500, width: 300, height: 100), from: CGPoint(x: 150, y: 100),
                                                  sourceBox: CGRect(x: 50, y: 80, width: 100, height: 40))
        #expect(p == CGPoint(x: 150, y: 500) && d == CGVector(dx: 0, dy: 1))
        // Deleted target: no arrow.
        f.doc.delete(f.home)
        #expect(PrototypeGeometry.connections(in: f.doc, pageIndex: 0).isEmpty)
    }

    @Test func droppingAnArrowFindsTheTopFrame() {
        let f = Flow()
        #expect(PrototypeGeometry.frame(at: CGPoint(x: 700, y: 400), in: f.doc, pageIndex: 0) == f.detail)
        #expect(PrototypeGeometry.frame(at: CGPoint(x: 500, y: 400), in: f.doc, pageIndex: 0) == nil)
    }

    @Test func editorCachesConnectionsPerVersion() {
        var f = Flow()
        f.set(f.button, [Interaction(target: f.detail)])
        let e = Editor(document: f.doc)
        #expect(e.prototypeConnections.isEmpty, "nothing is computed outside Prototype mode")
        e.inspectorMode = .prototype
        #expect(e.prototypeConnections.count == 1)
        let cached = e.prototype.cache?.version
        _ = e.prototypeConnections
        #expect(e.prototype.cache?.version == cached)
        e.perform("move", structure: false) { $0.translate(f.detail, dx: 100, dy: 0) }
        #expect(e.prototypeConnections[0].end.x == 700, "rebuilt after an edit")
    }

    @Test func editorEditsInteractions() {
        let f = Flow()
        let e = Editor(document: f.doc)
        e.connect(f.button, to: f.detail, action: .navigate)
        let i = e.interactions(of: f.button)[0]
        #expect(i.target == f.detail && i.action == .navigate && i.trigger == .onClick)
        #expect(e.selectedConnection == ConnectionRef(node: f.button, interaction: i.id))
        e.retarget(ConnectionRef(node: f.button, interaction: i.id), to: f.menu, action: .navigate)
        #expect(e.interactions(of: f.button)[0].target == f.menu)
        #expect(e.deleteSelectedConnection())
        #expect(e.document.nodes[f.button]?.interactions == nil)
        e.setFlowStart([f.home], enabled: true)
        #expect(e.document.nodes[f.home]?.flowStart == "Flow 1")
        e.setFlowStart([f.detail], enabled: true)
        #expect(e.document.nodes[f.detail]?.flowStart == "Flow 2")
        e.setFlowStart([f.home], enabled: false)
        #expect(Prototype.flowStarts(in: e.document, pageIndex: 0) == [f.detail])
    }

    // MARK: Navigation state machine

    @Test func navigateAndBack() {
        var f = Flow()
        f.set(f.button, [Interaction(target: f.detail, animation: TransitionAnimation(kind: .moveIn, direction: .right))])
        f.set(f.detailButton, [Interaction(trigger: .onClick, action: .back)])
        let s = f.session()
        #expect(s.current == f.home)

        let go = s.fire(.onClick, chain: [f.home, f.button])
        guard case let .transition(from, to, anim, isBack) = go.first else { Issue.record("expected a transition"); return }
        #expect(from == f.home && to == f.detail && !isBack && anim.kind == .moveIn)
        #expect(s.current == f.detail && s.history.count == 1)

        let back = s.fire(.onClick, chain: [f.detail, f.detailButton])
        guard case let .transition(_, to2, anim2, isBack2) = back.first else { Issue.record("expected a transition"); return }
        #expect(to2 == f.home && isBack2)
        #expect(anim2.kind == .moveOut, "Back plays the way in, reversed")
        #expect(s.current == f.home && s.history.isEmpty)
        #expect(s.fire(.onClick, chain: [f.home]).isEmpty)
    }

    @Test func eventsBubbleFromTheDeepestLayer() {
        var f = Flow()
        f.set(f.home, [Interaction(target: f.menu)])
        f.set(f.button, [Interaction(target: f.detail)])
        let s = f.session()
        // The button wins over its parent frame; elsewhere the frame's own interaction fires.
        guard case let .transition(_, to, _, _) = s.fire(.onClick, chain: [f.home, f.button]).first else { Issue.record(); return }
        #expect(to == f.detail)
        s.restart()
        guard case let .transition(_, to2, _, _) = s.fire(.onClick, chain: [f.home]).first else { Issue.record(); return }
        #expect(to2 == f.menu)
        // A navigate with a missing target does nothing.
        var g = Flow()
        g.set(g.button, [Interaction(target: UUID())])
        #expect(g.session().fire(.onClick, chain: [g.home, g.button]).isEmpty)
    }

    @Test func overlaysOpenSwapAndClose() {
        var f = Flow()
        let second = Self.add(&f.doc, .frame, "Second", CGRect(x: 1600, y: 0, width: 300, height: 200))
        var open = Interaction(action: .openOverlay, target: f.menu)
        open.overlay = OverlaySettings(position: .bottom, closeOnOutsideClick: true, backgroundDim: 0.5)
        open.animation = TransitionAnimation(kind: .slideIn, direction: .up)
        f.set(f.button, [open])
        let close = Self.add(&f.doc, .rectangle, "Dismiss", CGRect(x: 1210, y: 10, width: 50, height: 30), parent: f.menu)
        f.set(close, [Interaction(action: .closeOverlay, target: nil)])
        let swap = Self.add(&f.doc, .rectangle, "Swap", CGRect(x: 1210, y: 100, width: 50, height: 30), parent: f.menu)
        f.set(swap, [Interaction(action: .swapOverlay, target: second)])

        let s = f.session()
        guard case let .openOverlay(entry) = s.fire(.onClick, chain: [f.home, f.button]).first else { Issue.record(); return }
        #expect(entry.frame == f.menu && entry.base == f.home && entry.settings.position == .bottom && entry.settings.backgroundDim == 0.5)
        #expect(s.overlays.count == 1 && s.current == f.home, "the frame underneath stays")
        // Opening the same overlay twice does nothing.
        #expect(s.fire(.onClick, chain: [f.home, f.button]).isEmpty)

        guard case let .swapOverlay(old, new, _) = s.fire(.onClick, chain: [f.menu, swap]).first else { Issue.record(); return }
        #expect(old.frame == f.menu && new.frame == second && s.overlays.map(\.frame) == [second])
        s.restart()

        _ = s.fire(.onClick, chain: [f.home, f.button])
        guard case let .closeOverlay(closed, anim) = s.fire(.onClick, chain: [f.menu, close]).first else { Issue.record(); return }
        #expect(closed.frame == f.menu && s.overlays.isEmpty)
        #expect(anim.kind == .slideOut, "closing reverses how it came in")

        // Clicking outside closes it, unless that is switched off.
        _ = s.fire(.onClick, chain: [f.home, f.button])
        #expect(s.clickOutsideOverlay().count == 1 && s.overlays.isEmpty)
        open.overlay?.closeOnOutsideClick = false
        f.set(f.button, [open])
        let sticky = f.session()
        _ = sticky.fire(.onClick, chain: [f.home, f.button])
        #expect(sticky.clickOutsideOverlay().isEmpty && sticky.overlays.count == 1)
        // Back closes the overlay before leaving the frame.
        guard case .closeOverlay = sticky.perform(Interaction(action: .back), from: f.button).first else { Issue.record(); return }
        #expect(sticky.overlays.isEmpty)
    }

    @Test func navigatingClosesOverlays() {
        var f = Flow()
        f.set(f.button, [Interaction(action: .openOverlay, target: f.menu)])
        let s = f.session()
        _ = s.fire(.onClick, chain: [f.home, f.button])
        _ = s.perform(Interaction(target: f.detail), from: f.button)
        #expect(s.overlays.isEmpty && s.current == f.detail)
    }

    @Test func afterDelayInteractionsAreScheduledPerFrame() {
        var f = Flow()
        var timed = Interaction(trigger: .afterDelay, action: .navigate, target: f.detail)
        timed.delay = 2500
        f.set(f.label, [timed])
        f.set(f.button, [Interaction(target: f.menu)])
        let s = f.session()
        let list = s.delayed(in: f.home)
        #expect(list.count == 1 && list[0].node == f.label && list[0].interaction.delayMilliseconds == 2500)
        #expect(s.delayed(in: f.detail).isEmpty)
        // A click does not fire it; performing it navigates like any other.
        #expect(s.fire(.onClick, chain: [f.home, f.label]).isEmpty)
        guard case let .transition(_, to, _, _) = s.perform(list[0].interaction, from: list[0].node).first else { Issue.record(); return }
        #expect(to == f.detail)
    }

    @Test func hoverAndPressTriggers() {
        var f = Flow()
        f.set(f.button, [Interaction(trigger: .mouseEnter, action: .openOverlay, target: f.menu),
                         Interaction(trigger: .mouseLeave, action: .closeOverlay, target: f.menu)])
        let s = f.session()
        #expect(s.hoverChanged(from: [], to: [f.home]).isEmpty)
        guard case .openOverlay = s.hoverChanged(from: [f.home], to: [f.home, f.button]).first else { Issue.record(); return }
        #expect(s.hoverChanged(from: [f.home, f.button], to: [f.home, f.button]).isEmpty, "no change, no event")
        guard case .closeOverlay = s.hoverChanged(from: [f.home, f.button], to: [f.home]).first else { Issue.record(); return }

        // While hovering opens the overlay and closes it again on leave.
        var g = Flow()
        g.set(g.button, [Interaction(trigger: .whileHovering, action: .openOverlay, target: g.menu)])
        let h = g.session()
        _ = h.hoverChanged(from: [], to: [g.home, g.button])
        #expect(h.overlays.count == 1)
        _ = h.hoverChanged(from: [g.home, g.button], to: [g.home])
        #expect(h.overlays.isEmpty)
        // While pressing, on the way down and up.
        g.set(g.button, [Interaction(trigger: .whilePressing, action: .openOverlay, target: g.menu)])
        let p = g.session()
        _ = p.pressChanged(chain: [g.home, g.button], down: true)
        #expect(p.overlays.count == 1)
        _ = p.pressChanged(chain: [g.home, g.button], down: false)
        #expect(p.overlays.isEmpty)
    }

    @Test func linkAndRestartAndStep() {
        var f = Flow()
        f.set(f.button, [Interaction(target: f.detail)])
        let s = f.session()
        var link = Interaction(action: .openLink)
        link.url = "example.com/x"
        guard case let .openURL(url) = s.perform(link, from: f.button).first else { Issue.record(); return }
        #expect(url.absoluteString == "https://example.com/x")
        link.url = ""
        #expect(s.perform(link, from: f.button).isEmpty)

        _ = s.fire(.onClick, chain: [f.home, f.button])
        #expect(s.current == f.detail)
        _ = s.restart()
        #expect(s.current == f.home && s.history.isEmpty && s.overlays.isEmpty)

        // Reading order: Home, Detail, Menu.
        #expect(s.frameOrder == [f.home, f.detail, f.menu])
        _ = s.step(forward: true)
        #expect(s.current == f.detail)
        _ = s.step(forward: false)
        _ = s.step(forward: false)
        #expect(s.current == f.menu, "wraps around")
    }

    @Test func startFramePrefersSelectionThenFlowThenFirst() {
        var f = Flow()
        #expect(Prototype.startFrame(in: f.doc, pageIndex: 0, selection: []) == f.home)
        f.doc.nodes[f.detail]?.flowStart = "Flow 1"
        #expect(Prototype.startFrame(in: f.doc, pageIndex: 0, selection: []) == f.detail)
        #expect(Prototype.startFrame(in: f.doc, pageIndex: 0, selection: [f.detailButton]) == f.detail)
        #expect(Prototype.startFrame(in: f.doc, pageIndex: 0, selection: [f.menu]) == f.menu)
    }

    // MARK: Hit testing

    @Test func hotspotsRespectClippingAndMasks() {
        var doc = DesignDocument()
        let frame = Self.add(&doc, .frame, "F", CGRect(x: 0, y: 0, width: 200, height: 200))
        // A clipped child: only the part inside the frame answers.
        let wide = Self.add(&doc, .rectangle, "Wide", CGRect(x: 100, y: 50, width: 300, height: 50), parent: frame)
        #expect(PrototypeHitTest.chain(at: CGPoint(x: 150, y: 70), frame: frame, in: doc) == [frame, wide])
        #expect(PrototypeHitTest.chain(at: CGPoint(x: 300, y: 70), frame: frame, in: doc).isEmpty, "outside the frame")

        // A mask cuts the layers above it.
        let mask = Self.add(&doc, .ellipse, "Mask", CGRect(x: 0, y: 120, width: 60, height: 60), parent: frame) { $0.isMask = true }
        let masked = Self.add(&doc, .rectangle, "Masked", CGRect(x: 0, y: 120, width: 200, height: 60), parent: frame)
        #expect(PrototypeHitTest.chain(at: CGPoint(x: 30, y: 150), frame: frame, in: doc) == [frame, masked])
        #expect(PrototypeHitTest.chain(at: CGPoint(x: 150, y: 150), frame: frame, in: doc) == [frame])
        _ = mask

        // Hidden layers are not hotspots; the topmost layer wins.
        doc.nodes[wide]?.isVisible = false
        #expect(PrototypeHitTest.chain(at: CGPoint(x: 150, y: 70), frame: frame, in: doc) == [frame])
        var topNode = Node(kind: .rectangle, name: "Top", rect: CGRect(x: 120, y: 40, width: 40, height: 40))
        topNode.id = UUID()
        doc.insert(topNode, parent: frame, pageIndex: 0, at: 0)  // below the mask, so unaffected by it
        let top = topNode.id
        #expect(PrototypeHitTest.chain(at: CGPoint(x: 130, y: 50), frame: frame, in: doc).last == top)
    }

    @Test func scrollShiftsContentButNotTheFrame() {
        var doc = DesignDocument()
        let frame = Self.add(&doc, .frame, "F", CGRect(x: 0, y: 0, width: 200, height: 200)) { $0.overflowScroll = .vertical }
        let far = Self.add(&doc, .rectangle, "Far", CGRect(x: 20, y: 300, width: 100, height: 40), parent: frame)
        #expect(PrototypeHitTest.chain(at: CGPoint(x: 50, y: 150), frame: frame, in: doc) == [frame])
        #expect(PrototypeHitTest.chain(at: CGPoint(x: 50, y: 150), frame: frame, scroll: CGPoint(x: 0, y: 160), in: doc) == [frame, far])
    }

    // MARK: Smart animate

    @Test func smartAnimateMatchesByIdentityPathAndUniqueName() {
        var a = DesignDocument()
        let fa = Self.add(&a, .frame, "A", CGRect(x: 0, y: 0, width: 100, height: 100))
        let cardA = Self.add(&a, .frame, "Card", CGRect(x: 0, y: 0, width: 50, height: 50), parent: fa)
        let titleA = Self.add(&a, .text, "Title", CGRect(x: 0, y: 0, width: 40, height: 10), parent: cardA)
        let dotA = Self.add(&a, .ellipse, "Dot", CGRect(x: 60, y: 0, width: 10, height: 10), parent: fa)
        let goneA = Self.add(&a, .rectangle, "Gone", CGRect(x: 0, y: 70, width: 10, height: 10), parent: fa)

        var b = DesignDocument()
        let fb = Self.add(&b, .frame, "B", CGRect(x: 500, y: 0, width: 100, height: 100))
        // Same names, different structure: Title moved out of Card (matched by unique name); Dot kept in place.
        let cardB = Self.add(&b, .frame, "Card", CGRect(x: 500, y: 40, width: 50, height: 50), parent: fb)
        let titleB = Self.add(&b, .text, "Title", CGRect(x: 520, y: 80, width: 40, height: 10), parent: fb)
        let dotB = Self.add(&b, .ellipse, "Dot", CGRect(x: 580, y: 50, width: 20, height: 20), parent: fb)
        let newB = Self.add(&b, .rectangle, "New", CGRect(x: 500, y: 0, width: 10, height: 10), parent: fb)

        let m = SmartAnimate.match(fromDoc: a, from: fa, toDoc: b, to: fb)
        let pairs = Dictionary(uniqueKeysWithValues: m.pairs.map { ($0.from, $0.to) })
        #expect(pairs[cardA] == cardB && pairs[dotA] == dotB && pairs[titleA] == titleB)
        #expect(m.removed == [goneA] && m.added == [newB])
        #expect(m.pairs.first?.from == cardA, "parents come before children")

        // Same kind only: a text layer never pairs with a rectangle of the same name.
        var c = b
        c.nodes[titleB]?.kind = .rectangle
        #expect(!SmartAnimate.match(fromDoc: a, from: fa, toDoc: c, to: fb).pairs.contains { $0.from == titleA })
    }

    @Test func smartAnimateMatchesRepeatedNamesByPathAndKeepsIdentity() {
        var a = DesignDocument()
        let fa = Self.add(&a, .frame, "A", CGRect(x: 0, y: 0, width: 100, height: 100))
        let row1 = Self.add(&a, .rectangle, "Row", CGRect(x: 0, y: 0, width: 100, height: 10), parent: fa)
        let row2 = Self.add(&a, .rectangle, "Row", CGRect(x: 0, y: 20, width: 100, height: 10), parent: fa)
        var b = DesignDocument()
        let fb = Self.add(&b, .frame, "B", CGRect(x: 300, y: 0, width: 100, height: 100))
        let r1 = Self.add(&b, .rectangle, "Row", CGRect(x: 300, y: 5, width: 100, height: 10), parent: fb)
        let r2 = Self.add(&b, .rectangle, "Row", CGRect(x: 300, y: 25, width: 100, height: 10), parent: fb)
        let m = SmartAnimate.match(fromDoc: a, from: fa, toDoc: b, to: fb)
        #expect(m.pairs == [.init(from: row1, to: r1), .init(from: row2, to: r2)], "the first Row pairs with the first Row")

        // Within one document (a variant change) the same layer is the same layer.
        let same = SmartAnimate.match(fromDoc: a, from: fa, toDoc: a, to: fa)
        #expect(same.pairs.count == 2 && same.pairs.allSatisfy { $0.from == $0.to })
    }

    @Test func smartAnimateInterpolatesStateTheShortWay() {
        var a = Node(kind: .rectangle, name: "R", rect: CGRect(x: 0, y: 0, width: 100, height: 50))
        a.rotation = 350; a.opacity = 0; a.cornerRadius = 0
        var b = Node(kind: .rectangle, name: "R", rect: CGRect(x: 100, y: 100, width: 200, height: 150))
        b.rotation = 10; b.opacity = 1; b.cornerRadius = 20
        let mid = SmartAnimate.State(a).lerp(to: SmartAnimate.State(b), 0.5)
        #expect(mid.center == CGPoint(x: 125, y: 100) && mid.size == CGSize(width: 150, height: 100))
        #expect(abs(mid.rotation - 360) < 0.001 || abs(mid.rotation) < 0.001, "350° → 10° passes through 0°, not 180°")
        #expect(mid.opacity == 0.5 && mid.cornerRadius == 10)
    }

    // MARK: Variants

    @Test func changeToResolvesWithinTheComponentSet() {
        let f = VariantTests.Fixture()
        let inst = f.instance(of: f.a)
        let layer = inst.layer(f.aBg)!
        let r = Prototype.resolveChangeTo(layer: layer, target: f.b, in: f.editor.document)
        #expect(r?.instance == inst.root && r?.from == f.a && r?.to == f.b)
        #expect(Prototype.resolveChangeTo(layer: layer, target: f.set, in: f.editor.document) == nil, "the set itself is not a variant")
        #expect(Prototype.resolveChangeTo(layer: f.aBg, target: f.b, in: f.editor.document) == nil, "needs an instance")
        #expect(Prototype.variantChoices(forLayer: layer, in: f.editor.document) == [f.a, f.b])
        #expect(Prototype.variantChoices(forLayer: f.aBg, in: f.editor.document) == [f.b], "inside a main, the other variants")
    }

    @Test func changeToSwapsTheInstanceAndRevertsOnLeave() {
        let f = VariantTests.Fixture()
        f.editor.selection = []  // otherwise the instance lands inside the selected component set
        let inst = f.instance(of: f.a)
        let bg = inst.layer(f.aBg)!
        // The interaction lives on the main component's layer and is inherited by instances.
        let hover = Interaction(trigger: .whileHovering, action: .changeTo, target: f.b)
        f.editor.perform("hover") { $0.nodes[f.aBg]?.interactions = [hover] }
        #expect(f.editor.document.nodes[bg]?.interactions == nil, "the instance keeps its own list empty")
        #expect(Prototype.effectiveInteractions(of: bg, in: f.editor.document).map(\.id) == [hover.id])

        let s = PrototypeSession(document: f.editor.document, pageIndex: 0, start: inst.root)!
        let before = s.doc.nodes[inst.root]!.componentID
        #expect(before == f.a)
        let effects = s.hoverChanged(from: [], to: [inst.root, bg])
        guard case let .variantChanged(frame, _, _) = effects.first else { Issue.record("expected a variant change"); return }
        #expect(frame == inst.root)
        #expect(s.doc.nodes[inst.root]?.componentID == f.b)
        #expect(s.revision(of: inst.root) == 1)
        // The real document is untouched.
        #expect(f.editor.document.nodes[inst.root]?.componentID == f.a)

        _ = s.hoverChanged(from: [inst.root, bg], to: [])
        #expect(s.doc.nodes[inst.root]?.componentID == f.a, "leaving puts the variant back")
        // Restart restores the original document.
        _ = s.hoverChanged(from: [], to: [inst.root, bg])
        _ = s.restart()
        #expect(s.doc.nodes[inst.root]?.componentID == f.a)
    }

    @Test func instanceInteractionsSurviveSyncs() {
        let f = VariantTests.Fixture()
        let inst = f.instance(of: f.a)
        let click = Interaction(trigger: .onClick, action: .navigate, target: f.b)
        f.editor.perform("own") { $0.nodes[inst.root]?.interactions = [click] }
        // Editing the main re-syncs every instance; the instance's own interactions stay.
        f.editor.perform("edit main") { $0.nodes[f.aBg]?.name = "Background" }
        #expect(f.editor.document.nodes[inst.root]?.interactions == [click])
        f.editor.perform("flow") { $0.nodes[inst.root]?.flowStart = "Mine" }
        f.editor.perform("edit main 2") { $0.nodes[f.aBg]?.cornerRadius = 4 }
        #expect(f.editor.document.nodes[inst.root]?.flowStart == "Mine")
    }

    // MARK: Overflow scrolling

    @Test func scrollBoundsFollowContentAndMode() {
        var doc = DesignDocument()
        let frame = Self.add(&doc, .frame, "F", CGRect(x: 100, y: 100, width: 200, height: 300)) { $0.overflowScroll = .vertical }
        Self.add(&doc, .rectangle, "Tall", CGRect(x: 120, y: 150, width: 100, height: 900), parent: frame)  // bottom at 1050
        Self.add(&doc, .rectangle, "Wide", CGRect(x: 150, y: 200, width: 500, height: 20), parent: frame)   // right at 650

        var b = ScrollBounds.of(frame, in: doc)
        #expect(b.min == .zero && b.max == CGPoint(x: 0, y: 650), "vertical only: 1050 - 400")
        #expect(b.isScrollable)
        #expect(b.clamp(CGPoint(x: 40, y: 900)) == CGPoint(x: 0, y: 650))
        #expect(b.clamp(CGPoint(x: 0, y: -20)) == .zero)

        doc.nodes[frame]?.overflowScroll = .horizontal
        b = ScrollBounds.of(frame, in: doc)
        #expect(b.max == CGPoint(x: 350, y: 0), "650 - 300")
        doc.nodes[frame]?.overflowScroll = .both
        #expect(ScrollBounds.of(frame, in: doc).max == CGPoint(x: 350, y: 650))
        doc.nodes[frame]?.overflowScroll = nil
        #expect(ScrollBounds.of(frame, in: doc) == .none)
        doc.nodes[frame]?.overflowScroll = .both
        doc.nodes[frame]?.clipsContent = false
        #expect(ScrollBounds.of(frame, in: doc) == .none, "a frame that doesn't clip never scrolls")
    }

    @Test func scrollBoundsAllowContentBeforeTheFrameAndIgnoreFittingContent() {
        var doc = DesignDocument()
        let frame = Self.add(&doc, .frame, "F", CGRect(x: 0, y: 0, width: 200, height: 200)) { $0.overflowScroll = .both }
        Self.add(&doc, .rectangle, "Fits", CGRect(x: 10, y: 10, width: 50, height: 50), parent: frame)
        #expect(!ScrollBounds.of(frame, in: doc).isScrollable)
        let left = Self.add(&doc, .rectangle, "Left", CGRect(x: -80, y: 10, width: 50, height: 50), parent: frame)
        #expect(ScrollBounds.of(frame, in: doc).min == CGPoint(x: -80, y: 0))
        doc.nodes[left]?.isVisible = false
        #expect(!ScrollBounds.of(frame, in: doc).isScrollable, "hidden layers don't count")
    }

    @Test func sessionScrollsWithinBoundsAndScrollToClamps() {
        var f = Flow()
        f.doc.nodes[f.home]?.overflowScroll = .vertical
        let far = Self.add(&f.doc, .rectangle, "Footer", CGRect(x: 0, y: 1000, width: 400, height: 100), parent: f.home)
        f.set(f.button, [Interaction(action: .scrollTo, target: far)])
        let s = f.session()
        #expect(s.scrollBounds(of: f.home).max.y == 300)
        #expect(s.scrollBy(CGPoint(x: 50, y: 120), frame: f.home) == CGPoint(x: 0, y: 120))
        #expect(s.scrollBy(CGPoint(x: 0, y: 500), frame: f.home) == CGPoint(x: 0, y: 300))
        #expect(s.scrollBy(CGPoint(x: 0, y: -1000), frame: f.home) == .zero)

        guard case let .scroll(frame, offset, _) = s.fire(.onClick, chain: [f.home, f.button]).first else { Issue.record(); return }
        #expect(frame == f.home && offset == CGPoint(x: 0, y: 300), "the footer's top (1000) is beyond the end, so it clamps")
        #expect(s.offset(of: f.home) == offset)
        // Navigating away resets the scroll position.
        _ = s.perform(Interaction(target: f.detail), from: f.button)
        _ = s.perform(Interaction(target: f.home), from: f.detailButton)
        #expect(s.offset(of: f.home) == .zero)
    }

    // MARK: Rendering

    @Test func presentRendererPaintsFramesAndStrippedLayers() throws {
        var doc = DesignDocument()
        let frame = Self.add(&doc, .frame, "F", CGRect(x: 10, y: 10, width: 40, height: 20)) { $0.fills = [Paint(.white)] }
        let red = Self.add(&doc, .rectangle, "Red", CGRect(x: 10, y: 10, width: 20, height: 20), parent: frame) { $0.fills = [Paint(RGBA(hex: "FF0000")!)] }
        func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int) {
            let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            let p = ctx.data!.assumingMemoryBound(to: UInt8.self)
            // The bitmap's row 0 is the top.
            let i = y * ctx.bytesPerRow + x * 4
            return (Int(p[i]), Int(p[i + 1]), Int(p[i + 2]))
        }
        let full = try #require(PresentRenderer.frameImage(doc, frame: frame, scale: 2))
        #expect(full.width == 80 && full.height == 40)
        #expect(pixel(full, 10, 20).r > 240 && pixel(full, 10, 20).g < 20)
        #expect(pixel(full, 70, 20).g > 240, "outside the red layer is the white frame")

        // Hiding a layer leaves the frame's own paint.
        let without = try #require(PresentRenderer.frameImage(doc, frame: frame, scale: 2, hiding: [red]))
        #expect(pixel(without, 10, 20).g > 240)
        // Hiding the frame keeps its children but not its fill.
        let onlyRed = try #require(PresentRenderer.frameImage(doc, frame: frame, scale: 2, hiding: [frame]))
        #expect(pixel(onlyRed, 10, 20).r > 240 && pixel(onlyRed, 70, 20).g == 0, "transparent where the frame was")

        let node = try #require(PresentRenderer.nodeImage(doc, node: red, scale: 1))
        #expect(node.image.width == Int(20 + node.margin * 2))
    }
}
