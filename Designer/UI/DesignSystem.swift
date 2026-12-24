import AppKit
import SwiftUI

/// Spacing, radius and type tokens shared by every panel. 4-pt grid; the inspector uses roomier
/// 30-pt fields and 16-pt gutters so every row has breathing space.
enum DS {
    // Spacing
    static let xxs: CGFloat = 2
    static let xs: CGFloat = 4
    static let sm: CGFloat = 6
    static let md: CGFloat = 8
    static let lg: CGFloat = 12
    static let xl: CGFloat = 16
    static let xxl: CGFloat = 20
    static let gutter: CGFloat = 16
    /// Gap between columns in a field row.
    static let column: CGFloat = 8
    /// Gap between stacked field rows.
    static let rowGap: CGFloat = 8
    /// Fixed width of the trailing icon column (lock, eye, remove).
    static let trailing: CGFloat = 26

    // Sizes
    static let rowHeight: CGFloat = 28
    static let fieldHeight: CGFloat = 30
    static let iconButton: CGFloat = 26
    static let headerButton: CGFloat = 24
    static let swatch: CGFloat = 18

    // Radii
    static let radiusXS: CGFloat = 4
    static let radiusSM: CGFloat = 6
    static let radiusMD: CGFloat = 8
    static let radiusLG: CGFloat = 12
    static let fieldRadius: CGFloat = 8

    // Type
    static let sectionFont = Font.system(size: 12, weight: .semibold)
    static let labelFont = Font.system(size: 11, weight: .medium)
    static let fieldFont = Font.system(size: 12).monospacedDigit()
    static let bodyFont = Font.system(size: 12)
    static let rowFont = Font.system(size: 12.5)
    static let captionFont = Font.system(size: 10.5)

    // Colours
    /// Solid inspector surface: white in light mode, a soft graphite in dark mode.
    static let panel = Color(nsColor: NSColor(name: "DesignerPanel") { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.137, green: 0.137, blue: 0.149, alpha: 1)
            : .white
    })
    static let fieldFill = Color(nsColor: NSColor(name: "DesignerField") { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.06)
            : NSColor(srgbRed: 0.957, green: 0.957, blue: 0.965, alpha: 1)
    })
    static let fieldFillHover = Color(nsColor: NSColor(name: "DesignerFieldHover") { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.09)
            : NSColor(srgbRed: 0.929, green: 0.929, blue: 0.937, alpha: 1)
    })
    /// The clear, lightly tinted glass of the dock's active tool. Accent on a faint tint reads
    /// well on light glass but disappears on dark glass, so dark mode has a stronger tint with
    /// white on it.
    static func bead(_ scheme: ColorScheme) -> Glass { .clear.tint(Color.accentColor.opacity(scheme == .dark ? 0.62 : beadTint)) }
    private static let beadTint = 0.14
    /// The same glass for something larger, like a message, with `accentInk` on it. The tint stays
    /// faint in dark mode too, where the bead's would make a solid blue slab.
    static var accentGlass: Glass { .clear.tint(Color.accentColor.opacity(beadTint)) }
    static func accentInk(_ scheme: ColorScheme) -> Color { scheme == .dark ? .accentColor.mix(with: .white, by: 0.2) : .accentColor }
    static func onBead(_ scheme: ColorScheme) -> Color { scheme == .dark ? .white : .accentColor }
    static var fieldStroke: Color { Color.primary.opacity(0.10) }
    static var hairline: Color { Color(nsColor: .separatorColor).opacity(0.55) }
    static var hoverFill: Color { Color(nsColor: .labelColor).opacity(0.06) }
    static var secondary: Color { Color(nsColor: .secondaryLabelColor) }
    static var tertiary: Color { Color(nsColor: .tertiaryLabelColor) }
}

// MARK: - Field chrome

/// The shared look of every input: a soft filled capsule that darkens on hover and turns into a
/// panel-coloured field with an accent ring while editing.
struct FieldChrome: ViewModifier {
    var hovering = false
    var focused = false
    var radius: CGFloat = DS.fieldRadius

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .frame(height: DS.fieldHeight)
            .background(shape.fill(focused ? DS.panel : hovering ? DS.fieldFillHover : DS.fieldFill))
            .overlay(shape.strokeBorder(focused ? Color.accentColor : .clear, lineWidth: 1))
            .shadow(color: Color.accentColor.opacity(focused ? 0.18 : 0), radius: 3)
            .animation(.easeOut(duration: 0.12), value: hovering)
            .animation(.easeOut(duration: 0.12), value: focused)
    }
}

