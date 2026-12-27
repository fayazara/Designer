import SwiftUI

// What the agent sheets (draft review, stress test, variables) and comments are built from, in the
// look of the export sheet: a quiet title, rounded stages with a hairline, no rules between parts.

/// Title and a line about it, with room for something before and after.
struct SheetHeader<Leading: View, Trailing: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder var leading: () -> Leading
    @ViewBuilder var trailing: () -> Trailing

    init(_ title: String, subtitle: String? = nil, @ViewBuilder leading: @escaping () -> Leading = { EmptyView() }, @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }) {
        self.title = title
        self.subtitle = subtitle
        self.leading = leading
        self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: DS.lg) {
            leading()
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                if let subtitle {
                    Text(subtitle).font(DS.bodyFont).foregroundStyle(DS.secondary).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: DS.xl)
            trailing()
        }
        .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 14)
    }
}

extension View {
    /// The rounded tray lists sit in beside a stage.
    func sheetTray() -> some View {
        background(RoundedRectangle(cornerRadius: DS.radiusLG, style: .continuous).fill(DS.fieldFill))
    }

    func rowFill(selected: Bool = false, hovering: Bool) -> some View {
        background(RoundedRectangle(cornerRadius: DS.radiusMD, style: .continuous)
            .fill(selected ? Color.accentColor.opacity(0.14) : hovering ? Color.primary.opacity(0.04) : .clear))
    }
}

/// Who said something: an agent's logo, or a person.
struct Avatar: View {
    let agent: String?
    var size: CGFloat = 22

    var body: some View {
        Group {
            if let agent, AgentBrand(agent) != nil {
                AgentLogo(agent: agent, size: (size * 0.58).rounded())
            } else {
                Image(icon: agent == nil ? "person.fill" : "sparkle").font(.system(size: size * 0.42, weight: .medium)).foregroundStyle(DS.secondary)
            }
        }
        .frame(width: size, height: size)
        .background(Circle().fill(DS.fieldFill))
        .overlay(Circle().strokeBorder(Color.primary.opacity(0.07), lineWidth: 1))
        .accessibilityHidden(true)
    }
}

/// A message field with its send button inside; Return sends.
struct Composer: View {
    let prompt: String
    @Binding var text: String
    var help = "Send"
    var focusesOnAppear = false
    var onExit: (() -> Void)?
    let send: () -> Void
    @State private var hovering = false
    @FocusState private var focused: Bool

    private var isBlank: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        HStack(alignment: .bottom, spacing: DS.sm) {
            TextField(prompt, text: $text, axis: .vertical)
                .textFieldStyle(.plain).font(DS.bodyFont).lineLimit(1...6)
                .focused($focused)
                .onSubmit { if !isBlank { send() } }
                .onExitCommand { if let onExit { onExit() } else { focused = false } }
                .padding(.vertical, 4)
            Button { send() } label: {
                Image(icon: "arrow.up").font(.system(size: 11, weight: .bold))
                    .foregroundStyle(isBlank ? DS.tertiary : .white)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(isBlank ? AnyShapeStyle(Color.primary.opacity(0.06)) : AnyShapeStyle(Color.accentColor)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain).disabled(isBlank).help(help).accessibilityLabel(help)
        }
        .padding(.leading, 10).padding(.trailing, 5).padding(.vertical, 5)
        .background(shape.fill(focused ? DS.panel : hovering ? DS.fieldFillHover : DS.fieldFill))
        .overlay(shape.strokeBorder(focused ? Color.accentColor : .clear, lineWidth: 1))
        .shadow(color: Color.accentColor.opacity(focused ? 0.18 : 0), radius: 3)
        .animation(.easeOut(duration: 0.12), value: hovering)
        .animation(.easeOut(duration: 0.12), value: focused)
        .animation(.easeOut(duration: 0.12), value: isBlank)
        .onHover { hovering = $0 }
        .onAppear { if focusesOnAppear { focused = true } }
    }
}

// MARK: - Stage

/// A picture of a layer, and where on its page it is.
nonisolated struct LayerShot: Sendable {
    var image: CGImage
    var bounds: CGRect
    var ground: RGBA?
}

