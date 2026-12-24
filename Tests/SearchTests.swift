import AppKit
import Foundation
import Testing
@testable import DesignerRendering

/// Layer search, find & replace and batch rename.
@MainActor
struct SearchTests {
    struct Scene {
        let editor: Editor
        let page1: UUID, page2: UUID
        let card: UUID, title: UUID, body: UUID, rect: UUID, group: UUID, other: UUID

        init() {
            var doc = DesignDocument()
            var f = Node(kind: .frame, name: "Card", rect: CGRect(x: 0, y: 0, width: 300, height: 200))
            f.fills = [Paint(.white)]
            var t = Node(kind: .text, name: "Title", rect: CGRect(x: 10, y: 10, width: 100, height: 20))
            t.text = "Hello world, hello"; t.textStyle = TextStyle(); t.fills = [Paint(.black)]
            var b = Node(kind: .text, name: "Body", rect: CGRect(x: 10, y: 40, width: 100, height: 20))
            b.text = "Nothing here"; b.textStyle = TextStyle(); b.fills = [Paint(.black)]
            let r = Node(kind: .rectangle, name: "Hello Button", rect: CGRect(x: 10, y: 80, width: 50, height: 30))
            let g = Node(kind: .group, name: "Icons", rect: CGRect(x: 100, y: 80, width: 40, height: 40))
            doc.insert(f, parent: nil, pageIndex: 0)
            doc.insert(t, parent: f.id, pageIndex: 0)
            doc.insert(b, parent: f.id, pageIndex: 0)
            doc.insert(r, parent: f.id, pageIndex: 0)
            doc.insert(g, parent: f.id, pageIndex: 0)
            doc.pages.append(Page(name: "Second"))
            var o = Node(kind: .text, name: "Elsewhere", rect: CGRect(x: 0, y: 0, width: 100, height: 20))
            o.text = "HELLO again"; o.textStyle = TextStyle(); o.fills = [Paint(.black)]
            doc.insert(o, parent: nil, pageIndex: 1)
            page1 = doc.pages[0].id; page2 = doc.pages[1].id
            card = f.id; title = t.id; body = b.id; rect = r.id; group = g.id; other = o.id
            editor = Editor(document: doc)
        }
        var doc: DesignDocument { editor.document }
    }

    // MARK: Layer search

    @Test func searchMatchesNamesAndTextCaseInsensitively() {
        let s = Scene()
        let r = LayerSearch.run(LayerFilter(query: "hello"), in: s.doc, currentPage: s.page1)
        // The rectangle by name, the title by its text; the other page is excluded.
        #expect(Set(r.hits.map(\.id)) == [s.rect, s.title])
        #expect(r.hits.first { $0.id == s.title }?.snippet?.contains("Hello") == true)
        #expect(r.hits.first { $0.id == s.rect }?.snippet == nil)
        #expect(r.hits.first { $0.id == s.rect }?.trail == ["Card"])
        // Name matches don't need exact case.
        #expect(LayerSearch.run(LayerFilter(query: "ICONS"), in: s.doc, currentPage: s.page1).hits.map(\.id) == [s.group])
        #expect(LayerSearch.run(LayerFilter(query: "zzz"), in: s.doc, currentPage: s.page1).total == 0)
    }

    @Test func searchAcrossPagesPrefixesPageName() {
        let s = Scene()
        let r = LayerSearch.run(LayerFilter(query: "hello", allPages: true), in: s.doc, currentPage: s.page1)
        #expect(Set(r.hits.map(\.id)) == [s.rect, s.title, s.other])
        let hit = r.hits.first { $0.id == s.other }!
        #expect(hit.pageID == s.page2 && hit.trail == ["Second"])
        #expect(r.hits.first { $0.id == s.rect }?.trail == ["First", "Card"] || r.hits.first { $0.id == s.rect }?.trail.last == "Card")
    }

    @Test func typeFiltersNarrowAndCombine() {
        let s = Scene()
        func ids(_ types: Set<LayerTypeFilter>, query: String = "") -> Set<UUID> {
            Set(LayerSearch.run(LayerFilter(query: query, types: types), in: s.doc, currentPage: s.page1).hits.map(\.id))
        }
        #expect(ids([.text]) == [s.title, s.body])
        #expect(ids([.shapes]) == [s.rect])
        #expect(ids([.groups]) == [s.group])
        #expect(ids([.frames]) == [s.card])
        #expect(ids([.text, .groups]) == [s.title, s.body, s.group])
        #expect(ids([.text], query: "hello") == [s.title])
        #expect(ids([.vectors]).isEmpty && ids([.images]).isEmpty)
    }

