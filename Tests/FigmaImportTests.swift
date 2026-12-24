import CoreGraphics
import Foundation
import Testing
@testable import DesignerRendering

/// Figma's file format is undocumented, so these pin down the decoding and conversion rules the
/// importer relies on, using hand-built messages. Set DESIGNER_FIG to a real .fig to also import
/// it (and DESIGNER_TEST_OUTPUT to render its pages as PNGs).
struct FigmaImportTests {
    // MARK: zstd

    /// The text the zstd vectors were made from (the same generator ran next to the reference CLI).
    static func words(_ n: Int, seed: Int) -> Data {
        let list = "frame vector gradient stroke shadow blur layer component instance override text paint image pixel canvas page group mask boolean"
            .split(separator: " ").map(String.init)
        var s = seed, out: [String] = []
        for _ in 0..<n {
            s = (s &* 1103515245 &+ 12345) & 0x7fffffff
            out.append(list[s % list.count])
            if s % 7 == 0 { out.append(String(s % 1000)) }
        }
        return Data(out.joined(separator: " ").utf8)
    }

    /// `zstd -1 --no-check` of words(300, seed: 1).
    static let fast = "KLUv/QBI7RYAJqFYGnCl1QFI2i41dHk13V8qFvj/BAFt21Pc//9mUgBPAFEAalIpQlEjnlUeeyCQEYFMVvZ8TOXhDk3Sno/pKkkbkYIVIAhjxLMOIAAPiLqC4zIeTgdEqBHPuvwudNvZqTzcocKJdFN5rAN4N912qAvgulcACeioNejyu9CDlhHPbxMHJ9JtDUiX38UR0LZDI56NIrR38NfOrh2qQJRDLF1+F8vvIl7guEBRan+bOKgyWanIpHaIhKI9H1sDaRmTldo7+AuHhuj5WDs7QRFpbVvFzMc0JSvnY1qGRSxCjXg+SvG7YHdU6R38CSnptrNTZ6k83FCSoN4mDi6/C2Kt+Zga8bztUHsHf8f3IQgz6xjhrIG0HALxAscF8zFVyEDiFO35GDIrWbmDP2PmY4PRbWfXzk4mK1UNSns+OJFusHfwN5yej83H3KERz0dY6yxYhnOSgckodoftMFm5kBGWbjtUgwy7gLGosQ2yjGRmkqSycRAUZJw7OxFMlRiqok27AUmj8baFJKzBi6qIQ8LCCEVAoGgqMdbhYTKSEJ9WAh2NSadVTAGjPSSmfzSBfP7b0iZECgFUupJhO74ZAZ1bNOxVYXt5huPTpCxoiZMlmZfBFuH6HT1xdvI5qyGE46aK4hqIY+1kpSmPhn/Yo3cjbnVmyxF+wbW/YgtG1l5UGD0AQ6W88HMne5wd5fA+x3yIz23HJN3yqHaYN/fxVFW94L5hsvt/IWRGPtj1BaUBr1DrQIMSZTDijkeWiQxQEaLBghbf7n8V50zPAaGazCx5aEbAoPfYGaUjjiejxZj9u6y9blj70BZPCQX8uJ5RhIfWHkzxOtUEmAsIawB5gvWGZpgl9eatFOtAQIWCF2uw6RH/DbIUImkDuCV0AiU1JqvzEfy6eTcw1kGG7wLkYYlvjxWlI06JQvwxQAehr3hpXMqpAj4OYYHNpgDefLePneE7AIBxLCrFC3qrYROvAg=="
    /// `zstd -19` of words(2500, seed: 7): FSE-described tables, four-stream Huffman literals, a checksum.
    static let best = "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"
    /// `zstd` of 200 000 × "a" + "xyz": RLE blocks.
    static let runs = "KLUv/QRYVAAAEGFhAQD7/znAAmUAACBheHl6AQA8DTkQAlBhZfY="

    @Test func zstdMatchesReferenceEncoder() throws {
        #expect(try Zstd.decompress(Data(base64Encoded: Self.fast)!) == Self.words(300, seed: 1))
        #expect(try Zstd.decompress(Data(base64Encoded: Self.best)!) == Self.words(2500, seed: 7))
        #expect(try Zstd.decompress(Data(base64Encoded: Self.runs)!) == Data(repeating: 0x61, count: 200_000) + Data("xyz".utf8))
    }

