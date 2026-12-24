import SwiftUI
import UniformTypeIdentifiers

struct LayerRowModel: Identifiable, Equatable {
    var id: UUID
    var depth: Int
    var name: String
    var kind: NodeKind
    /// The kind's icon, or the operation's for a boolean.
    var symbol: String
    var hasChildren: Bool
    var isExpanded: Bool
    var isVisible: Bool
    var isLocked: Bool
    /// A mask layer, and a layer that a mask below it clips.
    var isMask = false
    var isMasked = false
    var layoutDirection: LayoutDirection?
    var component: ComponentRole = .none
}

/// The rows of the layer tree and what they were made from. Selecting doesn't change them: each
/// visible row looks up its own selection, so a click costs the same however many are open.
struct LayerRowList {
    var version: Int
    var page: UUID
    var expanded: Set<UUID>
    var rows: [LayerRowModel]
}

extension Editor {
    /// Flattened, top-most-first rows for the layer tree.
    var layerRows: [LayerRowModel] {
        let version = structureVersion, page = currentPageID, expanded = expandedLayers
        if let known = layerRowList, known.version == version, known.page == page, known.expanded == expanded { return known.rows }
        let nodes = document.nodes
        var rows: [LayerRowModel] = []
        func walk(_ ids: [UUID], depth: Int, parentHidden: Bool) {
            // Everything above the lowest mask is clipped by one.
            let mask = ids.firstIndex { nodes[$0]?.isActiveMask == true } ?? ids.count
            for (i, id) in ids.enumerated().reversed() {
                guard let n = nodes[id] else { continue }
                let open = expanded.contains(id)
                rows.append(LayerRowModel(id: id, depth: depth, name: n.name, kind: n.kind, symbol: n.booleanOp?.symbol ?? n.kind.symbol, hasChildren: !n.childIDs.isEmpty,
                                          isExpanded: open, isVisible: n.isVisible && !parentHidden, isLocked: n.isLocked,
                                          isMask: n.isMask == true, isMasked: i > mask && !n.isActiveMask,
                                          layoutDirection: n.autoLayout?.direction,
                                          component: n.isMainComponent ? .main : n.isInstance ? .instance : .none))
                if open { walk(n.childIDs, depth: depth + 1, parentHidden: parentHidden || !n.isVisible) }
            }
        }
        walk(currentPage.rootIDs, depth: 0, parentHidden: false)
        layerRowList = LayerRowList(version: version, page: page, expanded: expanded, rows: rows)
        return rows
    }

    /// Whether a layer sits inside a selected one.
    func isInsideSelection(_ id: UUID) -> Bool {
        guard !selection.isEmpty else { return false }
        var at = document.nodes.parent(of: id)
        while let parent = at {
            if selection.contains(parent) { return true }
            at = document.nodes.parent(of: parent)
        }
        return false
    }
}

struct LayersPanel: View {
    @Bindable var editor: Editor
    @State private var pagesExpanded = true

    var body: some View {
        VStack(spacing: 0) {
            PagesSection(editor: editor, expanded: $pagesExpanded)
            Rectangle().fill(DS.hairline).frame(height: 0.5).padding(.horizontal, DS.lg)
            ComponentsListSection(editor: editor)
            HStack {
                Text("Layers").font(DS.sectionFont).foregroundStyle(DS.secondary)
                Spacer()
            }
            .padding(.horizontal, DS.lg + 4)
            .frame(height: 34)
            LayerSearchBar(editor: editor)
            if editor.search.isFiltering { LayerSearchResults(editor: editor) } else { LayerList(editor: editor) }
        }
    }
}

// MARK: - Pages

private struct PagesSection: View {
    @Bindable var editor: Editor
    @Binding var expanded: Bool
    @State private var renaming: UUID?
    @State private var draft = ""

