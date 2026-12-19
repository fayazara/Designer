import AppKit
import Testing
@testable import DesignerRendering

/// What ⌘V and drops make of the pasteboard, plus whole-import behaviour on the editor.
@MainActor
struct ImportPasteTests {
    static func board() -> NSPasteboard {
        let b = NSPasteboard(name: NSPasteboard.Name("designer.test.\(UUID().uuidString)"))
        b.clearContents()
        return b
    }
    static let svg = ##"<svg xmlns="http://www.w3.org/2000/svg" width="40" height="30"><rect width="40" height="30" fill="#f00"/></svg>"##
    static func png() -> Data {
        let img = NSImage(size: NSSize(width: 8, height: 6), flipped: false) { r in NSColor.green.setFill(); r.fill(); return true }
        return ImportKit.pngData(img.tiffRepresentation!)!
    }

    @Test func svgOnItsOwnType() {
        let b = Self.board()
        b.setData(Data(Self.svg.utf8), forType: .svg)
        #expect(PasteDetection.detect(b).kind == .svg)
    }

    @Test func svgAsPlainText() {
        let b = Self.board()
        b.setString("<?xml version=\"1.0\"?>\n" + Self.svg, forType: .string)
        #expect(PasteDetection.detect(b).kind == .svg)
    }

    @Test func codeMentioningSVGIsJustText() {
        let b = Self.board()
        b.setString("const icon = '<svg width=\"1\"></svg>'; // inline", forType: .string)
        #expect(PasteDetection.detect(b).kind == .text)
        #expect(!PasteDetection.isSVGDocument("hello <svg> there"))
        #expect(PasteDetection.isSVGDocument("  \n" + Self.svg))
    }

