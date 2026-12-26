import Accelerate
import AppKit
import Metal
import Testing
@testable import DesignerRendering

/// Dragging layers as pictures stacked by the GPU has to look like drawing the page anew.
@Suite(.serialized, .enabled(if: MTLCreateSystemDefaultDevice() != nil))
struct LiveSceneTests {
    private struct Drawing {
        var doc = DesignDocument()
        @discardableResult
        mutating func add(_ kind: NodeKind, _ r: CGRect, in parent: UUID? = nil, _ color: RGBA? = nil, _ edit: (inout Node) -> Void = { _ in }) -> UUID {
            var n = Node(kind: kind, name: "\(kind)", rect: r)
            n.fills = color.map { [Paint($0)] } ?? []
            edit(&n)
            doc.insert(n, parent: parent, pageIndex: 0)
            return n.id
        }
    }
    private static let red = RGBA(0.9, 0.25, 0.3), green = RGBA(0.2, 0.7, 0.4, 0.8), blue = RGBA(0.2, 0.35, 0.9), slate = RGBA(0.35, 0.38, 0.45)
    private static let side = 480

    private func frame(_ doc: DesignDocument, dragged: [UUID] = [], origin: CGPoint = .zero, scale: CGFloat = 1) -> PreviewFrame {
        PreviewFrame(document: doc, page: 0, index: SceneIndex(doc, page: 0), paths: PreviewPaths(), hidden: nil,
                     background: RGBA(0.93, 0.95, 0.9), origin: origin, pixelsPerPoint: scale,
                     viewport: CGSize(width: Self.side, height: Self.side), dragged: dragged)
    }

