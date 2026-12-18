import AppKit
import SwiftUI

/// Spacing, radius and type tokens shared by every panel. Values follow the compact density
/// of native macOS sidebars: 4-pt base grid, 28-pt rows, 6/8/12 radii.
enum DS {
    // Spacing
    static let xxs: CGFloat = 2
    static let xs: CGFloat = 4
    static let sm: CGFloat = 6
    static let md: CGFloat = 8
    static let lg: CGFloat = 12
    static let xl: CGFloat = 16
    static let gutter: CGFloat = 14

    // Sizes
    static let rowHeight: CGFloat = 28
    static let fieldHeight: CGFloat = 26
    static let iconButton: CGFloat = 24
    static let swatch: CGFloat = 18

    // Radii
    static let radiusXS: CGFloat = 4
    static let radiusSM: CGFloat = 6
    static let radiusMD: CGFloat = 8
    static let radiusLG: CGFloat = 12

    // Type
    static let sectionFont = Font.system(size: 11.5, weight: .semibold)
    static let labelFont = Font.system(size: 11, weight: .medium)
    static let fieldFont = Font.system(size: 11.5).monospacedDigit()
    static let bodyFont = Font.system(size: 12)
    static let rowFont = Font.system(size: 12.5)
    static let captionFont = Font.system(size: 10.5)

    // Colours
    static var fieldFill: Color { Color(nsColor: .labelColor).opacity(0.055) }
    static var fieldFillHover: Color { Color(nsColor: .labelColor).opacity(0.085) }
    static var hairline: Color { Color(nsColor: .separatorColor).opacity(0.6) }
    static var hoverFill: Color { Color(nsColor: .labelColor).opacity(0.06) }
    static var secondary: Color { Color(nsColor: .secondaryLabelColor) }
    static var tertiary: Color { Color(nsColor: .tertiaryLabelColor) }
}

// MARK: - Section

struct InspectorSection<Content: View, Accessory: View>: View {
    let title: String
    @ViewBuilder var accessory: () -> Accessory
    @ViewBuilder var content: () -> Content

    init(_ title: String, @ViewBuilder accessory: @escaping () -> Accessory = { EmptyView() }, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.accessory = accessory
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.md) {
            HStack(spacing: DS.xs) {
                Text(title).font(DS.sectionFont)
                Spacer(minLength: 0)
                accessory()
            }
            .frame(height: 20)
            content()
        }
        .padding(.horizontal, DS.gutter)
        .padding(.top, DS.lg)
        .padding(.bottom, DS.lg + 2)
        .overlay(alignment: .bottom) {
            Rectangle().fill(DS.hairline).frame(height: 0.5).padding(.horizontal, DS.gutter)
        }
    }
}

// MARK: - Icon button

struct IconButton: View {
    let symbol: String
    var help: String = ""
    var isOn: Bool = false
    var size: CGFloat = DS.iconButton
    var weight: Font.Weight = .medium
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: weight))
                .foregroundStyle(isOn ? Color.accentColor : hovering ? Color.primary : DS.secondary)
                .frame(width: size, height: size)
                .background(
                    RoundedRectangle(cornerRadius: DS.radiusSM, style: .continuous)
                        .fill(isOn ? Color.accentColor.opacity(0.14) : hovering ? DS.hoverFill : .clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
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
        HStack(spacing: DS.xs) {
            Group {
                if let icon {
                    Image(systemName: icon).font(.system(size: 10, weight: .semibold))
                } else if let label {
                    Text(label).font(DS.labelFont)
                }
            }
            .foregroundStyle(DS.tertiary)
            .frame(minWidth: 12, alignment: .leading)
            .contentShape(Rectangle().inset(by: -4))
            .gesture(scrub)
            .onHover { inside in
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }

            TextField("", text: $text)
                .textFieldStyle(.plain)
                .font(DS.fieldFont)
                .focused($focused)
                .onSubmit(commit)
                .onExitCommand { text = display; focused = false }
                .onKeyPress(.upArrow) { bump(1); return .handled }
                .onKeyPress(.downArrow) { bump(-1); return .handled }
        }
        .padding(.horizontal, 7)
        .frame(height: DS.fieldHeight)
        .background(
            RoundedRectangle(cornerRadius: DS.radiusSM, style: .continuous)
                .fill(hovering && !focused ? DS.fieldFillHover : DS.fieldFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.radiusSM, style: .continuous)
                .strokeBorder(focused ? Color.accentColor : .clear, lineWidth: 1.5)
        )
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
            .clipShape(RoundedRectangle(cornerRadius: DS.radiusXS, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: DS.radiusXS, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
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

    var body: some View {
        HStack(spacing: DS.sm) {
            ColorSwatch(color: color, onChange: onChange)
            HexField(color: color, onChange: onChange)
            Spacer(minLength: 0)
            OpacityText(value: color?.a) { a in
                guard var c = color else { return }
                c.a = a
                onChange(c)
            }
        }
        .padding(.leading, 4)
        .padding(.trailing, 7)
        .frame(height: DS.fieldHeight)
        .background(RoundedRectangle(cornerRadius: DS.radiusSM, style: .continuous).fill(DS.fieldFill))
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
            .frame(width: 38)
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
                    if option.0 == selection { Label(option.1, systemImage: "checkmark") } else { Text(option.1) }
                }
            }
        } label: {
            HStack(spacing: DS.xs) {
                if let icon { Image(systemName: icon).font(.system(size: 10, weight: .semibold)).foregroundStyle(DS.tertiary) }
                Text(title).font(DS.bodyFont).lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(DS.tertiary)
            }
            .padding(.horizontal, 8)
            .frame(height: DS.fieldHeight)
            .background(RoundedRectangle(cornerRadius: DS.radiusSM, style: .continuous).fill(DS.fieldFill))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
    }
}

/// Segmented icon picker, e.g. text alignment.
struct IconSegments<Value: Hashable>: View {
    var options: [(Value, String, String)]  // value, symbol, help
    var selection: Value?
    var onSelect: (Value) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.0) { option in
                let on = option.0 == selection
                Button { onSelect(option.0) } label: {
                    Image(systemName: option.1)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(on ? Color.primary : DS.secondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: DS.fieldHeight - 4)
                        .background(
                            RoundedRectangle(cornerRadius: DS.radiusSM - 1, style: .continuous)
                                .fill(on ? Color(nsColor: .controlBackgroundColor) : .clear)
                                .shadow(color: .black.opacity(on ? 0.12 : 0), radius: 1, y: 0.5)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(option.2)
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: DS.radiusSM, style: .continuous).fill(DS.fieldFill))
    }
}

extension View {
    /// Two equal columns, the layout most inspector rows use.
    func inspectorColumns() -> some View { frame(maxWidth: .infinity) }
}