    @Test func plainAndRichText() throws {
        let plain = Self.board()
        plain.setString("just words", forType: .string)
        #expect(PasteDetection.detect(plain).kind == .text)

        let rich = Self.board()
        let attr = NSAttributedString(string: "Bold bit", attributes: [.font: NSFont.boldSystemFont(ofSize: 20)])
        let rtf = try attr.data(from: NSRange(location: 0, length: attr.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        rich.setData(rtf, forType: .rtf)
        rich.setString("Bold bit", forType: .string)
        #expect(PasteDetection.detect(rich).kind == .richText)
    }

    @Test func imageData() {
        let b = Self.board()
        b.setData(Self.png(), forType: .png)
        #expect(PasteDetection.detect(b).kind == .image)
        let t = Self.board()
        t.setData(NSImage(size: NSSize(width: 4, height: 4), flipped: false) { r in NSColor.red.setFill(); r.fill(); return true }.tiffRepresentation!, forType: .tiff)
        #expect(PasteDetection.detect(t).kind == .image)
    }

    @Test func figmaHTMLWithoutSVGSuggestsCopyAsSVG() {
        let html = "<meta charset='utf-8'><span data-metadata=\"<!--(figmeta)eyJmaWxlS2V5Ijoi(/figmeta)-->\"></span><span data-buffer=\"<!--(figma)ZmlnLWtpd2k(/figma)-->\"></span>"
        #expect(PasteDetection.isFigmaHTML(html))
        #expect(!PasteDetection.isFigmaHTML("<p>hello</p>"))

        let onlyHTML = Self.board()
        onlyHTML.setString(html, forType: .html)
        let d = PasteDetection.detect(onlyHTML)
        #expect(d.isFigma && d.kind == .none && d.suggestsCopyAsSVG)

        let withPicture = Self.board()
        withPicture.setString(html, forType: .html)
        withPicture.setData(Self.png(), forType: .png)
        let p = PasteDetection.detect(withPicture)
        #expect(p.kind == .image && p.suggestsCopyAsSVG, "pasted as a picture, with the one-time hint")

        let withSVG = Self.board()
        withSVG.setString(html, forType: .html)
        withSVG.setData(Data(Self.svg.utf8), forType: .svg)
        let s = PasteDetection.detect(withSVG)
        #expect(s.kind == .svg && !s.suggestsCopyAsSVG, "editable vectors need no hint")
    }

    @Test func designerNodesWinOverEverything() throws {
        let b = Self.board()
        let n = Node(kind: .rectangle, name: "x", rect: CGRect(x: 0, y: 0, width: 5, height: 5))
        let payload = ClipboardPayload(nodes: [n], roots: [n.id], assets: [:], styles: nil)
        b.setData(try JSONEncoder().encode(payload), forType: .designerNodes)
        b.setData(Data(Self.svg.utf8), forType: .svg)
        #expect(PasteDetection.detect(b).kind == .nodes)
    }

    @Test func fileURLsOfSupportedTypes() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("drop-\(UUID().uuidString).svg")
        try Data(Self.svg.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let b = Self.board()
        b.writeObjects([url as NSURL])
        #expect(PasteDetection.detect(b).kind == .files)
        #expect(ImportKit.isSupported(url))
        #expect(!ImportKit.isSupported(URL(fileURLWithPath: "/tmp/notes.txt")))
    }

    // MARK: ImportKit

    @Test func loadSniffsContent() {
        if case .svg = ImportKit.load(Data(Self.svg.utf8), url: nil) {} else { Issue.record("SVG not detected") }
        if case .content(let c) = ImportKit.load(Self.png(), url: nil, fallbackName: "Pic") {
            #expect(c.nodes.first?.kind == .image && c.assets.count == 1)
        } else { Issue.record("PNG not detected") }
        if case .failed = ImportKit.load(Data("not a picture".utf8), url: nil) {} else { Issue.record("garbage should fail") }
    }

    @Test func pdfFirstPageIsRasterised() throws {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 120, height: 80)
        let ctx = try #require(CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil))
        for _ in 0..<2 {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(NSColor.red.cgColor); ctx.fill(CGRect(x: 10, y: 10, width: 50, height: 50))
            ctx.endPDFPage()
        }
        ctx.closePDF()
        guard case .content(let c) = ImportKit.load(data as Data, url: nil, fallbackName: "Doc") else { Issue.record("PDF failed"); return }
        let n = try #require(c.nodes.first)
        #expect(n.kind == .image && abs(n.rect.width - 120) < 1 && abs(n.rect.height - 80) < 1)
        #expect(c.summary?.contains("first page") == true)
    }

    // MARK: Editor

    static func editor() -> Editor {
        var d = DesignDocument()
        let f = Node(kind: .frame, name: "Frame", rect: CGRect(x: 100, y: 100, width: 300, height: 300))
        d.insert(f, parent: nil, pageIndex: 0)
        let e = Editor(document: d)
        e.viewportSize = CGSize(width: 1000, height: 800)
        e.camera = Camera(origin: .zero, zoom: 1)
        return e
    }

    @Test func insertIsOneStepWithFreshIDs() throws {
        let e = Self.editor()
        var r = try #require(SVGImporter.parse(SVGImportFidelityTests.wrap("<rect width='10' height='10'/><circle cx='30' cy='30' r='5'/>")))
        SVGImporter.finalizeText(&r)
        let content = ImportedContent(svg: r, name: "Art")
        let before = e.document.nodes.count
        e.insert(content, parent: nil, name: "Import")
        let after = e.document.nodes.count
        #expect(after > before)
        e.insert(content, parent: nil, name: "Import")
        #expect(e.document.nodes.count == 2 * after - before, "same file imports twice with new ids")
        #expect(!e.selection.isEmpty)
    }

    @Test func dropLandsInFrameUnderCursor() async throws {
        let e = Self.editor()
        let b = Self.board()
        b.setData(Data(Self.svg.utf8), forType: .svg)
        #expect(e.canAcceptDrop(b))
        #expect(e.handleDrop(b, at: CGPoint(x: 200, y: 200)))
        // Loading runs off the main actor; give it a moment.
        for _ in 0..<100 where e.document.nodes.count < 2 { try? await Task.sleep(for: .milliseconds(50)) }
        let frame = try #require(e.document.nodes.values.first { $0.kind == .frame })
        #expect(frame.childIDs.count == 1)
        let child = try #require(e.document.nodes[frame.childIDs[0]])
        #expect(abs(child.rect.midX - 200) < 1 && abs(child.rect.midY - 200) < 1)
    }

    @Test func emptyDropIsRefused() {
        let e = Self.editor()
        let b = Self.board()
        #expect(!e.canAcceptDrop(b))
        #expect(!e.handleDrop(b, at: .zero))
    }
}
