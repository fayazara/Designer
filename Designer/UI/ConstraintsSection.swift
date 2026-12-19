import SwiftUI

/// Constraints of layers inside a frame: the classic square widget (click a bar to pin that
/// edge, or the inner line to centre) and a menu per axis for the rest, including Scale.
struct ConstraintsSection: View {
    @Bindable var editor: Editor
    let nodes: [Node]

    var body: some View {
        let h = common(nodes) { $0.resolvedConstraints.horizontal }
        let v = common(nodes) { $0.resolvedConstraints.vertical }
        InspectorSection("Constraints") {
            HStack(alignment: .center, spacing: DS.md) {
                ConstraintWidget(horizontal: h, vertical: v) { axis, kind in editor.setConstraint(axis, kind) }
                    .frame(width: 76, height: 76)
                VStack(spacing: DS.rowGap) {
                    FieldMenu(title: h?.title(.horizontal) ?? "Mixed", icon: "arrow.left.and.right",
                              options: ConstraintKind.allCases.map { ($0, $0.title(.horizontal)) }, selection: h) {
                        editor.setConstraint(.horizontal, $0)
                    }
                    .help("Horizontal constraint")
                    FieldMenu(title: v?.title(.vertical) ?? "Mixed", icon: "arrow.up.and.down",
                              options: ConstraintKind.allCases.map { ($0, $0.title(.vertical)) }, selection: v) {
                        editor.setConstraint(.vertical, $0)
                    }
                    .help("Vertical constraint")
                }
            }
        }
    }
}

/// Sketch's resizing control: the frame drawn as four rounded corner brackets, a short tick
/// across the middle of each side, and the layer as a filled square in the centre.
/// - A tick pins that edge; both ticks on an axis is Left & Right / Top & Bottom.
/// - A corner lights when both of its edges are pinned, and clicking it pins exactly those two.
/// - The lines inside the layer centre it; Scale draws them dashed.
struct ConstraintWidget: View {
    var horizontal: ConstraintKind?
    var vertical: ConstraintKind?
    var onSelect: (Axis, ConstraintKind) -> Void

    /// Inset of the frame outline from the tile's edge.
    private let inset: CGFloat = 12
    /// Corner radius of the brackets.
    private let radius: CGFloat = 9
    /// Length of a side tick.
    private let tick: CGFloat = 13
    /// Side of the layer square.
    private let layer: CGFloat = 22

    var body: some View {
        GeometryReader { geo in
            let s = geo.size
            let f = CGRect(x: inset, y: inset, width: s.width - 2 * inset, height: s.height - 2 * inset)
            // Brackets stop short of the ticks, leaving a gap on each side.
            let arm = f.width / 2 - 7
            ZStack {
                RoundedRectangle(cornerRadius: s.width * 0.24, style: .continuous).fill(DS.fieldFill)

                corner(in: f, h: .start, v: .start, arm: arm)
                corner(in: f, h: .end, v: .start, arm: arm)
                corner(in: f, h: .end, v: .end, arm: arm)
                corner(in: f, h: .start, v: .end, arm: arm)

                // Ticks cross the outline at each side's midpoint.
                ConstraintStroke(lit: pinned(horizontal, .start), width: 2.5, help: "Left") { toggle(.horizontal, .start) }
                    .line(from: CGPoint(x: f.minX - tick / 2, y: f.midY), to: CGPoint(x: f.minX + tick / 2, y: f.midY))
                ConstraintStroke(lit: pinned(horizontal, .end), width: 2.5, help: "Right") { toggle(.horizontal, .end) }
                    .line(from: CGPoint(x: f.maxX - tick / 2, y: f.midY), to: CGPoint(x: f.maxX + tick / 2, y: f.midY))
                ConstraintStroke(lit: pinned(vertical, .start), width: 2.5, help: "Top") { toggle(.vertical, .start) }
                    .line(from: CGPoint(x: f.midX, y: f.minY - tick / 2), to: CGPoint(x: f.midX, y: f.minY + tick / 2))
                ConstraintStroke(lit: pinned(vertical, .end), width: 2.5, help: "Bottom") { toggle(.vertical, .end) }
                    .line(from: CGPoint(x: f.midX, y: f.maxY - tick / 2), to: CGPoint(x: f.midX, y: f.maxY + tick / 2))

                // The layer: a filled square, its centring lines drawn in it.
                let centred = horizontal == .center || horizontal == .scale || vertical == .center || vertical == .scale
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(centred ? Color.accentColor : Color(nsColor: .secondaryLabelColor).opacity(0.55))
                    .frame(width: layer, height: layer)
                    .position(x: f.midX, y: f.midY)
                    .allowsHitTesting(false)
                let half = layer / 2 - 6
                ConstraintStroke(lit: horizontal == .center || horizontal == .scale, dashed: horizontal == .scale, width: 2,
                                 idle: .white.opacity(0.45), litColor: .white, help: "Center horizontally") { onSelect(.horizontal, .center) }
                    .line(from: CGPoint(x: f.midX, y: f.midY - half), to: CGPoint(x: f.midX, y: f.midY + half))
                ConstraintStroke(lit: vertical == .center || vertical == .scale, dashed: vertical == .scale, width: 2,
                                 idle: .white.opacity(0.45), litColor: .white, help: "Center vertically") { onSelect(.vertical, .center) }
                    .line(from: CGPoint(x: f.midX - half, y: f.midY), to: CGPoint(x: f.midX + half, y: f.midY))
            }
        }
    }

