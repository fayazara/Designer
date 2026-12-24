import SwiftUI

// MARK: - Picker plumbing

/// What a style looks like in a list.
enum StylePreview {
    case color(RGBA)
    case text(TypeStyle)
    case effect(EffectStyle)
}

struct StyleEntry: Identifiable {
    let id: UUID
    let name: String
    let preview: StylePreview
    /// The shared library it comes from; nil for the document's own styles.
    var section: String? = nil
    /// The library no longer offers it, or can't be found.
    var isMissing = false
}

/// Everything a styles popover needs, so the small button and the linked row share one.
struct StylePickerConfig {
    var title: String
    var entries: [StyleEntry]
    var selected: UUID?
    /// Name offered when creating a style from the current value; nil hides "Create style".
    var createName: String?
    var onPick: (UUID) -> Void
    var onCreate: (String) -> Void = { _ in }
}

extension Editor {
    var colorStyleEntries: [StyleEntry] { styleEntries(styles.colors, library: \.libraryID) { StyleEntry(id: $0.id, name: $0.name, preview: .color($0.color)) } }
    var typeStyleEntries: [StyleEntry] { styleEntries(styles.texts, library: \.libraryID) { StyleEntry(id: $0.id, name: $0.name, preview: .text($0)) } }
    var effectStyleEntries: [StyleEntry] { styleEntries(styles.effects, library: \.libraryID) { StyleEntry(id: $0.id, name: $0.name, preview: .effect($0)) } }

    /// Colour variables as the first selected layer would get them, then the colour styles.
    var colorEntries: [StyleEntry] {
        var resolver = VariableResolver(variables)
        let layer = selection.first
        return variables.variables.filter { $0.kind == .color }.map { v in
            let c = variables.collection(v.collectionID)
            let value = layer.flatMap { resolver.value(v.id, for: $0, slot: .fill(0), in: document) } ?? c.flatMap { c in c.modes.first.flatMap { v.value(in: $0.id, of: c) } }
            return StyleEntry(id: v.id, name: v.name, preview: .color(value?.color ?? .black), section: c?.name)
        } + colorStyleEntries
    }

    func fillStylePicker(_ index: Int, selected: UUID?) -> StylePickerConfig {
        StylePickerConfig(title: "Color styles", entries: colorEntries, selected: selected,
                          createName: StyleName.unique("Color", among: styles.colors.map(\.name)),
                          onPick: { [self] in if variables.variable($0) != nil { bindSelection([.fill(index)], to: $0) } else { applyColorStyle($0, toFill: index) } },
                          onCreate: { [self] in createColorStyleFromFill(index, name: $0) })
    }

    func strokeStylePicker(_ index: Int, selected: UUID?) -> StylePickerConfig {
        StylePickerConfig(title: "Color styles", entries: colorEntries, selected: selected,
                          createName: StyleName.unique("Color", among: styles.colors.map(\.name)),
                          onPick: { [self] in if variables.variable($0) != nil { bindSelection([.stroke(index)], to: $0) } else { applyColorStyle($0, toStroke: index) } },
                          onCreate: { [self] in createColorStyleFromStroke(index, name: $0) })
    }

    func typeStylePicker(selected: UUID?, canCreate: Bool) -> StylePickerConfig {
        StylePickerConfig(title: "Text styles", entries: typeStyleEntries, selected: selected,
                          createName: canCreate ? StyleName.unique("Text", among: styles.texts.map(\.name)) : nil,
                          onPick: { [self] in applyTypeStyle($0) },
                          onCreate: { [self] in createTypeStyleFromSelection(name: $0) })
    }

    func effectStylePicker(selected: UUID?, canCreate: Bool) -> StylePickerConfig {
        StylePickerConfig(title: "Effect styles", entries: effectStyleEntries, selected: selected,
                          createName: canCreate ? StyleName.unique("Effect", among: styles.effects.map(\.name)) : nil,
                          onPick: { [self] in applyEffectStyle($0) },
                          onCreate: { [self] in createEffectStyleFromSelection(name: $0) })
    }
}

