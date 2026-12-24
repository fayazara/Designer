import Foundation

/// The tools the agent (MCP) server offers, and their dispatch. Descriptions are written for the
/// model on the other end: they are the only documentation it gets.
enum AgentTools {
    private static func tool(_ name: String, _ title: String, _ description: String,
                             _ properties: [String: JSONValue] = [:], required: [String] = [],
                             readOnly: Bool = false, destructive: Bool = false, idempotent: Bool = false) -> JSONValue {
        var props = properties
        props["document"] = ["type": "string", "description": "Document id, file name or path (from list_documents). Defaults to the front-most document."]
        return [
            "name": .string(name),
            "title": .string(title),
            "description": .string(description),
            "inputSchema": [
                "type": "object",
                "properties": .object(props),
                "required": .array(required.map { .string($0) }),
            ],
            "annotations": [
                "title": .string(title),
                "readOnlyHint": .bool(readOnly),
                "destructiveHint": .bool(destructive),
                "idempotentHint": .bool(idempotent || readOnly),
                "openWorldHint": false,
            ],
        ]
    }

    private static let ids: JSONValue = ["type": "array", "items": ["type": "string"], "description": "Layer ids. Defaults to the current selection."]
    private static let nodeSpec: JSONValue = [
        "type": "object",
        "description": "A layer: {type, name?, x?, y?, width?, height?, …properties, children?}. See the server instructions or get_guide(\"properties\").",
        "additionalProperties": true,
    ]

