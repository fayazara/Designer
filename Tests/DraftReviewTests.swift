import AppKit
import SwiftUI
import Testing
@testable import DesignerRendering

/// Where a draft's changes are, and what the user is shown of them.
@MainActor
struct DraftReviewTests {
    private let editor = Editor(document: DesignDocument())
    private let undo = UndoManager()
    private let agent = AgentParticipant()

    init() {
        editor.undoManager = undo
        agent.introduce(["name": "claude-code"])
    }

    @discardableResult
    private func call(_ name: String, _ args: JSONValue) async throws -> String {
        try await AgentTools.call(name, AgentArguments(args), on: editor, as: agent).compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
    }

    private func node(_ name: String, in doc: DesignDocument? = nil, under root: String? = nil) -> Node? {
        let doc = doc ?? editor.document
        return doc.nodes.values.first { n in n.name == name && (root == nil || doc.ancestors(of: n.id).contains { doc.nodes[$0]?.name == root }) }
    }
    private func id(_ name: String, under root: String? = nil) -> JSONValue { .string(node(name, under: root)!.id.uuidString) }

    /// A dashboard with a small logo, in light or dark.
    private func screen(_ name: String, x: Double, dark: Bool) -> JSONValue {
        let ink: JSONValue = dark ? "#F2F2F3" : "#17181A", soft: JSONValue = dark ? "#1D1F22" : "#E9EAED"
        let rows: [JSONValue] = ["Overview", "Requests", "Routes", "Models"].enumerated().map { i, t in
            ["type": "text", "name": .string("Nav \(t)"), "text": .string(t), "x": 40, "y": .number(76 + Double(i) * 34), "fontSize": 13, "fill": ink]
        }
        let cards: [JSONValue] = (0..<4).map { i in
            ["type": "rectangle", "name": .string("Card \(i + 1)"), "x": .number(240 + Double(i) * 230), "y": 90, "width": 210, "height": 120, "cornerRadius": 10, "fill": soft]
        }
        let side: [JSONValue] = [
            ["type": "rectangle", "name": "Selected", "x": 12, "y": 68, "width": 176, "height": 32, "cornerRadius": 6, "fill": soft],
            ["type": "ellipse", "name": "Logo", "x": 20, "y": 22, "width": 14, "height": 14, "fill": ink],
            ["type": "text", "name": "Wordmark", "text": "Switchyard", "x": 44, "y": 20, "fontSize": 15, "fontWeight": 600, "fill": ink],
        ]
        return ["type": "frame", "name": .string(name), "x": .number(x), "y": 0, "width": 1180, "height": 800, "fill": dark ? "#0B0C0E" : "#FFFFFF", "children": .array(side + rows + cards)]
    }

    private func build() async throws {
        try await call("create_nodes", ["nodes": [screen("Overview dark", x: 0, dark: true), screen("Overview light", x: 1300, dark: false)]])
    }

    private func draft(_ name: String = "More visual logo", comment: UUID? = nil, _ edit: () async throws -> Void) async throws -> AgentDraft {
        var args: [String: JSONValue] = ["action": "start", "name": .string(name)]
        if let comment { args["comment"] = .string(comment.uuidString) }
        try await call("drafts", .object(args))
        try await edit()
        try await call("drafts", ["action": "submit", "note": "Kept the fork, and made it a picture of the product: one request in, three routes out."])
        return editor.drafts.last!
    }

    private func newLogo(in root: String) async throws {
        try await call("update_nodes", ["updates": [["id": id("Logo", under: root), "width": 24, "height": 24, "x": 14, "y": 17, "fill": "#E8743B"]]])
    }

