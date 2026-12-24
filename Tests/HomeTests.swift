import AppKit
import Foundation
import Testing
@testable import DesignerRendering

@Suite(.serialized)
struct HomeTests {
    /// A folder of its own for each test, removed afterwards.
    private final class Place {
        let root = FileManager.default.temporaryDirectory.appending(path: "DesignerHome-\(UUID().uuidString)", directoryHint: .isDirectory).standardizedFileURL
        var designs: URL { root.appending(path: "Designs", directoryHint: .isDirectory) }
        let recents: RecentFrames
        let library: DesignsLibrary

        init() throws {
            recents = RecentFrames(folder: root.appending(path: "Recent"))
            library = DesignsLibrary(root: root.appending(path: "Designs", directoryHint: .isDirectory),
                                     covers: DesignCovers(folder: root.appending(path: "Covers")), recents: recents)
            try FileManager.default.createDirectory(at: designs, withIntermediateDirectories: true)
        }

        @discardableResult
        func add(_ path: String, _ doc: DesignDocument = DesignDocument(), age: TimeInterval = 0) throws -> URL {
            let url = designs.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try DesignPackage(doc).writeNew(to: url)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: url.path)
            return url
        }

        func item(_ name: String) throws -> DesignsLibrary.Item { try #require(library.items.first { $0.name == name }) }
        func project(_ name: String) throws -> DesignsLibrary.Project { try #require(library.projects.first { $0.name == name }) }
        deinit { try? FileManager.default.removeItem(at: root) }
    }

    private func document(_ rects: [CGRect], color: RGBA = RGBA(hex: "FF0000")!) -> (doc: DesignDocument, ids: [UUID]) {
        var doc = DesignDocument()
        var ids: [UUID] = []
        for rect in rects {
            var n = Node(kind: .frame, name: "Frame \(ids.count + 1)", rect: rect)
            n.fills = [Paint(color)]
            doc.insert(n, parent: nil, pageIndex: 0)
            ids.append(n.id)
        }
        return (doc, ids)
    }

    private func pixel(_ image: CGImage, _ x: CGFloat, _ y: CGFloat) -> (r: Double, g: Double, b: Double) {
        let c = NSBitmapImageRep(cgImage: image).colorAt(x: Int(x * CGFloat(image.width - 1)), y: Int(y * CGFloat(image.height - 1)))!.usingColorSpace(.sRGB)!
        return (c.redComponent, c.greenComponent, c.blueComponent)
    }

    // MARK: Folder

    @Test func foldersAreProjects() async throws {
        let place = try Place()
        try place.add("Loose.design", age: 50)
        try place.add("Work/Landing.design", age: 10)
        try place.add("Work/Old/Archive.design", age: 90)
        try FileManager.default.createDirectory(at: place.designs.appending(path: "Empty"), withIntermediateDirectories: true)
        let exports = place.designs.appending(path: "Exports")
        try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true)
        try Data([1]).write(to: exports.appending(path: "a.png"))
        await place.library.refresh()
        #expect(place.library.items.map(\.name) == ["Landing", "Loose", "Archive"])
        #expect(place.library.items.map(\.projectName) == ["Work", "", "Work"])
        // A folder of pictures is not a project; an empty one is.
        #expect(place.library.projects.map(\.name) == ["Empty", "Work"])
        #expect(try place.project("Work").designs.map(\.name) == ["Landing", "Archive"])
    }

    @Test func designsMoveBetweenProjects() async throws {
        let place = try Place()
        let url = try place.add("Card.design")
        try place.add("Shop/Card.design")
        await place.library.refresh()
        let loose = try #require(place.library.items.first { $0.project == nil })
        place.recents.record(.init(frame: UUID(), name: "A", page: "P", path: url.path, edited: Date()), image: nil)
        #expect(place.library.move([loose.url], to: try place.project("Shop")))
        await place.library.refresh()
        // Nothing is overwritten.
        #expect(try Set(place.project("Shop").designs.map(\.name)) == ["Card", "Card 2"])
        #expect(place.recents.entries.map(\.path) == [place.designs.appending(path: "Shop/Card 2.design").path])
        // Moving it where it is does nothing.
        #expect(!place.library.move([try place.item("Card 2").url], to: try place.project("Shop")))
        #expect(place.library.move([try place.item("Card 2").url], to: nil))
        await place.library.refresh()
        #expect(try place.item("Card 2").project == nil)
    }

