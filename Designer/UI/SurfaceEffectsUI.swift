import SwiftUI

/// Rows and popovers for the surface effects (noise, texture) and progressive blur in the
/// Effects section and the effect-style editor. Each takes closures, so the same views edit a
/// layer's effects or a shared style's.

private let surfaceLabelWidth: CGFloat = 64

private func labelled<V: View>(_ title: String, @ViewBuilder _ field: () -> V) -> some View {
    HStack(spacing: DS.md) {
        Text(title).font(DS.bodyFont).foregroundStyle(DS.secondary).frame(width: surfaceLabelWidth, alignment: .leading)
        field()
    }
}

/// The field-shaped button that opens an effect's popover, with show/hide and remove beside it.
private struct EffectRowShell<Popover: View>: View {
    let title: String
    let icon: String
    let isEnabled: Bool
    let kind: String
    let toggle: () -> Void
    let remove: () -> Void
    @ViewBuilder var popover: () -> Popover
    @State private var presented = false
    @State private var hovering = false

    var body: some View {
        Columns {
            Button { presented = true } label: {
                HStack(spacing: DS.sm) {
                    Image(icon: icon).font(.system(size: 11)).foregroundStyle(DS.tertiary).frame(width: 14)
                    Text(title).font(DS.bodyFont).lineLimit(1)
                    Spacer(minLength: 0)
                    Image(icon: "slider.horizontal.3").font(.system(size: 10)).foregroundStyle(DS.tertiary)
                }
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity)
                .fieldChrome(hovering: hovering || presented)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
            }
            .buttonStyle(.plain)
            .help("Edit \(kind)")
            .opacity(isEnabled ? 1 : 0.5)
            .popover(isPresented: $presented, arrowEdge: .leading) { popover() }
            .span(2)
            CellButtonGroup(items: [
                (isEnabled ? "eye" : "eye.slash", isEnabled ? "Hide \(kind)" : "Show \(kind)", toggle),
                ("minus", "Remove \(kind)", remove),
            ])
        }
    }
}

// MARK: - Noise

struct NoiseEffectRow: View {
    let noise: NoiseEffect
    let update: (_ name: String, _ key: String, _ body: @escaping (inout NoiseEffect) -> Void) -> Void
    let remove: () -> Void

    var body: some View {
        EffectRowShell(title: "Noise", icon: "circle.dotted", isEnabled: noise.isEnabled, kind: "Noise",
                       toggle: { update("Toggle Noise", "") { $0.isEnabled.toggle() } }, remove: remove) {
            NoiseEditor(noise: noise, update: update)
        }
    }
}

private struct NoiseEditor: View {
    let noise: NoiseEffect
    let update: (_ name: String, _ key: String, _ body: @escaping (inout NoiseEffect) -> Void) -> Void

    var body: some View {
        VStack(spacing: DS.rowGap) {
            labelled("Type") {
                FieldMenu(title: noise.kind.title, options: NoiseEffect.Kind.allCases.map { ($0, $0.title) }, selection: noise.kind) { k in
                    update("Noise Type", "") { $0.kind = k }
                }
            }
            labelled("Size") {
                NumberField(label: "S", value: noise.size, range: 0.25...200, step: 0.25) { v in update("Noise Size", "size") { $0.size = v } }
            }
            labelled("Density") {
                NumberField(label: "D", value: noise.density * 100, decimals: 0, suffix: "%", range: 0...100) { v in
                    update("Noise Density", "density") { $0.density = v / 100 }
                }
            }
            labelled("Opacity") {
                NumberField(label: "O", value: noise.opacity * 100, decimals: 0, suffix: "%", range: 0...100) { v in
                    update("Noise Opacity", "opacity") { $0.opacity = v / 100 }
                }
            }
            if noise.kind != .multicolor {
                labelled(noise.kind == .duo ? "Color 1" : "Color") {
                    ColorField(color: noise.color) { c in update("Noise Color", "color") { $0.color = c } }
                }
            }
            if noise.kind == .duo {
                labelled("Color 2") {
                    ColorField(color: noise.secondColor) { c in update("Noise Color", "color2") { $0.secondColor = c } }
                }
            }
        }
        .padding(DS.lg)
        .frame(width: 244)
    }
}

// MARK: - Texture

struct TextureEffectRow: View {
    let texture: TextureEffect
    let update: (_ name: String, _ key: String, _ body: @escaping (inout TextureEffect) -> Void) -> Void
    let remove: () -> Void