extension View {
    func fieldChrome(hovering: Bool = false, focused: Bool = false, radius: CGFloat = DS.fieldRadius) -> some View {
        modifier(FieldChrome(hovering: hovering, focused: focused, radius: radius))
    }
}

// MARK: - Section

/// A titled group. No dividers: rhythm comes from spacing alone, like Sketch. Empty sections
/// collapse to a single dimmed header row so a list of them reads as a tidy menu of options.
struct InspectorSection<Content: View, Accessory: View>: View {
    let title: String
    var isEmpty: Bool
    @ViewBuilder var accessory: () -> Accessory
    @ViewBuilder var content: () -> Content

    init(_ title: String, isEmpty: Bool = false, @ViewBuilder accessory: @escaping () -> Accessory = { EmptyView() }, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.isEmpty = isEmpty
        self.accessory = accessory
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.sm) {
            HStack(spacing: DS.xxs) {
                Text(title)
                    .font(DS.sectionFont)
                    .foregroundStyle(isEmpty ? DS.secondary : Color.primary)
                Spacer(minLength: 0)
                // The icons are smaller than their buttons; this puts the last one's edge on
                // the edge of the fields below.
                accessory().padding(.trailing, -Self.overhang)
            }
            .frame(height: DS.headerButton)
            if !isEmpty { content() }
        }
        .padding(.horizontal, DS.gutter)
        .padding(.vertical, isEmpty ? DS.xs : DS.md + 2)
    }

    private static var overhang: CGFloat { (DS.headerButton - 13) / 2 }
}

/// Thin rule between groups in a popover.
struct GroupDivider: View {
    var body: some View {
        Rectangle().fill(DS.hairline).frame(height: 0.5).padding(.vertical, DS.sm)
    }
}

// MARK: - Grid

/// Every inspector row is three equal columns; a cell can span several with `.span(_:)`.
/// One grid for every row is what keeps both edges and every column line straight.
struct Columns: Layout {
    var count = 3
    var spacing: CGFloat = DS.column

    private func unit(_ width: CGFloat) -> CGFloat { (width - spacing * CGFloat(count - 1)) / CGFloat(count) }
    private func width(_ span: Int, unit: CGFloat) -> CGFloat { unit * CGFloat(span) + spacing * CGFloat(span - 1) }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width ?? 240
        let u = unit(w)
        let h = subviews.map { $0.sizeThatFits(.init(width: width($0[SpanKey.self], unit: u), height: DS.fieldHeight)).height }.max() ?? 0
        return CGSize(width: w, height: max(h, DS.fieldHeight))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let u = unit(bounds.width)
        var x = bounds.minX
        for v in subviews {
            let w = width(v[SpanKey.self], unit: u)
            v.place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: .init(width: w, height: bounds.height))
            x += w + spacing
        }
    }
}

nonisolated private struct SpanKey: LayoutValueKey { static let defaultValue = 1 }

extension View {
    /// How many grid columns this cell covers in a `Columns` row.
    func span(_ columns: Int) -> some View { layoutValue(key: SpanKey.self, value: columns) }
}

// MARK: - Cell buttons

/// An icon button shaped exactly like a field, so it fills a grid cell (lock, flip, …).
struct CellButton: View {
    let symbol: String
    var help: String = ""
    var isOn = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(icon: symbol)
                .font(.system(size: 13))
                .foregroundStyle(isOn ? Color.accentColor : hovering ? Color.primary : DS.secondary)
                .frame(maxWidth: .infinity)
                .frame(height: DS.fieldHeight)
                .background(
                    RoundedRectangle(cornerRadius: DS.fieldRadius, style: .continuous)
                        // On: the same light accent tint as the dock's active tool — no solid fill.
                        .fill(isOn ? Color.accentColor.opacity(hovering ? 0.18 : 0.13) : hovering ? DS.fieldFillHover : DS.fieldFill)
                )
                .contentShape(Rectangle())
                .animation(.easeOut(duration: 0.12), value: hovering)
                .animation(.easeOut(duration: 0.15), value: isOn)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}

