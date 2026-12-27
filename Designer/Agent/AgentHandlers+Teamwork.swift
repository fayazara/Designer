import AppKit
import Foundation

/// Tools for working with the user rather than just on their document: proposals, comments,
/// waiting for an answer, and directions to choose from.
extension AgentHandlers {
    /// The first 8 characters are how agents name things.
    static func short(_ id: UUID) -> String { String(id.uuidString.prefix(8)) }

    // MARK: Drafts

    static func drafts(_ args: AgentArguments, on editor: Editor, as agent: AgentParticipant) throws -> [JSONValue] {
        let state = agent.state(for: editor)
        func find() throws -> AgentDraft {
            if let s = args.optionalString("draft") {
                guard let d = editor.drafts.first(where: { $0.id.uuidString.hasPrefix(s.uppercased()) || $0.name.caseInsensitiveCompare(s) == .orderedSame }) else {
                    throw AgentError("No draft \"\(s)\". Drafts end when the user accepts or discards them, or closes the window.")
                }
                return d
            }
            if let d = state.draft { return d }
            throw AgentError("You have no open draft. Start one, or give \"draft\".")
        }
        func describe(_ d: AgentDraft) -> JSONValue {
            JSONValue.compact([
                "id": .string(short(d.id)), "name": .string(d.name), "status": .string(d.status == .ready ? "waiting for the user" : "being worked on"),
                "by": .string(d.agentID == agent.id ? "you" : d.agentName), "isOpen": .bool(state.draft === d),
                "note": .optional(d.note), "asksFor": .optional(d.feedback), "comment": .optional(d.commentID.map(short)),
            ])
        }
        switch try args.string("action") {
        case "list":
            return [.json(JSONValue.compact(["drafts": .array(editor.drafts.map(describe)),
                                             "decided": editor.draftOutcomes.isEmpty ? .null : .array(editor.draftOutcomes.map { .string($0) })]))]
        case "start":
            if let open = state.draft { throw AgentError("Your draft \"\(open.name)\" is still open. Submit or discard it first.") }
            var comment: DesignComment?
            if let s = args.optionalString("comment") {
                comment = editor.document.comments.first { $0.id.uuidString.hasPrefix(s.uppercased()) }
                guard let comment else { throw AgentError("No comment \"\(s)\".") }
                if let other = editor.drafts.first(where: { $0.commentID == comment.id && $0.status == .working && $0.agentID != agent.id && editor.agentStates[$0.agentID] != nil }) {
                    throw AgentError("\(other.agentName) is already working on that comment.")
                }
            }
            editor.commitTextEditing()
            let d = AgentDraft(name: args.optionalString("name") ?? comment.map { String($0.text.prefix(50)) } ?? "Draft", agent: agent, on: editor)
            d.commentID = comment?.id
            editor.drafts.append(d)
            state.reopen(d)
            editor.invalidateCanvas()
            return [.json(describe(d)), .text("Your edits now go to this draft, and reading tools and screenshots show it. The document stays as it is until the user accepts. Submit the draft when it's done.")]
        case "submit":
            let d = try find()
            guard d.agentID == agent.id else { throw AgentError("That draft is \(d.agentName)'s. Open it first to take it over.") }
            d.follow(editor)
            guard !d.isEmpty else { throw AgentError("The draft doesn't change anything yet.") }
            d.note = args.optionalString("note") ?? d.note
            d.status = .ready
            d.feedback = nil
            if let c = d.commentID { editor.noteAgentSpoke(in: [c]) } else { Editor.callForUser() }
            state.reopen(nil)
            return [.text("Submitted \"\(d.name)\" [\(short(d.id))] for the user to review. Your edits go straight to the document again; drafts open returns to this one. Their decision comes as an event if you subscribed to user.feedback: end your turn. Otherwise wait_for_user waits for it. Once they decided you are done, unless they ask for changes or asked you to keep listening.")]
        case "open":
            let d = try find()
            if let open = state.draft, open !== d { throw AgentError("Your draft \"\(open.name)\" is still open. Submit or discard it first.") }
            if d.agentID != agent.id, editor.agentStates[d.agentID]?.draft === d { throw AgentError("\(d.agentName) is working on that draft.") }
            d.agentID = agent.id
            d.agentName = agent.name
            d.status = .working
            state.reopen(d)
            return [.json(describe(d)), .text("Your edits go to this draft now.")]
        case "discard":
            let d = try find()
            guard d.agentID == agent.id else { throw AgentError("That draft is \(d.agentName)'s.") }
            editor.drafts.removeAll { $0 === d }
            if state.draft === d { state.reopen(nil) }
            return [.text("Discarded \"\(d.name)\". Your edits go straight to the document again.")]
        default: throw AgentError("action must be start, submit, open, discard or list.")
        }
    }