    @Test func zstdRejectsDamage() {
        var bad = Data(base64Encoded: Self.best)!
        bad.removeLast(bad.count / 2)
        #expect(throws: (any Error).self) { try Zstd.decompress(bad) }
    }

    @Test func kiwiFloatsAndVarints() throws {
        // Kiwi rotates a float's exponent byte to the front; 0 is a single zero byte.
        func encode(_ f: Float) -> [UInt8] {
            let b = f.bitPattern
            let r = (b >> 23) | (b << 9)
            return [UInt8(r & 0xFF), UInt8(r >> 8 & 0xFF), UInt8(r >> 16 & 0xFF), UInt8(r >> 24)]
        }
        var r = KiwiReader(encode(1.5) + [0] + encode(-42.25) + [0xAC, 0x02] + [0x03])
        #expect(try r.float() == 1.5)
        #expect(try r.float() == 0)
        #expect(try r.float() == -42.25)
        #expect(try r.varUInt() == 300)
        #expect(try r.varInt() == -2)
    }

    // MARK: Building messages

    static func obj(_ d: [String: KiwiValue]) -> KiwiValue { .object(d) }
    static func num(_ v: Double) -> KiwiValue { .float(v) }
    static func guid(_ l: Int) -> KiwiValue { obj(["sessionID": .int(1), "localID": .int(Int64(l))]) }
    static func vec(_ x: Double, _ y: Double) -> KiwiValue { obj(["x": num(x), "y": num(y)]) }
    static func matrix(_ m: CGAffineTransform) -> KiwiValue {
        obj(["m00": num(m.a), "m01": num(m.c), "m02": num(m.tx), "m10": num(m.b), "m11": num(m.d), "m12": num(m.ty)])
    }
    static func solid(_ r: Double, _ g: Double, _ b: Double) -> KiwiValue {
        obj(["type": .enumCase("SOLID"), "color": obj(["r": num(r), "g": num(g), "b": num(b), "a": num(1)]), "opacity": num(1), "visible": .bool(true)])
    }

    static func node(_ id: Int, _ type: String, parent: Int, pos: String = "!", name: String? = nil,
                     size: CGSize = CGSize(width: 100, height: 50), transform: CGAffineTransform = .identity,
                     _ extra: [String: KiwiValue] = [:]) -> KiwiValue {
        var d: [String: KiwiValue] = [
            "guid": guid(id), "type": .enumCase(type), "name": .string(name ?? "\(type) \(id)"), "visible": .bool(true), "opacity": num(1),
            "parentIndex": obj(["guid": guid(parent), "position": .string(pos)]),
            "size": vec(size.width, size.height), "transform": matrix(transform),
        ]
        d.merge(extra) { _, n in n }
        return obj(d)
    }

    /// A document with one page (id 1) holding `nodes`.
    static func build(_ nodes: [KiwiValue], blobs: [Data] = [], images: [String: Data] = [:]) throws -> FigmaImporter.Result {
        let doc = obj(["guid": guid(0), "type": .enumCase("DOCUMENT"), "name": .string("Document")])
        let page = obj(["guid": guid(1), "type": .enumCase("CANVAS"), "name": .string("Cover"),
                        "parentIndex": obj(["guid": guid(0), "position": .string("!")])])
        let message = obj(["nodeChanges": .array([doc, page] + nodes),
                           "blobs": .array(blobs.map { obj(["bytes": .bytes($0)]) })])
        let builder = FigmaBuilder(file: FigFile(message: message, images: images))
        try builder.run()
        return builder.result()
    }

    static func named(_ r: FigmaImporter.Result, _ name: String) -> Node? { r.document.nodes.values.first { $0.name == name } }

    static func close(_ a: CGPoint, _ b: CGPoint, _ eps: CGFloat = 1e-6) -> Bool { hypot(a.x - b.x, a.y - b.y) < eps }

    // MARK: Conversion