    var body: some View {
        EffectRowShell(title: "Texture", icon: "square.grid.3x3", isEnabled: texture.isEnabled, kind: "Texture",
                       toggle: { update("Toggle Texture", "") { $0.isEnabled.toggle() } }, remove: remove) {
            VStack(spacing: DS.rowGap) {
                labelled("Size") {
                    NumberField(label: "S", value: texture.size, range: 0.25...200, step: 0.25) { v in update("Texture Size", "size") { $0.size = v } }
                }
                labelled("Radius") {
                    NumberField(label: "R", value: texture.radius, range: 0...200) { v in update("Texture Radius", "radius") { $0.radius = v } }
                }
                labelled("Clip") {
                    Toggle("Clip to shape", isOn: Binding(get: { texture.clipToShape }, set: { on in update("Texture Clip", "") { $0.clipToShape = on } }))
                        .toggleStyle(.checkbox)
                        .font(DS.bodyFont)
                    Spacer(minLength: 0)
                }
            }
            .padding(DS.lg)
            .frame(width: 244)
        }
    }
}

// MARK: - Blur amount

/// The amount of a layer or background blur: one radius, or, for a progressive blur, a start and
/// an end radius with the ramp's points in a popover.
struct BlurAmountRows: View {
    let blur: Blur
    let isEnabled: Bool
    let update: (_ name: String, _ key: String, _ body: @escaping (inout Blur) -> Void) -> Void
    @State private var presented = false

    var body: some View {
        Columns {
            if let ramp = blur.ramp {
                NumberField(label: "S", value: blur.radius, range: 0...500) { v in update("Blur", "r") { $0.radius = v } }
                    .help("Blur at the start point")
                NumberField(label: "E", value: ramp.endRadius, range: 0...500) { v in update("Blur", "e") { $0.ramp?.endRadius = v } }
                    .help("Blur at the end point")
                HStack(spacing: DS.xs) {
                    FieldMenu(title: "", icon: nil, options: [(false, "Uniform"), (true, "Progressive")], selection: true) { p in
                        if !p { update("Uniform Blur", "") { $0.ramp = nil } }
                    }
                    .frame(width: 0).hidden()
                    IconButton(symbol: "slider.horizontal.3", help: "Progressive blur direction", isOn: presented, stretch: true) { presented.toggle() }
                        .popover(isPresented: $presented, arrowEdge: .leading) { RampEditor(blur: blur, ramp: ramp, update: update) }
                }
            } else {
                NumberField(label: "B", value: blur.radius, range: 0...500) { v in update("Blur", "r") { $0.radius = v } }
                    .help("Blur")
                FieldMenu(title: "Uniform", options: [(false, "Uniform"), (true, "Progressive")], selection: false) { p in
                    if p { update("Progressive Blur", "") { $0.ramp = BlurRamp(endRadius: max($0.radius * 3, 16)) } }
                }
                .span(2)
            }
        }
        .opacity(isEnabled ? 1 : 0.5)
    }
}

private struct RampEditor: View {
    let blur: Blur
    let ramp: BlurRamp
    let update: (_ name: String, _ key: String, _ body: @escaping (inout Blur) -> Void) -> Void

    private func percent(_ v: CGFloat) -> Double { Double(v) * 100 }

    var body: some View {
        VStack(spacing: DS.rowGap) {
            labelled("Type") {
                FieldMenu(title: "Progressive", options: [(false, "Uniform"), (true, "Progressive")], selection: true) { p in
                    if !p { update("Uniform Blur", "") { $0.ramp = nil } }
                }
            }
            labelled("Start") {
                HStack(spacing: DS.column) {
                    NumberField(label: "X", value: percent(ramp.start.x), decimals: 0, suffix: "%", range: -100...200) { v in
                        update("Blur Start", "sx") { $0.ramp?.start.x = v / 100 }
                    }
                    NumberField(label: "Y", value: percent(ramp.start.y), decimals: 0, suffix: "%", range: -100...200) { v in
                        update("Blur Start", "sy") { $0.ramp?.start.y = v / 100 }
                    }
                }
            }
            labelled("End") {
                HStack(spacing: DS.column) {
                    NumberField(label: "X", value: percent(ramp.end.x), decimals: 0, suffix: "%", range: -100...200) { v in
                        update("Blur End", "ex") { $0.ramp?.end.x = v / 100 }
                    }
                    NumberField(label: "Y", value: percent(ramp.end.y), decimals: 0, suffix: "%", range: -100...200) { v in
                        update("Blur End", "ey") { $0.ramp?.end.y = v / 100 }
                    }
                }
            }
            Text("Points are a share of the layer's width and height.")
                .font(DS.captionFont).foregroundStyle(DS.tertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(DS.lg)
        .frame(width: 244)
    }
}