    // MARK: Comments

    func comments(_ args: AgentArguments, as agent: AgentParticipant) throws -> [JSONValue] {
        let r = refs()
        func comment() throws -> DesignComment {
            let s = try args.string("comment")
            guard let c = doc.comments.first(where: { $0.id.uuidString.hasPrefix(s.uppercased()) }) else { throw AgentError("No comment \"\(s)\".") }
            return c
        }
        func reply(_ text: String, in c: inout DesignComment) { c.replies = (c.replies ?? []) + [.init(agent: agent.name, text: text)] }
        switch try args.string("action") {
        case "list":
            let all = args.bool("resolved", default: false)
            let list = doc.comments.filter { all || $0.isOpen }
            // Listing them is hearing them.
            let heard = list.flatMap(doc.userMessages)
            host.markSeen(heard, by: agent)
            agent.state(for: host).news.removeAll { $0.messageID.map(heard.contains) ?? false }
            guard !list.isEmpty else { return [.text(all ? "There are no comments." : "There are no open comments.")] }
            return [.json(.array(list.map { c in
                let at = doc.anchor(of: c)
                return JSONValue.compact([
                    "id": .string(Self.short(c.id)), "from": .string(c.agent ?? "user"), "text": .string(c.text),
                    "layer": c.nodeID.flatMap { doc.nodes[$0] }.map { ["id": .string(r.short($0.id)), "name": .string($0.name), "type": .string($0.kind.rawValue)] } ?? .null,
                    "page": .optional(at.flatMap { a in doc.pages.first { $0.id == a.pageID }?.name }),
                    "at": at.map { ["x": .rounded($0.point.x, places: 1), "y": .rounded($0.point.y, places: 1)] } ?? .null,
                    "replies": c.replies.map { .array($0.map { ["from": .string($0.agent ?? "user"), "text": .string($0.text)] }) } ?? .null,
                    "isResolved": c.isOpen ? .null : true,
                    "draft": .optional(host.drafts.first { $0.commentID == c.id }.map { Self.short($0.id) }),
                ])
            }))]
        case "add":
            let text = try args.string("text")
            let layer = try args.optionalString("id").map { try node($0, refs: r) }
            let n = layer.flatMap { doc.nodes[$0] }
            var pi = try page(args.optionalString("page"), refs: r) ?? editor.pageIndex
            if let layer, let own = doc.pageIndex(containing: layer) { pi = own }
            // On a layer x and y count from its corner; its top right is where a pin hides least.
            let offset = CGPoint(x: args.double("x") ?? n?.width ?? 0, y: args.double("y") ?? 0)
            let c = DesignComment(pageID: doc.pages[pi].id, nodeID: layer, offset: n == nil ? .zero : offset,
                                  pagePoint: CGPoint(x: (n?.x ?? 0) + offset.x, y: (n?.y ?? 0) + offset.y), agent: agent.name, text: text)
            try transact("Agent: Add Comment") { d, _ in d.comments.append(c) }
            return [.text("Added comment \(Self.short(c.id)).")]
        case "reply":
            let c = try comment(), text = try args.string("text")
            editor.editComment(c.id, "Agent: Reply") { reply(text, in: &$0) }
            return [.text("Replied.")]
        case "resolve":
            let c = try comment()
            editor.editComment(c.id, "Agent: Resolve Comment") { c in
                if let text = args.optionalString("text") { reply(text, in: &c) }
                c.isResolved = true
            }
            return [.text("Resolved.")]
        default: throw AgentError("action must be list, add, reply or resolve.")
        }
    }

