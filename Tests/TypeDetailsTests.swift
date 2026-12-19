import AppKit
import Foundation
import Testing
@testable import DesignerRendering

/// Figma's "Type details": paragraph spacing and indent, lists, case, vertical alignment,
/// truncation and OpenType features — measurement, layout, export and compatibility.
struct TypeDetailsTests {
    private func textNode(_ s: String, style: TextStyle = TextStyle(), runs: [TextRun]? = nil,
                          rect: CGRect = CGRect(x: 0, y: 0, width: 100, height: 20)) -> Node {
        var n = Node(kind: .text, name: "Text", rect: rect)
        n.text = s
        n.textStyle = style
        n.fills = [Paint(.black)]
        n.textRuns = runs
        TextLayout.fit(&n)
        return n
    }

    private func svg(_ n: Node) -> String {
        var doc = DesignDocument()
        doc.insert(n, parent: nil, pageIndex: 0)
        return SVGExporter.svg(ids: [n.id], document: doc)
    }

    // MARK: Paragraph spacing and indent

    @Test func paragraphSpacingAddsHeightBetweenParagraphsOnly() {
        let plain = TextLayout.measure("one\ntwo\nthree", style: TextStyle(), width: nil)
        var s = TextStyle(); s.paragraphSpacing = 10
        let spaced = TextLayout.measure("one\ntwo\nthree", style: s, width: nil)
        // Two gaps between three paragraphs; the last paragraph's trailing space isn't counted.
        #expect(abs((spaced.height - plain.height) - 20) < 2)
        // A single paragraph is unaffected.
        let one = TextLayout.measure("one", style: s, width: nil)
        #expect(abs(one.height - TextLayout.measure("one", style: TextStyle(), width: nil).height) < 1)
    }

    @Test func paragraphIndentMovesOnlyTheFirstLine() {
        var s = TextStyle(); s.paragraphIndent = 24; s.sizing = .fixedWidth
        let n = textNode("alpha beta gamma delta epsilon zeta eta theta", style: s, rect: CGRect(x: 0, y: 0, width: 90, height: 20))
        let layout = TextLayout.layout(n)
        var firstX: CGFloat?, secondX: CGFloat?
        var index = 0, line = 0
        while index < layout.manager.numberOfGlyphs {
            var range = NSRange()
            _ = layout.manager.lineFragmentRect(forGlyphAt: index, effectiveRange: &range)
            let used = layout.manager.lineFragmentUsedRect(forGlyphAt: index, effectiveRange: nil)
            if line == 0 { firstX = used.minX } else if line == 1 { secondX = used.minX }
            line += 1
            index = NSMaxRange(range)
        }
        #expect(firstX == 24)
        #expect(secondX == 0)
        // Auto width includes the indent.
        var auto = TextStyle(); auto.paragraphIndent = 24
        let w = TextLayout.measure("abc", style: auto, width: nil).width
        #expect(w > TextLayout.measure("abc", style: TextStyle(), width: nil).width + 20)
    }

    // MARK: Lists

    @Test func numberedListsCountConsecutiveParagraphs() {
        var s = TextStyle(); s.list = .number
        let n = textNode("one\ntwo\nthree", style: s)
        let markers = TextLayout.layout(n).markers
        #expect(markers.map(\.text) == ["1.", "2.", "3."])
        // Markers hang left of the text, which starts at the list indent.
        let indent = 16 * TextLayout.listIndentEm
        #expect(markers.allSatisfy { $0.rightEdge < indent && $0.rightEdge > 0 })
        let layout = TextLayout.layout(n)
        let used = layout.manager.lineFragmentUsedRect(forGlyphAt: 0, effectiveRange: nil)
        #expect(abs(used.minX - indent) < 0.01)
        // Baselines step down line by line.
        #expect(markers[0].baseline < markers[1].baseline && markers[1].baseline < markers[2].baseline)
    }

