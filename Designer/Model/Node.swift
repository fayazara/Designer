import CoreGraphics
import CoreText
import Foundation

nonisolated enum NodeKind: String, Codable, CaseIterable, Sendable {
    case frame, group, rectangle, ellipse, polygon, star, line, arrow, path, text, image

    var displayName: String {
        switch self {
        case .frame: "Frame"
        case .group: "Group"
        case .rectangle: "Rectangle"
        case .ellipse: "Ellipse"
        case .polygon: "Polygon"
        case .star: "Star"
        case .line: "Line"
        case .arrow: "Arrow"
        case .path: "Vector"
        case .text: "Text"
        case .image: "Image"
        }
    }

    var symbol: String {
        switch self {
        case .frame: "number"
        case .group: "square.on.square.dashed"
        case .rectangle: "rectangle"
        case .ellipse: "circle"
        case .polygon: "triangle"
        case .star: "star"
        case .line: "line.diagonal"
        case .arrow: "arrow.up.right"
        case .path: "point.bottomleft.forward.to.point.topright.scurvepath"
        case .text: "textformat"
        case .image: "photo"
        }
    }

    /// Kinds whose geometry is a vector path stored in node-local coordinates.
    var isPathBased: Bool { self == .line || self == .arrow || self == .path }
    var isContainer: Bool { self == .frame || self == .group }
    var supportsCornerRadius: Bool { self == .rectangle || self == .frame || self == .image || self == .path || self == .polygon || self == .star || self == .ellipse }
}

/// How a boolean layer combines its children. A boolean is a `.group` node with this set, so
/// every group code path (moving, scaling, flipping, ungrouping, nesting) keeps working; only
/// drawing, hit-testing and bounds differ.
nonisolated enum BooleanOp: String, Codable, CaseIterable, Identifiable, Sendable {
    case union, subtract, intersect, exclude

    var id: String { rawValue }
    var title: String { rawValue.capitalized }

    /// Icon name (an SF Symbol name remapped to a Hugeicon, see Hugeicons.swift).
    var symbol: String { "boolean.\(rawValue)" }

    /// Figma's shortcuts.
    var shortcut: String {
        switch self {
        case .union: "⌥⇧U"
        case .subtract: "⌥⇧S"
        case .intersect: "⌥⇧I"
        case .exclude: "⌥⇧X"
        }
    }
}

nonisolated enum PaintKind: String, Codable, CaseIterable, Sendable {
    case solid, linear, radial, angular, diamond, image
    var title: String {
        switch self {
        case .solid: "Solid"
        case .linear: "Linear"
        case .radial: "Radial"
        case .angular: "Angular"
        case .diamond: "Diamond"
        case .image: "Image"
        }
    }
}

nonisolated struct GradientStop: Codable, Equatable, Sendable {
    var position: Double
    var color: RGBA
}

nonisolated struct Paint: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var kind: PaintKind = .solid
    var color: RGBA
    var stops: [GradientStop] = []
    /// Gradient direction in degrees; 90 runs top → bottom.
    var angle: Double = 90
    var isEnabled = true
    /// Image fills: the asset in `DesignDocument.assets`, how it is placed and its scale for
    /// crop and tile (see `ImageFillMode`). Optional so older documents still decode.
    var imageRef: UUID?
    var imageMode: ImageFillMode?
    var imageScale: Double?
    /// Image fills (Figma's Basic adjustments, opacity and 90° rotation); see `ImageAdjustments`.
    var imageAdjust: ImageAdjustments?
    var imageOpacity: Double?
    var imageRotation: Int?
    /// Crop mode: where the picture sits, as a rect in the layer's unit square (so (0,0,1,1)
    /// stretches it to the layer). Nil centres it at its scale. Optional so older documents decode.
    var imageCrop: CGRect?
    /// Gradient handles (`GradientHandles`); nil uses the kind's default placement.
    var handles: GradientHandles?
    /// The colour style this solid fill follows; nil when it holds its own colour. Optional so
    /// older documents still decode.
    var styleID: UUID?
    /// How this paint composites over the paints beneath it in the same layer (Figma's per-fill
    /// blend). Nil is normal. Optional so older documents still decode.
    var blendMode: BlendMode?

    init(_ color: RGBA) { self.color = color }

    /// The lowest and highest opacity the paint can show; a picture's own pixels aren't looked at.
    var opacityRange: ClosedRange<Double> {
        switch kind {
        case .solid: return color.a...color.a
        case .image: return (imageOpacity ?? 1)...(imageOpacity ?? 1)
        default:
            let a = gradientStops.map(\.color.a)
            return (a.min() ?? 1)...(a.max() ?? 1)
        }
    }

    var gradientStops: [GradientStop] {
        stops.count >= 2 ? stops : [GradientStop(position: 0, color: color), GradientStop(position: 1, color: color.withAlpha(0))]
    }
}

