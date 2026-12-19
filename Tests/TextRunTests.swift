import AppKit
import Foundation
import Testing
@testable import DesignerRendering

/// Mixed styling inside one text layer: run algebra, edits, measurement, export and scaling.
struct TextRunTests {
    private func bold() -> TextRunStyle { TextRunStyle(weight: 700) }

    private func textNode(_ s: String, runs: [TextRun]? = nil, style: TextStyle = TextStyle()) -> Node {
        var n = Node(kind: .text, name: "Text", rect: CGRect(x: 0, y: 0, width: 100, height: 20))
        n.text = s
        n.textStyle = style
        n.fills = [Paint(.black)]
        n.textRuns = runs
        TextLayout.fit(&n)
        return n
    }

    // MARK: Run algebra

    @Test func normalizeMergesPadsAndTrims() {
        let runs = [TextRun(length: 2, style: bold()), TextRun(length: 0), TextRun(length: 3, style: bold()), TextRun(length: 50)]
        #expect(TextRuns.normalized(runs, length: 8) == [TextRun(length: 5, style: bold()), TextRun(length: 3)])
        // Too short: the tail inherits the last run. Too long: trimmed.
        #expect(TextRuns.normalized([TextRun(length: 2, style: bold())], length: 5) == [TextRun(length: 5, style: bold())])
        #expect(TextRuns.normalized(runs, length: 1) == [TextRun(length: 1, style: bold())])
        #expect(TextRuns.normalized(runs, length: 0).isEmpty)
        #expect(TextRuns.stored([TextRun(length: 4)], length: 4) == nil)
    }

    @Test func applySplitsRunsAndMergesNeighbours() {
        let r1 = TextRuns.apply(nil, length: 10, range: NSRange(location: 2, length: 3)) { $0.weight = 700 }
        #expect(r1 == [TextRun(length: 2), TextRun(length: 3, style: bold()), TextRun(length: 5)])
        // Extending the bold stretch merges with the existing one.
        let r2 = TextRuns.apply(r1, length: 10, range: NSRange(location: 5, length: 2)) { $0.weight = 700 }
        #expect(r2 == [TextRun(length: 2), TextRun(length: 5, style: bold()), TextRun(length: 3)])
        // Clearing it again collapses everything back to one empty run.
        let r3 = TextRuns.apply(r2, length: 10, range: NSRange(location: 2, length: 5)) { $0.weight = nil }
        #expect(r3 == [TextRun(length: 10)])
    }

