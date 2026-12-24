import AppKit
import Metal
import QuartzCore
import os

/// Page-space tiles stay anchored while the camera moves. Two extra texels per
/// edge allow filtering across tile boundaries without seams during a pinch.
nonisolated struct PreviewTile: Hashable, Sendable {
    static let side = 512
    static let border = 2
    static let pixels = side + 2 * border
    let x, y: Int
    let scale: CGFloat

    var rect: CGRect {
        let width = CGFloat(Self.side) / scale
        return CGRect(x: CGFloat(x) * width, y: CGFloat(y) * width, width: width, height: width)
    }

    var padded: CGRect {
        let pad = CGFloat(Self.border) / scale
        return rect.insetBy(dx: -pad, dy: -pad)
    }

    static func covering(_ rect: CGRect, scale: CGFloat) -> [Self] {
        let f = scale / CGFloat(side)
        guard rect.width > 0, rect.height > 0, f > 0,
              abs(rect.minX * f) < 1e15, abs(rect.minY * f) < 1e15,
              abs(rect.maxX * f) < 1e15, abs(rect.maxY * f) < 1e15 else { return [] }
        let x0 = Int(floor(rect.minX * f)), y0 = Int(floor(rect.minY * f))
        let x1 = Int(ceil(rect.maxX * f)), y1 = Int(ceil(rect.maxY * f))
        guard x1 > x0, y1 > y0, x1 - x0 <= 128, y1 - y0 <= 128 else { return [] }
        var keys: [Self] = []
        for y in y0..<y1 { for x in x0..<x1 { keys.append(Self(x: x, y: y, scale: scale)) } }
        return keys
    }
}

struct PreviewFrame {
    let document: DesignDocument
    let page: Int
    let index: SceneIndex
    let paths: PreviewPaths
    let hidden: UUID?
    let background: RGBA
    let origin: CGPoint
    let pixelsPerPoint: CGFloat
    let viewport: CGSize
    /// Layers left out because the overlay shows them, following the pointer.
    var lifted: Set<UUID> = []
    /// Whatever goes with `lifted`. It comes back as `MetalPreview.shownDrag` once the frame's
    /// content is on screen, so the overlay takes the layers over at that very moment.
    var drag: AnyObject?
    /// Layers being dragged, resized and so on, or about to be, in which way, and how far they
    /// have gone beyond what the document says.
    var dragged: [UUID] = []
    var edit = LiveScene.Edit.move
    var dragOffset: CGPoint = .zero

    /// Everything the tiles don't show.
    var leftOut: Set<UUID> { hidden.map { lifted.union([$0]) } ?? lifted }

    var bounds: CGRect {
        CGRect(origin: origin, size: CGSize(width: viewport.width / pixelsPerPoint, height: viewport.height / pixelsPerPoint))
    }
}

/// Draws the page as cached tiles, composited by the GPU.
///
/// Two things keep the canvas fluid, however heavy the document:
///
/// - Camera moves only composite. A tile that isn't drawn yet is stood in for by any other
///   resolution at hand, and sharpens when it lands.
/// - Edits never blank what is on screen. The tiles they touch stay up, marked stale, while a
///   *refresh* draws all their replacements from one snapshot of the scene; then they swap in
///   together. Edits made meanwhile don't restart it: it finishes, shows, and the next one
///   starts from the newest scene. So a long drag keeps updating, as fast as tiles can be drawn.
///
/// Without `onTileReady` everything is drawn in place instead, for renders that need the
/// complete picture in one go.
final class MetalPreview {
    struct Stats {
        var hits = 0, rasterized = 0, native = 0, evictions = 0, submissions = 0
    }
    private struct Entry {
        let texture: MTLTexture
        var lastUse: Int
        /// Drawn from an older scene. Good enough to look at until its replacement is ready.
        var stale = false
        /// Drawn by the GPU, which can do so again for every step of an edit.
        var native = false
    }
    /// A tile being drawn by a worker.
    private final class Job {
        let key: PreviewTile
        let token = RasterToken()
        /// An edit has touched the tile since the job started.
        var outdated = false
        init(_ key: PreviewTile) { self.key = key }
    }
    /// Replacements for the stale tiles in view, all drawn from the scene of one frame.
    private struct Refresh {
        let started = CACurrentMediaTime()
        let scale: CGFloat
        let drag: AnyObject?
        var waiting: [PreviewTile: Job] = [:]
        var ready: [PreviewTile: MTLTexture] = [:]
        var native = Set<PreviewTile>()
        /// Tiles an edit has touched since. They are shown all the same, and drawn again next.
        var outdated = Set<PreviewTile>()
    }