    static var definitions: [JSONValue] {
        [
            // MARK: Documents
            tool("list_documents", "List documents",
                 "Lists open Designer documents with their ids, titles, file paths and pages (front-most first; tools default to it), and the saved designs in ~/Documents/Designer that aren't open.",
                 readOnly: true),
            tool("get_document", "Get document overview",
                 "The current page, every page with its top-level frames, the selection, the visible area, prototype flows, and counts of styles and components. Start here.",
                 readOnly: true),
            tool("create_document", "New document", "Opens a new, empty, untitled document and makes it front-most. Returns its id."),
            tool("open_document", "Open document",
                 "Opens a .design file: one listed by list_documents, or any file in ~/Documents/Designer or ~/Downloads.",
                 ["path": ["type": "string"]], required: ["path"]),
            tool("save_document", "Save document",
                 "Saves the document. An untitled one shows the Save dialog for the user to pick a place."),

            // MARK: Reading
            tool("get_tree", "Get layer tree",
                 "A compact outline of the layer tree, one layer per line: type, name, [id], position and size (x,y relative to the parent frame), auto layout, fills, text and flags. Cheaper than get_nodes; use it to find ids and check structure after edits.",
                 [
                    "root": ["type": "string", "description": "A layer id to outline from. Defaults to the whole page."],
                    "page": ["type": "string", "description": "Page id or name. Defaults to the current page."],
                    "depth": ["type": "integer", "description": "Levels to show below the root. Defaults to 8."],
                 ], readOnly: true),
            tool("get_nodes", "Get layers",
                 "Full properties of layers as JSON, in the same shape update_nodes and create_nodes accept. Defaults (no shadow, opacity 1, …) are left out.",
                 ["ids": ids, "depth": ["type": "integer", "description": "Levels of children to include in full. Defaults to 0 (children listed by id)."]],
                 readOnly: true),
            tool("find_nodes", "Find layers",
                 "Finds layers by name or text content (case-insensitive substring) and/or type. Returns ids, names, types and their path in the tree.",
                 [
                    "query": ["type": "string"],
                    "types": ["type": "array", "items": ["type": "string", "enum": .array(LayerTypeFilter.allCases.map { .string($0.rawValue) })]],
                    "allPages": ["type": "boolean", "description": "Search every page. Defaults to the current page."],
                    "limit": ["type": "integer", "description": "Defaults to 100."],
                 ], readOnly: true),
            tool("get_screenshot", "Screenshot",
                 "Renders layers (or the whole current page) to a PNG you can look at. Use it to check your work visually after changes.",
                 [
                    "ids": ["type": "array", "items": ["type": "string"], "description": "Layers to render. Defaults to the selection, or the whole page when nothing is selected."],
                    "page": ["type": "string", "description": "Render this whole page instead."],
                    "scale": ["type": "number", "description": "Pixels per point. Defaults to 1 (2 for small layers); lowered to fit maxSize."],
                    "maxSize": ["type": "integer", "description": "Longest side in pixels. Defaults to 1568."],
                 ], readOnly: true),
            tool("export", "Export",
                 "Exports layers as PNG, JPG, HEIC, TIFF, PDF or SVG. Without a path, SVG comes back as text and pictures as images. With a path the file is written there (paths under ~/Documents/Designer or ~/Downloads); a folder path writes one file per layer named after it.",
                 [
                    "ids": ids,
                    "format": ["type": "string", "enum": .array(ExportFormat.allCases.map { .string($0.rawValue) })],
                    "scale": ["type": "number", "description": "Defaults to 1."],
                    "path": ["type": "string", "description": "A file or folder, e.g. ~/Documents/Designer/Exports/icons/."],
                 ], required: ["format"], readOnly: true),
            tool("get_styles", "Get styles",
                 "The document's colour, text and effect styles with their ids and values. Prefer applying these over raw values.",
                 readOnly: true),
            tool("get_components", "Get components",
                 "Main components and component sets (variants) with their ids, variant properties and values, and component properties. Use the ids with create_nodes {type: \"instance\"}.",
                 readOnly: true),

            // MARK: Writing
            tool("create_nodes", "Create layers",
                 "Creates layers from nested specs in one undoable step: whole screens at once. Types: frame, component, group, rectangle, ellipse, polygon, star, line, arrow, vector (pathData), text, image (data/src), svg (markup), instance (component). Children's x/y are relative to their parent frame; in an auto-layout frame they're placed for you. Top-level layers without x/y go to the right of existing content. Returns the new ids. All or nothing: an error leaves the document unchanged.",
                 [
                    "nodes": ["type": "array", "items": nodeSpec],
                    "parent": ["type": "string", "description": "A frame or group to add to. Defaults to the page."],
                    "index": ["type": "integer", "description": "Position among the parent's children, 0 = bottom. Defaults to the top."],
                    "page": ["type": "string", "description": "Page id or name when adding to a page. Defaults to the current page."],
                    "select": ["type": "boolean", "description": "Select the new layers. Defaults to true."],
                 ], required: ["nodes"]),
            tool("update_nodes", "Update layers",
                 "Changes properties of layers in one undoable step. Each update is {id, …properties}; give only what changes. Nested objects merge (autoLayout: {gap: 8} keeps the padding); arrays such as fills replace. null resets a property. Or pass ids plus properties to change many layers the same way. All or nothing.",
                 [
                    "updates": ["type": "array", "items": ["type": "object", "additionalProperties": true]],
                    "ids": ["type": "array", "items": ["type": "string"]],
                    "properties": ["type": "object", "additionalProperties": true, "description": "Applied to every layer in ids."],
                 ], idempotent: true),
            tool("delete_nodes", "Delete layers", "Deletes layers and everything in them. Undoable.",
                 ["ids": ids], destructive: true),
            tool("move_nodes", "Move layers in the tree",
                 "Moves layers into another frame or group, to the page's top level, or to another page, keeping where they are on the page (except in auto layout, which places them). Use update_nodes x/y to move on the canvas.",
                 [
                    "ids": ["type": "array", "items": ["type": "string"]],
                    "parent": ["type": "string", "description": "The new parent's id. Omit (or null) for the page's top level."],
                    "index": ["type": "integer", "description": "Position among the new siblings, 0 = bottom. Defaults to the top."],
                    "page": ["type": "string", "description": "Move to this page (top level)."],
                 ], required: ["ids"]),
            tool("duplicate_nodes", "Duplicate layers",
                 "Duplicates layers the way ⌘D does (instances stay linked, copies sit beside or on top of the originals) and selects the copies. Returns their ids.",
                 ["ids": ids]),
            tool("run_command", "Run command",
                 "Runs one of Designer's menu commands on layers, exactly as the user would: grouping, booleans, auto layout, components, masks, alignment, ordering, flipping, zoom and Present. Selects ids first (defaults to the selection) and returns the resulting selection, e.g. the new group or component.",
                 [
                    "command": ["type": "string", "enum": .array(AgentCommands.all.map { .string($0) })],
                    "ids": ids,
                 ], required: ["command"]),
            tool("select_nodes", "Select layers",
                 "Selects layers in the window (switching page if needed), so the user sees what you mean. zoom: true also zooms the canvas to them.",
                 ["ids": ["type": "array", "items": ["type": "string"]], "zoom": ["type": "boolean"]], required: ["ids"], idempotent: true),
            tool("undo", "Undo", "Undoes the last steps on the document's undo stack (yours or the user's). Returns what was undone.",
                 ["steps": ["type": "integer", "description": "Defaults to 1."]]),
            tool("redo", "Redo", "Redoes undone steps.", ["steps": ["type": "integer", "description": "Defaults to 1."]]),
            tool("manage_pages", "Manage pages",
                 "Adds, renames, deletes, duplicates or switches to a page, or sets its background colour.",
                 [
                    "action": ["type": "string", "enum": ["create", "rename", "delete", "duplicate", "select", "set_background"]],
                    "page": ["type": "string", "description": "Page id or name (not needed for create)."],
                    "name": ["type": "string"],
                    "color": ["type": "string", "description": "#RRGGBB for set_background."],
                 ], required: ["action"]),

            // MARK: Styles and components
            tool("set_style", "Create or update style",
                 "Creates a shared style, or updates one when id is given; layers using it update everywhere. color: {color}. text: {fontFamily, fontSize, weight, lineHeight, letterSpacing, paragraphSpacing, textCase}. effect: {shadows, layerBlur, backgroundBlur}. Returns the style id.",
                 [
                    "kind": ["type": "string", "enum": ["color", "text", "effect"]],
                    "id": ["type": "string"],
                    "name": ["type": "string", "description": "Use / to group, e.g. \"Brand/Primary\"."],
                    "value": ["type": "object", "additionalProperties": true],
                 ], required: ["kind"]),
            tool("delete_style", "Delete style", "Deletes a style. Layers keep its look but stop following it.",
                 ["id": ["type": "string"]], required: ["id"], destructive: true),
            tool("apply_style", "Apply style",
                 "Links layers to a style: a colour style to a fill (or stroke), a text style to text layers, an effect style to any layer. detach: true unlinks instead.",
                 [
                    "style": ["type": "string", "description": "Style id or name."],
                    "ids": ids,
                    "target": ["type": "string", "enum": ["fill", "stroke"], "description": "For colour styles. Defaults to fill."],
                    "index": ["type": "integer", "description": "Which fill or stroke. Defaults to 0."],
                    "detach": ["type": "boolean"],
                 ]),
            tool("edit_component", "Edit component",
                 "Variant and component property definitions. Actions: add_variant_property {set, name}, rename_variant_property {set, from, to}, remove_variant_property {set, name}, set_variant_values {variant, values}, add_variant {set, values}, create_property {component, kind (boolean|text|instanceSwap), name, default, layer?}, update_property {component, property, name?, default?}, delete_property {component, property}, bind {layer, property|null}. Combine variants with run_command combine_as_variants.",
                 [
                    "action": ["type": "string", "enum": ["add_variant_property", "rename_variant_property", "remove_variant_property", "set_variant_values", "add_variant", "create_property", "update_property", "delete_property", "bind"]],
                    "set": ["type": "string"], "variant": ["type": "string"], "component": ["type": "string"],
                    "property": ["type": ["string", "null"]], "layer": ["type": "string"],
                    "name": ["type": "string"], "from": ["type": "string"], "to": ["type": "string"],
                    "kind": ["type": "string", "enum": ["boolean", "text", "instanceSwap"]],
                    "default": ["type": ["string", "boolean"]],
                    "values": ["type": "object", "additionalProperties": ["type": "string"]],
                 ], required: ["action"]),
            tool("set_instance", "Configure instance",
                 "Sets an instance's variant (by property name → value) and component properties (by name or id → value), swaps it to another component, resets its overrides or detaches it.",
                 [
                    "instance": ["type": "string"],
                    "variant": ["type": "object", "additionalProperties": ["type": "string"]],
                    "properties": ["type": "object", "additionalProperties": true],
                    "swapTo": ["type": "string", "description": "Component id."],
                    "resetOverrides": ["type": "boolean"],
                    "detach": ["type": "boolean"],
                 ], required: ["instance"]),
            tool("replace_text", "Find and replace text",
                 "Replaces text inside text layers, keeping each layer's styling. Returns how many were replaced.",
                 [
                    "find": ["type": "string"], "replace": ["type": "string"],
                    "matchCase": ["type": "boolean"], "wholeWord": ["type": "boolean"], "allPages": ["type": "boolean"],
                 ], required: ["find", "replace"]),
            tool("versions", "Version history",
                 "Lists saved versions, saves a named version (a checkpoint you can return to), or restores one (undoable).",
                 [
                    "action": ["type": "string", "enum": ["list", "save", "restore"]],
                    "name": ["type": "string"], "id": ["type": "string"],
                 ], required: ["action"]),

            // MARK: Scripting and help
            tool("run_script", "Run script",
                 "Runs JavaScript with a `designer` object whose methods are these tools (designer.getTree({}), designer.createNodes({nodes}), designer.updateNodes({updates}), …), taking and returning plain objects. For loops, computed layouts and bulk edits in one call. All changes are one undo step. Return a value or console.log to report back. See get_guide(\"scripting\").",
                 ["code": ["type": "string"]], required: ["code"]),
            tool("get_guide", "Get guide",
                 "Reference for agents: properties (every layer property and shorthand), layout (auto layout and constraints), components, prototyping, scripting, workflow.",
                 ["topic": ["type": "string", "enum": .array(AgentGuide.topics.map { .string($0) })]], required: ["topic"], readOnly: true),
        ]
    }