/// Pictures of layers for sheets, drawn away from the main thread.
nonisolated enum LayerPicture {
    static func draw(_ id: UUID, _ doc: DesignDocument, max side: Double) async -> LayerShot? {
        await Task.detached(priority: .userInitiated) {
            guard doc.nodes.contains(id), let b = Exporter.bounds([id], in: doc), b.width > 0, b.height > 0 else { return nil }
            let page = doc.pageIndex(containing: id).map { doc.pages[$0].background }
            return Exporter.image(ids: [id], document: doc, scale: Swift.min(2, side / Swift.max(b.width, b.height)), background: page)
                .map { LayerShot(image: $0, bounds: b, ground: page) }
        }.value
    }

    /// Part of a layer, `area` being on its page, for a picture `width` points wide.
    static func draw(_ id: UUID, _ doc: DesignDocument, area: CGRect, width: Double) async -> LayerShot? {
        let task = Task.detached(priority: .userInitiated) { () -> LayerShot? in
            guard !Task.isCancelled, doc.nodes.contains(id), area.width > 0, area.height > 0 else { return nil }
            let page = doc.pageIndex(containing: id).map { doc.pages[$0].background }
            return Exporter.image(ids: [id], document: doc, scale: width * 2 / area.width, background: page, area: area)
                .map { LayerShot(image: $0, bounds: area, ground: page) }
        }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }
}

private struct ShotView: View {
    let shot: LayerShot
    let scale: CGFloat
    var mark: CGRect?

    var body: some View {
        Image(decorative: shot.image, scale: 1).resizable().interpolation(.high)
            .frame(width: shot.bounds.width * scale, height: shot.bounds.height * scale)
            .overlay(alignment: .topLeading) {
                if let mark {
                    RoundedRectangle(cornerRadius: DS.radiusXS, style: .continuous)
                        .strokeBorder(Color.accentColor, lineWidth: 1.5)
                        .frame(width: mark.width * scale + 8, height: mark.height * scale + 8)
                        .offset(x: (mark.minX - shot.bounds.minX) * scale - 4, y: (mark.minY - shot.bounds.minY) * scale - 4)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.12), value: mark)
    }
}

/// The page a picture lies on: rounded, with a hairline.
private struct StageGround: ViewModifier {
    let ground: RGBA?
    var radius = DS.radiusLG
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(ground.map { Color(nsColor: $0.nsColor) } ?? DS.fieldFill)
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(0.07), lineWidth: 1))
    }
}

/// One picture on its page. Stages given the same `size` show their pictures at the same scale.
struct LayerStage: View {
    var shot: LayerShot?
    var size: CGSize?
    var mark: CGRect?
    var isDrawing = false
    var missing = ""
    /// The picture was cut to the stage and covers it, rather than lying on it.
    var fills = false
    var radius = DS.radiusLG

    static func scale(_ size: CGSize, in room: CGSize, fills: Bool = false) -> CGFloat {
        let margin: CGFloat = fills ? 0 : 48
        return max(0.01, min(fills ? .infinity : 2, (room.width - margin) / max(size.width, 1), (room.height - margin) / max(size.height, 1)))
    }

    var body: some View {
        GeometryReader { g in
            ZStack {
                if let shot {
                    let size = size ?? shot.bounds.size, scale = Self.scale(size, in: g.size, fills: fills)
                    ShotView(shot: shot, scale: scale, mark: mark)
                        .frame(width: size.width * scale, height: size.height * scale, alignment: .topLeading)
                } else if isDrawing {
                    ProgressView().controlSize(.small)
                } else {
                    Text(missing).font(DS.bodyFont).foregroundStyle(DS.secondary)
                }
            }
            .frame(width: g.size.width, height: g.size.height)
        }
        .modifier(StageGround(ground: shot?.ground, radius: radius))
    }
}

/// Two pictures on top of each other, with a line to drag across them.
struct WipeStage: View {
    let before: LayerShot
    let after: LayerShot
    let size: CGSize
    var marks: (before: CGRect?, after: CGRect?) = (nil, nil)
    var fills = false
    @State private var at: CGFloat = 0.5

