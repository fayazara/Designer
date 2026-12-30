import SwiftUI

/// `Designer --mcp` (the agent relay) and `Designer cli` (the `designer` command) must never
/// start the UI, so the choice is made before SwiftUI gets the process.
@main
enum DesignerMain {
    static func main() {
        if AgentCLI.isRequested { AgentCLI.run() }
        if AgentRelay.isRequested { AgentRelay.run() }
        DesignerApp.main()
    }
}

struct DesignerApp: App {
    @NSApplicationDelegateAdaptor(DesignerAppDelegate.self) private var appDelegate

    init() {
        // Open a fresh untitled document on launch instead of the Open panel.
        UserDefaults.standard.register(defaults: ["NSShowAppCentricOpenPanelInsteadOfUntitledFile": false])
        DesignsFolder.install()
        AgentServer.shared.updateForPreference()
    }

    var body: some Scene {
        // Home: every design as a card. It's what launch shows instead of a blank document.
        Window("Designer", id: HomeWindow.id) {
            HomeView()
        }
        .defaultSize(width: 1120, height: 740)
        .windowStyle(.hiddenTitleBar)
        .defaultLaunchBehavior(.presented)
        .keyboardShortcut("0", modifiers: [.command, .shift])

        DocumentGroup(newDocument: { DesignFile() }) { file in
            ContentView(editor: file.document.editor)
        }
        .defaultSize(width: 1440, height: 900)
        .windowToolbarStyle(.unified(showsTitle: true))
        .commands { DesignerCommands(); SearchCommands(); VersionHistoryCommands(); LibraryCommands(); AgentWorkCommands() }

        Settings {
            TabView {
                Tab("Agents", systemImage: "sparkles") { AgentSettingsView() }
                Tab("Updates", systemImage: "arrow.triangle.2.circlepath") { UpdateSettingsView() }
            }
        }
    }
}

