import Foundation

/// What agents read about Designer: the server instructions (sent once, at connection) and the
/// longer reference topics behind `get_guide` and the `designer://guide/…` resources. Enum
/// values are listed from the model's own cases so the reference can't drift from the app.
enum AgentGuide {
    private static func cases<T: CaseIterable & RawRepresentable>(_: T.Type) -> String where T.RawValue == String {
        T.allCases.map(\.rawValue).joined(separator: "|")
    }

    static let instructions = """
    Designer is a native macOS design tool (frames, auto layout, components and variants, styles, \
    prototyping). These tools work on the documents open in the app, live: the user sees every change \
    on their canvas, and each tool call is one step on the document's undo stack (named "Agent: …").

    Workflow: get_document (pages, frames, selection) → get_tree for structure and ids → change with \
    create_nodes / update_nodes / run_command → get_screenshot to check the result visually. Tools act on \
    the current selection when ids are omitted, so "this", "the selected frame" means the selection. \
    Reuse what the document has: get_styles and apply_style, get_components and {type:"instance"}.

    Layers: ids are short strings like "1A2B3C4D". x/y are relative to the parent frame (top-level \
    layers: page coordinates); width/height are the layer's size. Colours are "#RRGGBB" or "#RRGGBBAA". \
    create_nodes takes nested specs and builds a whole screen in one call, e.g. \
    {type:"frame", name:"Card", width:320, autoLayout:{direction:"column", gap:12, padding:24}, \
    fill:"#FFFFFF", cornerRadius:16, children:[{type:"text", text:"Title", fontSize:20, fontWeight:600}, \
    {type:"rectangle", width:"fill", height:120, fill:"#E5E7EB"}]}. Inside auto layout, width/height \
    take "fill" or "hug" as well as numbers. get_nodes returns the full property JSON in the same shape \
    update_nodes accepts. get_guide("properties") lists every property; get_guide("layout"), \
    ("components"), ("prototyping") and ("scripting") cover the rest. run_script runs JavaScript against \
    the same tools for loops and bulk edits.
    """

    static let topics = ["workflow", "properties", "layout", "components", "prototyping", "scripting"]

    static var resources: [JSONValue] {
        topics.map { ["uri": .string("designer://guide/\($0)"), "name": .string("guide-\($0)"), "title": .string("Designer guide: \($0)"), "mimeType": "text/markdown"] }
    }

    static func resourceText(_ uri: String) -> String? {
        guard uri.hasPrefix("designer://guide/") else { return nil }
        let topic = String(uri.dropFirst("designer://guide/".count))
        return topics.contains(topic) ? text(topic) : nil
    }

    static func text(_ topic: String) -> String {
        switch topic {
        case "properties": properties
        case "layout": layout
        case "components": components
        case "prototyping": prototyping
        case "scripting": scripting
        default: workflow
        }
    }

    static let workflow = """
    # Working in Designer

    1. Orient: get_document (pages, top-level frames, selection), then get_tree (one line per layer with \
    ids, geometry, auto layout, fills and text). get_nodes only for the layers you need in full.
    2. Build with create_nodes: nested specs, a whole screen per call. Put screens in top-level frames \
    (e.g. 390×844 for a phone, 1440×900 for desktop). Prefer auto layout for anything that stacks.
    3. Adjust with update_nodes (batch many layers in one call) and run_command (group, booleans, \
    create_component, align, …).
    4. Look: get_screenshot of the frame you changed. Fix what looks wrong; check text isn't clipped.
    5. Reuse: get_styles/apply_style for colours and type; get_components and instances instead of copies.

    Each call is one undo step; undo/redo work too. Errors leave the document unchanged and say what to fix.
    select_nodes {zoom:true} shows the user what you mean. versions {action:"save"} checkpoints big changes.
    Files: designs live in ~/Documents/Designer (list_documents lists them); new documents are saved there automatically.
    File paths (export, images, open_document) work under ~/Documents/Designer and ~/Downloads.
    """

