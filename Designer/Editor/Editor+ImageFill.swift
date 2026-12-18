import AppKit
import UniformTypeIdentifiers

extension Editor {
    /// Asks for a picture file; nil when cancelled or unreadable.
    func pickImageData() -> Data? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.message = "Choose an image to fill with"
        guard panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url),
              NSImage(data: data) != nil else { return nil }
        return data
    }

    /// Lets the user pick a picture for fill `index` of the selected layers (switching that fill
    /// to an image), or for a new fill when `index` is past the end.
    func chooseImageFill(index: Int) {
        guard let data = pickImageData() else { return }
        setImageFill(data, fillIndex: index, for: Array(selection))
    }

    /// Makes fill `fillIndex` of each layer an image fill showing `data`, keeping the fill's
    /// scale mode when it already was one. A nil or out-of-range index adds a new fill on top.
    /// Text keeps its colour fill. One undo step.
    func setImageFill(_ data: Data, fillIndex: Int?, for ids: [UUID]) {
        let targets = ids.filter { document.nodes[$0].map { $0.kind != .text && $0.kind != .group } ?? false }
        guard !targets.isEmpty, NSImage(data: data) != nil else { return }
        perform("Image Fill", structure: false) { doc in
            let ref = doc.addAsset(data)
            for id in targets {
                guard var n = doc.nodes[id] else { continue }
                if let i = fillIndex, n.fills.indices.contains(i) {
                    n.fills[i].kind = .image
                    n.fills[i].imageRef = ref
                    n.fills[i].imageMode = n.fills[i].imageMode ?? .fill
                } else {
                    n.fills.append(.image(ref))
                }
                doc.nodes[id] = n
            }
        }
    }

    /// Replaces a layer's fills with one image fill (used when a picture is dropped on a shape).
    func replaceFillsWithImage(_ data: Data, on id: UUID) {
        guard let n = document.nodes[id], n.kind != .text, n.kind != .group, NSImage(data: data) != nil else { return }
        perform("Image Fill", structure: false) { doc in
            let ref = doc.addAsset(data)
            doc.nodes[id]?.fills = [.image(ref)]
        }
        selection = [id]
    }
}
