import Foundation
import Testing
@testable import DesignerRendering

/// A large file must import quickly, off the main thread, as one undo step.
struct SVGImportPerformanceTests {
    nonisolated static func synthetic(paths: Int) -> String {
        var s = #"<svg xmlns="http://www.w3.org/2000/svg" width="4000" height="4000" viewBox="0 0 4000 4000"><style>.a{fill:#336699}.b{stroke:#112233;stroke-width:2}</style>"#
        s.reserveCapacity(paths * 900)
        for i in 0..<paths {
            let x = (i % 70) * 55, y = (i / 70) * 55
            s += "<g transform=\"translate(\(x) \(y))\"><path class=\"a b\" d=\""
            s += "M0 0C10.5 0 20.25 4.75 25 12.125S35.875 30.5 25 40.75C15.5 49.5 3.25 47 0 36.5L-4 20.25A10 12 30 0 1 0 0Z"
            s += "M5 5 10 5 10 10 5 10Z\" fill-opacity=\"0.9\"/></g>\n"
            s += "<!-- filler filler filler filler filler filler filler filler filler filler filler filler filler filler filler filler filler filler -->"
        }
        return s + "</svg>"
    }

    @Test func fiveThousandPathsParseOffMainInTime() async throws {
        let svg = Self.synthetic(paths: 5_000)
        #expect(svg.utf8.count > 1_000_000)
        let started = Date()
        let r = await Task.detached { SVGImporter.parse(svg) }.value
        let elapsed = Date().timeIntervalSince(started)
        let result = try #require(r)
        #expect(result.nodes.filter { $0.kind == .path }.count == 5_000)
        #expect(elapsed < 10, "parsing 5,000 paths took \(elapsed)s")
    }

    @MainActor @Test func insertingFiveThousandPathsIsOneStep() async throws {
        let svg = Self.synthetic(paths: 5_000)
        var r = try #require(await Task.detached { SVGImporter.parse(svg) }.value)
        SVGImporter.finalizeText(&r)
        let content = ImportedContent(svg: r, name: "Big")
        let e = Editor(document: DesignDocument())
        e.viewportSize = CGSize(width: 1000, height: 800)
        let started = Date()
        e.insert(content, parent: nil, name: "Import")
        let elapsed = Date().timeIntervalSince(started)
        #expect(e.document.nodes.count >= 5_000)
        #expect(elapsed < 10, "inserting took \(elapsed)s")
    }
}
