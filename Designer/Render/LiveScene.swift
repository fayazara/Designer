import CoreGraphics
import Foundation
import Metal

/// The visible part of a page taken apart for editing: textures of what stays the same and of what
/// is being edited, and the order and manner to stack them in.
///
/// Drawing with Quartz is what makes an edit slow. Moving layers changes no drawing at all, only
/// where some of it goes, so everything is drawn once, when the mouse goes down, and from then on
/// each frame is a handful of textured rectangles for the GPU (see `LiveCompositor`). Whatever
/// depends on how layers overlap is worked out there too: blending, opacity of groups, masks,
/// blurs of a group or a backdrop, and shadows cast by a container's content.
///
/// Other edits do change drawings, but few of them. Each step makes a new scene that takes over
/// every picture the edit didn't touch, and draws only the others.
nonisolated final class LiveScene: @unchecked Sendable {
    /// How a layer takes part in an edit.
    enum Role {
        case still
        /// Goes where the drag goes, unchanged.
        case moving
        /// Drawn again for every step.
        case changing
    }

    enum Edit: Equatable { case move, turn, reshape }

    /// Something drawn once.
    final class Picture: @unchecked Sendable {
        typealias Paint = @Sendable (Renderer, CGContext) -> Void
        /// Page space, on the pixel grid the tiles use.
        let bounds: CGRect
        /// Pixels per page unit, which can be fewer than on screen while a slow edit goes on.
        let density: CGFloat
        let width: Int, height: Int
        let role: Role
        var moves: Bool { role == .moving }
        /// What the picture starts from, if not transparent.
        let base: RGBA?
        fileprivate let paint: Paint
        fileprivate let sources: Sources
        fileprivate(set) var texture: MTLTexture?

        fileprivate init(bounds: CGRect, density: CGFloat, role: Role, base: RGBA? = nil, sources: Sources, paint: @escaping Paint) {
            self.bounds = bounds
            self.density = density
            width = Int((bounds.width * density).rounded())
            height = Int((bounds.height * density).rounded())
            self.role = role
            self.base = base
            self.sources = sources
            self.paint = paint
        }
    }

    /// The layers a picture is made from: when one of them changes it has to be drawn again.
    struct Sources {
        /// Part of a layer, as it is drawn. Other parts of it may change without harm.
        var look: Node?
        /// And everything in it.
        var inside: UUID?
        /// Only these layers themselves.
        var own: [UUID] = []
        /// These and everything in them.
        var whole: [UUID] = []
        /// Everything on the page but these and what is in them.
        var allBut: Set<UUID>?

        /// `above` are the layers that hold any of `changed`.
        func touched(since old: Sources, by changed: Set<UUID>, above: Set<UUID>, in doc: DesignDocument) -> Bool {
            if let look {
                guard let was = old.look, SceneDiff.paintsSame(was, look) else { return true }
                if let inside, above.contains(inside) || was.childIDs != look.childIDs { return true }
            }
            if own.contains(where: changed.contains) || whole.contains(where: { changed.contains($0) || above.contains($0) }) { return true }
            guard let allBut else { return false }
            return changed.contains { id in !allBut.contains(id) && !doc.ancestors(of: id).contains(where: allBut.contains) }
        }
    }

    struct Op {
        enum Kind {
            case picture(Picture)
            /// Starts a transparent layer; the ops up to its `end` draw into it.
            case begin
            /// Lays the layer over what is beneath, or drops it if it only served to cast shadows.
            case end(shows: Bool)
            /// Blurs the current layer.
            case blur(sigma: CGFloat)
            /// The current layer's shadow, cast onto what is beneath the layer. It can turn along
            /// with what moves. With a `shape`, that and not the layer is what the shadow stays
            /// out of, or inside of.
            case shadow(sigma: CGFloat, color: RGBA, offset: CGSize, turns: Bool, inner: Bool, shape: Picture? = nil)
            /// Blurs what has been drawn so far, inside a shape.
            case backdrop(shape: Picture, sigma: CGFloat)
        }
        let kind: Kind
        var alpha: CGFloat = 1
        var blend: BlendMode = .normal
        /// Clips that act differently from what they clip can't be part of the picture.
        var stillClip: Picture?
        var movingClip: Picture?
    }

    /// The page can't be taken apart this way; tiles have to do.
    struct Unsupported: Error {}

    let document: DesignDocument
    let page: UUID
    let hidden: Set<UUID>
    let background: RGBA
    let scale: CGFloat
    /// The part of the page the pictures cover.
    let area: CGRect
    /// How far past the view, in pixels, blurs need to see.
    let reach: Int
    let edited: [UUID]
    let moving: Set<UUID>
    /// Layers that have changed other than by moving, so far.
    let changing: Set<UUID>
    /// Changing layers are drawn at half the resolution.
    let isDraft: Bool
    fileprivate(set) var ops: [Op] = []
    private let byKey: [Key: Picture]
    var pictures: [Picture] { byKey.values.filter { $0.width > 0 && $0.height > 0 } }
    /// Some of what moves lies outside `area`, and dragging far enough would uncover the gap.
    fileprivate(set) var cropped = false
    fileprivate let index: SceneIndex.Snapshot
    let token = RasterToken()

    /// Pixels around the view that are drawn as well, so small camera moves need nothing new.
    static let margin: CGFloat = 256
    static let maxReach: CGFloat = 640
    private static let maxPixels = 120_000_000
    private static let maxOps = 240

    /// `before` is the previous step, whose pictures are taken over where they still hold.
    @MainActor init(_ frame: PreviewFrame, editing ids: [UUID], by edit: Edit = .move, after before: LiveScene? = nil, draft: Bool = false) throws {
        let doc = frame.document
        document = doc
        page = doc.pages[frame.page].id
        hidden = frame.leftOut
        background = frame.background
        scale = frame.pixelsPerPoint
        index = frame.index.snapshot
        edited = ids
        isDraft = draft

        let changed = before.map { LiveScene.repainted(from: $0.document, to: doc) } ?? []
        var moving = edit == .reshape ? [] : Set(ids).union(ids.flatMap { doc.descendants(of: $0) })
        var changing = Set<UUID>()
        if edit == .reshape {
            for id in ids {
                changing.insert(id)
                // The layers of a group change along with it, those of a frame often don't.
                if doc.nodes.kind(of: id) == .group { changing.formUnion(doc.descendants(of: id)) }
            }
        }
        if let before, before.edited == ids { changing.formUnion(before.changing) }
        changing.formUnion(changed.subtracting(moving))
        // Some containers are one drawing, whatever part of it is edited.
        for id in moving.union(changing) {
            guard let whole = doc.ancestors(of: id).last(where: { Self.isOneDrawing($0, in: doc) }), !moving.contains(whole) else { continue }
            let all = Set(doc.descendants(of: whole)).union([whole])
            moving.subtract(all)
            changing.formUnion(all)
        }
        changing = changing.filter { doc.nodes.contains($0) }
        self.moving = moving
        self.changing = changing

        let shadows = changing.reduce(0) { max($0, doc.nodes[$1].map { n in n.shadows.reduce(0) { $1.isEnabled ? max($0, n.reach(of: $1)) : $0 } } ?? 0) }
        let blurs = min(ceil(max(frame.index.blurReach, shadows) * scale), Self.maxReach)
        let view = frame.bounds.insetBy(dx: -blurs / scale, dy: -blurs / scale)
        let comparable = before.flatMap { $0.fits(frame) ? $0 : nil }
        if let comparable, comparable.area.contains(view.insetBy(dx: -Self.margin / 2 / scale, dy: -Self.margin / 2 / scale)) {
            area = comparable.area
        } else {
            // The page-wide pixel grid, shared with the tiles.
            area = Self.snapped(view.insetBy(dx: -Self.margin / scale, dy: -Self.margin / scale), scale)
        }

        var builder = Builder(doc, page: frame.page, moving: moving, changing: changing, hidden: hidden, index: index,
                              background: background, area: area, scale: scale, draft: draft)
        try builder.build()
        ops = builder.ops
        byKey = builder.pictures
        cropped = builder.cropped
        reach = min(Int(ceil(builder.reach * scale)), Int(Self.maxReach))
        guard ops.count <= Self.maxOps, pictures.reduce(0, { $0 + $1.width * $1.height }) <= Self.maxPixels,
              pictures.allSatisfy({ $0.width <= 16384 && $0.height <= 16384 }) else { throw Unsupported() }

        guard let before = comparable, before.area == area,
              before.document.pages.first(where: { $0.id == page })?.rootIDs == doc.pages[frame.page].rootIDs else { return }
        var above = Set<UUID>()
        for id in changed {
            above.formUnion(doc.ancestors(of: id))
            above.formUnion(before.document.ancestors(of: id))
        }
        for (key, new) in byKey {
            guard let old = before.byKey[key], let texture = old.texture, old.bounds == new.bounds, old.density == new.density,
                  !new.sources.touched(since: old.sources, by: changed, above: above, in: doc) else { continue }
            new.texture = texture
        }
    }

    /// Layers that look different, or hold others, in `new`. Containers that only follow what is
    /// in them don't count.
    private static func repainted(from old: DesignDocument, to new: DesignDocument) -> Set<UUID> {
        Set(new.nodes.changes(since: old.nodes).filter { id in
            guard let a = old.nodes[id], let b = new.nodes[id] else { return true }
            return a.childIDs != b.childIDs || a.parentID != b.parentID || !SceneDiff.paintsSame(a, b)
        })
    }

    private static func isOneDrawing(_ id: UUID, in doc: DesignDocument) -> Bool {
        guard let n = doc.nodes[id] else { return false }
        return n.isBoolean || n.isActiveMask || n.activeTexture != nil || n.activeLayerBlur?.isProgressive == true
    }

    /// Grown outward to whole pixels.
    fileprivate static func snapped(_ r: CGRect, _ density: CGFloat) -> CGRect {
        guard !r.isNull, r.width > 0, r.height > 0 else { return .zero }
        let x = (r.minX * density).rounded(.down) / density, y = (r.minY * density).rounded(.down) / density
        return CGRect(x: x, y: y, width: (r.maxX * density).rounded(.up) / density - x, height: (r.maxY * density).rounded(.up) / density - y)
    }

    var bytes: Int { pictures.reduce(0) { $0 + $1.width * $1.height * 4 } }

    // MARK: Drawing the pictures

    /// Has the workers draw every picture, then calls `done` on the main thread.
    @MainActor func draw(on device: MTLDevice, done: @escaping (Bool) -> Void) {
        let side = PreviewTile.side
        var jobs: [(Picture, MTLTexture, Int, Int)] = []
        for picture in pictures where picture.texture == nil {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: picture.width, height: picture.height, mipmapped: false)
            guard let texture = device.makeTexture(descriptor: desc) else { done(false); return }
            picture.texture = texture
            for y in stride(from: 0, to: picture.height, by: side) {
                for x in stride(from: 0, to: picture.width, by: side) { jobs.append((picture, texture, x, y)) }
            }
        }
        var left = jobs.count, ok = true
        guard left > 0 else {
            DispatchQueue.main.async { [self] in if !token.isCancelled { done(true) } }
            return
        }
        for (picture, texture, x, y) in jobs {
            RasterWorkers.tiles.submit { [self] paths in
                let drawn = !token.isCancelled && raster(picture, into: texture, x: x, y: y, paths: paths)
                DispatchQueue.main.async { [self] in
                    ok = ok && drawn
                    left -= 1
                    if left == 0, !token.isCancelled { done(ok) }
                }
            }
        }
    }

    private func raster(_ picture: Picture, into texture: MTLTexture, x: Int, y: Int, paths: PreviewPaths) -> Bool {
        let w = min(PreviewTile.side, picture.width - x), h = min(PreviewTile.side, picture.height - y)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return false }
        if let base = picture.base {
            ctx.setFillColor(base.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        }
        let scale = picture.density
        let rect = CGRect(x: picture.bounds.minX + CGFloat(x) / scale, y: picture.bounds.minY + CGFloat(y) / scale,
                          width: CGFloat(w) / scale, height: CGFloat(h) / scale)
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: scale, y: -scale)
        ctx.translateBy(x: -rect.minX, y: -rect.minY)
        var renderer = Renderer(document: document, shadowScale: scale)
        renderer.snapshot = index
        renderer.paths = paths
        renderer.cull = rect
        renderer.hidden = hidden
        picture.paint(renderer, ctx)
        guard let data = ctx.data else { return false }
        texture.replace(region: MTLRegionMake2D(x, y, w, h), mipmapLevel: 0, withBytes: data, bytesPerRow: ctx.bytesPerRow)
        return true
    }

    // MARK: Following the drag

    struct Placement: Equatable {
        /// Takes page points from where the moving layers were drawn to where they are now.
        var transform: CGAffineTransform
        /// Pixels the view or the layers can still move before something shows that wasn't drawn.
        var room: CGFloat

        var isTurned: Bool { transform.b != 0 || transform.c != 0 }
    }

    /// Whether `frame` shows the same page in the same way, so pictures from here are of use there.
    @MainActor func fits(_ frame: PreviewFrame) -> Bool {
        frame.pixelsPerPoint == scale && frame.background == background && frame.leftOut == hidden
            && frame.document.pages.indices.contains(frame.page) && frame.document.pages[frame.page].id == page
            && frame.document.assets.count == document.assets.count
    }

    /// Pixels the view can move before it leaves what was drawn.
    @MainActor func room(in frame: PreviewFrame) -> CGFloat {
        let pad = CGFloat(reach) / scale, view = frame.bounds.insetBy(dx: -pad, dy: -pad)
        return min(view.minX - area.minX, view.minY - area.minY, area.maxX - view.maxX, area.maxY - view.maxY) * scale
    }

    /// Where the layers are in `frame`, or nil if anything else about the page is different from
    /// what the pictures show.
    @MainActor func placement(in frame: PreviewFrame) -> Placement? {
        guard fits(frame) else { return nil }
        let new = frame.document
        guard document.pages.first(where: { $0.id == page })?.rootIDs == new.pages[frame.page].rootIDs else { return nil }
        var motion: CGAffineTransform?, angle = 0.0, moved = 0
        for id in new.nodes.changes(since: document.nodes) {
            guard let a = document.nodes[id], var b = new.nodes[id], a.childIDs == b.childIDs, a.parentID == b.parentID else { return nil }
            // Plain groups follow their content, and are compared without their bounds below.
            if moving.contains(id), a.kind != .group || a.isBoolean {
                if motion == nil {
                    angle = (b.rotation - a.rotation).truncatingRemainder(dividingBy: 360)
                    let turn = CGAffineTransform(rotationAngle: angle == 0 ? 0 : radians(angle)), c = a.center.applying(turn)
                    motion = turn.concatenating(CGAffineTransform(translationX: b.center.x - c.x, y: b.center.y - c.y))
                }
                let apart = (b.rotation - a.rotation - angle).truncatingRemainder(dividingBy: 360)
                guard abs(apart) < 1e-6 || abs(abs(apart) - 360) < 1e-6, let motion,
                      a.center.applying(motion).distance(to: b.center) < 1e-3 else { return nil }
                moved += 1
                b.x = a.x
                b.y = a.y
                b.rotation = a.rotation
            }
            guard SceneDiff.paintsSame(a, b) else { return nil }
        }
        // All of it, or none.
        if let motion, !motion.isIdentity,
           moved != moving.reduce(0, { $0 + (document.nodes.kind(of: $1) == .group && !document.nodes.isBoolean($1) ? 0 : 1) }) { return nil }
        var t = motion ?? .identity
        t.tx += frame.dragOffset.x
        t.ty += frame.dragOffset.y
        var room = room(in: frame)
        if angle != 0 {
            // What was cut off could come into view from anywhere.
            if cropped { room = min(room, 0) }
        } else {
            if cropped { room = min(room, Self.margin - max(abs(t.tx), abs(t.ty)) * scale) }
            // Whole pixels keep the layer as crisp as it was drawn.
            t.tx = (t.tx * scale).rounded() / scale
            t.ty = (t.ty * scale).rounded() / scale
        }
        return Placement(transform: t, room: room)
    }
}

