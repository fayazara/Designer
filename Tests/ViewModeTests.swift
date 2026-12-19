import AppKit
import Testing
@testable import DesignerRendering

@Suite(.serialized)
struct ViewModeTests {
    // MARK: Helpers

    private static func add(_ doc: inout DesignDocument, _ kind: NodeKind, _ rect: CGRect, parent: UUID? = nil,
                            configure: (inout Node) -> Void = { _ in }) -> UUID {
        var n = Node(kind: kind, name: kind.displayName, rect: rect)
        configure(&n)
        doc.insert(n, parent: parent, pageIndex: 0)
        return n.id
    }

    private static func context(_ w: Int, _ h: Int) -> CGContext {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        // y-down like the canvas.
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        return ctx
    }

    /// Luminance 0…255 of the pixel at (x, y) counted from the top left.
    private static func luma(_ ctx: CGContext, _ x: Int, _ y: Int) -> Int {
        let p = ctx.data!.assumingMemoryBound(to: UInt8.self)
        let i = y * ctx.bytesPerRow + x * 4
        return (Int(p[i]) + Int(p[i + 1]) + Int(p[i + 2])) / 3
    }

    // MARK: Outline geometry

    @Test func outlineGeometryPerKind() throws {
        var doc = DesignDocument()
        let rect = CGRect(x: 10, y: 20, width: 80, height: 40)
        let ids = NodeKind.allCases.map { kind in
            Self.add(&doc, kind, rect) { n in
                if kind.isPathBased {
                    n.path = VectorPath(points: [PathPoint(CGPoint(x: 0, y: 0)), PathPoint(CGPoint(x: 80, y: 40))])
                }
            }
        }
        for (kind, id) in zip(NodeKind.allCases, ids) {
            let n = try #require(doc.nodes[id])
            let path = OutlineRenderer.localPath(n, in: doc)
            switch kind {
            case .group:
                #expect(path == nil)
            case .rectangle, .frame, .text:
                // Frames are outlines; text is its layout box.
                let box = try #require(path).boundingBoxOfPath
                #expect(box == CGRect(x: 0, y: 0, width: 80, height: 40))
                #expect(try #require(path).contains(CGPoint(x: 2, y: 2)))
            case .ellipse:
                let p = try #require(path)
                #expect(p.contains(CGPoint(x: 40, y: 20)))
                #expect(!p.contains(CGPoint(x: 1, y: 1)))
            case .polygon, .star, .path, .line, .arrow:
                let p = try #require(path)
                #expect(!p.isEmpty)
            case .image:
                let p = try #require(path)
                #expect(p.boundingBoxOfPath == CGRect(x: 0, y: 0, width: 80, height: 40))
            }
        }
    }

