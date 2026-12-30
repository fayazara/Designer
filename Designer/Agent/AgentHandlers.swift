import AppKit
import Foundation

/// Tool implementations for one document. Editing tools run on a private copy of the editor
/// (`editor`), which `AgentParticipant` commits to the one in the window (`host`) only when the
/// whole call succeeded, so a tool call is one undo step, a failure leaves the document
/// untouched, and the user's selection and page stay theirs.
struct AgentHandlers {
    let editor: Editor
    let host: Editor
    let reveal = AgentReveal()

    init(editor: Editor, host: Editor? = nil) {
        self.editor = editor
        self.host = host ?? editor
    }

    var doc: DesignDocument { editor.document }

    // MARK: Helpers

    /// Edits a copy of the document and commits it as one undo step.
    @discardableResult
    func transact<T>(_ name: String, _ body: (inout DesignDocument, AgentRefs) throws -> T) throws -> T {
        editor.commitTextEditing()
        var copy = editor.document
        let refs = AgentRefs(copy)
        let result = try body(&copy, refs)
        editor.perform(name) { $0 = copy }
        return result
    }

    func refs() -> AgentRefs { AgentRefs(doc) }

    func node(_ s: String, refs: AgentRefs) throws -> UUID {
        guard let id = refs.resolve(s), doc.nodes[id] != nil else {
            throw AgentError("No layer with id \"\(s)\". Use get_tree or find_nodes for ids.")
        }
        return id
    }

    /// Layer ids from an argument, or the selection when it's absent.
    func nodes(_ args: AgentArguments, key: String = "ids", refs: AgentRefs, defaultToSelection: Bool = true) throws -> [UUID] {
        if let list = args.strings(key), !list.isEmpty { return try list.map { try node($0, refs: refs) } }
        guard defaultToSelection, !editor.selection.isEmpty else {
            throw AgentError("No layers given in \"\(key)\" and nothing is selected.")
        }
        return doc.sortedByZ(Array(editor.selection))
    }

    func page(_ s: String?, refs: AgentRefs) throws -> Int? {
        guard let s, !s.isEmpty else { return nil }
        if let id = refs.resolve(s), let i = doc.pageIndex(of: id) { return i }
        if let i = doc.pages.firstIndex(where: { $0.name.caseInsensitiveCompare(s) == .orderedSame }) { return i }
        throw AgentError("No page \"\(s)\". Pages: \(doc.pages.map(\.name).joined(separator: ", ")).")
    }

    private func brief(_ id: UUID, refs: AgentRefs) -> JSONValue {
        guard let n = doc.nodes[id] else { return .null }
        return ["id": .string(refs.short(id)), "name": .string(n.name), "type": .string(n.kind.rawValue)]
    }

    /// Ids, names and types of a subtree, for replies about what was made.
    private func outline(_ id: UUID, refs: AgentRefs) -> JSONValue {
        guard let n = doc.nodes[id] else { return .null }
        var o: [String: JSONValue] = ["id": .string(refs.short(id)), "name": .string(n.name), "type": .string(n.kind.rawValue)]
        if !n.childIDs.isEmpty, !n.isInstance { o["children"] = .array(n.childIDs.map { outline($0, refs: refs) }) }
        return .object(o)
    }

    private func selectionReply(_ message: String) -> [JSONValue] {
        let r = refs()
        let selected = doc.sortedByZ(Array(editor.selection)).map { brief($0, refs: r) }
        return [.json(["result": .string(message), "selection": .array(selected)])]
    }

    // MARK: Documents

    static func describe(_ editor: Editor, front: Editor?) -> JSONValue {
        let ws = AgentWorkspace.shared
        let doc = editor.document
        let r = AgentRefs(doc)
        return JSONValue.compact([
            "id": .string(ws.id(of: editor)),
            "title": .string(ws.title(of: editor)),
            "path": .optional(ws.fileURL(of: editor)?.path),
            "isFront": .bool(editor === front),
            "hasUnsavedChanges": .bool(ws.nsDocument(of: editor)?.isDocumentEdited ?? false),
            "currentPage": .string(editor.currentPage.name),
            "pages": .array(doc.pages.map { ["id": .string(r.short($0.id)), "name": .string($0.name)] }),
        ])
    }

    static func listDocuments() -> [JSONValue] {
        let ws = AgentWorkspace.shared
        let editors = ws.editors
        let open = Set(editors.compactMap { ws.nsDocument(of: $0)?.fileURL?.standardizedFileURL.path })
        let saved = DesignsFolder.files().filter { !open.contains($0.url.path) }.prefix(100)
        return [.json([
            "open": .array(editors.map { describe($0, front: editors.first) }),
            "folder": .string(DesignsFolder.url.path),
            "isDesignerRunning": .bool(!AgentHeadless.isAlone),
            "saved": .array(saved.map { ["title": .string($0.url.deletingPathExtension().lastPathComponent), "path": .string($0.url.path)] }),
        ])]
    }

    /// Without `show`, a design is a window when Designer is running and only a file when it isn't.
    static func createDocument(_ args: AgentArguments) async throws -> [JSONValue] {
        let name = args.optionalString("name"), show = args.bool("show", default: !AgentHeadless.isAlone)
        if show, !AgentHeadless.isAlone, name == nil {
            let e = try await AgentWorkspace.shared.newDocument()
            return [.json(describe(e, front: e))]
        }
        return try await present(AgentHeadless.create(named: name), show: show)
    }

    private static func present(_ url: URL, show: Bool) async throws -> [JSONValue] {
        if show, !AgentHeadless.isAlone {
            let e = try await AgentWorkspace.shared.open(url)
            return [.json(describe(e, front: e))]
        }
        let reply = try await AgentHeadless.describe(url)
        if AgentHeadless.isAlone { AgentHeadless.current = url }
        if show { try await AgentHeadless.show(url) }
        return [.json(reply)]
    }

    static func openDocument(_ args: AgentArguments) async throws -> [JSONValue] {
        let path = try args.string("path")
        if !AgentHeadless.isAlone, let e = AgentWorkspace.shared.find(path) {
            if args.bool("show", default: false) {
                NSApp?.activate()
                AgentWorkspace.shared.window(of: e)?.makeKeyAndOrderFront(nil)
            }
            return [.json(describe(e, front: e))]
        }
        let url = try AgentHeadless.locate(path) ?? URL(fileURLWithPath: AgentFiles.expand(path))
        let reply = try await present(url, show: args.bool("show", default: !AgentHeadless.isAlone))
        if args.bool("show", default: false), !AgentHeadless.isAlone { NSApp?.activate() }
        return reply
    }