nonisolated enum StrokeAlign: String, Codable, CaseIterable, Sendable {
    case inside, center, outside
    var title: String { rawValue.capitalized }
}

nonisolated struct Stroke: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var color: RGBA = .black
    var width: Double = 1
    var align: StrokeAlign = .inside
    var dash: Double = 0
    var isEnabled = true
    /// End caps and corner joins; nil uses the default for the layer (round for paths,
    /// butt and miter for shapes). Optional so older documents still decode.
    var cap: StrokeCap? = nil
    var join: StrokeJoin? = nil
    /// The colour style this stroke follows; nil when it holds its own colour.
    var styleID: UUID? = nil
    /// A gradient (or picture) the stroke is painted with instead of `color`. Nil is a solid
    /// stroke. Optional so older documents still decode.
    var paint: Paint? = nil

    func resolvedCap(pathBased: Bool) -> StrokeCap { cap ?? (pathBased ? .round : .butt) }
    func resolvedJoin(pathBased: Bool) -> StrokeJoin { join ?? (pathBased ? .round : .miter) }
}

nonisolated enum StrokeCap: String, Codable, CaseIterable, Sendable {
    case butt, round, square
    var title: String {
        switch self {
        case .butt: "No Cap"
        case .round: "Round Cap"
        case .square: "Square Cap"
        }
    }
    var icon: String { "stroke.cap.\(rawValue)" }
    var cg: CGLineCap {
        switch self {
        case .butt: .butt
        case .round: .round
        case .square: .square
        }
    }
}

nonisolated enum StrokeJoin: String, Codable, CaseIterable, Sendable {
    case miter, round, bevel
    var title: String {
        switch self {
        case .miter: "Miter Join"
        case .round: "Round Join"
        case .bevel: "Bevel Join"
        }
    }
    var icon: String { "stroke.join.\(rawValue)" }
    var cg: CGLineJoin {
        switch self {
        case .miter: .miter
        case .round: .round
        case .bevel: .bevel
        }
    }
}

nonisolated struct Shadow: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var color: RGBA = .shadowDefault
    var x: Double = 0
    var y: Double = 4
    var blur: Double = 12
    var isInner = false
    var isEnabled = true
    /// Grows (or, negative, shrinks) the shape that casts the shadow, like CSS box-shadow spread.
    /// Optional so older documents still decode.
    var spread: Double?
    /// How the shadow composites with what lies beneath it; nil is normal.
    var blendMode: BlendMode?
    /// A drop shadow that also shows through the layer's see-through parts; by default it is cut
    /// out there. Optional so older documents still decode.
    var showsBehind: Bool?

    /// The outline that casts this shadow: the layer's shape grown by the spread for a drop
    /// shadow, shrunk by it for an inner one (whose shadow is cast by everything outside).
    func caster(_ path: CGPath) -> CGPath {
        let s = CGFloat(spread ?? 0) * (isInner ? -1 : 1)
        guard abs(s) > 0.001, !path.isEmpty else { return path }
        let ring = path.copy(strokingWithWidth: abs(s) * 2, lineCap: .round, lineJoin: .miter, miterLimit: 10)
        return s > 0 ? path.union(ring) : path.subtracting(ring)
    }
}

