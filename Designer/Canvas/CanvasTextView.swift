import AppKit

/// The text view behind inline editing: input, highlight and caret over text the canvas draws.
final class CanvasTextView: NSTextView {
    // NSTextView rounds and constrains the inset to the available space. At canvas
    // zoom that can shift the entire line by several screen pixels.
    override var textContainerOrigin: NSPoint {
        NSPoint(x: textContainerInset.width, y: textContainerInset.height)
    }

    var onCommit: (() -> Void)?
    var onToggle: ((TextToggle) -> Void)?

    /// Pastes drop the source's styling; runs only come from the inspector and shortcuts.
    override func paste(_ sender: Any?) { pasteAsPlainText(sender) }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if let key = event.charactersIgnoringModifiers?.lowercased() {
            let toggle: TextToggle? = flags == .command
                ? (key == "b" ? .bold : key == "i" ? .italic : key == "u" ? .underline : nil)
                : (flags == [.command, .shift] && key == "x" ? .strikethrough : nil)
            if let toggle { onToggle?(toggle); return true }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) { onCommit?() }

    var emptyLineAttributes: [NSAttributedString.Key: Any]?

    /// TextKit has no glyph for the empty paragraph after Return. Measure a space
    /// separately so the marker never changes the string, selection or undo history.
    var listMarkers: [ListMarker] {
        guard let manager = layoutManager, let storage = textStorage, let container = textContainer else { return [] }
        manager.ensureLayout(for: container)
        var markers = TextLayout.markers(manager: manager, storage: storage)
        if let attributes = emptyLineAttributes {
            let line = TextLayout.LineLayout(NSAttributedString(string: " ", attributes: attributes), width: 1_000_000)
            if var marker = line.markers.first {
                marker.paragraph = NSRange(location: storage.length, length: 0)
                marker.baseline += manager.extraLineFragmentRect.minY
                if marker.kind == .number, let previous = markers.last, NSMaxRange(previous.paragraph) == storage.length {
                    marker.number = previous.number + 1
                    marker.text = "\(marker.number)."
                }
                markers.append(marker)
            }
        }
        return markers
    }

    /// Whether the view paints the text itself instead of leaving it to the canvas.
    var drawsGlyphs = false { didSet { if drawsGlyphs != oldValue { needsDisplay = true } } }

    /// Where a line's highlight and caret go. Like Figma, a line tighter than its font is still
    /// marked at the font's full height, centred on the line.
    private func band(_ line: CGRect, font: NSFont?) -> CGRect {
        let natural = font.map { $0.ascender - $0.descender + $0.leading } ?? 0
        return line.insetBy(dx: 0, dy: min(0, (line.height - natural) / 2))
    }