    func saveDocument() -> [JSONValue] {
        editor.commitTextEditing()
        guard let nsDoc = AgentWorkspace.shared.nsDocument(of: editor) else {
            return [.text("Every change to a design that isn't open is saved as it is made.")]
        }
        if nsDoc.fileURL == nil {
            nsDoc.save(nil)
            return [.text("This document has never been saved, so Designer is showing the Save dialog for the user to choose where.")]
        }
        nsDoc.save(nil)
        return [.text("Saved to \(nsDoc.fileURL!.path).")]
    }

    func getDocument() -> [JSONValue] {
        let r = refs()
        let ws = AgentWorkspace.shared
        let pages: [JSONValue] = doc.pages.map { page in
            let frames = page.rootIDs.reversed().compactMap { id -> JSONValue? in
                guard let n = doc.nodes[id], n.kind == .frame else { return nil }
                return ["id": .string(r.short(id)), "name": .string(n.name), "size": .string("\(Int(n.width))×\(Int(n.height))")]
            }
            return [
                "id": .string(r.short(page.id)), "name": .string(page.name),
                "background": .string("#" + page.background.hex),
                "topLevelLayers": .number(Double(page.rootIDs.count)),
                "frames": .array(Array(frames.prefix(60))),
            ]
        }
        let flows: [JSONValue] = doc.pages.flatMap { $0.rootIDs }.compactMap { id in
            guard let n = doc.nodes[id], let name = n.flowStart else { return nil }
            return ["name": .string(name), "frame": .string(r.short(id))]
        }
        let view = editor.visiblePageRect
        return [.json(JSONValue.compact([
            "id": .string(ws.id(of: editor)),
            "title": .string(ws.title(of: host)),
            "path": .optional(ws.fileURL(of: host)?.path),
            "brief": .optional(doc.brief),
            "currentPage": ["id": .string(r.short(editor.currentPageID)), "name": .string(editor.currentPage.name)],
            "pages": .array(pages),
            "selection": .array(doc.sortedByZ(Array(editor.selection)).map { brief($0, refs: r) }),
            "viewport": ["x": .rounded(view.minX, places: 1), "y": .rounded(view.minY, places: 1),
                         "width": .rounded(view.width, places: 1), "height": .rounded(view.height, places: 1),
                         "zoom": .rounded(editor.camera.zoom)],
            "flows": flows.isEmpty ? .null : .array(flows),
            "styles": ["colors": .number(Double(doc.styles.colors.count)), "texts": .number(Double(doc.styles.texts.count)),
                       "effects": .number(Double(doc.styles.effects.count))],
            "components": .number(Double(Components.mainComponents(in: doc).count)),
            "variables": doc.variables.isEmpty ? .null : .array(doc.variables.collections.map { c in
                .string("\(c.name) (\(c.modes.map(\.name).joined(separator: ", "))): \(doc.variables.variables.filter { $0.collectionID == c.id }.count)")
            }),
            "openComments": .number(Double(doc.comments.filter(\.isOpen).count)),
            "draft": .optional(editor.draftHost?.drafts.first { $0.editor === editor }.map { "You are in your draft \"\($0.name)\": this is the document with its edits." }),
            "layers": .number(Double(doc.nodes.count)),
        ]))]
    }

    // MARK: Reading

    func getTree(_ args: AgentArguments) throws -> [JSONValue] {
        let r = refs()
        let depth = args.int("depth", default: 8)
        var lines: [String] = []
        let limit = 1500
        func walk(_ id: UUID, level: Int) {
            guard let n = doc.nodes[id], lines.count < limit else { return }
            lines.append(String(repeating: "  ", count: level) + treeLine(n, refs: r))
            guard level < depth, !n.childIDs.isEmpty else { return }
            if n.isInstance, level > 0 { return }
            // Top of the stack first, as in the layers panel.
            for c in n.childIDs.reversed() { walk(c, level: level + 1) }
        }
        if let root = args.optionalString("root") {
            walk(try node(root, refs: r), level: 0)
        } else {
            let pi = try page(args.optionalString("page"), refs: r) ?? editor.pageIndex
            let p = doc.pages[pi]
            lines.append("page \"\(p.name)\" [\(r.short(p.id))] background #\(p.background.hex)")
            for id in p.rootIDs.reversed() { walk(id, level: 1) }
            if p.rootIDs.isEmpty { lines.append("  (empty)") }
        }
        if lines.count >= limit { lines.append("… truncated at \(limit) layers; pass root or a smaller depth.") }
        return [.text(lines.joined(separator: "\n"))]
    }