nonisolated enum Marker: String, Codable, CaseIterable, Sendable {
    /// `lineArrow` is Figma's: two arms at 45° that scale with the stroke, however thin.
    case none, arrow, lineArrow, triangle, circle
    var title: String { self == .lineArrow ? "Line Arrow" : rawValue.capitalized }
}

nonisolated enum BlendMode: String, Codable, CaseIterable, Sendable {
    case normal, multiply, screen, overlay, darken, lighten, colorDodge, colorBurn, softLight, hardLight, difference, exclusion
    case hue, saturation, color, luminosity, plusLighter, plusDarker

    var title: String {
        switch self {
        case .colorDodge: "Color Dodge"
        case .colorBurn: "Color Burn"
        case .softLight: "Soft Light"
        case .hardLight: "Hard Light"
        case .plusLighter: "Plus Lighter"
        case .plusDarker: "Plus Darker"
        default: rawValue.capitalized
        }
    }

    var cgBlendMode: CGBlendMode {
        switch self {
        case .normal: .normal
        case .multiply: .multiply
        case .screen: .screen
        case .overlay: .overlay
        case .darken: .darken
        case .lighten: .lighten
        case .colorDodge: .colorDodge
        case .colorBurn: .colorBurn
        case .softLight: .softLight
        case .hardLight: .hardLight
        case .difference: .difference
        case .exclusion: .exclusion
        case .hue: .hue
        case .saturation: .saturation
        case .color: .color
        case .luminosity: .luminosity
        case .plusLighter: .plusLighter
        case .plusDarker: .plusDarker
        }
    }

    var css: String {
        switch self {
        case .colorDodge: "color-dodge"
        case .colorBurn: "color-burn"
        case .softLight: "soft-light"
        case .hardLight: "hard-light"
        case .plusLighter: "plus-lighter"
        case .plusDarker: "plus-darker"
        default: rawValue
        }
    }
}

nonisolated enum TextAlign: String, Codable, CaseIterable, Sendable { case left, center, right }
/// Auto width, Fixed width (wraps, height follows the text) and Fixed size (both dimensions are
/// the layer's own, so vertical alignment and truncation apply).
nonisolated enum TextSizing: String, Codable, Sendable {
    case autoWidth, fixedWidth, fixedSize

    /// Does the text wrap at the layer's width?
    var wraps: Bool { self != .autoWidth }
}

nonisolated struct TextStyle: Codable, Equatable, Hashable, Sendable {
    var fontFamily = TextStyle.systemFamily
    var fontSize: Double = 16
    var weight: Int = 400
    var italic = false
    var align: TextAlign = .left
    /// Line height as a multiple of the font size; 0 means automatic.
    var lineHeight: Double = 0
    /// Letter spacing in points.
    var letterSpacing: Double = 0
    var sizing: TextSizing = .autoWidth
    var underline = false
    /// Optional so documents saved before strikethrough existed still decode.
    var strikethrough: Bool?
    /// Type details (see TextTypography.swift). All optional so older documents decode unchanged.
    var paragraphSpacing: Double?
    var paragraphIndent: Double?
    var textCase: TextCase?
    var list: TextListKind?
    var verticalAlign: TextVerticalAlign?
    var truncate: Bool?
    var maxLines: Int?
    var openType: OpenTypeFeatures?

    static let systemFamily = "System"
}

/// A part of a path point: the anchor or one of its handles.
nonisolated enum PathPart: Sendable { case anchor, inC, outC }

/// How a point's two handles follow each other when one is dragged.
nonisolated enum PathMirror: String, Codable, CaseIterable, Sendable {
    case none, angle, angleAndLength
    var title: String {
        switch self {
        case .none: "No Mirroring"
        case .angle: "Mirror Angle"
        case .angleAndLength: "Mirror Angle and Length"
        }
    }
}