    static let names: Set<String> = Set(definitions.compactMap { $0["name"]?.stringValue })
    static let readOnlyNames: Set<String> = Set(definitions.compactMap {
        $0["annotations"]?["readOnlyHint"]?.boolValue == true ? $0["name"]?.stringValue : nil
    })

    /// Runs a tool. Returns MCP content blocks.
    static func call(_ name: String, _ args: AgentArguments) async throws -> [JSONValue] {
        try Task.checkCancellation()
        if name == "list_documents" { return AgentHandlers.listDocuments() }
        if name == "create_document" { return try await AgentHandlers.createDocument() }
        if name == "open_document" { return try await AgentHandlers.openDocument(args) }
        if name == "get_guide" { return [.text(AgentGuide.text(args.optionalString("topic") ?? "workflow"))] }
        let editor = try await AgentWorkspace.shared.resolve(args.optionalString("document"))
        let h = AgentHandlers(editor: editor)
        switch name {
        case "versions": return try await h.versions(args)
        case "run_script": return try await AgentScript.run(args.string("code"), editor: editor)
        // Drawn in the background: the user may be working while an agent looks.
        case "get_screenshot", "export":
            let draw = try name == "export" ? h.export(args) : h.screenshot(args)
            return try await Task.detached(priority: .userInitiated) { try draw() }.value
        default:
            // Undo and redo close event groups themselves; read-only tools have nothing to group.
            if readOnlyNames.contains(name) || name == "undo" || name == "redo" {
                guard let content = try dispatch(name, args, h) else { throw AgentError("Unknown tool \(name).") }
                return content
            }
            return try editor.inOwnUndoGroup {
                guard let content = try dispatch(name, args, h) else { throw AgentError("Unknown tool \(name).") }
                return content
            }
        }
    }