/// Several icon actions sharing one field-shaped cell, e.g. show/hide + remove on a fill.
struct CellButtonGroup: View {
    var items: [(symbol: String, help: String, action: () -> Void)]
    /// Something that opens a menu, before the buttons.
    var leading: AnyView?

    var body: some View {
        HStack(spacing: 0) {
            if let leading { leading }
            ForEach(items.indices, id: \.self) { i in
                GroupItem(symbol: items[i].symbol, help: items[i].help, action: items[i].action)
            }
        }
        .frame(height: DS.fieldHeight)
        .background(RoundedRectangle(cornerRadius: DS.fieldRadius, style: .continuous).fill(DS.fieldFill))
    }

    private struct GroupItem: View {
        let symbol: String, help: String, action: () -> Void
        @State private var hovering = false
        var body: some View {
            Button(action: action) {
                Image(icon: symbol)
                    .font(.system(size: 13))
                    .foregroundStyle(hovering ? Color.primary : DS.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help(help)
        }
    }
}

/// How every action in a section header looks: a plain icon with a soft tile behind it on hover.
struct HeaderIcon: View {
    var symbol = "plus"
    var isOn = false
    @State private var hovering = false
    var body: some View {
        Image(icon: symbol)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(isOn ? Color.accentColor : hovering ? Color.primary : DS.secondary)
            .frame(width: DS.headerButton, height: DS.headerButton)
            .background(RoundedRectangle(cornerRadius: DS.radiusSM, style: .continuous)
                .fill(isOn ? Color.accentColor.opacity(0.13) : hovering ? DS.fieldFillHover : .clear))
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

struct SectionAddButton: View {
    var help: String
    let action: () -> Void
    var body: some View {
        Button(action: action) { HeaderIcon() }
            .buttonStyle(.plain)
            .help(help)
    }
}

// MARK: - Icon button

struct IconButton: View {
    let symbol: String
    var help: String = ""
    var isOn: Bool = false
    var size: CGFloat = DS.iconButton
    var weight: Font.Weight = .regular
    var tint: Color? = nil
    var stretch = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(icon: symbol)
                .font(.system(size: 13, weight: weight))
                .foregroundStyle(isOn ? Color.accentColor : hovering ? Color.primary : (tint ?? DS.secondary))
                .frame(width: stretch ? nil : size, height: size)
                .frame(maxWidth: stretch ? .infinity : nil)
                .background(
                    RoundedRectangle(cornerRadius: DS.radiusSM + 1, style: .continuous)
                        .fill(isOn ? Color.accentColor.opacity(0.14) : hovering ? DS.hoverFill : .clear)
                )
                .contentShape(Rectangle())
                .animation(.easeOut(duration: 0.12), value: hovering)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}

/// A row of icon buttons sharing one rounded tray, e.g. alignment.
struct IconTray<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        HStack(spacing: 0) { content() }
            .padding(2)
            .background(RoundedRectangle(cornerRadius: DS.fieldRadius, style: .continuous).fill(DS.fieldFill))
    }
}

/// Full-width action, the size and shape of a field. The prominent one is tinted like a switch
/// that is on.
struct PanelButtonStyle: ButtonStyle {
    var isProminent = false
    func makeBody(configuration: Configuration) -> some View {
        PanelButtonBody(configuration: configuration, isProminent: isProminent)
    }

    private struct PanelButtonBody: View {
        let configuration: ButtonStyleConfiguration
        let isProminent: Bool
        @State private var hovering = false
        private var fill: Color {
            if isProminent { return .accentColor.opacity(configuration.isPressed ? 0.24 : hovering ? 0.18 : 0.13) }
            return hovering || configuration.isPressed ? DS.fieldFillHover : DS.fieldFill
        }
        var body: some View {
            configuration.label
                .font(DS.bodyFont.weight(.medium))
                .frame(maxWidth: .infinity)
                .foregroundStyle(isProminent ? Color.accentColor : .primary)
                .frame(height: DS.fieldHeight)
                .background(RoundedRectangle(cornerRadius: DS.fieldRadius, style: .continuous).fill(fill))
                .animation(.easeOut(duration: 0.12), value: hovering)
                .scaleEffect(configuration.isPressed ? 0.985 : 1)
                .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}

// MARK: - Number field

/// Compact numeric field with a scrubbable label (drag left/right), arithmetic input and
/// arrow-key stepping, in the spirit of Figma and Sketch.
struct NumberField: View {
    var label: String?
    var icon: String?
    /// A custom drawn icon, in place of `icon` or `label`.
    var glyph: AnyView?
    var value: Double?
    var decimals = 2
    var suffix = ""
    var range: ClosedRange<Double> = -1_000_000...1_000_000
    var step: Double = 1
    /// Shown when there is no single value.
    var empty = "Mixed"
    /// Width reserved for the label or icon.
    var labelWidth: CGFloat = 14
    var onChange: (Double) -> Void

