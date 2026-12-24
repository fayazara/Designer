import AppKit
import QuartzCore

/// Plays session effects as Core Animation transitions.
extension PresentView {
    func apply(_ effects: [PrototypeEffect]) {
        for e in effects { run(e) }
    }

    func finishAnimation() {
        let s = settle
        settle = nil
        s?()
    }

    private func run(_ effect: PrototypeEffect) {
        switch effect {
        case let .transition(_, to, animation, _):
            transition(to: to, animation: animation)
        case let .openOverlay(entry):
            openOverlay(entry)
        case let .closeOverlay(entry, animation):
            closeOverlay(entry, animation: animation)
        case let .swapOverlay(old, new, animation):
            closeOverlay(old, animation: animation)
            openOverlay(new, animation: animation)
        case let .scroll(frame, offset, animation):
            scroll(frame, to: offset, animation: animation)
        case let .openURL(url):
            NSWorkspace.shared.open(url)
        case let .variantChanged(frame, before, animation):
            variantChanged(frame, before: before, animation: animation)
        case .reset:
            cancelAllTimers()
            rebuild()
            hover = []
            scheduleTimers(for: session.current)
            prefetch()
        }
    }

    // MARK: Helpers

    func timing(_ e: TransitionEasing) -> CAMediaTimingFunction {
        switch e {
        case .linear: CAMediaTimingFunction(name: .linear)
        case .easeIn: CAMediaTimingFunction(name: .easeIn)
        case .easeOut: CAMediaTimingFunction(name: .easeOut)
        case .easeInOut: CAMediaTimingFunction(name: .easeInEaseOut)
        // A little overshoot, which is all "spring" needs to read as one.
        case .spring: CAMediaTimingFunction(controlPoints: 0.34, 1.45, 0.64, 1)
        }
    }

    /// Layer-space (y up) offset for a direction, as a multiple of the stage size.
    func offset(_ d: TransitionDirection, _ factor: CGFloat) -> CGPoint {
        let v = d.vector
        return CGPoint(x: v.dx * stageSize.width * factor, y: -v.dy * stageSize.height * factor)
    }

    func animate(_ layer: CALayer, _ keyPath: String, from: Any, to: Any, _ a: TransitionAnimation) {
        let b = CABasicAnimation(keyPath: keyPath)
        b.fromValue = from
        b.toValue = to
        b.duration = a.seconds
        b.timingFunction = timing(a.easing)
        b.fillMode = .both
        layer.add(b, forKey: keyPath)
    }

    /// Slides `layer` (whose model position is its resting place) from `rest + from` to `rest + to`.
    func slide(_ layer: CALayer, from: CGPoint, to: CGPoint, _ a: TransitionAnimation) {
        let rest = layer.position
        animate(layer, "position", from: NSValue(point: CGPoint(x: rest.x + from.x, y: rest.y + from.y)),
                to: NSValue(point: CGPoint(x: rest.x + to.x, y: rest.y + to.y)), a)
    }

    func fade(_ layer: CALayer, from: Float, to: Float, _ a: TransitionAnimation) {
        layer.opacity = to
        animate(layer, "opacity", from: from, to: to, a)
    }

    /// Runs `body` (which adds animations) and calls `cleanup` once, when they finish or when
    /// the next change cuts them short.
    func play(layers: [CALayer], _ a: TransitionAnimation, body: () -> Void, cleanup: @escaping () -> Void) {
        finishAnimation()
        var done = false
        let finish: () -> Void = { [weak self] in
            guard !done else { return }
            done = true
            self?.settle = nil
            self?.noActions {
                for l in layers { l.removeAllAnimations() }
                cleanup()
            }
        }
        settle = finish
        CATransaction.begin()
        CATransaction.setCompletionBlock { MainActor.assumeIsolated { finish() } }
        body()
        CATransaction.commit()
    }

    // MARK: Frames