nonisolated struct PathPoint: Codable, Equatable, Sendable {
    var p: CGPoint
    var inC: CGPoint?
    var outC: CGPoint?
    /// Explicit mirroring; nil infers it from the handles (see `effectiveMirror`).
    var mirror: PathMirror?
    /// This corner's own radius; nil follows the layer's `cornerRadius`.
    var cornerRadius: Double?

    init(_ p: CGPoint, inC: CGPoint? = nil, outC: CGPoint? = nil, mirror: PathMirror? = nil, cornerRadius: Double? = nil) {
        self.p = p; self.inC = inC; self.outC = outC; self.mirror = mirror; self.cornerRadius = cornerRadius
    }

    var isSmooth: Bool { inC != nil || outC != nil }

    /// The mirroring in effect: the stored choice, or what the handles look like. Handles
    /// pointing in opposite directions mirror their angle, and their length too when equal.
    var effectiveMirror: PathMirror {
        if let mirror { return mirror }
        guard let i = inC, let o = outC else { return .none }
        let a = i - p, b = o - p
        let la = a.length, lb = b.length
        guard la > 0.001, lb > 0.001 else { return .none }
        let cross = (a.x * b.y - a.y * b.x) / (la * lb)
        let dot = (a.x * b.x + a.y * b.y) / (la * lb)
        guard abs(cross) < 0.01, dot < 0 else { return .none }
        return abs(la - lb) < max(0.01, 0.005 * max(la, lb)) ? .angleAndLength : .angle
    }

    func offset(by d: CGPoint) -> PathPoint {
        PathPoint(p + d, inC: inC.map { $0 + d }, outC: outC.map { $0 + d }, mirror: mirror, cornerRadius: cornerRadius)
    }

    /// Moves the point with its layer as that is resized; like the layer's, its radius stays.
    func scaled(sx: CGFloat, sy: CGFloat) -> PathPoint {
        func s(_ q: CGPoint) -> CGPoint { CGPoint(x: q.x * sx, y: q.y * sy) }
        return PathPoint(s(p), inC: inC.map(s), outC: outC.map(s), mirror: mirror, cornerRadius: cornerRadius)
    }

    /// Moves one handle to `c`; the other follows according to `mode`.
    mutating func setHandle(_ part: PathPart, to c: CGPoint, mode: PathMirror) {
        let isOut = part == .outC
        if isOut { outC = c } else { inC = c }
        guard let other = isOut ? inC : outC, mode != .none else { return }
        let d = c - p
        let len = mode == .angleAndLength ? d.length : (other - p).length
        guard d.length > 0.0001 else {
            if mode == .angleAndLength { if isOut { inC = p } else { outC = p } }
            return
        }
        let mirrored = p - d / d.length * len
        if isOut { inC = mirrored } else { outC = mirrored }
    }

    /// Applies a mirroring choice to the handles that exist, creating them for a corner
    /// point so it has something to mirror.
    mutating func applyMirror(_ mode: PathMirror, prev: CGPoint?, next: CGPoint?) {
        mirror = mode
        guard mode != .none else { return }
        switch (inC, outC) {
        case let (i?, o?):
            var u = (o - p) - (i - p)
            if u.length < 0.0001 { u = o - p }
            guard u.length > 0.0001 else { return }
            u = u / u.length
            let li = (i - p).length, lo = (o - p).length
            let avg = (li + lo) / 2
            outC = p + u * (mode == .angleAndLength ? avg : lo)
            inC = p - u * (mode == .angleAndLength ? avg : li)
        case let (i?, nil):
            outC = p * 2 - i
        case let (nil, o?):
            inC = p * 2 - o
        case (nil, nil):
            let a = prev ?? p, b = next ?? p
            let t = (b - a) / 4
            guard t.length > 0.001 else { return }
            inC = p - t
            outC = p + t
        }
    }
}