/// The leading glyph of a style: a colour chip, "Aa" in its weight, or an effects icon.
private struct StyleGlyph: View {
    let preview: StylePreview

    var body: some View {
        switch preview {
        case .color(let c):
            ZStack {
                if c.a < 0.999 { Checkerboard() }
                Rectangle().fill(c.swiftUI)
            }
            .frame(width: DS.swatch, height: DS.swatch)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
        case .text(let t):
            Text("Aa")
                .font(.system(size: 12, weight: Self.weight(t.weight)))
                .foregroundStyle(DS.secondary)
                .frame(width: DS.swatch, height: DS.swatch)
        case .effect:
            Image(icon: "square.on.square").font(.system(size: 11)).foregroundStyle(DS.secondary)
                .frame(width: DS.swatch, height: DS.swatch)
        }
    }

    static func weight(_ w: Int) -> Font.Weight {
        switch w {
        case ..<150: .ultraLight
        case ..<250: .thin
        case ..<350: .light
        case ..<450: .regular
        case ..<550: .medium
        case ..<650: .semibold
        case ..<750: .bold
        case ..<850: .heavy
        default: .black
        }
    }
}

/// A small button that opens the list of styles.
struct StylesButton: View {
    let config: StylePickerConfig
    @State private var presented = false
    @State private var hovering = false

    var body: some View {
        Button { presented = true } label: {
            Image(icon: "circle.grid.2x2")
                .font(.system(size: 11))
                .foregroundStyle(presented || hovering ? Color.primary : DS.secondary)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Styles")
        .popover(isPresented: $presented, arrowEdge: .leading) {
            StylesPopover(config: config) { presented = false }
        }
    }
}

/// Replaces the value of a field that follows a style: the style's chip and name, a button to
/// pick another style and one to detach.
struct LinkedStyleField: View {
    let name: String
    let preview: StylePreview
    var config: StylePickerConfig
    var onDetach: () -> Void
    @State private var presented = false
    @State private var hovering = false

