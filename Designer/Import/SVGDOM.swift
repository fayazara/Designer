import Foundation

// MARK: - A tiny DOM

/// A small DOM built from `XMLParser` events. Text and child elements keep their document order
/// (`content`), which `<text>` needs; CDATA sections count as text, which `<style>` needs.
nonisolated final class XMLTree: NSObject, XMLParserDelegate {
    final class Element {
        enum Content {
            case text(String)
            case element(Element)
        }

        let name: String
        let attributes: [String: String]
        var children: [Element] = []
        var content: [Content] = []
        /// The element's own text, all chunks joined.
        var text = ""
        /// The tree owns every element for as long as it lives, so the back pointer needs no count.
        unowned(unsafe) var parent: Element?

        init(name: String, attributes: [String: String]) { self.name = name; self.attributes = attributes }

        func first(named n: String) -> Element? {
            var stack = [self]
            while let e = stack.popLast() {
                if e.name == n { return e }
                stack.append(contentsOf: e.children.reversed())
            }
            return nil
        }

        /// Visits the element and everything below it, parents first.
        func walk(_ body: (Element) -> Void) {
            var stack = [self]
            while let e = stack.popLast() {
                body(e)
                stack.append(contentsOf: e.children.reversed())
            }
        }
    }

    /// Deeper nesting than any real file; stops a hostile file from exhausting the stack when the
    /// tree is walked or freed.
    static let maxDepth = 400

    private var stack: [Element] = []
    private var root: Element?

    static func parse(_ data: Data) -> Element? {
        let tree = XMLTree()
        let parser = XMLParser(data: data)
        parser.delegate = tree
        parser.shouldProcessNamespaces = false
        parser.shouldResolveExternalEntities = false
        guard parser.parse() || tree.root != nil else { return nil }
        return tree.root
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        // "svg:path" is "path"; other prefixes (inkscape:, sodipodi:, rdf:) keep theirs so the
        // importer can tell them from SVG elements.
        var name = elementName
        if let colon = elementName.firstIndex(of: ":") {
            let prefix = elementName[..<colon]
            if prefix == "svg" { name = String(elementName[elementName.index(after: colon)...]) }
        }
        if stack.count >= Self.maxDepth { parser.abortParsing(); return }
        let e = Element(name: name, attributes: attributeDict)
        if let parent = stack.last {
            e.parent = parent
            parent.children.append(e)
            parent.content.append(.element(e))
        } else if root == nil {
            root = e
        }
        stack.append(e)
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        _ = stack.popLast()
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { append(string) }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        append(String(decoding: CDATABlock, as: UTF8.self))
    }

    private func append(_ string: String) {
        guard let e = stack.last else { return }
        e.text += string
        if case .text(let previous)? = e.content.last {
            e.content[e.content.count - 1] = .text(previous + string)
        } else {
            e.content.append(.text(string))
        }
    }
}