    private func pinned(_ kind: ConstraintKind?, _ edge: ConstraintKind) -> Bool {
        kind == edge || kind == .both
    }

    private func corner(in f: CGRect, h: ConstraintKind, v: ConstraintKind, arm: CGFloat) -> some View {
        let lit = pinned(horizontal, h) && pinned(vertical, v)
        let c = CGPoint(x: h == .start ? f.minX : f.maxX, y: v == .start ? f.minY : f.maxY)
        let name = "\(v == .start ? "top" : "bottom") \(h == .start ? "left" : "right")"
        return ConstraintStroke(lit: lit, width: 2.5, help: "Pin \(name)") {
            onSelect(.horizontal, h)
            onSelect(.vertical, v)
        }
        .bracket(corner: c, dx: h == .start ? 1 : -1, dy: v == .start ? 1 : -1, arm: arm, radius: radius)
    }

    /// Toggling an edge: from a lone edge to both, from both to the other edge. The last lit edge
    /// stays; from Center or Scale the clicked edge replaces them.
    private func toggle(_ axis: Axis, _ edge: ConstraintKind) {
        let current = axis == .horizontal ? horizontal : vertical
        let other: ConstraintKind = edge == .start ? .end : .start
        switch current {
        case edge: return
        case .both: onSelect(axis, other)
        case other: onSelect(axis, .both)
        default: onSelect(axis, edge)
        }
    }
}

/// One clickable stroke of the widget: a line or a corner bracket. Idle strokes are faint, hover
/// darkens them, lit ones take the accent colour.
private struct ConstraintStroke: View {
    let lit: Bool
    var dashed = false
    var width: CGFloat = 2
    var idle: Color = Color.secondary.opacity(0.3)
    var litColor: Color = .accentColor
    let help: String
    let action: () -> Void
    @State private var hovering = false

    private enum Geometry {
        case line(CGPoint, CGPoint)
        case bracket(corner: CGPoint, dx: CGFloat, dy: CGFloat, arm: CGFloat, radius: CGFloat)
    }
    private var geometry: Geometry = .line(.zero, .zero)

    init(lit: Bool, dashed: Bool = false, width: CGFloat = 2, idle: Color = Color.secondary.opacity(0.3),
         litColor: Color = .accentColor, help: String, action: @escaping () -> Void) {
        self.lit = lit; self.dashed = dashed; self.width = width; self.idle = idle; self.litColor = litColor
        self.help = help; self.action = action
    }

    func line(from a: CGPoint, to b: CGPoint) -> Self {
        var copy = self
        copy.geometry = .line(a, b)
        return copy
    }

    func bracket(corner: CGPoint, dx: CGFloat, dy: CGFloat, arm: CGFloat, radius: CGFloat) -> Self {
        var copy = self
        copy.geometry = .bracket(corner: corner, dx: dx, dy: dy, arm: arm, radius: radius)
        return copy
    }

    private var path: Path {
        Path { p in
            switch geometry {
            case let .line(a, b):
                p.move(to: a); p.addLine(to: b)
            case let .bracket(c, dx, dy, arm, r):
                p.move(to: CGPoint(x: c.x, y: c.y + dy * arm))
                p.addArc(tangent1End: c, tangent2End: CGPoint(x: c.x + dx * arm, y: c.y), radius: r)
                p.addLine(to: CGPoint(x: c.x + dx * arm, y: c.y))
            }
        }
    }

    var body: some View {
        let color: Color = lit ? litColor : hovering ? Color.secondary.opacity(0.75) : idle
        let style = StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round, dash: dashed && lit ? [2, 2.5] : [])
        let hit = path.strokedPath(StrokeStyle(lineWidth: 12, lineCap: .round))
        path.stroke(color, style: style)
            .contentShape(hit)
            .onTapGesture(perform: action)
            .onHover { hovering = $0 }
            .help(help)
            .accessibilityElement()
            .accessibilityLabel(help)
            .accessibilityAddTraits(lit ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { action() }
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}