    @Test func componentsAndInstancesAreDistinctTypes() {
        let s = Scene()
        s.editor.selection = [s.card]
        s.editor.createComponent()
        let main = s.editor.selection.first!
        s.editor.insertInstance(of: main)
        let instance = s.editor.selection.first!
        func ids(_ t: LayerTypeFilter) -> Set<UUID> {
            Set(LayerSearch.run(LayerFilter(types: [t]), in: s.editor.document, currentPage: s.page1).hits.map(\.id))
        }
        #expect(ids(.components) == [main])
        #expect(ids(.instances) == [instance])
        #expect(!ids(.frames).contains(main) && !ids(.frames).contains(instance))
    }

    @Test func searchStaysFastWithTenThousandLayers() {
        var doc = DesignDocument()
        let frame = Node(kind: .frame, name: "Root", rect: CGRect(x: 0, y: 0, width: 100, height: 100))
        doc.insert(frame, parent: nil, pageIndex: 0)
        for i in 0..<10_000 {
            var n = Node(kind: .text, name: "Layer \(i)", rect: CGRect(x: 0, y: 0, width: 10, height: 10))
            n.text = "Some text number \(i)"
            doc.insert(n, parent: frame.id, pageIndex: 0)
        }
        let start = Date()
        let r = LayerSearch.run(LayerFilter(query: "number 99"), in: doc, currentPage: doc.pages[0].id)
        let elapsed = Date().timeIntervalSince(start)
        #expect(r.total == 111)  // 99, 990–999, 9900–9999
        #expect(elapsed < 1.0)
        // The result list is capped, the total isn't.
        let all = LayerSearch.run(LayerFilter(query: "layer"), in: doc, currentPage: doc.pages[0].id)
        #expect(all.total == 10_000 && all.hits.count == LayerSearch.resultLimit)
    }

    @Test func revealSwitchesPageAndSelects() {
        let s = Scene()
        s.editor.revealLayer(s.other)
        #expect(s.editor.currentPageID == s.page2)
        #expect(s.editor.selection == [s.other])
    }

    // MARK: Find

    @Test func rangesHonourCaseAndWholeWord() {
        func r(_ find: String, _ text: String, case c: Bool = false, word: Bool = false) -> [NSRange] {
            FindReplace.ranges(of: find, in: text, FindOptions(matchCase: c, wholeWord: word))
        }
        #expect(r("hello", "Hello hello HELLO").count == 3)
        #expect(r("hello", "Hello hello HELLO", case: true).count == 1)
        #expect(r("cat", "cat concat cat.", word: true) == [NSRange(location: 0, length: 3), NSRange(location: 11, length: 3)])
        #expect(r("aa", "aaaa").count == 2)  // non-overlapping
        #expect(r("", "abc").isEmpty)
    }

    @Test func matchesCoverPageOrAllPages() {
        let s = Scene()
        let page = FindReplace.matches(of: "hello", in: s.doc, currentPage: s.page1, FindOptions())
        #expect(page.map(\.nodeID) == [s.title, s.title])
        #expect(page.map(\.range.location) == [0, 13])
        let all = FindReplace.matches(of: "hello", in: s.doc, currentPage: s.page1, FindOptions(allPages: true))
        #expect(all.count == 3 && all.last?.nodeID == s.other)
    }

    @Test func nextAndPreviousWrapAndSelect() {
        let s = Scene()
        s.editor.search.find = "hello"
        s.editor.search.options.allPages = true
        s.editor.findNext()
        #expect(s.editor.search.current == 0 && s.editor.selection == [s.title])
        s.editor.findNext(); s.editor.findNext()
        #expect(s.editor.search.current == 2 && s.editor.currentPageID == s.page2 && s.editor.selection == [s.other])
        s.editor.findNext()  // wraps
        #expect(s.editor.search.current == 0 && s.editor.currentPageID == s.page1)
        s.editor.findPrevious()
        #expect(s.editor.search.current == 2)
    }