    @Test func aSmallChangeIsShownCloseUp() async throws {
        try await build()
        let d = try await draft { try await newLogo(in: "Overview dark") }
        let place = try #require(d.review.places.first)
        #expect(d.review.places.count == 1 && place.title == "Logo in Overview dark" && place.showsBefore && place.showsAfter)
        #expect(!DraftProposal.needsSheet(d.review, width: 304))
        // Large enough to read, and the change is in both pictures.
        let a = DraftProposal.arrangement(place, 304), window = place.window(for: a.size)
        #expect(a.scale > 1)
        #expect(window.contains(place.before!) && window.contains(place.after!))
        #expect(abs(window.width / window.height - a.size.width / a.size.height) < 0.01)
    }

    @Test func theSameChangeInTwoScreensIsTwoPlacesAndNeighboursAreOne() async throws {
        try await build()
        let d = try await draft {
            for s in ["Overview dark", "Overview light"] {
                try await newLogo(in: s)
                try await call("update_nodes", ["updates": [["id": id("Wordmark", under: s), "fontWeight": 700]]])
            }
        }
        #expect(d.review.places.count == 2)
        #expect(d.review.places.allSatisfy { $0.ids.count == 2 && $0.name == "2 layers" })
        for s in ["Overview dark", "Overview light"] {
            var r = d.review
            r.lead(with: node("Logo", under: s)!.id, in: editor.document)
            #expect(r.places[0].rootName == s && r.places.count == 2)
        }
        #expect(Set(d.review.labels) == ["Overview dark", "Overview light"])
        #expect(Set(d.review.places.map(\.rootName)) == ["Overview dark", "Overview light"])
        #expect(d.review.places.allSatisfy { d.review.details[$0.id]?.count == 2 })
    }

    @Test func changesFarApartAreSeparateAndManyNeedTheSheet() async throws {
        try await build()
        let two = try await draft { try await call("update_nodes", ["updates": [["id": id("Logo", under: "Overview dark"), "fill": "#FF0000"], ["id": id("Card 4", under: "Overview dark"), "fill": "#FF0000"]]]) }
        #expect(two.review.places.map(\.name) == ["Logo", "Card 4"])
        try editor.acceptDraft(two)
        let many = try await draft {
            for s in ["Overview dark", "Overview light"] { for i in 1...4 { try await call("update_nodes", ["updates": [["id": id("Card \(i)", under: s), "fill": "#00FF00"]]]) } }
        }
        #expect(many.review.places.count == 8 && DraftProposal.needsSheet(many.review, width: 304))
    }

    @Test func addedAndRemovedLayersKeepTheirSurroundings() async throws {
        try await build()
        let d = try await draft {
            try await call("create_nodes", ["parent": id("Overview light"), "nodes": [["type": "rectangle", "name": "Badge", "x": 600, "y": 500, "width": 40, "height": 20]]])
            try await call("delete_nodes", ["ids": [id("Nav Models", under: "Overview dark")]])
        }
        let removed = try #require(d.review.places.first { $0.name == "Nav Models" }), added = try #require(d.review.places.first { $0.name == "Badge" })
        #expect(removed.whole == .removed && removed.showsBefore && removed.showsAfter)
        #expect(added.whole == .added && !added.showsBefore && added.showsAfter)
    }

    @Test func wholeScreensAndStylesHaveAPlaceToo() async throws {
        try await build()
        let screenGone = try await draft {
            try await call("delete_nodes", ["ids": [id("Overview light")]])
            try await call("create_nodes", ["nodes": [["type": "frame", "name": "Login", "x": 0, "y": 1000, "width": 390, "height": 844]]])
        }
        let places = screenGone.review.places
        #expect(places.map(\.title) == ["Login", "Overview light"])
        #expect(places[0].oldRoot == nil && !places[1].showsAfter)
        #expect(DraftProposal.needsSheet(screenGone.review, width: 304))
        editor.rejectDraft(screenGone)
        let style = try await draft { try await call("set_style", ["kind": "color", "name": "Primary", "value": ["color": "#FF0000"]]) }
        #expect(style.review.places.isEmpty && style.review.rest.count == 1 && DraftProposal.needsSheet(style.review, width: 304))
    }

