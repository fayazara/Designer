import CoreGraphics
import Foundation

/// Figma's "Pixel preview": render the canvas as if rasterised at 1× or 2×, so zooming in
/// shows the real pixels of an export instead of smooth vectors.
nonisolated enum PixelPreview: Int, CaseIterable, Sendable {
    case none, x1, x2

    /// Bitmap pixels per page point.
    var scale: CGFloat? {
        switch self {
        case .none: nil
        case .x1: 1
        case .x2: 2
        }
    }

    var title: String {
        switch self {
        case .none: "None"
        case .x1: "1x"
        case .x2: "2x"
        }
    }
}

/// How the page content is drawn. Per window session: it lives on the `Editor`, never in the
/// document, so it is not saved, not undoable and does not dirty the file.
nonisolated struct ViewModeState: Equatable, Sendable {
    /// ⌘Y: every layer as a 1px hairline of its geometry.
    var outline = false
    var pixelPreview: PixelPreview = .none

    /// Whether pixel preview has anything to show at this zoom. Until a bitmap pixel covers
    /// more than one screen pixel the vector render is identical, and keeps the GPU path.
    func pixelPreviewActive(zoom: CGFloat, backing: CGFloat) -> Bool {
        guard let scale = pixelPreview.scale else { return false }
        return zoom * backing > scale + 0.0001
    }

    /// The Metal tile preview can't draw these, so the canvas falls back to Quartz.
    func bypassesMetal(zoom: CGFloat, backing: CGFloat) -> Bool {
        outline || pixelPreviewActive(zoom: zoom, backing: backing)
    }
}

/// Which window furniture is showing. ⌘\ hides everything for a clean canvas and restores
/// the previous arrangement; the individual panel toggles keep working underneath.
nonisolated struct ChromeState: Equatable, Sendable {
    /// What the user chose for each panel, ignoring Hide UI.
    var layers = true
    var inspector = true
    private(set) var uiHidden = false

    var showsLayers: Bool { layers && !uiHidden }
    var showsInspector: Bool { inspector && !uiHidden }
    var showsToolbar: Bool { !uiHidden }

    var isUIHidden: Bool { uiHidden }

    mutating func toggleUI() { uiHidden.toggle() }

    /// Showing a panel while the UI is hidden brings the UI back (the panel is what was asked for).
    mutating func setLayers(_ shown: Bool) {
        layers = shown
        if shown { uiHidden = false }
    }

    mutating func setInspector(_ shown: Bool) {
        inspector = shown
        if shown { uiHidden = false }
    }

    /// The system sidebar reports its own collapse state; ignore that while the UI is hidden.
    mutating func sidebarReported(_ shown: Bool) {
        guard !uiHidden else { return }
        layers = shown
    }
}

/// The order N / ⇧N step through top-level frames: reading order, left to right within a row,
/// rows top to bottom. A frame belongs to the row of the first frame that starts above its middle.
nonisolated enum FrameOrder {
    static func readingOrder(_ frames: [(id: UUID, rect: CGRect)]) -> [UUID] {
        let sorted = frames.sorted { ($0.rect.minY, $0.rect.minX) < ($1.rect.minY, $1.rect.minX) }
        var rows: [[(id: UUID, rect: CGRect)]] = []
        for frame in sorted {
            if let anchor = rows.last?.first?.rect, frame.rect.minY < anchor.midY {
                rows[rows.count - 1].append(frame)
            } else {
                rows.append([frame])
            }
        }
        return rows.flatMap { $0.sorted { $0.rect.minX < $1.rect.minX } }.map(\.id)
    }

    /// The frame to go to from `current` (nil: nothing selected), wrapping around.
    static func step(_ order: [UUID], from current: UUID?, forward: Bool) -> UUID? {
        guard !order.isEmpty else { return nil }
        guard let current, let i = order.firstIndex(of: current) else { return forward ? order.first : order.last }
        return order[(i + (forward ? 1 : order.count - 1)) % order.count]
    }
}