    // MARK: Waiting

    /// Holds the call until the user says or decides something. The user sees that somebody listens.
    static func wait(_ args: AgentArguments, on editor: Editor, as agent: AgentParticipant) async throws -> [JSONValue] {
        let limit = min(max(args.double("timeout") ?? 50, 1), 600)
        let state = agent.state(for: editor)
        editor.waitingAgents.append(agent.name)
        defer { if let i = editor.waitingAgents.firstIndex(of: agent.name) { editor.waitingAgents.remove(at: i) } }
        let start = ContinuousClock.now
        while !state.hasNews(in: editor), ContinuousClock.now - start < .seconds(limit) { try await Task.sleep(for: .milliseconds(100)) }
        let kinds = state.news.filter { $0.isCurrent(in: editor.document) }.map(\.kind)
        let said = state.takeNews(in: editor, for: agent)
        let isUndecided = !editor.undecidedDrafts(of: agent.id).isEmpty
        guard !said.isEmpty else {
            return [.text("Nothing from the user in \(Int(limit)) seconds. \(isUndecided ? "Your draft is still theirs to decide on: call again to wait for that, or finish." : "Finish, unless they asked you to keep listening.") What they say later comes with your next call.")]
        }
        // An agent told only that its work is settled would otherwise go on waiting for more.
        let isSettled = !isUndecided && kinds.allSatisfy { [.draftAccepted, .draftDiscarded, .notice].contains($0) }
        return said.map { .text($0) } + (isSettled ? [.text("Nothing is waiting for the user now. If you have nothing left to do, finish; don't wait again unless they asked you to keep listening.")] : [])
    }

    // MARK: Directions

    func explore(_ args: AgentArguments) throws -> [JSONValue] {
        let r = refs()
        func outline(_ id: UUID, _ refs: AgentRefs) -> JSONValue {
            guard let n = doc.nodes[id] else { return .null }
            return ["id": .string(refs.short(id)), "name": .string(n.name)]
        }
        switch try args.string("action") {
        case "start":
            let original = try node(try args.string("id"), refs: r)
            let names = args.strings("options") ?? ["Option A", "Option B"]
            guard (1...6).contains(names.count) else { throw AgentError("Make 1 to 6 options.") }
            let made = try transact("Agent: Explore Options") { d, _ in try Exploration.add(names, to: original, in: &d) }
            let after = refs()
            return [.json(["original": outline(original, after), "options": .array(made.map { outline($0, after) })]),
                    .text("Each option is a copy of the original beside it. Change each into a direction of its own (get_tree root: <option> for its layers), then let the user choose.")]
        case "list":
            let originals = doc.pages[editor.pageIndex].rootIDs.compactMap { Exploration.original(of: $0, in: doc) }
            let list = Set(originals).map { o -> JSONValue in ["original": outline(o, r), "options": .array(Exploration.options(of: o, in: doc).map { outline($0, r) })] }
            return [list.isEmpty ? .text("Nothing is being explored on this page.") : .json(.array(list))]
        case "take":
            let layer = try node(try args.string("layer"), refs: r), into = try node(try args.string("into"), refs: r)
            let replacing = try args.optionalString("replacing").map { try node($0, refs: r) }
            let made = try transact("Agent: Combine Options") { d, _ in try Exploration.take(layer, into: into, replacing: replacing, in: &d) }
            return [.json(["copy": outline(made, refs())])]
        case "keep":
            let option = try node(try args.string("option"), refs: r)
            let kept = try transact("Agent: Keep Option") { d, _ in try Exploration.keep(option, in: &d) }
            return [.json(["result": "The option took the original's place; the others are gone.", "layer": outline(kept, refs())])]
        case "discard":
            let option = try node(try args.string("option"), refs: r)
            guard Exploration.original(of: option, in: doc) != nil else { throw AgentError("That isn't an option of anything.") }
            try transact("Agent: Discard Option") { d, _ in d.delete(option) }
            return [.text("Discarded.")]
        default: throw AgentError("action must be start, list, take, keep or discard.")
        }
    }