    private func transition(to: UUID, animation a: TransitionAnimation) {
        finishAnimation()
        cancelAllTimers()
        guard let old = currentScreen else { rebuild(); return }
        let fromDoc = session.doc
        let oldSize = old.size
        for o in overlays { o.dim.removeFromSuperlayer(); o.screen.root.removeFromSuperlayer() }
        overlays = []
        hover = []

        layoutStage()
        let new = makeScreen(to, pixelScale: pixelScale(for: stageSize), offset: .zero)
        new.root.frame = caRect(CGRect(origin: .zero, size: new.size))
        old.root.frame = caRect(CGRect(origin: .zero, size: oldSize))
        currentScreen = new
        onTitle?(session.doc.nodes[to]?.name ?? "Present")
        defer { scheduleTimers(for: to); prefetch() }

        if a.kind == .instant || a.seconds <= 0 {
            noActions { old.root.removeFromSuperlayer(); stage.addSublayer(new.root) }
            return
        }
        switch a.kind {
        case .smartAnimate:
            if smartReplace(old: old, new: new, fromDoc: fromDoc, fromFrame: old.frame, toFrame: to, in: stage, rect: CGRect(origin: .zero, size: stageSize), a) { return }
            fallthrough
        case .dissolve:
            crossfade(old: old, new: new, in: stage, a)
        case .moveIn:
            stage.addSublayer(new.root)
            play(layers: [old.root, new.root], a, body: { slide(new.root, from: offset(a.direction, 1), to: .zero, a) },
                 cleanup: { old.root.removeFromSuperlayer() })
        case .moveOut:
            stage.insertSublayer(new.root, below: old.root)
            play(layers: [old.root, new.root], a, body: { slide(old.root, from: .zero, to: offset(a.direction, 1), a) },
                 cleanup: { old.root.removeFromSuperlayer() })
        case .push:
            stage.addSublayer(new.root)
            let away = offset(a.direction, -1)
            play(layers: [old.root, new.root], a, body: {
                slide(new.root, from: offset(a.direction, 1), to: .zero, a)
                slide(old.root, from: .zero, to: away, a)
            }, cleanup: { old.root.removeFromSuperlayer() })
        case .slideIn:
            stage.addSublayer(new.root)
            let away = offset(a.direction, -0.3)
            play(layers: [old.root, new.root], a, body: {
                slide(new.root, from: offset(a.direction, 1), to: .zero, a)
                slide(old.root, from: .zero, to: away, a)
            }, cleanup: { old.root.removeFromSuperlayer() })
        case .slideOut:
            stage.insertSublayer(new.root, below: old.root)
            let behind = offset(a.direction, -0.3)
            play(layers: [old.root, new.root], a, body: {
                slide(old.root, from: .zero, to: offset(a.direction, 1), a)
                slide(new.root, from: behind, to: .zero, a)
            }, cleanup: { old.root.removeFromSuperlayer() })
        case .instant:
            break
        }
    }

    /// `new` fades in over `old`, which stays opaque underneath so identical pixels never dip.
    private func crossfade(old: ScreenLayer, new: ScreenLayer, in parent: CALayer, _ a: TransitionAnimation) {
        parent.addSublayer(new.root)
        new.root.opacity = 1
        play(layers: [old.root, new.root], a, body: { animate(new.root, "opacity", from: Float(0), to: Float(1), a) },
             cleanup: { old.root.removeFromSuperlayer() })
    }

    // MARK: Overlays

    func openOverlay(_ entry: OverlayEntry, animation: TransitionAnimation? = nil) {
        finishAnimation()
        let a = animation ?? entry.animation
        let overlay = addOverlay(entry, animated: true)
        scheduleTimers(for: entry.frame)
        prefetch()
        guard a.kind != .instant, a.seconds > 0 else { return }
        let dim = overlay.dim.opacity
        let root = overlay.screen.root
        play(layers: [root, overlay.dim], a, body: {
            fade(overlay.dim, from: 0, to: dim, a)
            switch a.kind {
            case .moveIn, .slideIn, .push: slide(root, from: offset(a.direction, 1), to: .zero, a)
            default: fade(root, from: 0, to: 1, a)
            }
        }, cleanup: {})
    }

    private func closeOverlay(_ entry: OverlayEntry, animation a: TransitionAnimation) {
        finishAnimation()
        cancelTimers(for: entry.frame)
        guard let idx = overlays.lastIndex(where: { $0.entry.frame == entry.frame }) else { return }
        let overlay = overlays.remove(at: idx)
        hover = []
        let root = overlay.screen.root
        let remove = { overlay.dim.removeFromSuperlayer(); root.removeFromSuperlayer() }
        guard a.kind != .instant, a.seconds > 0 else { noActions(remove); return }
        play(layers: [root, overlay.dim], a, body: {
            fade(overlay.dim, from: overlay.dim.opacity, to: 0, a)
            switch a.kind {
            case .moveIn, .moveOut, .slideIn, .slideOut, .push:
                let rest = root.position
                let away = offset(a.direction, 1)
                animate(root, "position", from: NSValue(point: rest), to: NSValue(point: CGPoint(x: rest.x + away.x, y: rest.y + away.y)), a)
                root.position = CGPoint(x: rest.x + away.x, y: rest.y + away.y)
            default: fade(root, from: 1, to: 0, a)
            }
        }, cleanup: remove)
    }

    // MARK: Scrolling

    private func scroll(_ frame: UUID, to offset: CGPoint, animation a: TransitionAnimation) {
        guard let screen = screen(for: frame), let content = screen.content else { return }
        let from = content.position
        noActions { screen.place(offset: offset) }
        guard a.kind != .instant, a.seconds > 0 else { return }
        let to = content.position
        finishAnimation()
        animate(content, "position", from: NSValue(point: from), to: NSValue(point: to), a)
    }