    @State private var text = ""
    @State private var scrubStart: Double?
    @State private var hovering = false
    @FocusState private var focused: Bool

    private var display: String { value.map { formatNumber($0, decimals: decimals) + suffix } ?? empty }

    var body: some View {
        HStack(spacing: DS.sm) {
            Group {
                if let glyph {
                    glyph
                } else if let icon {
                    Image(icon: icon).font(.system(size: 11, weight: .regular))
                } else if let label {
                    Text(label).font(DS.labelFont)
                }
            }
            .foregroundStyle(scrubStart != nil ? Color.accentColor : DS.tertiary)
            .frame(width: labelWidth)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle().inset(by: -4))
            .gesture(scrub)
            .onHover { inside in
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }

            TextField("", text: $text)
                .textFieldStyle(.plain)
                .font(DS.fieldFont)
                .foregroundStyle(value == nil && !focused ? DS.secondary : Color.primary)
                .focused($focused)
                .onSubmit(commit)
                .onExitCommand { text = display; focused = false }
                .onKeyPress(.upArrow) { bump(1); return .handled }
                .onKeyPress(.downArrow) { bump(-1); return .handled }
        }
        .padding(.leading, 8)
        .padding(.trailing, 6)
        .frame(maxWidth: .infinity)
        .fieldChrome(hovering: hovering, focused: focused)
        .onHover { hovering = $0 }
        .onAppear { text = display }
        .onChange(of: value) { if !focused { text = display } }
        .onChange(of: focused) { _, isFocused in
            if isFocused {
                if value == nil { text = "" } else { text = value.map { formatNumber($0, decimals: decimals) } ?? "" }
            } else { commit() }
        }
    }

    private var scrub: some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { g in
                if scrubStart == nil { scrubStart = value ?? 0 }
                let fine = NSEvent.modifierFlags.contains(.option) ? 0.1 : NSEvent.modifierFlags.contains(.shift) ? 10 : 1
                let v = clamp(scrubStart! + (Double(g.translation.width) / 2).rounded() * step * fine, range.lowerBound, range.upperBound)
                onChange(v)
            }
            .onEnded { _ in scrubStart = nil }
    }

    private func bump(_ dir: Double) {
        let amount = NSEvent.modifierFlags.contains(.shift) ? step * 10 : step
        let v = clamp((value ?? 0) + dir * amount, range.lowerBound, range.upperBound)
        onChange(v)
        text = formatNumber(v, decimals: decimals)
    }

    private func commit() {
        let raw = suffix.isEmpty ? text : text.replacingOccurrences(of: suffix, with: "")
        if let v = MathExpression.evaluate(raw), v.isFinite {
            let c = clamp(v, range.lowerBound, range.upperBound)
            if c != value { onChange(c) }
            // Show what was entered right away: `value` only catches up on the next update, and
            // while the field keeps focus that update doesn't rewrite the text (it would stay "Mixed").
            text = formatNumber(c, decimals: decimals) + suffix
            return
        }
        text = display
    }
}

// MARK: - Colour

struct Checkerboard: View {
    var body: some View {
        Canvas { ctx, size in
            let s: CGFloat = 4
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white))
            var y: CGFloat = 0, row = 0
            while y < size.height {
                var x: CGFloat = row % 2 == 0 ? 0 : s
                while x < size.width {
                    ctx.fill(Path(CGRect(x: x, y: y, width: s, height: s)), with: .color(Color(white: 0.82)))
                    x += s * 2
                }
                y += s; row += 1
            }
        }
    }
}

struct ColorSwatch: View {
    var color: RGBA?
    var size: CGFloat = DS.swatch
    var onChange: (RGBA) -> Void
    @State private var presented = false
    @State private var opening: RGBA?