    // MARK: Replace

    @Test func replaceAllIsOneUndoStep() {
        let s = Scene()
        let um = UndoManager()
        s.editor.undoManager = um
        um.groupsByEvent = false
        s.editor.search.find = "hello"
        s.editor.search.replacement = "Bye"
        s.editor.search.options.allPages = true
        um.beginUndoGrouping()
        #expect(s.editor.replaceAll() == 3)
        um.endUndoGrouping()
        #expect(s.doc.nodes[s.title]?.text == "Bye world, Bye")
        #expect(s.doc.nodes[s.other]?.text == "Bye again")
        um.undo()
        #expect(s.doc.nodes[s.title]?.text == "Hello world, hello")
        #expect(s.doc.nodes[s.other]?.text == "HELLO again")
        #expect(!um.canUndo)
    }

    @Test func replaceCurrentMovesToTheNextMatch() {
        let s = Scene()
        s.editor.search.find = "hello"
        s.editor.search.replacement = "hi there"
        s.editor.findNext()
        s.editor.replaceCurrent()
        #expect(s.doc.nodes[s.title]?.text == "hi there world, hello")
        // The remaining occurrence is the current one now.
        #expect(s.editor.search.matches.count == 1)
        #expect(s.editor.search.current == 0)
        s.editor.replaceCurrent()
        #expect(s.doc.nodes[s.title]?.text == "hi there world, hi there")
        #expect(s.editor.search.matches.isEmpty)
    }

    @Test func replacePreservesRunsAndAdjustsOffsets() {
        let s = Scene()
        // "Hello world, hello": bold "world".
        s.editor.update([s.title], key: "", name: "Bold") {
            $0.textRuns = TextRuns.apply(nil, length: $0.textLength, range: NSRange(location: 6, length: 5)) { $0.weight = 700 }
        }
        s.editor.search.find = "hello"
        s.editor.search.replacement = "Greetings"
        #expect(s.editor.replaceAll() == 2)
        let n = s.doc.nodes[s.title]!
        #expect(n.text == "Greetings world, Greetings")
        // "world" moved from 6 to 10 and is still the only bold stretch.
        let runs = TextRuns.normalized(n.textRuns, length: n.textLength)
        #expect(runs.reduce(0) { $0 + $1.length } == n.textLength)
        var start = 0
        var bold: [NSRange] = []
        for run in runs { if run.style.weight == 700 { bold.append(NSRange(location: start, length: run.length)) }; start += run.length }
        #expect(bold == [NSRange(location: 10, length: 5)])
        #expect((n.text! as NSString).substring(with: bold[0]) == "world")
    }

    @Test func replaceRecordsInstanceOverridesAndMainPropagates() {
        let s = Scene()
        s.editor.selection = [s.card]
        s.editor.createComponent()
        let main = s.editor.selection.first!
        s.editor.insertInstance(of: main)
        let root = s.editor.selection.first!
        let titleCopy = s.editor.document.nodes[root]!.childIDs.first { s.editor.document.nodes[$0]?.sourceID == s.title }!
        let bodyCopy = s.editor.document.nodes[root]!.childIDs.first { s.editor.document.nodes[$0]?.sourceID == s.body }!

        // Override the instance's body text so it no longer follows the main.
        s.editor.update([bodyCopy], key: "", name: "Edit") { $0.text = "Custom hello" }
        #expect(s.editor.document.nodes[bodyCopy]?.hasOverride(.characters) == true)

        s.editor.search.find = "hello"
        s.editor.search.replacement = "Howdy"
        s.editor.search.options.allPages = true
        s.editor.replaceAll()
        let d = s.editor.document
        // The main changed and the un-overridden instance layer followed it without becoming an override.
        #expect(d.nodes[s.title]?.text == "Howdy world, Howdy")
        #expect(d.nodes[titleCopy]?.text == "Howdy world, Howdy")
        #expect(d.nodes[titleCopy]?.hasOverride(.characters) == false)
        // The overridden layer was replaced in place and still overrides.
        #expect(d.nodes[bodyCopy]?.text == "Custom Howdy")
        #expect(d.nodes[bodyCopy]?.hasOverride(.characters) == true)
        // The main's own body had no match.
        #expect(d.nodes[s.body]?.text == "Nothing here")
    }

