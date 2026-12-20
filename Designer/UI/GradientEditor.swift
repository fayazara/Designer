import SwiftUI

/// The gradient row of a fill: a ramp preview that opens the stops editor. Opening it also starts
/// canvas editing, so the handles show on the layer (see `CanvasView+Gradient`).
struct GradientFieldRow: View {
    @Bindable var editor: Editor
    let index: Int
    let paint: Paint
    /// Edits stroke `index`'s gradient rather than a fill's (no on-canvas handles).
    var stroke = false
    @State private var presented = false
    @State private var hovering = false

    var body: some View {
        let editing = !stroke && editor.gradientEdit?.fillIndex == index && editor.gradientEdit?.nodeID == editor.selection.first && editor.selection.count == 1
        Button {
            if !stroke { editor.beginGradientEdit(fillIndex: index) }
            presented = true
        } label: {
            HStack(spacing: DS.md) {
                ZStack {
                    Checkerboard()
                    GradientRamp(stops: paint.sortedStops)
                }
                .frame(height: DS.swatch)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity)
            .fieldChrome(hovering: hovering)
            .overlay(RoundedRectangle(cornerRadius: DS.fieldRadius, style: .continuous).strokeBorder(Color.accentColor.opacity(editing ? 0.7 : 0), lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Edit gradient stops")
        .popover(isPresented: $presented, arrowEdge: .leading) {
            GradientStopsEditor(editor: editor, index: index, stroke: stroke)
        }
    }
}

/// A left-to-right ramp of stops.
struct GradientRamp: View {
    let stops: [GradientStop]
    var body: some View {
        LinearGradient(stops: stops.map { .init(color: $0.color.swiftUI, location: min(max($0.position, 0), 1)) },
                       startPoint: .leading, endPoint: .trailing)
    }
}

/// The popover behind a gradient row: a bar of draggable stops, the selected stop's position and
/// colour, and add / remove / reverse.
struct GradientStopsEditor: View {
    @Bindable var editor: Editor
    let index: Int
    var stroke = false
    /// The selected stop of a stroke gradient, which has no canvas edit state.
    @State private var strokeStop = 0
    @State private var dragStop: Int?
    @State private var dragSerial = 0

    private var paint: Paint? {
        _ = editor.contentVersion
        guard editor.selection.count == 1, let n = editor.selectedNodes.first else { return nil }
        if stroke { return n.strokes.indices.contains(index) ? n.strokes[index].paint : nil }
        return n.fills.indices.contains(index) ? n.fills[index] : nil
    }

    private var keyPrefix: String { stroke ? "stroke\(index)" : "fill\(index)" }
    private var currentStop: Int { stroke ? strokeStop : editor.gradientEdit?.stop ?? 0 }
    private func select(_ i: Int) { if stroke { strokeStop = i } else { editor.selectGradientStop(i) } }

    private func apply(_ name: String, key: String = "", _ body: @escaping (inout Paint) -> Void) {
        let i = index, stroke = stroke
        editor.updateSelection(key: key, name: name) { n in
            if stroke {
                guard i < n.strokes.count, n.strokes[i].paint != nil else { return }
                body(&n.strokes[i].paint!)
            } else {
                guard i < n.fills.count else { return }
                body(&n.fills[i])
            }
        }
    }

    var body: some View {
        if let paint, paint.kind.isGradient {
            let stops = paint.sortedStops
            let selected = min(max(currentStop, 0), stops.count - 1)
            VStack(spacing: 0) {
                VStack(spacing: DS.lg) {
                    StopBar(stops: stops, selected: selected,
                            onPress: { x in press(at: x, paint: paint) },
                            onDrag: { x in drag(to: x) },
                            onEnd: { dragStop = nil })
                        .frame(height: 38)
                    HStack(spacing: DS.md) {
                        NumberField(icon: "arrow.left.and.right", value: (stops[selected].position * 100).rounded(), decimals: 0, suffix: "%", range: 0...100) { v in
                            let pos = v / 100
                            setSelected(editor: editor, paint: paint) { p, i in p.moveStop(at: i, to: pos) }
                        }
                        .help("Stop position")
                        CellButton(symbol: "plus", help: "Add stop") { addStop(paint, selected: selected) }
                            .frame(width: 34)
                        CellButton(symbol: "minus", help: "Remove stop") { removeStop(paint, selected: selected) }
                            .frame(width: 34)
                            .disabled(stops.count <= 2)
                            .opacity(stops.count <= 2 ? 0.4 : 1)
                        CellButton(symbol: "arrow.left.arrow.right", help: "Reverse stops") {
                            apply("Reverse Gradient") { $0.reverseStops() }
                            select(stops.count - 1 - selected)
                        }
                        .frame(width: 34)
                    }
                }
                .padding(14)
                ColorPickerView(color: stops[selected].color) { c in
                    let i = selected
                    apply("Gradient Stop Color", key: "\(keyPrefix)stopcolor\(i)") { $0.setStopColor(at: i, c) }
                }
                .id(selected)
            }
            .frame(width: ColorPickerView.width)
        } else {
            Text("No gradient").font(DS.bodyFont).foregroundStyle(DS.secondary).padding(20)
        }
    }

    // MARK: Editing

    /// Applies `edit` to the live paint, then writes the stops back and follows the stop.
    private func setSelected(editor: Editor, paint: Paint, _ edit: @escaping (inout Paint, Int) -> Int) {
        var tmp = paint
        let current = min(max(currentStop, 0), tmp.sortedStops.count - 1)
        let new = edit(&tmp, current)
        let stops = tmp.stops
        apply("Move Gradient Stop", key: "\(keyPrefix)stoppos") { $0.setStops(stops) }
        select(new)
    }

    private func addStop(_ paint: Paint, selected: Int) {
        var tmp = paint
        let s = tmp.sortedStops
        let pos = selected < s.count - 1 ? (s[selected].position + s[selected + 1].position) / 2
            : (s[max(selected - 1, 0)].position + s[selected].position) / 2
        let new = tmp.addStop(at: pos)
        let stops = tmp.stops
        apply("Add Gradient Stop") { $0.setStops(stops) }
        select(new)
    }

    private func removeStop(_ paint: Paint, selected: Int) {
        var tmp = paint
        guard tmp.removeStop(at: selected) else { return }
        let stops = tmp.stops
        apply("Remove Gradient Stop") { $0.setStops(stops) }
        select(min(selected, stops.count - 1))
    }

    /// A press on the bar: take the stop under it, or add one there; either can then be dragged.
    private func press(at fraction: Double, paint: Paint) {
        dragSerial += 1
        let stops = paint.sortedStops
        if let hit = stops.enumerated().min(by: { abs($0.element.position - fraction) < abs($1.element.position - fraction) }),
           abs(hit.element.position - fraction) * StopBar.trackWidth <= 9 {
            dragStop = hit.offset
            select(hit.offset)
        } else {
            var tmp = paint
            let new = tmp.addStop(at: fraction)
            let all = tmp.stops
            apply("Add Gradient Stop") { $0.setStops(all) }
            dragStop = new
            select(new)
        }
    }

    private func drag(to fraction: Double) {
        guard let i = dragStop, let paint else { return }
        var tmp = paint
        let new = tmp.moveStop(at: i, to: fraction)
        let stops = tmp.stops
        apply("Move Gradient Stop", key: "\(keyPrefix)stopdrag\(dragSerial)") { $0.setStops(stops) }
        dragStop = new
        select(new)
    }
}

/// The ramp with a marker under each stop. Pressing empty bar adds a stop; markers drag.
private struct StopBar: View {
    let stops: [GradientStop]
    let selected: Int
    var onPress: (Double) -> Void
    var onDrag: (Double) -> Void
    var onEnd: () -> Void
    @State private var pressed = false

    static let trackWidth: CGFloat = ColorPickerView.width - 28 - 16
    private let inset: CGFloat = 8

    var body: some View {
        ZStack(alignment: .topLeading) {
            ZStack {
                Checkerboard()
                GradientRamp(stops: stops)
            }
            .frame(height: 16)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.primary.opacity(0.10), lineWidth: 1))
            .padding(.horizontal, inset - 2)

            ForEach(Array(stops.enumerated()), id: \.offset) { i, stop in
                Marker(color: stop.color, selected: i == selected)
                    .offset(x: inset + stop.position * Self.trackWidth - 8, y: 20)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { value in
                    let f = min(max((value.location.x - inset) / Self.trackWidth, 0), 1)
                    if !pressed { pressed = true; onPress(f) } else { onDrag(f) }
                }
                .onEnded { _ in pressed = false; onEnd() }
        )
    }

    private struct Marker: View {
        let color: RGBA
        let selected: Bool
        var body: some View {
            ZStack {
                Checkerboard().clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous)).padding(2)
                RoundedRectangle(cornerRadius: 3, style: .continuous).fill(color.swiftUI).padding(2)
            }
            .frame(width: 16, height: 18)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.white))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(selected ? Color.accentColor : Color.black.opacity(0.18), lineWidth: selected ? 2 : 0.75))
            .shadow(color: .black.opacity(0.18), radius: 1.5, y: 0.5)
        }
    }
}
