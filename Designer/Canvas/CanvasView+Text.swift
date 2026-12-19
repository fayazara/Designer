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
        // Rich so each run keeps its own font and colour; pastes are forced to plain text.
        tv.isRichText = true
        tv.usesFontPanel = false
        tv.usesRuler = false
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
        tv.onToggle = { [weak self] in self?.toggleTextStyle($0) }
        textEdit = TextEditState()
        tv.string = (n.textStyle ?? TextStyle()).currentCase.apply(n.text ?? "")
        addSubview(tv)
        textView = tv
        applyTextAttributes()
        layoutTextEditor()
        window?.makeFirstResponder(tv)
        if !isNew { tv.selectAll(nil) }
        editor.editingTextRange = tv.selectedRange()
        needsDisplay = true
    }

    /// Rebuilds the editor's attributes from the node, so runs, inspector edits and zoom all
    /// show up in the overlay exactly as the renderer draws them.
    private func applyTextAttributes() {
        guard let tv = textView, let id = textEditingID, let n = editor.document.nodes[id] else { return }
        let style = n.textStyle ?? TextStyle()
        let base = TextLayout.attributes(style, color: n.baseTextColor.nsColor, scale: zoom)
        if let storage = tv.textStorage {
            let selected = tv.selectedRanges
            // The overlay shows the case-transformed text (same length as the content), so typed
            // characters stay as typed in the model while the editor shows them transformed.
            let shown = style.currentCase.apply(n.text ?? "")
            if storage.length == shown.utf16.count, storage.string != shown {
                let old = storage.string as NSString, new = shown as NSString
                var prefix = 0
                while prefix < old.length && old.character(at: prefix) == new.character(at: prefix) { prefix += 1 }
                var suffix = 0
                while suffix < old.length - prefix && old.character(at: old.length - 1 - suffix) == new.character(at: new.length - 1 - suffix) { suffix += 1 }
                let span = NSRange(location: prefix, length: old.length - prefix - suffix)
                storage.replaceCharacters(in: span, with: new.substring(with: span))
            }
            let full = TextLayout.attributed(n, scale: zoom)
            if full.length == storage.length {
                storage.beginEditing()
                full.enumerateAttributes(in: NSRange(location: 0, length: full.length)) { attrs, range, _ in
                    storage.setAttributes(attrs, range: range)
                }
                storage.endEditing()
            }
            tv.selectedRanges = selected
        }
        tv.defaultParagraphStyle = base[.paragraphStyle] as? NSParagraphStyle
        tv.needsDisplay = true  // list markers are drawn by the view
        textEdit.signature = TextEditState.Signature(style: n.textStyle, runs: n.textRuns, color: n.baseTextColor, zoom: zoom)
        updateTypingAttributes()
    }

    /// New characters take the style of the one before the caret, plus any style toggled at
    /// the caret (⌘B with nothing selected).
    func updateTypingAttributes() {
        guard let tv = textView, let id = textEditingID, let n = editor.document.nodes[id] else { return }
        let style = n.textStyle ?? TextStyle()
        let loc = tv.selectedRange().location
        let segments = n.textSegments()
        let at = max(0, loc - 1)
        var resolved = (segments.first { NSLocationInRange(at, $0.range) } ?? segments[segments.count - 1]).style
        var attrs = TextLayout.attributes(style, color: n.baseTextColor.nsColor, scale: zoom)
        if let pending = textEdit.typing {
            var s = TextRunStyle(fontFamily: resolved.fontFamily, weight: resolved.weight, fontSize: resolved.fontSize,
                                 italic: resolved.italic, color: resolved.color, letterSpacing: resolved.letterSpacing,
                                 underline: resolved.underline, strikethrough: resolved.strikethrough)
            s.overlay(pending)
            resolved = ResolvedRun(base: style, color: resolved.color, run: s)
        }
        for (k, v) in TextLayout.runAttributes(resolved, like: style, scale: zoom) { attrs[k] = v }
        tv.typingAttributes = attrs
    }

    /// ⌘B / ⌘I / ⌘U / ⌘⇧X: the highlighted range, or the style of what's typed next.
    func toggleTextStyle(_ toggle: TextToggle) {
        guard let tv = textView, let id = textEditingID, let n = editor.document.nodes[id] else { return }
        let range = tv.selectedRange()
        editor.editingTextRange = range
        let prop = toggle.prop(over: n.resolvedRuns(in: range))
        if range.length > 0 {
            editor.setTextProp(prop, name: "Text Style")
        } else {
            var pending = textEdit.typing ?? TextRunStyle()
            prop.set(on: &pending)
            textEdit.typing = pending
            updateTypingAttributes()
        }
    }

    func layoutTextEditor() {
        guard let tv = textView, let id = textEditingID, let n = editor.document.nodes[id] else { return }
        if textEdit.signature != TextEditState.Signature(style: n.textStyle, runs: n.textRuns, color: n.baseTextColor, zoom: zoom) {
            applyTextAttributes()
        }
        let style = n.textStyle ?? TextStyle()
        let fixed = style.sizing.wraps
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
        tv.textContainerInset = NSSize(width: 0, height: TextLayout.verticalOffset(n) * zoom)
        if n.rotation != 0 { tv.frameCenterRotation = CGFloat(-n.rotation) }
    }

    func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
        textEdit.pending = (affectedCharRange, replacementString?.utf16.count ?? 0, textEdit.typing, replacementString)
        return true
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        guard let tv = textView else { return }
        editor.editingTextRange = tv.selectedRange()
        if textEdit.pending == nil { textEdit.typing = nil }
        updateTypingAttributes()
    }

    func textDidChange(_ notification: Notification) {
        guard let tv = textView, let id = textEditingID else { return }
        var text = tv.string
        let edit = textEdit.pending
        textEdit.pending = nil
        textEdit.signature = nil
        editor.updateInGesture(affecting: [id]) { doc in
            guard var n = doc.nodes[id] else { return }
            // With a case transform the view holds transformed text: the model takes what was
            // actually typed instead.
            if n.textStyle?.currentCase != .original, let edit, let typed = edit.replacement {
                let candidate = ((n.text ?? "") as NSString).replacingCharacters(in: edit.range, with: typed)
                if candidate.utf16.count == text.utf16.count { text = candidate }
            }
            // The exact edit when the text view told us, otherwise the smallest difference
            // (undo, programmatic changes). Runs follow the edit so styling survives typing.
            var (range, newLength) = (edit?.range ?? NSRange(), edit?.newLength ?? 0)
            if edit == nil || n.textLength - range.length + newLength != text.utf16.count {
                (range, newLength) = TextRuns.diff(n.text ?? "", text)
            }
            n.replaceText(range: range, newLength: newLength, with: text)
            if let typing = edit?.typing, newLength > 0 {
                n.textRuns = TextRuns.apply(n.textRuns, length: n.textLength,
                                            range: NSRange(location: range.location, length: newLength)) { $0.overlay(typing) }
                n.canonicalizeTextRuns()
            }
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
        editor.editingTextRange = nil
        textEdit = TextEditState()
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

/// Bookkeeping for the inline editor that lives beside the node itself.
struct TextEditState {
    /// What the overlay was last styled from; a mismatch means it must be restyled.
    struct Signature: Equatable {
        var style: TextStyle?
        var runs: [TextRun]?
        var color: RGBA
        var zoom: CGFloat
    }
    var signature: Signature?
    /// A style toggled at the caret, applied to the next characters typed.
    var typing: TextRunStyle?
    /// The change the text view announced and has not yet reported as done.
    var pending: (range: NSRange, newLength: Int, typing: TextRunStyle?, replacement: String?)?
}