    // MARK: Variants

    private func variantChanged(_ frame: UUID, before: DesignDocument, animation a: TransitionAnimation) {
        finishAnimation()
        guard let old = screen(for: frame) else { return }
        let rect = old.root.frame
        let new = makeScreen(frame, pixelScale: pixelScale(for: stageSize))
        new.root.frame = rect
        let parent = old.root.superlayer ?? stage
        if currentScreen === old { currentScreen = new }
        else if let i = overlays.firstIndex(where: { $0.screen === old }) { overlays[i].screen = new }

        let instant = a.kind == .instant || a.seconds <= 0
        if instant {
            noActions { parent.insertSublayer(new.root, above: old.root); old.root.removeFromSuperlayer() }
            return
        }
        if a.kind == .smartAnimate {
            let design = CGRect(x: rect.minX, y: stageSize.height - rect.maxY, width: rect.width, height: rect.height)
            if smartReplace(old: old, new: new, fromDoc: before, fromFrame: frame, toFrame: frame, in: parent, rect: design, a) { return }
        }
        crossfade(old: old, new: new, in: parent, a)
    }

    // MARK: Smart animate

    /// Does `a` look different from `b` apart from where it is and how big?
    private func appearanceDiffers(_ a: Node, _ b: Node) -> Bool {
        var x = a
        x.id = b.id; x.parentID = b.parentID; x.childIDs = b.childIDs; x.sourceID = b.sourceID; x.name = b.name
        x.x = b.x; x.y = b.y; x.width = b.width; x.height = b.height; x.rotation = b.rotation; x.opacity = b.opacity
        x.interactions = b.interactions; x.overrides = b.overrides; x.syncedMainSize = b.syncedMainSize; x.componentScale = b.componentScale
        return x != b
    }

    private func moved(_ a: Node, _ b: Node) -> Bool { SmartAnimate.State(a) != SmartAnimate.State(b) || appearanceDiffers(a, b) }

    /// Plays a smart animate from the frame in `fromDoc` to the one in the session's document,
    /// replacing `old` with `new` inside `parent` where the frame occupies `rect` (design space,
    /// y down). Only layers that changed get their own animated layers; everything else is part
    /// of one image per side. False when there is too much to animate (the caller dissolves).
    private func smartReplace(old: ScreenLayer, new: ScreenLayer, fromDoc: DesignDocument, fromFrame: UUID, toFrame: UUID,
                              in parent: CALayer, rect: CGRect, _ a: TransitionAnimation) -> Bool {
        let toDoc = session.doc
        guard let fromRoot = fromDoc.nodes[fromFrame], let toRoot = toDoc.nodes[toFrame] else { return false }
        let match = SmartAnimate.match(fromDoc: fromDoc, from: fromFrame, toDoc: toDoc, to: toFrame)
        let changed = match.pairs.filter { p in
            guard let f = fromDoc.nodes[p.from], let t = toDoc.nodes[p.to] else { return false }
            return moved(f, t)
        }
        guard changed.count <= 80 else { return false }

        let scale = pixelScale(for: stageSize)
        let H = rect.height
        func layerFrame(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: H - r.maxY, width: r.width, height: r.height) }
        let container = CALayer()
        container.anchorPoint = .zero
        container.frame = CGRect(x: rect.minX, y: stageSize.height - rect.maxY, width: rect.width, height: rect.height)
        container.masksToBounds = true
        container.cornerRadius = CGFloat(toRoot.cornerRadius)

        func image(_ layer: CALayer, _ img: CGImage?, _ frame: CGRect) {
            layer.anchorPoint = .zero
            layer.frame = frame
            layer.contents = img
            layer.contentsGravity = .resize
            container.addSublayer(layer)
        }
        let removed = Set(match.removed), added = Set(match.added)
        let movedFrom = Set(changed.map(\.from)), movedTo = Set(changed.map(\.to))

        let fromBaseL = CALayer(), toBaseL = CALayer(), fromGoneL = CALayer(), toNewL = CALayer()
        image(fromBaseL, PresentRenderer.frameImage(fromDoc, frame: fromFrame, scale: scale, hiding: movedFrom.union(removed)),
              layerFrame(CGRect(origin: .zero, size: fromRoot.aabb.size)))
        image(toBaseL, PresentRenderer.frameImage(toDoc, frame: toFrame, scale: scale, hiding: movedTo.union(added)),
              layerFrame(CGRect(origin: .zero, size: toRoot.aabb.size)))
        if !removed.isEmpty {
            image(fromGoneL, PresentRenderer.frameImage(fromDoc, frame: fromFrame, scale: scale,
                                                       hiding: PresentRenderer.everything(under: fromFrame, in: fromDoc, except: removed)),
                  layerFrame(CGRect(origin: .zero, size: fromRoot.aabb.size)))
        }
        if !added.isEmpty {
            image(toNewL, PresentRenderer.frameImage(toDoc, frame: toFrame, scale: scale,
                                                     hiding: PresentRenderer.everything(under: toFrame, in: toDoc, except: added)),
                  layerFrame(CGRect(origin: .zero, size: toRoot.aabb.size)))
        }

