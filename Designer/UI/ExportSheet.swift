import SwiftUI

/// Quick export for the selection, or every root frame when nothing is selected.
struct ExportSheet: View {
    let editor: Editor
    @Environment(\.dismiss) private var dismiss
    @AppStorage("export.format") private var format: ExportFormat = .png
    @AppStorage("export.scale") private var scale: Double = 2
    @State private var preview: NSImage?

    private var targets: [UUID] {
        let sel = editor.topLevelSelection
        if !sel.isEmpty { return editor.document.sortedByZ(sel) }
        let frames = editor.currentPage.rootIDs.filter { editor.document.nodes[$0]?.kind == .frame }
        return frames.isEmpty ? editor.currentPage.rootIDs : frames
    }

    private var separateFiles: Bool { editor.topLevelSelection.isEmpty && targets.count > 1 }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Export").font(.system(size: 15, weight: .semibold))
                    Text(subtitle).font(DS.bodyFont).foregroundStyle(DS.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 14)

            ZStack {
                Checkerboard().opacity(0.5)
                if let preview {
                    Image(nsImage: preview)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
                        .padding(20)
                } else {
                    Text("Nothing to export").font(DS.bodyFont).foregroundStyle(DS.secondary)
                }
            }
            .frame(height: 220)
            .clipShape(RoundedRectangle(cornerRadius: DS.radiusLG, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: DS.radiusLG, style: .continuous).strokeBorder(DS.hairline, lineWidth: 0.5))
            .padding(.horizontal, 20)

            VStack(spacing: DS.lg) {
                row("Format") {
                    Picker("", selection: $format) {
                        ForEach(ExportFormat.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                row("Scale") {
                    Picker("", selection: $scale) {
                        ForEach([0.5, 1, 2, 3, 4], id: \.self) { Text("\(formatNumber($0))×").tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .disabled(!format.isRaster)
                }
                if let size = pixelSize {
                    row("") {
                        Text(size).font(DS.captionFont.monospacedDigit()).foregroundStyle(DS.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding(20)

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .controlSize(.large)
                Button(separateFiles ? "Export \(targets.count) Files…" : "Export…") { export() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .disabled(targets.isEmpty)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 18)
        }
        .frame(width: 460)
        .task { renderPreview() }
    }

    private var subtitle: String {
        if !editor.topLevelSelection.isEmpty {
            return targets.count == 1 ? (editor.document.nodes[targets[0]]?.name ?? "Selection") : "\(targets.count) layers"
        }
        return targets.count == 1 ? (editor.document.nodes[targets[0]]?.name ?? "Page") : "\(targets.count) frames on \(editor.currentPage.name)"
    }

    private var pixelSize: String? {
        guard format.isRaster, let b = Exporter.bounds(separateFiles ? [targets[0]] : targets, in: editor.document) else { return nil }
        return "\(Int(ceil(b.width * scale))) × \(Int(ceil(b.height * scale))) px" + (separateFiles ? " (first frame)" : "")
    }

    private func row<C: View>(_ title: String, @ViewBuilder content: () -> C) -> some View {
        HStack(spacing: DS.lg) {
            Text(title).font(DS.bodyFont).foregroundStyle(DS.secondary).frame(width: 52, alignment: .trailing)
            content()
        }
    }

    private func renderPreview() {
        guard let b = Exporter.bounds(targets, in: editor.document) else { return }
        let s = min(2, 840 / max(b.width, b.height, 1))
        if let cg = Exporter.image(ids: targets, document: editor.document, scale: s) {
            preview = NSImage(cgImage: cg, size: CGSize(width: CGFloat(cg.width) / 2, height: CGFloat(cg.height) / 2))
        }
    }

    private func export() {
        let setting = ExportSetting(scale: scale, format: format)
        let doc = editor.document
        let jobs: [(ids: [UUID], node: Node?, setting: ExportSetting)]
        if separateFiles {
            jobs = targets.map { ([$0], doc.nodes[$0], setting) }
        } else {
            jobs = [(targets, targets.count == 1 ? doc.nodes[targets[0]] : nil, setting)]
        }
        dismiss()
        DispatchQueue.main.async { Exporter.run(jobs, document: doc, window: NSApp.keyWindow) }
    }
}