    private static let log = OSLog(subsystem: "com.fayazahmed.Designer", category: .pointsOfInterest)
    let device: MTLDevice
    let queue: MTLCommandQueue
    private let composite: MTLRenderPipelineState
    private let shapes: MetalShapes?
    private let compositor: LiveCompositor?

    private var cache: [PreviewTile: Entry] = [:]
    private(set) var byteCount = 0
    let budget: Int
    /// Tiles the last frame needed, which eviction must leave alone.
    private var needed = Set<PreviewTile>()
    private var refresh: Refresh?
    /// Missing tiles being drawn one by one as the camera uncovers them.
    private var fills: [PreviewTile: Job] = [:]
    /// Tiles being drawn ahead of need: the overview and the margin around the view.
    private var idleJobs: [PreviewTile: Job] = [:]
    /// Moves on when nothing drawn before may ever be shown again.
    private var epoch = 0

    private var backdrops = PreviewBackdrops()
    /// What lies around the layers being edited, for as long as the same ones keep changing.
    private(set) var statics: StaticLayers?
    /// The scene as of the last frame, to tell what an edit changed.
    private var scene: DesignDocument?
    private var edited = false
    private var staticsExpiry: Task<Void, Never>?
    /// Long enough to pause in the middle of a drag, short enough not to hold memory for nothing.
    private static let staticsLifetime = 3.0
    private var scale: CGFloat?
    private var generation = 0
    private var checkAssets = false
    private var background: RGBA?
    private var page: UUID?
    private var hidden: UUID?
    /// A low-resolution level covering the whole page (at most `overviewPixels` across), kept
    /// until other levels have been evicted. It covers gaps while sharper tiles are drawn.
    private var overview: CGFloat?
    private var overviewArea: CGRect = .null
    private var overviewOutdated = true
    static let overviewPixels: CGFloat = 2048
    /// How long a tile has recently taken to draw, in seconds: whether another fits a frame.
    private var tileCost: Double = 0

    /// A worker finished something the last frame was waiting for: draw another one.
    var onTileReady: (() -> Void)?
    private var isLive: Bool { onTileReady != nil }

    /// The last frame showed stand-ins or older content for some tiles.
    private(set) var incomplete = false
    /// The last frame showed content from before the latest edit.
    private(set) var holdingPreviousFrame = false
    /// `PreviewFrame.drag` of the content on screen, which trails the frame while tiles are drawn.
    private(set) var shownDrag: AnyObject?
    /// Counts the times newly edited content reached the screen.
    private(set) var pictures = 0

    var photoUploads: Int { shapes?.photos.uploads ?? 0 }
    var onPhotoReady: ((CGRect) -> Void)? {
        didSet { shapes?.photos.onReady = onPhotoReady }
    }
    private(set) var stats = Stats()

