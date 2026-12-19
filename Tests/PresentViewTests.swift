import AppKit
import Foundation
import QuartzCore
import Testing
@testable import DesignerRendering

/// The Present view without a window: layers, hit mapping, transitions and timers.
@MainActor
struct PresentViewTests {
    private struct Fixture {
        var doc = DesignDocument()
        var home = UUID(), detail = UUID(), menu = UUID(), button = UUID(), top = UUID()

        init(configure: (inout Fixture) -> Void = { _ in }) {
            func add(_ kind: NodeKind, _ name: String, _ rect: CGRect, parent: UUID? = nil, fill: String? = nil, doc: inout DesignDocument) -> UUID {
                var n = Node(kind: kind, name: name, rect: rect)
                if let fill { n.fills = [Paint(RGBA(hex: fill)!)] }
                doc.insert(n, parent: parent, pageIndex: 0)
                return n.id
            }
            home = add(.frame, "Home", CGRect(x: 0, y: 0, width: 400, height: 800), fill: "FFFFFF", doc: &doc)
            detail = add(.frame, "Detail", CGRect(x: 600, y: 0, width: 400, height: 800), fill: "00FF00", doc: &doc)
            menu = add(.frame, "Menu", CGRect(x: 1200, y: 0, width: 200, height: 300), fill: "0000FF", doc: &doc)
            // A red band across the top of Home.
            top = add(.rectangle, "Top", CGRect(x: 0, y: 0, width: 400, height: 100), parent: home, fill: "FF0000", doc: &doc)
            button = add(.rectangle, "Button", CGRect(x: 100, y: 300, width: 200, height: 80), parent: home, fill: "000000", doc: &doc)
            configure(&self)
        }

        func view(size: CGSize = CGSize(width: 800, height: 600)) -> (PresentView, PrototypeSession) {
            let s = PrototypeSession(document: doc, pageIndex: 0, start: home)!
            let v = PresentView(session: s, background: RGBA(0.1, 0.1, 0.1))
            v.frame = NSRect(origin: .zero, size: size)
            v.layoutSubtreeIfNeeded()
            v.rebuild()
            return (v, s)
        }
    }

    private func pixel(of layer: CALayer, size: CGSize, x: Int, y: Int) -> (r: Int, g: Int, b: Int) {
        let w = Int(size.width), h = Int(size.height)
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        layer.render(in: ctx)
        let p = ctx.data!.assumingMemoryBound(to: UInt8.self)
        let i = y * ctx.bytesPerRow + x * 4  // row 0 is the top of the picture
        return (Int(p[i]), Int(p[i + 1]), Int(p[i + 2]))
    }

    @Test func layersAreUprightAndFitTheStage() {
        let f = Fixture()
        let (v, _) = f.view()
        #expect(v.stageSize == CGSize(width: 400, height: 800))
        #expect(abs(v.fit - 0.75) < 0.0001, "fits 400×800 into 800×600")
        #expect(v.stage.sublayers?.count == 1)
        let screen = v.currentScreen!
        #expect(screen.size == CGSize(width: 400, height: 800))
        // The red band was designed at the top, so it must be at the top of the rendered layer.
        let top = pixel(of: screen.root, size: screen.size, x: 200, y: 20)
        let middle = pixel(of: screen.root, size: screen.size, x: 200, y: 700)
        #expect(top.r > 240 && top.g < 20, "red at the top")
        #expect(middle.r > 240 && middle.g > 240, "white at the bottom")
    }

    @Test func viewPointsMapToDesignPoints() {
        let f = Fixture()
        let (v, _) = f.view()
        // The stage is centred: the view's centre is the frame's centre.
        let c = v.designPoint(CGPoint(x: 400, y: 300))!
        #expect(abs(c.x - 200) < 0.001 && abs(c.y - 400) < 0.001)
        // The view's y runs up; the design's runs down.
        let nearTop = v.designPoint(CGPoint(x: 400, y: 300 + 0.75 * 300))!
        #expect(abs(nearTop.y - 100) < 0.001)
        #expect(v.designPoint(CGPoint(x: 10, y: 300)) == nil, "outside the stage")
    }

    @Test func clickingAHotspotNavigatesThroughTheView() {
        var f = Fixture()
        f.doc.nodes[f.button]?.interactions = [Interaction(target: f.detail, animation: TransitionAnimation(kind: .dissolve, duration: 200))]
        let (v, s) = f.view()
        let design = CGPoint(x: 200, y: 340)
        let hit = v.hit(at: design)
        #expect(hit.chain == [f.home, f.button] && s.hasHotspot(chain: hit.chain))
        #expect(v.hit(at: CGPoint(x: 10, y: 700)).chain == [f.home])

        v.apply(s.fire(.onClick, chain: hit.chain))
        #expect(s.current == f.detail)
        #expect(v.stage.sublayers?.count == 2, "both frames are layers while the dissolve runs")
        v.finishAnimation()
        #expect(v.stage.sublayers?.count == 1 && v.currentScreen?.frame == f.detail)
    }