    @Test func listKindsArePerParagraphAndNumberingRestarts() {
        // Paragraphs: number, number, bullet, plain, number.
        let text = "a\nb\nc\nd\ne"
        var runs: [TextRun] = []
        for list in [TextListKind.number, .number, .bullet, .none, .number] {
            runs.append(TextRun(length: 2, style: TextRunStyle(list: list)))
        }
        var n = textNode(text, runs: runs)
        n.textRuns = TextRuns.stored(runs, length: n.textLength)
        TextLayout.fit(&n)
        let markers = TextLayout.layout(n).markers
        #expect(markers.map(\.text) == ["1.", "2.", "\u{2022}", "1."])
        // The plain paragraph has no marker and no indent.
        let layout = TextLayout.layout(n)
        let fourth = layout.manager.lineFragmentUsedRect(forGlyphAt: layout.manager.glyphIndexForCharacter(at: 6), effectiveRange: nil)
        #expect(fourth.minX == 0)
    }

    @Test func setListAppliesToParagraphsOnly() {
        var n = textNode("one\ntwo\nthree")
        // Range of the second paragraph.
        let para = Editor.paragraphs(covering: NSRange(location: 5, length: 0), in: n.text!)!
        #expect(para == NSRange(location: 4, length: 4))
        n.setTextProp(.list(.bullet), range: para)
        #expect(n.resolvedRuns(in: NSRange(location: 0, length: 3)).allSatisfy { $0.list == .none })
        #expect(n.resolvedRuns(in: para).allSatisfy { $0.list == .bullet })
        TextLayout.fit(&n)
        #expect(TextLayout.layout(n).markers.count == 1)
        // The whole layer sets the layer-level kind and clears the per-paragraph ones.
        n.setTextProp(.list(.number))
        #expect(n.textStyle?.list == .number)
        #expect(n.textRuns == nil)
        // Clearing returns to a plain layer.
        n.setTextProp(.list(.none))
        #expect(n.textStyle?.list == nil)
        // A caret after the final newline has no paragraph to list.
        #expect(Editor.paragraphs(covering: NSRange(location: 4, length: 0), in: "abc\n") == nil)
    }

    @Test func newParagraphsInheritTheListOfTheOneBefore() {
        var n = textNode("one", runs: [TextRun(length: 3, style: TextRunStyle(list: .bullet))])
        n.replaceText(range: NSRange(location: 3, length: 0), newLength: 4, with: "one\ntwo")
        TextLayout.fit(&n)
        #expect(TextLayout.layout(n).markers.count == 2)
    }

    // MARK: Case

    @Test func caseTransformsKeepLengthAndContent() {
        #expect(TextCase.upper.apply("Hello World") == "HELLO WORLD")
        #expect(TextCase.lower.apply("Hello World") == "hello world")
        #expect(TextCase.title.apply("hello wORLD don't stop") == "Hello WORLD Don't Stop")
        #expect(TextCase.original.apply("MiXed") == "MiXed")
        // ß → SS would change the length, so it stays as written and runs keep lining up.
        let upper = TextCase.upper.apply("straße")
        #expect(upper.utf16.count == "straße".utf16.count)
        #expect(upper == "STRAßE")
    }

    @Test func caseAffectsRenderingButNotContent() {
        var s = TextStyle(); s.textCase = .upper
        let n = textNode("quiet", style: s)
        #expect(n.text == "quiet")
        #expect(TextLayout.attributed(n).string == "QUIET")
        #expect(svg(n).contains(">QUIET</tspan>"))
        // Uppercase glyphs are wider than the lowercase ones.
        #expect(n.width > textNode("quiet").width)
        // Case also reaches nodes with runs.
        var m = textNode("ab cd", style: s)
        m.setTextProp(.weight(700), range: NSRange(location: 0, length: 2))
        #expect(TextLayout.attributed(m).string == "AB CD")
    }

    // MARK: Sizing, vertical alignment, truncation

    @Test func fixedSizeKeepsBothDimensions() {
        var s = TextStyle(); s.sizing = .fixedSize
        let n = textNode("short", style: s, rect: CGRect(x: 0, y: 0, width: 120, height: 200))
        #expect(n.width == 120 && n.height == 200)
        var fw = TextStyle(); fw.sizing = .fixedWidth
        #expect(textNode("short", style: fw, rect: CGRect(x: 0, y: 0, width: 120, height: 200)).height < 40)
    }