/// A vector outline: one or more contours stored back to back in `points`.
///
/// Most paths have a single contour, and `closed` says whether it loops. Cutting an open
/// path in vector edit mode splits it into several open contours that stay in one layer;
/// `contourStarts` lists where the second and later contours begin. Imported SVGs can hold
/// several closed contours (a ring, a glyph with holes); `closedContours` then says which
/// contours loop, and `closed` is true only when all of them do.
nonisolated struct VectorPath: Codable, Equatable, Sendable {
    var points: [PathPoint]
    var closed: Bool = false
    /// Indices into `points` where contours after the first begin; nil for a single contour.
    var contourStarts: [Int]? = nil
    /// Per-contour closed flags, only for multi-contour paths.
    var closedContours: [Bool]? = nil

    init(points: [PathPoint], closed: Bool = false, contourStarts: [Int]? = nil, closedContours: [Bool]? = nil) {
        self.points = points
        self.closed = closed
        self.contourStarts = contourStarts?.isEmpty == true ? nil : contourStarts
        self.closedContours = closedContours
        if self.contourStarts == nil { self.closedContours = nil }
        if let flags = self.closedContours { self.closed = !flags.isEmpty && flags.allSatisfy { $0 } }
    }

    /// Some corners have a radius of their own instead of the layer's.
    var hasPointRadii: Bool { points.contains { $0.cornerRadius != nil } }
}

nonisolated enum ExportFormat: String, Codable, CaseIterable, Identifiable, Sendable {
    case png, jpg, heic, tiff, pdf, svg
    var id: String { rawValue }
    var title: String { rawValue.uppercased() }
    var isRaster: Bool { self != .pdf && self != .svg }
    var fileExtension: String { rawValue }
}

/// Turns an ellipse into an arc, pie or donut, Figma-style.
nonisolated struct EllipseArc: Codable, Equatable, Sendable {
    /// Where the arc begins, in degrees clockwise from 3 o'clock.
    var start: Double = 0
    /// How much of the full turn is drawn, 0…1.
    var sweep: Double = 1
    /// Inner radius as a fraction of the outer one, 0…1 (0 = pie, >0 = ring).
    var ratio: Double = 0

    var isFullEllipse: Bool { sweep >= 0.9999 && ratio <= 0.0001 }
}

nonisolated struct ExportSetting: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var scale: Double = 1
    var format: ExportFormat = .png
    var suffix: String = ""
}