    static var properties: String {
        """
        # Layer properties

        Every layer has: type, name, x, y, width, height, rotation (degrees), opacity (0–1), \
        blendMode (\(cases(BlendMode.self))), isVisible (alias visible; hidden:true), isLocked (alias locked), \
        flipX, flipY, isMask.

        Types: \(cases(NodeKind.self)). Create-only types: component, instance, svg, vector (= path), image.

        ## Paint
        fills: [paint] painted bottom to top. paint = "#hex" | {kind: \(cases(PaintKind.self)), color, \
        stops:[{position 0–1, color}], angle (degrees, 90 = top→bottom), isEnabled, imageMode: \(cases(ImageFillMode.self)), imageScale, \
        blendMode (per fill, over the fills beneath)}. \
        Shorthand fill:"#hex" (or color:"#hex") sets one solid fill; fill:null removes all.
        Defaults: new frames are white (fill:null for none, e.g. for layout-only rows); shapes #D9D9D9; \
        text black.
        strokes: [{color, width, align: \(cases(StrokeAlign.self)), dash, cap: \(cases(StrokeCap.self)), join: \(cases(StrokeJoin.self)), paint (a gradient paint; replaces color)}]. \
        Shorthand stroke:"#hex" or stroke:{color, width}. strokeSides:{top,right,bottom,left} for per-side widths.
        shadows: [{color, x, y, blur, spread, isInner, blendMode}]. layerBlur / backgroundBlur: {radius}. \
        surfaceEffects: {noise:{opacity, size, density}, texture:{size, radius}}.

        ## Shape
        cornerRadius: number, or [topLeft, topRight, bottomRight, bottomLeft]. cornerSmoothing (rectangle/frame/image): 0–1, \
        0 is circular, 0.6 matches iOS (the default when unset). polygon/star: sides, innerRadius (0–1). \
        ellipse arc: arc:{start (degrees from 3 o'clock), sweep (0–1), ratio (inner radius 0–1)}. \
        clipsContent (frames). Booleans are groups with booleanOp: \(cases(BooleanOp.self)) (make them with run_command boolean_*).
        Vectors: pathData:"M0 0 L100 0 C…Z" (SVG path syntax, coordinates relative to the layer, which then hugs the path). \
        line/arrow: width is the length (height 0), startMarker/endMarker: \(cases(Marker.self)). \
        Or import artwork with {type:"svg", svg:"<svg…>"}; icons arrive as editable vectors.

        ## Text
        text: the string ("\\n" for new lines). Top-level shorthands (or inside textStyle): fontFamily \
        ("System" or any installed family, e.g. "Inter", "SF Pro"), fontSize, fontWeight (100–900 or "bold", "semibold"…), \
        italic, textAlign: \(cases(TextAlign.self)), lineHeight (multiple like 1.4, "24px", "140%", or 0/"auto"), \
        letterSpacing (points), textCase: \(cases(TextCase.self)), underline, strikethrough, \
        textSizing: autoWidth|fixedWidth|fixedSize (setting width makes it fixedWidth and it wraps), \
        verticalAlign: \(cases(TextVerticalAlign.self)), paragraphSpacing, list: \(cases(TextListKind.self)), maxLines + truncate. \
        Text colour is the fill. Mixed styles: textRuns:[{length (UTF-16 units), style:{fontFamily, weight, fontSize, \
        italic, color, letterSpacing, underline, strikethrough}}] covering the text in order.

        ## Images
        {type:"image", src:"~/Documents/Designer/photo.jpg" or "data:image/png;base64,…", width?} or data:"<base64>". \
        As a fill: fills:[{kind:"image", imageRef:<asset id from another layer>, imageMode:"fill"}].

        ## Shared styles
        Fills/strokes link to colour styles with styleID; textStyleID and effectStyleID link whole layers. \
        Use apply_style rather than setting these by hand.

        ## Layout
        autoLayout, layoutSizing, constraints, layoutGrids: see get_guide("layout").
        ## Prototyping
        interactions, flowStart, overflowScroll: see get_guide("prototyping").
        exports: [{format: \(cases(ExportFormat.self)), scale, suffix}] are the layer's saved export settings.
        """
    }

