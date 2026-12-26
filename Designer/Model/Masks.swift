import AppKit
import CoreGraphics
import Foundation

/// Figma-style masks. A mask layer's outline clips every sibling above it in the same parent
/// (up to the end of that parent's child list); the mask itself is never painted. A hidden
/// mask clips nothing, and a second mask higher up narrows the first rather than replacing it.
/// How a mask clips the layers above it. Outline is the cheapest and the default; alpha and
/// luminance render the mask (pictures, gradients, opacity and blur included).
nonisolated enum MaskType: String, Codable, CaseIterable, Sendable {
    case outline, alpha, luminance
    var title: String { rawValue.capitalized }
}

nonisolated enum Masks {
    /// The mask's outline in page space. Groups contribute the union of their visible
    /// descendants; every other layer uses its own geometry, ignoring strokes and effects.
    static func path(for id: UUID, in doc: DesignDocument) -> CGPath {
        let out = CGMutablePath()
        func add(_ id: UUID) {
            guard let n = doc.nodes[id], n.isVisible else { return }
            if n.isBoolean {
                // Its combined outline, holes included, not the shapes it is made from.
                out.addPath(BooleanGeometry.resultPath(of: n, in: doc))
            } else if n.kind == .group, containsMask(n.childIDs, in: doc) {
                // Masks inside the group narrow what is above them, as when it is drawn.
                var clip: CGPath?
                for c in n.childIDs {
                    let outline = path(for: c, in: doc)
                    if doc.nodes[c]?.isActiveMask == true {
                        clip = clip.map { $0.intersection(outline) } ?? outline
                    } else {
                        out.addPath(clip.map { outline.intersection($0) } ?? outline)
                    }
                }
            } else if n.kind == .group {
                for c in n.childIDs { add(c) }
            } else {
                out.addPath(localPath(for: n), transform: n.transform)
            }
        }
        add(id)
        return out
    }

    /// A layer's outline in its own coordinates; text masks follow the glyph shapes.
    static func localPath(for n: Node) -> CGPath {
        n.kind == .text ? glyphPath(n) : ShapeGeometry.path(for: n)
    }

    private static func glyphPath(_ n: Node) -> CGPath {
        if let saved = n.importedGlyphs, saved.matches(n) { return saved.path(withEmoji: true) }
        let layout = TextLayout.layout(n)
        let manager = layout.manager
        let glyphs = manager.glyphRange(for: layout.container)
        let out = CGMutablePath()
        var i = glyphs.location
        while i < NSMaxRange(glyphs) {
            var line = NSRange()
            let box = manager.lineFragmentRect(forGlyphAt: i, effectiveRange: &line)
            for g in line.location..<NSMaxRange(line) {
                let origin = manager.location(forGlyphAt: g)
                let character = manager.characterIndexForGlyph(at: g)
                guard let font = layout.storage.attribute(.font, at: character, effectiveRange: nil) as? NSFont,
                      let outline = CTFontCreatePathForGlyph(font, manager.cgGlyph(at: g), nil) else { continue }
                // Font outlines are y-up; the page is y-down.
                out.addPath(outline, transform: CGAffineTransform(translationX: box.minX + origin.x, y: box.minY + origin.y + layout.verticalOffset).scaledBy(x: 1, y: -1))
            }
            i = max(NSMaxRange(line), i + 1)
        }
        return out
    }

    /// Whether the list contains a layer that clips its siblings.
    static func containsMask(_ ids: [UUID], in doc: DesignDocument) -> Bool {
        ids.contains { doc.nodes[$0]?.isActiveMask == true }
    }

    /// The layers of `ids` (bottom → top) that sit above a mask, and so are clipped by it.
    static func masked(_ ids: [UUID], in doc: DesignDocument) -> Set<UUID> {
        var out = Set<UUID>()
        var seen = false
        for id in ids {
            guard let n = doc.nodes[id] else { continue }
            if n.isActiveMask { seen = true } else if seen { out.insert(id) }
        }
        return out
    }

    /// Boxes of the layers in `ids` (bottom → top) that remain after masking: content is cut
    /// to the masks below it and each mask contributes its own bounds, which is what the
    /// group around it measures. `box` supplies a layer's own page-space box; `glyphs`
    /// counts the ink of a text mask that reaches past its box.
    static func visibleBoxes(_ ids: [UUID], in doc: DesignDocument, includeHidden: Bool = false, glyphs: Bool = false, box: (UUID) -> CGRect) -> [CGRect] {
        var clip: CGRect?
        var out: [CGRect] = []
        for id in ids {
            guard let n = doc.nodes[id] else { continue }
            if n.isActiveMask {
                let spill = glyphs ? n.paintOutset - n.visualOutset : 0
                let b = n.aabb.insetBy(dx: -spill, dy: -spill)
                clip = clip.map { $0.intersection(b) } ?? b
                if let clip, !clip.isNull { out.append(clip) }
                continue
            }
            guard n.isVisible || includeHidden else { continue }
            var r = box(id)
            if let clip { r = r.intersection(clip) }
            if !r.isNull { out.append(r) }
        }
        return out
    }
}