    private func pixels(_ preview: MetalPreview, _ frame: PreviewFrame) throws -> [UInt8] {
        let side = Self.side
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: side, height: side, mipmapped: false)
        desc.usage = .renderTarget
        desc.storageMode = .shared
        let target = try #require(preview.device.makeTexture(descriptor: desc))
        let command = try #require(preview.queue.makeCommandBuffer())
        try #require(preview.encode(frame, into: target, command: command, settled: true))
        command.commit()
        command.waitUntilCompleted()
        try #require(command.status == .completed)
        var out = [UInt8](repeating: 0, count: side * side * 4)
        target.getBytes(&out, bytesPerRow: side * 4, from: MTLRegionMake2D(0, 0, side, side), mipmapLevel: 0)
        return out
    }

    /// The largest and the average difference between bytes.
    private func difference(_ a: [UInt8], _ b: [UInt8]) -> (worst: Int, mean: Float) {
        let n = vDSP_Length(a.count)
        var x = [Float](repeating: 0, count: a.count), y = x, worst: Float = 0, mean: Float = 0
        vDSP_vfltu8(a, 1, &x, 1, n)
        vDSP_vfltu8(b, 1, &y, 1, n)
        vDSP_vsub(x, 1, y, 1, &x, 1, n)
        vDSP_maxmgv(x, 1, &worst, n)
        vDSP_meamgv(x, 1, &mean, n)
        return (Int(worst), mean)
    }

    /// Prepares a drag, moves the layers in the document and compares the picture with a fresh one.
    private func check(_ doc: DesignDocument, _ ids: [UUID], tolerance: Int = 4, scale: CGFloat = 1, moves: [CGPoint] = [.zero, CGPoint(x: 38, y: -22)],
                       _ note: String = "", _ location: SourceLocation = #_sourceLocation) async throws {
        _ = NSApplication.shared
        var doc = doc
        let preview = try #require(MetalPreview())
        preview.onTileReady = {}
        let origin = CGPoint(x: 3, y: 5)
        for _ in 0..<2000 {
            _ = try pixels(preview, frame(doc, origin: origin, scale: scale))
            if !preview.incomplete { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        preview.prepareDrag(frame(doc, dragged: ids, origin: origin, scale: scale))
        for move in moves {
            for id in ids { doc.translate(id, dx: move.x, dy: move.y); doc.refreshAncestorGroups(of: id) }
            preview.invalidate()
            let now = frame(doc, dragged: ids, origin: origin, scale: scale)
            var shown = try pixels(preview, now)
            for _ in 0..<2000 where !preview.showsLive {
                try await Task.sleep(for: .milliseconds(2))
                shown = try pixels(preview, now)
            }
            try #require(preview.showsLive, "\(note) not shown live", sourceLocation: location)
            // Workers draw everything in the reference too: the GPU's plain shapes have edges of their own.
            let fresh = try #require(MetalPreview())
            var plain = now
            plain.dragged = []
            let expected = try reference(fresh, plain)
            let d = difference(shown, expected)
            #expect(d.worst <= tolerance && d.mean < 0.6, "\(note) moved \(move): worst \(d.worst), mean \(d.mean)", sourceLocation: location)
        }
    }

    private func reference(_ preview: MetalPreview, _ frame: PreviewFrame) throws -> [UInt8] {
        let side = Self.side
        let ctx = try #require(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
        ctx.setFillColor(frame.background.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        ctx.translateBy(x: 0, y: CGFloat(side))
        ctx.scaleBy(x: frame.pixelsPerPoint, y: -frame.pixelsPerPoint)
        ctx.translateBy(x: -frame.origin.x, y: -frame.origin.y)
        var renderer = Renderer(document: frame.document, shadowScale: frame.pixelsPerPoint)
        renderer.cull = frame.bounds
        renderer.blur.base = frame.background
        renderer.drawPage(0, in: ctx)
        let data = try #require(ctx.data)
        return Array(UnsafeRawBufferPointer(start: data, count: side * side * 4))
    }

    /// Makes one edit after another and compares each picture with a fresh one.
    private func check(_ doc: DesignDocument, _ ids: [UUID], by edit: LiveScene.Edit, tolerance: Int = 4, mean: Float = 0.6, _ note: String,
                       _ location: SourceLocation = #_sourceLocation, steps: [(inout DesignDocument) -> Void]) async throws {
        _ = NSApplication.shared
        var doc = doc
        let preview = try #require(MetalPreview())
        preview.onTileReady = {}
        func now() -> PreviewFrame {
            var f = frame(doc, dragged: ids, origin: CGPoint(x: 3, y: 5))
            f.edit = edit
            return f
        }
        for _ in 0..<2000 {
            var f = now()
            f.dragged = []
            _ = try pixels(preview, f)
            if !preview.incomplete { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        preview.prepareDrag(now())
        for (i, step) in steps.enumerated() {
            step(&doc)
            preview.invalidate()
            let f = now()
            var shown = try pixels(preview, f)
            for _ in 0..<2000 where !preview.showsLive || preview.holdingPreviousFrame {
                try await Task.sleep(for: .milliseconds(2))
                shown = try pixels(preview, f)
            }
            try #require(preview.showsLive && !preview.holdingPreviousFrame, "\(note) not shown live", sourceLocation: location)
            // A step that took long is sharpened once nothing more comes.
            for _ in 0..<2000 where preview.showsDraft {
                try await Task.sleep(for: .milliseconds(2))
                shown = try pixels(preview, f)
            }
            if edit == .turn {
                // Edges are between pixels, until drawn again a moment later.
                let d = difference(shown, try reference(preview, f))
                #expect(d.worst <= 56 && d.mean < mean, "\(note), turned \(i): worst \(d.worst), mean \(d.mean)", sourceLocation: location)
                for _ in 0..<40 {
                    try await Task.sleep(for: .milliseconds(2))
                    shown = try pixels(preview, f)
                }
            }
            let d = difference(shown, try reference(preview, f))
            #expect(d.worst <= tolerance && d.mean < mean, "\(note), step \(i): worst \(d.worst), mean \(d.mean)", sourceLocation: location)
        }
    }

    @Test func resizing() async throws {
        let (doc, frame, glow, group) = icon()
        let wider: (inout DesignDocument) -> Void = { $0.nodes[glow]?.width += 45; $0.nodes[glow]?.height += 20; $0.refreshAncestorGroups(of: glow) }
        try await check(doc, [glow], by: .reshape, tolerance: 6, "one layer", steps: [wider, wider, wider])
        func scaled(_ id: UUID, _ by: CGFloat) -> (inout DesignDocument) -> Void {
            { d in
                let o = d.nodes[id]!.rect.origin
                for i in [id] + d.descendants(of: id) {
                    let r = d.nodes[i]!.rect
                    d.nodes[i]?.x = o.x + (r.minX - o.x) * by
                    d.nodes[i]?.y = o.y + (r.minY - o.y) * by
                    d.nodes[i]?.width *= by
                    d.nodes[i]?.height *= by
                }
                d.refreshAncestorGroups(of: id)
            }
        }
        try await check(doc, [group], by: .reshape, tolerance: 6, "a group", steps: [scaled(group, 1.1), scaled(group, 0.8)])
        try await check(doc, [frame], by: .reshape, tolerance: 8, "a frame", steps: [scaled(frame, 1.1), scaled(frame, 0.8)])
    }

    @Test func turning() async throws {
        let (doc, frame, glow, group) = icon()
        for (id, note) in [(glow, "one layer"), (group, "a group"), (frame, "a frame")] {
            let c = doc.nodes[id]!.center
            let turn: (inout DesignDocument) -> Void = { $0.rotate(id, by: 13, around: c); $0.refreshAncestorGroups(of: id) }
            try await check(doc, [id], by: .turn, tolerance: 8, note, steps: [turn, turn, turn])
        }
    }

    /// Everything the inspector changes, in the layer itself and in what holds or masks it.
    @Test func changingProperties() async throws {
        let (doc, frame, glow, group) = icon()
        try await check(doc, [glow], by: .reshape, tolerance: 6, "a layer", steps: [
            { $0.nodes[glow]?.fills = [Paint(Self.blue)] },
            { $0.nodes[glow]?.layerBlur = Blur(radius: 12) },
            { $0.nodes[glow]?.blendMode = .screen },
            { $0.nodes[glow]?.opacity = 0.4 },
            { $0.nodes[glow]?.isVisible = false },
            { $0.nodes[glow]?.isVisible = true },
        ])
        try await check(doc, [group], by: .reshape, tolerance: 6, "a group", steps: [{ $0.nodes[group]?.opacity = 0.3 }, { $0.nodes[group]?.blendMode = .multiply }])
        try await check(doc, [frame], by: .reshape, tolerance: 6, "a frame", steps: [
            { $0.nodes[frame]?.shadows[0].blur = 16 },
            { $0.nodes[frame]?.fills = [Paint(Self.green)] },
            { $0.nodes[frame]?.cornerRadius = 50; $0.nodes[frame]?.clipsContent = true },
        ])
    }

    /// Neighbours that make room, layers that come and go, and another order, all in the middle of an edit.
    @Test func otherLayersMayChangeAlong() async throws {
        let (doc, _, glow, group) = icon()
        let sibling = doc.nodes[group]!.childIDs[0], back = doc.pages[0].rootIDs[0]
        let added = Node(kind: .rectangle, name: "New", rect: CGRect(x: 20, y: 20, width: 90, height: 90))
        try await check(doc, [glow], by: .reshape, tolerance: 6, "neighbours", steps: [
            { $0.translate(sibling, dx: 30, dy: 0); $0.refreshAncestorGroups(of: sibling) },
            { $0.translate(back, dx: 0, dy: 40) },
            { var n = added; n.fills = [Paint(Self.red)]; $0.insert(n, parent: nil, pageIndex: 0) },
            { $0.nodes[group]?.childIDs.reverse() },
            { $0.delete(sibling) },
        ])
    }

    /// Containers that are a single drawing change as a whole.
    @Test func partsOfOneDrawing() async throws {
        var d = Drawing()
        d.add(.rectangle, CGRect(x: 0, y: 0, width: 200, height: 480), Self.slate) { $0.layerBlur = Blur(radius: 3) }
        let union = d.add(.group, CGRect(x: 60, y: 60, width: 200, height: 160), Self.red) { $0.booleanOp = .subtract; $0.shadows = [Shadow(color: .black, x: 0, y: 6, blur: 12)] }
        d.add(.rectangle, CGRect(x: 60, y: 60, width: 200, height: 160), in: union, Self.red)
        let hole = d.add(.ellipse, CGRect(x: 100, y: 90, width: 90, height: 90), in: union, Self.red)
        try await check(d.doc, [hole], by: .move, tolerance: 8, "a hole", steps: [{ $0.translate(hole, dx: 30, dy: 12) }, { $0.translate(hole, dx: 20, dy: 0) }])
        try await check(d.doc, [union], by: .turn, tolerance: 8, "a cut shape", steps: [{ $0.rotate(union, by: 20, around: $0.nodes[union]!.center) }])

        for type in MaskType.allCases {
            var d = Drawing()
            d.add(.rectangle, CGRect(x: 0, y: 0, width: 200, height: 480), Self.slate) { $0.layerBlur = Blur(radius: 3) }
            let group = d.add(.group, CGRect(x: 60, y: 60, width: 260, height: 260))
            let mask = d.add(.ellipse, CGRect(x: 60, y: 60, width: 260, height: 260), in: group, RGBA(0.9, 0.7, 0.3, 0.8)) { $0.isMask = true; $0.maskType = type }
            let a = d.add(.rectangle, CGRect(x: 40, y: 60, width: 200, height: 160), in: group, Self.red)
            d.add(.rectangle, CGRect(x: 160, y: 160, width: 200, height: 160), in: group, Self.blue)
            // Layers that overlap are clipped together here, one by one in Quartz: at the very edge
            // of a mask it lets some of what is covered through.
            let outline = type == .outline
            try await check(d.doc, [mask], by: .reshape, tolerance: outline ? 60 : 5, mean: outline ? 0.02 : 0.6, "a mask, \(type)", steps: [{ $0.nodes[mask]?.width = 180 }, { $0.nodes[mask]?.kind = .rectangle }])
            try await check(d.doc, [a], by: .reshape, tolerance: 5, "masked, \(type)", steps: [{ $0.nodes[a]?.height = 220 }, { $0.nodes[a]?.fills = [Paint(Self.green)] }])
            try await check(d.doc, [a], by: .turn, tolerance: 8, "turned under a mask, \(type)", steps: [{ $0.rotate(a, by: 30, around: $0.nodes[a]!.center) }])
        }
    }

    /// A step only draws what it changed.
    @Test func picturesOutliveTheEditsThatLeaveThemAlone() throws {
        let (doc, _, glow, _) = icon()
        let preview = try #require(MetalPreview())
        let before = try LiveScene(frame(doc), editing: [glow], by: .reshape)
        before.draw(on: preview.device) { _ in }
        func drawn(_ edit: (inout DesignDocument) -> Void) throws -> Int {
            var new = doc
            edit(&new)
            let next = try LiveScene(frame(new), editing: [glow], by: .reshape, after: before)
            return next.pictures.filter { $0.texture == nil }.count
        }
        #expect(before.pictures.count > 2)
        #expect(try drawn { _ in } == 0)
        #expect(try drawn { $0.nodes[glow]?.fills = [Paint(Self.blue)] } == 1)
        #expect(try drawn { $0.nodes[glow]?.name = "Other" } == 0)
    }

    /// Glyphs reach past the box of text set tighter than its font, or too long for a fixed size.
    @Test(arguments: ["still", "faded", "blurred", "fills", "grouped", "moving", "overflowing"]) func textIsNotCutToItsBox(_ kind: String) async throws {
        var d = Drawing()
        let key = d.add(.rectangle, CGRect(x: 100, y: 100, width: 200, height: 200), Self.slate)
        let group = kind == "grouped" ? d.add(.group, CGRect(x: 160, y: 180, width: 80, height: 40)) { $0.opacity = 0.7 } : nil
        let text = d.add(.text, CGRect(x: 160, y: 180, width: 80, height: 38), in: group, Self.red) { n in
            n.text = kind == "overflowing" ? "Gg\nGg\nGg" : "Gg"
            n.textStyle = TextStyle(fontSize: 64, weight: 500, lineHeight: kind == "overflowing" ? 0 : 0.4, sizing: .fixedSize)
            if kind == "faded" { n.opacity = 0.6 }
            if kind == "blurred" { n.layerBlur = Blur(radius: 3) }
            if kind == "fills" { n.fills.append(Paint(Self.green)) }
        }
        try await check(d.doc, [kind == "moving" ? text : key], kind)
    }

    @Test func layersKeepTheirPlaceInTheStack() async throws {
        var d = Drawing()
        d.add(.rectangle, CGRect(x: 40, y: 40, width: 260, height: 200), Self.slate) { $0.layerBlur = Blur(radius: 6) }
        let moved = d.add(.ellipse, CGRect(x: 100, y: 120, width: 160, height: 120), Self.red) { $0.layerBlur = Blur(radius: 30) }
        d.add(.rectangle, CGRect(x: 180, y: 90, width: 120, height: 220), Self.green) { $0.cornerRadius = 20; $0.shadows = [Shadow(color: .black, x: 2, y: 6, blur: 14)] }
        try await check(d.doc, [moved])
        try await check(d.doc, [d.doc.pages[0].rootIDs[0], d.doc.pages[0].rootIDs[2]], "two at once")
        // Any zoom has pixels of its own.
        try await check(d.doc, [moved], scale: 2, moves: [CGPoint(x: 11, y: 7.5)])
    }

    @Test(arguments: BlendMode.allCases)
    func blending(_ mode: BlendMode) async throws {
        var d = Drawing()
        d.add(.rectangle, CGRect(x: 30, y: 30, width: 300, height: 300), Self.slate) {
            var p = Paint(.white); p.kind = .linear
            p.stops = [GradientStop(position: 0, color: RGBA(0.95, 0.8, 0.1)), GradientStop(position: 0.5, color: RGBA(0.1, 0.3, 0.6)), GradientStop(position: 1, color: RGBA(0.02, 0.02, 0.05, 0.5))]
            $0.fills = [p]
            $0.layerBlur = Blur(radius: 4)
        }
        let moved = d.add(.rectangle, CGRect(x: 80, y: 80, width: 180, height: 120), RGBA(0.8, 0.35, 0.55, 0.7)) { $0.blendMode = mode }
        d.add(.ellipse, CGRect(x: 160, y: 140, width: 160, height: 160), RGBA(0.3, 0.75, 0.5)) { $0.blendMode = mode; $0.opacity = 0.6 }
        // Dodge and burn divide by colours, which on the faintest edge pixels are mostly rounding.
        let divides = mode == .colorDodge || mode == .colorBurn
        try await check(d.doc, [moved], tolerance: divides ? 255 : 6, "\(mode)")
    }

    /// A frame without a fill, whose content casts its shadow, holding everything that needs what is beneath it.
    private func icon() -> (DesignDocument, frame: UUID, glow: UUID, group: UUID) {
        var d = Drawing()
        d.add(.rectangle, CGRect(x: 0, y: 200, width: 500, height: 60), Self.blue)
        let frame = d.add(.frame, CGRect(x: 70, y: 60, width: 320, height: 320)) {
            $0.clipsContent = false
            $0.shadows = [Shadow(color: RGBA(0, 0, 0, 0.5), x: 0, y: 12, blur: 40), Shadow(color: RGBA(0, 0, 0, 0.4), x: 0, y: 2, blur: 6)]
        }
        let base = d.add(.group, CGRect(x: 70, y: 60, width: 320, height: 320), in: frame)
        d.add(.rectangle, CGRect(x: 70, y: 60, width: 320, height: 320), in: base, Self.slate) { $0.cornerRadius = 60 }
        d.add(.rectangle, CGRect(x: 110, y: 100, width: 240, height: 240), in: base, RGBA(0.5, 0.45, 0.4)) {
            $0.cornerRadius = 40
            var dark = Shadow(color: RGBA(0, 0, 0, 0.6), x: 3, y: 9, blur: 30); dark.blendMode = .darken
            var light = Shadow(color: RGBA(1, 0.8, 0.6, 0.5), x: 0, y: -4, blur: 24, isInner: true); light.blendMode = .softLight
            $0.shadows = [dark, light]
        }
        let masked = d.add(.group, CGRect(x: 90, y: 80, width: 160, height: 160), in: base)
        d.add(.ellipse, CGRect(x: 90, y: 80, width: 160, height: 160), in: masked, RGBA(0, 0, 0, 0.7)) { $0.isMask = true; $0.maskType = .alpha }
        d.add(.rectangle, CGRect(x: 90, y: 80, width: 160, height: 160), in: masked, Self.green) { $0.blendMode = .screen; $0.opacity = 0.7 }
        let group = d.add(.group, CGRect(x: 100, y: 260, width: 260, height: 100), in: frame) { $0.opacity = 0.8 }
        d.add(.ellipse, CGRect(x: 100, y: 200, width: 50, height: 150), in: group, Self.red) { $0.layerBlur = Blur(radius: 30) }
        let glow = d.add(.ellipse, CGRect(x: 130, y: 300, width: 200, height: 60), in: group, Self.red) { $0.layerBlur = Blur(radius: 40) }
        d.add(.rectangle, CGRect(x: 160, y: 130, width: 140, height: 170), in: frame, RGBA(0.1, 0.1, 0.12)) { $0.cornerRadius = 30 }
        return (d.doc, frame, glow, group)
    }

    @Test func shadowsOfContentFollowWhatMovesInIt() async throws {
        let (doc, frame, glow, group) = icon()
        // A true Gaussian here, three boxes there.
        try await check(doc, [glow], tolerance: 6, "one layer")
        try await check(doc, [group], tolerance: 6, "a group")
        try await check(doc, [frame], tolerance: 6, "all of it")
    }

    @Test func clipsAndMasksStayPut() async throws {
        var d = Drawing()
        d.add(.rectangle, CGRect(x: 0, y: 0, width: 200, height: 480), Self.slate) { $0.layerBlur = Blur(radius: 3) }
        let outer = d.add(.frame, CGRect(x: 60, y: 60, width: 300, height: 280), Self.green) { $0.cornerRadius = 40; $0.rotation = 6; $0.clipsContent = true }
        let inner = d.add(.frame, CGRect(x: 100, y: 100, width: 300, height: 180), in: outer, RGBA(1, 1, 1, 0.5)) { $0.clipsContent = true; $0.strokes = [Stroke(color: .black, width: 5)] }
        let moved = d.add(.rectangle, CGRect(x: 80, y: 160, width: 150, height: 90), in: inner, Self.red) { $0.blendMode = .multiply }
        d.add(.ellipse, CGRect(x: 160, y: 90, width: 120, height: 120), in: inner, Self.blue)
        try await check(d.doc, [moved], tolerance: 5, "in clipping frames")
        try await check(d.doc, [inner], tolerance: 5, "a clipping frame")

        for type in MaskType.allCases {
            var d = Drawing()
            d.add(.rectangle, CGRect(x: 0, y: 0, width: 200, height: 480), Self.slate) { $0.layerBlur = Blur(radius: 3) }
            let group = d.add(.group, CGRect(x: 60, y: 60, width: 260, height: 260))
            let mask = d.add(.ellipse, CGRect(x: 60, y: 60, width: 260, height: 260), in: group, RGBA(0.9, 0.7, 0.3, 0.8)) { $0.isMask = true; $0.maskType = type }
            let a = d.add(.rectangle, CGRect(x: 40, y: 60, width: 200, height: 160), in: group, Self.red)
            d.add(.rectangle, CGRect(x: 160, y: 160, width: 200, height: 160), in: group, Self.blue)
            try await check(d.doc, [a], tolerance: 5, "under a mask, \(type)")
            try await check(d.doc, [mask], tolerance: 5, "the mask, \(type)")
            try await check(d.doc, [group], tolerance: 5, "with its mask, \(type)")
        }
    }

    @Test func frostedLayersSeeWhatMovesBeneath() async throws {
        var d = Drawing()
        let beneath = d.add(.rectangle, CGRect(x: 60, y: 90, width: 160, height: 200), Self.red)
        let glass = d.add(.rectangle, CGRect(x: 120, y: 60, width: 220, height: 160), RGBA(1, 1, 1, 0.25)) { $0.cornerRadius = 24; $0.backgroundBlur = Blur(radius: 24) }
        d.add(.ellipse, CGRect(x: 260, y: 180, width: 100, height: 100), Self.blue)
        try await check(d.doc, [beneath], tolerance: 6, "beneath")
        try await check(d.doc, [glass], tolerance: 6, "the glass")
    }

    /// Many layers on the page, and the dragged one in a frame partly out of view.
    @Test func longListsAndFarAwayLayers() async throws {
        var d = Drawing()
        for i in 0..<200 {
            d.add(.rectangle, CGRect(x: Double(i % 20) * 60 - 200, y: Double(i / 20) * 60, width: 40, height: 40), Self.slate) { $0.opacity = 0.7; $0.layerBlur = Blur(radius: 2) }
        }
        let frame = d.add(.frame, CGRect(x: 300, y: 100, width: 600, height: 200), RGBA(1, 1, 1, 0.8)) { $0.clipsContent = true; $0.strokes = [Stroke(color: .black, width: 3)] }
        let moved = d.add(.rectangle, CGRect(x: 320, y: 120, width: 90, height: 90), in: frame, Self.red)
        for i in 0..<100 { d.add(.ellipse, CGRect(x: Double(i % 10) * 70, y: Double(i / 10) * 70 + 20, width: 24, height: 24), Self.green) { $0.layerBlur = Blur(radius: 2) } }
        try await check(d.doc, [moved], tolerance: 4)
    }

    /// Scrolling on in the middle of a drag, further than was prepared at first.
    @Test func theViewCanMoveOnDuringADrag() async throws {
        _ = NSApplication.shared
        var (doc, _, glow, _) = icon()
        let preview = try #require(MetalPreview())
        preview.onTileReady = {}
        for _ in 0..<2000 {
            _ = try pixels(preview, frame(doc))
            if !preview.incomplete { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        var x = 0.0
        preview.prepareDrag(frame(doc, dragged: [glow]))
        for _ in 0..<2000 where !preview.showsLive {
            try await Task.sleep(for: .milliseconds(2))
            _ = try pixels(preview, frame(doc, dragged: [glow]))
        }
        for _ in 0..<40 {
            x += 20
            doc.translate(glow, dx: 20, dy: 0)
            doc.refreshAncestorGroups(of: glow)
            preview.invalidate()
            let now = frame(doc, dragged: [glow], origin: CGPoint(x: x, y: 0))
            preview.prepareDrag(now)
            _ = try pixels(preview, now)
            #expect(preview.showsLive, "fell back at \(x)")
            try await Task.sleep(for: .milliseconds(12))
        }
        try await Task.sleep(for: .milliseconds(150))
        let now = frame(doc, dragged: [glow], origin: CGPoint(x: x, y: 0))
        let d = difference(try pixels(preview, now), try reference(preview, now))
        #expect(d.worst <= 6)
    }

    @Test func whatElseChangesIsLeftToTheTiles() throws {
        let (doc, frame, glow, group) = icon()
        let scene = try LiveScene(self.frame(doc, dragged: [glow]), editing: [glow])
        func offset(_ edit: (inout DesignDocument) -> Void, _ frame: (inout PreviewFrame) -> Void = { _ in }) -> CGSize? {
            var doc = doc
            edit(&doc)
            var f = self.frame(doc)
            frame(&f)
            return scene.placement(in: f).map { CGSize(width: $0.transform.tx, height: $0.transform.ty) }
        }
        #expect(offset { _ in } == .zero)
        #expect(offset { $0.translate(glow, dx: 12, dy: -7); $0.refreshAncestorGroups(of: glow) } == CGSize(width: 12, height: -7))
        #expect(offset { $0.translate(group, dx: 12, dy: 0) } == nil)
        #expect(offset { $0.nodes[glow]?.width += 1 } == nil)
        #expect(offset { $0.nodes[frame]?.cornerRadius = 9 } == nil)
        #expect(offset { $0.nodes[glow]?.name = "Glow" } == .zero)
        #expect(offset({ _ in }) { $0 = PreviewFrame(document: $0.document, page: 0, index: $0.index, paths: $0.paths, hidden: glow, background: $0.background, origin: $0.origin, pixelsPerPoint: 1, viewport: $0.viewport) } == nil)
        #expect(offset({ _ in }) { $0 = PreviewFrame(document: $0.document, page: 0, index: $0.index, paths: $0.paths, hidden: nil, background: $0.background, origin: .zero, pixelsPerPoint: 2, viewport: $0.viewport) } == nil)
        // The view may wander, but only so far.
        #expect(try #require(scene.placement(in: self.frame(doc))).room >= LiveScene.margin)
        #expect(try #require(scene.placement(in: self.frame(doc, origin: CGPoint(x: 5000, y: 0)))).room < 0)
    }

    /// The whole way, from mouse events to the screen. Beyond 2000 layers the document itself only
    /// changes on release.
    @Test(arguments: [0, 2100]) func draggingOnTheCanvas(others: Int) async throws {
        _ = NSApplication.shared
        var (doc, frame, glow, _) = icon()
        for i in 0..<others { doc.insert(Node(kind: .rectangle, name: "Other", rect: CGRect(x: 4000 + i * 40, y: 0, width: 20, height: 20)), parent: nil, pageIndex: 0) }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 500), styleMask: .borderless, backing: .buffered, defer: false)
        let editor = Editor(document: doc)
        let canvas = CanvasView(editor: editor)
        window.contentView = canvas
        defer { window.contentView = nil }
        editor.camera = Camera(origin: .zero, zoom: 1)
        func display() { canvas.updateLayer(); CATransaction.flush() }
        func wait(_ until: () -> Bool) async throws {
            for _ in 0..<1000 {
                display()
                if until() { return }
                try await Task.sleep(for: .milliseconds(4))
            }
            try #require(until())
        }
        func mouse(_ type: NSEvent.EventType, _ p: CGPoint) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: canvas.convert(p, to: nil), modifierFlags: .control, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        try await wait { !canvas.surface.hasMissingTiles }
        for (id, start) in [(glow, CGPoint(x: 180, y: 335)), (frame, CGPoint(x: 80, y: 50))] {
            let before = try #require(editor.document.nodes[id])
            // A frame is taken by its title; selected, its handles would be in the way.
            editor.selection = id == frame ? [] : [id]
            canvas.mouseDown(with: try mouse(.leftMouseDown, start))
            #expect(canvas.editedLayers.ids == [id])
            display()
            canvas.mouseDragged(with: try mouse(.leftMouseDragged, start + CGPoint(x: 20, y: 10)))
            try await wait { canvas.surface.showsLiveEdit }
            let drawn = canvas.surface.statistics?.rasterized
            for i in 1...12 {
                canvas.mouseDragged(with: try mouse(.leftMouseDragged, start + CGPoint(x: 20 + i * 3, y: 10 + i)))
                display()
                #expect(canvas.surface.showsLiveEdit && canvas.surface.displayedDrag == nil)
            }
            // Not a single tile drawn for all that.
            #expect(canvas.surface.statistics?.rasterized == drawn)
            canvas.mouseUp(with: try mouse(.leftMouseUp, start + CGPoint(x: 56, y: 22)))
            display()
            #expect(canvas.surface.showsLiveEdit, "the drop has to look finished at once")
            try await wait { !canvas.surface.hasMissingTiles }
            #expect(!canvas.surface.showsLiveEdit)
            #expect(editor.document.nodes[id]?.x == before.x + 56)
        }
    }

    /// Handles of the selection, and edits that come from elsewhere in a row, as from a slider.
    @Test(arguments: ["resize", "turn", "colour"]) func editingOnTheCanvas(_ kind: String) async throws {
        _ = NSApplication.shared
        let (doc, _, glow, _) = icon()
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 500), styleMask: .borderless, backing: .buffered, defer: false)
        let editor = Editor(document: doc)
        let canvas = CanvasView(editor: editor)
        window.contentView = canvas
        defer { window.contentView = nil }
        editor.camera = Camera(origin: .zero, zoom: 1)
        func display() { canvas.updateLayer(); CATransaction.flush() }
        func wait(_ until: () -> Bool) async throws {
            for _ in 0..<1000 {
                display()
                if until() { return }
                try await Task.sleep(for: .milliseconds(4))
            }
            try #require(until())
        }
        func mouse(_ type: NSEvent.EventType, _ p: CGPoint) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: canvas.convert(p, to: nil), modifierFlags: .control, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        try await wait { !canvas.surface.hasMissingTiles }
        editor.selection = [glow]
        let start = CGPoint(x: 330, y: 360) + (kind == "turn" ? CGPoint(x: 10, y: 10) : .zero)
        func edit(_ i: Int) throws {
            if kind == "colour" {
                editor.update([glow], key: "fill", name: "Colour") { $0.fills = [Paint(RGBA(Double(i) / 20, 0.5, 0.5))] }
            } else {
                canvas.mouseDragged(with: try mouse(.leftMouseDragged, start + CGPoint(x: i * 4, y: i)))
            }
        }
        if kind != "colour" {
            canvas.mouseDown(with: try mouse(.leftMouseDown, start))
            #expect(canvas.editedLayers.ids == [glow] && canvas.editedLayers.edit == (kind == "turn" ? .turn : .reshape))
        }
        for i in 1...8 {
            try edit(i)
            display()
            try await Task.sleep(for: .milliseconds(20))
        }
        try await wait { canvas.surface.showsLiveEdit }
        let drawn = canvas.surface.statistics?.rasterized, shown = canvas.surface.pictures
        for i in 9...16 {
            try edit(i)
            display()
            #expect(canvas.surface.showsLiveEdit)
            try await Task.sleep(for: .milliseconds(20))
            display()
        }
        #expect(canvas.surface.statistics?.rasterized == drawn, "tiles can wait")
        #expect(canvas.surface.pictures >= shown + 6, "every step gets seen")
        if kind != "colour" { canvas.mouseUp(with: try mouse(.leftMouseUp, start + CGPoint(x: 64, y: 16))) }
        display()
        #expect(canvas.surface.showsLiveEdit, "the end has to look finished at once")
        try await wait { !canvas.surface.hasMissingTiles && !canvas.surface.showsLiveEdit }
        let now = try #require(editor.document.nodes[glow])
        #expect(now != doc.nodes[glow])
    }
}