// MARK: - Taking the page apart

fileprivate nonisolated extension LiveScene {
    struct Clip {
        let id: UUID
        let role: Role
        let path: CGPath
        /// A mask can be a group; a frame clips by its own outline.
        let isMask: Bool
    }

    struct Key: Hashable {
        let ids: [UUID]
        /// Which piece of a layer that has to be drawn in several; 0 is all of it.
        var part = 0
        var clips: [UUID] = []
    }

    /// Mirrors the order in which `Renderer` paints.
    struct Builder {
        let doc: DesignDocument, page: Int
        let moving: Set<UUID>, changing: Set<UUID>, hidden: Set<UUID>
        /// Containers with parts in different roles, which can't be drawn as one.
        private let split: Set<UUID>
        let index: SceneIndex.Snapshot
        let background: RGBA
        let area: CGRect, scale: CGFloat, draft: Bool
        var ops: [Op] = []
        var pictures: [Key: Picture] = [:]
        var cropped = false
        var reach: CGFloat = 0

        /// Everything beneath the first layer that needs care is one opaque picture.
        private var beneathDone = false
        private var clips: [Clip] = []
        private var depth = 0
        /// Drawing content for the shadow it casts.
        private var coverage = false
        private var backdropUse: [UUID: Bool] = [:]
        /// Changing layers whose blur or shadows are left to the GPU, as those are most of the
        /// work of drawing them. Each takes a layer the size of the view, so there can't be many.
        private var soft = Set<UUID>()
        private static let maxSoft = 12

        init(_ doc: DesignDocument, page: Int, moving: Set<UUID>, changing: Set<UUID>, hidden: Set<UUID>, index: SceneIndex.Snapshot,
             background: RGBA, area: CGRect, scale: CGFloat, draft: Bool) {
            self.doc = doc
            self.page = page
            self.moving = moving
            self.changing = changing
            var split = Set<UUID>()
            func mark(_ id: UUID) {
                var c: UUID? = id
                while let id = c, split.insert(id).inserted { c = doc.nodes.parent(of: id) }
            }
            func role(_ id: UUID) -> Role { moving.contains(id) ? .moving : changing.contains(id) ? .changing : .still }
            for id in moving.union(changing) {
                if let p = doc.nodes.parent(of: id), role(p) != role(id) { mark(p) }
            }
            // A changed frame around layers that didn't.
            for id in changing where doc.nodes.children(of: id).contains(where: { role($0) != .changing }) { mark(id) }
            // The largest ones first.
            var candidates: [(id: UUID, count: Int, cost: CGFloat)] = []
            for id in changing {
                guard let n = doc.nodes[id], n.isVisible, !hidden.contains(id), let count = Self.softParts(n, scale) else { continue }
                let r = doc.visualBounds(id).intersection(area)
                if !r.isNull, r.width * r.height * scale * scale > 10_000 { candidates.append((id, count, r.width * r.height * CGFloat(count))) }
            }
            var left = Self.maxSoft
            for c in candidates.sorted(by: { $0.cost > $1.cost }) where c.count <= left && !doc.ancestors(of: c.id).contains(where: { LiveScene.isOneDrawing($0, in: doc) }) {
                left -= c.count
                soft.insert(c.id)
                mark(c.id)
            }
            self.split = split
            self.hidden = hidden
            self.index = index
            self.background = background
            self.area = area
            self.scale = scale
            self.draft = draft
        }

        mutating func build() throws {
            try siblings(doc.pages[page].rootIDs, parent: nil, firstOnTop: false)
            // Nothing in view is edited.
            guard beneathDone else { throw Unsupported() }
        }

        func role(_ id: UUID) -> Role { moving.contains(id) ? .moving : changing.contains(id) ? .changing : .still }

        // MARK: Lists

        mutating func siblings(_ ids: [UUID], parent: UUID?, firstOnTop: Bool) throws {
            let masked = Masks.containsMask(ids, in: doc)
            var ids = masked ? ids : index.candidates(ids, parent: parent, in: area)
            if firstOnTop { ids.reverse() }
            let outer = clips
            var softMasks: [(picture: Picture, outer: [Clip])] = []
            var run: [UUID] = [], runRole = Role.still
            func flush(_ me: inout Builder) {
                if !run.isEmpty { me.together(run, runRole) }
                run = []
            }
            for id in ids {
                guard let n = doc.nodes[id], n.isVisible, !hidden.contains(id) else { continue }
                let role = role(id)
                if n.isActiveMask {
                    flush(&self)
                    if role != .still { finishBeneath(at: id) }
                    if let type = n.maskType, type != .outline {
                        finishBeneath(at: id)
                        softMasks.append((softMask(id, luminance: type == .luminance, role), clips))
                        begin()
                    } else {
                        clips.append(Clip(id: id, role: role, path: Masks.path(for: id, in: doc), isMask: true))
                    }
                } else if !split.contains(id), !usesBackdrop(id) {
                    if runRole != role { flush(&self) }
                    runRole = role
                    run.append(id)
                } else {
                    flush(&self)
                    try layer(n, role, split.contains(id))
                }
            }
            flush(&self)
            for mask in softMasks.reversed() {
                clips = mask.outer
                end(alpha: 1, blend: .normal, mask: mask.picture)
            }
            clips = outer
        }

        /// Layers with the same role that need nothing from what is beneath make one picture.
        mutating func together(_ ids: [UUID], _ role: Role) {
            if role != .still { finishBeneath(at: ids[0]) }
            let doc = doc
            emit(Key(ids: ids), role, Sources(whole: ids), bounds: ids.reduce(.null) { $0.union(doc.visualBounds($1)) }) { r, ctx in
                for id in ids { r.draw(id, in: ctx) }
            }
        }

        // MARK: One layer

        /// A layer that blends with what is beneath, or is `split`: parts of it have other roles.
        mutating func layer(_ n: Node, _ role: Role, _ split: Bool) throws {
            if !split, role == .still {
                // Part of what is beneath everything that is edited.
                if !beneathDone { return }
            } else if role != .still || n.activeBackgroundBlur != nil || n.activeLayerBlur != nil || n.opacity < 0.999 || n.blendMode != .normal
                        || (n.shadowsFollowContent && n.shadows.contains(where: \.isEnabled)) {
                finishBeneath(at: n.id)
            }
            var n = n
            if let b = n.activeBackgroundBlur {
                if !coverage { try backdrop(n, b, role) }
                n.backgroundBlur = nil
            }
            let paints = n.fills.filter(\.isEnabled) + n.strokes.filter(\.isEnabled).compactMap(\.paint)
            let paintCount = n.fills.filter(\.isEnabled).count + n.strokes.filter(\.isEnabled).count
            let hasShadow = n.shadows.contains(where: \.isEnabled)
            let simple = !n.kind.isContainer && paintCount <= 1 && !hasShadow
            let grouped = (n.opacity < 0.999 && !simple) || (n.blendMode != .normal && n.kind.isContainer)

            // Drawn by itself first and laid over the rest as a whole: that can be one picture.
            if !split, simple || grouped || n.activeLayerBlur != nil || n.activeTexture != nil, !frosts(n) {
                var blend = n.blendMode, whole = n
                whole.opacity = 1
                whole.blendMode = .normal
                if simple, n.activeLayerBlur == nil, n.activeTexture == nil, let own = paints.first?.blendMode, own != .normal {
                    blend = own
                    whole.fills = whole.fills.map { var p = $0; p.blendMode = nil; return p }
                    whole.strokes = whole.strokes.map { var s = $0; s.paint?.blendMode = nil; return s }
                }
                let alone = whole
                emit(Key(ids: [n.id], part: 1), role, Sources(look: alone, inside: n.id), bounds: doc.visualBounds(n.id), alpha: n.opacity, blend: blend) { r, ctx in
                    r.draw(alone, in: ctx)
                }
                return
            }
            guard n.activeTexture == nil else { throw Unsupported() }
            if let b = n.activeLayerBlur {
                guard !b.isProgressive else { throw Unsupported() }
                let outer = clips
                clips = []
                begin()
                var plain = n
                plain.layerBlur = nil
                plain.opacity = 1
                plain.blendMode = .normal
                try content(plain, role, alpha: 1, blend: .normal)
                blur(b.sigma, b.reach)
                clips = outer
                end(alpha: n.opacity, blend: n.blendMode)
            } else if grouped {
                let outer = clips
                clips = []
                begin()
                try content(n, role, alpha: 1, blend: .normal)
                clips = outer
                end(alpha: n.opacity, blend: n.blendMode)
            } else {
                try content(n, role, alpha: n.opacity, blend: n.blendMode)
            }
        }

        /// What a layer paints, piece by piece, bottom → top.
        mutating func content(_ n: Node, _ role: Role, alpha: Double, blend: BlendMode) throws {
            let isSoft = soft.contains(n.id)
            func sources(_ look: Node) -> Sources { Sources(look: look, inside: n.isBoolean ? n.id : nil) }
            let shadows = n.shadows.enumerated().filter { $0.element.isEnabled }
            let group = n.kind == .group && !n.isBoolean
            let casts = !shadows.isEmpty && n.shadowsFollowContent
            let open = n.isPathBased && !(n.path?.closed ?? false)
            guard shadows.isEmpty || !open, n.kind != .text || shadows.isEmpty else { throw Unsupported() }

            func shade(_ me: inout Builder, inner: Bool) throws {
                let some = shadows.filter { $0.element.isInner == inner }
                guard !some.isEmpty else { return }
                if casts, isSoft || (n.kind.isContainer && !n.isBoolean) {
                    try me.contentShadows(some.map(\.element), of: n, role)
                    return
                }
                for (i, s) in some {
                    var bare = s
                    bare.blendMode = nil
                    let plain = bare
                    var only = n
                    only.shadows = [plain]
                    if !casts {
                        // Its outline is all that counts.
                        only.fills = []
                        only.strokes = []
                    }
                    only.opacity = 1
                    only.blendMode = .normal
                    let caster = only
                    if isSoft, n.reach(of: s) * me.scale < LiveScene.maxReach {
                        me.outlineShadow(caster, i, role, sources, alpha: alpha, blend: s.blendMode ?? blend)
                        continue
                    }
                    me.emit(Key(ids: [n.id], part: 100 + i), role, sources(caster),
                            bounds: n.aabb.insetBy(dx: -caster.visualOutset, dy: -caster.visualOutset),
                            alpha: alpha, blend: s.blendMode ?? blend) { r, ctx in
                        if casts { r.drawContentShadows(caster, inner: inner, in: ctx); return }
                        let path = caster.isBoolean ? BooleanGeometry.localPath(for: caster, in: r.doc) : ShapeGeometry.path(for: caster)
                        ctx.saveGState()
                        ctx.concatenate(caster.transform)
                        r.drawShadow(plain, of: caster, path: path, in: ctx)
                        ctx.restoreGState()
                    }
                }
            }

            /// Draws the layer with only the given paints.
            func piece(_ me: inout Builder, _ part: Int, blend own: BlendMode?, _ edit: (inout Node) -> Void) {
                var only = n
                only.shadows = []
                only.opacity = 1
                only.blendMode = .normal
                if !only.isBoolean { only.childIDs = [] }
                edit(&only)
                let shown = only
                me.emit(Key(ids: [n.id], part: part), role, sources(shown), bounds: n.aabb.insetBy(dx: -shown.visualOutset, dy: -shown.visualOutset),
                        alpha: alpha, blend: own.flatMap { $0 == .normal ? nil : $0 } ?? blend) { r, ctx in r.draw(shown, in: ctx) }
            }

            try shade(&self, inner: false)
            if group {
                try siblings(n.childIDs, parent: n.id, firstOnTop: n.paintsFirstOnTop)
                try shade(&self, inner: true)
                return
            }
            if n.kind == .image { piece(&self, 2, blend: nil) { $0.fills = []; $0.strokes = []; $0.surfaceEffects = nil } }
            for (i, f) in n.fills.enumerated() where f.isEnabled {
                if n.kind == .image { throw Unsupported() }
                var plain = f
                plain.blendMode = nil
                piece(&self, 200 + i, blend: f.blendMode) { $0.fills = [plain]; $0.strokes = []; $0.surfaceEffects = nil }
            }
            let noiseFirst = n.kind == .frame
            if noiseFirst, n.activeNoise != nil { piece(&self, 3, blend: nil) { $0.fills = []; $0.strokes = [] } }
            if n.kind == .frame {
                let outer = clips
                if n.clipsContent {
                    var t = n.transform
                    if let path = ShapeGeometry.path(for: n).copy(using: &t) { clips.append(Clip(id: n.id, role: role, path: path, isMask: false)) }
                }
                try siblings(n.childIDs, parent: n.id, firstOnTop: n.paintsFirstOnTop)
                clips = outer
            }
            try shade(&self, inner: true)
            for (i, s) in n.strokes.enumerated() where s.isEnabled {
                var plain = s
                plain.paint?.blendMode = nil
                // Arrowheads go with the first stroke.
                let first = n.strokes.firstIndex(where: \.isEnabled) == i
                piece(&self, 300 + i, blend: s.paint?.blendMode) {
                    $0.fills = []; $0.strokes = [plain]; $0.surfaceEffects = nil
                    if !first { $0.startMarker = .none; $0.endMarker = .none }
                }
            }
            if !noiseFirst, n.activeNoise != nil { piece(&self, 3, blend: nil) { $0.fills = []; $0.strokes = [] } }
        }

        /// The shadow of a layer's outline, as in `Renderer.drawShadow`.
        mutating func outlineShadow(_ n: Node, _ i: Int, _ role: Role, _ sources: (Node) -> Sources, alpha: Double, blend: BlendMode) {
            let s = n.shadows[0], blurred = Blur(radius: s.blur), offset = n.pageOffset(for: s)
            guard s.color.a > 0 else { return }
            var shapeOnly = n
            shapeOnly.shadows = []
            var casterOnly = n
            casterOnly.shadows = [Shadow(id: s.id, color: .black, x: 0, y: 0, blur: 0, isInner: s.isInner, spread: s.spread)]
            func outline(_ node: Node, _ key: Int, spread: Shadow?) -> Picture {
                var t = node.transform
                let local = node.isBoolean ? BooleanGeometry.localPath(for: node, in: doc) : ShapeGeometry.path(for: node)
                let path = (spread?.caster(local) ?? local).copy(using: &t) ?? local
                return picture(Key(ids: [node.id], part: key), role, sources(node), bounds: path.boundingBoxOfPath) { _, ctx in
                    ctx.setFillColor(CGColor(gray: 0, alpha: 1))
                    ctx.addPath(path)
                    ctx.fillPath()
                }
            }
            let caster = outline(casterOnly, 400 + i, spread: s)
            let shape = s.isInner || s.showsBehind != true ? outline(shapeOnly, 9, spread: nil) : nil
            begin()
            if caster.width > 0, caster.height > 0 { ops.append(Op(kind: .picture(caster))) }
            reach = max(reach, n.reach(of: s))
            add(.shadow(sigma: blurred.sigma, color: s.color, offset: offset, turns: role == .moving, inner: s.isInner, shape: shape), alpha: alpha, blend: blend)
            let outer = clips
            clips = []
            end(alpha: 1, blend: .normal, shows: false)
            clips = outer
        }

        /// Shadows cast by all a container holds, so they change as something in it moves.
        mutating func contentShadows(_ shadows: [Shadow], of n: Node, _ role: Role) throws {
            let outer = clips, wasCoverage = coverage
            clips = []
            coverage = true
            begin()
            var plain = n
            plain.shadows = []
            plain.surfaceEffects = nil
            try content(plain, role, alpha: 1, blend: .normal)
            coverage = wasCoverage
            clips = outer
            for s in shadows where s.color.a > 0 {
                let soft = Blur(radius: s.blur), offset = n.pageOffset(for: s)
                reach = max(reach, n.reach(of: s))
                add(.shadow(sigma: soft.sigma, color: s.color, offset: offset, turns: role == .moving && n.kind != .group, inner: s.isInner), blend: s.blendMode ?? .normal)
            }
            end(alpha: 1, blend: .normal, shows: false)
        }

        mutating func backdrop(_ n: Node, _ b: Blur, _ role: Role) throws {
            // Inside a layer of its own there is no backdrop to look at yet.
            guard depth == 0, !b.isProgressive else { throw Unsupported() }
            var t = n.transform
            let local = n.isBoolean ? BooleanGeometry.localPath(for: n, in: doc) : ShapeGeometry.path(for: n)
            guard let path = local.copy(using: &t) else { return }
            let shape = picture(Key(ids: [n.id], part: 4), role, n.isBoolean ? Sources(whole: [n.id]) : Sources(own: [n.id]), bounds: path.boundingBoxOfPath) { _, ctx in
                ctx.setFillColor(CGColor(gray: 0, alpha: 1))
                ctx.addPath(path)
                ctx.fillPath()
            }
            reach = max(reach, b.reach)
            add(.backdrop(shape: shape, sigma: b.sigma), alpha: n.opacity)
        }

        // MARK: Asking about layers

        mutating func usesBackdrop(_ id: UUID) -> Bool {
            if let known = backdropUse[id] { return known }
            let result = StaticLayers.usesBackdrop(id, in: doc, isolated: false)
            backdropUse[id] = result
            return result
        }

        /// How many wide blurs a layer needs, if those can be done apart from the rest of it.
        private static func softParts(_ n: Node, _ scale: CGFloat) -> Int? {
            let shadows = n.shadows.filter(\.isEnabled)
            guard n.activeTexture == nil, n.kind != .image, !n.isActiveMask, n.activeLayerBlur?.isProgressive != true,
                  shadows.isEmpty || (n.kind != .text && !(n.isPathBased && !(n.path?.closed ?? false))) else { return nil }
            let sigmas = shadows.map { Blur(radius: $0.blur).sigma } + (n.activeLayerBlur.map { [$0.sigma] } ?? [])
            return sigmas.contains { $0 * scale > 2 } ? sigmas.count : nil
        }

        func frosts(_ n: Node) -> Bool {
            !n.isBoolean && n.childIDs.contains { StaticLayers.usesBackdrop($0, in: doc, isolated: true) }
        }

        // MARK: Emitting

        /// The first thing that can't simply be painted over what is there: all beneath it
        /// becomes the bottom picture.
        mutating func finishBeneath(at id: UUID) {
            guard !beneathDone else { return }
            beneathDone = true
            // Whatever is painted later is left out, and so is what the containers around it
            // paint over their content.
            let page = page, roots = doc.pages[page].rootIDs, background = background
            var below = doc, later: Set<UUID> = [id], child = id
            while true {
                let parent = doc.nodes.parent(of: child)
                let list = parent.map { doc.nodes.children(of: $0) } ?? roots
                if let i = list.firstIndex(of: child) {
                    let reversed = parent.flatMap { doc.nodes[$0]?.paintsFirstOnTop } ?? false
                    later.formUnion(reversed ? list[..<i] : list[(i + 1)...])
                }
                guard let parent else { break }
                below.nodes[parent]?.strokes = []
                below.nodes[parent]?.shadows.removeAll { $0.isInner }
                child = parent
            }
            let beneath = below, hide = later
            let all = Picture(bounds: area, density: scale, role: .still, base: background, sources: Sources(allBut: later)) { r, ctx in
                var r = r
                r.doc = beneath
                r.hidden.formUnion(hide)
                r.blur = BlurOptions(previewBackdrops: PreviewBackdrops(), base: background, roots: roots)
                r.drawPage(page, in: ctx)
            }
            pictures[Key(ids: [id], part: 8)] = all
            ops.append(Op(kind: .picture(all)))
        }

        mutating func emit(_ key: Key, _ role: Role, _ sources: Sources, bounds: CGRect, alpha: Double = 1, blend: BlendMode = .normal,
                           paint: @escaping Picture.Paint) {
            guard beneathDone else { return }
            // What is drawn anew each time may as well include the clips that never change.
            let baked = clips.filter { $0.role == role || (role == .changing && $0.role == .still) }, paths = baked.map(\.path)
            var key = key
            key.clips = baked.map(\.id)
            let p = picture(key, role, adding(baked, to: sources), bounds: paths.reduce(bounds) { $0.intersection($1.boundingBoxOfPath) }) { r, ctx in
                ctx.saveGState()
                for path in paths { ctx.addPath(path); ctx.clip() }
                paint(r, ctx)
                ctx.restoreGState()
            }
            guard p.width > 0, p.height > 0 else { return }
            let others = clips.filter { c in !baked.contains { $0.id == c.id } }
            ops.append(Op(kind: .picture(p), alpha: alpha, blend: blend, stillClip: clip(others.filter { $0.role != .moving }),
                          movingClip: clip(others.filter { $0.role == .moving })))
        }

        private func adding(_ clips: [Clip], to sources: Sources) -> Sources {
            var all = sources
            for c in clips { if c.isMask { all.whole.append(c.id) } else { all.own.append(c.id) } }
            return all
        }

        mutating func add(_ kind: Op.Kind, alpha: Double = 1, blend: BlendMode = .normal) {
            ops.append(Op(kind: kind, alpha: alpha, blend: blend, stillClip: clip(clips.filter { $0.role != .moving }), movingClip: clip(clips.filter { $0.role == .moving })))
        }

        mutating func begin() {
            depth += 1
            ops.append(Op(kind: .begin))
        }

        mutating func end(alpha: Double, blend: BlendMode, mask: Picture? = nil, shows: Bool = true) {
            depth -= 1
            var op = Op(kind: .end(shows: shows), alpha: alpha, blend: blend, stillClip: clip(clips.filter { $0.role != .moving }), movingClip: clip(clips.filter { $0.role == .moving }))
            if let mask {
                // Coverage of the mask and of the clips around it.
                if mask.moves { op.movingClip = both(mask, op.movingClip) } else { op.stillClip = both(mask, op.stillClip) }
            }
            ops.append(op)
        }

        mutating func blur(_ sigma: CGFloat, _ r: CGFloat) {
            reach = max(reach, r)
            ops.append(Op(kind: .blur(sigma: sigma)))
        }

        /// Some of the clips in force as one picture of what they let through.
        mutating func clip(_ some: [Clip]) -> Picture? {
            guard let first = some.first else { return nil }
            let paths = some.map(\.path)
            return picture(Key(ids: [], part: 5, clips: some.map(\.id)), role(of: some), adding(some, to: Sources()),
                           bounds: paths.dropFirst().reduce(first.path.boundingBoxOfPath) { $0.intersection($1.boundingBoxOfPath) }) { _, ctx in
                Self.cover(paths, ctx)
            }
        }

        private func role(of clips: [Clip]) -> Role {
            clips.contains { $0.role == .moving } ? .moving : clips.contains { $0.role == .changing } ? .changing : .still
        }

        private static func cover(_ paths: [CGPath], _ ctx: CGContext) {
            for path in paths.dropFirst() { ctx.addPath(path); ctx.clip() }
            ctx.setFillColor(CGColor(gray: 0, alpha: 1))
            ctx.addPath(paths[0])
            ctx.fillPath()
        }

        private mutating func both(_ mask: Picture, _ clip: Picture?) -> Picture {
            guard let clip else { return mask }
            let some = clips.filter { ($0.role == .moving) == mask.moves }, paths = some.map(\.path), paint = mask.paint
            return picture(Key(ids: mask.sources.whole, part: 6, clips: some.map(\.id)), mask.role == .still ? clip.role : mask.role,
                           adding(some, to: mask.sources), bounds: mask.bounds.intersection(clip.bounds)) { r, ctx in
                ctx.saveGState()
                for path in paths { ctx.addPath(path); ctx.clip() }
                paint(r, ctx)
                ctx.restoreGState()
            }
        }

        private mutating func softMask(_ id: UUID, luminance: Bool, _ role: Role) -> Picture {
            picture(Key(ids: [id], part: 7), role, Sources(whole: [id]), bounds: doc.visualBounds(id)) { r, ctx in
                r.draw(id, in: ctx)
                guard luminance, let data = ctx.data else { return }
                // Only opacity masks on the GPU, so brightness has to become that. Colours are
                // premultiplied: what is transparent is already black.
                for y in 0..<ctx.height {
                    let row = data.advanced(by: y * ctx.bytesPerRow).bindMemory(to: UInt8.self, capacity: ctx.width * 4)
                    for x in 0..<ctx.width {
                        let p = row + x * 4
                        let l = 0.2126 * Double(p[2]) + 0.7152 * Double(p[1]) + 0.0722 * Double(p[0])
                        p[3] = UInt8(min(l.rounded(), 255))
                    }
                }
            }
        }

        /// Finds or makes the picture for `key`, cut to the area in view.
        private mutating func picture(_ key: Key, _ role: Role, _ sources: Sources, bounds: CGRect, paint: @escaping Picture.Paint) -> Picture {
            if let known = pictures[key] { return known }
            let density = draft && role == .changing ? scale / 2 : scale
            var r = bounds.isNull ? .zero : bounds.insetBy(dx: -2 / density, dy: -2 / density)
            if role == .moving, !bounds.isNull, !area.contains(r) { cropped = true }
            r = bounds.isNull ? .null : r.intersection(area)
            let made = Picture(bounds: LiveScene.snapped(r, density), density: density, role: role, sources: sources, paint: paint)
            pictures[key] = made
            return made
        }
    }
}
