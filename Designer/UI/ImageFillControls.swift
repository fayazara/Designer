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

/// The scale mode of an image fill, plus its scale for the modes that have one.
struct ImageFillOptions: View {
    let paint: Paint
    var onMode: (ImageFillMode) -> Void
    var onScale: (Double) -> Void

    var body: some View {
        Columns {
            FieldMenu(title: paint.fillMode.title, icon: Self.icon(paint.fillMode),
                      options: ImageFillMode.allCases.map { ($0, $0.title) }, selection: paint.fillMode, onSelect: onMode)
                .help("Scale mode")
                .span(2)
            if paint.fillMode.usesScale {
                NumberField(icon: "arrow.up.left.and.arrow.down.right", value: (paint.tileScale * 100).rounded(), decimals: 0, suffix: "%", range: 1...1000) { v in
                    onScale(v / 100)
                }
                .help("Image scale")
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