    @Test func pagesAndPaintOrder() throws {
        let r = try Self.build([
            Self.node(3, "RECTANGLE", parent: 1, pos: "~", name: "Top"),
            Self.node(2, "RECTANGLE", parent: 1, pos: "!", name: "Bottom"),
        ])
        #expect(r.document.pages.count == 1 && r.document.pages[0].name == "Cover")
        #expect(r.document.pages[0].rootIDs.compactMap { r.document.nodes[$0]?.name } == ["Bottom", "Top"])
    }

    /// Figma's transforms are relative to the parent; Designer's layers are absolute with a
    /// rotation and flip about their centre. The corners have to land in the same places.
    @Test func nestedRotatedAndFlippedTransformsLandOnTheSameCorners() throws {
        let frameT = CGAffineTransform(translationX: 200, y: 100).rotated(by: .pi / 6)
        let childT = CGAffineTransform(a: -cos(0.4), b: -sin(0.4), c: -sin(0.4), d: cos(0.4), tx: 30, ty: 10)   // flipped and rotated
        let r = try Self.build([
            Self.node(2, "FRAME", parent: 1, name: "Frame", size: CGSize(width: 300, height: 200), transform: frameT),
            Self.node(3, "ROUNDED_RECTANGLE", parent: 2, name: "Card", size: CGSize(width: 80, height: 40), transform: childT),
        ])
        let card = try #require(Self.named(r, "Card"))
        let world = childT.concatenating(frameT)
        let expected = CGRect(x: 0, y: 0, width: 80, height: 40).corners.map { $0.applying(world) }
        #expect(card.flipX)
        #expect(zip(card.pageCorners, expected).allSatisfy { Self.close($0, $1, 1e-6) }, "\(card.pageCorners) vs \(expected)")
    }