/// One layer in the document. Every node stores absolute page coordinates — a frame is a
/// container and clip, not a coordinate space — which keeps hit-testing, snapping and export
/// free of nested transforms. Rotation and flips happen around the node's centre.
nonisolated struct Node: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var kind: NodeKind
    var name: String
    var parentID: UUID?
    var childIDs: [UUID] = []

    var x: Double = 0
    var y: Double = 0
    var width: Double = 100
    var height: Double = 100
    var rotation: Double = 0
    /// Degrees the local Y axis leans toward X before flips and rotation.
    /// Keeping both axes unit length preserves local image crops and text metrics.
    var axisTilt: Double?
    var flipX = false
    var flipY = false

    var opacity: Double = 1
    var blendMode: BlendMode = .normal
    var isVisible = true
    var isLocked = false

    var fills: [Paint] = []
    var strokes: [Stroke] = []
    var shadows: [Shadow] = []
    /// Layer blur and background blur, at most one of each. Optional so older documents still decode.
    var layerBlur: Blur?
    var backgroundBlur: Blur?
    /// Noise and texture (see SurfaceEffects.swift). Nil when neither is set.
    var surfaceEffects: SurfaceEffects?
    var cornerRadius: Double = 0
    /// Independent corner radii of a rectangle, frame or image; nil when all four corners share
    /// `cornerRadius`. Optional so older documents still decode.
    var cornerRadii: CornerRadii?
    /// Corner smoothing of a rectangle, frame or image, 0 (circular) to 1 (fully smooth), as in
    /// Figma. Nil is the app's Apple-style continuous corner, which the inspector shows as 60%
    /// ("iOS"). Optional so older documents still decode.
    var cornerSmoothing: Double?
    /// Per-side stroke widths of a rectangle, frame or image; nil is one width on every side.
    /// Optional so older documents still decode.
    var strokeSides: StrokeSides?
    var clipsContent = true

    /// Polygon sides / star points.
    var sides: Int = 5
    /// Star inner radius ratio.
    var innerRadius: Double = 0.4
    /// Ellipse arc / donut; nil is a plain ellipse. Optional so older documents still decode.
    var arc: EllipseArc?

    /// Set on a `.group` that renders as the combination of its children's outlines. The
    /// boolean itself owns the fills, strokes and effects; children's own styles are ignored
    /// while inside it. Optional so older documents still decode.
    var booleanOp: BooleanOp?

    var path: VectorPath?
    var startMarker: Marker = .none
    var endMarker: Marker = .none

    var text: String?
    var textStyle: TextStyle?
    /// Shared text and effect styles this layer follows (see `StyleLibrary`). Optional so older
    /// documents still decode.
    var textStyleID: UUID?
    var effectStyleID: UUID?
    /// Per-range overrides of `textStyle` (and the first fill's colour); see `TextRuns`.
    var textRuns: [TextRun]?
    var importedGlyphs: ImportedGlyphs?

    var imageRef: UUID?
    var lockAspect = false

    /// Figma-style mask: this layer's outline clips every sibling above it. Nil (or false)
    /// is an ordinary layer; optional so older documents still decode.
    var isMask: Bool?
    /// What of the mask clips: its outline (nil), its painted alpha, or its luminance.
    var maskType: MaskType?

    var exports: [ExportSetting] = []

    /// Auto layout of a frame's children; nil for a plain frame. Optional so older documents decode.
    var autoLayout: AutoLayout?
    /// How this node sizes inside an auto-layout parent (and, for an auto-layout frame, whether it hugs).
    var layoutSizing: LayoutSizing?
    /// Figma-style layout grids of a frame (editor overlay only). Optional so older documents decode.
    var layoutGrids: [LayoutGrid]?
    /// How this node follows its parent frame when the frame is resized; nil is Left / Top.
    var constraints: NodeConstraints?

    /// Components (see Components.swift). A main component is a frame flagged `isComponent`; an
    /// instance is a frame with `componentID` whose layers mirror the main's and carry
    /// `sourceID`s pointing at the main's layers. All optional so older documents decode.
    var isComponent: Bool?
    var componentID: UUID?
    var sourceID: UUID?
    var overrides: OverrideSet?
    var syncedMainSize: CGSize?
    /// How much an instance was scaled as a whole (the Scale tool), beyond being resized: what it
    /// takes from its main has its corner radii, strokes, effects and type scaled by this. nil is 1.
    var componentScale: Double?
    /// Variants and properties (see ComponentVariants.swift). `isComponentSet` marks the frame that
    /// holds variants; `variantProperties` (on the set) orders the property names and
    /// `variantValues` (on each variant) holds its value for each. `componentProps` defines the
    /// component properties of a main (or of a set); `boundProps` ties a layer of a main to
    /// them; `swapID` is the component an instance's nested instance was swapped to.
    var isComponentSet: Bool?
    var variantProperties: [String]?
    var variantValues: [String: String]?
    var componentProps: [ComponentProperty]?
    var boundProps: [String: UUID]?
    var swapID: UUID?

    /// Prototyping (see Prototype.swift): what this layer does when the prototype is played, the
    /// flow a top-level frame starts, and whether a frame's overflowing content scrolls. All
    /// optional so older documents decode.
    var interactions: [Interaction]?
    var flowStart: String?
    var overflowScroll: OverflowScrolling?

    /// Which variable each property follows (`VariableSlot.key` → variable id), and the variable
    /// modes this layer and everything in it use (collection id → mode id). See Variables.swift.
    var variableBindings: [String: UUID]?
    var variableModes: [String: UUID]?
    /// When to use this component and when not, for people and agents.
    var usageNote: String?
    /// Where this component lives in code.
    var codeLink: CodeLink?
    /// The top-level frame this one is an alternative to (see Exploration.swift).
    var variationOf: UUID?

    init(kind: NodeKind, name: String, rect: CGRect) {
        self.kind = kind
        self.name = name
        x = rect.minX; y = rect.minY; width = rect.width; height = rect.height
    }

    // MARK: Geometry

    var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
    var localRect: CGRect { CGRect(x: 0, y: 0, width: width, height: height) }
    var center: CGPoint { CGPoint(x: x + width / 2, y: y + height / 2) }

    /// Node-local (0…w, 0…h) → page.
    var transform: CGAffineTransform {
        var t = CGAffineTransform(translationX: x + width / 2, y: y + height / 2)
        if rotation != 0 { t = t.rotated(by: radians(rotation)) }
        if flipX || flipY { t = t.scaledBy(x: flipX ? -1 : 1, y: flipY ? -1 : 1) }
        if let axisTilt {
            let angle = radians(axisTilt)
            t = CGAffineTransform(a: 1, b: 0, c: sin(angle), d: cos(angle), tx: 0, ty: 0).concatenating(t)
        }
        return t.translatedBy(x: -width / 2, y: -height / 2)
    }

    var pageCorners: [CGPoint] { localRect.corners.map { $0.applying(transform) } }

    /// Axis-aligned bounds in page space.
    var aabb: CGRect {
        if rotation == 0 && axisTilt == nil { return rect }
        return CGRect(points: pageCorners)
    }

    mutating func setCenter(_ c: CGPoint) {
        x = c.x - width / 2
        y = c.y - height / 2
    }

    var isPathBased: Bool { kind.isPathBased }
    /// A group that draws as the combined outline of its children.
    var isBoolean: Bool { kind == .group && booleanOp != nil }
    var hasVisibleFill: Bool { fills.contains { $0.isEnabled } }
    var hasVisibleStroke: Bool { strokes.contains { $0.isEnabled && $0.width > 0 } }

    /// A fill that puts something on the page: one at 0% opacity doesn't.
    var hasPaintedFill: Bool { fills.contains { $0.isEnabled && $0.opacityRange.upperBound > 0 } }
    /// The fills hide everything beneath the layer's shape.
    var hasOpaqueFill: Bool { fills.contains { $0.isEnabled && $0.opacityRange.lowerBound >= 0.999 && $0.kind != .image } }

    /// Whether shadows are cast by what the layer paints instead of its own outline. A group has
    /// no outline, and a frame or shape without a fill is see-through, so its outline casts
    /// nothing (as in Figma), only its strokes and children do.
    var shadowsFollowContent: Bool {
        switch kind {
        case .group where !isBoolean: return true
        case .text, .image, .line, .arrow: return false
        case .path where !(path?.closed ?? false): return false
        default: return !hasPaintedFill
        }
    }

    /// A see-through line with arrowheads as an opaque one plus the opacity to draw it at, so the
    /// heads don't show darker where they overlap the line.
    var flattenedArrow: (node: Node, opacity: Double)? {
        guard isPathBased, startMarker != .none || endMarker != .none, !hasPaintedFill,
              let i = strokes.firstIndex(where: \.isEnabled), strokes[i].color.a < 1, strokes[i].paint == nil,
              strokes.filter(\.isEnabled).count == 1 else { return nil }
        var n = self
        n.strokes[i].color.a = 1
        return (n, strokes[i].color.a)
    }

    // Transform the offset as a vector, ignoring the layer's translation.
    func pageOffset(for shadow: Shadow) -> CGSize {
        CGSize(width: shadow.x, height: shadow.y).applying(transform)
    }

    /// How far the glyphs of a line set tighter than its font can reach past the text layer's
    /// box. Only for deciding what to draw: the layer's bounds, as exported, stay its box.
    var glyphOutset: CGFloat {
        guard kind == .text, let lineHeight = textStyle?.lineHeight, lineHeight > 0, lineHeight < 1.4 else { return 0 }
        return CGFloat((1.4 - lineHeight) / 2 * maxFontSize)
    }

    /// `visualOutset`, plus how far glyphs reach past a text layer's box.
    var paintOutset: CGFloat { kind == .text ? visualOutset + glyphOutset + TextLayout.overflow(self) : visualOutset }

    /// How far strokes, drop shadows and layer blur reach past the geometric bounds.
    var visualOutset: CGFloat {
        var outset: CGFloat = 0
        for s in strokes where s.isEnabled {
            let w = CGFloat(s.width)
            // Miter joins can spike out to the miter limit (4); square caps reach past the end.
            let pathReach = s.resolvedJoin(pathBased: true) == .miter ? w * 2
                : s.resolvedCap(pathBased: true) == .square ? w / 2 * 1.5 : w / 2
            let reach: CGFloat = isPathBased ? pathReach : (s.align == .inside ? 0 : s.align == .center ? w / 2 : w)
            outset = max(outset, reach)
        }
        if isPathBased && (startMarker != .none || endMarker != .none) {
            let w = CGFloat(strokes.first { $0.isEnabled }?.width ?? 1)
            outset = max(outset, max(8, w * 4))
        }
        for s in shadows where s.isEnabled && !s.isInner {
            let delta = pageOffset(for: s)
            outset = max(outset, CGFloat(s.blur) * 1.5 + max(abs(delta.width), abs(delta.height)) + max(CGFloat(s.spread ?? 0), 0))
        }
        // A layer blur smears everything painted so far outward.
        if let blur = activeLayerBlur { outset += blur.reach }
        // A texture that isn't clipped to the shape roughens the edge outward.
        if let texture = activeTexture { outset += texture.reach }
        return outset
    }
}

