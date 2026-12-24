import AppKit
import SwiftUI

/// Comment pins on the canvas, and the thread that opens from one.
extension CanvasView {
    private static let pinSize: CGFloat = 24

    private func pinRect(_ point: CGPoint) -> CGRect {
        let p = editor.camera.toScreen(point), s = Self.pinSize
        // The pin's square corner is at the point.
        return CGRect(x: p.x.rounded(), y: (p.y - s).rounded(), width: s, height: s)
    }

    /// Pins of the page, and the one being written.
    private var pins: [(comment: DesignComment, point: CGPoint)] {
        guard !editor.chrome.isUIHidden, !editor.isPrototyping else { return [] }
        var all = editor.commentPins
        if let draft = editor.commentDraft, let at = editor.document.anchor(of: draft), at.pageID == editor.currentPageID { all.append((draft, at.point)) }
        return all
    }

    func commentPin(at screen: CGPoint) -> UUID? {
        guard !editor.document.comments.isEmpty else { return nil }
        return pins.last { pinRect($0.point).insetBy(dx: -2, dy: -2).contains(screen) }?.comment.id
    }

    func drawCommentPins(_ ctx: CGContext) {
        let all = pins
        if let id = editor.openCommentID, !all.contains(where: { $0.comment.id == id }) {
            // Its page or layer is out of sight.
            DispatchQueue.main.async { [weak editor] in if editor?.openCommentID == id { editor?.closeComment() } }
        }
        guard !all.isEmpty else { return }
        for (c, point) in all {
            let r = pinRect(point)
            guard r.intersects(bounds) else { continue }
            let isOpen = c.id == editor.openCommentID
            let s = Self.pinSize / 2
            let shape = CGMutablePath()
            shape.move(to: CGPoint(x: r.minX, y: r.maxY))
            shape.addLine(to: CGPoint(x: r.minX, y: r.midY))
            shape.addArc(center: CGPoint(x: r.midX, y: r.midY), radius: s, startAngle: .pi, endAngle: .pi / 2, clockwise: false)
            shape.closeSubpath()
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: 1), blur: 4, color: CGColor(gray: 0, alpha: 0.25))
            ctx.addPath(shape)
            ctx.setFillColor(isOpen ? accent : CGColor(gray: 1, alpha: 1))
            ctx.fillPath()
            ctx.restoreGState()
            let count = 1 + (c.replies?.count ?? 0)
            let text = NSAttributedString(string: c.text.isEmpty ? "+" : "\(count)", attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
                .foregroundColor: isOpen ? NSColor.white : NSColor(white: 0.15, alpha: 1),
            ])
            let size = text.size()
            text.draw(at: CGPoint(x: r.midX - size.width / 2, y: r.midY - size.height / 2))
            if isOpen, let popover = commentPopover, popover.positioningRect != r {
                // The canvas moved under the open thread.
                DispatchQueue.main.async { popover.positioningRect = r }
            }
        }
    }

    /// Opens, moves or closes the thread to match `editor.openCommentID`.
    func syncCommentPopover() {
        guard let id = editor.openCommentID, let pin = pins.first(where: { $0.comment.id == id }), window != nil else {
            commentPopover?.close()
            commentPopover = nil
            return
        }
        if commentPopover?.isShown == true, commentPopoverID == id { return }
        commentPopover?.delegate = nil
        commentPopover?.close()
        let popover = NSPopover()
        popover.behavior = .semitransient
        popover.animates = false
        popover.delegate = commentPopoverDelegate
        popover.contentViewController = {
            let c = NSHostingController(rootView: CommentThreadView(editor: editor, id: id))
            c.sizingOptions = .preferredContentSize
            return c
        }()
        commentPopoverDelegate.onClose = { [weak self, weak popover] in
            guard let self, let popover, self.commentPopover === popover else { return }
            self.commentPopover = nil
            // A comment written and clicked away from is kept, not lost.
            if self.editor.commentDraft?.id == id { self.editor.postComment(self.editor.unsentReplies.removeValue(forKey: id) ?? "") }
            self.editor.closeComment()
        }
        commentPopover = popover
        commentPopoverID = id
        popover.show(relativeTo: pinRect(pin.point), of: self, preferredEdge: .maxX)
    }

    final class CommentPopoverDelegate: NSObject, NSPopoverDelegate {
        var onClose: (() -> Void)?
        func popoverDidClose(_ notification: Notification) { onClose?() }
    }
}