    @Test func projectsAreMadeAndRenamed() async throws {
        let place = try Place()
        let made = try #require(place.library.newProject(named: " Web/Site "))
        #expect(made.name == "Web-Site")
        #expect(place.library.newProject(named: "Web-Site")?.name == "Web-Site 2")
        #expect(place.library.newProject(named: " .. ") == nil)
        let url = try place.add("Web-Site/Home.design")
        await place.library.refresh()
        place.recents.record(.init(frame: UUID(), name: "A", page: "P", path: url.path, edited: Date()), image: nil)
        let renamed = try #require(place.library.rename(try place.project("Web-Site"), to: "web-site"))
        #expect(renamed.name == "web-site")
        #expect(place.library.rename(renamed, to: "Shop")?.name == "Shop")
        await place.library.refresh()
        #expect(place.library.projects.map(\.name) == ["Shop", "Web-Site 2"])
        #expect(place.recents.resolved(in: place.library.items).map(\.item.projectName) == ["Shop"])
    }

    @Test func theWatcherSeesInsideProjects() async throws {
        let place = try Place()
        try place.add("Work/One.design")
        var bursts = 0
        let watcher = try #require(FolderWatcher(place.designs) { bursts += 1 })
        try await Task.sleep(for: .milliseconds(700))
        bursts = 0
        try place.add("Work/Two.design")
        for _ in 0..<50 where bursts == 0 { try await Task.sleep(for: .milliseconds(100)) }
        #expect(bursts > 0)
        withExtendedLifetime(watcher) {}
    }

    // MARK: Pictures

    @Test func coversFollowTheDesignAndStayBounded() async throws {
        let place = try Place()
        let url = try place.add("A.design", document([CGRect(x: 0, y: 0, width: 800, height: 500)]).doc, age: 100)
        await place.library.refresh()
        let first = try #require(await place.library.cover(try place.item("A")))
        #expect(first.width == 720 && first.height == 450)
        #expect(pixel(first, 0.5, 0.5).r > 0.9 && pixel(first, 0.5, 0.5).g < 0.3)
        try FileManager.default.removeItem(at: url)
        try place.add("A.design", document([CGRect(x: 0, y: 0, width: 800, height: 500)], color: RGBA(hex: "0000FF")!).doc)
        await place.library.refresh()
        let second = try #require(await place.library.cover(try place.item("A")))
        #expect(pixel(second, 0.5, 0.5).b > 0.9)

        // Room for two: going through ten keeps no more than that.
        let small = DesignCovers(folder: place.root.appending(path: "Covers"), memoryLimit: first.bytesPerRow * first.height * 2)
        var paths: [String] = []
        for i in 0..<10 {
            let url = try place.add("Many/\(i).design", document([CGRect(x: 0, y: 0, width: 400, height: 250)]).doc)
            paths.append(url.path)
            let key = DesignCovers.Key(path: url.path, modified: Date(timeIntervalSince1970: 1))
            let made = await small.cover(key) { nil }
            #expect(made != nil)
        }
        #expect(paths.filter { small.recent($0) != nil }.count <= 2)
    }