    @Test func verticalAlignmentOffsetsTheText() {
        var s = TextStyle(); s.sizing = .fixedSize
        let box = CGRect(x: 0, y: 0, width: 200, height: 200)
        let top = textNode("line", style: s, rect: box)
        s.verticalAlign = .middle
        let middle = textNode("line", style: s, rect: box)
        s.verticalAlign = .bottom
        let bottom = textNode("line", style: s, rect: box)
        let textHeight = TextLayout.measure("line", style: s, width: 200).height
        #expect(TextLayout.layout(top).verticalOffset == 0)
        #expect(abs(TextLayout.layout(middle).verticalOffset - (200 - textHeight) / 2) < 0.01)
        #expect(abs(TextLayout.layout(bottom).verticalOffset - (200 - textHeight)) < 0.01)
        #expect(abs(TextLayout.verticalOffset(bottom) - (200 - textHeight)) < 0.01)
        // Export follows: the baseline of a bottom-aligned line sits near the bottom of the box.
        let baseline = TextLayout.styledLayout(bottom).lines[0].baseline
        #expect(baseline > 200 - textHeight && baseline <= 200)
        // Other sizing modes ignore the setting.
        s.sizing = .fixedWidth
        #expect(TextLayout.verticalOffset(textNode("line", style: s, rect: box)) == 0)
    }

    @Test func truncationWithMaxLinesEndsWithAnEllipsis() {
        let long = "one two three four five six seven eight nine ten eleven twelve"
        var s = TextStyle(); s.sizing = .fixedWidth
        let free = textNode(long, style: s, rect: CGRect(x: 0, y: 0, width: 90, height: 20))
        s.truncate = true; s.maxLines = 2
        let cut = textNode(long, style: s, rect: CGRect(x: 0, y: 0, width: 90, height: 20))
        let layout = TextLayout.layout(cut)
        let lines = TextLayout.styledLayout(cut).lines
        #expect(lines.count == 2)
        #expect(lines.last?.segments.last?.text.hasSuffix("\u{2026}") == true)
        #expect(lines.first?.segments.last?.text.hasSuffix("\u{2026}") == false)
        #expect(cut.height < free.height)
        #expect(layout.manager.truncatedGlyphRange(inLineFragmentForGlyphAt: layout.manager.glyphIndexForCharacter(at: 0)).location == NSNotFound)
        #expect(svg(cut).contains("\u{2026}</tspan>"))
        // Text that fits is left alone.
        s.maxLines = 20
        #expect(TextLayout.styledLayout(textNode("short", style: s)).lines.count == 1)
        #expect(!svg(textNode("short", style: s)).contains("\u{2026}"))
    }

    @Test func fixedSizeTruncatesAtTheBoxHeight() {
        let long = "one two three four five six seven eight nine ten eleven twelve"
        var s = TextStyle(); s.sizing = .fixedSize; s.truncate = true
        let n = textNode(long, style: s, rect: CGRect(x: 0, y: 0, width: 90, height: 40))
        let lines = TextLayout.styledLayout(n).lines
        #expect(lines.count >= 1 && lines.count < 6)
        #expect(lines.last?.segments.last?.text.hasSuffix("\u{2026}") == true)
        #expect(n.height == 40)
    }

    // MARK: OpenType

