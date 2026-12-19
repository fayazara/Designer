import Foundation

/// Figma's Basic adjustments for an image fill. Each runs from −100 to 100; 0 changes nothing.
nonisolated struct ImageAdjustments: Codable, Equatable, Hashable, Sendable {
    var exposure: Double = 0
    var contrast: Double = 0
    var saturation: Double = 0
    var temperature: Double = 0
    var tint: Double = 0
    var highlights: Double = 0
    var shadows: Double = 0

    static let zero = ImageAdjustments()
    static let range: ClosedRange<Double> = -100...100

    var isIdentity: Bool { self == .zero }

    /// The same values clamped to the supported range, with NaN treated as 0.
    var clamped: ImageAdjustments {
        func c(_ v: Double) -> Double { v.isNaN ? 0 : min(max(v, Self.range.lowerBound), Self.range.upperBound) }
        return ImageAdjustments(exposure: c(exposure), contrast: c(contrast), saturation: c(saturation),
                                temperature: c(temperature), tint: c(tint), highlights: c(highlights), shadows: c(shadows))
    }

    enum Channel: String, CaseIterable, Sendable {
        case exposure, contrast, saturation, temperature, tint, highlights, shadows
        var title: String { rawValue.capitalized }

        var keyPath: WritableKeyPath<ImageAdjustments, Double> {
            switch self {
            case .exposure: \.exposure
            case .contrast: \.contrast
            case .saturation: \.saturation
            case .temperature: \.temperature
            case .tint: \.tint
            case .highlights: \.highlights
            case .shadows: \.shadows
            }
        }
    }
}

nonisolated extension Paint {
    var adjustments: ImageAdjustments { (imageAdjust ?? .zero).clamped }
    /// 0, 90, 180 or 270.
    var rotationDegrees: Int { (((imageRotation ?? 0) / 90 % 4) + 4) % 4 * 90 }
    /// Image fill opacity, 0…1.
    var imageAlpha: Double { min(max(imageOpacity ?? 1, 0), 1) }
    /// True when the picture is drawn exactly as stored: no adjustments, rotation or opacity.
    var isPlainImage: Bool { adjustments.isIdentity && rotationDegrees == 0 && imageAlpha >= 0.999 }
    /// True when the bitmap itself changes (adjusted or turned), not just how it is composited.
    var needsProcessedImage: Bool { !adjustments.isIdentity || rotationDegrees != 0 }
}