    static var layout: String {
        """
        # Auto layout and constraints

        autoLayout (frames): {direction: \(cases(LayoutDirection.self)) (or "row"/"column"), gap, \
        padding (number | [vertical, horizontal] | [top, right, bottom, left]) or paddingTop/Right/Bottom/Left, \
        justify (or primary): \(cases(LayoutAlign.self)) or "space-between" along the stacking axis (gap:"auto" also spreads), \
        align (or counter): \(cases(LayoutAlign.self)) or "baseline" across it, \
        wrap (rows only), crossGap (gap between wrapped rows), firstOnTop, includeStrokes}. \
        Anything left out is 0 / start: a new frame gets no padding and no gap unless you give them. \
        On an existing frame, autoLayout:true infers direction, gap and padding from where the children sit \
        (like Add Auto Layout); an object keeps the inferred direction and order and uses 0 for what it leaves out. \
        false/null turns it off. Unknown keys are reported in the reply's notes.
        To stretch a child across the frame, give the child width or height "fill"; padding larger than a fixed \
        frame makes its children overflow (the reply warns).

        Sizing: width/height take a number (fixed), "hug" (shrink to content; auto-layout frames and text) or \
        "fill" (stretch inside an auto-layout parent). The same as layoutSizing:{horizontal, vertical: \
        \(cases(LayoutSizeMode.self)), minWidth, maxWidth, minHeight, maxHeight, absolute}. absolute:true takes a \
        child out of the flow so its x/y apply. A frame given autoLayout in create_nodes without a size hugs.

        Children of an auto-layout frame are ordered by their position in children (first = start of the row/column); \
        their x/y are computed. To reorder, use move_nodes with index.

        Constraints (children of plain frames, applied when the frame resizes): \
        constraints:{horizontal, vertical: \(cases(ConstraintKind.self))} (start = left/top, both = stretch).

        Layout grids (visual guides on frames): layoutGrids:[{kind: \(cases(LayoutGridKind.self)), count, \
        sectionSize, gutter, offset, alignment: \(cases(LayoutGridAlignment.self)), color}].
        """
    }

    static let components = """
    # Components

    A main component is a frame with isComponent (create with {type:"component", …} or \
    run_command create_component on a frame). Instances mirror it: {type:"instance", component:"<id>", \
    variant:{Size:"Large"}, properties:{Label:"Buy", "Show icon":false}} in create_nodes. Edit the main and \
    every instance updates. Changing an instance's layers (text, fills, visibility) records an override \
    that survives updates; set_instance {resetOverrides:true} clears them.

    Variants: put mains in a component set with run_command combine_as_variants (ids of the mains). A \
    set has variantProperties (e.g. Size, State); each variant holds values for them. edit_component \
    add_variant_property / set_variant_values / add_variant manage them; get_components lists them. An \
    instance switches variant with set_instance {variant:{State:"Hover"}}.

    Component properties: edit_component create_property {component, kind: boolean|text|instanceSwap, \
    name, default, layer} defines one and binds a layer in the main to it (boolean → visibility, text → \
    content, instanceSwap → a nested instance). Instances set them with set_instance {properties:{…}}.

    Detach an instance with set_instance {detach:true}. Swap one with set_instance {swapTo:"<component id>"}.
    """

    static var prototyping: String {
        """
        # Prototyping

        interactions (on any layer): [{trigger: \(cases(InteractionTrigger.self)), delay (ms, afterDelay), \
        action: \(cases(InteractionActionKind.self)), target: "<frame id>", url (openLink), \
        animation:{kind: \(cases(TransitionKind.self)), direction: \(cases(TransitionDirection.self)), \
        easing: \(cases(TransitionEasing.self)), duration (ms)}, overlay:{position: \(cases(OverlayPosition.self)), \
        closeOnOutsideClick, backgroundDim (0–1)}}]. update_nodes replaces the whole list, so read it first \
        with get_nodes to add one.

        Targets are top-level frames (navigate, overlays) or layers to scroll to. changeTo switches an \
        instance to another variant of its set (target = the variant).

        A flow starts at a top-level frame with flowStart:"Flow name". Frames that overflow scroll with \
        overflowScroll: \(cases(OverflowScrolling.self)). run_command present opens the prototype.
        """
    }

    static let scripting = """
    # Scripting (run_script)

    JavaScript (no DOM, no network, no modules). `designer.<tool>(args)` calls any tool except undo, redo, \
    versions and document management, in camelCase or snake_case: designer.getTree({}), \
    designer.getNodes({ids:[…]}), designer.createNodes({nodes:[…]}), designer.updateNodes({updates:[…]}), \
    designer.findNodes({query:"Button"}), designer.runCommand({command:"group", ids:[…]}). Each returns the \
    tool's JSON (get_tree returns its text). A failing call throws; catch it or let the script fail. \
    `return` a value or console.log(…) to report back.

    The whole script is one undo step, and if it throws, nothing it did is kept. It's stopped after 60 seconds.

    Example: a 4×3 grid of cards.
    const ids = [];
    for (let i = 0; i < 12; i++) {
      const r = designer.createNodes({select: false, nodes: [{type: "frame", name: "Card " + (i + 1),
        x: (i % 4) * 260, y: Math.floor(i / 4) * 200, width: 240, height: 180, fill: "#FFFFFF", cornerRadius: 12}]});
      ids.push(r.created[0].id);
    }
    return ids;
    """
}
