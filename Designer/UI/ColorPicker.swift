import AppKit
import SwiftUI

// MARK: - HSB

/// Hue / saturation / brightness, all 0…1. The picker edits in HSB so hue survives when a
/// colour is dragged to grey or black (where RGB alone forgets it).
struct HSBA: Equatable {
    var h: Double
    var s: Double
    var b: Double
    var a: Double

    init(h: Double, s: Double, b: Double, a: Double) {
        self.h = h; self.s = s; self.b = b; self.a = a
    }

    init(_ c: RGBA) {
        let r = clamp(c.r, 0, 1), g = clamp(c.g, 0, 1), bl = clamp(c.b, 0, 1)
        let mx = max(r, g, bl), mn = min(r, g, bl), d = mx - mn
        var hue = 0.0
        if d > 0 {
            if mx == r { hue = ((g - bl) / d).truncatingRemainder(dividingBy: 6) }
            else if mx == g { hue = (bl - r) / d + 2 }
            else { hue = (r - g) / d + 4 }
            hue /= 6
            if hue < 0 { hue += 1 }
        }
        self.init(h: hue, s: mx == 0 ? 0 : d / mx, b: mx, a: c.a)
    }

    var rgba: RGBA {
        let h6 = (h >= 1 ? 0 : h) * 6
        let i = floor(h6), f = h6 - i
        let p = b * (1 - s), q = b * (1 - s * f), t = b * (1 - s * (1 - f))
        switch Int(i) % 6 {
        case 0: return RGBA(b, t, p, a)
        case 1: return RGBA(q, b, p, a)
        case 2: return RGBA(p, b, t, a)
        case 3: return RGBA(p, q, b, a)
        case 4: return RGBA(t, p, b, a)
        default: return RGBA(b, p, q, a)
        }
    }
}

extension RGBA {
    var swiftUI: Color { Color(.sRGB, red: r, green: g, blue: b, opacity: a) }
    var opaque: RGBA { withAlpha(1) }

    /// Eight-digit hex, used to persist recents.
    var hex8: String { hex + String(format: "%02X", Int((clamp(a, 0, 1) * 255).rounded())) }

    /// Rounded to 8-bit channels, so colours that look identical compare equal.
    var quantized: RGBA {
        func q(_ v: Double) -> Double { (clamp(v, 0, 1) * 255).rounded() / 255 }
        return RGBA(q(r), q(g), q(b), q(a))
    }
}

// MARK: - Recent colours

/// Colours the user has picked recently, newest first, shared by every picker.
@MainActor
final class RecentColors {
    static let shared = RecentColors()
    private let key = "RecentColors"
    private let limit = 9

    private(set) var colors: [RGBA]

    private init() {
        colors = (UserDefaults.standard.stringArray(forKey: key) ?? []).compactMap { RGBA(hex: $0) }
    }

    func add(_ color: RGBA) {
        let c = color.quantized
        colors.removeAll { $0.quantized == c }
        colors.insert(c, at: 0)
        if colors.count > limit { colors.removeLast(colors.count - limit) }
        UserDefaults.standard.set(colors.map(\.hex8), forKey: key)
    }

    /// A gentle starter palette, used to fill the row until there are enough recents.
    static let starters: [RGBA] = ["000000", "FFFFFF", "D9D9D9", "FF3B30", "FF9500", "FFCC00", "34C759", "0A84FF", "AF52DE"]
        .compactMap { RGBA(hex: $0) }
}

// MARK: - Picker

/// The colour picker shown in a popover from any swatch: a saturation/brightness pad, hue and
/// opacity sliders, an eyedropper, hex + opacity fields and a row of recent colours.
struct ColorPickerView: View {
    var color: RGBA
    var onChange: (RGBA) -> Void

    @State private var hsba = HSBA(h: 0, s: 0, b: 0, a: 1)
    /// The last colour this picker emitted, so echoes of our own edits don't reset the hue.
    @State private var lastEmitted: RGBA?
    @State private var swatches: [RGBA] = []