    @Test func openTypeFeaturesReachTheFontOnlyWhenSupported() {
        let style = TextStyle()
        let supported = TextLayout.supportedFeatures(for: style)
        // The system font offers at least the basic figure and ligature controls.
        #expect(supported.contains(.ligatures) || supported.contains(.tabularNumbers) || supported.contains(.smallCaps))
        var on = OpenTypeFeatures()
        on.numbers = .tabular; on.figures = .oldstyle; on.ligatures = false
        on.slashedZero = true; on.fractions = true; on.smallCaps = true
        var s = style
        s.openType = on
        let font = TextLayout.font(s)
        let settings = font.fontDescriptor.fontAttributes[.featureSettings] as? [[NSFontDescriptor.FeatureKey: Int]] ?? []
        let applied = Set(settings.compactMap { entry -> TextLayout.Feature? in
            guard let t = entry[.typeIdentifier], let sel = entry[.selectorIdentifier] else { return nil }
            return TextLayout.Feature.allCases.first { $0.aat.type == t && ($0.aat.selector == sel || ($0 == .ligatures && sel == 3)) }
        })
        // Every applied setting is one the font supports, and every supported one that was requested is applied.
        #expect(applied.isSubset(of: supported))
        let requested: Set<TextLayout.Feature> = [.tabularNumbers, .oldstyleFigures, .ligatures, .slashedZero, .fractions, .smallCaps]
        #expect(applied == requested.intersection(supported))
        // The attributed string carries that font.
        var n = textNode("0123", style: s)
        n.fills = [Paint(.black)]
        let attr = TextLayout.attributed(n)
        let used = attr.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        #expect(used?.fontDescriptor.fontAttributes[.featureSettings] != nil || supported.isEmpty)
    }

    @Test func openTypeSettingsExportToSVG() {
        var s = TextStyle()
        s.openType = OpenTypeFeatures(numbers: .tabular, ligatures: false, smallCaps: true)
        let out = svg(textNode("12:30", style: s))
        #expect(out.contains("font-feature-settings:'tnum' 1, 'liga' 0, 'clig' 0, 'smcp' 1"))
        #expect(!svg(textNode("12:30")).contains("font-feature-settings"))
    }

    @Test func featuresChangeMeasurementWhenTheFontDrawsThemDifferently() {
        let supported = TextLayout.supportedFeatures(for: TextStyle())
        guard supported.contains(.tabularNumbers), supported.contains(.proportionalNumbers) else { return }
        var tab = TextStyle(); tab.openType = OpenTypeFeatures(numbers: .tabular)
        var prop = TextStyle(); prop.openType = OpenTypeFeatures(numbers: .proportional)
        // Tabular figures give "1111" and "0000" the same advance; proportional ones don't.
        let a = TextLayout.measure("1111", style: tab, width: nil).width
        let b = TextLayout.measure("0000", style: tab, width: nil).width
        #expect(abs(a - b) < 0.5)
        #expect(TextLayout.measure("1111", style: prop, width: nil).width < TextLayout.measure("0000", style: prop, width: nil).width)
    }

    // MARK: Export

    @Test func svgWritesListMarkersAndIndentedLines() {
        var s = TextStyle(); s.list = .bullet
        let out = svg(textNode("one\ntwo", style: s))
        #expect(out.components(separatedBy: "\u{2022}</tspan>").count == 3)
        #expect(out.contains("text-anchor=\"end\""))
        // Text lines start at the list indent rather than at zero.
        #expect(out.contains("<tspan x=\"24\""))
        var n = TextStyle(); n.list = .number
        let numbered = svg(textNode("a\nb", style: n))
        #expect(numbered.contains(">1.</tspan>") && numbered.contains(">2.</tspan>"))
    }

    @Test func listsAndCaseRenderToPixels() {
        var s = TextStyle(); s.list = .bullet; s.fontSize = 24
        let n = textNode("item", style: s)
        var doc = DesignDocument()
        doc.insert(n, parent: nil, pageIndex: 0)
        let size = 80
        let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
        ctx.translateBy(x: 0, y: CGFloat(size))
        ctx.scaleBy(x: 1, y: -1)
        Renderer(document: doc, shadowScale: 1).draw(n.id, in: ctx)
        let px = ctx.data!.assumingMemoryBound(to: UInt8.self)
        // Ink in the marker column (left of the list indent) proves the bullet was drawn.
        var ink = 0
        for y in 0..<size { for x in 0..<Int(24 * TextLayout.listIndentEm) where px[y * ctx.bytesPerRow + x * 4] < 128 { ink += 1 } }
        #expect(ink > 5)
    }