/// A missing font's saved appearance. Keep the editable string and style authoritative.
/// Store the compact font-unit commands once per distinct glyph in this label.
nonisolated struct ImportedGlyphs: Codable, Equatable, Sendable {
    struct Glyph: Codable, Equatable, Sendable {
        var index: Int
        var origin: CGPoint
        var size: Double
        /// An emoji: its outline is only the box it goes in. Optional so older documents decode.
        var emoji: String?
    }
    var text: String
    var style: TextStyle
    var size: CGSize
    var commands: [Data] = []
    var glyphs: [Glyph] = []

    func matches(_ node: Node) -> Bool {
        node.text == text && node.textStyle == style && node.textRuns == nil && node.rect.size == size
    }

    /// The outlines; an emoji's box only when nothing else will draw it.
    func path(withEmoji: Bool = false) -> CGPath {
        let paths = commands.map { data in
            FigGeometry.path(FigGeometry.contours(commands: data), evenOdd: false).map { ShapeGeometry.vector($0) }
        }
        let result = CGMutablePath()
        for g in glyphs {
            guard withEmoji || g.emoji == nil, paths.indices.contains(g.index), let path = paths[g.index] else { continue }
            let t = CGAffineTransform(translationX: g.origin.x, y: g.origin.y).scaledBy(x: g.size, y: -g.size)
            result.addPath(path, transform: t)
        }
        return result
    }

    struct Emoji { var text: String; var fontSize: Double; var baseline: CGPoint }

    /// The emoji, sized to fill the square Figma leaves for each and with their baselines.
    var emoji: [Emoji] {
        glyphs.compactMap { g in
            guard let text = g.emoji else { return nil }
            func bounds(_ size: Double) -> CGRect { CTLineGetBoundsWithOptions(Self.line(text, size), .useGlyphPathBounds) }
            let unit = bounds(100)
            guard unit.width > 0, unit.height > 0 else { return nil }
            let k = g.size / max(unit.width, unit.height)
            // The square runs from just below the baseline to just under a full size above it.
            let box = CGRect(x: g.origin.x, y: g.origin.y - 0.93 * g.size, width: g.size, height: g.size)
            return Emoji(text: text, fontSize: 100 * k, baseline: CGPoint(x: box.midX - unit.midX * k, y: box.midY + unit.midY * k))
        }
    }

    static func line(_ emoji: String, _ size: Double) -> CTLine {
        let font = CTFontCreateWithName("AppleColorEmoji" as CFString, size, nil)
        return CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, emoji as CFString, [kCTFontAttributeName: font] as CFDictionary))
    }
}