struct DesignerCommands: Commands {
    @FocusedValue(\.editor) private var editor

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            CheckForUpdatesButton()
        }

        CommandGroup(after: .saveItem) {
            Button("Save Package Copy…") { editor?.savePackageCopy() }
                .disabled(editor == nil)
            Button("Show Designs in Finder") { DesignsFolder.reveal() }
        }

        CommandGroup(replacing: .importExport) {
            Button("Import…") { editor?.importFromPanel() }
                .keyboardShortcut("k", modifiers: [.command, .shift])
            Button("Import Figma File…") { FigmaImport.chooseAndOpen() }
            Button("Export…") { editor?.isExportSheetPresented = true }
                .keyboardShortcut("e", modifiers: [.command, .shift])
        }

        CommandGroup(after: .pasteboard) {
            Button("Paste in Place") { editor?.pasteInPlace() }
                .keyboardShortcut("v", modifiers: [.command, .shift])
            Button("Paste to Replace") { editor?.pasteToReplace() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(editor?.selection.isEmpty ?? true)
            Button("Copy Properties") { editor?.copyProperties() }
                .keyboardShortcut("c", modifiers: [.command, .option])
                .disabled(editor?.selection.isEmpty ?? true)
            Button("Paste Properties") { editor?.pasteProperties() }
                .keyboardShortcut("v", modifiers: [.command, .option])
                .disabled(editor?.selection.isEmpty ?? true)
            Divider()
            Menu("Select") {
                Button("Select Inverse") { editor?.selectInverse() }
                    .keyboardShortcut("a", modifiers: [.command, .shift])
                Button("Select None") { editor?.selectNone() }
                    .disabled(editor?.selection.isEmpty ?? true)
                Divider()
                Button("Select Same Fill") { editor?.selectSameFill() }
                    .disabled(editor?.selection.isEmpty ?? true)
                Button("Select Same Stroke") { editor?.selectSameStroke() }
                    .disabled(editor?.selection.isEmpty ?? true)
                Button("Select Same Effect") { editor?.selectSameEffect() }
                    .disabled(editor?.selection.isEmpty ?? true)
                Button("Select Same Font") { editor?.selectSameFont() }
                    .disabled(editor?.selection.isEmpty ?? true)
                Button("Select Same Instance") { editor?.selectSameInstance() }
                    .disabled(!(editor?.canSelectSameInstance ?? false))
                Button("Select All Matching Layers") { editor?.selectAllMatching() }
                    .keyboardShortcut("a", modifiers: [.command, .option])
                    .disabled(editor?.selection.isEmpty ?? true)
                Divider()
                // Return, ⇧Return and Tab are handled by the canvas: a plain-key menu shortcut would swallow typing.
                Button("Select Children") { editor?.selectChildren() }
                    .disabled(editor?.selection.isEmpty ?? true)
                Button("Select Parent") { editor?.selectParent() }
                    .disabled(editor?.selection.isEmpty ?? true)
                Button("Select Next Sibling") { editor?.selectSibling(forward: true) }
                Button("Select Previous Sibling") { editor?.selectSibling(forward: false) }
            }
            Divider()
            Button("Duplicate") { editor?.duplicateSelection() }
                .keyboardShortcut("d", modifiers: .command)
            Button("Copy as PNG") { editor?.copyAsPNG() }
                .keyboardShortcut("c", modifiers: [.command, .shift])
            Button("Copy as SVG") { editor?.copyAsSVG() }
                .keyboardShortcut("c", modifiers: [.command, .shift, .option])
        }

        CommandMenu("Object") {
            Button("Group Selection") { editor?.groupSelection() }
                .keyboardShortcut("g", modifiers: .command)
            Button("Ungroup") { editor?.ungroupSelection() }
                .keyboardShortcut("g", modifiers: [.command, .shift])
            Button("Frame Selection") { editor?.frameSelection() }
                .keyboardShortcut("g", modifiers: [.command, .option])
            Button(editor?.selectionIsMask == true ? "Remove Mask" : "Use as Mask") { editor?.toggleMask() }
                .keyboardShortcut("m", modifiers: [.control, .command])
                .disabled(editor?.selection.isEmpty ?? true)
            Divider()
            Menu("Component") {
                Button("Create Component") { editor?.createComponent() }
                    .keyboardShortcut("k", modifiers: [.option, .command])
                    .disabled(!(editor?.canCreateComponent ?? false))
                Button("Create Instance") { editor?.createInstancesOfSelection() }
                    .disabled(editor?.selectedMainComponents.isEmpty ?? true)
                Button("Combine as Variants") { editor?.combineAsVariants() }
                    .disabled(!(editor?.canCombineAsVariants ?? false))
                Button("Add Variant") { editor?.addVariant() }
                    .disabled(!(editor?.canAddVariant ?? false))
                Button("Go to Main Component") { editor?.goToMainComponent() }
                    .disabled(!(editor?.canDetachInstance ?? false))
                Menu("Reset") { if let editor { ResetMenuItems(editor: editor) } }
                    .disabled(!(editor?.selectionHasOverrides ?? false))
                Button("Push Changes to Main Component") { editor?.pushOverrides() }
                    .disabled(!(editor?.canPushOverrides ?? false))
                Button("Detach Instance") { editor?.detachInstance() }
                    .keyboardShortcut("b", modifiers: [.option, .command])
                    .disabled(!(editor?.canDetachInstance ?? false))
            }
            Divider()
            Menu("Boolean") {
                Button("Union") { editor?.applyBoolean(.union) }
                    .keyboardShortcut("u", modifiers: [.option, .shift])
                Button("Subtract") { editor?.applyBoolean(.subtract) }
                    .keyboardShortcut("s", modifiers: [.option, .shift])
                Button("Intersect") { editor?.applyBoolean(.intersect) }
                    .keyboardShortcut("i", modifiers: [.option, .shift])
                Button("Exclude") { editor?.applyBoolean(.exclude) }
                    .keyboardShortcut("x", modifiers: [.option, .shift])
            }
            Button("Flatten") { editor?.flattenSelection() }
                .keyboardShortcut("e", modifiers: .command)
            Button("Outline Stroke") { editor?.outlineStroke() }
                .keyboardShortcut("o", modifiers: [.command, .option])
            Divider()
            // ⇧A / ⌥⇧A are handled by the canvas: a plain-letter menu shortcut would swallow typing.
            Button("Add Auto Layout") { editor?.addAutoLayout() }
            Button("Remove Auto Layout") { editor?.removeAutoLayout() }
            Divider()
            Button("Bring to Front") { editor?.arrange(.front) }
                .keyboardShortcut("]", modifiers: [.command, .option])
            Button("Bring Forward") { editor?.arrange(.forward) }
                .keyboardShortcut("]", modifiers: .command)
            Button("Send Backward") { editor?.arrange(.backward) }
                .keyboardShortcut("[", modifiers: .command)
            Button("Send to Back") { editor?.arrange(.back) }
                .keyboardShortcut("[", modifiers: [.command, .option])
            Divider()
            Menu("Align") {
                Button("Left") { editor?.align(.left) }
                Button("Horizontal Centers") { editor?.align(.hCenter) }
                Button("Right") { editor?.align(.right) }
                Divider()
                Button("Top") { editor?.align(.top) }
                Button("Vertical Centers") { editor?.align(.vCenter) }
                Button("Bottom") { editor?.align(.bottom) }
                Divider()
                Button("Distribute Horizontally") { editor?.distribute(.horizontal) }
                Button("Distribute Vertically") { editor?.distribute(.vertical) }
            }
            Button("Flip Horizontal") { editor?.flip(.horizontal) }
            Button("Flip Vertical") { editor?.flip(.vertical) }
            Divider()
            Button("Show/Hide Selection") { editor?.toggleVisibility() }
                .keyboardShortcut("h", modifiers: [.command, .shift])
            Button("Lock/Unlock Selection") { editor?.toggleLock() }
                .keyboardShortcut("l", modifiers: [.command, .shift])
            Divider()
            Button("Add Page") { editor?.addPage() }
        }

        CommandGroup(before: .toolbar) {
            Button("Zoom In") { editor?.zoomIn() }
                .keyboardShortcut("=", modifiers: .command)
            Button("Zoom Out") { editor?.zoomOut() }
                .keyboardShortcut("-", modifiers: .command)
            Button("Actual Size") { editor?.zoom(to: 1) }
                .keyboardShortcut("0", modifiers: .command)
            Button("Zoom to Fit") { editor?.zoomToFit() }
                .keyboardShortcut("1", modifiers: .command)
            Button("Zoom to Selection") { editor?.zoomToSelection() }
                .keyboardShortcut("2", modifiers: .command)
            Divider()
            Toggle("Pixel Grid", isOn: Binding(get: { editor?.showPixelGrid ?? true }, set: { editor?.showPixelGrid = $0; editor?.invalidateCanvas() }))
                .keyboardShortcut("'", modifiers: .command)
            Toggle("Snap to Pixel Grid", isOn: Binding(get: { editor?.snapToPixels ?? true }, set: { editor?.snapToPixels = $0 }))
                .keyboardShortcut("'", modifiers: [.command, .shift])
            Toggle("Layout Grids", isOn: Binding(get: { editor?.showLayoutGrids ?? true }, set: { editor?.showLayoutGrids = $0 }))
                .keyboardShortcut("g", modifiers: .control)
            Toggle("Rulers", isOn: Binding(get: { editor?.showRulers ?? false }, set: { editor?.showRulers = $0 }))
            Toggle("Inspector", isOn: Binding(get: { editor?.isInspectorPresented ?? true }, set: { editor?.isInspectorPresented = $0 }))
                .keyboardShortcut("i", modifiers: [.command, .option])
            Toggle("Layers", isOn: Binding(get: { editor?.chrome.showsLayers ?? true }, set: { editor?.chrome.setLayers($0) }))
                .keyboardShortcut("1", modifiers: .option)
            Button(editor?.chrome.isUIHidden == true ? "Show UI" : "Hide UI") { editor?.toggleHideUI() }
                .keyboardShortcut("\\", modifiers: .command)
            Divider()
            Toggle("Outlines", isOn: Binding(get: { editor?.viewMode.outline ?? false }, set: { editor?.viewMode.outline = $0 }))
                .keyboardShortcut("y", modifiers: .command)
            Picker("Pixel Preview", selection: Binding(get: { editor?.viewMode.pixelPreview ?? .none }, set: { editor?.setPixelPreview($0) })) {
                ForEach(PixelPreview.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu)
            Divider()
            Button("Present") { editor?.present() }
                .keyboardShortcut(.return, modifiers: [.command, .option])
            Picker("Inspector Mode", selection: Binding(get: { editor?.inspectorMode ?? .design }, set: { editor?.inspectorMode = $0 })) {
                ForEach(InspectorMode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu)
            Divider()
            Button("Next Frame") { editor?.stepFrame(forward: true) }
                .disabled(editor?.frameStepOrder.isEmpty ?? true)
            Button("Previous Frame") { editor?.stepFrame(forward: false) }
                .disabled(editor?.frameStepOrder.isEmpty ?? true)
            Divider()
        }
    }
}

/// Launch opens Home rather than a blank document, and Home comes back whenever no design is open.
final class DesignerAppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }

    /// Finder's Open With and `open -a Designer`: Figma files are imported as new designs,
    /// everything else opens as usual.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if url.pathExtension.lowercased() == "fig" {
                FigmaImport.open(url)
            } else {
                NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, _ in }
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { HomeWindow.show() }
        return false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        UpdaterManager.shared.start()
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
            MainActor.assumeIsolated {
                guard let window = note.object as? NSWindow,
                      NSDocumentController.shared.document(for: window) != nil else { return }
                // After the close finishes: was that the last design?
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        let designsOpen = NSDocumentController.shared.documents.contains { doc in
                            doc.windowControllers.contains { $0.window?.isVisible == true }
                        }
                        if !designsOpen { HomeWindow.show() }
                    }
                }
            }
        }
    }
}