    @Test func picturesShowScreensFromTheTopAndSmallThingsWhole() throws {
        // Red above, blue below the first screenful.
        var (doc, ids) = document([CGRect(x: 100, y: 100, width: 400, height: 4000), CGRect(x: 5000, y: 0, width: 24, height: 24)])
        var low = Node(kind: .rectangle, name: "Low", rect: CGRect(x: 0, y: 1000, width: 400, height: 3000))
        low.fills = [Paint(RGBA(hex: "0000FF")!)]
        doc.insert(low, parent: ids[0], pageIndex: 0)
        let tall = try #require(DesignPicture.frame(ids[0], on: doc.pages[0], in: doc))
        #expect(tall.width == 1120 && tall.height == 700)
        for y in [0.02, 0.5, 0.98] { #expect(pixel(tall, 0.5, y).r > 0.9 && pixel(tall, 0.5, y).b < 0.3) }
        let icon = try #require(DesignPicture.frame(ids[1], on: doc.pages[0], in: doc))
        #expect(pixel(icon, 0.5, 0.5).g < 0.3)
        #expect(pixel(icon, 0.05, 0.5).g > 0.9)
    }

    @Test func aBusyPageIsShownByItsFirstFrame() throws {
        let many = document((0..<200).map { CGRect(x: CGFloat($0 % 20) * 900, y: CGFloat($0 / 20) * 600, width: 800, height: 500) }).doc
        let image = try #require(DesignPicture.cover(of: many))
        // One frame from edge to edge, not two hundred specks on the page's grey.
        for (x, y) in [(0.02, 0.02), (0.5, 0.5), (0.98, 0.98)] { #expect(pixel(image, x, y).g < 0.3) }
        let few = document([CGRect(x: 0, y: 0, width: 400, height: 400), CGRect(x: 600, y: 0, width: 400, height: 400)]).doc
        #expect(pixel(try #require(DesignPicture.cover(of: few)), 0.5, 0.5).g > 0.9)
        #expect(DesignPicture.cover(of: DesignDocument()) != nil)
    }

    // MARK: Recent frames

    @Test func editsAreTracedToTheirFrames() throws {
        let (doc, ids) = document([CGRect(x: 0, y: 0, width: 400, height: 400), CGRect(x: 600, y: 0, width: 400, height: 400)])
        var new = doc
        var child = Node(kind: .rectangle, name: "In", rect: CGRect(x: 10, y: 10, width: 20, height: 20))
        new.insert(child, parent: ids[1], pageIndex: 0)
        #expect(FrameTracker.frames(changedFrom: doc, to: new) == [ids[1]])
        #expect(FrameTracker.frames(changedFrom: new, to: doc) == [ids[1]])
        #expect(FrameTracker.frames(changedFrom: doc, to: doc).isEmpty)
        // Loose layers aren't in a frame.
        child.id = UUID()
        var loose = doc
        loose.insert(child, parent: nil, pageIndex: 0)
        #expect(FrameTracker.frames(changedFrom: doc, to: loose).isEmpty)
    }

    @Test func recentFramesAreFewAndSurviveARestart() async throws {
        let place = try Place()
        let made = document([CGRect(x: 0, y: 0, width: 400, height: 400)])
        let url = try place.add("Work/A.design", made.doc)
        await place.library.refresh()
        for i in 0..<30 {
            place.recents.record(.init(frame: UUID(), name: "\(i)", page: "P", path: url.path, edited: Date(timeIntervalSinceNow: Double(i) - 100)), image: nil)
        }
        #expect(place.recents.entries.count == RecentFrames.limit)
        #expect(place.recents.entries.first?.name == "29")

        // Noted while quitting, so without a picture: drawn when Home asks.
        place.recents.record(.init(frame: made.ids[0], name: "Real", page: "P", path: url.path, edited: Date()), image: nil)
        let again = RecentFrames(folder: place.recents.folder)
        let found = try #require(again.resolved(in: place.library.items).first)
        #expect(found.entry.name == "Real" && found.entry.picture == nil)
        let drawn = await again.image(found.entry, of: found.item)
        #expect(drawn != nil)
        #expect(again.entries.first?.picture != nil)

        // Moved in the Finder.
        try FileManager.default.moveItem(at: url, to: place.designs.appending(path: "A.design"))
        await place.library.refresh()
        #expect(again.resolved(in: place.library.items).first?.item.project == nil)
        #expect(!again.resolved(in: place.library.items).isEmpty)
        again.forget(url)
        #expect(again.entries.isEmpty)
    }

    // MARK: Deep designs

    /// Three nested background blurs a dozen groups apart used to end the app when drawn on a
    /// background thread, as exports and an agent's screenshots are.
    @Test func deeplyNestedBlursDrawInTheBackground() async throws {
        var doc = DesignDocument()
        var parent: UUID?
        for i in 0..<120 {
            var n = Node(kind: i % 3 == 0 ? .frame : .group, name: "\(i)", rect: CGRect(x: 0, y: 0, width: 300, height: 300))
            if i % 3 == 0 { n.fills = [Paint(RGBA(hex: "FF0000")!)] }
            if [20, 50, 80].contains(i) { n.backgroundBlur = Blur(radius: 4) }
            doc.insert(n, parent: parent, pageIndex: 0)
            parent = n.id
        }
        let root = doc.pages[0].rootIDs
        let image = await Task.detached { [doc] in Exporter.image(ids: root, document: doc, scale: 0.5) }.value
        #expect(image?.width == 150)
        let pdf = await Task.detached { [doc] in Exporter.data(ids: root, document: doc, format: .pdf, scale: 1) }.value
        #expect(pdf != nil)
        let cover = await Task.detached { [doc] in DesignPicture.cover(of: doc) }.value
        #expect(cover != nil)
    }
}