    @Test func replacingInOneInstanceLayerCreatesAnOverride() {
        let s = Scene()
        s.editor.selection = [s.card]
        s.editor.createComponent()
        s.editor.insertInstance(of: s.editor.selection.first!)
        let root = s.editor.selection.first!
        let titleCopy = s.editor.document.nodes[root]!.childIDs.first { s.editor.document.nodes[$0]?.sourceID == s.title }!
        s.editor.search.find = "world"
        s.editor.search.replacement = "there"
        s.editor.refreshFindMatches()
        let idx = s.editor.search.matches.firstIndex { $0.nodeID == titleCopy }!
        s.editor.goToMatch(idx)
        s.editor.replaceCurrent()
        #expect(s.editor.document.nodes[titleCopy]?.text == "Hello there, hello")
        #expect(s.editor.document.nodes[titleCopy]?.hasOverride(.characters) == true)
        #expect(s.editor.document.nodes[s.title]?.text == "Hello world, hello")
    }

    // MARK: Batch rename

    @Test func tokensExpand() {
        #expect(BatchRename.expand("$&", current: "Box", number: 3) == "Box")
        #expect(BatchRename.expand("Item $n", current: "x", number: 7) == "Item 7")
        #expect(BatchRename.expand("Item $nn", current: "x", number: 7) == "Item 07")
        #expect(BatchRename.expand("$nnn-$&", current: "x", number: 7) == "007-x")
        #expect(BatchRename.expand("$nnnn", current: "x", number: 7) == "007n")
        #expect(BatchRename.expand("cost $5 & more", current: "x", number: 1) == "cost $5 & more")
        #expect(BatchRename.expand("$n$n", current: "x", number: 12) == "1212")
    }

    @Test func numberingOrderAndStart() {
        let names = ["a", "b", "c"]
        var spec = RenameSpec(pattern: "Row $n", start: 5)
        #expect(BatchRename.names(for: names, spec) == ["Row 5", "Row 6", "Row 7"])
        spec.descending = true
        #expect(BatchRename.names(for: names, spec) == ["Row 7", "Row 6", "Row 5"])
    }

    @Test func matchReplaceRunsAfterPattern() {
        var spec = RenameSpec(pattern: "$&", match: "button", replace: "Btn")
        #expect(BatchRename.names(for: ["Primary Button", "BUTTON 2"], spec) == ["Primary Btn", "Btn 2"])
        spec.matchCase = true
        #expect(BatchRename.names(for: ["Primary Button", "button 2"], spec) == ["Primary Button", "Btn 2"])
        // A pattern that would leave the name empty keeps the old one.
        #expect(BatchRename.names(for: ["x"], RenameSpec(pattern: "")) == ["x"])
    }

    @Test func renameSelectionUsesPanelOrderAsOneUndoStep() {
        let s = Scene()
        let um = UndoManager()
        s.editor.undoManager = um
        um.groupsByEvent = false
        // Panel order is top-most first: Icons (last child), Hello Button, Body, Title.
        s.editor.selection = [s.title, s.body, s.rect, s.group]
        #expect(s.editor.orderedSelection() == [s.group, s.rect, s.body, s.title])
        um.beginUndoGrouping()
        s.editor.renameSelection(RenameSpec(pattern: "Layer $nn", start: 1))
        um.endUndoGrouping()
        let d = s.editor.document
        #expect(d.nodes[s.group]?.name == "Layer 01")
        #expect(d.nodes[s.rect]?.name == "Layer 02")
        #expect(d.nodes[s.body]?.name == "Layer 03")
        #expect(d.nodes[s.title]?.name == "Layer 04")
        um.undo()
        #expect(s.editor.document.nodes[s.title]?.name == "Title" && s.editor.document.nodes[s.group]?.name == "Icons")
    }

    @Test func beginRenameDispatchesBySelectionSize() {
        let s = Scene()
        s.editor.selection = [s.title]
        s.editor.beginRename()
        #expect(s.editor.renamingLayerID == s.title && !s.editor.search.renamePresented)
        s.editor.renamingLayerID = nil
        s.editor.selection = [s.title, s.body]
        s.editor.beginRename()
        #expect(s.editor.search.renamePresented && s.editor.renamingLayerID == nil)
    }
}