    /// A frame that moved meanwhile shows the same part of itself.
    @Test func theWindowGoesWithItsScreen() async throws {
        try await build()
        let d = try await draft {
            try await newLogo(in: "Overview dark")
            try await call("update_nodes", ["updates": [["id": id("Overview dark"), "x": -500]]])
        }
        let p = try #require(d.review.places.first)
        #expect(p.oldRoot!.minX - p.newRoot!.minX == 500)
        #expect(p.window(for: CGSize(width: 149, height: 100)).width < 1300)
    }

    @Test func askingForSomethingElseJoinsTheConversation() async throws {
        try await build()
        let logo = node("Logo", under: "Overview dark")!
        editor.beginComment(at: CGPoint(x: logo.x, y: logo.y), on: logo.id)
        editor.postComment("Can the logo be more visual?")
        let c = editor.document.comments[0].id
        let d = try await draft(comment: c) { try await newLogo(in: "Overview dark") }
        editor.requestChanges(d, "Less orange")
        let reply = try #require(editor.document.comments[0].replies?.last)
        #expect(reply.text == "Less orange" && reply.agent == nil && editor.receipts[reply.id]?.stage == .waiting)
        #expect(try await call("wait_for_user", ["timeout": 1]).contains("Less orange"))
        #expect(editor.receipts[reply.id]?.stage == .seen)
        try await call("update_nodes", ["updates": [["id": id("Logo", under: "Overview dark"), "fill": "#3FAE84"]]])
        try await call("drafts", ["action": "submit"])
        try editor.acceptAndTell(editor.readyDrafts[0])
        #expect(node("Logo", under: "Overview dark")?.fills[0].color.hex == "3FAE84")
        #expect(editor.openComments.isEmpty && editor.document.comments[0].replies?.last?.text == "Less orange")
    }

    // MARK: In the popover