    func treeLine(_ n: Node, refs r: AgentRefs) -> String {
        let origin = AgentNodeCodec.frameOrigin(of: n.parentID, in: doc)
        func f(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v) }
        var s = "\(n.isBoolean ? "boolean-\(n.booleanOp!.rawValue)" : n.kind.rawValue) \"\(n.name)\" [\(r.short(n.id))] \(f(n.x - origin.x)),\(f(n.y - origin.y)) \(f(n.width))×\(f(n.height))"
        if n.rotation != 0 { s += " rot\(f(n.rotation))" }
        if let a = n.autoLayout {
            var t = " auto(\(a.direction == .horizontal ? "row" : "column") gap \(f(a.gap))"
            let p = [a.paddingTop, a.paddingRight, a.paddingBottom, a.paddingLeft]
            if p.contains(where: { $0 != 0 }) { t += " pad \(Set(p).count == 1 ? f(p[0]) : p.map(f).joined(separator: ","))" }
            t += a.spaceBetween ? " space-between" : (a.primary != .start ? " \(a.primary.rawValue)" : "")
            if a.counter != .start { t += " cross-\(a.counter.rawValue)" }
            if a.wrap { t += " wrap" }
            s += t + ")"
        }
        if let ls = n.layoutSizing {
            if ls.horizontal != .fixed { s += " w:\(ls.horizontal.rawValue)" }
            if ls.vertical != .fixed { s += " h:\(ls.vertical.rawValue)" }
            if ls.absolute { s += " absolute" }
        }
        if let fill = n.fills.last(where: \.isEnabled) {
            s += fill.kind == .solid ? " fill #\(fill.color.hex)\(fill.color.a < 1 ? "@\(f(fill.color.a * 100))%" : "")" : " fill \(fill.kind.rawValue)"
            if n.fills.filter(\.isEnabled).count > 1 { s += "+\(n.fills.filter(\.isEnabled).count - 1)" }
        }
        if let st = n.strokes.first(where: \.isEnabled) { s += " stroke #\(st.color.hex)/\(f(st.width))" }
        if n.cornerRadius > 0 { s += " radius \(f(n.cornerRadius))" }
        if n.opacity < 1 { s += " opacity \(f(n.opacity * 100))%" }
        if n.shadows.contains(where: \.isEnabled) { s += " shadow" }
        if n.kind == .text, let t = n.text {
            let st = n.textStyle ?? TextStyle()
            let short = t.count > 60 ? String(t.prefix(57)) + "…" : t
            s += " \(st.fontFamily) \(f(st.fontSize))/\(st.weight) \"\(short.replacingOccurrences(of: "\n", with: "⏎"))\""
        }
        if n.isMainComponent { s += n.isVariantSet ? " component-set" : " component" }
        if n.isVariantSet, !n.isMainComponent { s += " component-set" }
        if n.isInstance, let m = n.componentID { s += " instance-of \"\(Components.displayName(ofMain: m, in: doc))\"" }
        if n.isMask == true { s += " mask" }
        if !n.isVisible { s += " hidden" }
        if n.isLocked { s += " locked" }
        if let i = n.interactions, !i.isEmpty { s += " interactions:\(i.count)" }
        if let flow = n.flowStart { s += " flow-start \"\(flow)\"" }
        return s
    }

    func getNodes(_ args: AgentArguments) throws -> [JSONValue] {
        let r = refs()
        let ids = try nodes(args, refs: r)
        let depth = args.int("depth", default: 0)
        return [.json(.array(ids.compactMap { AgentNodeCodec.describe($0, in: doc, refs: r, depth: depth) }))]
    }

    func findNodes(_ args: AgentArguments) -> [JSONValue] {
        let r = refs()
        let types = Set((args.strings("types") ?? []).compactMap(LayerTypeFilter.init(rawValue:)))
        let filter = LayerFilter(query: args.optionalString("query") ?? "", types: types, allPages: args.bool("allPages", default: false))
        guard filter.isActive else { return [.text("Give a query or types to search for.")] }
        let result = LayerSearch.run(filter, in: doc, currentPage: editor.currentPageID)
        let limit = args.int("limit", default: 100)
        let hits: [JSONValue] = result.hits.prefix(limit).map { h in
            JSONValue.compact([
                "id": .string(r.short(h.id)), "name": .string(h.name), "type": .string(h.kind.rawValue),
                "path": .string(h.trail.joined(separator: " / ")),
                "text": .optional(h.snippet),
            ])
        }
        return [.json(["total": .number(Double(result.total)), "results": .array(hits)])]
    }

    /// Work a tool has checked and prepared that needs only a snapshot of the document, so it can
    /// run away from the main thread.
    typealias Drawing = @Sendable () throws -> [JSONValue]

    func screenshot(_ args: AgentArguments) throws -> Drawing {
        let r = refs()
        var targets: [UUID]
        var pi = editor.pageIndex
        if let p = try page(args.optionalString("page"), refs: r) {
            pi = p
            targets = doc.pages[p].rootIDs
        } else if let list = args.strings("ids"), !list.isEmpty {
            targets = try list.map { try node($0, refs: r) }
            pi = doc.pageIndex(containing: targets[0]) ?? pi
        } else if !editor.selection.isEmpty {
            targets = doc.sortedByZ(Array(editor.selection))
        } else {
            targets = editor.currentPage.rootIDs
        }
        targets = targets.filter { doc.nodes[$0]?.isVisible == true }
        guard !targets.isEmpty, let bounds = Exporter.bounds(targets, in: doc), bounds.width > 0 || bounds.height > 0 else {
            return { [.text("Nothing visible to render.")] }
        }
        let maxSize = Double(args.int("maxSize", default: 1568))
        let longest = max(bounds.width, bounds.height)
        var scale = args.double("scale") ?? (longest < 400 ? 2 : 1)
        scale = min(scale, maxSize / max(longest, 1))
        let doc = doc, ids = targets, size = scale, background = doc.pages[pi].background
        let label = targets.count == 1 ? "\"\(doc.nodes[targets[0]]?.name ?? "")\"" : "\(targets.count) layers"
        return {
            guard let image = Exporter.image(ids: ids, document: doc, scale: size, background: background),
                  let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                throw AgentError("Rendering failed.")
            }
            return [
                .image(png),
                .text("\(label): \(Int(bounds.width))×\(Int(bounds.height)) pt at (\(Int(bounds.minX)), \(Int(bounds.minY))), rendered at \(String(format: "%.2f", size))× (\(image.width)×\(image.height) px)."),
            ]
        }
    }

    func export(_ args: AgentArguments) throws -> Drawing {
        let r = refs()
        let ids = try nodes(args, refs: r)
        guard let format = ExportFormat(rawValue: try args.string("format").lowercased()) else {
            throw AgentError("format must be one of \(ExportFormat.allCases.map(\.rawValue).joined(separator: ", ")).")
        }
        let scale = args.double("scale") ?? 1
        let doc = doc
        let path = args.optionalString("path")
        let shortIDs = ids.map { r.short($0) }
        return {
            var out: [JSONValue] = []
            if let path {
                let expanded = AgentFiles.expand(path)
                var isDir: ObjCBool = false
                let folder = path.hasSuffix("/") || (FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir) && isDir.boolValue) || ids.count > 1
                let base = URL(fileURLWithPath: expanded)
                if folder { try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true) }
                var written: [String] = []
                for id in ids {
                    try Task.checkCancellation()
                    guard let data = Exporter.data(ids: [id], document: doc, format: format, scale: scale) else { continue }
                    let setting = ExportSetting(scale: scale, format: format, suffix: "")
                    let url = folder ? base.appending(path: Exporter.fileName(for: doc.nodes[id], setting: setting)) : base
                    do { try data.write(to: url) } catch {
                        throw AgentError("Couldn't write \(url.path): \(error.localizedDescription) Designer can only write inside ~/Documents/Designer or ~/Downloads; export there, or omit path to get the data back.")
                    }
                    written.append(url.path)
                }
                return [.json(["written": .array(written.map { .string($0) })])]
            }
            for (id, short) in zip(ids, shortIDs) {
                try Task.checkCancellation()
                guard let data = Exporter.data(ids: [id], document: doc, format: format, scale: scale) else { continue }
                let name = doc.nodes[id]?.name ?? "Layer"
                switch format {
                case .svg: out.append(.text(String(decoding: data, as: UTF8.self)))
                case .png: out.append(.image(data))
                case .jpg: out.append(.image(data, mimeType: "image/jpeg"))
                default:
                    let mime = format == .pdf ? "application/pdf" : format == .heic ? "image/heic" : "image/tiff"
                    out.append(["type": "resource", "resource": [
                        "uri": .string("designer://export/\(short).\(format.fileExtension)"),
                        "mimeType": .string(mime), "blob": .string(data.base64EncodedString()),
                    ]])
                }
                if ids.count > 1 { out.append(.text("↑ \(name)")) }
            }
            return out.isEmpty ? [.text("Nothing to export.")] : out
        }
    }

    func getStyles() -> [JSONValue] {
        let r = refs()
        func list<T: Encodable & Identifiable>(_ items: [T]) -> JSONValue where T.ID == UUID {
            .array(items.compactMap { s in
                guard var o = (try? JSONValue.from(s))?.objectValue else { return nil }
                o["id"] = .string(r.short(s.id))
                o["libraryID"] = nil
                return AgentNodeCodec.present(.object(o), key: nil, refs: r)
            })
        }
        return [.json(["colors": list(doc.styles.colors), "texts": list(doc.styles.texts), "effects": list(doc.styles.effects)])]
    }

    func getComponents() -> [JSONValue] {
        let r = refs()
        func props(_ main: UUID) -> JSONValue {
            let defs = Components.properties(ofMain: main, in: doc)
            guard !defs.isEmpty else { return .null }
            return .array(defs.map { ["id": .string(r.short($0.id)), "name": .string($0.name), "kind": .string($0.kind.rawValue), "default": .string($0.defaultValue)] })
        }
        func code(_ n: Node) -> JSONValue { n.codeLink.map { JSONValue.compact(["path": .string($0.path), "symbol": .optional($0.symbol)]) } ?? .null }
        func pageName(_ id: UUID) -> JSONValue { .optional(doc.pageIndex(containing: id).map { doc.pages[$0].name }) }
        let sets: [JSONValue] = Components.componentSets(in: doc).compactMap { set in
            guard let n = doc.nodes[set] else { return nil }
            let variants = Components.variants(of: set, in: doc)
            let names = Components.variantPropertyNames(of: set, in: doc)
            return JSONValue.compact([
                "id": .string(r.short(set)), "name": .string(n.name), "page": pageName(set), "usage": .optional(n.usageNote), "code": code(n),
                "variantProperties": .object(Dictionary(uniqueKeysWithValues: names.map { ($0, JSONValue.array(Components.values(of: $0, in: set, doc: doc).map { .string($0) })) })),
                "variants": .array(variants.compactMap { v in
                    guard let vn = doc.nodes[v] else { return nil }
                    return ["id": .string(r.short(v)), "values": .object((vn.variantValues ?? [:]).mapValues { .string($0) })]
                }),
                "properties": variants.first.map(props) ?? .null,
            ])
        }
        let mains: [JSONValue] = Components.mainComponents(in: doc).filter { Components.setContaining($0, in: doc) == nil }.compactMap { id in
            guard let n = doc.nodes[id] else { return nil }
            return JSONValue.compact([
                "id": .string(r.short(id)), "name": .string(n.name), "page": pageName(id), "usage": .optional(n.usageNote), "code": code(n),
                "size": .string("\(Int(n.width))×\(Int(n.height))"),
                "properties": props(id),
                "instances": .number(Double(Components.instances(of: id, in: doc).count)),
            ])
        }
        return [.json(["components": .array(mains), "componentSets": .array(sets)])]
    }

    // MARK: Writing

    func createNodes(_ args: AgentArguments) throws -> [JSONValue] {
        let specs = try args.array("nodes")
        let r = refs()
        let parent = try args.optionalString("parent").map { try node($0, refs: r) }
        let pi = try parent.flatMap { doc.pageIndex(containing: $0) } ?? page(args.optionalString("page"), refs: r) ?? editor.pageIndex
        let index = args.raw["index"]?.intValue
        // White, not the app's appearance-based default: an agent can't see whether the Mac is in
        // dark mode, so the same spec must give the same design.
        var builder = AgentBuilder(doc: doc, pageIndex: pi, frameFill: .white)
        builder.catalog = editor.libraryCatalog
        for (i, spec) in specs.enumerated() {
            do { try builder.build(spec, parent: parent, index: index.map { $0 + i }) } catch let e as AgentError {
                throw AgentError(specs.count > 1 ? "nodes[\(i)]: \(e.message) Nothing was created." : "\(e.message) Nothing was created.")
            }
        }
        let built = builder.doc, page = doc.pages[pi]
        let roots = parent.map { p in built.nodes[p]?.childIDs.filter { builder.doc.nodes[$0] != nil && doc.nodes[$0] == nil } ?? [] } ?? builder.created
        editor.commitTextEditing()
        editor.perform(specs.count == 1 ? "Agent: Create Layer" : "Agent: Create Layers") { $0 = built }
        if args.bool("select", default: false) { show(roots) }
        let after = refs()
        var reply: [String: JSONValue] = ["created": .array(roots.map { outline($0, refs: after) })]
        if page.id != host.currentPageID { reply["page"] = .string("\(page.name) (the user is on \(host.currentPage.name))") }
        if !builder.notes.isEmpty { reply["notes"] = .array(Array(Set(builder.notes)).sorted().map { .string($0) }) }
        return [.json(.object(reply))]
    }

    func updateNodes(_ args: AgentArguments) throws -> [JSONValue] {
        var updates: [(String, [String: JSONValue])] = []
        if let list = args["updates"]?.arrayValue {
            for (i, u) in list.enumerated() {
                guard var o = u.objectValue, let id = o.removeValue(forKey: "id")?.stringValue else {
                    throw AgentError("updates[\(i)] needs an \"id\".")
                }
                updates.append((id, o))
            }
        }
        if let ids = args.strings("ids"), let props = args.object("properties") {
            updates += ids.map { ($0, props) }
        }
        guard !updates.isEmpty else { throw AgentError("Pass updates: [{id, …properties}] or ids with properties.") }
        var notes: [String] = []
        let changed: [UUID] = try transact(updates.count == 1 ? "Agent: Edit Layer" : "Agent: Edit Layers") { d, r in
            try updates.enumerated().map { i, u in
                guard let id = r.resolve(u.0), d.nodes[id] != nil else { throw AgentError("updates[\(i)]: no layer \"\(u.0)\". Nothing was changed.") }
                do { notes += try AgentNodeCodec.apply(u.1, to: id, in: &d, refs: r) } catch let e as AgentError {
                    throw AgentError("updates[\(i)] (\(d.nodes[id]?.name ?? u.0)): \(e.message) Nothing was changed.")
                }
                return id
            }
        }
        let r = refs()
        var reply: [String: JSONValue] = ["updated": .array(changed.map { brief($0, refs: r) })]
        if !notes.isEmpty { reply["notes"] = .array(Array(Set(notes)).sorted().map { .string($0) }) }
        return [.json(.object(reply))]
    }

    func deleteNodes(_ args: AgentArguments) throws -> [JSONValue] {
        let r = refs()
        let ids = try nodes(args, refs: r)
        let top = ids.filter { id in !doc.ancestors(of: id).contains { ids.contains($0) } }
        let names = top.compactMap { doc.nodes[$0]?.name }
        try transact("Agent: Delete") { d, _ in for id in top { d.delete(id) } }
        editor.selection = editor.selection.filter { doc.nodes[$0] != nil }
        return [.text("Deleted \(names.count) layer\(names.count == 1 ? "" : "s"): \(names.joined(separator: ", ")).")]
    }

    func moveNodes(_ args: AgentArguments) throws -> [JSONValue] {
        let r = refs()
        let ids = try nodes(args, refs: r, defaultToSelection: false)
        let parent = try args.optionalString("parent").map { try node($0, refs: r) }
        if let parent {
            guard let p = doc.nodes[parent], p.kind.isContainer else { throw AgentError("The new parent must be a frame or group.") }
            if p.isInstanceLayer { throw AgentError("Layers can't be moved into an instance; edit its main component instead.") }
            for id in ids where id == parent || doc.isAncestor(id, of: parent) {
                throw AgentError("Can't move \"\(doc.nodes[id]!.name)\" into itself.")
            }
        }
        let pi = try parent.flatMap { doc.pageIndex(containing: $0) } ?? page(args.optionalString("page"), refs: r) ?? doc.pageIndex(containing: ids[0]) ?? editor.pageIndex
        let index = args.raw["index"]?.intValue
        try transact("Agent: Move Layers") { d, _ in
            for (i, id) in d.sortedByZ(ids).enumerated() {
                d.move(id, toParent: parent, pageIndex: pi, at: index.map { $0 + i })
                // Fill and absolute only meant something in the old parent.
                if var s = d.nodes[id]?.layoutSizing, parent.flatMap({ d.nodes[$0]?.autoLayout }) == nil {
                    if s.horizontal == .fill { s.horizontal = .fixed }
                    if s.vertical == .fill { s.vertical = .fixed }
                    d.nodes[id]?.layoutSizing = s
                }
            }
        }
        return [.json(["moved": .array(ids.map { brief($0, refs: r) }), "parent": parent.map { brief($0, refs: r) } ?? .string("page \(doc.pages[pi].name)")])]
    }

    func duplicateNodes(_ args: AgentArguments) throws -> [JSONValue] {
        let ids = try nodes(args, refs: refs())
        editor.commitTextEditing()
        editor.selection = Set(ids)
        editor.duplicateSelection()
        let r = refs()
        return [.json(["copies": .array(doc.sortedByZ(Array(editor.selection)).map { outline($0, refs: r) })])]
    }

    func runCommand(_ args: AgentArguments) throws -> [JSONValue] {
        let command = try args.string("command")
        let r = refs()
        if let list = args.strings("ids"), !list.isEmpty {
            let ids = try list.map { try node($0, refs: r) }
            if let pi = doc.pageIndex(containing: ids[0]), pi != editor.pageIndex { editor.selectPage(doc.pages[pi].id) }
            editor.selection = Set(ids)
        }
        editor.commitTextEditing()
        let before = editor.contentVersion
        try AgentCommands.run(command, on: editor)
        let changed = editor.contentVersion != before
        // Run on what the user had selected, it leaves them with the result, as the menu would.
        if changed, args.strings("ids")?.isEmpty ?? true { reveal.selection = editor.selection }
        return selectionReply(changed ? "Ran \(command)." : "Ran \(command); the document didn't change (it may not apply to these layers).")
    }

    func selectNodes(_ args: AgentArguments) throws -> [JSONValue] {
        let r = refs()
        let ids = try nodes(args, refs: r, defaultToSelection: false)
        if let pi = doc.pageIndex(containing: ids[0]), pi != editor.pageIndex { editor.selectPage(doc.pages[pi].id) }
        editor.selection = Set(ids.filter { doc.pageIndex(containing: $0) == editor.pageIndex })
        let zooms = args.bool("zoom", default: false)
        if editor !== host { reveal.selection = editor.selection; reveal.zooms = zooms } else if zooms { editor.zoomToSelection() }
        return selectionReply("Selected.")
    }

    /// Has the user end up looking at `ids` once the call's work is in the document.
    private func show(_ ids: [UUID]) {
        reveal.selection = Set(ids)
        if editor === host { reveal.apply(to: host) }
    }

    /// Everything others changed since the agent last asked, then forgotten.
    func getChanges(_ state: AgentParticipant.State) -> [JSONValue] {
        let log = state.others
        state.others.clear()
        guard !log.isEmpty else { return [.text("Nobody else has changed this document since you last looked.")] }
        let r = refs()
        let list = log.ordered.map { Self.describe($0, refs: r) }
        return [.json(JSONValue.compact(["changes": .array(list), "alsoChanged": log.omitted > 0 ? .string("\(log.omitted) more layers, not listed") : .null]))]
    }

    /// Checks layers and everything in them, or a page. Reads only a snapshot, so it can run in the background.
    func checkDesign(_ args: AgentArguments) throws -> Drawing {
        let r = refs()
        let roots: [UUID]
        if let list = args.strings("ids"), !list.isEmpty { roots = try list.map { try node($0, refs: r) } }
        else if let p = try page(args.optionalString("page"), refs: r) { roots = doc.pages[p].rootIDs }
        else { roots = editor.selection.isEmpty ? editor.currentPage.rootIDs : doc.sortedByZ(Array(editor.selection)) }
        let limit = args.int("limit", default: 40)
        let doc = doc
        return {
            var seen = Set<UUID>()
            let ids = roots.flatMap { [$0] + doc.descendants(of: $0) }.filter { seen.insert($0).inserted }
            let issues = AgentChecks.run(ids, in: doc)
            guard !issues.isEmpty else { return [.text("Checked \(ids.count) layers: nothing found. This covers text, contrast, overlaps, alignment, spacing and styles; look at a screenshot for the rest.")] }
            return [.text("Checked \(ids.count) layers, \(issues.count) thing\(issues.count == 1 ? "" : "s") to look at. Some may be intended.\n" + AgentChecks.report(issues, in: doc, refs: r, limit: limit))]
        }
    }

    func managePages(_ args: AgentArguments) throws -> [JSONValue] {
        let r = refs()
        let action = try args.string("action")
        let pi = try page(args.optionalString("page"), refs: r)
        func target() throws -> Int {
            guard let pi else { throw AgentError("\(action) needs \"page\".") }
            return pi
        }
        editor.commitTextEditing()
        var touched: UUID?
        switch action {
        case "create":
            editor.addPage()
            touched = editor.currentPageID
            if let name = args.optionalString("name") { editor.renamePage(editor.currentPageID, to: name) }
        case "rename": editor.renamePage(doc.pages[try target()].id, to: try args.string("name"))
        case "delete":
            guard doc.pages.count > 1 else { throw AgentError("A document needs at least one page.") }
            editor.deletePage(doc.pages[try target()].id)
        case "duplicate":
            editor.duplicatePage(doc.pages[try target()].id)
            touched = editor.currentPageID
            if let name = args.optionalString("name") { editor.renamePage(editor.currentPageID, to: name) }
        case "select":
            let id = doc.pages[try target()].id
            editor.selectPage(id)
            if editor !== host { reveal.page = id }
        case "set_background":
            let i = pi ?? editor.pageIndex
            guard let c = RGBA(hex: try args.string("color")) else { throw AgentError("color must be #RRGGBB.") }
            editor.perform("Agent: Page Color", structure: false) { $0.pages[i].background = c }
        default: throw AgentError("Unknown action \(action).")
        }
        let after = refs()
        // Pages made here stay in the background; "select" is what turns the user's page.
        let shown = reveal.page.flatMap { id in doc.pages.first { $0.id == id } } ?? host.currentPage
        return [.json(JSONValue.compact(["page": touched.map { .string(after.short($0)) } ?? .null, "userIsOn": .string(shown.name),
                       "pages": .array(doc.pages.map { ["id": .string(after.short($0.id)), "name": .string($0.name)] })]))]
    }

    // MARK: Styles

    func style(_ s: String, refs r: AgentRefs) throws -> UUID {
        if let id = r.resolve(s), doc.styles.color(id) != nil || doc.styles.text(id) != nil || doc.styles.effect(id) != nil { return id }
        let all: [(UUID, String)] = doc.styles.colors.map { ($0.id, $0.name) } + doc.styles.texts.map { ($0.id, $0.name) } + doc.styles.effects.map { ($0.id, $0.name) }
        if let m = all.first(where: { $0.1.caseInsensitiveCompare(s) == .orderedSame }) { return m.0 }
        throw AgentError("No style \"\(s)\". Call get_styles.")
    }

    func setStyle(_ args: AgentArguments) throws -> [JSONValue] {
        let kind = try args.string("kind")
        var value = args.object("value") ?? [:]
        if let name = args.optionalString("name") { value["name"] = .string(name) }
        let r = refs()
        let existing = try args.optionalString("id").map { try style($0, refs: r) }
        let id: UUID = try transact(existing == nil ? "Agent: Create Style" : "Agent: Edit Style") { d, _ in
            func merged<T: Codable>(_ base: T, key: String?) throws -> T {
                let m = try AgentNodeCodec.merge(base: try JSONValue.from(base), patch: .object(value), key: key)
                do { return try m.decode(T.self) } catch let e as DecodingError { throw AgentError("Invalid style: \(AgentNodeCodec.describe(e))") }
            }
            switch kind {
            case "color":
                if let id = existing, let i = d.styles.colors.firstIndex(where: { $0.id == id }) {
                    d.styles.colors[i] = try merged(d.styles.colors[i], key: nil); d.styles.colors[i].id = id
                    _ = d.syncStyles(); return id
                }
                guard value["color"] != nil else { throw AgentError("A colour style needs value.color (#RRGGBB or #RRGGBBAA).") }
                var s = try merged(ColorStyle(name: StyleName.unique("Color", among: d.styles.colors.map(\.name)), color: .shapeDefault), key: nil)
                s.id = UUID()
                d.styles.colors.append(s); return s.id
            case "text":
                if let lh = value["lineHeight"]?.stringValue {
                    let size = value["fontSize"]?.doubleValue ?? existing.flatMap { d.styles.text($0)?.fontSize } ?? 16
                    value["lineHeight"] = .number(try AgentNodeCodec.lineHeight(lh, fontSize: size))
                }
                if let w = value["fontWeight"] ?? value["weight"] { value["weight"] = w.stringValue.flatMap(AgentNodeCodec.weight).map { .number(Double($0)) } ?? w; value["fontWeight"] = nil }
                if let id = existing, let i = d.styles.texts.firstIndex(where: { $0.id == id }) {
                    d.styles.texts[i] = try merged(d.styles.texts[i], key: nil); d.styles.texts[i].id = id
                    _ = d.syncStyles(); return id
                }
                var s = try merged(TypeStyle(name: StyleName.unique("Text", among: d.styles.texts.map(\.name))), key: nil)
                s.id = UUID()
                d.styles.texts.append(s); return s.id
            case "effect":
                if let id = existing, let i = d.styles.effects.firstIndex(where: { $0.id == id }) {
                    d.styles.effects[i] = try merged(d.styles.effects[i], key: nil); d.styles.effects[i].id = id
                    _ = d.syncStyles(); return id
                }
                var s = try merged(EffectStyle(name: StyleName.unique("Effect", among: d.styles.effects.map(\.name)), from: Node(kind: .rectangle, name: "", rect: .zero)), key: nil)
                s.id = UUID()
                d.styles.effects.append(s); return s.id
            default: throw AgentError("kind must be color, text or effect.")
            }
        }
        return [.json(["id": .string(refs().short(id))])]
    }

    func deleteStyle(_ args: AgentArguments) throws -> [JSONValue] {
        let id = try style(try args.string("id"), refs: refs())
        editor.deleteStyle(id)
        return [.text("Deleted the style; layers that used it keep their look.")]
    }

    func applyStyle(_ args: AgentArguments) throws -> [JSONValue] {
        let r = refs()
        let ids = try nodes(args, refs: r)
        editor.commitTextEditing()
        editor.selection = Set(ids)
        let index = args.int("index", default: 0)
        let stroke = args.optionalString("target") == "stroke"
        if args.bool("detach", default: false) {
            if stroke { editor.detachStrokeStyle(index) } else { editor.detachFillStyle(index) }
            editor.detachTypeStyle()
            editor.detachEffectStyle()
            return [.text("Detached styles from \(ids.count) layer\(ids.count == 1 ? "" : "s").")]
        }
        let id = try style(try args.string("style"), refs: r)
        if doc.styles.color(id) != nil {
            let missing = ids.filter { id in (stroke ? doc.nodes[id]?.strokes.count : doc.nodes[id]?.fills.count).map { $0 <= index } ?? true }
            if !missing.isEmpty {
                throw AgentError("\(missing.count) layer(s) have no \(stroke ? "stroke" : "fill") \(index) to link; add one with update_nodes first.")
            }
            if stroke { editor.applyColorStyle(id, toStroke: index) } else { editor.applyColorStyle(id, toFill: index) }
        } else if doc.styles.text(id) != nil {
            editor.applyTypeStyle(id)
        } else {
            editor.applyEffectStyle(id)
        }
        return [.text("Applied to \(ids.count) layer\(ids.count == 1 ? "" : "s").")]
    }

    // MARK: Components

    func editComponent(_ args: AgentArguments) throws -> [JSONValue] {
        let action = try args.string("action")
        let r = refs()
        func id(_ key: String) throws -> UUID { try node(try args.string(key), refs: r) }
        func set() throws -> UUID {
            let s = try id("set")
            guard doc.nodes[s]?.isVariantSet == true else { throw AgentError("\"set\" must be a component set (see get_components).") }
            return s
        }
        /// The main whose properties are meant: a set stands for its variants.
        func main(_ key: String) throws -> UUID {
            let c = try id(key)
            if doc.nodes[c]?.isVariantSet == true, let v = Components.variants(of: c, in: doc).first { return v }
            guard doc.nodes[c]?.isComponent == true else { throw AgentError("\"\(key)\" must be a main component or component set.") }
            return c
        }
        func property(of main: UUID, _ s: String) throws -> ComponentProperty {
            let defs = Components.properties(ofMain: main, in: doc)
            guard let p = defs.first(where: { r.resolve(s) == $0.id || $0.name.caseInsensitiveCompare(s) == .orderedSame }) else {
                throw AgentError("No property \"\(s)\". Properties: \(defs.map(\.name).joined(separator: ", ")).")
            }
            return p
        }
        func defaultText(_ v: JSONValue?) -> String? {
            switch v {
            case .bool(let b)?: return b ? "true" : "false"
            case .string(let s)?: return r.resolve(s)?.uuidString ?? s
            default: return nil
            }
        }
        let pi = editor.pageIndex
        var made: UUID?
        switch action {
        case "describe":
            // The set speaks for its variants.
            let c = try id("component")
            guard doc.nodes[c]?.isVariantSet == true || doc.nodes[c]?.isComponent == true else { throw AgentError("\"component\" must be a main component or component set.") }
            try transact("Agent: Describe Component") { d, _ in
                if let usage = args.raw["usage"] { d.nodes[c]?.usageNote = usage.stringValue.flatMap { $0.isEmpty ? nil : $0 } }
                if let link = args.raw["code"] {
                    if link.isNull { d.nodes[c]?.codeLink = nil } else {
                        guard let path = link["path"]?.stringValue ?? link.stringValue, !path.isEmpty else { throw AgentError("code needs a \"path\", e.g. {path:\"src/Button.tsx\", symbol:\"Button\"}.") }
                        d.nodes[c]?.codeLink = CodeLink(path: path, symbol: link["symbol"]?.stringValue)
                    }
                }
            }
        case "add_variant_property":
            let s = try set()
            try transact("Agent: Add Variant Property") { d, _ in
                Components.addVariantProperty(s, in: &d)
                if let name = args.optionalString("name"), let last = d.nodes[s]?.variantProperties?.last {
                    Components.renameVariantProperty(s, from: last, to: name, in: &d)
                }
            }
        case "rename_variant_property":
            let s = try set()
            let from = try args.string("from"), to = try args.string("to")
            try transact("Agent: Rename Variant Property") { d, _ in Components.renameVariantProperty(s, from: from, to: to, in: &d) }
        case "remove_variant_property":
            let s = try set()
            let name = try args.string("name")
            try transact("Agent: Remove Variant Property") { d, _ in Components.removeVariantProperty(s, name, in: &d) }
        case "set_variant_values":
            let v = try id("variant")
            guard let owner = Components.setContaining(v, in: doc) else { throw AgentError("\"variant\" must be a variant in a component set.") }
            let values = try AgentBuilder.variantValues(args.object("values") ?? [:], of: owner, in: doc, existing: false)
            try transact("Agent: Set Variant Values") { d, _ in
                for (k, s) in values { Components.setVariantValue(v, k, to: s, in: &d) }
            }
        case "add_variant":
            let given = try args.optionalString("variant").map { try node($0, refs: r) }
            guard let owner = try given.map({ Components.setContaining($0, in: doc) }) ?? set() else { throw AgentError("\"variant\" must be a variant in a component set.") }
            let values = try AgentBuilder.variantValues(args.object("values") ?? [:], of: owner, in: doc, existing: false)
            // The variant to copy: the one named, else the one that already has most of the values,
            // the last of those alike.
            func shared(_ v: UUID) -> Int { values.count { doc.nodes[v]?.variantValues?[$0.key] == $0.value } }
            guard let source = given ?? Components.variants(of: owner, in: doc).reversed().max(by: { shared($0) < shared($1) }) else { throw AgentError("The set has no variants to copy.") }
            // Values that aren't given stay those of the copied variant.
            let all = (doc.nodes[source]?.variantValues ?? [:]).merging(values) { $1 }
            if !values.isEmpty, let same = Components.variants(of: owner, in: doc).first(where: { doc.nodes[$0]?.variantValues == all }) {
                throw AgentError("There already is a variant \"\(doc.nodes[same]?.name ?? "")\" (\(r.short(same))).")
            }
            made = try transact("Agent: Add Variant") { d, _ in
                let first = values.first
                guard let v = Components.cloneVariant(source, setting: first?.key, to: first?.value, in: &d, pageIndex: pi) else { throw AgentError("Couldn't add a variant.") }
                for (k, s) in values { Components.setVariantValue(v, k, to: s, in: &d) }
                return v
            }
        case "create_property":
            let m = try main("component")
            guard let kind = ComponentPropertyKind(rawValue: try args.string("kind")) else { throw AgentError("kind must be boolean, text or instanceSwap.") }
            let layer = try args.optionalString("layer").map { try node($0, refs: r) }
            let owner = Components.propertyOwner(ofMain: m, in: doc)
            let name = args.optionalString("name")
            let def = defaultText(args["default"])
            made = try transact("Agent: Add Component Property") { d, _ in
                guard let p = Components.createProperty(kind, name: name, owner: owner, bindingLayer: layer, in: &d) else {
                    throw AgentError("Couldn't create the property\(layer == nil ? "" : "; is the layer inside this component?").")
                }
                if let def { Components.setPropertyDefault(p, owner: owner, to: def, in: &d) }
                return p
            }
        case "update_property":
            let m = try main("component")
            let p = try property(of: m, try args.string("property"))
            let owner = Components.propertyOwner(ofMain: m, in: doc)
            let name = args.optionalString("name"), def = defaultText(args["default"])
            try transact("Agent: Edit Component Property") { d, _ in
                if let name { Components.renameProperty(p.id, owner: owner, to: name, in: &d) }
                if let def { Components.setPropertyDefault(p.id, owner: owner, to: def, in: &d) }
            }
        case "delete_property":
            let m = try main("component")
            let p = try property(of: m, try args.string("property"))
            let owner = Components.propertyOwner(ofMain: m, in: doc)
            try transact("Agent: Delete Component Property") { d, _ in Components.deleteProperty(p.id, owner: owner, in: &d) }
        case "bind":
            let layer = try id("layer")
            guard let owner = Components.owner(ofLayer: layer, in: doc), let m = Components.mains(ownedBy: owner, in: doc).first ?? (doc.nodes[owner]?.isComponent == true ? owner : nil) else {
                throw AgentError("The layer isn't inside a main component.")
            }
            if let ps = args.optionalString("property") {
                let p = try property(of: m, ps)
                try transact("Agent: Bind Property") { d, _ in Components.bind(layer, p.kind.binding, to: p.id, in: &d) }
            } else {
                let keys = (doc.nodes[layer]?.boundProps ?? [:]).keys.compactMap(PropertyBinding.init(rawValue:))
                try transact("Agent: Unbind Property") { d, _ in for k in keys { Components.bind(layer, k, to: nil, in: &d) } }
            }
        default:
            throw AgentError("Unknown action \(action).")
        }
        let after = refs()
        var reply: [String: JSONValue] = ["result": .string("Done.")]
        if let made { reply["id"] = .string(after.short(made)) }
        return [.json(.object(reply))]
    }

    func setInstance(_ args: AgentArguments) throws -> [JSONValue] {
        let r = refs()
        let instance = try node(try args.string("instance"), refs: r)
        guard doc.nodes[instance]?.isInstance == true else { throw AgentError("That layer isn't an instance.") }
        let swap = try args.optionalString("swapTo").map { s -> UUID in
            guard let id = r.resolve(s), doc.nodes[id]?.isComponent == true else { throw AgentError("swapTo must be a main component id.") }
            return id
        }
        let reset = try (args.raw["reset"]?.arrayValue ?? []).compactMap(\.stringValue).map { s -> OverrideKey in
            guard let key = OverrideKey(rawValue: s) else { throw AgentError("Nothing called \"\(s)\" can be overridden.") }
            return key
        }
        try transact("Agent: Edit Instance") { d, refs in
            if let swap, !Components.swapMain(instance, to: swap, in: &d) { throw AgentError("Couldn't swap to that component (it may contain this instance).") }
            if let variant = args.object("variant") { try AgentBuilder.setVariant(instance, variant, in: &d) }
            if let props = args.object("properties") { try AgentBuilder.setInstanceProperties(instance, props, in: &d, refs: refs) }
            if !reset.isEmpty { Components.resetOverrides(instance, keys: Set(reset), in: &d) }
            if args.bool("push", default: false) {
                guard Components.canPushOverrides(instance, in: d) else { throw AgentError("Nothing to push, or its main component is in a library or inside another component.") }
                Components.pushOverrides(instance, in: &d)
            }
            if args.bool("resetOverrides", default: false) { Components.resetOverrides(instance, in: &d) }
            if args.bool("detach", default: false) { Components.detach(instance, in: &d) }
        }
        let after = refs()
        return [.json(AgentNodeCodec.describe(instance, in: doc, refs: after) ?? .null)]
    }

    func replaceText(_ args: AgentArguments) throws -> [JSONValue] {
        let find = try args.string("find")
        let replacement = args.raw["replace"]?.stringValue ?? ""
        let options = FindOptions(matchCase: args.bool("matchCase", default: false), wholeWord: args.bool("wholeWord", default: false),
                                  allPages: args.bool("allPages", default: false))
        let matches = FindReplace.matches(of: find, in: doc, currentPage: editor.currentPageID, options)
        guard !matches.isEmpty else { return [.text("No matches for \"\(find)\".")] }
        try transact("Agent: Replace Text") { d, _ in FindReplace.apply(matches, replacement: replacement, in: &d, skipFollowers: true) }
        return [.text("Replaced \(matches.count) occurrence\(matches.count == 1 ? "" : "s") in \(Set(matches.map(\.nodeID)).count) layer(s).")]
    }

    func versions(_ args: AgentArguments) async throws -> [JSONValue] {
        let history = editor.versionHistory
        guard history.store != nil else { throw AgentError("Version history isn't available for this document yet.") }
        switch try args.string("action") {
        case "list":
            await history.refresh()
            return [.json(.array(history.entries.prefix(50).map { e in
                JSONValue.compact(["id": .string(String(e.id.uuidString.prefix(8))), "name": .optional(e.name),
                                   "date": .string(e.date.formatted(.iso8601)), "kind": .string(e.kind.rawValue)])
            }))]
        case "save":
            let name = args.optionalString("name") ?? VersionHistory.defaultName()
            guard let entry = await history.checkpoint(.named, name: name) else { throw AgentError("Couldn't save a version.") }
            await history.refresh()
            return [.text("Saved version \"\(name)\" (\(entry.id.uuidString.prefix(8))).")]
        case "restore":
            await history.refresh()
            let s = try args.string("id").uppercased()
            guard let entry = history.entries.first(where: { $0.id.uuidString.hasPrefix(s) }) else { throw AgentError("No version \(s). Call versions list.") }
            guard await history.restore(entry.id) else { throw AgentError("Restoring failed.") }
            return [.text("Restored \(entry.name ?? entry.date.formatted()). Undo reverts it.")]
        default:
            throw AgentError("action must be list, save or restore.")
        }
    }
}
