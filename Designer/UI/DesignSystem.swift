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
        VStack(alignment: .leading, spacing: DS.lg) {
            HStack(spacing: DS.xs) {
                Text(title)
                    .font(DS.sectionFont)
                    .foregroundStyle(isEmpty ? DS.secondary : Color.primary)
                Spacer(minLength: 0)
                accessory()
                    .padding(.trailing, -DS.xs)
            }
            .frame(height: 22)
            if !isEmpty { content() }
        }
        .padding(.horizontal, DS.gutter)
        .padding(.top, DS.xl)
        .padding(.bottom, isEmpty ? DS.xl - 2 : DS.xxl)
        .overlay(alignment: .bottom) {
            Rectangle().fill(DS.hairline).frame(height: 0.5)
        }
    }
}

/// Equal-width columns for a field row, with an optional fixed trailing slot so rows line up.
struct FieldRow<Content: View>: View {
    var trailing: Bool = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        HStack(spacing: DS.column) {
            content()
            if trailing { Color.clear.frame(width: DS.trailing, height: 1) }
        }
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
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(icon: symbol)
                .font(.system(size: 12.5, weight: weight))
                .foregroundStyle(isOn ? Color.accentColor : hovering ? Color.primary : (tint ?? DS.secondary))
                .frame(width: size, height: size)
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

/// Full-width secondary action, styled like the fields.
struct PanelButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PanelButtonBody(configuration: configuration)
    }

    private struct PanelButtonBody: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovering = false
        var body: some View {
            configuration.label
                .font(DS.bodyFont.weight(.medium))
                .frame(maxWidth: .infinity)
                .frame(height: DS.fieldHeight + 2)
                .background(
                    RoundedRectangle(cornerRadius: DS.fieldRadius, style: .continuous)
                        .fill(configuration.isPressed ? DS.fieldFillHover.opacity(1.4) : hovering ? DS.fieldFillHover : DS.fieldFill)
                )
                .overlay(RoundedRectangle(cornerRadius: DS.fieldRadius, style: .continuous).strokeBorder(DS.fieldStroke, lineWidth: 0.5))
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
    var value: Double?
    var decimals = 2
    var suffix = ""
    var range: ClosedRange<Double> = -1_000_000...1_000_000
    var step: Double = 1
    var onChange: (Double) -> Void

    @State private var text = ""
    @State private var scrubStart: Double?
    @State private var hovering = false
    @FocusState private var focused: Bool

    private var display: String { value.map { formatNumber($0, decimals: decimals) + suffix } ?? "Mixed" }

    var body: some View {
        HStack(spacing: DS.sm) {
            Group {
                if let icon {
                    Image(icon: icon).font(.system(size: 11, weight: .regular))
                } else if let label {
                    Text(label).font(DS.labelFont)
                }
            }
            .foregroundStyle(scrubStart != nil ? Color.accentColor : DS.tertiary)
            .frame(width: 14)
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
        }
        text = display
    }
}

// MARK: - Colour

/// Routes NSColorPanel changes to whichever swatch opened it.
final class ColorPanelBridge: NSObject {
    static let shared = ColorPanelBridge()
    private var handler: ((RGBA) -> Void)?

    func open(_ color: RGBA, onChange: @escaping (RGBA) -> Void) {
        let panel = NSColorPanel.shared
        handler = nil
        panel.showsAlpha = true
        panel.isContinuous = true
        panel.color = color.nsColor
        handler = onChange
        panel.setTarget(self)
        panel.setAction(#selector(changed(_:)))
        panel.orderFront(nil)
    }

    @objc private func changed(_ sender: NSColorPanel) {
        handler?(RGBA(nsColor: sender.color))
    }
}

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

    var body: some View {
        Button {
            ColorPanelBridge.shared.open(color ?? .black, onChange: onChange)
        } label: {
            ZStack {
                Checkerboard()
                Rectangle().fill(Color(nsColor: (color ?? .clear).nsColor))
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Choose colour")
    }
}

struct HexField: View {
    var color: RGBA?
    var onChange: (RGBA) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $text)
            .textFieldStyle(.plain)
            .font(DS.fieldFont)
            .textCase(.uppercase)
            .focused($focused)
            .onSubmit(commit)
            .onAppear { text = color?.hex ?? "Mixed" }
            .onChange(of: color) { if !focused { text = color?.hex ?? "Mixed" } }
            .onChange(of: focused) { _, f in if !f { commit() } }
    }

    private func commit() {
        if var c = RGBA(hex: text) {
            c.a = color?.a ?? 1
            if c != color { onChange(c) }
        }
        text = color?.hex ?? "Mixed"
    }
}

/// Swatch + hex + opacity in one rounded field — the core of every fill, stroke and shadow row.
struct ColorField: View {
    var color: RGBA?
    var onChange: (RGBA) -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: DS.md) {
            ColorSwatch(color: color, onChange: onChange)
            HexField(color: color, onChange: onChange)
            Rectangle().fill(DS.hairline).frame(width: 0.5, height: 14)
            OpacityText(value: color?.a) { a in
                guard var c = color else { return }
                c.a = a
                onChange(c)
            }
        }
        .padding(.leading, 6)
        .padding(.trailing, 8)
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
            .onAppear { text = display }
            .onChange(of: value) { if !focused { text = display } }
            .onChange(of: focused) { _, f in if !f { commit() } }
    }

    private func commit() {
        if let v = MathExpression.evaluate(text.replacingOccurrences(of: "%", with: "")) {
            onChange(clamp(v / 100, 0, 1))
        }
        text = display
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
