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
    prototyping). These tools work on designs whether or not the app is open. If it isn't, a design is read, changed \
    and saved as a file, and nothing appears on screen: name it with "document" (list_documents). Don't open the app \
    (show:true) unless the user wants to see it. If it is, you work live in what the user has open: they see every change \
    on their canvas, and each tool call is one step on the document's undo stack (named "Agent: …"). You work \
    beside them: your edits don't move their selection or page, undo reverses only your own steps, and \
    get_changes shows what they edited since you last looked.

    Before designing a new screen, read get_guide("design"): how to make it look right. \
    Workflow: get_document (pages, frames, selection) → get_tree for structure and ids → change with \
    create_nodes / update_nodes / run_command → fix what the reply says is worth checking → get_screenshot \
    to see the result. Tools act on what the user has selected when ids are omitted, so "this", "the selected \
    frame" means their selection; pass ids for layers you made. \
    Reuse what the document has: variables ("$Name" as a value), get_styles and apply_style, get_components \
    and {type:"instance"}. Follow the brief get_document returns.

    With the user: propose what they should decide on as a draft (drafts start, edit, submit); treat their open \
    comments as tasks; offer directions with explore; repeat an edit with apply_to_similar; try a finished screen \
    with stress_test. get_guide("teamwork"), ("variables") and ("code") say how. The user can comment on any \
    layer while you work and after. If you can subscribe to MCP events, subscribe to user.feedback once you \
    start in a document: their comments and decisions then reach you when you are idle. If you can't, say when you \
    finish that comments wait until they message you, and that they can ask you to keep listening (wait_for_user).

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

    static let topics = ["design", "workflow", "properties", "layout", "components", "prototyping", "scripting", "teamwork", "variables", "code"]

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
        case "design": design
        case "properties": properties
        case "layout": layout
        case "components": components
        case "prototyping": prototyping
        case "scripting": scripting
        case "teamwork": teamwork
        case "variables": variables
        case "code": code
        default: workflow
        }
    }

    static let workflow = """
    # Working in Designer

    1. Orient: get_document (pages, top-level frames, selection), then get_tree (one line per layer with \
    ids, geometry, auto layout, fills and text). get_nodes only for the layers you need in full.
    Designing something new? get_guide("design") first.
    2. Build with create_nodes: nested specs, a whole screen per call. Put screens in top-level frames \
    (e.g. 390×844 for a phone, 1440×900 for desktop). Prefer auto layout for anything that stacks.
    3. Adjust with update_nodes (batch many layers in one call) and run_command (group, booleans, \
    create_component, align, …).
    4. Check: editing tools end with "Worth checking" when the edit brought in cut-off text, low contrast, \
    overlaps, near-misses in alignment or off-style colours. Fix those (some may be intended), then \
    get_screenshot of the frame you changed for what only an eye can judge. check_design covers a whole screen.
    5. Reuse: get_styles/apply_style for colours and type; get_components and instances instead of copies.

    You share the document with the user. Their selection, page and view stay where they are while you work; \
    select_nodes {zoom:true} or manage_pages select shows them something. When a reply says they changed the \
    document, read get_changes: keep their edits, and where they corrected your work, apply the same \
    correction to similar layers.

    Each call is one undo step; undo/redo reach only your own. Errors leave the document unchanged and say what to fix. versions {action:"save"} checkpoints big changes.
    Files: designs live in ~/Documents/Designer (list_documents lists them); new documents are saved there automatically.
    Designs that aren't open work the same way, by name: each call saves the file. There is no selection then, the \
    current page is the first one, and drafts, get_changes, select_nodes and wait_for_user need the design open.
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
        shadows: [{color, x, y, blur, spread, isInner, blendMode, showsBehind}]. layerBlur / backgroundBlur: {radius}. \
        surfaceEffects: {noise:{opacity, size, density}, texture:{size, radius}}.

        ## Shape
        cornerRadius: number, or [topLeft, topRight, bottomRight, bottomLeft]. cornerSmoothing (rectangle/frame/image): 0–1, \
        0 is circular, 0.6 matches iOS (the default when unset). polygon/star: sides, innerRadius (0–1). \
        ellipse arc: arc:{start (degrees from 3 o'clock), sweep (0–1), ratio (inner radius 0–1)}. \
        clipsContent (frames). Booleans are groups with booleanOp: \(cases(BooleanOp.self)) (make them with run_command boolean_*).
        Vectors: pathData:"M0 0 L100 0 C…Z" (SVG path syntax, coordinates relative to the layer, which then hugs the path). \
        line/arrow: width is the length (height 0), startMarker/endMarker: \(cases(Marker.self)). \
        A vector with no fill or stroke given gets a black outline. \
        Or import artwork with {type:"svg", svg:"<svg…>"}; icons arrive as editable vectors. x, y, width and height \
        there are those of its viewBox, so an icon keeps its padding and proportions.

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
        They take effect when set, in create_nodes and update_nodes; apply_style also takes a style's name.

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
        constraints:{horizontal, vertical: \(cases(ConstraintKind.self))} (start = left/top, both = stretch). \
        On a group they go to the layers in it. In create_nodes, x, y and size are always those in the finished frame.

        Layout grids (visual guides on frames): layoutGrids:[{kind: \(cases(LayoutGridKind.self)), count, \
        sectionSize, gutter, offset, alignment: \(cases(LayoutGridAlignment.self)), color}].
        """
    }

    static let components = """
    # Components

    A main component is a frame with isComponent (create with {type:"component", …} or \
    run_command create_component on a frame). Instances mirror it: {type:"instance", component:"<id>", \
    variant:{Size:"Large"}, properties:{Label:"Buy", "Show icon":false}} in create_nodes. Edit the main and \
    every instance updates. Changing a property of an instance or of a layer in it (a fill, a font size, a \
    padding) overrides that property alone: it survives updates while the rest keeps following the main. \
    Position, rotation, layer order and constraints of the layers inside always follow the main. set_instance {reset:["fills"]} puts \
    properties back, {resetOverrides:true} all of them; {push:true} moves them into the main component. \
    run_command reset_overrides on a layer resets that layer only.

    Variants: put mains in a component set with run_command combine_as_variants (ids of the mains). \
    Names like "Size=Large, State=Hover" or "Button/Large/Hover" become the values; other names become the \
    values of one property. A \
    set has variantProperties (e.g. Size, State); each variant holds values for them. edit_component \
    add_variant_property / set_variant_values / add_variant manage them; get_components lists them. An \
    instance switches variant with set_instance {variant:{State:"Hover"}}, several values at once if needed. \
    add_variant {set, values} copies the variant closest to those values; name one with variant to choose.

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

    static let teamwork = """
    # Working with the user

    **Direct or draft?** Do what you were plainly asked to do directly: each step can be undone. Use a draft when the \
    user should decide: a redesign, an answer to a comment, a change that reaches many screens. drafts {action:"start", \
    name:"Calmer header"}, then edit as usual (get_screenshot shows the draft), then drafts {action:"submit", note:"…"}. \
    The draft follows the document while you work; where you both changed something, the draft proposes yours. \
    Asked for changes, you are back in the draft: edit and submit again. Drafts last until the window closes.

    **Comments** are the user's to-do list. comments {action:"list"} → look at the layer (get_screenshot ids) → \
    drafts {action:"start", comment:"<id>"} → fix → submit. Accepting resolves the comment. If it isn't clear \
    what they want, reply with one question instead of guessing.

    **Waiting.** After submitting a draft or asking a question, wait_for_user until the user answers. Asked for changes, \
    make them and submit again. Once the draft is accepted or discarded, or the comment resolved, finish your turn: \
    don't keep listening on your own account. Only when the user asked you to keep an eye on comments, loop: comments list, deal with them, wait_for_user. \
    What the user says also comes at the end of any reply, so read replies to the end. With a subscription to the \
    user.feedback event you don't need to wait: end your turn and the event brings you back. The same message then also comes \
    with your next reply; the ids tell you it is one. Answer every comment where it was made, with a draft or comments \
    {action:"reply"}: the user is looking at the canvas, not at your chat.

    **Directions.** For an open question ("make this better"), explore {action:"start", id, options:["Calm", "Dense"]}. \
    Make them differ in idea (hierarchy, layout, tone), not only in colour, and keep the content the same. Tell the user \
    what each is for. They can mix: explore take puts the header of one into another. Then explore keep.

    **Repeating an edit.** After changing one card or screen, or after the user corrected one, apply_to_similar carries the \
    change to the others and leaves alone what was different on purpose. dryRun first when it might reach far.

    **Before you say it's done:** check_design, stress_test, and a look at the screenshot.
    """

    static let variables = """
    # Variables

    A variable is a named colour or number with one value per mode of its collection. variables {action:"set", \
    collection:"Theme", variables:[{name:"Surface", values:{Light:"#FFFFFF", Dark:"#111113"}, note:"Cards and sheets"}, \
    {name:"Text/Primary", values:{Light:"#111113", Dark:"#F5F5F7"}}]} makes the collection and its modes as needed. \
    Name by purpose (Surface, Text/Secondary, Space/M), not by look (Gray 100). A value can be another variable, values:{Light:"$Gray/50", \
    Dark:"$Gray/900"}, so a palette feeds the names layers use; it takes the mode of the collection it points into.

    Use one by giving its name with $: fill:"$Surface", color:"$Text/Primary", stroke:"$Border", strokeWidth, cornerRadius:"$Radius/M", \
    fontSize, opacity, autoLayout:{gap:"$Space/M", padding:"$Space/L"}. Or variables:{"fill.0":"$Surface", gap:"$Space/M"}, \
    where null lets go and keeps the value. Setting a plain value also lets go. get_nodes lists what a layer follows under variables.

    Modes: modes:{Theme:"Dark"} on a frame applies to everything in it, and null follows what is around it again; \
    variables {action:"set_page_mode"} sets a page's. To show a screen in dark, duplicate it and set the copy's mode. \
    If anything stays light, it isn't using variables.

    Old files: variables {action:"from_styles"} turns colour styles into variables without changing how anything looks. \
    From code: import {css}. To code: export {format}.
    """

    static let code = """
    # Design and code

    You can see both sides: the document here, and the project through your own tools.

    **Designing with real components.** Read the project's components and tokens first. Bring tokens in with variables import (CSS) \
    or set. For each component you need, make a main component that looks like the real one, with a variant property per \
    enum prop and component properties for text and booleans, named as in the code; then edit_component {action:"describe", \
    component, usage:"…", code:{path:"src/components/Button.tsx", symbol:"Button"}}. Design screens with instances of those.

    **Writing code.** get_code gives the structure and exact values, with linked components as uses of the real ones. Treat it as \
    a draft: match the project's own conventions, use its spacing scale, and replace fixed sizes that should flow.

    **Checking the result.** Run the app, take a screenshot at the frame's size with the same content, and compare_with_screenshot. \
    Fix what differs, then compare again. Small text differences between browsers and Designer are normal.

    **Staying in sync.** code_sync mark when both agree (note the commit). Later, code_sync changes lists what the design \
    changed since, by source file; carry it over, then mark again. If the code changed instead, update the components here.
    """

    static let scripting = """
    # Scripting (run_script)

    JavaScript (no DOM, no network, no modules). `designer.<tool>(args)` calls any tool except undo, redo, \
    versions, drafts, comments, code_sync and document management, in camelCase or snake_case: designer.getTree({}), \
    designer.getNodes({ids:[…]}), designer.createNodes({nodes:[…]}), designer.updateNodes({updates:[…]}), \
    designer.findNodes({query:"Button"}), designer.runCommand({command:"group", ids:[…]}). Each returns the \
    tool's JSON (get_tree returns its text). A failing call throws; catch it or let the script fail. \
    `return` a value or console.log(…) to report back.

    The whole script lands as one undo step when it finishes, and if it throws, nothing it did is kept. It's stopped after 60 seconds.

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