    /// The real popover, through everything that changes its size: its content must never resize the
    /// window from inside that window's layout, which once went on until the stack was full.
    @Test func thePopoverSurvivesBeingDecidedOn() async throws {
        try await build()
        let canvas = CanvasView(editor: editor)
        let window = NSWindow(contentRect: CGRect(x: 100, y: 100, width: 1000, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = canvas
        window.orderFront(nil)
        final class Resizes { var all = 0, fromLayout = 0 }
        let resizes = Resizes()
        let watch = NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: nil, queue: nil) { note in
            guard (note.object as? NSWindow)?.className.contains("Popover") == true else { return }
            resizes.all += 1
            if Thread.callStackSymbols.contains(where: { $0.contains("windowDidLayout") || $0.contains("_fromConstraintsSetWindowFrame") }) { resizes.fromLayout += 1 }
        }
        defer { NotificationCenter.default.removeObserver(watch); editor.closeComment(); window.close() }
        for round in 0..<12 {
            let logo = node("Logo", under: "Overview dark")!
            editor.beginComment(at: CGPoint(x: logo.x, y: logo.y), on: logo.id)
            #expect(canvas.commentPopover?.isShown == true)
            #expect((50...200).contains(canvas.commentPopover!.contentSize.height), "\(canvas.commentPopover!.contentSize)")
            try await Task.sleep(for: .milliseconds(30))
            editor.postComment("Round \(round)")
            let c = editor.document.comments.last!.id
            let d = try await draft(comment: c) {
                try await call("update_nodes", ["updates": [["id": id("Logo", under: "Overview dark"), "fill": .string(round % 2 == 0 ? "#E8743B" : "#3FAE84")]]])
                try await call("update_nodes", ["updates": [["id": id("Card 4", under: "Overview light"), "width": .number(150 + Double(round) * 10)]]])
            }
            try await Task.sleep(for: .milliseconds(round % 3 == 0 ? 0 : 120))
            if round % 3 != 0 {
                // It comes to have the size of what is in it.
                let fits = NSHostingView(rootView: CommentThreadView(editor: editor, id: c)).fittingSize
                func isRight() -> Bool { canvas.commentPopover.map { $0.contentSize.width == CommentThreadView.width && abs($0.contentSize.height - fits.height) < 1 } ?? false }
                for _ in 0..<300 where !isRight() { try await Task.sleep(for: .milliseconds(10)) }
                #expect(isRight(), "\(canvas.commentPopover?.contentSize ?? .zero) \(fits)")
            }
            // A click on a glass button animates, and what follows from it does too.
            try withAnimation(.smooth(duration: 0.3)) { if round % 4 == 3 { editor.rejectDraft(d) } else { try editor.acceptAndTell(d) } }
            if round % 2 == 0 { editor.closeComment() }
            try await Task.sleep(for: .milliseconds(60))
            editor.closeComment()
            #expect(canvas.commentPopover == nil)
        }
        #expect(resizes.all > 0 && resizes.fromLayout == 0, "\(resizes.fromLayout) of \(resizes.all)")
    }

    // MARK: Looks

    /// Draws the popover and the sheet; written out when DESIGNER_TEST_OUTPUT is set.
    @Test func theReviewShowsItself() async throws {
        guard let folder = ProcessInfo.processInfo.environment["DESIGNER_TEST_OUTPUT"] else { return }
        func shoot(_ name: String, _ view: some View, dark: Bool = false) async throws {
            let host = NSHostingView(rootView: view.background(DS.panel))
            host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -4000, y: 0), size: host.fittingSize), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.orderFront(nil)
            try await Task.sleep(for: .milliseconds(900))
            host.layoutSubtreeIfNeeded()
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(filePath: folder).appending(path: "review-\(name).png"))
            window.close()
        }
        try await build()
        let logo = node("Logo", under: "Overview dark")!
        func ask(_ text: String) -> UUID {
            editor.beginComment(at: CGPoint(x: logo.x, y: logo.y), on: logo.id)
            editor.postComment(text)
            return editor.document.comments.last!.id
        }
        let c = ask("Can the logo be more visual?")
        try await call("comments", ["action": "list"])
        try await call("drafts", ["action": "start", "comment": .string(c.uuidString), "name": "More visual logo"])
        try await shoot("1-working", CommentThreadView(editor: editor, id: c))
        for s in ["Overview dark", "Overview light"] { try await newLogo(in: s) }
        try await call("drafts", ["action": "submit", "note": "Kept the fork, and made it a picture of the product: one request in, three routes out."])
        try await shoot("2-two-places", CommentThreadView(editor: editor, id: c))
        try await shoot("2-two-places-dark", CommentThreadView(editor: editor, id: c), dark: true)
        try await shoot("3-sheet", DraftReviewSheet(editor: editor, draft: editor.drafts[0]))
        editor.requestChanges(editor.drafts[0], "Less orange")
        try await shoot("4-sent-back", CommentThreadView(editor: editor, id: c))
        try await call("drafts", ["action": "discard"])

        let e = ask("Too quiet")
        _ = try await draft("Recoloured", comment: e) {
            try await call("update_nodes", ["updates": [["id": id("Card 1", under: "Overview light"), "fill": "#C4562A"]]])
        }
        try await shoot("5-colour", CommentThreadView(editor: editor, id: e))
        editor.rejectDraft(editor.drafts[0])
        let f = ask("Add alerts, drop models")
        _ = try await draft("Alerts", comment: f) {
            try await call("delete_nodes", ["ids": [id("Nav Models", under: "Overview light")]])
        }
        try await shoot("6-removed", CommentThreadView(editor: editor, id: f))
        editor.rejectDraft(editor.drafts[0])
        let g = ask("Change every card")
        let many = try await draft("New cards", comment: g) {
            for s in ["Overview dark", "Overview light"] { for i in 1...4 { try await call("update_nodes", ["updates": [["id": id("Card \(i)", under: s), "fill": "#3FAE84"]]]) } }
        }
        try await shoot("7-many", CommentThreadView(editor: editor, id: g))
        try await shoot("8-many-sheet", DraftReviewSheet(editor: editor, draft: many))
    }
}
