import AppKit

/// Inline text editing: a borderless NSTextView laid over the text node, using the same
/// document coordinates as the renderer. The canvas keeps drawing the text, with its effects,
/// order and clipping; the view only adds the highlight and caret.
extension CanvasView {
    /// The text layer the canvas leaves out while it is edited, because the view has to draw it:
    /// an ellipsis would hide what is typed, outline mode only shows boxes, and a view can't be
    /// mirrored or skewed.
    var hiddenTextID: UUID? {
        guard let id = textEditingID, let n = editor.document.nodes[id] else { return nil }
        let shown = n.isVisible && n.textStyle?.truncates != true && !n.flipX && !n.flipY && n.axisTilt == nil && !editor.viewMode.outline
        return shown ? nil : id
    }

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
        tv.layoutManager?.delegate = TextLayout.TightLines.shared
        tv.isVerticallyResizable = false
        tv.isHorizontallyResizable = false
        tv.focusRingType = .none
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

    /// Rebuilds the editor's attributes from the node, so runs and inspector edits all
    /// show up in the overlay exactly as the renderer draws them.
    private func applyTextAttributes() {
        guard let tv = textView, let id = textEditingID, let n = editor.document.nodes[id] else { return }
        let style = n.textStyle ?? TextStyle()
        let base = TextLayout.attributes(style, color: n.baseTextColor.nsColor)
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
            let full = TextLayout.attributed(n)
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
        textEdit.signature = TextEditState.Signature(style: n.textStyle, runs: n.textRuns, color: n.baseTextColor, emptyList: editor.emptyParagraphList)
        textEdit.isSpaced = false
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
        if let pending = textEdit.typing {
            var s = TextRunStyle(fontFamily: resolved.fontFamily, weight: resolved.weight, fontSize: resolved.fontSize,
                                 italic: resolved.italic, color: resolved.color, letterSpacing: resolved.letterSpacing,
                                 underline: resolved.underline, strikethrough: resolved.strikethrough, list: resolved.list)
            s.overlay(pending)
            resolved = ResolvedRun(base: style, color: resolved.color, run: s)
        }
        var typing = resolved.textStyle(like: style)
        if loc == n.textLength, let list = editor.emptyParagraphList { typing.list = list }
        tv.typingAttributes = TextLayout.attributes(typing, color: resolved.color.nsColor)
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

    /// Measure the pending paragraph just as it will be after the first character.
    /// Keep the provisional width out of the document and its undo history.
    func inlineTextBox(_ node: Node) -> Node {
        guard let list = editor.emptyParagraphList, node.textStyle?.sizing == .autoWidth else { return node }
        var box = node
        let end = NSRange(location: box.textLength, length: 0)
        box.replaceText(range: end, newLength: 1, with: (box.text ?? "") + " ")
        box.setTextProp(.list(list), range: NSRange(location: end.location, length: 1))
        TextLayout.fit(&box)
        return box
    }

    func layoutTextEditor() {
        guard let tv = textView, let id = textEditingID, let n = editor.document.nodes[id] else { return }
        if textEdit.signature != TextEditState.Signature(style: n.textStyle, runs: n.textRuns, color: n.baseTextColor, emptyList: editor.emptyParagraphList) {
            applyTextAttributes()
        }
        // Scale the completed layout. Resolving a new font at the screen size changes
        // optical sizing, glyph advances and baseline rounding as editing begins.
        let box = inlineTextBox(n)
        let width = TextLayout.layoutWidth(box)
        tv.textContainer?.widthTracksTextView = false
        tv.textContainer?.containerSize = CGSize(width: width, height: .greatestFiniteMagnitude)
        if !textEdit.isSpaced {
            textEdit.isSpaced = true
            if let saved = n.importedGlyphs, saved.matches(n) { tv.matchSpacing(of: saved) }
        }
        tv.drawsGlyphs = hiddenTextID != nil
        // Tight lines and full fixed-size boxes let text spill out of the layer: cover it all.
        let offset = TextLayout.verticalOffset(n)
        let area = CGRect(origin: .zero, size: box.rect.size)
            .union(tv.lineArea.offsetBy(dx: 0, dy: offset))
            .insetBy(dx: -4 / zoom, dy: -4 / zoom)
        let center = editor.camera.toScreen(area.center.applying(box.transform))
        tv.frameCenterRotation = 0
        tv.frame = CGRect(x: center.x - area.width * zoom / 2, y: center.y - area.height * zoom / 2,
                          width: area.width * zoom, height: area.height * zoom)
        tv.bounds = CGRect(origin: .zero, size: area.size)
        tv.textContainerInset = NSSize(width: -area.minX, height: offset - area.minY)
        tv.emptyLineAttributes = nil
        if (n.text ?? "").isEmpty || n.text?.hasSuffix("\n") == true, let tail = n.textSegments().last?.style {
            var trailing = tail.textStyle(like: n.textStyle ?? TextStyle())
            if let list = editor.emptyParagraphList { trailing.list = list }
            if trailing.currentList != .none {
                tv.emptyLineAttributes = TextLayout.attributes(trailing, color: tail.color.nsColor)
            }
        }
        if n.rotation != 0 { tv.frameCenterRotation = CGFloat(-n.rotation) }
        tv.updateCaret()
    }

    func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
        var typing = textEdit.typing
        if affectedCharRange.location == textView.string.utf16.count, let list = editor.emptyParagraphList {
            var override = typing ?? TextRunStyle()
            override.list = list
            typing = override
        }
        textEdit.pending = (affectedCharRange, replacementString?.utf16.count ?? 0, typing, replacementString)
        return true
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        guard let tv = textView else { return }
        editor.editingTextRange = tv.selectedRange()
        if textEdit.pending == nil { textEdit.typing = nil }
        updateTypingAttributes()
        tv.updateCaret()
    }

    func textDidChange(_ notification: Notification) {
        guard let tv = textView, let id = textEditingID else { return }
        var text = tv.string
        let edit = textEdit.pending
        textEdit.pending = nil
        editor.emptyParagraphList = nil
        textEdit.signature = nil
        editor.updateInGesture { doc in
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
        editor.emptyParagraphList = nil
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
        var emptyList: TextListKind?
    }
    var signature: Signature?
    /// The overlay has been checked against the outlines saved with an imported layer.
    var isSpaced = false
    /// A style toggled at the caret, applied to the next characters typed.
    var typing: TextRunStyle?
    /// The change the text view announced and has not yet reported as done.
    var pending: (range: NSRange, newLength: Int, typing: TextRunStyle?, replacement: String?)?
}