        // One animated layer (or two, when the look changes too) per layer that changed.
        struct Moving { var from: CALayer; var to: CALayer?; var s0: SmartAnimate.State; var s1: SmartAnimate.State; var m0: CGFloat; var m1: CGFloat }
        var moving: [Moving] = []
        for p in changed {
            guard let f = fromDoc.nodes[p.from], let t = toDoc.nodes[p.to],
                  let a0 = PresentRenderer.nodeImage(fromDoc, node: p.from, scale: scale) else { continue }
            let s0 = SmartAnimate.State(f), s1 = SmartAnimate.State(t)
            let fromL = CALayer()
            fromL.contents = a0.image
            fromL.contentsGravity = .resize
            var toL: CALayer?
            var m1 = a0.margin
            if appearanceDiffers(f, t), let a1 = PresentRenderer.nodeImage(toDoc, node: p.to, scale: scale) {
                let l = CALayer()
                l.contents = a1.image
                l.contentsGravity = .resize
                toL = l
                m1 = a1.margin
            }
            moving.append(Moving(from: fromL, to: toL, s0: s0, s1: s1, m0: a0.margin, m1: m1))
        }

        // Starting state, centred where each layer sits in its own frame.
        func centre(_ s: SmartAnimate.State, _ root: Node) -> CGPoint { CGPoint(x: s.center.x - root.x, y: H - (s.center.y - root.y)) }
        func box(_ s: SmartAnimate.State, _ m: CGFloat) -> CGRect { CGRect(x: 0, y: 0, width: s.size.width + m * 2, height: s.size.height + m * 2) }
        for m in moving {
            for l in [m.from, m.to].compactMap({ $0 }) {
                l.bounds = box(m.s0, m.m0)
                l.position = centre(m.s0, fromRoot)
                l.setAffineTransform(CGAffineTransform(rotationAngle: -radians(m.s0.rotation)))
                container.addSublayer(l)
            }
        }

        // Swap in: the container shows the animation while `new` waits underneath, hidden.
        new.root.isHidden = true
        noActions {
            parent.insertSublayer(new.root, above: old.root)
            old.root.isHidden = true
            parent.insertSublayer(container, above: new.root)
        }
        var layers: [CALayer] = [container, fromBaseL, toBaseL, fromGoneL, toNewL]
        for m in moving { layers.append(m.from); if let t = m.to { layers.append(t) } }
        play(layers: layers, a, body: {
            animate(toBaseL, "opacity", from: Float(0), to: Float(1), a)
            if !removed.isEmpty { fade(fromGoneL, from: 1, to: 0, a) }
            if !added.isEmpty { animate(toNewL, "opacity", from: Float(0), to: Float(1), a) }
            for m in moving {
                let end = centre(m.s1, toRoot)
                let r0 = -radians(m.s0.rotation), r1 = r0 + -radians(shortestTurn(m.s0.rotation, m.s1.rotation))
                for (l, startAlpha, endAlpha) in [(m.from, Float(m.s0.opacity), m.to == nil ? Float(m.s1.opacity) : Float(m.s1.opacity)), (m.to, Float(0), Float(m.s1.opacity))] {
                    guard let l else { continue }
                    let b0 = box(m.s0, m.m0), b1 = box(m.s1, m.m1)
                    l.opacity = endAlpha
                    animate(l, "opacity", from: startAlpha, to: endAlpha, a)
                    l.position = end
                    animate(l, "position", from: NSValue(point: centre(m.s0, fromRoot)), to: NSValue(point: end), a)
                    l.bounds = b1
                    animate(l, "bounds", from: NSValue(rect: b0), to: NSValue(rect: b1), a)
                    l.setAffineTransform(CGAffineTransform(rotationAngle: r1))
                    animate(l, "transform.rotation.z", from: r0, to: r1, a)
                }
            }
        }, cleanup: {
            container.removeFromSuperlayer()
            old.root.removeFromSuperlayer()
            new.root.isHidden = false
        })
        return true
    }

    private func shortestTurn(_ a: Double, _ b: Double) -> Double {
        var d = (b - a).truncatingRemainder(dividingBy: 360)
        if d > 180 { d -= 360 } else if d < -180 { d += 360 }
        return d
    }
}
