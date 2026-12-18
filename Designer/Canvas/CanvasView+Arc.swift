import AppKit

/// The three arc handles on a selected ellipse, Figma-style: drag the end of the arc to set its
/// sweep, the start to move where it begins, and the centre point outward to open a hole.
enum ArcHandle: Equatable {
    case start, sweep, ratio
}

struct ArcDragState {
    var nodeID: UUID
    var handle: ArcHandle
    var original: EllipseArc
    /// The sweep from the previous drag step, so the end handle can't jump across the start.
    var lastSweep: Double
}

extension CanvasView {
    /// A lone, unlocked ellipse big enough on screen to fit the handles.
    var singleEllipse: Node? {
        guard editor.tool == .move, editor.editingPathID == nil, editor.selection.count == 1,
              let id = editor.selection.first, let n = editor.document.nodes[id],
              n.kind == .ellipse, !n.isLocked, min(n.width, n.height) / 2 * zoom > 24 else { return nil }
        return n
    }

    /// Screen position of a point on the ellipse at angle `t`, scaled by `k` from the centre.
    private func arcPoint(_ n: Node, angle t: CGFloat, k: CGFloat) -> CGPoint {
        let local = CGPoint(x: n.width / 2 * (1 + k * cos(t)), y: n.height / 2 * (1 + k * sin(t)))
        return editor.camera.toScreen(local.applying(n.transform))
    }

    /// The angle of a page point around the ellipse's centre, in its unit-circle space.
    private func arcUnit(_ n: Node, page: CGPoint) -> CGPoint {
        let local = page.applying(n.transform.inverted())
        return CGPoint(x: (local.x - n.width / 2) / max(n.width / 2, 0.0001),
                       y: (local.y - n.height / 2) / max(n.height / 2, 0.0001))
    }

    func arcHandles(_ n: Node) -> [(ArcHandle, CGPoint)] {
        let arc = n.arc ?? EllipseArc()
        let a0 = radians(arc.start), sweep = CGFloat(arc.sweep) * 2 * .pi
        // Sit just inside the outline so the edge stays free for resizing.
        let edge = max(0.45, 1 - 12 / (min(n.width, n.height) / 2 * zoom))
        var handles: [(ArcHandle, CGPoint)] = [
            (.ratio, arcPoint(n, angle: a0 + sweep / 2, k: CGFloat(arc.ratio))),
            (.sweep, arcPoint(n, angle: a0 + sweep, k: edge)),
        ]
        if arc.sweep < 0.9999 { handles.append((.start, arcPoint(n, angle: a0, k: edge))) }
        return handles
    }

    func arcHandleHit(_ screen: CGPoint) -> ArcHandle? {
        guard let n = singleEllipse else { return nil }
        return arcHandles(n).first { $0.1.distance(to: screen) < 7 }?.0
    }

    func beginArcDrag(_ handle: ArcHandle) -> Bool {
        guard let n = singleEllipse else { return false }
        editor.beginGesture()
        let arc = n.arc ?? EllipseArc()
        gesture = .arc(.init(nodeID: n.id, handle: handle, original: arc, lastSweep: arc.sweep))
        arcLabel(handle, arc)
        return true
    }

    func updateArcDrag(_ st: inout ArcDragState, page: CGPoint, shift: Bool) {
        guard let n = editor.document.nodes[st.nodeID] else { return }
        let u = arcUnit(n, page: page)
        var t = atan2(u.y, u.x)
        if shift { t = (t / (.pi / 12)).rounded() * (.pi / 12) }
        var arc = st.original

        /// A fraction of a turn, continued from the previous step and kept within 0…1.
        func continuous(_ raw: Double) -> Double {
            var f = raw.truncatingRemainder(dividingBy: 1)
            if f < 0 { f += 1 }
            let best = [f - 1, f, f + 1].min { abs($0 - st.lastSweep) < abs($1 - st.lastSweep) } ?? f
            return clamp(best, 0.001, 1)
        }

        switch st.handle {
        case .sweep:
            arc.sweep = continuous(Double(t - radians(arc.start)) / (2 * .pi))
        case .start:
            let end = radians(st.original.start) + CGFloat(st.original.sweep) * 2 * .pi
            arc.sweep = continuous(Double(end - t) / (2 * .pi))
            arc.start = normalizeDegrees(degrees(t))
        case .ratio:
            let mid = radians(arc.start) + CGFloat(arc.sweep) * .pi
            var r = Double(u.x * cos(mid) + u.y * sin(mid))
            if shift { r = (r * 20).rounded() / 20 }
            arc.ratio = clamp(r, 0, 0.99)
        }
        st.lastSweep = arc.sweep
        let id = st.nodeID
        let stored: EllipseArc? = arc.isFullEllipse && arc.start == 0 ? nil : arc
        editor.updateInGesture(affecting: [id]) { doc in doc.nodes[id]?.arc = stored }
        arcLabel(st.handle, arc)
    }

    private func arcLabel(_ handle: ArcHandle, _ arc: EllipseArc) {
        switch handle {
        case .sweep: rotationLabel = "Sweep \(formatNumber(arc.sweep * 100, decimals: 1))%"
        case .start: rotationLabel = "Start \(formatNumber(arc.start, decimals: 1))°"
        case .ratio: rotationLabel = "Ratio \(formatNumber(arc.ratio * 100, decimals: 1))%"
        }
    }

    func drawArcHandles(_ ctx: CGContext) {
        guard let n = singleEllipse else { return }
        let active: ArcHandle? = { if case let .arc(st) = gesture { return st.handle }; return nil }()
        for (handle, p) in arcHandles(n) {
            let r: CGFloat = handle == active ? 5 : 4
            let rect = CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)
            ctx.setShadow(offset: CGSize(width: 0, height: -0.5), blur: 2, color: CGColor(gray: 0, alpha: 0.25))
            ctx.setFillColor(handle == active ? accent : .white)
            ctx.fillEllipse(in: rect)
            ctx.setShadow(offset: .zero, blur: 0, color: nil)
            ctx.setStrokeColor(accent)
            ctx.setLineWidth(1.25)
            ctx.strokeEllipse(in: rect)
        }
    }
}