    var body: some View {
        let _ = editor.structureVersion
        VStack(spacing: 1) {
            HStack(spacing: DS.xs) {
                Button {
                    withAnimation(.snappy(duration: 0.2)) { expanded.toggle() }
                } label: {
                    HStack(spacing: 5) {
                        Text("Pages").font(DS.sectionFont).foregroundStyle(DS.secondary)
                        Image(icon: "chevron.right")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(DS.tertiary)
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Spacer()
                IconButton(symbol: "plus", help: "Add Page") { editor.addPage() }
            }
            .padding(.leading, DS.lg + 4)
            .padding(.trailing, DS.md)
            .frame(height: 34)

            if expanded {
                ForEach(editor.document.pages) { page in
                    pageRow(page)
                }
                .padding(.horizontal, DS.md)
                .padding(.bottom, 1)
                Spacer().frame(height: DS.sm)
            }
        }
    }

    @ViewBuilder
    private func pageRow(_ page: Page) -> some View {
        let isCurrent = page.id == editor.currentPageID
        HStack(spacing: DS.md) {
            Image(icon: "doc")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(isCurrent ? Color.primary : DS.secondary)
                .frame(width: 16)
            if renaming == page.id {
                TextField("", text: $draft)
                    .textFieldStyle(.plain)
                    .font(DS.rowFont)
                    .onSubmit { editor.renamePage(page.id, to: draft); renaming = nil }
                    .onExitCommand { renaming = nil }
            } else {
                Text(page.name).font(DS.rowFont.weight(isCurrent ? .medium : .regular)).lineLimit(1)
            }
            Spacer()
            if isCurrent {
                Image(icon: "checkmark").font(.system(size: 9.5, weight: .bold)).foregroundStyle(DS.tertiary)
            }
        }
        .padding(.horizontal, DS.md)
        .frame(height: DS.rowHeight)
        .background(RoundedRectangle(cornerRadius: DS.radiusSM, style: .continuous).fill(isCurrent ? DS.hoverFill : .clear))
        .contentShape(Rectangle())
        .onTapGesture {
            if NSApp.currentEvent?.clickCount == 2 { draft = page.name; renaming = page.id } else { editor.selectPage(page.id) }
        }
        .contextMenu {
            Button("Rename") { draft = page.name; renaming = page.id }
            Button("Duplicate") { editor.duplicatePage(page.id) }
            Divider()
            Button("Delete", role: .destructive) { editor.deletePage(page.id) }.disabled(editor.document.pages.count < 2)
        }
    }
}

// MARK: - Layers

private struct LayerList: View {
    @Bindable var editor: Editor
    @State private var dropTarget: (UUID, DropPosition)?

    var body: some View {
        let rows = editor.layerRows
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 1) {
                    ForEach(rows) { row in
                        LayerRow(editor: editor, row: row, dropIndicator: dropTarget?.0 == row.id ? dropTarget?.1 : nil)
                            .id(row.id)
                            .onDrag {
                                if !editor.selection.contains(row.id) { editor.selection = [row.id] }
                                return NSItemProvider(object: row.id.uuidString as NSString)
                            }
                            .onDrop(of: [.text], delegate: LayerDropDelegate(editor: editor, row: row, target: $dropTarget))
                    }
                }
                .padding(.horizontal, DS.md)
                .padding(.bottom, DS.xl)
            }
            .overlay {
                if rows.isEmpty {
                    VStack(spacing: DS.sm) {
                        Image(icon: "square.stack.3d.up").font(.system(size: 22, weight: .light)).foregroundStyle(DS.tertiary)
                        Text("No layers yet").font(DS.bodyFont).foregroundStyle(DS.secondary)
                    }
                }
            }
            .background { SelectionFollower(editor: editor, proxy: proxy) }
        }
    }
}

/// Scrolls the tree to a newly selected layer. Its own view, so only it watches the selection.
private struct SelectionFollower: View {
    let editor: Editor
    let proxy: ScrollViewProxy

    var body: some View {
        Color.clear.onChange(of: editor.selection) { _, selection in
            if selection.count == 1, let id = selection.first { withAnimation(.snappy) { proxy.scrollTo(id) } }
        }
    }
}

private struct LayerDropDelegate: DropDelegate {
    let editor: Editor
    let row: LayerRowModel
    @Binding var target: (UUID, DropPosition)?