    // MARK: Similar layers

    func applyToSimilar(_ args: AgentArguments) throws -> [JSONValue] {
        let r = refs()
        let id = try args.optionalString("id").map { try node($0, refs: r) }
        let force = SimilarLayers.stored(args.strings("properties") ?? [])
        let edit: SimilarLayers.Edit
        if let id, !force.isEmpty { edit = .init(before: doc, root: id, ids: [id]) } else {
            if args.has("properties") { throw AgentError(id == nil ? "Give the layer \"id\" whose properties to copy." : "Unknown properties.") }
            guard let last = SimilarLayers.lastEdit(in: doc, history: editor.recentDocuments, near: id.map { [$0] } ?? []) else {
                throw AgentError("The last edit wasn't to something that repeats. Pass id and properties to copy a layer's properties to the ones like it.")
            }
            edit = last
        }
        let result = SimilarLayers.carry(edit, onto: doc, force: force)
        let source = doc.nodes[edit.root]?.name ?? ""
        guard !result.changed.isEmpty else { return [.text("Nothing similar to \"\(source)\" needs this change.\(result.kept.isEmpty ? "" : " Different on purpose, so left alone: \(result.kept.prefix(20).joined(separator: "; ")).")")] }
        let dry = args.bool("dryRun", default: false)
        let names = result.changed.prefix(60).map { id -> JSONValue in ["id": .string(r.short(id)), "name": .string(result.document.nodes[id]?.name ?? "")] }
        if !dry {
            editor.commitTextEditing()
            editor.perform("Agent: Apply to Similar") { $0 = result.document }
        }
        return [.json(JSONValue.compact([
            "from": .string(source), dry ? "wouldChange" : "changed": .array(Array(names)), "count": .number(Double(result.changed.count)),
            "properties": .array(result.properties.sorted().map { .string($0) }),
            "leftAlone": result.kept.isEmpty ? .null : .array(result.kept.prefix(20).map { .string($0) }),
        ]))]
    }

    // MARK: Stress test

    func stressTest(_ args: AgentArguments) throws -> Drawing {
        let r = refs()
        let id = try nodes(args, key: "id", refs: r)[0]
        let cases = try args.strings("cases")?.map { s in
            guard let c = StressTest.Case(rawValue: s) else { throw AgentError("Unknown case \"\(s)\". Cases: \(StressTest.Case.allCases.map(\.rawValue).joined(separator: ", ")).") }
            return c
        } ?? StressTest.Case.allCases
        let doc = doc, wantsPictures = args.bool("screenshots", default: true)
        return {
            var out: [JSONValue] = [], fine: [String] = []
            for result in StressTest.run(id, in: doc, cases: cases) {
                try Task.checkCancellation()
                if let why = result.skipped { fine.append("\(result.test.rawValue): not run. \(why)"); continue }
                if result.issues.isEmpty { fine.append("\(result.test.rawValue): holds up."); continue }
                out.append(.text("\(result.test.rawValue) — \(result.test.detail)\n" + AgentChecks.report(result.issues, in: result.document, refs: AgentRefs(result.document), limit: 15)))
                if wantsPictures, let b = Exporter.bounds([id], in: result.document), b.width > 0, b.height > 0,
                   let image = Exporter.image(ids: [id], document: result.document, scale: min(1, 900 / max(b.width, b.height)), background: .white),
                   let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) { out.append(.image(png)) }
            }
            if !fine.isEmpty { out.append(.text(fine.joined(separator: "\n"))) }
            return out + [.text("These were tried on a copy; the design itself is unchanged.")]
        }
    }
}