    /// Tools that run synchronously against one document (and so can be called from scripts).
    static func dispatch(_ name: String, _ args: AgentArguments, _ h: AgentHandlers) throws -> [JSONValue]? {
        switch name {
        case "get_guide": return [.text(AgentGuide.text(args.optionalString("topic") ?? "workflow"))]
        case "get_document": return h.getDocument()
        case "save_document": return h.saveDocument()
        case "get_tree": return try h.getTree(args)
        case "get_nodes": return try h.getNodes(args)
        case "find_nodes": return h.findNodes(args)
        case "get_screenshot": return try h.screenshot(args)()
        case "export": return try h.export(args)()
        case "get_styles": return h.getStyles()
        case "get_components": return h.getComponents()
        case "create_nodes": return try h.createNodes(args)
        case "update_nodes": return try h.updateNodes(args)
        case "delete_nodes": return try h.deleteNodes(args)
        case "move_nodes": return try h.moveNodes(args)
        case "duplicate_nodes": return try h.duplicateNodes(args)
        case "run_command": return try h.runCommand(args)
        case "select_nodes": return try h.selectNodes(args)
        case "undo": return h.undo(args, redo: false)
        case "redo": return h.undo(args, redo: true)
        case "manage_pages": return try h.managePages(args)
        case "set_style": return try h.setStyle(args)
        case "delete_style": return try h.deleteStyle(args)
        case "apply_style": return try h.applyStyle(args)
        case "edit_component": return try h.editComponent(args)
        case "set_instance": return try h.setInstance(args)
        case "replace_text": return try h.replaceText(args)
        default: return nil
        }
    }
}

nonisolated extension JSONValue {
    static func text(_ s: String) -> JSONValue { ["type": "text", "text": .string(s)] }
    static func json(_ v: JSONValue) -> JSONValue { .text(v.compactString) }
    static func image(_ png: Data, mimeType: String = "image/png") -> JSONValue {
        ["type": "image", "data": .string(png.base64EncodedString()), "mimeType": .string(mimeType)]
    }
}