    var body: some View {
        Button {
            opening = color
            presented = true
        } label: {
            // Checkerboard only when there is transparency to show: under an opaque colour its
            // white squares bleed through the anti-aliased corners as a light halo.
            ZStack {
                if (color?.a ?? 0) < 0.999 { Checkerboard() }
                Rectangle().fill(Color(nsColor: (color ?? .clear).nsColor))
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
            .overlay(RoundedRectangle(cornerRadius: 6.5, style: .continuous).strokeBorder(Color.accentColor, lineWidth: 1.5).padding(-2).opacity(presented ? 1 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Choose colour")
        .popover(isPresented: $presented, arrowEdge: .leading) {
            ColorPickerView(color: color ?? .black, onChange: onChange)
        }
        .onChange(of: presented) { _, open in
            // Remember the colour once the picker closes, if it actually changed.
            if !open, let color, color.quantized != opening?.quantized { RecentColors.shared.add(color) }
        }
    }
}

struct HexField: View {
    var color: RGBA?
    var onChange: (RGBA) -> Void
    @State private var text = ""
    /// The text last shown for `color`. If `text` still matches it, the user hasn't typed
    /// anything, so focus changes must not write it back (it may be stale by then).
    @State private var shown = ""
    @FocusState private var focused: Bool

    private var display: String { color?.hex ?? "Mixed" }

    var body: some View {
        TextField("", text: $text)
            .textFieldStyle(.plain)
            .font(DS.fieldFont)
            .textCase(.uppercase)
            .focused($focused)
            .onSubmit(commit)
            .onAppear(perform: sync)
            .onChange(of: color) { if !focused || text == shown { sync() } }
            .onChange(of: focused) { _, f in if !f { commit() } }
    }

    private func sync() {
        text = display
        shown = display
    }

    private func commit() {
        if text != shown, var c = RGBA(hex: text) {
            c.a = color?.a ?? 1
            if c != color { onChange(c) }
        }
        sync()
    }
}

/// Swatch + hex + opacity in one rounded field — the core of every fill, stroke and shadow row.
struct ColorField: View {
    var color: RGBA?
    var onChange: (RGBA) -> Void
    /// Extra control at the trailing edge, e.g. the styles button.
    var accessory: AnyView? = nil
    @State private var hovering = false

    var body: some View {
        HStack(spacing: DS.sm) {
            ColorSwatch(color: color, onChange: onChange)
                .padding(.trailing, DS.xxs)
            HexField(color: color, onChange: onChange)
            OpacityText(value: color?.a) { a in
                guard var c = color else { return }
                c.a = a
                onChange(c)
            }
            if let accessory { accessory }
        }
        .padding(.leading, 6)
        .padding(.trailing, accessory == nil ? 8 : 4)
        .frame(maxWidth: .infinity)
        .fieldChrome(hovering: hovering)
        .onHover { hovering = $0 }
    }
}

/// Inline percentage editor used inside colour fields.
struct OpacityText: View {
    var value: Double?
    var onChange: (Double) -> Void
    @State private var text = ""
    /// See `HexField.shown`: only text the user actually typed is committed.
    @State private var shown = ""
    @FocusState private var focused: Bool

    private var display: String { value.map { "\(Int(($0 * 100).rounded()))%" } ?? "–" }

    var body: some View {
        TextField("", text: $text)
            .textFieldStyle(.plain)
            .font(DS.fieldFont)
            .multilineTextAlignment(.trailing)
            .foregroundStyle(DS.secondary)
            .frame(width: 36)
            .focused($focused)
            .onSubmit(commit)
            .onAppear(perform: sync)
            .onChange(of: value) { if !focused || text == shown { sync() } }
            .onChange(of: focused) { _, f in if !f { commit() } }
    }

    private func sync() {
        text = display
        shown = display
    }

    private func commit() {
        if text != shown, let v = MathExpression.evaluate(text.replacingOccurrences(of: "%", with: "")) {
            let c = clamp(v / 100, 0, 1)
            if c != value { onChange(c) }
        }
        sync()
    }
}

// MARK: - Menus

/// A compact pop-up styled like the other fields.
struct FieldMenu<Value: Hashable>: View {
    var title: String
    var icon: String? = nil
    var options: [(Value, String)]
    var selection: Value?
    var onSelect: (Value) -> Void

    var body: some View {
        Menu {
            ForEach(options, id: \.0) { option in
                Button {
                    onSelect(option.0)
                } label: {
                    if option.0 == selection { Label(option.1, icon: "checkmark") } else { Text(option.1) }
                }
            }
        } label: {
            MenuFieldLabel(title: title, icon: icon)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
    }
}

/// The visible part of a pop-up field: optional icon, title and a soft chevron.
struct MenuFieldLabel: View {
    var title: String
    var icon: String? = nil
    @State private var hovering = false

    var body: some View {
        HStack(spacing: DS.sm) {
            if let icon {
                Image(icon: icon).font(.system(size: 11)).foregroundStyle(DS.tertiary).frame(width: 14)
            }
            Text(title).font(DS.bodyFont).lineLimit(1)
            Spacer(minLength: 0)
            Image(icon: "chevron.down").font(.system(size: 8.5, weight: .semibold)).foregroundStyle(DS.tertiary)
        }
        .padding(.leading, 8)
        .padding(.trailing, 9)
        .frame(maxWidth: .infinity)
        .fieldChrome(hovering: hovering)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}

/// Segmented icon picker, e.g. text alignment. The selected segment lifts onto a raised thumb.
struct IconSegments<Value: Hashable>: View {
    var options: [(Value, String, String)]  // value, symbol, help
    var selection: Value?
    var onSelect: (Value) -> Void
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.0) { option in
                let on = option.0 == selection
                Button { onSelect(option.0) } label: {
                    Image(icon: option.1)
                        .font(.system(size: 12))
                        .foregroundStyle(on ? Color.primary : DS.secondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: DS.fieldHeight - 4)
                        .background {
                            if on {
                                RoundedRectangle(cornerRadius: DS.fieldRadius - 2, style: .continuous)
                                    .fill(Color(nsColor: .controlBackgroundColor))
                                    .shadow(color: .black.opacity(0.10), radius: 1.5, y: 0.5)
                                    .matchedGeometryEffect(id: "thumb", in: ns)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(option.2)
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: DS.fieldRadius, style: .continuous).fill(DS.fieldFill))
        .animation(.spring(duration: 0.25, bounce: 0.15), value: selection)
    }
}

/// `IconSegments` with words instead of icons, e.g. the Design / Prototype switch.
struct TextSegments<Value: Hashable>: View {
    var options: [(Value, String)]
    var selection: Value?
    var onSelect: (Value) -> Void
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.0) { option in
                let on = option.0 == selection
                Button { onSelect(option.0) } label: {
                    Text(option.1)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(on ? Color.primary : DS.secondary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .frame(height: DS.fieldHeight - 4)
                        .background {
                            if on {
                                RoundedRectangle(cornerRadius: DS.fieldRadius - 2, style: .continuous)
                                    .fill(Color(nsColor: .controlBackgroundColor))
                                    .shadow(color: .black.opacity(0.10), radius: 1.5, y: 0.5)
                                    .matchedGeometryEffect(id: "thumb", in: ns)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: DS.fieldRadius, style: .continuous).fill(DS.fieldFill))
        .animation(.spring(duration: 0.25, bounce: 0.15), value: selection)
    }
}

/// Independent on/off icon toggles sharing one tray, e.g. italic + underline.
struct IconToggles: View {
    var items: [(isOn: Bool, symbol: String, help: String, action: () -> Void)]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items.indices, id: \.self) { i in
                let item = items[i]
                Button(action: item.action) {
                    Image(icon: item.symbol)
                        .font(.system(size: 12))
                        .foregroundStyle(item.isOn ? Color.primary : DS.secondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: DS.fieldHeight - 4)
                        .background(
                            RoundedRectangle(cornerRadius: DS.fieldRadius - 2, style: .continuous)
                                .fill(item.isOn ? Color(nsColor: .controlBackgroundColor) : .clear)
                                .shadow(color: .black.opacity(item.isOn ? 0.10 : 0), radius: 1.5, y: 0.5)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(item.help)
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: DS.fieldRadius, style: .continuous).fill(DS.fieldFill))
    }
}

extension View {
    /// Two equal columns, the layout most inspector rows use.
    func inspectorColumns() -> some View { frame(maxWidth: .infinity) }
}