    @Test func insertionInheritsStyleBeforeTheCaret() {
        let runs = [TextRun(length: 3, style: bold()), TextRun(length: 3)]
        // Typing inside and at the end of the bold stretch stays bold.
        #expect(TextRuns.replace(runs, oldLength: 6, range: NSRange(location: 3, length: 0), newLength: 2)
                == [TextRun(length: 5, style: bold()), TextRun(length: 3)])
        // Typing at the very start takes the first run's style.
        #expect(TextRuns.replace(runs, oldLength: 6, range: NSRange(location: 0, length: 0), newLength: 1)
                == [TextRun(length: 4, style: bold()), TextRun(length: 3)])
        // Typing after the plain stretch stays plain.
        #expect(TextRuns.replace(runs, oldLength: 6, range: NSRange(location: 6, length: 0), newLength: 2)
                == [TextRun(length: 3, style: bold()), TextRun(length: 5)])
    }

    @Test func deletionShrinksAndOverwriteKeepsReplacedStyle() {
        let runs = [TextRun(length: 3, style: bold()), TextRun(length: 3), TextRun(length: 2, style: bold())]
        // Deleting the plain middle merges the bold runs.
        #expect(TextRuns.replace(runs, oldLength: 8, range: NSRange(location: 3, length: 3), newLength: 0)
                == [TextRun(length: 5, style: bold())])
        // Deleting across a boundary trims both sides.
        #expect(TextRuns.replace(runs, oldLength: 8, range: NSRange(location: 2, length: 2), newLength: 0)
                == [TextRun(length: 2, style: bold()), TextRun(length: 2), TextRun(length: 2, style: bold())])
        // Typing over a selection takes the style of its first character.
        #expect(TextRuns.replace(runs, oldLength: 8, range: NSRange(location: 1, length: 4), newLength: 1)
                == [TextRun(length: 2, style: bold()), TextRun(length: 1), TextRun(length: 2, style: bold())])
    }

    @Test func diffFindsTheMinimalEdit() {
        let d = TextRuns.diff("hello world", "hello brave world")
        #expect(d.range == NSRange(location: 6, length: 0) && d.newLength == 6)
        let e = TextRuns.diff("abc", "")
        #expect(e.range == NSRange(location: 0, length: 3) && e.newLength == 0)
    }

    // MARK: Node-level edits

    @Test func rangeEditCreatesRunsAndWholeLayerClearsThem() {
        var n = textNode("Hello world")
        n.setTextProp(.weight(700), range: NSRange(location: 0, length: 5))
        n.setTextProp(.color(RGBA(1, 0, 0)), range: NSRange(location: 6, length: 5))
        #expect(n.textRuns == [TextRun(length: 5, style: bold()), TextRun(length: 1),
                               TextRun(length: 5, style: TextRunStyle(color: RGBA(1, 0, 0)))])
        #expect(n.textStyle?.weight == 400)

        // Whole-layer weight wipes the conflicting weight run but keeps the colour.
        n.setTextProp(.weight(300))
        #expect(n.textStyle?.weight == 300)
        #expect(n.textRuns == [TextRun(length: 6), TextRun(length: 5, style: TextRunStyle(color: RGBA(1, 0, 0)))])
        // A range spanning everything is a whole-layer edit too.
        n.setTextProp(.color(RGBA(0, 0, 1)), range: NSRange(location: 0, length: 11))
        #expect(n.textRuns == nil)
        #expect(n.fills[0].color == RGBA(0, 0, 1))
    }

    @Test func runsEqualToDefaultsAreDropped() {
        var n = textNode("abcd")
        n.setTextProp(.weight(700), range: NSRange(location: 0, length: 2))
        n.setTextProp(.weight(400), range: NSRange(location: 0, length: 2))
        #expect(n.textRuns == nil)
    }

    @Test func resolvedRunsReportMixedValues() {
        var n = textNode("abcdef")
        n.setTextProp(.size(40), range: NSRange(location: 3, length: 3))
        let all = n.resolvedRuns(in: nil)
        #expect(Set(all.map(\.fontSize)) == [16, 40])
        #expect(Set(n.resolvedRuns(in: NSRange(location: 0, length: 3)).map(\.fontSize)) == [16])
        #expect(Set(n.resolvedRuns(in: NSRange(location: 2, length: 2)).map(\.fontSize)) == [16, 40])
        // A caret reads the character before it.
        #expect(n.resolvedRuns(in: NSRange(location: 4, length: 0)).map(\.fontSize) == [40])
    }

    @Test func typingKeepsRunsInStep() {
        var n = textNode("abcd")
        n.setTextProp(.weight(700), range: NSRange(location: 0, length: 2))
        n.replaceText(range: NSRange(location: 2, length: 0), newLength: 3, with: "abXYZcd")
        #expect(n.textRuns == [TextRun(length: 5, style: bold()), TextRun(length: 2)] || n.textRuns == [TextRun(length: 2, style: bold()), TextRun(length: 5)])
        #expect(n.textRuns?.reduce(0) { $0 + $1.length } == 7)
        n.replaceText(range: NSRange(location: 0, length: 7), newLength: 0, with: "")
        #expect(n.textRuns == nil)
    }

    @Test func toggleTurnsOffOnlyWhenEverythingHasIt() {
        var n = textNode("abcd")
        n.setTextProp(.weight(700), range: NSRange(location: 0, length: 2))
        if case .weight(let w) = TextToggle.bold.prop(over: n.resolvedRuns(in: nil)) { #expect(w == 700) } else { Issue.record("expected weight") }
        if case .weight(let w) = TextToggle.bold.prop(over: n.resolvedRuns(in: NSRange(location: 0, length: 2))) { #expect(w == 400) } else { Issue.record("expected weight") }
    }

    // MARK: Measurement and rendering

    @Test func runsChangeMeasuredSize() {
        let plain = textNode("Hello world")
        var mixed = plain
        mixed.setTextProp(.size(48), range: NSRange(location: 0, length: 5))
        TextLayout.fit(&mixed)
        #expect(mixed.width > plain.width + 40)
        #expect(mixed.height > plain.height + 20)
        // Mixed sizes still measure to the same thing the layout lays out.
        let again = TextLayout.measure(mixed.text ?? "", style: mixed.textStyle!, runs: mixed.textRuns, width: nil)
        #expect(again.width == mixed.width && again.height == mixed.height)
    }

    @Test func autoLayoutHugsMixedText() {
        var doc = DesignDocument()
        var frame = Node(kind: .frame, name: "Row", rect: CGRect(x: 0, y: 0, width: 10, height: 10))
        frame.autoLayout = AutoLayout()
        frame.autoLayout?.direction = .horizontal
        frame.layoutSizing = LayoutSizing(horizontal: .hug, vertical: .hug)
        doc.insert(frame, parent: nil, pageIndex: 0)
        var t = textNode("Hello world")
        t.setTextProp(.size(48), range: NSRange(location: 0, length: 5))
        TextLayout.fit(&t)
        doc.insert(t, parent: frame.id, pageIndex: 0)
        AutoLayoutEngine.solve(&doc, ids: nil)
        let laid = doc.nodes[t.id]!, f = doc.nodes[frame.id]!
        #expect(abs(laid.width - t.width) < 1 && abs(laid.height - t.height) < 1)
        #expect(f.width >= t.width && f.height >= t.height)
    }

    @Test func attributedStringCarriesRunAttributes() throws {
        var n = textNode("ab")
        n.setTextProp(.size(40), range: NSRange(location: 1, length: 1))
        n.setTextProp(.color(RGBA(1, 0, 0)), range: NSRange(location: 1, length: 1))
        n.setTextProp(.underline(true), range: NSRange(location: 1, length: 1))
        n.setTextProp(.strikethrough(true), range: NSRange(location: 1, length: 1))
        let a = TextLayout.attributed(n)
        let f0 = try #require(a.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        let f1 = try #require(a.attribute(.font, at: 1, effectiveRange: nil) as? NSFont)
        #expect(f0.pointSize == 16 && f1.pointSize == 40)
        #expect(a.attribute(.underlineStyle, at: 0, effectiveRange: nil) == nil)
        #expect(a.attribute(.underlineStyle, at: 1, effectiveRange: nil) != nil)
        #expect(a.attribute(.strikethroughStyle, at: 1, effectiveRange: nil) != nil)
        let c = try #require(a.attribute(.foregroundColor, at: 1, effectiveRange: nil) as? NSColor)
        #expect(abs(c.redComponent - 1) < 0.01 && c.greenComponent < 0.01)
    }

    @Test func lineHeightSharesOneBaselineAcrossSizes() throws {
        var style = TextStyle(); style.lineHeight = 1.5
        var n = textNode("Hi there", style: style)
        n.setTextProp(.size(40), range: NSRange(location: 0, length: 2))
        TextLayout.fit(&n)
        let lines = TextLayout.styledLines(n)
        #expect(lines.count == 1)
        let height = TextLayout.measure("Hi there", style: style, runs: n.textRuns, width: nil).height
        #expect(height == 60) // 1.5 × the largest size on the line
    }

    @Test func rendersColoredRun() throws {
        _ = NSApplication.shared
        var n = textNode("MM", style: TextStyle(fontSize: 60, weight: 800))
        n.setTextProp(.color(RGBA(1, 0, 0)), range: NSRange(location: 1, length: 1))
        var doc = DesignDocument()
        doc.insert(n, parent: nil, pageIndex: 0)
        let svg = SVGExporter.svg(ids: [n.id], document: doc)
        #expect(svg.contains("fill=\"#ff0000\""))
    }

    // MARK: Export

    @Test func svgWritesTspansPerRun() {
        var n = textNode("Hello world")
        n.setTextProp(.weight(700), range: NSRange(location: 0, length: 5))
        n.setTextProp(.color(RGBA(1, 0, 0)), range: NSRange(location: 6, length: 5))
        n.setTextProp(.underline(true), range: NSRange(location: 6, length: 5))
        n.setTextProp(.size(30), range: NSRange(location: 6, length: 5))
        TextLayout.fit(&n)
        var doc = DesignDocument()
        doc.insert(n, parent: nil, pageIndex: 0)
        let svg = SVGExporter.svg(ids: [n.id], document: doc)
        #expect(svg.contains("<tspan font-weight=\"700\">Hello</tspan>"))
        #expect(svg.contains("font-size=\"30\""))
        #expect(svg.contains("fill=\"#ff0000\""))
        #expect(svg.contains("text-decoration=\"underline\""))
        // The text itself keeps its default style and carries no decoration of its own.
        let open = svg.range(of: "<text")!
        let head = svg[open.lowerBound...].prefix(while: { $0 != ">" })
        #expect(head.contains("font-weight=\"400\"") && !head.contains("text-decoration"))
        // Plain text still writes the simple form.
        let plain = textNode("Plain")
        var doc2 = DesignDocument()
        doc2.insert(plain, parent: nil, pageIndex: 0)
        let svg2 = SVGExporter.svg(ids: [plain.id], document: doc2)
        #expect(svg2.contains(">Plain</tspan>") && !svg2.contains("<tspan>"))
    }

    @Test func svgStrikethroughOnWholeLayer() {
        var style = TextStyle(); style.strikethrough = true
        let n = textNode("Gone", style: style)
        var doc = DesignDocument()
        doc.insert(n, parent: nil, pageIndex: 0)
        #expect(SVGExporter.svg(ids: [n.id], document: doc).contains("text-decoration=\"line-through\""))
    }

    // MARK: Scale and compatibility

    @Test func uniformScaleScalesRuns() {
        var n = textNode("Hello world")
        n.setTextProp(.size(40), range: NSRange(location: 0, length: 5))
        n.setTextProp(.letterSpacing(2), range: NSRange(location: 0, length: 5))
        var doc = DesignDocument()
        doc.insert(n, parent: nil, pageIndex: 0)
        Editor.scaleUniform([n.id], by: 2, about: .zero, in: &doc)
        let s = doc.nodes[n.id]!
        #expect(s.textStyle?.fontSize == 32)
        #expect(s.textRuns?.first?.style.fontSize == 80)
        #expect(s.textRuns?.first?.style.letterSpacing == 4)
        #expect(s.width > n.width * 1.8)
    }

    @Test func olderDocumentsDecodeWithoutRuns() throws {
        let legacy = #"{"fontFamily":"System","fontSize":16,"weight":400,"italic":false,"align":"left","lineHeight":0,"letterSpacing":0,"sizing":"autoWidth","underline":false}"#
        let style = try JSONDecoder().decode(TextStyle.self, from: Data(legacy.utf8))
        #expect(style.strikethrough == nil)

        let n = textNode("Plain")
        let json = try JSONEncoder().encode(n)
        #expect(!String(decoding: json, as: UTF8.self).contains("textRuns"))
        #expect(try JSONDecoder().decode(Node.self, from: json).textRuns == nil)
    }

    @Test func runsRoundTripThroughJSON() throws {
        var n = textNode("Hello world")
        n.setTextProp(.color(RGBA(0, 1, 0)), range: NSRange(location: 0, length: 5))
        n.setTextProp(.family("Helvetica"), range: NSRange(location: 2, length: 2))
        let back = try JSONDecoder().decode(Node.self, from: JSONEncoder().encode(n))
        #expect(back == n)
        #expect(back.textRuns?.count == 4)
    }
}

@Suite struct TextRunStyleLinkTests {
    @Test func textStyleClearsCoveredRunOverrides() {
        var n = Node(kind: .text, name: "T", rect: CGRect(x: 0, y: 0, width: 100, height: 20))
        n.text = "Hello world"
        n.textRuns = TextRuns.apply(nil, length: n.textLength, range: NSRange(location: 0, length: 5)) {
            $0.fontSize = 30; $0.weight = 700; $0.color = RGBA(1, 0, 0)
        }
        n.clearRunsCoveredByTextStyle()
        let runs = n.textRuns ?? []
        #expect(runs.allSatisfy { $0.style.fontSize == nil && $0.style.weight == nil })
        #expect(runs.contains { $0.style.color == RGBA(1, 0, 0) })
    }
}