    var body: some View {
        HStack(spacing: DS.md) {
            Button { presented = true } label: {
                HStack(spacing: DS.md) {
                    StyleGlyph(preview: preview)
                    Text(StyleName.split(name).leaf).font(DS.bodyFont).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(name)
            .popover(isPresented: $presented, arrowEdge: .leading) {
                StylesPopover(config: config) { presented = false }
            }
            Button(action: onDetach) {
                Image(icon: "xmark").font(.system(size: 9, weight: .semibold)).foregroundStyle(DS.secondary)
                    .frame(width: 18, height: 18).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Detach style")
        }
        .padding(.leading, 6)
        .padding(.trailing, 6)
        .frame(maxWidth: .infinity)
        .fieldChrome(hovering: hovering)
        .onHover { hovering = $0 }
    }
}

/// Searchable list of styles, grouped by the "Group/" part of their names, with an inline
/// "Create style" that names a new style after the current value.
private struct StylesPopover: View {
    let config: StylePickerConfig
    let close: () -> Void
    @State private var query = ""
    @State private var creating = false
    @State private var newName = ""
    @FocusState private var nameFocused: Bool

    private var filtered: [StyleEntry] {
        let q = query.trimmingCharacters(in: .whitespaces)
        let list = q.isEmpty ? config.entries : config.entries.filter { $0.name.localizedCaseInsensitiveContains(q) }
        // The document's own styles first, then one block per library in the order given.
        var order: [String] = []
        for e in list { if let s = e.section, !order.contains(s) { order.append(s) } }
        func rank(_ e: StyleEntry) -> Int { e.section.flatMap { order.firstIndex(of: $0) }.map { $0 + 1 } ?? 0 }
        return list.sorted { a, b in
            if rank(a) != rank(b) { return rank(a) < rank(b) }
            let ga = StyleName.split(a.name).group ?? "", gb = StyleName.split(b.name).group ?? ""
            return ga == gb ? a.name.localizedStandardCompare(b.name) == .orderedAscending : ga.localizedStandardCompare(gb) == .orderedAscending
        }
    }

    var body: some View {
        VStack(spacing: DS.md) {
            if !config.entries.isEmpty {
                HStack(spacing: DS.sm) {
                    Image(systemName: "magnifyingglass").font(.system(size: 10)).foregroundStyle(DS.tertiary)
                    TextField("Search", text: $query).textFieldStyle(.plain).font(DS.bodyFont)
                }
                .padding(.horizontal, DS.md)
                .fieldChrome()
            }
            let items = filtered
            if config.entries.isEmpty {
                Text("No \(config.title.lowercased()) yet").font(DS.bodyFont).foregroundStyle(DS.tertiary)
                    .frame(maxWidth: .infinity, minHeight: 44)
            } else if items.isEmpty {
                Text("No matches").font(DS.bodyFont).foregroundStyle(DS.tertiary).frame(maxWidth: .infinity, minHeight: 44)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { i, entry in
                            let group = StyleName.split(entry.name).group
                            if let section = entry.section, i == 0 || items[i - 1].section != section {
                                Text(section).font(DS.captionFont.weight(.semibold)).foregroundStyle(DS.secondary)
                                    .padding(.horizontal, DS.md).padding(.top, i == 0 ? 0 : DS.lg).padding(.bottom, DS.xs)
                            }
                            if let group, i == 0 || items[i - 1].section != entry.section || StyleName.split(items[i - 1].name).group != group {
                                Text(group).font(DS.captionFont.weight(.semibold)).foregroundStyle(DS.tertiary)
                                    .padding(.horizontal, DS.md).padding(.top, i == 0 ? 0 : DS.md).padding(.bottom, DS.xs)
                            }
                            StyleRow(entry: entry, isSelected: entry.id == config.selected) {
                                config.onPick(entry.id)
                                close()
                            }
                        }
                    }
                }
                .frame(maxHeight: 220)
            }
            if let suggestion = config.createName {
                Rectangle().fill(DS.hairline).frame(height: 0.5)
                if creating {
                    HStack(spacing: DS.sm) {
                        TextField("Style name", text: $newName)
                            .textFieldStyle(.plain).font(DS.bodyFont)
                            .focused($nameFocused)
                            .onSubmit { commit(suggestion) }
                            .padding(.horizontal, DS.md)
                            .fieldChrome(focused: nameFocused)
                        Button("Create") { commit(suggestion) }.buttonStyle(.link).font(DS.captionFont)
                    }
                } else {
                    Button {
                        newName = suggestion
                        creating = true
                        nameFocused = true
                    } label: {
                        Label("Create style", icon: "plus").font(DS.bodyFont).frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, DS.md).frame(height: 26).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(DS.lg)
        .frame(width: 240)
    }

    private func commit(_ suggestion: String) {
        let name = newName.trimmingCharacters(in: .whitespaces)
        config.onCreate(name.isEmpty ? suggestion : name)
        close()
    }

    private struct StyleRow: View {
        let entry: StyleEntry
        let isSelected: Bool
        let action: () -> Void
        @State private var hovering = false

        var body: some View {
            Button(action: action) {
                HStack(spacing: DS.md) {
                    StyleGlyph(preview: entry.preview)
                    Text(StyleName.split(entry.name).leaf).font(DS.bodyFont).lineLimit(1)
                    Spacer(minLength: 0)
                    if entry.isMissing {
                        Image(systemName: "exclamationmark.triangle").font(.system(size: 9)).foregroundStyle(DS.tertiary)
                            .help("This style is no longer in its library")
                    }
                    if isSelected { Image(icon: "checkmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(DS.secondary) }
                }
                .padding(.horizontal, DS.md)
                .frame(height: 28)
                .background(RoundedRectangle(cornerRadius: DS.radiusSM, style: .continuous).fill(hovering ? DS.hoverFill : .clear))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
        }
    }
}

// MARK: - Local styles

/// The document's styles, listed when nothing is selected.
struct LocalStylesSection: View {
    @Bindable var editor: Editor

    var body: some View {
        let _ = editor.contentVersion
        let lib = editor.styles.local
        let empty = lib.isEmpty
        InspectorSection("Local styles", isEmpty: empty) {
            Menu {
                Button("Color Style") { editor.addColorStyle() }
                Button("Text Style") { editor.addTypeStyle() }
                Button("Effect Style") { editor.addEffectStyle() }
            } label: {
                CircleIcon()
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .help("New Style")
        } content: {
            VStack(alignment: .leading, spacing: DS.lg) {
                if !lib.colors.isEmpty {
                    StyleGroup(title: "Colors") {
                        ForEach(lib.colors) { s in ColorStyleRow(editor: editor, style: s) }
                    }
                }
                if !lib.texts.isEmpty {
                    StyleGroup(title: "Text") {
                        ForEach(lib.texts) { s in TypeStyleRow(editor: editor, style: s) }
                    }
                }
                if !lib.effects.isEmpty {
                    StyleGroup(title: "Effects") {
                        ForEach(lib.effects) { s in EffectStyleRow(editor: editor, style: s) }
                    }
                }
            }
        }
    }
}

private struct StyleGroup<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title.uppercased()).font(DS.captionFont.weight(.semibold)).tracking(0.4).foregroundStyle(DS.tertiary)
                .padding(.horizontal, DS.xs).padding(.bottom, DS.xs)
            content()
        }
    }
}

/// One row: leading glyph, a name that renames on double-click, and delete.
private struct StyleRowShell<Leading: View>: View {
    @Bindable var editor: Editor
    let id: UUID
    let name: String
    var detail: String?
    var onClick: (() -> Void)?
    @ViewBuilder var leading: () -> Leading
    @State private var hovering = false
    @State private var renaming = false
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: DS.md) {
            leading()
            if renaming {
                TextField("Name", text: $draft)
                    .textFieldStyle(.plain).font(DS.bodyFont)
                    .focused($focused)
                    .onSubmit(commit)
                    .onExitCommand { renaming = false }
                    .onChange(of: focused) { _, f in if !f, renaming { commit() } }
            } else {
                HStack(spacing: DS.sm) {
                    Text(name).font(DS.bodyFont).lineLimit(1)
                    if let detail { Text(detail).font(DS.captionFont).foregroundStyle(DS.tertiary).lineLimit(1) }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { draft = name; renaming = true; focused = true }
                .onTapGesture { onClick?() }
            }
            Button { editor.deleteStyle(id) } label: {
                Image(icon: "minus").font(.system(size: 11)).foregroundStyle(DS.secondary)
                    .frame(width: 20, height: 20).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(hovering ? 1 : 0)
            .help("Delete style")
        }
        .padding(.horizontal, DS.xs)
        .frame(height: 30)
        .background(RoundedRectangle(cornerRadius: DS.radiusSM, style: .continuous).fill(hovering ? DS.hoverFill : .clear))
        .onHover { hovering = $0 }
    }

    private func commit() {
        guard renaming else { return }
        renaming = false
        if draft.trimmingCharacters(in: .whitespaces) != name { editor.renameStyle(id, to: draft) }
    }
}

private struct ColorStyleRow: View {
    @Bindable var editor: Editor
    let style: ColorStyle

    var body: some View {
        StyleRowShell(editor: editor, id: style.id, name: style.name, detail: style.color.hex) {
            // The swatch is the editor: it opens the same picker as a fill.
            ColorSwatch(color: style.color) { editor.updateColorStyle(style.id, color: $0) }
        }
    }
}

private struct TypeStyleRow: View {
    @Bindable var editor: Editor
    let style: TypeStyle
    @State private var presented = false

    var body: some View {
        StyleRowShell(editor: editor, id: style.id, name: style.name,
                      detail: "\(formatNumber(style.fontSize, decimals: 0))", onClick: { presented = true }) {
            StyleGlyph(preview: .text(style))
        }
        .popover(isPresented: $presented, arrowEdge: .leading) { TypeStyleEditor(editor: editor, id: style.id) }
    }
}

private struct EffectStyleRow: View {
    @Bindable var editor: Editor
    let style: EffectStyle
    @State private var presented = false

    private var summary: String {
        var parts: [String] = []
        if !style.shadows.isEmpty { parts.append("\(style.shadows.count) shadow\(style.shadows.count == 1 ? "" : "s")") }
        if style.layerBlur != nil { parts.append("blur") }
        if style.backgroundBlur != nil { parts.append("bg blur") }
        if style.surface?.noise != nil { parts.append("noise") }
        if style.surface?.texture != nil { parts.append("texture") }
        return parts.joined(separator: ", ")
    }

    var body: some View {
        StyleRowShell(editor: editor, id: style.id, name: style.name, detail: summary, onClick: { presented = true }) {
            StyleGlyph(preview: .effect(style))
        }
        .popover(isPresented: $presented, arrowEdge: .leading) { EffectStyleEditor(editor: editor, id: style.id) }
    }
}

// MARK: - Editors

private struct TypeStyleEditor: View {
    @Bindable var editor: Editor
    let id: UUID

    var body: some View {
        let _ = editor.contentVersion
        if let s = editor.styles.text(id) {
            VStack(spacing: DS.rowGap) {
                Columns {
                    Menu {
                        Button(TextStyle.systemFamily) { editor.updateTypeStyle(id) { $0.fontFamily = TextStyle.systemFamily } }
                        Divider()
                        ForEach(TextLayout.availableFamilies.dropFirst(), id: \.self) { name in
                            Button(name) { editor.updateTypeStyle(id) { $0.fontFamily = name } }
                        }
                    } label: {
                        MenuFieldLabel(title: s.fontFamily == TextStyle.systemFamily ? "SF Pro (System)" : s.fontFamily, icon: "textformat")
                    }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                    .span(3)
                }
                Columns {
                    FieldMenu(title: TextLayout.weightName(s.weight), options: TextLayout.weights, selection: s.weight) { w in
                        editor.updateTypeStyle(id) { $0.weight = w }
                    }
                    .span(2)
                    NumberField(icon: "textformat.size", value: s.fontSize, range: 1...2000) { v in editor.updateTypeStyle(id, key: "fs") { $0.fontSize = v } }
                        .help("Font size")
                }
                Columns {
                    NumberField(icon: "arrow.up.and.down.text.horizontal", value: s.lineHeight == 0 ? 0 : s.lineHeight * 100, decimals: 0,
                                suffix: s.lineHeight == 0 ? "" : "%", range: 0...1000) { v in
                        editor.updateTypeStyle(id, key: "lh") { $0.lineHeight = v / 100 }
                    }
                    .help("Line height (0 = auto)")
                    NumberField(icon: "character.cursor.ibeam", value: s.letterSpacing, decimals: 2, range: -100...1000, step: 0.1) { v in
                        editor.updateTypeStyle(id, key: "ls") { $0.letterSpacing = v }
                    }
                    .help("Letter spacing")
                }
            }
            .padding(DS.lg)
            .frame(width: 244)
        }
    }
}

private struct EffectStyleEditor: View {
    @Bindable var editor: Editor
    let id: UUID

    var body: some View {
        let _ = editor.contentVersion
        if let s = editor.styles.effect(id) {
            VStack(spacing: DS.lg) {
                ForEach(Array(s.shadows.enumerated()), id: \.element.id) { i, shadow in
                    VStack(spacing: DS.rowGap) {
                        Columns {
                            FieldMenu(title: shadow.isInner ? "Inner Shadow" : "Drop Shadow", icon: shadow.isInner ? "square.inset.filled" : "square.on.square",
                                      options: [(false, "Drop Shadow"), (true, "Inner Shadow")], selection: shadow.isInner) { v in
                                edit { if i < $0.shadows.count { $0.shadows[i].isInner = v } }
                            }
                            .span(2)
                            CellButton(symbol: "minus", help: "Remove Shadow") {
                                edit { if i < $0.shadows.count { $0.shadows.remove(at: i) } }
                            }
                        }
                        Columns {
                            NumberField(label: "X", value: shadow.x) { v in edit(key: "x\(i)") { if i < $0.shadows.count { $0.shadows[i].x = v } } }
                            NumberField(label: "Y", value: shadow.y) { v in edit(key: "y\(i)") { if i < $0.shadows.count { $0.shadows[i].y = v } } }
                            NumberField(label: "B", value: shadow.blur, range: 0...500) { v in edit(key: "b\(i)") { if i < $0.shadows.count { $0.shadows[i].blur = v } } }
                                .help("Blur")
                        }
                        Columns {
                            ColorField(color: shadow.color) { c in edit(key: "c\(i)") { if i < $0.shadows.count { $0.shadows[i].color = c } } }.span(2)
                            NumberField(label: "S", value: shadow.spread ?? 0, range: -500...500) { v in edit(key: "s\(i)") { if i < $0.shadows.count { $0.shadows[i].spread = v == 0 ? nil : v } } }
                                .help("Spread")
                        }
                    }
                }
                if let blur = s.layerBlur { blurRow("Layer Blur", blur, background: false) }
                if let blur = s.backgroundBlur { blurRow("Background Blur", blur, background: true) }
                if let noise = s.surface?.noise {
                    NoiseEffectRow(noise: noise, update: { name, key, body in
                        edit(key: key.isEmpty ? "" : "noise\(key)") { st in st.surface.edit { if $0.noise != nil { body(&$0.noise!) } } }
                    }, remove: { edit { $0.surface.edit { $0.noise = nil } } })
                }
                if let texture = s.surface?.texture {
                    TextureEffectRow(texture: texture, update: { name, key, body in
                        edit(key: key.isEmpty ? "" : "texture\(key)") { st in st.surface.edit { if $0.texture != nil { body(&$0.texture!) } } }
                    }, remove: { edit { $0.surface.edit { $0.texture = nil } } })
                }
                Menu {
                    Button("Drop Shadow") { edit { $0.shadows.append(Shadow()) } }
                    Button("Inner Shadow") { edit { $0.shadows.append(Shadow(x: 0, y: 2, blur: 4, isInner: true)) } }
                    Divider()
                    Button("Layer Blur") { edit { $0.layerBlur = Blur() } }.disabled(s.layerBlur != nil)
                    Button("Background Blur") { edit { $0.backgroundBlur = Blur() } }.disabled(s.backgroundBlur != nil)
                    Button("Progressive Blur") { edit { $0.layerBlur = Blur(radius: 0, ramp: BlurRamp()) } }.disabled(s.layerBlur != nil)
                    Divider()
                    Button("Noise") { edit { $0.surface.edit { $0.noise = NoiseEffect() } } }.disabled(s.surface?.noise != nil)
                    Button("Texture") { edit { $0.surface.edit { $0.texture = TextureEffect() } } }.disabled(s.surface?.texture != nil)
                } label: {
                    MenuFieldLabel(title: "Add effect", icon: "plus")
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            }
            .padding(DS.lg)
            .frame(width: 244)
        }
    }

    private func edit(key: String = "", _ change: @escaping (inout EffectStyle) -> Void) {
        editor.updateEffectStyle(id, key: key, change)
    }

    private func blurRow(_ title: String, _ blur: Blur, background: Bool) -> some View {
        Columns {
            NumberField(label: "B", value: blur.radius, range: 0...500) { v in
                edit(key: "blur\(background)") { if background { $0.backgroundBlur?.radius = v } else { $0.layerBlur?.radius = v } }
            }
            .help(title)
            Text(title).font(DS.bodyFont).foregroundStyle(DS.secondary).frame(maxWidth: .infinity, alignment: .leading)
            CellButton(symbol: "minus", help: "Remove \(title)") {
                edit { if background { $0.backgroundBlur = nil } else { $0.layerBlur = nil } }
            }
        }
    }
}