    @Test func imagesAreBoxesWithACross() throws {
        let doc = DesignDocument()
        let plain = Node(kind: .rectangle, name: "Plain", rect: CGRect(x: 0, y: 0, width: 80, height: 40))
        var image = Node(kind: .image, name: "Image", rect: CGRect(x: 0, y: 0, width: 80, height: 40))
        var filled = Node(kind: .rectangle, name: "Photo", rect: CGRect(x: 0, y: 0, width: 80, height: 40))
        var picture = Paint(RGBA(white: 0))
        picture.kind = .image
        filled.fills = [picture]
        image.fills = []

        func segments(_ path: CGPath) -> Int {
            var lines = 0
            path.applyWithBlock { e in if e.pointee.type == .addLineToPoint { lines += 1 } }
            return lines
        }
        let box = segments(try #require(OutlineRenderer.localPath(plain, in: doc)))
        // The cross adds two lines to the rectangle's four edges.
        #expect(segments(try #require(OutlineRenderer.localPath(image, in: doc))) == box + 2)
        #expect(segments(try #require(OutlineRenderer.localPath(filled, in: doc))) == box + 2)
        #expect(OutlineRenderer.hasPicture(image) && OutlineRenderer.hasPicture(filled) && !OutlineRenderer.hasPicture(plain))
    }

    @Test func outlineIgnoresFillsAndEffects() throws {
        var doc = DesignDocument()
        let id = Self.add(&doc, .rectangle, CGRect(x: 20, y: 20, width: 60, height: 60)) { n in
            n.fills = [Paint(RGBA(1, 0, 0))]
            n.shadows = [Shadow()]
        }
        let ctx = Self.context(100, 100)
        var outline = OutlineRenderer(doc: doc)
        outline.zoom = 1
        outline.draw(page: 0, color: CGColor(gray: 0, alpha: 1), lineWidth: 1, in: ctx)
        _ = id
        // Interior stays the page background; the edge is dark.
        #expect(Self.luma(ctx, 50, 50) == 255)
        #expect(Self.luma(ctx, 20, 50) < 200 || Self.luma(ctx, 19, 50) < 200)
        // Nothing painted far outside, so no shadow either.
        #expect(Self.luma(ctx, 90, 90) == 255)
    }

    @Test func hiddenLayersAndTheirChildrenAreExcluded() throws {
        var doc = DesignDocument()
        let frame = Self.add(&doc, .frame, CGRect(x: 0, y: 0, width: 200, height: 200))
        _ = Self.add(&doc, .rectangle, CGRect(x: 10, y: 10, width: 20, height: 20), parent: frame)
        let hiddenGroup = Self.add(&doc, .group, CGRect(x: 50, y: 50, width: 40, height: 40), parent: frame) { $0.isVisible = false }
        _ = Self.add(&doc, .rectangle, CGRect(x: 50, y: 50, width: 20, height: 20), parent: hiddenGroup)
        _ = Self.add(&doc, .rectangle, CGRect(x: 100, y: 100, width: 20, height: 20), parent: frame) { $0.isVisible = false }
        let outline = OutlineRenderer(doc: doc)
        // Frame + the one visible rectangle; the group itself draws nothing.
        #expect(outline.drawnCount(page: 0) == 2)
    }

    @Test func booleansOutlineAsOneShape() throws {
        var doc = DesignDocument()
        let group = Self.add(&doc, .group, CGRect(x: 0, y: 0, width: 100, height: 100)) { $0.booleanOp = .union }
        _ = Self.add(&doc, .rectangle, CGRect(x: 0, y: 0, width: 60, height: 60), parent: group)
        _ = Self.add(&doc, .rectangle, CGRect(x: 40, y: 40, width: 60, height: 60), parent: group)
        let n = try #require(doc.nodes[group])
        #expect(OutlineRenderer.localPath(n, in: doc) != nil)
        #expect(OutlineRenderer(doc: doc).drawnCount(page: 0) == 1)
    }

    @Test func cullsThroughTheSceneIndex() throws {
        var doc = DesignDocument()
        for i in 0..<10_000 {
            _ = Self.add(&doc, .rectangle, CGRect(x: (i % 100) * 50, y: (i / 100) * 50, width: 30, height: 30))
        }
        var outline = OutlineRenderer(doc: doc)
        outline.index = SceneIndex(doc, page: 0)
        outline.paths = PreviewPaths()
        outline.cull = CGRect(x: 0, y: 0, width: 200, height: 200)
        let visible = outline.drawnCount(page: 0)
        #expect(visible > 0 && visible < 100)
        outline.cull = nil
        #expect(outline.drawnCount(page: 0) == 10_000)
        // Tiny layers at a far-out zoom are skipped.
        outline.zoom = 0.001
        #expect(outline.drawnCount(page: 0) == 0)
    }

    @Test func outlineStaysFastOnTenThousandLayers() throws {
        var doc = DesignDocument()
        for i in 0..<10_000 {
            _ = Self.add(&doc, .rectangle, CGRect(x: (i % 100) * 50, y: (i / 100) * 50, width: 30, height: 30))
        }
        var outline = OutlineRenderer(doc: doc)
        outline.index = SceneIndex(doc, page: 0)
        outline.paths = PreviewPaths()
        outline.cull = CGRect(x: 0, y: 0, width: 5000, height: 5000)
        outline.zoom = 0.3
        let ctx = Self.context(1500, 1500)
        let clock = ContinuousClock()
        let warm = clock.measure { outline.draw(page: 0, color: CGColor(gray: 0, alpha: 1), lineWidth: 1, in: ctx) }
        let again = clock.measure { outline.draw(page: 0, color: CGColor(gray: 0, alpha: 1), lineWidth: 1, in: ctx) }
        #expect(again < .seconds(2), "second pass \(again), first \(warm)")
    }

    // MARK: Pixel preview maths

    @Test func planCoversVisibleAndSnapsToPixels() throws {
        let visible = CGRect(x: 10.3, y: 20.6, width: 100, height: 50)
        for scale in [CGFloat(1), 2] {
            let plan = try #require(PixelPreviewPlan.make(visible: visible, scale: scale))
            #expect(plan.scale == scale)
            #expect(plan.covers(visible))
            // Edges are whole bitmap pixels.
            #expect((plan.region.minX * scale).rounded() == plan.region.minX * scale)
            #expect((plan.region.minY * scale).rounded() == plan.region.minY * scale)
            #expect(CGFloat(plan.width) == plan.region.width * scale)
            #expect(CGFloat(plan.height) == plan.region.height * scale)
        }
        let one = try #require(PixelPreviewPlan.make(visible: visible, scale: 1, margin: 0))
        let two = try #require(PixelPreviewPlan.make(visible: visible, scale: 2, margin: 0))
        #expect(two.width >= one.width * 2 - 2 && two.width <= one.width * 2 + 2)
        // Margin: a small pan stays inside.
        let margin = try #require(PixelPreviewPlan.make(visible: visible, scale: 2))
        #expect(margin.covers(visible.offsetBy(dx: 20, dy: -10)))
        #expect(!margin.covers(visible.offsetBy(dx: 100, dy: 0)))
    }

    @Test func planDegradesForHugeRegions() throws {
        let huge = CGRect(x: 0, y: 0, width: 40_000, height: 30_000)
        let plan = try #require(PixelPreviewPlan.make(visible: huge, scale: 2))
        #expect(plan.width * plan.height <= PixelPreviewPlan.maxPixels)
        #expect(plan.scale < 2)
        #expect(plan.covers(huge))
        #expect(PixelPreviewPlan.make(visible: .zero, scale: 1) == nil)
        #expect(PixelPreviewPlan.make(visible: .null, scale: 1) == nil)
    }

    @Test func magnificationAndActivation() {
        let plan = PixelPreviewPlan(region: CGRect(x: 0, y: 0, width: 10, height: 10), scale: 2, width: 20, height: 20)
        #expect(plan.isMagnified(zoom: 4, backing: 1))
        #expect(!plan.isMagnified(zoom: 1, backing: 2))
        #expect(!plan.isMagnified(zoom: 1, backing: 1))

        var mode = ViewModeState()
        #expect(!mode.bypassesMetal(zoom: 8, backing: 2))
        mode.pixelPreview = .x1
        // 1x on a 2x display is magnified at 100% (each pixel is 2 screen pixels).
        #expect(mode.pixelPreviewActive(zoom: 1, backing: 2))
        #expect(!mode.pixelPreviewActive(zoom: 0.5, backing: 2))
        #expect(!mode.bypassesMetal(zoom: 0.25, backing: 2))
        mode.pixelPreview = .x2
        #expect(!mode.pixelPreviewActive(zoom: 1, backing: 2))
        #expect(mode.pixelPreviewActive(zoom: 2, backing: 2))
        mode.outline = true
        #expect(mode.bypassesMetal(zoom: 0.1, backing: 2))
        #expect(PixelPreview.allCases.map(\.scale) == [nil, 1, 2])
    }

    // MARK: Pixel preview bitmap

    private func render(_ cache: PixelPreviewCache, _ doc: DesignDocument, camera: Camera, size: Int, version: Int = 0,
                        scale: CGFloat = 1, in ctx: CGContext? = nil) -> CGContext {
        let ctx = ctx ?? Self.context(size, size)
        let key = PixelPreviewCache.Key(contentVersion: version, page: doc.pages[0].id, background: .white, scale: scale, hidden: nil)
        cache.draw(document: doc, page: 0, camera: camera, viewport: CGSize(width: size, height: size), backing: 1,
                   key: key, background: .white, scale: scale, hidden: [], index: SceneIndex(doc, page: 0),
                   paths: PreviewPaths(), in: ctx)
        return ctx
    }

    @Test func zoomedInPixelsAreHardBlocks() throws {
        var doc = DesignDocument()
        // One page pixel at (2, 2), black.
        _ = Self.add(&doc, .rectangle, CGRect(x: 2, y: 2, width: 1, height: 1)) { $0.fills = [Paint(RGBA(0, 0, 0))] }
        let cache = PixelPreviewCache()
        // 8x zoom, 1x preview: the pixel is an 8x8 block at screen (16, 16) with no blur.
        let ctx = render(cache, doc, camera: Camera(origin: .zero, zoom: 8), size: 64)
        #expect(Self.luma(ctx, 19, 19) < 8)
        #expect(Self.luma(ctx, 16, 16) < 8 && Self.luma(ctx, 23, 23) < 8)
        #expect(Self.luma(ctx, 15, 19) == 255 && Self.luma(ctx, 24, 19) == 255)
        #expect(Self.luma(ctx, 19, 15) == 255 && Self.luma(ctx, 19, 24) == 255)
    }

    @Test func fractionalGeometryRasterisesAtTargetScale() throws {
        var doc = DesignDocument()
        // A half-pixel wide bar: at 1x it's antialiased into one grey pixel column that stays
        // a single hard-edged block when magnified, unlike a vector render.
        _ = Self.add(&doc, .rectangle, CGRect(x: 4, y: 0, width: 0.5, height: 8)) { $0.fills = [Paint(RGBA(0, 0, 0))] }
        let cache = PixelPreviewCache()
        let ctx = render(cache, doc, camera: Camera(origin: .zero, zoom: 8), size: 64)
        let inside = Self.luma(ctx, 36, 20), edgeLeft = Self.luma(ctx, 33, 20), edgeRight = Self.luma(ctx, 39, 20)
        #expect(inside > 100 && inside < 160)
        #expect(edgeLeft == inside && edgeRight == inside, "one flat block, not a gradient")
        #expect(Self.luma(ctx, 31, 20) == 255 && Self.luma(ctx, 40, 20) == 255)
    }

    @Test func cacheInvalidation() throws {
        var doc = DesignDocument()
        _ = Self.add(&doc, .rectangle, CGRect(x: 0, y: 0, width: 10, height: 10))
        let cache = PixelPreviewCache()
        let camera = Camera(origin: .zero, zoom: 4)
        _ = render(cache, doc, camera: camera, size: 80)
        #expect(cache.renders == 1)
        // Same inputs, and a pan inside the margin: reused.
        _ = render(cache, doc, camera: camera, size: 80)
        _ = render(cache, doc, camera: Camera(origin: CGPoint(x: 3, y: 3), zoom: 4), size: 80)
        #expect(cache.renders == 1)
        // Zooming in further without leaving the region is also a hit (bitmap scale is zoom independent).
        _ = render(cache, doc, camera: Camera(origin: CGPoint(x: 2, y: 2), zoom: 6), size: 80)
        #expect(cache.renders == 1)
        // Content change, scale change, panning away: re-render.
        _ = render(cache, doc, camera: camera, size: 80, version: 1)
        #expect(cache.renders == 2)
        _ = render(cache, doc, camera: camera, size: 80, version: 1, scale: 2)
        #expect(cache.renders == 3)
        _ = render(cache, doc, camera: Camera(origin: CGPoint(x: 500, y: 0), zoom: 4), size: 80, version: 1, scale: 2)
        #expect(cache.renders == 4)
        cache.invalidate()
        _ = render(cache, doc, camera: Camera(origin: CGPoint(x: 500, y: 0), zoom: 4), size: 80, version: 1, scale: 2)
        #expect(cache.renders == 5)
    }

    // MARK: Frame order

    @Test func frameReadingOrder() {
        let a = UUID(), b = UUID(), c = UUID(), d = UUID()
        // Row 1: a (x 0), b (x 300, slightly lower); row 2: c (x 0), d (x 400)
        let order = FrameOrder.readingOrder([
            (d, CGRect(x: 400, y: 600, width: 100, height: 100)),
            (b, CGRect(x: 300, y: 20, width: 100, height: 100)),
            (c, CGRect(x: 0, y: 600, width: 100, height: 100)),
            (a, CGRect(x: 0, y: 0, width: 100, height: 100)),
        ])
        #expect(order == [a, b, c, d])
        #expect(FrameOrder.step(order, from: a, forward: true) == b)
        #expect(FrameOrder.step(order, from: d, forward: true) == a)
        #expect(FrameOrder.step(order, from: a, forward: false) == d)
        #expect(FrameOrder.step(order, from: nil, forward: true) == a)
        #expect(FrameOrder.step(order, from: nil, forward: false) == d)
        #expect(FrameOrder.step([], from: nil, forward: true) == nil)
        #expect(FrameOrder.step(order, from: UUID(), forward: true) == a)
    }

    @Test func editorStepsThroughTopLevelFrames() throws {
        var doc = DesignDocument()
        let right = Self.add(&doc, .frame, CGRect(x: 600, y: 0, width: 400, height: 300))
        let left = Self.add(&doc, .frame, CGRect(x: 0, y: 0, width: 400, height: 300))
        let inner = Self.add(&doc, .frame, CGRect(x: 10, y: 10, width: 50, height: 50), parent: left)
        let shape = Self.add(&doc, .rectangle, CGRect(x: 0, y: 700, width: 20, height: 20))
        _ = Self.add(&doc, .frame, CGRect(x: 1200, y: 0, width: 100, height: 100)) { $0.isVisible = false }
        let editor = Editor(document: doc)
        editor.viewportSize = CGSize(width: 800, height: 600)
        #expect(editor.frameStepOrder == [left, right])
        editor.stepFrame(forward: true)
        #expect(editor.selection == [left])
        editor.stepFrame(forward: true)
        #expect(editor.selection == [right])
        editor.stepFrame(forward: true)
        #expect(editor.selection == [left])
        editor.stepFrame(forward: false)
        #expect(editor.selection == [right])
        // From a nested layer, stepping starts at its top-level frame.
        editor.selection = [inner]
        editor.stepFrame(forward: true)
        #expect(editor.selection == [right])
        // A selection that isn't in a frame starts the cycle.
        editor.selection = [shape]
        editor.stepFrame(forward: true)
        #expect(editor.selection == [left])
    }

    // MARK: Hide UI

    @Test func hideUITogglesAndRestores() {
        var chrome = ChromeState()
        #expect(chrome.showsLayers && chrome.showsInspector && chrome.showsToolbar)
        chrome.setInspector(false)
        chrome.toggleUI()
        #expect(!chrome.showsLayers && !chrome.showsInspector && !chrome.showsToolbar && chrome.isUIHidden)
        // The sidebar's own collapse notification while hidden must not forget the user's layout.
        chrome.sidebarReported(false)
        chrome.toggleUI()
        // Back to what the user had: layers on, inspector off.
        #expect(chrome.showsLayers && !chrome.showsInspector && chrome.showsToolbar)
        chrome.sidebarReported(false)
        #expect(!chrome.showsLayers)
        // Showing a panel while the UI is hidden brings the UI back.
        chrome.toggleUI()
        chrome.setInspector(true)
        #expect(!chrome.isUIHidden && chrome.showsInspector)
        chrome.toggleUI()
        chrome.setLayers(true)
        #expect(!chrome.isUIHidden && chrome.showsLayers)
    }

    @Test func editorViewStateIsPerSessionNotDocument() throws {
        let doc = DesignDocument()
        let editor = Editor(document: doc)
        var invalidations = 0
        editor.onInvalidate = { invalidations += 1 }
        editor.toggleOutlineMode()
        editor.setPixelPreview(.x2)
        #expect(editor.viewMode.outline && editor.viewMode.pixelPreview == .x2)
        #expect(invalidations == 2)
        editor.setPixelPreview(.x2)
        #expect(invalidations == 2)
        editor.toggleHideUI()
        #expect(editor.chrome.isUIHidden && !editor.isInspectorPresented)
        editor.toggleHideUI()
        #expect(editor.isInspectorPresented)
        editor.isInspectorPresented = false
        editor.toggleLayersPanel()
        #expect(!editor.chrome.showsLayers && !editor.isInspectorPresented)
        // The document is untouched by view modes.
        #expect(editor.document.nodes.isEmpty)
        #expect(editor.contentVersion == 0)
        // Another window's editor starts with defaults.
        #expect(Editor(document: DesignDocument()).viewMode == ViewModeState())
    }
}
