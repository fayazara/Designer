import SwiftUI

/// The first row of an image fill: a thumbnail of the picture and a button to swap it.
struct ImageFillField: View {
    @Bindable var editor: Editor
    let paint: Paint
    let index: Int
    @State private var hovering = false

    var body: some View {
        let image = ImageCache.image(paint.imageRef, in: editor.document)
        Button { editor.chooseImageFill(index: index) } label: {
            HStack(spacing: DS.md) {
                ZStack {
                    Rectangle().fill(DS.fieldFillHover)
                    if let image { Image(nsImage: image).resizable().scaledToFill() }
                }
                .frame(width: DS.swatch, height: DS.swatch)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
                Text(image == nil ? "Choose image…" : "Replace image…")
                    .font(DS.bodyFont)
                    .foregroundStyle(image == nil ? DS.secondary : Color.primary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.leading, 6)
            .padding(.trailing, 8)
            .frame(maxWidth: .infinity)
            .fieldChrome(hovering: hovering)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Choose a different image")
    }
}

/// How an image fill sits (scale mode and scale), how it is turned and faded, and a button to
/// the picture's adjustments.
struct ImageFillOptions: View {
    @Bindable var editor: Editor
    let index: Int
    let paint: Paint
    @State private var adjusting = false

    private func update(_ name: String, key: String = "", _ body: @escaping (inout Paint) -> Void) {
        let i = index
        editor.updateSelection(key: key.isEmpty ? "" : "fill\(i)\(key)", name: name) { n in
            guard i < n.fills.count else { return }
            body(&n.fills[i])
        }
    }

    var body: some View {
        VStack(spacing: DS.rowGap) {
            Columns {
                FieldMenu(title: paint.fillMode.title, icon: Self.icon(paint.fillMode),
                          options: ImageFillMode.allCases.map { ($0, $0.title) }, selection: paint.fillMode) { mode in
                    update("Image Scale Mode") { $0.imageMode = mode; $0.imageCrop = nil }
                }
                .help("Scale mode")
                .span(2)
                if paint.fillMode.usesScale {
                    NumberField(icon: "arrow.up.left.and.arrow.down.right", value: (paint.tileScale * 100).rounded(), decimals: 0, suffix: "%", range: 1...1000) { v in
                        update("Image Scale", key: "s") { $0.imageScale = v / 100; $0.imageCrop = nil }
                    }
                    .help("Image scale")
                }
            }
            Columns {
                NumberField(icon: "circle.lefthalf.filled", value: (paint.imageAlpha * 100).rounded(), decimals: 0, suffix: "%", range: 0...100) { v in
                    update("Image Opacity", key: "o") { $0.imageOpacity = v >= 100 ? nil : v / 100 }
                }
                .help("Image opacity")
                CellButton(symbol: "rotate.right", help: paint.rotationDegrees == 0 ? "Rotate 90°" : "Rotate 90° (now \(paint.rotationDegrees)°)", isOn: paint.rotationDegrees != 0) {
                    update("Rotate Image") { $0.imageRotation = (($0.rotationDegrees + 90) % 360) == 0 ? nil : ($0.rotationDegrees + 90) % 360 }
                }
                CellButton(symbol: "slider.horizontal.3", help: "Image adjustments", isOn: !paint.adjustments.isIdentity || adjusting) { adjusting = true }
                    .popover(isPresented: $adjusting, arrowEdge: .leading) {
                        ImageAdjustmentsEditor(adjustments: paint.adjustments) { channel, value in
                            update("Image Adjustment", key: "adj\(channel.rawValue)") { p in
                                var a = p.imageAdjust ?? .zero
                                a[keyPath: channel.keyPath] = value
                                p.imageAdjust = a.isIdentity ? nil : a
                            }
                        } onReset: {
                            update("Reset Image Adjustments") { $0.imageAdjust = nil }
                        }
                    }
            }
        }
    }

    private static func icon(_ mode: ImageFillMode) -> String {
        switch mode {
        case .fill: "rectangle.fill"
        case .fit: "rectangle.inset.filled"
        case .crop: "crop"
        case .tile: "square.grid.2x2"
        }
    }
}

/// Exposure, Contrast, Saturation, Temperature, Tint, Highlights and Shadows, each −100…100.
struct ImageAdjustmentsEditor: View {
    let adjustments: ImageAdjustments
    var onChange: (ImageAdjustments.Channel, Double) -> Void
    var onReset: () -> Void

    var body: some View {
        VStack(spacing: DS.lg) {
            ForEach(ImageAdjustments.Channel.allCases, id: \.self) { channel in
                let value = adjustments[keyPath: channel.keyPath]
                HStack(spacing: DS.md) {
                    Text(channel.title).font(DS.bodyFont).foregroundStyle(DS.secondary).frame(width: 74, alignment: .leading)
                    Slider(value: Binding(get: { value }, set: { onChange(channel, $0.rounded()) }), in: ImageAdjustments.range)
                        .controlSize(.small)
                    Text("\(Int(value))").font(DS.fieldFont).frame(width: 30, alignment: .trailing)
                        .foregroundStyle(value == 0 ? DS.tertiary : Color.primary)
                }
            }
            HStack {
                Spacer()
                Button("Reset", action: onReset)
                    .font(DS.captionFont)
                    .buttonStyle(.link)
                    .disabled(adjustments.isIdentity)
            }
        }
        .padding(14)
        .frame(width: 280)
    }
}
