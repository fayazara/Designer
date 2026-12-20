import SwiftUI

/// Figma's "Type details": the advanced text options, kept out of the compact Typography section.
struct TextDetailsPopover: View {
    @Bindable var editor: Editor
    private var nodes: [Node] { editor.selectedNodes }
    /// A layer linked to a shared text style gets spacing and case from it.
    var linked: Bool
    var resumeEditing: () -> Void

    private func toggleList(_ kind: TextListKind) {
        editor.toggleList(kind)
        if editor.editingTextID != nil { resumeEditing() }
    }

    private func style<T: Equatable>(_ f: @escaping (TextStyle) -> T) -> T? { common(nodes) { f($0.textStyle ?? TextStyle()) } }

    private func row<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: DS.md) {
            Text(title).font(DS.labelFont).foregroundStyle(DS.secondary).frame(width: 104, alignment: .leading)
            content().frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: DS.fieldHeight)
    }

    var body: some View {
        let _ = editor.contentVersion
        let sizing = style { $0.sizing }
        let boxed = sizing == .fixedSize
        let lists = Set(editor.listKinds(for: nodes))
        let list: TextListKind? = lists.count == 1 ? lists.first : nil
        VStack(alignment: .leading, spacing: DS.sm) {
            Text("Type details").font(DS.sectionFont)
            if !linked {
                row("Case") {
                    FieldMenu(title: style { $0.currentCase }?.title ?? "Mixed", options: TextCase.allCases.map { ($0, $0.title) },
                              selection: style { $0.currentCase }) { c in editor.updateTextStyle("Text Case") { $0.textCase = c == .original ? nil : c } }
                }
                row("Paragraph spacing") {
                    NumberField(icon: "arrow.up.and.down.text.horizontal", value: style { $0.spacingBetweenParagraphs }, decimals: 1, range: 0...1000, step: 1) { v in
                        editor.updateTextStyle("Paragraph Spacing", key: "pspace") { $0.paragraphSpacing = v == 0 ? nil : v }
                    }
                    .help("Space between paragraphs")
                }
            }
            row("Paragraph indent") {
                NumberField(icon: "arrow.right.to.line", value: style { $0.firstLineIndent }, decimals: 1, range: 0...1000, step: 1) { v in
                    editor.updateTextStyle("Paragraph Indent", key: "pindent") { $0.paragraphIndent = v == 0 ? nil : v }
                }
                .help("Indent of each paragraph's first line")
            }
            row("List") {
                IconToggles(items: [
                    (list == .bullet, "list.bullet", "Bulleted list", { toggleList(.bullet) }),
                    (list == .number, "list.number", "Numbered list", { toggleList(.number) }),
                ])
                .frame(width: 84)
            }
            row("Vertical align") {
                IconSegments(options: [(TextVerticalAlign.top, "align.vertical.top", "Align Top"),
                                       (.middle, "align.vertical.center", "Align Middle"),
                                       (.bottom, "align.vertical.bottom", "Align Bottom")],
                             selection: boxed ? (style { $0.verticalAlign ?? .top }) : nil) { a in
                    editor.updateTextStyle("Vertical Alignment") { $0.verticalAlign = a == .top ? nil : a }
                }
                .frame(width: 112)
                .disabled(!boxed)
                .opacity(boxed ? 1 : 0.45)
                .help(boxed ? "Vertical alignment in the box" : "Switch to Fixed Size to align text vertically")
            }
            row("Truncate text") {
                Toggle("", isOn: Binding(get: { style { $0.truncates } ?? false }, set: { on in
                    editor.updateTextStyle("Truncate Text") { $0.truncate = on ? true : nil }
                }))
                .toggleStyle(.checkbox).labelsHidden()
                .help("End overflowing text with an ellipsis")
                if style({ $0.truncates }) == true {
                    NumberField(label: "Max", value: style { Double($0.maxLines ?? 0) }, decimals: 0, suffix: "", range: 0...1000, step: 1) { v in
                        editor.updateTextStyle("Max Lines", key: "maxlines") { $0.maxLines = v >= 1 ? Int(v) : nil }
                    }
                    .frame(width: 72)
                    .help("Maximum number of lines (0 = as many as fit)")
                }
            }
            Divider().padding(.vertical, DS.xs)
            openTypeSection
        }
        .padding(DS.lg)
        .frame(width: 280)
    }

    // MARK: OpenType

    private var supported: Set<TextLayout.Feature> {
        let styles = nodes.filter { $0.kind == .text }.map { $0.textStyle ?? TextStyle() }
        guard let first = styles.first else { return [] }
        return styles.dropFirst().reduce(TextLayout.supportedFeatures(for: first)) { $0.intersection(TextLayout.supportedFeatures(for: $1)) }
    }

    private func setOT(_ name: String, _ body: @escaping (inout OpenTypeFeatures) -> Void) {
        editor.updateTextStyle(name) { s in
            var o = s.openType ?? OpenTypeFeatures()
            body(&o)
            s.openType = o.isEmpty ? nil : o
        }
    }

    private func feature(_ f: TextLayout.Feature, on: @escaping (OpenTypeFeatures) -> Bool, set: @escaping (inout OpenTypeFeatures, Bool) -> Void) -> some View {
        Toggle(f.title, isOn: Binding(get: { style { on($0.openType ?? OpenTypeFeatures()) } ?? false }, set: { v in
            setOT(f.title) { set(&$0, v) }
        }))
        .toggleStyle(.checkbox)
        .font(.system(size: 12))
        .disabled(!supported.contains(f))
        .help(supported.contains(f) ? f.title : "\(f.title) isn't available in this font")
    }

    @ViewBuilder private var openTypeSection: some View {
        Text("OpenType features").font(DS.labelFont).foregroundStyle(DS.secondary)
        VStack(alignment: .leading, spacing: DS.sm) {
            feature(.tabularNumbers, on: { $0.numbers == .tabular }) { $0.numbers = $1 ? .tabular : nil }
            feature(.proportionalNumbers, on: { $0.numbers == .proportional }) { $0.numbers = $1 ? .proportional : nil }
            feature(.liningFigures, on: { $0.figures == .lining }) { $0.figures = $1 ? .lining : nil }
            feature(.oldstyleFigures, on: { $0.figures == .oldstyle }) { $0.figures = $1 ? .oldstyle : nil }
            feature(.ligatures, on: { $0.ligatures != false }) { $0.ligatures = $1 ? nil : false }
            feature(.slashedZero, on: { $0.slashedZero == true }) { $0.slashedZero = $1 ? true : nil }
            feature(.fractions, on: { $0.fractions == true }) { $0.fractions = $1 ? true : nil }
            feature(.smallCaps, on: { $0.smallCaps == true }) { $0.smallCaps = $1 ? true : nil }
        }
    }
}