    private func position(_ info: DropInfo) -> DropPosition {
        let y = info.location.y
        if row.kind.isContainer && y > DS.rowHeight * 0.3 && y < DS.rowHeight * 0.7 { return .inside }
        return y < DS.rowHeight / 2 ? .above : .below
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        target = (row.id, position(info))
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) { if target?.0 == row.id { target = nil } }

    func performDrop(info: DropInfo) -> Bool {
        let pos = position(info)
        target = nil
        let ids = Array(editor.selection)
        guard !ids.isEmpty else { return false }
        editor.moveLayers(ids, relativeTo: row.id, position: pos)
        return true
    }
}

private struct LayerRow: View {
    @Bindable var editor: Editor
    let row: LayerRowModel
    let dropIndicator: DropPosition?
    @State private var hovering = false
    @State private var draft = ""
    @FocusState private var nameFocused: Bool

    var body: some View {
        let _ = editor.structureVersion
        let selected = editor.selection.contains(row.id)
        let fg: Color = selected ? .white : row.isVisible ? .primary : DS.tertiary

        HStack(spacing: 5) {
            Spacer().frame(width: CGFloat(row.depth) * 14 + (row.isMasked ? 10 : 0))
            Group {
                if row.hasChildren {
                    Button {
                        withAnimation(.snappy(duration: 0.18)) {
                            if editor.expandedLayers.contains(row.id) { editor.expandedLayers.remove(row.id) } else { editor.expandedLayers.insert(row.id) }
                        }
                    } label: {
                        Image(icon: "chevron.right")
                            .font(.system(size: 8.5, weight: .bold))
                            .rotationEffect(.degrees(row.isExpanded ? 90 : 0))
                            .frame(width: 12, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(selected ? Color.white.opacity(0.8) : DS.tertiary)
                } else {
                    Spacer().frame(width: 12)
                }
            }
            // Auto-layout frames show their stacking direction instead of the plain frame icon.
            Image(icon: row.component == .main ? "diamond.fill" : row.component == .instance ? "diamond" : row.isMask ? "square.on.circle" : row.layoutDirection == nil ? row.symbol : "rectangle.split.3x1")
                .rotationEffect(.degrees(row.layoutDirection == .vertical && !row.isMask && row.component == .none ? 90 : 0))
                .font(.system(size: 11, weight: row.kind == .frame ? .semibold : .medium))
                .foregroundStyle(selected ? Color.white.opacity(0.9) : row.isVisible ? DS.secondary : DS.tertiary)
                .frame(width: 16)

            if editor.renamingLayerID == row.id {
                TextField("", text: $draft)
                    .textFieldStyle(.plain)
                    .font(DS.rowFont)
                    .foregroundStyle(.primary)
                    .focused($nameFocused)
                    .padding(.horizontal, 3)
                    .background(RoundedRectangle(cornerRadius: 3).fill(Color(nsColor: .textBackgroundColor)))
                    .onAppear { draft = row.name; nameFocused = true }
                    .onSubmit { finishRename() }
                    .onExitCommand { editor.renamingLayerID = nil; editor.onFocusCanvas?() }
                    .onChange(of: nameFocused) { _, f in if !f && editor.renamingLayerID == row.id { finishRename() } }
            } else {
                Text(row.name)
                    .font(DS.rowFont.weight(row.kind == .frame && row.depth == 0 ? .medium : .regular))
                    .foregroundStyle(fg)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)

            if hovering || row.isLocked {
                rowToggle(row.isLocked ? "lock.fill" : "lock.open", selected: selected, on: row.isLocked) { editor.toggleLock([row.id]) }
            }
            if hovering || !row.isVisible {
                rowToggle(row.isVisible ? "eye" : "eye.slash", selected: selected, on: !row.isVisible) { editor.toggleVisibility([row.id]) }
            }
        }
        .padding(.leading, 4)
        .padding(.trailing, 4)
        .frame(height: DS.rowHeight)
        .background(
            RoundedRectangle(cornerRadius: DS.radiusSM, style: .continuous)
                .fill(selected ? Color.accentColor : editor.isInsideSelection(row.id) ? Color.accentColor.opacity(0.1) : hovering ? DS.hoverFill : .clear)
        )
        .overlay(alignment: dropIndicator == .above ? .top : .bottom) {
            if let d = dropIndicator, d != .inside {
                Capsule().fill(Color.accentColor).frame(height: 2).padding(.leading, CGFloat(row.depth) * 14 + (row.isMasked ? 10 : 0) + 20)
            }
        }
        .overlay {
            if dropIndicator == .inside {
                RoundedRectangle(cornerRadius: DS.radiusSM, style: .continuous).strokeBorder(Color.accentColor, lineWidth: 1.5)
            }
        }
        .contentShape(Rectangle())
        .onHover { inside in
            hovering = inside
            editor.hoveredID = inside ? row.id : (editor.hoveredID == row.id ? nil : editor.hoveredID)
        }
        .onTapGesture { tap() }
        .contextMenu { contextMenu }
    }

    private func rowToggle(_ symbol: String, selected: Bool, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(icon: symbol)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(selected ? Color.white.opacity(0.85) : DS.secondary)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func tap() {
        let event = NSApp.currentEvent
        if event?.clickCount == 2 {
            editor.renamingLayerID = row.id
            return
        }
        let flags = event?.modifierFlags ?? []
        if flags.contains(.command) {
            if editor.selection.contains(row.id) { editor.selection.remove(row.id) } else { editor.selection.insert(row.id) }
        } else if flags.contains(.shift), let anchor = editor.selection.first {
            // Range-select within the visible rows.
            let rows = editor.layerRows
            if let a = rows.firstIndex(where: { $0.id == anchor }), let b = rows.firstIndex(where: { $0.id == row.id }) {
                editor.selection = Set(rows[min(a, b)...max(a, b)].map(\.id))
            }
        } else {
            editor.selection = [row.id]
        }
        editor.onFocusCanvas?()
    }

    private func finishRename() {
        editor.rename(row.id, to: draft)
        editor.renamingLayerID = nil
        editor.onFocusCanvas?()
    }

    @ViewBuilder
    private var contextMenu: some View {
        Button("Rename") { editor.renamingLayerID = row.id }
        Button("Duplicate") { editor.selection = [row.id]; editor.duplicateSelection() }
        Button("Copy") { editor.selection = [row.id]; editor.copySelection() }
        Divider()
        Button(row.isVisible ? "Hide" : "Show") { editor.toggleVisibility([row.id]) }
        Button(row.isLocked ? "Unlock" : "Lock") { editor.toggleLock([row.id]) }
        Button(row.isMask ? "Remove Mask" : "Use as Mask") { editor.selection = [row.id]; editor.toggleMask() }
        if row.isMask {
            Menu("Mask Type") {
                ForEach(MaskType.allCases, id: \.self) { type in
                    Toggle(type.title, isOn: Binding(get: { (editor.document.nodes[row.id]?.maskType ?? .outline) == type },
                                                     set: { _ in editor.setMaskType(type, for: row.id) }))
                }
            }
        }
        Divider()
        Button("Bring to Front") { editor.selection = [row.id]; editor.arrange(.front) }
        Button("Send to Back") { editor.selection = [row.id]; editor.arrange(.back) }
        Divider()
        if row.component == .instance {
            Button("Go to Main Component") { editor.selection = [row.id]; editor.goToMainComponent() }
            Button("Reset All Changes") { editor.selection = [row.id]; editor.resetAllOverrides() }
            if Components.canPushOverrides(row.id, in: editor.document) {
                Button("Push Changes to Main Component") { editor.selection = [row.id]; editor.pushOverrides() }
            }
            Button("Detach Instance") { editor.selection = [row.id]; editor.detachInstance() }
            Divider()
        }
        if row.component != .instance, editor.document.nodes[row.id]?.hasOverrides == true {
            Button("Reset All Changes") { editor.selection = [row.id]; editor.resetAllOverrides() }
            Divider()
        }
        Button("Zoom to Layer") { editor.selection = [row.id]; editor.zoomToSelection() }
        Button("Delete", role: .destructive) { editor.selection = [row.id]; editor.deleteSelection() }
    }
}