    @Test func isometricArtworkAndEditableTextKeepTheirLocalAxes() throws {
        let angle = 25.5 * Double.pi / 180
        let tilt = CGAffineTransform(a: cos(angle), b: sin(angle), c: sin(0.0082), d: cos(0.0082), tx: 20, ty: 30)
        let mirror = CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 100, ty: 0)
        var result = try Self.build([
            Self.node(2, "GROUP", parent: 1, transform: tilt),
            Self.node(3, "ROUNDED_RECTANGLE", parent: 2, name: "Artwork"),
            Self.node(4, "TEXT", parent: 2, name: "Label", transform: mirror, [
                "textData": Self.obj(["characters": .string("1400 x 900px")]), "textAutoResize": .enumCase("NONE"),
            ]),
        ])
        FigmaImporter.finish(&result)
        for (name, world) in [("Artwork", tilt), ("Label", mirror.concatenating(tilt))] {
            let original = try #require(Self.named(result, name))
            let node = try JSONDecoder().decode(Node.self, from: JSONEncoder().encode(original))
            let expected = CGRect(x: 0, y: 0, width: 100, height: 50).corners.map { $0.applying(world) }
            #expect(zip(node.pageCorners, expected).allSatisfy { Self.close($0, $1) })
            #expect(node.kind == (name == "Label" ? .text : .rectangle))
            #expect(Self.close(node.aabb.origin, CGRect(points: expected).origin))
        }
    }

    @Test func linearGradientHandlesFollowThePaintTransform() throws {
        // The transform Figma writes for a top-to-bottom gradient.
        let t = CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 1)
        let gradient = Self.obj(["type": .enumCase("GRADIENT_LINEAR"), "opacity": Self.num(0.5), "visible": .bool(true), "transform": Self.matrix(t),
                                 "stops": .array([Self.obj(["position": Self.num(0), "color": Self.obj(["r": Self.num(1), "g": Self.num(0), "b": Self.num(0), "a": Self.num(1)])]),
                                                  Self.obj(["position": Self.num(1), "color": Self.obj(["r": Self.num(0), "g": Self.num(0), "b": Self.num(1), "a": Self.num(1)])])])])
        let r = try Self.build([Self.node(2, "RECTANGLE", parent: 1, name: "R", ["fillPaints": .array([gradient])])])
        let p = try #require(Self.named(r, "R")?.fills.first)
        #expect(p.kind == .linear && p.stops.count == 2 && p.stops[0].color.a == 0.5, "paint opacity multiplies the stops")
        let h = try #require(p.handles)
        #expect(abs(h.start.x - 0.5) < 1e-9 && abs(h.start.y) < 1e-9 && abs(h.end.x - 0.5) < 1e-9 && abs(h.end.y - 1) < 1e-9)
    }

    /// A vector network blob: a filled triangle region plus an open, stroked tail.
    static func network(styles: [Int] = [0, 0, 0, 0, 0]) -> Data {
        var d = Data()
        func u(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { d.append(contentsOf: $0) } }
        func f(_ v: Double) { withUnsafeBytes(of: Float(v).bitPattern.littleEndian) { d.append(contentsOf: $0) } }
        u(5); u(5); u(1)
        for (i, (x, y)) in [(0.0, 0.0), (10.0, 0.0), (5.0, 10.0), (20.0, 10.0), (30.0, 0.0)].enumerated() { u(styles[i]); f(x); f(y) }
        // Triangle 0→1, 2→1 (stored backwards), 2→0; then the tail 1→3→4 with a curve on 3→4.
        for (s, e, t) in [(0, 1, 0.0), (2, 1, 0.0), (2, 0, 0.0), (1, 3, 0.0), (3, 4, 2.0)] {
            u(0); u(s); f(t); f(0); u(e); f(-t); f(0)
        }
        u(1); u(1); u(3); u(0); u(1); u(2)   // one non-zero region, one loop of three segments
        return d
    }

    @Test func vectorNetworksBecomeEditableContours() throws {
        let r = try Self.build([Self.node(2, "VECTOR", parent: 1, name: "V", size: CGSize(width: 60, height: 20), [
            "vectorData": Self.obj(["vectorNetworkBlob": .int(0), "normalizedSize": Self.vec(30, 10)]),
            "strokePaints": .array([Self.solid(0, 0, 0)]), "strokeWeight": Self.num(2),
        ])], blobs: [Self.network()])
        let n = try #require(Self.named(r, "V"))
        let path = try #require(n.path)
        #expect(path.closedContours == [true, false])
        #expect(path.contourStarts == [3])
        // Scaled from the normalised 30 × 10 to the layer's 60 × 20.
        #expect(path.points.map(\.p).prefix(3) == [CGPoint(x: 0, y: 0), CGPoint(x: 20, y: 0), CGPoint(x: 10, y: 20)])
        #expect(path.points[3...].map(\.p) == [CGPoint(x: 20, y: 0), CGPoint(x: 40, y: 20), CGPoint(x: 60, y: 0)])
        #expect(path.points[4].outC == CGPoint(x: 44, y: 20), "the tangent is scaled too")
        #expect(n.strokes.first?.width == 2)
    }

    /// Points name a style; its radius overrides the layer's, zero included.
    @Test func vectorPointsKeepTheirOwnCornerRadius() throws {
        let r = try Self.build([Self.node(2, "VECTOR", parent: 1, name: "V", size: CGSize(width: 30, height: 10), [
            "vectorData": Self.obj(["vectorNetworkBlob": .int(0), "normalizedSize": Self.vec(30, 10), "styleOverrideTable": .array([
                Self.obj(["styleID": .int(1), "cornerRadius": Self.num(4)]),
                Self.obj(["styleID": .int(2), "cornerRadius": Self.num(0)]),
                Self.obj(["styleID": .int(3), "strokeCap": .enumCase("ROUND")]),
            ])]),
            "cornerRadius": Self.num(2), "fillPaints": .array([Self.solid(0, 0, 0)]),
        ])], blobs: [Self.network(styles: [0, 1, 2, 3, 0])])
        let n = try #require(Self.named(r, "V"))
        #expect(n.cornerRadius == 2)
        #expect(n.path?.points.map(\.cornerRadius) == [nil, 4, 0, 4, nil, nil])
    }

    /// Figma's bands follow the paint transform on the layer's box, so on a wide layer they are
    /// rarely square to the gradient line.
    @Test func skewedLinearGradientsKeepTheirColours() throws {
        let t = CGAffineTransform(a: 0.0657, b: 0.3433, c: -0.3433, d: 0.0657, tx: 0.6406, ty: -0.4786)
        let stops = KiwiValue.array([(0.0, 1.0), (1.0, 0.0)].map { at, a in
            Self.obj(["position": Self.num(at), "color": Self.obj(["r": Self.num(1), "g": Self.num(1), "b": Self.num(1), "a": Self.num(a)])])
        })
        let paint = Self.obj(["type": .enumCase("GRADIENT_LINEAR"), "transform": Self.matrix(t), "stops": stops])
        let size = CGSize(width: 727, height: 154)
        let r = try Self.build([Self.node(2, "RECTANGLE", parent: 1, name: "R", size: size, ["fillPaints": .array([paint])])])
        let fill = try #require(Self.named(r, "R")?.fills.first)
        for p in [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 0.3, y: 0.6), CGPoint(x: 1, y: 1)] {
            let got = GradientMath.parameter(of: fill, atLocal: CGPoint(x: p.x * size.width, y: p.y * size.height), size: size)
            #expect(abs(got - Double(p.applying(t).x)) < 1e-4)
        }
    }

    @Test func groupsFitTheirChildren() throws {
        var r = try Self.build([
            Self.node(2, "FRAME", parent: 1, name: "G", transform: CGAffineTransform(translationX: 50, y: 50), ["resizeToFit": .bool(true)]),
            Self.node(3, "ELLIPSE", parent: 2, name: "E", size: CGSize(width: 20, height: 20), transform: CGAffineTransform(translationX: 5, y: 5)),
        ])
        FigmaImporter.finish(&r)
        let g = try #require(Self.named(r, "G"))
        #expect(g.kind == .group && g.rect == CGRect(x: 55, y: 55, width: 20, height: 20))
    }

    /// An instance is filled in from its component, with its overrides, and linked back to it.
    @Test func instancesExpandWithOverridesAndLinkToTheirMain() throws {
        let override = Self.obj(["guidPath": Self.obj(["guids": .array([Self.guid(11)])]),
                                 "textData": Self.obj(["characters": .string("Buy now")])])
        let hidden = Self.obj(["guidPath": Self.obj(["guids": .array([Self.guid(12)])]), "visible": .bool(false)])
        let r = try Self.build([
            Self.node(10, "SYMBOL", parent: 1, name: "Button", size: CGSize(width: 120, height: 40)),
            Self.node(11, "TEXT", parent: 10, pos: "~", name: "Label", ["textData": Self.obj(["characters": .string("Label")]), "fontSize": Self.num(14),
                                                                        "fontName": Self.obj(["family": .string("Inter"), "style": .string("Semi Bold")])]),
            Self.node(12, "ELLIPSE", parent: 10, pos: "!", name: "Dot", size: CGSize(width: 8, height: 8)),
            Self.node(20, "INSTANCE", parent: 1, pos: "~", name: "Button", size: CGSize(width: 120, height: 40),
                      transform: CGAffineTransform(translationX: 0, y: 200),
                      ["symbolData": Self.obj(["symbolID": Self.guid(10), "symbolOverrides": .array([override, hidden])])]),
        ])
        let doc = r.document
        let main = try #require(doc.nodes.values.first { $0.isMainComponent })
        let inst = try #require(doc.nodes.values.first { $0.isInstance })
        #expect(inst.componentID == main.id)
        let kids = inst.childIDs.compactMap { doc.nodes[$0] }
        #expect(kids.map(\.name) == ["Dot", "Label"])
        #expect(kids[1].text == "Buy now" && kids[1].overrides == [.text])
        #expect(kids[1].textStyle?.weight == 600)
        #expect(!kids[0].isVisible && kids[0].overrides == [.visible])
        #expect(kids.map(\.sourceID) == main.childIDs.map { Optional($0) })
        #expect(kids[1].y == 200, "layers follow the instance's position")
        #expect(doc.nodes[main.childIDs[1]]?.text == "Label", "the main keeps its own text")
    }

    /// Newer files bind text to properties through `parameterConsumptionMap`, which wins over a
    /// stale `componentPropRefs` entry for the same field.
    @Test func parameterBindingsWinOverPropRefs() throws {
        func text(_ s: String) -> KiwiValue { Self.obj(["textValue": Self.obj(["characters": .string(s)])]) }
        let pcm = Self.obj(["entries": .array([Self.obj([
            "variableField": .string("TEXT_DATA"),
            "variableData": Self.obj(["value": Self.obj(["propRefValue": Self.obj(["defId": Self.guid(91)])])]),
        ])])])
        let staleRef = KiwiValue.array([Self.obj(["defID": Self.guid(90), "componentPropNodeField": .string("TEXT_DATA")])])
        let assignments = KiwiValue.array([Self.obj(["defID": Self.guid(90), "value": text("Copy")]),
                                           Self.obj(["defID": Self.guid(91), "value": text("★")])])
        let r = try Self.build([
            Self.node(10, "SYMBOL", parent: 1, name: "Action", size: CGSize(width: 60, height: 60)),
            Self.node(11, "TEXT", parent: 10, name: "Glyph", ["textData": Self.obj(["characters": .string("?")]), "fontSize": Self.num(20),
                                                             "componentPropRefs": staleRef, "parameterConsumptionMap": pcm]),
            Self.node(20, "INSTANCE", parent: 1, pos: "~", name: "Action", size: CGSize(width: 60, height: 60),
                      ["symbolData": Self.obj(["symbolID": Self.guid(10)]), "componentPropAssignments": assignments]),
        ])
        let inst = try #require(r.document.nodes.values.first { $0.isInstance })
        #expect(inst.childIDs.compactMap { r.document.nodes[$0]?.text } == ["★"])
    }

    @Test func fontStyleNames() {
        #expect(FigmaBuilder.fontStyle("Semi Bold Italic") == (600, true))
        #expect(FigmaBuilder.fontStyle("ExtraBold") == (800, false))
        #expect(FigmaBuilder.fontStyle("Extra Light") == (200, false))
        #expect(FigmaBuilder.fontStyle("Regular") == (400, false))
    }

    @Test func missingFontUsesSavedGlyphsUntilEdited() throws {
        var data = Data()
        for (op, x, y) in [(1, 0, 0), (2, 1, 0), (2, 0, 1)] {
            data.append(UInt8(op))
            for v in [x, y] { withUnsafeBytes(of: Float(v).bitPattern.littleEndian) { data.append(contentsOf: $0) } }
        }
        data.append(0)
        let glyph = Self.obj(["commandsBlob": .int(0), "position": Self.vec(2, 16), "fontSize": Self.num(12)])
        var result = try Self.build([Self.node(2, "TEXT", parent: 1, name: "Label", [
            "textData": Self.obj(["characters": .string("A")]), "textAutoResize": .enumCase("WIDTH_AND_HEIGHT"),
            "fontName": Self.obj(["family": .string("Missing Fixture Family")]),
            "derivedTextData": Self.obj(["glyphs": .array([glyph])]),
        ])], blobs: [data])
        FigmaImporter.finish(&result)
        var label = try #require(Self.named(result, "Label"))
        let saved = try #require(label.importedGlyphs)
        #expect(label.width == 100 && saved.matches(label))
        #expect(saved.path().boundingBoxOfPath == CGRect(x: 2, y: 4, width: 12, height: 12))
        label.text = "B"
        #expect(!saved.matches(label))
    }

    @Test func skewedTransformMovesGradientAlongWithVector() throws {
        let t = CGAffineTransform(a: 0, b: 1, c: -1, d: 0.1, tx: 100, ty: 20)
        let stop = Self.obj(["position": Self.num(0), "color": Self.solid(1, 0, 0)["color"]!])
        let paint = Self.obj(["type": .enumCase("GRADIENT_LINEAR"), "transform": Self.matrix(.identity), "stops": .array([stop])])
        let result = try Self.build([Self.node(2, "VECTOR", parent: 1, name: "V", size: CGSize(width: 30, height: 10), transform: t, [
            "vectorData": Self.obj(["vectorNetworkBlob": .int(0)]), "fillPaints": .array([paint]),
        ])], blobs: [Self.network()])
        let n = try #require(Self.named(result, "V"))
        let h = try #require(n.fills.first?.handles)
        let points = GradientMath.localPoints(h, size: n.rect.size)
        #expect(Self.close(points.start.applying(n.transform), CGPoint(x: 0, y: 5).applying(t)))
        #expect(Self.close(points.end.applying(n.transform), CGPoint(x: 30, y: 5).applying(t)))
    }

    // MARK: A real file

    static var sample: URL? { ProcessInfo.processInfo.environment["DESIGNER_FIG"].map { URL(fileURLWithPath: $0) } }

    @Test func importsSampleFile() async throws {
        guard let url = Self.sample else { return }
        let start = Date()
        /// Peak resident memory so far, in MB: big files are as much a memory test as a speed one.
        func peakMB() -> Int {
            var info = mach_task_basic_info()
            var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
            _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count) } }
            return Int(info.resident_size_max) >> 20
        }
        let r = try await Task.detached {
            var result = try FigmaImporter.load(Data(contentsOf: url, options: .alwaysMapped), name: url.deletingPathExtension().lastPathComponent)
            FigmaImporter.finish(&result)
            return result
        }.value
        print("fig layers", r.layerCount, "pages", r.document.pages.count, "assets", r.document.assets.count,
              "time", Date().timeIntervalSince(start), "peak MB", peakMB())
        print("fig notes", r.notes, "missing fonts", r.missingFonts)
        #expect(r.layerCount > 0)
        // The document survives a save and reopen.
        let save = Date()
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).design")
        defer { try? FileManager.default.removeItem(at: target) }
        let prepared = try await Task.detached { try PreparedImport(r, writingTo: target) }.value
        print("fig save", Date().timeIntervalSince(save), "peak MB", peakMB())
        let handoff = Date()
        let file = try FileWrapper(url: target, options: [])
        #expect(prepared.matching(file)?.documentID == r.document.documentID)
        print("fig handoff", Date().timeIntervalSince(handoff), "bytes", prepared.byteCount, "peak MB", peakMB())
        let reopen = Date()
        let back = try DesignPackage.read(at: target)
        print("fig reopening", Date().timeIntervalSince(reopen), "peak MB", peakMB())
        #expect(back.nodes.count == r.document.nodes.count)
        #expect(back.pages == r.document.pages)
        #expect(back.assets.keys == r.document.assets.keys)
        guard let out = ProcessInfo.processInfo.environment["DESIGNER_TEST_OUTPUT"] else { return }
        for (i, page) in r.document.pages.enumerated() {
            let whole = Exporter.data(ids: page.rootIDs, document: r.document, format: .png, scale: 0.12)
            try whole?.write(to: URL(fileURLWithPath: out).appending(path: "fig-page\(i).png"))
            for (j, id) in page.rootIDs.enumerated() {
                let png = Exporter.data(ids: [id], document: r.document, format: .png, scale: 0.5)
                try png?.write(to: URL(fileURLWithPath: out).appending(path: "fig-p\(i)-\(j).png"))
            }
        }
    }
}