    static let width: CGFloat = 232

    var body: some View {
        VStack(spacing: 14) {
            SaturationBrightnessPad(hsba: hsba) { s, b in
                set { $0.s = s; $0.b = b }
            }
            .frame(height: 164)

            HStack(spacing: 12) {
                EyedropperButton { picked in
                    var c = picked
                    c.a = hsba.a
                    apply(HSBA(c))
                }
                VStack(spacing: 10) {
                    ColorSlider(value: hsba.h, track: AnyShapeStyle(Self.hueGradient), thumb: HSBA(h: hsba.h, s: 1, b: 1, a: 1).rgba) { h in
                        set { $0.h = min(h, 0.9999) }
                    }
                    ColorSlider(value: hsba.a, track: AnyShapeStyle(LinearGradient(colors: [hsba.rgba.withAlpha(0).swiftUI, hsba.rgba.opaque.swiftUI], startPoint: .leading, endPoint: .trailing)), thumb: hsba.rgba, checkered: true) { a in
                        set { $0.a = a }
                    }
                }
            }

            ValueFields(color: hsba.rgba) { apply(HSBA($0)) }

            SwatchRow(colors: swatches, current: hsba.rgba) { c in apply(HSBA(c)) }
        }
        .padding(14)
        .frame(width: Self.width)
        .onAppear {
            hsba = HSBA(color)
            swatches = Self.rowColors()
        }
        .onChange(of: color) { _, new in
            // Only resync for edits made elsewhere (hex field in the inspector, undo, …).
            if let last = lastEmitted, last.quantized == new.quantized { return }
            var next = HSBA(new)
            if next.s == 0 || next.b == 0 { next.h = hsba.h }
            hsba = next
        }
    }

    private static func rowColors() -> [RGBA] {
        var row = RecentColors.shared.colors
        for c in RecentColors.starters where row.count < 9 && !row.contains(where: { $0.quantized == c.quantized }) {
            row.append(c)
        }
        return Array(row.prefix(9))
    }

    private func set(_ change: (inout HSBA) -> Void) {
        var next = hsba
        change(&next)
        apply(next)
    }

    private func apply(_ next: HSBA) {
        var next = next
        // Keep the hue when the new colour has none (grey / black), so the pad doesn't jump.
        if (next.s == 0 || next.b == 0) && next.h == 0 { next.h = hsba.h }
        hsba = next
        let c = next.rgba
        lastEmitted = c
        onChange(c)
    }

    static let hueGradient = LinearGradient(
        colors: (0...6).map { Color(hue: Double($0) / 6, saturation: 1, brightness: 1) },
        startPoint: .leading, endPoint: .trailing)
}

// MARK: Pieces

extension EnvironmentValues {
    /// The editor whose selection outline hides while a colour is dragged in a picker.
    @Entry var colorDragEditor: Editor?
}

extension View {
    /// Reports a colour drag, including one that is cancelled or whose picker closes midway.
    fileprivate func reportsColorDrag(_ dragging: Bool) -> some View { modifier(ColorDragReporter(dragging: dragging)) }
}

private struct ColorDragReporter: ViewModifier {
    var dragging: Bool
    @Environment(\.colorDragEditor) private var editor

    func body(content: Content) -> some View {
        content
            .onChange(of: dragging) { _, now in editor?.isDraggingColor = now }
            .onDisappear { if dragging { editor?.isDraggingColor = false } }
    }
}

private struct SaturationBrightnessPad: View {
    var hsba: HSBA
    var onChange: (Double, Double) -> Void
    @GestureState private var dragging = false

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let hue = HSBA(h: hsba.h, s: 1, b: 1, a: 1).rgba.swiftUI
            ZStack {
                LinearGradient(colors: [.white, hue], startPoint: .leading, endPoint: .trailing)
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
            .overlay {
                Thumb(color: hsba.rgba.opaque, size: 16)
                    .position(x: hsba.s * size.width, y: (1 - hsba.b) * size.height)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($dragging) { _, state, _ in state = true }
                    .onChanged { g in
                        onChange(clamp(g.location.x / size.width, 0, 1), clamp(1 - g.location.y / size.height, 0, 1))
                    }
            )
        }
        .reportsColorDrag(dragging)
    }
}