    /// The tallest font on the line, as mixed sizes share one line.
    private func lineFont(_ glyphs: NSRange) -> NSFont? {
        guard let manager = layoutManager, let storage = textStorage else { return nil }
        var tallest: NSFont?
        storage.enumerateAttribute(.font, in: manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)) { value, _, _ in
            if let f = value as? NSFont, f.pointSize > tallest?.pointSize ?? 0 { tallest = f }
        }
        return tallest
    }

    /// Everything the lines and their highlights cover vertically, in container coordinates.
    var lineArea: CGRect {
        guard let manager = layoutManager, let container = textContainer else { return .null }
        manager.ensureLayout(for: container)
        var area = CGRect.null
        manager.enumerateLineFragments(forGlyphRange: manager.glyphRange(for: container)) { rect, _, _, glyphs, _ in
            area = area.union(self.band(rect, font: self.lineFont(glyphs)))
        }
        if manager.extraLineFragmentTextContainer != nil {
            area = area.union(band(manager.extraLineFragmentRect, font: typingAttributes[.font] as? NSFont))
        }
        return area.isNull ? area : CGRect(x: 0, y: area.minY, width: 0, height: area.height)
    }

    /// The highlight, one rectangle per selected line, in container coordinates.
    var highlightRects: [CGRect] { selectedRanges.flatMap { rects(of: $0.rangeValue) } }

    private func rects(of characters: NSRange) -> [CGRect] {
        guard characters.length > 0, let manager = layoutManager, let container = textContainer else { return [] }
        manager.ensureLayout(for: container)
        let glyphs = manager.glyphRange(forCharacterRange: characters, actualCharacterRange: nil)
        var out: [CGRect] = []
        manager.enumerateLineFragments(forGlyphRange: glyphs) { rect, used, _, line, _ in
            let band = self.band(rect, font: self.lineFont(line))
            let part = NSIntersectionRange(line, glyphs)
            manager.enumerateEnclosingRects(forGlyphRange: part, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container) { r, _ in
                // The line break at the end of a line reaches to the container's edge.
                let right = max(min(r.maxX, used.maxX), r.minX + band.height * 0.1)
                out.append(CGRect(x: r.minX, y: band.minY, width: right - r.minX, height: band.height))
            }
        }
        return out
    }

    /// The caret in container coordinates, or nil when a range is selected.
    var caretRect: CGRect? {
        let selection = selectedRange()
        guard selection.length == 0, let manager = layoutManager, let storage = textStorage, let container = textContainer else { return nil }
        manager.ensureLayout(for: container)
        if manager.extraLineFragmentTextContainer != nil, selection.location >= storage.length {
            let line = band(manager.extraLineFragmentRect, font: typingAttributes[.font] as? NSFont)
            return CGRect(x: manager.extraLineFragmentUsedRect.minX, y: line.minY, width: 0, height: line.height)
        }
        guard manager.numberOfGlyphs > 0 else { return nil }
        let atEnd = selection.location >= storage.length
        let glyph = min(manager.glyphIndexForCharacter(at: atEnd ? storage.length - 1 : selection.location), manager.numberOfGlyphs - 1)
        var glyphs = NSRange()
        let rect = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &glyphs)
        // Asks TextKit for x, which knows about ligatures and right-to-left text.
        var count = 0
        let caret = manager.rectArray(forCharacterRange: selection, withinSelectedCharacterRange: selection, in: container, rectCount: &count)
        let x = count > 0 ? caret?.pointee.minX : nil
        let line = band(rect, font: lineFont(glyphs))
        return CGRect(x: x ?? manager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil).maxX, y: line.minY, width: 0, height: line.height)
    }

    /// AppKit's own caret is as short as the line, so it is hidden in favour of this one. It sits
    /// beside the view, which is scaled with the canvas and would thicken it.
    let caret = NSTextInsertionIndicator(frame: .zero)

    func updateCaret() {
        insertionPointColor = .clear
        guard let superview, window?.firstResponder === self, let rect = caretRect else { caret.displayMode = .hidden; return }
        if caret.superview !== superview { superview.addSubview(caret) }
        caret.color = .controlAccentColor
        let origin = textContainerOrigin
        let center = superview.convert(CGPoint(x: origin.x + rect.minX, y: origin.y + rect.midY), from: self)
        let height = rect.height * hypot(frame.width, frame.height) / max(hypot(bounds.width, bounds.height), 1)
        caret.frameCenterRotation = 0
        caret.frame = CGRect(x: center.x - 1, y: center.y - height / 2, width: 2, height: height)
        caret.frameCenterRotation = frameCenterRotation
        caret.displayMode = .automatic
    }

    override func removeFromSuperview() {
        caret.removeFromSuperview()
        super.removeFromSuperview()
    }

    /// Spaces the characters like the outlines saved with an imported layer, so the highlight and
    /// caret fit them even though the font they were set in is missing.
    func matchSpacing(of saved: ImportedGlyphs) {
        guard let manager = layoutManager, let storage = textStorage, let container = textContainer else { return }
        let size = container.containerSize
        // On one line per paragraph, or the wrapping of the substitute font would get in the way.
        container.containerSize = CGSize(width: 1_000_000, height: CGFloat.greatestFiniteMagnitude)
        manager.ensureLayout(for: container)
        if saved.glyphs.count == storage.length, manager.numberOfGlyphs == storage.length {
            let shift = (0..<max(storage.length - 1, 0)).map { i -> CGFloat? in
                let a = saved.glyphs[i].origin, b = saved.glyphs[i + 1].origin
                guard abs(a.y - b.y) < 0.01, b.x > a.x else { return nil }
                return b.x - a.x - (manager.location(forGlyphAt: i + 1).x - manager.location(forGlyphAt: i).x)
            }
            storage.beginEditing()
            for (i, d) in shift.enumerated() {
                guard let d else { continue }
                let kern = storage.attribute(.kern, at: i, effectiveRange: nil) as? CGFloat ?? 0
                storage.addAttribute(.kern, value: kern + d, range: NSRange(location: i, length: 1))
            }
            storage.endEditing()
        }
        container.containerSize = size
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        // The window names its first responder only after this returns.
        DispatchQueue.main.async { [weak self] in self?.updateCaret() }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { caret.displayMode = .hidden }
        return ok
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        needsDisplay = true
        updateCaret()
    }

    /// The highlight is a tint over the text, so the text and its effects stay visible under it.
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, let manager = layoutManager, let container = textContainer else { return }
        let origin = textContainerOrigin
        if drawsGlyphs {
            manager.drawGlyphs(forGlyphRange: manager.glyphRange(for: container), at: origin)
            TextLayout.drawMarkers(listMarkers, origin: origin)
        } else {
            // The canvas draws every marker but the one of the paragraph still to be typed.
            TextLayout.drawMarkers(listMarkers.filter { $0.paragraph.length == 0 }, origin: origin)
        }
        // One path, so the overlapping bands of tight lines aren't tinted twice.
        let highlight = CGMutablePath()
        for r in highlightRects { highlight.addRect(r.offsetBy(dx: origin.x, dy: origin.y)) }
        ctx.addPath(highlight)
        ctx.setFillColor(NSColor.controlAccentColor.withAlphaComponent(0.3).cgColor)
        ctx.fillPath()
        // Text an input method is still composing.
        if hasMarkedText() {
            ctx.setFillColor(NSColor.controlAccentColor.cgColor)
            let width = bounds.width / max(frame.width, 1)
            for r in rects(of: markedRange()) { ctx.fill([CGRect(x: origin.x + r.minX, y: origin.y + r.maxY - width, width: r.width, height: width)]) }
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36, event.modifierFlags.contains(.command) { onCommit?(); return }
        super.keyDown(with: event)
    }
}