extension FigmaImportTests {
    @Test func recreatedLayerAppearsOnlyOnceAndDropsRemovedProperties() throws {
        let result = try Self.build([
            Self.node(2, "RECTANGLE", parent: 1, ["locked": .bool(true)]),
            Self.obj(["guid": Self.guid(2), "phase": .enumCase("REMOVED")]),
            Self.node(2, "ELLIPSE", parent: 1),
            Self.obj(["guid": Self.guid(2), "name": .string("Recreated")]),
        ])
        let node = try #require(Self.named(result, "Recreated"))
        #expect(result.document.pages[0].rootIDs == [node.id])
        #expect(node.kind == .ellipse && !node.isLocked)
    }

    @Test func missingComponentKeepsEmbeddedContent() throws {
        let result = try Self.build([
            Self.node(2, "INSTANCE", parent: 1, name: "Unlinked", ["symbolData": Self.obj(["symbolID": Self.guid(91)])]),
            Self.node(3, "RECTANGLE", parent: 2, name: "Content"),
        ])
        let instance = try #require(Self.named(result, "Unlinked"))
        let content = try #require(Self.named(result, "Content"))
        #expect(instance.childIDs == [content.id] && instance.componentID == nil)
        #expect(!result.notes.isEmpty)
    }

    @Test func recursiveSymbolsStopAtTheCycle() throws {
        let properties = ["symbolData": Self.obj(["symbolID": Self.guid(2)])]
        let result = try Self.build([
            Self.node(2, "SYMBOL", parent: 1),
            Self.node(3, "INSTANCE", parent: 2, properties),
            Self.node(4, "INSTANCE", parent: 2, properties),
        ])
        #expect(result.layerCount == 7)
        #expect(result.notes.contains { $0.contains("Recursive") })
    }