    init?(budget: Int = 128 * 1024 * 1024) {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.queue = queue
        self.budget = budget
        do {
            let library = try device.makeLibrary(source: Self.shader + LiveCompositor.shader, options: nil)
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "tileVertex")
            descriptor.fragmentFunction = library.makeFunction(name: "tileFragment")
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            composite = try device.makeRenderPipelineState(descriptor: descriptor)
            shapes = MetalShapes(queue: queue)
            compositor = LiveCompositor(device: device, library: library)
        } catch {
            NSLog("Metal preview unavailable: %@", error.localizedDescription)
            return nil
        }
    }

    // MARK: Invalidation

    /// The scene changed inside `regions` (nil: anywhere).
    func invalidate(_ regions: [CGRect]? = nil) {
        guard regions?.isEmpty != true else { return }
        backdrops = PreviewBackdrops()
        checkAssets = true
        edited = true
        overviewOutdated = true
        guard isLive else {
            for key in cache.keys where Self.touches(key, regions) { remove(key) }
            return
        }
        for key in cache.keys where Self.touches(key, regions) {
            // Out of sight, it is cheaper to draw again when needed than to keep track of.
            if needed.contains(key) || key.scale == overview { cache[key]?.stale = true } else { remove(key) }
        }
        for job in fills.values where Self.touches(job.key, regions) { job.outdated = true }
        for job in idleJobs.values where Self.touches(job.key, regions) { job.outdated = true }
        if let current = refresh {
            for key in Array(current.waiting.keys) + Array(current.ready.keys) where Self.touches(key, regions) {
                refresh?.outdated.insert(key)
            }
        }
    }

    private static func touches(_ key: PreviewTile, _ regions: [CGRect]?) -> Bool {
        guard let regions else { return true }
        let area = key.padded
        return regions.contains { $0.intersects(area) }
    }

    /// Forgets everything that was drawn.
    func purge() {
        epoch &+= 1
        cancelRefresh()
        dropStatics()
        dropLive()
        scene = nil
        for job in fills.values { job.token.cancel() }
        for job in idleJobs.values { job.token.cancel() }
        fills.removeAll()
        idleJobs.removeAll()
        cache.removeAll()
        needed.removeAll()
        byteCount = 0
        overview = nil
        overviewOutdated = true
        backdrops = PreviewBackdrops()
        checkAssets = true
        incomplete = false
        holdingPreviousFrame = false
        shapes?.purge()
    }

    /// Gives back what isn't on screen, without disturbing what is.
    func releaseMemory() {
        for key in cache.keys where !needed.contains(key) { remove(key) }
        overview = nil
        overviewOutdated = true
        backdrops = PreviewBackdrops()
        dropStatics()
        dropLive()
        shapes?.purge()
        RasterWorkers.tiles.purgeCaches()
    }

    func isAtScale(_ value: CGFloat) -> Bool { scale == value }

    // MARK: Cache

    private func store(_ texture: MTLTexture, for key: PreviewTile, stale: Bool = false, native: Bool = false) {
        remove(key)
        cache[key] = Entry(texture: texture, lastUse: generation, stale: stale, native: native)
        byteCount += texture.allocatedSize
    }

    private func remove(_ key: PreviewTile) {
        if let old = cache.removeValue(forKey: key) { byteCount -= old.texture.allocatedSize }
    }

    /// A large display needs more tiles than the usual budget allows: enough for the view at two
    /// resolutions and the overview, or panning would keep evicting what it needs next.
    private var limit: Int {
        guard isLive else { return budget }
        return max(budget, (needed.count * 5 / 2 + 24) * Self.tileBytes)
    }
    private static let tileBytes = PreviewTile.pixels * PreviewTile.pixels * 4 * 11 / 10

    /// Least recently used first; the overview only when nothing else is left to give up.
    private func trim() {
        guard byteCount > limit else { return }
        func rank(_ e: (key: PreviewTile, value: Entry)) -> (Int, Int) {
            (isLive && needed.contains(e.key) ? 2 : e.key.scale == overview ? 1 : 0, e.value.lastUse)
        }
        for (key, _) in cache.sorted(by: { rank($0) < rank($1) }) {
            if byteCount <= limit || (isLive && needed.contains(key)) { break }
            remove(key)
            stats.evictions += 1
        }
    }

    private func makeTexture() -> MTLTexture? {
        let size = PreviewTile.pixels
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: size, height: size, mipmapped: false)
        desc.usage = [.shaderRead, .renderTarget]
        return device.makeTexture(descriptor: desc)
    }

    // MARK: Drawing tiles

    /// Draws a tile of simple shapes straight on the GPU, or returns false for a worker to do it.
    private func encodeShapes(_ key: PreviewTile, _ frame: PreviewFrame, into texture: MTLTexture, _ command: MTLCommandBuffer) -> Bool {
        let ids = frame.index.candidates(frame.document.pages[frame.page].rootIDs, parent: nil, in: key.padded)
        guard shapes?.encode(ids, frame: frame, tile: key, target: texture, generation: generation, command: command,
                             primitivesOnly: isLive) == true else { return false }
        stats.native += 1
        return true
    }

    /// Hands a tile to the workers. `done` runs on the main thread, with nil if it couldn't be
    /// drawn, unless the job was cancelled or everything was purged.
    private func submit(_ job: Job, _ frame: PreviewFrame, into texture: MTLTexture, priority: RasterWorkers.Priority = .visible,
                        done: @escaping (MTLTexture?) -> Void) {
        let raster = TileRaster(frame, job.key, statics: priority == .visible ? statics : nil), token = job.token, started = epoch
        RasterWorkers.tiles.submit(priority) { [weak self] paths in
            guard self != nil, !token.isCancelled else { return }
            let ok = raster.draw(into: texture, paths: paths, backdrops: PreviewBackdrops())
            DispatchQueue.main.async { [weak self] in
                guard let self, !token.isCancelled, self.epoch == started else { return }
                if ok { self.stats.rasterized += 1 }
                done(ok ? texture : nil)
            }
        }
    }

    /// Draws what is missing in place, however long it takes.
    private func drawNow(_ key: PreviewTile, _ frame: PreviewFrame, _ command: MTLCommandBuffer) -> Bool {
        guard let texture = makeTexture() else { return false }
        let start = CACurrentMediaTime()
        // Rises at once, falls slowly: one expensive tile keeps the next ones out of moving frames.
        defer { tileCost = max(CACurrentMediaTime() - start, tileCost * 0.7) }
        if !encodeShapes(key, frame, into: texture, command) {
            guard TileRaster(frame, key).draw(into: texture, paths: frame.paths, backdrops: backdrops) else { return false }
            stats.rasterized += 1
        }
        store(texture, for: key)
        return true
    }

    // MARK: Layers around an edit

    /// Works out which layers changed since the last frame. Pictures of the others stay good for
    /// as long as edits keep to the same layers, as in a drag.
    private func trackEdits(_ frame: PreviewFrame) {
        defer { scene = frame.document; edited = false }
        guard edited, let scene else { return }
        let changed = frame.document.nodes.changes(since: scene.nodes)
        trackAdjustments(frame, changed, since: scene)
        if statics?.covers(changed, hidden: frame.leftOut, in: frame.document) != true {
            statics = changed.isEmpty ? nil : StaticLayers(changed: changed, hidden: frame.leftOut, in: frame.document)
        }
        staticsExpiry?.cancel()
        staticsExpiry = statics == nil ? nil : Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.staticsLifetime))
            if !Task.isCancelled { self?.dropStatics() }
        }
    }

    private func dropStatics() {
        staticsExpiry?.cancel()
        staticsExpiry = nil
        statics = nil
    }

    // MARK: Editing live

    /// The page taken apart around the layers being edited, and where that stands.
    private final class Live {
        let scene: LiveScene
        let started = CACurrentMediaTime()
        var isReady = false
        init(_ scene: LiveScene) { self.scene = scene }
    }
    private var live: Live?
    /// The next step of an edit, or the same one with more around it. Takes over once drawn.
    private var nextLive: Live?
    /// Editing these isn't possible that way: tiles take over.
    private var refused: [UUID] = []
    private var liveExpiry: Task<Void, Never>?
    /// Layers that keep changing without the mouse being on them, as with a slider in the inspector.
    private var adjusted: [UUID] = []
    private var lastEdit: (ids: Set<UUID>, time: CFTimeInterval) = ([], 0)
    private var rest: Task<Void, Never>?
    /// What was edited last, and how.
    private var current: (ids: [UUID], edit: LiveScene.Edit) = ([], .move)
    /// That edit is over, but the tiles don't show how it ended yet.
    private var isFinishing = false
    /// Steps take long at full resolution.
    private var drafts = false
    private var mayRefine = false
    /// How long tiles last took to show an edit.
    private var refreshTime: Double = 0
    /// Steps slower than this are drawn at half the resolution until the edit pauses.
    private static let slowStep = 0.03
    /// Edits this far apart, in seconds, still count as one that goes on.
    private static let editGap = 0.4
    /// The last frame came from `live`, and so what it showed.
    private(set) var showsLive = false
    /// At half the resolution, until the edit pauses.
    var showsDraft: Bool { showsLive && live?.scene.isDraft == true }
    private var shownLive: (scene: ObjectIdentifier, motion: CGAffineTransform)?

    /// Whether the drag in `frame` is, or in a moment will be, shown without drawing any tiles.
    func handlesDrag(_ frame: PreviewFrame) -> Bool { !frame.dragged.isEmpty && live?.scene.placement(in: frame) != nil }

    /// Gets ready for editing `frame.dragged`: call it as soon as the mouse goes down on them,
    /// and it is usually done before anything changes.
    func prepareDrag(_ frame: PreviewFrame) { step(frame, frame.dragged, frame.edit) }

    /// Draws whatever `frame` needs that isn't there yet, one step at a time. What comes in
    /// meanwhile is part of the next.
    private func step(_ frame: PreviewFrame, _ ids: [UUID], _ edit: LiveScene.Edit) {
        guard isLive, compositor != nil, !ids.isEmpty, ids != refused else { return }
        if !isFinishing {
            liveExpiry?.cancel()
            liveExpiry = nil
        }
        guard nextLive == nil else { return }
        // Not for every step of a zoom.
        guard scale == nil || isAtScale(frame.pixelsPerPoint) else { return }
        guard let live, live.scene.edited == ids, live.scene.fits(frame) else {
            guard !isFinishing else { return }
            // Tiles of plain shapes are redrawn faster than this could be set up.
            guard needed.contains(where: { cache[$0]?.native == false }) else { return }
            let before = live?.isReady == true ? live?.scene : nil
            dropLive()
            drafts = false
            live = start(frame, ids, edit, after: before)
            if live == nil { refuse(ids) }
            return
        }
        guard live.isReady else { return }
        let place = live.scene.placement(in: frame)
        // The tiles take care of anything but the last step.
        if isFinishing, place != nil { return }
        // Turned pictures are a little soft. Where drawing them is slow that waits for a pause.
        if let place, place.room >= LiveScene.margin / 2, !place.isTurned || (drafts && !mayRefine), !(live.scene.isDraft && mayRefine) { return }
        let refines = place != nil && mayRefine
        mayRefine = false
        nextLive = start(frame, ids, edit, after: live.scene, draft: drafts && !refines && edit == .reshape)
        if nextLive == nil { refuse(ids) }
    }

    private func start(_ frame: PreviewFrame, _ ids: [UUID], _ edit: LiveScene.Edit, after before: LiveScene?, draft: Bool = false) -> Live? {
        guard let scene = try? LiveScene(frame, editing: ids, by: edit, after: before, draft: draft) else { return nil }
        let new = Live(scene), isStep = before != nil
        scene.draw(on: device) { [weak self] ok in
            guard let self, self.live === new || self.nextLive === new else { return }
            new.isReady = ok
            if isStep, !draft, CACurrentMediaTime() - new.started > Self.slowStep { self.drafts = true }
            if self.nextLive === new {
                self.nextLive = nil
                if ok { self.live = new } else { self.refuse(ids) }
            } else if !ok {
                self.refuse(ids)
            }
            self.onTileReady?()
        }
        return new
    }

    /// Notices layers that keep changing with nothing said about them beforehand.
    private func trackAdjustments(_ frame: PreviewFrame, _ changed: [UUID], since old: DesignDocument) {
        let now = CACurrentMediaTime()
        guard frame.dragged.isEmpty else { return }
        let ids = Set(changed.filter { id in
            guard let a = old.nodes[id], let b = frame.document.nodes[id] else { return true }
            return !SceneDiff.paintsSame(a, b)
        })
        guard !ids.isEmpty else { return }
        let goesOn = now - lastEdit.time < Self.editGap && !ids.isDisjoint(with: lastEdit.ids)
        if !goesOn { adjusted = [] }
        // Where tiles keep up there is nothing to gain.
        if goesOn, adjusted.isEmpty, refreshTime > 0.016 || (refresh.map { now - $0.started > 0.016 } ?? false) {
            adjusted = ids.sorted { $0.uuidString < $1.uuidString }
        }
        lastEdit = (ids, now)
    }

    /// Wakes up when an edit has paused: to sharpen a draft, or to hand over to the tiles.
    private func awaitRest() {
        rest?.cancel()
        rest = Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.12))
            guard !Task.isCancelled, let self else { return }
            if self.drafts, self.live != nil {
                self.mayRefine = true
                self.onTileReady?()
            }
            try? await Task.sleep(for: .seconds(Self.editGap - 0.12))
            guard !Task.isCancelled, !self.adjusted.isEmpty else { return }
            self.adjusted = []
            self.endDrag()
            self.onTileReady?()
        }
    }

    /// The mouse is up. What was prepared stays for a while: it shows the result until the tiles
    /// catch up, and the next edit is often of the same layers.
    func endDrag() {
        refused = []
        expireLive()
    }

    private func refuse(_ ids: [UUID]) {
        dropLive()
        refused = ids
    }

    private func dropLive() {
        liveExpiry?.cancel()
        liveExpiry = nil
        for each in [live, nextLive] { each?.scene.token.cancel() }
        live = nil
        nextLive = nil
        shownLive = nil
        isFinishing = false
        compositor?.purge()
    }

    private func expireLive() {
        liveExpiry?.cancel()
        guard live != nil else { return }
        liveExpiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.staticsLifetime))
            if !Task.isCancelled { self?.dropLive() }
        }
    }

    /// Shows the latest step that is drawn, if the edit is done this way. Nil leaves it to the tiles.
    private func encodeLive(_ frame: PreviewFrame, _ ids: [UUID], into target: MTLTexture, command: MTLCommandBuffer) -> Bool? {
        guard !ids.isEmpty, let live, live.scene.edited == ids, live.scene.fits(frame) else { return nil }
        // Being prepared: the tiles stay as they are for that moment.
        guard live.isReady else { return false }
        let place = live.scene.placement(in: frame)
        let motion = place?.transform ?? shownLive.flatMap { $0.scene == ObjectIdentifier(live.scene) ? $0.motion : nil } ?? .identity
        guard compositor?.encode(live.scene, motion: motion, frame: frame, into: target, command: command) == true else {
            refuse(ids)
            return nil
        }
        if shownLive?.scene != ObjectIdentifier(live.scene) || shownLive?.motion != motion { pictures += 1 }
        shownLive = (ObjectIdentifier(live.scene), motion)
        holdingPreviousFrame = place == nil
        return true
    }

    // MARK: Refreshing edited tiles

    /// Starts replacing every tile in view that an edit has touched. `deadline` bounds the time
    /// spent on tiles the GPU can draw; workers take the rest.
    private func startRefresh(_ keys: [PreviewTile], _ frame: PreviewFrame, _ command: MTLCommandBuffer, deadline: Double) {
        var next = Refresh(scale: scale!, drag: frame.drag)
        for key in keys where cache[key]?.stale ?? (fills[key] == nil) {
            guard let texture = makeTexture() else { continue }
            if CACurrentMediaTime() < deadline, encodeShapes(key, frame, into: texture, command) {
                next.ready[key] = texture
                next.native.insert(key)
                continue
            }
            let job = Job(key)
            next.waiting[key] = job
            submit(job, frame, into: texture) { [weak self] in self?.finish(job, $0) }
        }
        refresh = next
        if next.waiting.isEmpty { showRefresh() }
    }

    private func finish(_ job: Job, _ texture: MTLTexture?) {
        guard refresh?.waiting[job.key] === job else { return }
        refresh?.waiting[job.key] = nil
        // A tile that can't be drawn keeps its old picture rather than being tried forever.
        refresh?.ready[job.key] = texture ?? cache[job.key]?.texture
        if refresh?.waiting.isEmpty == true {
            showRefresh()
            onTileReady?()
        }
    }

    /// Swaps the finished replacements in, all at once.
    private func showRefresh() {
        guard let done = refresh else { return }
        refresh = nil
        for (key, texture) in done.ready { store(texture, for: key, stale: done.outdated.contains(key), native: done.native.contains(key)) }
        shownDrag = done.drag
        refreshTime = CACurrentMediaTime() - done.started
        pictures += 1
        trim()
    }

    private func cancelRefresh() {
        for job in refresh?.waiting.values ?? [:].values { job.token.cancel() }
        refresh = nil
    }

    // MARK: Filling in missing tiles

    /// Draws tiles the camera uncovered, nearest to the middle of the view first.
    private func fill(_ keys: [PreviewTile], _ frame: PreviewFrame, _ command: MTLCommandBuffer, deadline: Double) {
        // Don't draw for places the camera has already left.
        for (key, job) in fills where !needed.contains(key) {
            job.token.cancel()
            fills[key] = nil
        }
        let view = frame.bounds
        func distance(_ key: PreviewTile) -> CGFloat {
            let r = key.rect
            return hypot(r.midX - view.midX, r.midY - view.midY)
        }
        for key in keys.sorted(by: { distance($0) < distance($1) }) {
            if idleJobs[key] != nil || fills[key] != nil { continue }
            let full = fills.count >= RasterWorkers.tiles.count * 2
            let inTime = CACurrentMediaTime() < deadline
            if full && !inTime { break }
            guard let texture = makeTexture() else { break }
            if inTime, encodeShapes(key, frame, into: texture, command) {
                store(texture, for: key, native: true)
                continue
            }
            if full { continue }
            let job = Job(key)
            fills[key] = job
            submit(job, frame, into: texture) { [weak self] texture in
                guard let self else { return }
                self.fills[key] = nil
                // Something to look at even if an edit came in between; then it gets refreshed.
                if let texture { self.store(texture, for: key, stale: job.outdated) }
                self.trim()
                self.onTileReady?()
            }
        }
    }

    // MARK: Drawing ahead

    /// Draws tiles nobody is waiting for: the page overview, then a margin around the view. Call
    /// it repeatedly while the canvas is at rest; false once there is nothing left to do.
    func prefetch(_ frame: PreviewFrame) -> Bool {
        guard let scale, !frame.document.pages[frame.page].rootIDs.isEmpty else { return false }
        if isLive, !idleJobs.isEmpty { return true }
        setUpOverview(frame)
        if let overview, let key = PreviewTile.covering(overviewArea, scale: overview).first(where: { cache[$0]?.stale ?? true }) {
            return drawAhead(key, frame)
        }
        guard scale == frame.pixelsPerPoint, byteCount + Self.tileBytes <= limit else { return false }
        let margin = CGFloat(PreviewTile.side) / scale
        let keys = PreviewTile.covering(frame.bounds.insetBy(dx: -margin, dy: -margin), scale: scale)
        guard let key = keys.first(where: { cache[$0]?.stale ?? true }) else { return false }
        return drawAhead(key, frame)
    }

    private func drawAhead(_ key: PreviewTile, _ frame: PreviewFrame) -> Bool {
        guard fills[key] == nil, let command = queue.makeCommandBuffer() else { return false }
        generation &+= 1
        if !isLive {
            guard drawNow(key, frame, command) else { return false }
        } else {
            guard let texture = makeTexture() else { return false }
            if encodeShapes(key, frame, into: texture, command) {
                store(texture, for: key, native: true)
            } else {
                let job = Job(key)
                idleJobs[key] = job
                submit(job, frame, into: texture, priority: .idle) { [weak self] texture in
                    guard let self else { return }
                    self.idleJobs[key] = nil
                    if let texture, !job.outdated { self.store(texture, for: key) }
                    self.trim()
                    // The camera may have got there first.
                    if self.incomplete, self.needed.contains(key) { self.onTileReady?() }
                }
            }
        }
        command.addCompletedHandler { [weak self] completed in
            guard completed.status == .error else { return }
            DispatchQueue.main.async { self?.purge() }
        }
        command.commit()
        trim()
        return true
    }

    /// The overview level for this page: a power of two so its tiles are found again.
    private func setUpOverview(_ frame: PreviewFrame) {
        guard overviewOutdated else { return }
        overviewOutdated = false
        let roots = frame.document.pages[frame.page].rootIDs
        overviewArea = roots.reduce(CGRect.null) { $0.union(frame.document.visualBounds($1)) }
        guard !overviewArea.isNull, overviewArea.width > 0 || overviewArea.height > 0 else { overview = nil; return }
        // A small page needs no more than its own size.
        overview = min(exp2(floor(log2(Self.overviewPixels / max(overviewArea.width, overviewArea.height, 1)))), 2)
    }

    // MARK: Frames

    /// The tile resolution for this frame. During a pinch it steps through powers of two of
    /// where it started: fewer tiles to draw leaves time for input, and reversing direction finds
    /// them again. At rest (`settled`) every backing pixel maps to one texel.
    private func chooseScale(_ frame: PreviewFrame, settled: Bool) -> CGFloat {
        guard let scale, !settled else { return frame.pixelsPerPoint }
        let ratio = frame.pixelsPerPoint / scale
        // Shrinking tiles stays sharp, stretching them doesn't, so step up early and down late.
        guard ratio >= 2 || ratio <= 0.625 else { return scale }
        return scale * exp2(floor(log2(ratio)))
    }

    /// Adopts the frame's page, background and hidden layer. Only another page starts blank.
    private func adopt(_ frame: PreviewFrame) {
        let pageID = frame.document.pages[frame.page].id
        if page != pageID {
            purge()
            page = pageID
            background = frame.background
            hidden = frame.hidden
        }
        if background != frame.background {
            background = frame.background
            invalidate()
        }
        if hidden != frame.hidden {
            // The text being edited is drawn by the field over it instead.
            let reach = frame.index.blurReach
            let areas = [hidden, frame.hidden].compactMap { $0 }.map { frame.document.visualBounds($0) }
                .filter { !$0.isNull }.map { $0.insetBy(dx: -reach - 1, dy: -reach - 1) }
            hidden = frame.hidden
            invalidate(areas)
        }
        if checkAssets {
            shapes?.photos.discardMissing(in: frame.document)
            checkAssets = false
        }
    }

    /// Draws one frame. `seconds` caps the time spent drawing tiles on this thread; what doesn't
    /// fit shows stand-ins and `incomplete` is set, until workers deliver the rest.
    func encode(_ frame: PreviewFrame, into target: MTLTexture, command: MTLCommandBuffer, settled: Bool,
                budget seconds: Double = .infinity) -> Bool {
        os_signpost(.begin, log: Self.log, name: "Preview")
        defer { os_signpost(.end, log: Self.log, name: "Preview") }
        // A blank page only needs a clear pass, and none of the previous page's textures.
        if frame.document.pages[frame.page].rootIDs.isEmpty {
            if !cache.isEmpty || page != nil {
                purge()
                frame.paths.purge()
                page = nil
            }
            scale = frame.pixelsPerPoint
            shownDrag = frame.drag
            return compose([], frame, into: target, command: command, clears: true)
        }
        adopt(frame)
        let level = chooseScale(frame, settled: settled)
        scale = level
        let keys = PreviewTile.covering(frame.bounds, scale: level)
        guard !keys.isEmpty else { return false }
        needed = Set(keys)
        generation &+= 1
        let start = CACurrentMediaTime(), deadline = start + seconds
        for key in keys where cache[key] != nil {
            cache[key]?.lastUse = generation
            stats.hits += 1
        }

        showsLive = false
        // While something is edited live the tiles beneath it can wait.
        var waits = false
        if isLive {
            let wasEdited = edited
            if !frame.dragged.isEmpty {
                adjusted = []
                lastEdit = ([], 0)
            }
            trackEdits(frame)
            let ids = frame.dragged.isEmpty ? adjusted : frame.dragged
            if ids.isEmpty {
                if !current.ids.isEmpty { isFinishing = live != nil }
                if isFinishing, let live { step(frame, live.scene.edited, current.edit) }
                current.ids = []
            } else {
                isFinishing = false
                current = (ids, frame.dragged.isEmpty ? .reshape : frame.edit)
                if wasEdited { awaitRest() }
                step(frame, ids, current.edit)
            }
            if let shown = encodeLive(frame, ids, into: target, command: command) {
                waits = true
                cancelRefresh()
                if shown {
                    stats.submissions += 1
                    showsLive = true
                    incomplete = keys.contains { cache[$0]?.stale ?? true }
                    shownDrag = nil
                    return true
                }
            }
        }
        if isLive, !waits {
            if let current = refresh, current.scale != level || needed.isDisjoint(with: Set(current.waiting.keys).union(current.ready.keys)) {
                cancelRefresh()
            }
            if refresh == nil, keys.contains(where: { cache[$0]?.stale == true }) {
                startRefresh(keys, frame, command, deadline: deadline)
            }
            fill(keys.filter { cache[$0] == nil && refresh?.waiting[$0] == nil && refresh?.ready[$0] == nil }, frame, command, deadline: deadline)
        } else if !isLive {
            for key in keys where cache[key] == nil && CACurrentMediaTime() - start + tileCost <= seconds {
                guard drawNow(key, frame, command) else { purge(); return false }
            }
        }

        var tiles: [(PreviewTile, MTLTexture)] = []
        var missing = false, stale = false
        for key in keys {
            guard let entry = cache[key] else { missing = true; continue }
            if entry.stale { stale = true }
            tiles.append((key, entry.texture))
        }
        if missing {
            let others = standIns(for: frame)
            stale = stale || others.contains { $0.value.stale }
            tiles = others.map { ($0.key, $0.value.texture) } + tiles
        }
        incomplete = missing || stale
        holdingPreviousFrame = stale
        // Over: the last picture of the edit is what the tiles are about to show.
        if incomplete, let live, isFinishing || live.scene.placement(in: frame) != nil, live.scene.room(in: frame) >= 0,
           encodeLive(frame, live.scene.edited, into: target, command: command) == true {
            stats.submissions += 1
            showsLive = true
            shownDrag = nil
            return true
        }
        if !incomplete { isFinishing = false }
        if !stale { shownDrag = frame.drag }
        // Stale tiles are kept for the moment they are looked at, no longer.
        let shown = Set(tiles.map(\.0))
        for (key, entry) in cache where entry.stale && !shown.contains(key) && key.scale != overview { remove(key) }
        trim()
        return compose(tiles, frame, into: target, command: command, clears: missing)
    }

    /// Tiles of other resolutions in view, best last so it ends up on top.
    private func standIns(for frame: PreviewFrame) -> [(key: PreviewTile, value: Entry)] {
        let view = frame.bounds, wanted = frame.pixelsPerPoint
        // Current content beats old, and detail to spare beats too little.
        func quality(_ e: (key: PreviewTile, value: Entry)) -> (Int, CGFloat) {
            let ratio = e.key.scale / wanted
            return (e.value.stale ? 0 : 1, ratio >= 1 ? 1 / ratio : ratio - 2)
        }
        return cache.filter { $0.key.scale != scale && $0.key.rect.intersects(view) }.sorted { quality($0) < quality($1) }
    }

    private func compose(_ tiles: [(PreviewTile, MTLTexture)], _ frame: PreviewFrame, into target: MTLTexture,
                         command: MTLCommandBuffer, clears: Bool) -> Bool {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        // Stand-ins may not cover everything; what nothing covers shows the page background.
        pass.colorAttachments[0].loadAction = clears ? .clear : .dontCare
        let bg = frame.background
        pass.colorAttachments[0].clearColor = MTLClearColorMake(bg.r, bg.g, bg.b, bg.a)
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { purge(); return false }
        encoder.setRenderPipelineState(composite)
        for (key, texture) in tiles {
            let r = key.rect
            let sx = 2 * frame.pixelsPerPoint / CGFloat(target.width)
            let sy = 2 * frame.pixelsPerPoint / CGFloat(target.height)
            var edges = SIMD4<Float>(Float((r.minX - frame.origin.x) * sx - 1), Float(1 - (r.minY - frame.origin.y) * sy),
                                     Float((r.maxX - frame.origin.x) * sx - 1), Float(1 - (r.maxY - frame.origin.y) * sy))
            encoder.setVertexBytes(&edges, length: MemoryLayout.size(ofValue: edges), index: 0)
            encoder.setFragmentTexture(texture, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        encoder.endEncoding()
        stats.submissions += 1
        return true
    }

    static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    struct Vertex { float4 position [[position]]; float2 uv; };
    vertex Vertex tileVertex(uint id [[vertex_id]], constant float4& edges [[buffer(0)]]) {
        float2 t = float2(id & 1, id >> 1);
        float2 uv = (t * \(PreviewTile.side).0 + \(PreviewTile.border).0) / \(PreviewTile.pixels).0;
        return {float4(mix(edges.xy, edges.zw, t), 0, 1), uv};
    }
    fragment float4 tileFragment(Vertex in [[stage_in]], texture2d<float> tile [[texture(0)]]) {
        constexpr sampler linearFilter(filter::linear, address::clamp_to_edge);
        return tile.sample(linearFilter, in.uv);
    }
    """
}