    @Test func everyTransitionKindEndsWithOneScreen() {
        for kind in TransitionKind.allCases {
            var f = Fixture()
            f.doc.nodes[f.button]?.interactions = [Interaction(target: f.detail, animation: TransitionAnimation(kind: kind, direction: .right, easing: .spring, duration: 250))]
            let (v, s) = f.view()
            v.apply(s.fire(.onClick, chain: [f.home, f.button]))
            v.finishAnimation()
            #expect(v.stage.sublayers?.count == 1, "\(kind)")
            #expect(v.currentScreen?.frame == f.detail, "\(kind)")
            // And back again.
            v.apply(s.perform(Interaction(action: .back), from: f.button))
            v.finishAnimation()
            #expect(v.currentScreen?.frame == f.home && v.stage.sublayers?.count == 1, "\(kind) back")
        }
    }

    @Test func overlaysStackOnTheStageAndClose() {
        var f = Fixture()
        var open = Interaction(action: .openOverlay, target: f.menu, animation: TransitionAnimation(kind: .moveIn, direction: .down, duration: 200))
        open.overlay = OverlaySettings(position: .bottom, closeOnOutsideClick: true, backgroundDim: 0.4)
        f.doc.nodes[f.button]?.interactions = [open]
        let (v, s) = f.view()
        v.apply(s.fire(.onClick, chain: [f.home, f.button]))
        v.finishAnimation()
        #expect(v.overlays.count == 1)
        let overlay = v.overlays[0]
        #expect(overlay.rect == CGRect(x: 100, y: 500, width: 200, height: 300))
        #expect(overlay.dim.opacity == 0.4)
        // The pointer over the overlay shields the frame below; outside it counts as outside.
        #expect(v.hit(at: CGPoint(x: 200, y: 600)).overlay === overlay)
        #expect(v.hit(at: CGPoint(x: 20, y: 600)).outsideOverlay)
        v.apply(s.clickOutsideOverlay())
        v.finishAnimation()
        #expect(v.overlays.isEmpty && v.stage.sublayers?.count == 1)
    }

    @Test func scrollingMovesTheContentLayerInsideItsClip() {
        var f = Fixture()
        f.doc.nodes[f.home]?.overflowScroll = .vertical
        _ = { var n = Node(kind: .rectangle, name: "Tall", rect: CGRect(x: 0, y: 700, width: 400, height: 500)); n.fills = [Paint(RGBA(hex: "FF00FF")!)]; f.doc.insert(n, parent: f.home, pageIndex: 0) }()
        let (v, s) = f.view()
        let screen = v.currentScreen!
        let content = try! #require(screen.content)
        let before = content.position
        let offset = s.scrollBy(CGPoint(x: 0, y: 200), frame: f.home)
        screen.place(offset: offset)
        #expect(content.position.y == before.y + 200, "scrolling down moves content up, which is +y in layer space")
        #expect(offset.y == 200 && s.scrollBounds(of: f.home).max.y == 400)
    }

    @Test func afterDelayTimersFire() {
        var f = Fixture()
        var timed = Interaction(trigger: .afterDelay, action: .navigate, target: f.detail)
        timed.delay = 30
        f.doc.nodes[f.button]?.interactions = [timed]
        let (v, s) = f.view()
        v.scheduleTimers(for: f.home)
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        #expect(s.current == f.detail)
        v.finishAnimation()
        v.cancelAllTimers()
    }

    @Test func smartAnimateBuildsAndFinishes() {
        var f = Fixture()
        // Detail has a "Button" that sits elsewhere and is bigger: it should animate, not dissolve.
        var b = Node(kind: .rectangle, name: "Button", rect: CGRect(x: 650, y: 500, width: 300, height: 120))
        b.fills = [Paint(RGBA(hex: "000000")!)]
        f.doc.insert(b, parent: f.detail, pageIndex: 0)
        f.doc.nodes[f.button]?.interactions = [Interaction(target: f.detail, animation: TransitionAnimation(kind: .smartAnimate, easing: .easeInOut, duration: 300))]
        let (v, s) = f.view()
        v.apply(s.fire(.onClick, chain: [f.home, f.button]))
        let container = v.stage.sublayers?.last
        #expect(container?.sublayers?.count ?? 0 >= 3, "base images plus the moving button")
        #expect(v.stage.sublayers?.count == 3, "old screen, new screen and the animation layers")
        v.finishAnimation()
        #expect(v.stage.sublayers?.count == 1 && v.currentScreen?.frame == f.detail)
        #expect(v.currentScreen?.root.isHidden == false)
    }

    @Test func variantChangeAnimatesInPlace() {
        let vf = VariantTests.Fixture()
        vf.editor.selection = []
        let inst = vf.instance(of: vf.a)
        let bg = inst.layer(vf.aBg)!
        vf.editor.perform("hover") { $0.nodes[vf.aBg]?.interactions = [Interaction(trigger: .whileHovering, action: .changeTo, target: vf.b, animation: TransitionAnimation(kind: .smartAnimate, duration: 200))] }
        let s = PrototypeSession(document: vf.editor.document, pageIndex: 0, start: inst.root)!
        let v = PresentView(session: s, background: RGBA(0, 0, 0))
        v.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        v.layoutSubtreeIfNeeded()
        v.rebuild()
        v.apply(s.hoverChanged(from: [], to: [inst.root, bg]))
        v.finishAnimation()
        #expect(v.stage.sublayers?.count == 1)
        #expect(s.doc.nodes[inst.root]?.componentID == vf.b)
        v.apply(s.hoverChanged(from: [inst.root, bg], to: []))
        v.finishAnimation()
        #expect(s.doc.nodes[inst.root]?.componentID == vf.a && v.stage.sublayers?.count == 1)
    }
}