    @Test func nestedOverridesAreScopedToTheirInstanceAndKeepOrder() throws {
        func change(_ id: Int, _ text: String) -> KiwiValue {
            Self.obj(["guidPath": Self.obj(["guids": .array([Self.guid(id), Self.guid(90)])]),
                      "textData": Self.obj(["characters": .string(text)])])
        }
        let nested = ["symbolData": Self.obj(["symbolID": Self.guid(8)])]
        let result = try Self.build([
            Self.node(8, "SYMBOL", parent: 1),
            Self.node(9, "TEXT", parent: 8, ["overrideKey": Self.guid(90), "textData": Self.obj(["characters": .string("Base")])]),
            Self.node(2, "SYMBOL", parent: 1),
            Self.node(3, "INSTANCE", parent: 2, pos: "!", nested),
            Self.node(4, "INSTANCE", parent: 2, pos: "~", nested),
            Self.node(5, "INSTANCE", parent: 1, name: "Outer", ["symbolData": Self.obj([
                "symbolID": Self.guid(2), "symbolOverrides": .array([change(3, "old"), change(4, "B"), change(3, "A")])
            ])]),
        ])
        let outer = try #require(Self.named(result, "Outer"))
        let labels = outer.childIDs.compactMap { result.document.nodes[$0]?.childIDs.first }.compactMap { result.document.nodes[$0]?.text }
        #expect(labels == ["A", "B"])
    }

