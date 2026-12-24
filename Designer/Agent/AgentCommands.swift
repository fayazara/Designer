import Foundation

/// Menu commands agents can run, mapped to the same editor methods the menus and shortcuts call,
/// so they behave exactly as they do for the user (and land on the undo stack the same way).
enum AgentCommands {
    private static let table: [(String, (Editor) -> Void)] = [
        // Structure
        ("group", { $0.groupSelection() }),
        ("ungroup", { $0.ungroupSelection() }),
        ("frame_selection", { $0.frameSelection() }),
        ("toggle_mask", { $0.toggleMask() }),
        // Booleans and vectors
        ("boolean_union", { $0.applyBoolean(.union) }),
        ("boolean_subtract", { $0.applyBoolean(.subtract) }),
        ("boolean_intersect", { $0.applyBoolean(.intersect) }),
        ("boolean_exclude", { $0.applyBoolean(.exclude) }),
        ("flatten", { $0.flattenSelection() }),
        ("outline_stroke", { $0.outlineStroke() }),
        // Auto layout
        ("add_auto_layout", { $0.addAutoLayout() }),
        ("remove_auto_layout", { $0.removeAutoLayout() }),
        // Components
        ("create_component", { $0.createComponent() }),
        ("create_instance", { $0.createInstancesOfSelection() }),
        ("combine_as_variants", { $0.combineAsVariants() }),
        ("add_variant", { $0.addVariant() }),
        ("detach_instance", { $0.detachInstance() }),
        ("reset_overrides", { $0.resetAllOverrides() }),
        ("push_overrides", { $0.pushOverrides() }),
        ("go_to_main_component", { $0.goToMainComponent() }),
        // Arrange
        ("bring_to_front", { $0.arrange(.front) }),
        ("bring_forward", { $0.arrange(.forward) }),
        ("send_backward", { $0.arrange(.backward) }),
        ("send_to_back", { $0.arrange(.back) }),
        ("align_left", { $0.align(.left) }),
        ("align_horizontal_centers", { $0.align(.hCenter) }),
        ("align_right", { $0.align(.right) }),
        ("align_top", { $0.align(.top) }),
        ("align_vertical_centers", { $0.align(.vCenter) }),
        ("align_bottom", { $0.align(.bottom) }),
        ("distribute_horizontally", { $0.distribute(.horizontal) }),
        ("distribute_vertically", { $0.distribute(.vertical) }),
        ("flip_horizontal", { $0.flip(.horizontal) }),
        ("flip_vertical", { $0.flip(.vertical) }),
        ("toggle_visibility", { $0.toggleVisibility() }),
        ("toggle_lock", { $0.toggleLock() }),
        // Selection
        ("select_all", { $0.selectAll() }),
        ("select_none", { $0.selectNone() }),
        ("select_inverse", { $0.selectInverse() }),
        ("select_children", { $0.selectChildren() }),
        ("select_parent", { $0.selectParent() }),
        ("select_same_fill", { $0.selectSameFill() }),
        ("select_same_stroke", { $0.selectSameStroke() }),
        ("select_same_effect", { $0.selectSameEffect() }),
        ("select_same_font", { $0.selectSameFont() }),
        ("select_same_instance", { $0.selectSameInstance() }),
        ("select_all_matching", { $0.selectAllMatching() }),
        // View
        ("zoom_to_fit", { $0.zoomToFit() }),
        ("zoom_to_selection", { $0.zoomToSelection() }),
        ("zoom_to_100", { $0.zoom(to: 1) }),
        ("toggle_outlines", { $0.toggleOutlineMode() }),
        ("toggle_rulers", { $0.showRulers.toggle() }),
        ("toggle_layout_grids", { $0.showLayoutGrids.toggle() }),
        ("next_frame", { $0.stepFrame(forward: true) }),
        ("previous_frame", { $0.stepFrame(forward: false) }),
        ("present", { $0.present() }),
    ]

    static let all: [String] = table.map(\.0)

    /// Commands about what the user sees, which run in their window rather than on a copy.
    static let viewing: Set<String> = [
        "zoom_to_fit", "zoom_to_selection", "zoom_to_100", "toggle_outlines", "toggle_rulers",
        "toggle_layout_grids", "next_frame", "previous_frame", "present", "go_to_main_component",
    ]

    /// Commands that act on a selection and do nothing without one.
    private static let needsSelection: Set<String> = Set(all).subtracting([
        "select_all", "select_none", "zoom_to_fit", "zoom_to_100", "toggle_outlines", "toggle_rulers",
        "toggle_layout_grids", "next_frame", "previous_frame", "present",
    ])

    static func run(_ command: String, on editor: Editor) throws {
        guard let action = table.first(where: { $0.0 == command })?.1 else {
            throw AgentError("Unknown command \"\(command)\". Commands: \(all.joined(separator: ", ")).")
        }
        if needsSelection.contains(command), editor.selection.isEmpty {
            throw AgentError("\(command) needs layers: pass ids or select something first.")
        }
        action(editor)
    }
}