    var body: some View {
        GeometryReader { g in
            let scale = LayerStage.scale(size, in: g.size, fills: fills)
            let box = CGSize(width: size.width * scale, height: size.height * scale)
            let x = (g.size.width - box.width) / 2 + box.width * at
            ZStack {
                ShotView(shot: before, scale: scale, mark: marks.before)
                    .frame(width: box.width, height: box.height, alignment: .topLeading)
                    .frame(width: g.size.width, height: g.size.height)
                    .mask(alignment: .leading) { Rectangle().frame(width: x) }
                ShotView(shot: after, scale: scale, mark: marks.after)
                    .frame(width: box.width, height: box.height, alignment: .topLeading)
                    .frame(width: g.size.width, height: g.size.height)
                    .mask(alignment: .trailing) { Rectangle().frame(width: max(0, g.size.width - x)) }
                Rectangle().fill(Color.accentColor).frame(width: 1.5, height: g.size.height).position(x: x, y: g.size.height / 2)
                Image(icon: "chevron.left.chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(Color.accentColor)
                    .frame(width: 28, height: 28).glassEffect(.regular, in: .circle)
                    .position(x: x, y: g.size.height - 34)
            }
            .contentShape(Rectangle())
            .pointerStyle(.columnResize)
            .gesture(DragGesture(minimumDistance: 0).onChanged { d in
                at = clamp((d.location.x - (g.size.width - box.width) / 2) / max(box.width, 1), 0, 1)
            })
        }
        .modifier(StageGround(ground: after.ground))
        .accessibilityLabel("Before and after")
        .accessibilityValue("\(Int(at * 100))%")
        .accessibilityAdjustableAction { at = clamp(at + ($0 == .increment ? 0.1 : -0.1), 0, 1) }
    }
}

// MARK: - Changes

/// One property of a change, as someone would say it: "Font size 28 → 26".
nonisolated struct ChangeLine: Equatable {
    enum Value: Equatable { case text(String), color(RGBA) }
    var label: String
    var from: Value?
    var to: Value?

    /// Values that need lines of their own.
    var isLong: Bool { [from, to].contains { if case .text(let s)? = $0 { s.count > 12 } else { false } } }

    static func lines(_ change: AgentChange) -> [ChangeLine] {
        change.properties.keys.sorted().flatMap { key in lines(key, change.properties[key]!.from, change.properties[key]!.to) }
    }

    private static func lines(_ key: String, _ from: JSONValue, _ to: JSONValue) -> [ChangeLine] {
        if case .object(let a) = from, case .object(let b) = to {
            return Set(a.keys).union(b.keys).sorted().filter { a[$0] != b[$0] }.flatMap { k in
                // The colour of a fill is what people call the fill.
                lines(k == "color" ? key : k, a[k] ?? .null, b[k] ?? .null)
            }
        }
        if case .array(let a) = from, case .array(let b) = to, a.count == b.count {
            let one = key.hasSuffix("s") && key != "radius" ? String(key.dropLast()) : key
            let inner = zip(a, b).filter { $0 != $1 }.flatMap { lines(one, $0, $1) }
            return inner.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        }
        let isID = key.hasSuffix("ID") || key.hasSuffix("Ref")
        return [ChangeLine(label: words(key), from: isID ? nil : value(from), to: isID ? nil : value(to))]
    }

    private static func value(_ v: JSONValue) -> Value? {
        switch v {
        case .string(let s):
            if s.hasPrefix("#"), let c = RGBA(hex: String(s.dropFirst())) { return .color(c) }
            return .text(s)
        case .number(let n): return .text(formatNumber(n, decimals: 2))
        case .bool(let b): return .text(b ? "On" : "Off")
        default: return nil
        }
    }

    /// "fontSize" → "Font size"
    static func words(_ key: String) -> String {
        let plain = (key.hasSuffix("ID") ? String(key.dropLast(2)) : key).replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression).lowercased()
        return plain.prefix(1).uppercased() + plain.dropFirst()
    }
}

struct ChangeLineView: View {
    let line: ChangeLine

    var body: some View {
        if line.isLong {
            VStack(alignment: .leading, spacing: 3) {
                label
                if let v = line.from { value(v, DS.secondary, lines: 2) }
                if let v = line.to { value(v, .primary, lines: 4) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(spacing: DS.sm) {
                label
                Spacer(minLength: DS.sm)
                if line.from != nil || line.to != nil {
                    if let v = line.from { value(v, DS.secondary, lines: 1) } else { Text("None").foregroundStyle(DS.secondary) }
                    Image(icon: "arrow.right").font(.system(size: 8, weight: .bold)).foregroundStyle(DS.tertiary)
                    if let v = line.to { value(v, .primary, lines: 1) } else { Text("None") }
                } else { Text("Changed") }
            }
            .font(.system(size: 11).monospacedDigit())
        }
    }

    private var label: some View { Text(line.label).font(.system(size: 11)).foregroundStyle(DS.secondary).lineLimit(1) }

    @ViewBuilder private func value(_ v: ChangeLine.Value, _ style: Color, lines: Int) -> some View {
        switch v {
        case .text(let s): Text(s).font(.system(size: 11).monospacedDigit()).foregroundStyle(style).lineLimit(lines)
        case .color(let c):
            HStack(spacing: DS.xs) {
                RoundedRectangle(cornerRadius: 3.5, style: .continuous).fill(Color(nsColor: c.nsColor)).frame(width: 13, height: 13)
                    .overlay(RoundedRectangle(cornerRadius: 3.5, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
                Text(c.hex).font(.system(size: 11).monospacedDigit()).foregroundStyle(style)
            }
        }
    }
}
