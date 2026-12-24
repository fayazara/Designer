import CoreGraphics
import Foundation

// Uniform scaling (the Scale tool, K): the layer as a zoomed copy of itself. Resizing changes
// only the box; this also changes everything else with a size. An instance remembers how far
// it was scaled (`Node.componentScale`), so syncing scales what it takes from its main.

nonisolated extension Node {
    /// Scales the layer about its centre: its box, outline, corner radii, strokes, effects,
    /// spacing and type. Its children are left alone.
    mutating func scaleUniformly(by k: Double) {
        guard k != 1 else { return }
        let before = self
        let c = center
        width = max(width * k, 0.01)
        height = max(height * k, 0.01)
        setCenter(c)
        if isPathBased, var path {
            path.points = path.points.map {
                var q = $0.scaled(sx: k, sy: k)
                q.cornerRadius = q.cornerRadius.map { $0 * k }
                return q
            }
            self.path = path
        }
        cornerRadius *= k
        cornerRadii = cornerRadii?.scaled(by: k)
        strokeSides = strokeSides?.scaled(by: k)
        autoLayout = autoLayout?.scaled(by: k)
        layoutSizing = layoutSizing?.scaled(by: k)
        layoutGrids = layoutGrids?.map { $0.scaled(by: k) }
        for i in fills.indices where fills[i].imageMode == .tile { fills[i].imageScale = fills[i].tileScale * k }
        for i in strokes.indices {
            strokes[i].width *= k
            strokes[i].dash *= k
        }
        for i in shadows.indices {
            shadows[i].x *= k
            shadows[i].y *= k
            shadows[i].blur *= k
            shadows[i].spread = shadows[i].spread.map { $0 * k }
        }
        layerBlur = layerBlur?.scaled(by: k)
        backgroundBlur = backgroundBlur?.scaled(by: k)
        surfaceEffects = surfaceEffects?.scaled(by: k)
        // Scaled values no longer match a shared style, so the layer lets go of it.
        effectStyleID = nil
        textStyleID = nil
        if kind == .text, var style = textStyle {
            let glyphs = importedGlyphs?.matches(before) == true ? importedGlyphs : nil
            style.fontSize *= k
            style.letterSpacing *= k
            style.paragraphSpacing = style.paragraphSpacing.map { $0 * k }
            style.paragraphIndent = style.paragraphIndent.map { $0 * k }
            textStyle = style
            scaleTextRuns(by: k)
            if var glyphs {
                glyphs.style = style
                glyphs.size = rect.size
                for i in glyphs.glyphs.indices {
                    glyphs.glyphs[i].origin.x *= k
                    glyphs.glyphs[i].origin.y *= k
                    glyphs.glyphs[i].size *= k
                }
                importedGlyphs = glyphs
            }
        }
        // Nor do they match a variable that holds the unscaled value.
        for key in (variableBindings ?? [:]).keys {
            if let slot = VariableSlot(key), slot.value(in: self) != slot.value(in: before) { bind(slot, to: nil) }
        }
    }
}
