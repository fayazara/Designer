import AppKit

/// Inline text editing: a borderless NSTextView laid over the text node, styled at the current
/// zoom so it lines up with what the renderer draws.
extension CanvasView {
    func beginTextEditing(_ id: UUID, isNew: Bool) {
        if textEditingID == id { return }
        endTextEditing()
        guard let n = editor.document.nodes[id], n.kind == .text else { return }
        if !editor.isInGesture { editor.beginGesture() }
        textEditingID = id
        textEditingIsNew = isNew
        editor.editingTextID = id

        let tv = CanvasTextView(frame: .zero)
        tv.isRichText = false
        tv.importsGraphics = false
        tv.drawsBackground = false
        tv.allowsUndo = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.textContainerInset = .zero
        tv.textContainer?.lineFragmentPadding = 0
        tv.isVerticallyResizable = false
        tv.isHorizontallyResizable = false
        tv.focusRingType = .none
        tv.insertionPointColor = .controlAccentColor
        tv.delegate = self
        tv.onCommit = { [weak self] in self?.endTextEditing() }
        tv.string = n.text ?? ""
        addSubview(tv)
        textView = tv
        applyTextAttributes()
        layoutTextEditor()
        window?.makeFirstResponder(tv)
        if !isNew { tv.selectAll(nil) }
        needsDisplay = true
    }

    private func applyTextAttributes() {
        guard let tv = textView, let id = textEditingID, let n = editor.document.nodes[id] else { return }
        let attrs = TextLayout.attributes(n.textStyle ?? TextStyle(), color: TextLayout.textColor(n), scale: zoom)
        tv.typingAttributes = attrs
        if let storage = tv.textStorage {
            let selected = tv.selectedRanges
            storage.setAttributes(attrs, range: NSRange(location: 0, length: storage.length))
            tv.selectedRanges = selected
        }
        tv.defaultParagraphStyle = attrs[.paragraphStyle] as? NSParagraphStyle
    }

    private static var lastZoom: CGFloat = 0

    func layoutTextEditor() {
        guard let tv = textView, let id = textEditingID, let n = editor.document.nodes[id] else { return }
        if Self.lastZoom != zoom {
            Self.lastZoom = zoom
            applyTextAttributes()
        }
        let style = n.textStyle ?? TextStyle()
        let fixed = style.sizing == .fixedWidth
        let w = CGFloat(n.width) * zoom + (fixed ? 0 : 8)
        let h = CGFloat(n.height) * zoom + 4
        let c = editor.camera.toScreen(n.center)
        tv.frameCenterRotation = 0
        var origin = CGPoint(x: c.x - CGFloat(n.width) * zoom / 2, y: c.y - CGFloat(n.height) * zoom / 2)
        // Auto-width text grows away from its alignment edge.
        if !fixed && style.align == .right { origin.x -= 8 } else if !fixed && style.align == .center { origin.x -= 4 }
        tv.frame = CGRect(origin: origin, size: CGSize(width: w, height: h))
        tv.textContainer?.containerSize = CGSize(width: fixed ? CGFloat(n.width) * zoom : 1_000_000, height: 1_000_000)
        tv.textContainer?.widthTracksTextView = false
        if n.rotation != 0 { tv.frameCenterRotation = CGFloat(-n.rotation) }
    }

    func textDidChange(_ notification: Notification) {
        guard let tv = textView, let id = textEditingID else { return }
        let text = tv.string
        editor.updateInGesture(affecting: [id]) { doc in
            guard var n = doc.nodes[id] else { return }
            n.text = text
            TextLayout.fit(&n)
            doc.nodes[id] = n
            doc.refreshAncestorGroups(of: id)
        }
        layoutTextEditor()
    }

    func undoManager(for view: NSTextView) -> UndoManager? { textUndoManager }

    func endTextEditing() {
        guard let tv = textView, let id = textEditingID else { return }
        textView = nil
        textEditingID = nil
        editor.editingTextID = nil
        tv.delegate = nil
        tv.removeFromSuperview()
        textUndoManager.removeAllActions()
        let text = editor.document.nodes[id]?.text ?? ""
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            editor.updateInGesture(structure: true) { doc in doc.delete(id) }
            editor.selection.remove(id)
        } else if textEditingIsNew {
            // Name new text layers after their content, like Figma.
            let name = String(text.split(separator: "\n").first ?? "Text").prefix(40)
            editor.updateInGesture(structure: true) { doc in doc.nodes[id]?.name = String(name) }
        }
        editor.endGesture(textEditingIsNew ? "Add Text" : "Edit Text")
        window?.makeFirstResponder(self)
        needsDisplay = true
    }
}