    @Test func disconnectedAnchorsAndBranchesStayEditable() {
        var net = FigGeometry.Network()
        net.vertices = [.zero, CGPoint(x: 1, y: 1), CGPoint(x: 2, y: 1), CGPoint(x: 3, y: 1)]
        let scale = CGSize(width: 2, height: 3)
        let anchors = FigGeometry.contours(net, scale: scale).contours
        #expect(anchors.count == 4 && anchors.last?.points.first?.p == CGPoint(x: 6, y: 3))
        net.segments = (1...3).map { .init(start: 0, end: $0, t1: .zero, t2: .zero) }
        let branches = FigGeometry.contours(net, scale: scale).contours
        #expect(branches.count == 3 && branches.allSatisfy { $0.points.count == 2 })
    }

    @Test func incompleteFramesAndInvalidNumbersAreRejected() throws {
        let sample = try #require(Data(base64Encoded: Self.best))
        for count in [1, 4, 5, 6, sample.count - 1] {
            #expect(throws: Zstd.DecodeError.self) { try Zstd.decompress(sample.prefix(count)) }
        }
        var reader = KiwiReader([255, 255, 255, 255, 255])
        #expect(throws: KiwiSchema.DecodeError.self) { try reader.varUInt() }
        #expect(KiwiValue.float(.nan).int == nil)
    }

    @Test func preparedImportRequiresExactContentsAndNeverOverwrites() throws {
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).design")
        defer { try? FileManager.default.removeItem(at: target) }
        let result = try Self.build([Self.node(2, "RECTANGLE", parent: 1)])
        let prepared = try PreparedImport(result, writingTo: target)
        let saved = try FileWrapper(url: target, options: [])
        #expect(prepared.matching(saved)?.documentID == result.document.documentID)
        let path = target.appendingPathComponent("document.json.lz4")
        var changed = try Data(contentsOf: path)
        changed[0] ^= 1
        try changed.write(to: path)
        #expect(try prepared.matching(FileWrapper(url: target, options: [])) == nil)
        #expect(throws: (any Error).self) { try PreparedImport(result, writingTo: target) }
        #expect(try Data(contentsOf: path) == changed)
    }
}