    // MARK: Scale, styles, compatibility

    @Test func uniformScaleScalesParagraphSpacingAndIndent() {
        var s = TextStyle(); s.paragraphSpacing = 6; s.paragraphIndent = 10
        let n = textNode("a\nb", style: s)
        var doc = DesignDocument()
        doc.insert(n, parent: nil, pageIndex: 0)
        Editor.scaleUniform([n.id], by: 2, about: .zero, in: &doc)
        #expect(doc.nodes[n.id]?.textStyle?.paragraphSpacing == 12)
        #expect(doc.nodes[n.id]?.textStyle?.paragraphIndent == 20)
        // Optional values stay optional.
        let plain = textNode("a")
        var doc2 = DesignDocument()
        doc2.insert(plain, parent: nil, pageIndex: 0)
        Editor.scaleUniform([plain.id], by: 2, about: .zero, in: &doc2)
        #expect(doc2.nodes[plain.id]?.textStyle?.paragraphSpacing == nil)
    }

    @Test func sharedTextStylesCarrySpacingAndCaseButNotLists() {
        var s = TextStyle(); s.paragraphSpacing = 8; s.textCase = .upper; s.list = .bullet; s.paragraphIndent = 12
        let style = TypeStyle(name: "Body", from: s)
        #expect(style.paragraphSpacing == 8 && style.textCase == .upper)
        var target = TextStyle()
        target.list = .number
        let applied = style.applied(to: target)
        #expect(applied.paragraphSpacing == 8 && applied.textCase == .upper)
        #expect(applied.list == .number)  // the layer keeps its own list
        #expect(style.matches(applied))
        // Round trip, and older saved styles decode.
        #expect(try! JSONDecoder().decode(TypeStyle.self, from: JSONEncoder().encode(style)) == style)
        let legacy = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"Old","fontFamily":"System","fontSize":16,"weight":400,"lineHeight":0,"letterSpacing":0}"#
        let old = try! JSONDecoder().decode(TypeStyle.self, from: Data(legacy.utf8))
        #expect(old.paragraphSpacing == nil && old.textCase == nil)
    }

    @Test func olderDocumentsDecodeWithoutTypeDetails() throws {
        let legacy = #"{"fontFamily":"System","fontSize":16,"weight":400,"italic":false,"align":"left","lineHeight":0,"letterSpacing":0,"sizing":"fixedWidth","underline":false,"strikethrough":true}"#
        let style = try JSONDecoder().decode(TextStyle.self, from: Data(legacy.utf8))
        #expect(style.sizing == .fixedWidth)
        #expect(style.paragraphSpacing == nil && style.paragraphIndent == nil && style.textCase == nil)
        #expect(style.list == nil && style.verticalAlign == nil && style.truncate == nil && style.maxLines == nil && style.openType == nil)
        #expect(!style.usesTypeDetails)
        let run = try JSONDecoder().decode(TextRunStyle.self, from: Data(#"{"weight":700}"#.utf8))
        #expect(run.list == nil)
        // New values round-trip.
        var s = style
        s.sizing = .fixedSize; s.textCase = .title; s.list = .number; s.verticalAlign = .bottom
        s.truncate = true; s.maxLines = 3; s.paragraphSpacing = 4
        s.openType = OpenTypeFeatures(numbers: .tabular, figures: .lining, ligatures: false, slashedZero: true, fractions: true, smallCaps: true)
        #expect(try JSONDecoder().decode(TextStyle.self, from: JSONEncoder().encode(s)) == s)
    }

    @Test func fixedSizeStaysFixedInAutoLayoutAndNoOpsStayInert() {
        // Plain text keeps using the default (non-TextKit) path and its measurement.
        let plain = textNode("Plain text")
        #expect(!plain.needsLineLayout)
        var boxed = TextStyle(); boxed.sizing = .fixedSize
        #expect(textNode("Plain text", style: boxed).needsLineLayout)
        #expect(TextSizing.fixedSize.wraps && TextSizing.fixedWidth.wraps && !TextSizing.autoWidth.wraps)
    }
}
