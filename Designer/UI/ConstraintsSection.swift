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
                    .frame(width: 64, height: 64)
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

/// A frame outline with a layer inside it. Bars run from the layer to the frame's edges; lit
/// bars are the active constraints. Clicking a bar toggles that edge (both lit is Left & Right);
/// the lines through the layer pick Center, and Scale lights both of them dashed.
struct ConstraintWidget: View {
    var horizontal: ConstraintKind?
    var vertical: ConstraintKind?
    var onSelect: (Axis, ConstraintKind) -> Void

    private let inner: CGFloat = 26
    private let thickness: CGFloat = 2

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let box = CGRect(x: (size.width - inner) / 2, y: (size.height - inner) / 2, width: inner, height: inner)
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(DS.fieldFill)
                RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(DS.hairline, lineWidth: 1)
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .strokeBorder(Color.secondary.opacity(0.7), lineWidth: 1)
                    .frame(width: inner, height: inner)

                // Left, right, top, bottom: from the layer out to the frame.
                bar(CGRect(x: 4, y: size.height / 2 - thickness / 2, width: box.minX - 4, height: thickness),
                    lit: horizontal == .start || horizontal == .both, help: "Left") { toggle(.horizontal, .start) }
                bar(CGRect(x: box.maxX, y: size.height / 2 - thickness / 2, width: size.width - box.maxX - 4, height: thickness),
                    lit: horizontal == .end || horizontal == .both, help: "Right") { toggle(.horizontal, .end) }
                bar(CGRect(x: size.width / 2 - thickness / 2, y: 4, width: thickness, height: box.minY - 4),
                    lit: vertical == .start || vertical == .both, help: "Top") { toggle(.vertical, .start) }
                bar(CGRect(x: size.width / 2 - thickness / 2, y: box.maxY, width: thickness, height: size.height - box.maxY - 4),
                    lit: vertical == .end || vertical == .both, help: "Bottom") { toggle(.vertical, .end) }

                // Through the layer: a vertical line centres it horizontally, a horizontal line vertically.
                bar(CGRect(x: size.width / 2 - thickness / 2, y: box.minY + 4, width: thickness, height: inner - 8),
                    lit: horizontal == .center || horizontal == .scale, dashed: horizontal == .scale,
                    help: "Center horizontally") { onSelect(.horizontal, .center) }
                bar(CGRect(x: box.minX + 4, y: size.height / 2 - thickness / 2, width: inner - 8, height: thickness),
                    lit: vertical == .center || vertical == .scale, dashed: vertical == .scale,
                    help: "Center vertically") { onSelect(.vertical, .center) }
            }
        }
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

    private func bar(_ r: CGRect, lit: Bool, dashed: Bool = false, help: String, action: @escaping () -> Void) -> some View {
        ConstraintBar(lit: lit, dashed: dashed, rect: r, help: help, action: action)
    }
}

private struct ConstraintBar: View {
    let lit: Bool
    let dashed: Bool
    let rect: CGRect
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let vertical = rect.height > rect.width
        // The hit area is wider than the line you see.
        let hit = CGSize(width: vertical ? max(rect.width, 14) : rect.width, height: vertical ? rect.height : max(rect.height, 14))
        Button(action: action) {
            ZStack {
                if dashed && lit {
                    Rectangle().stroke(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, dash: [2, 2]))
                        .frame(width: vertical ? 0 : rect.width, height: vertical ? rect.height : 0)
                } else {
                    Capsule().fill(lit ? Color.accentColor : hovering ? Color.secondary : Color.secondary.opacity(0.28))
                        .frame(width: rect.width, height: rect.height)
                }
            }
            .frame(width: hit.width, height: hit.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .position(x: rect.midX, y: rect.midY)
    }
}
