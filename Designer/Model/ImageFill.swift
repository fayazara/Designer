import CoreGraphics
import Foundation

/// How an image fill sits in its shape.
nonisolated enum ImageFillMode: String, Codable, CaseIterable, Sendable {
    /// Covers the shape, cropping the overflow.
    case fill
    /// Shows the whole image inside the shape.
    case fit
    /// Natural size, centred; the scale grows or shrinks it and the shape crops it.
    case crop
    /// Repeats at natural size times the scale, starting from the shape's top left.
    case tile

    var title: String {
        switch self {
        case .fill: "Fill"
        case .fit: "Fit"
        case .crop: "Crop"
        case .tile: "Tile"
        }
    }

    var usesScale: Bool { self == .crop || self == .tile }
}

/// Where an image lands inside a shape's local rect. Pure, so the canvas, PDF and SVG
/// exporters all place images identically.
nonisolated enum ImageFillLayout: Equatable {
    /// The whole image drawn into this rect (it may overflow the shape, which clips it).
    case single(CGRect)
    /// The image repeats in cells of `size`, with one cell's top-left at `origin`.
    case tiled(size: CGSize, origin: CGPoint)

    static func layout(mode: ImageFillMode, imageSize: CGSize, in bounds: CGRect, scale: Double = 1, crop: CGRect? = nil) -> ImageFillLayout {
        if mode == .crop, let c = crop, c.width > 0, c.height > 0 {
            return .single(CGRect(x: bounds.minX + c.minX * bounds.width, y: bounds.minY + c.minY * bounds.height,
                                  width: c.width * bounds.width, height: c.height * bounds.height))
        }
        let iw = imageSize.width, ih = imageSize.height
        guard iw > 0, ih > 0, bounds.width > 0, bounds.height > 0 else { return .single(bounds) }
        let k = scale.isFinite ? max(CGFloat(scale), 0.01) : 1
        switch mode {
        case .fill, .fit:
            let sx = bounds.width / iw, sy = bounds.height / ih
            let s = mode == .fill ? max(sx, sy) : min(sx, sy)
            return .single(centered(CGSize(width: iw * s, height: ih * s), in: bounds))
        case .crop:
            return .single(centered(CGSize(width: iw * k, height: ih * k), in: bounds))
        case .tile:
            return .tiled(size: CGSize(width: iw * k, height: ih * k), origin: bounds.origin)
        }
    }

    private static func centered(_ size: CGSize, in bounds: CGRect) -> CGRect {
        CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
    }

    /// Origins of the tile cells that touch `area`, capped so a tiny scale can't run away.
    static func tileOrigins(size: CGSize, origin: CGPoint, covering area: CGRect, limit: Int = 20_000) -> [CGPoint] {
        guard size.width > 0, size.height > 0, !area.isNull, !area.isEmpty else { return [] }
        let x0 = Int(floor((area.minX - origin.x) / size.width)), x1 = Int(ceil((area.maxX - origin.x) / size.width))
        let y0 = Int(floor((area.minY - origin.y) / size.height)), y1 = Int(ceil((area.maxY - origin.y) / size.height))
        guard (x1 - x0) * (y1 - y0) <= limit else { return [] }
        var out: [CGPoint] = []
        for j in y0..<max(y1, y0) { for i in x0..<max(x1, x0) {
            out.append(CGPoint(x: origin.x + CGFloat(i) * size.width, y: origin.y + CGFloat(j) * size.height))
        } }
        return out
    }
}

extension Paint {
    nonisolated var fillMode: ImageFillMode { imageMode ?? .fill }
    nonisolated var tileScale: Double { imageScale ?? 1 }

    /// An image fill for an asset already stored in the document.
    nonisolated static func image(_ ref: UUID, mode: ImageFillMode = .fill) -> Paint {
        var p = Paint(.white)
        p.kind = .image
        p.imageRef = ref
        p.imageMode = mode
        return p
    }
}

extension Node {
    /// Every asset this layer refers to: its picture and any image fills.
    nonisolated var assetRefs: [UUID] { (imageRef.map { [$0] } ?? []) + fills.compactMap { $0.kind == .image ? $0.imageRef : nil } }

    /// Pictures the layer still needs while editing: a fill switched to solid can be switched
    /// back to its image, so its picture counts too.
    nonisolated var keptAssetRefs: [UUID] { (imageRef.map { [$0] } ?? []) + fills.compactMap(\.imageRef) }

    mutating func remapAssets(_ map: [UUID: UUID]) {
        if let ref = imageRef { imageRef = map[ref] ?? ref }
        for i in fills.indices { if let ref = fills[i].imageRef { fills[i].imageRef = map[ref] ?? ref } }
    }

    /// True for a layer that currently clips the siblings above it.
    nonisolated var isActiveMask: Bool { isMask == true && isVisible }
}

extension DesignDocument {
    /// Stores picture bytes and returns their asset id, reusing an identical asset already here.
    mutating func addAsset(_ data: Data) -> UUID {
        if let same = assets.first(where: { $0.value.count == data.count && $0.value == data })?.key { return same }
        let id = UUID()
        assets[id] = data
        return id
    }
}