private struct ColorSlider: View {
    var value: Double
    var track: AnyShapeStyle
    var thumb: RGBA
    var checkered = false
    var onChange: (Double) -> Void
    @GestureState private var dragging = false

    private let height: CGFloat = 12
    private let thumbSize: CGFloat = 16

    var body: some View {
        GeometryReader { geo in
            // Inset so the thumb never hangs past the track's rounded ends.
            let inset = thumbSize / 2
            let usable = max(geo.size.width - inset * 2, 1)
            ZStack {
                if checkered { Checkerboard() }
                Capsule().fill(track)
            }
            .clipShape(Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
            .frame(height: height)
            .frame(maxHeight: .infinity)
            .overlay {
                Thumb(color: thumb, size: thumbSize, checkered: checkered)
                    .position(x: inset + value * usable, y: geo.size.height / 2)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($dragging) { _, state, _ in state = true }
                    .onChanged { g in onChange(clamp((g.location.x - inset) / usable, 0, 1)) }
            )
        }
        .frame(height: thumbSize)
        .reportsColorDrag(dragging)
    }
}

private struct Thumb: View {
    var color: RGBA
    var size: CGFloat
    var checkered = false

    var body: some View {
        ZStack {
            if checkered && color.a < 0.999 { Checkerboard() }
            Circle().fill(color.swiftUI)
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(.white, lineWidth: 2.5))
        .shadow(color: .black.opacity(0.25), radius: 2, y: 0.5)
        .shadow(color: .black.opacity(0.12), radius: 0.5)
        .allowsHitTesting(false)
    }
}

private struct EyedropperButton: View {
    var onPick: (RGBA) -> Void
    @State private var hovering = false

    var body: some View {
        Button {
            NSColorSampler().show { picked in
                guard let picked else { return }
                Task { @MainActor in onPick(RGBA(nsColor: picked)) }
            }
        } label: {
            Image(systemName: "eyedropper")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(hovering ? Color.primary : DS.secondary)
                .frame(width: 32, height: 32)
                .background(Circle().fill(hovering ? DS.fieldFillHover : DS.fieldFill))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Pick a colour from the screen")
    }
}

private struct ValueFields: View {
    var color: RGBA
    var onChange: (RGBA) -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: DS.sm) {
            Text("#").font(DS.fieldFont).foregroundStyle(DS.tertiary)
            HexField(color: color, onChange: onChange)
            Rectangle().fill(DS.hairline).frame(width: 0.5, height: 14)
            OpacityText(value: color.a) { onChange(color.withAlpha($0)) }
        }
        .padding(.horizontal, 10)
        .frame(height: DS.fieldHeight)
        .fieldChrome(hovering: hovering)
        .onHover { hovering = $0 }
    }
}

private struct SwatchRow: View {
    var colors: [RGBA]
    var current: RGBA
    var onPick: (RGBA) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(colors.enumerated()), id: \.offset) { _, c in
                SwatchDot(color: c, isCurrent: c.quantized == current.quantized) { onPick(c) }
                    .frame(maxWidth: .infinity)
            }
        }
    }
}

private struct SwatchDot: View {
    var color: RGBA
    var isCurrent: Bool
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            ZStack {
                if color.a < 0.999 { Checkerboard() }
                Circle().fill(color.swiftUI)
            }
            .frame(width: 18, height: 18)
            .clipShape(Circle())
            .overlay(Circle().strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
            .padding(2.5)
            .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: 1.5).opacity(isCurrent ? 1 : 0))
            .scaleEffect(hovering && !isCurrent ? 1.12 : 1)
            .animation(.snappy(duration: 0.15), value: hovering)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("#" + color.hex)
    }
}
